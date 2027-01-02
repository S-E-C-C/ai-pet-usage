import Foundation
import Darwin

/// Usage events of every provider. `ledger.jsonl` is the record; `usage-index.sqlite` is a copy of it that can be
/// queried without loading it, so memory use does not grow with history.
///
/// The index notes which contents of the ledger it was made from (`LedgerJournal.Stamp`). If the ledger is in any other
/// state, or the index is missing or damaged, it is made again from the ledger, never the other way round. It also holds
/// the scan marks (how far each log file has been read). They go when it is made again: the logs are then read from the
/// start, and stored ids prevent double counting. So a mark can never point past usage the ledger lost.
public final class UsageLedger {
    private let journal: LedgerJournal?
    private var db: SQLiteDB? {
        didSet {   // the numbers of names belong to one database
            names = [:]
            nameIds = [:]
        }
    }
    /// Set when the usage cannot be read. Nothing is written while it is set; `recover` retries.
    public private(set) var loadError: Error?
    /// Changes whenever the stored events may have changed, here or in another process.
    public var revision: UInt64 {
        var version = 0
        read("PRAGMA data_version") { version = $0.int(0); return false }
        if version != lastDataVersion {
            lastDataVersion = version
            localRevision &+= 1
        }
        return localRevision
    }
    private var localRevision: UInt64 = 0
    private var lastDataVersion = 0
    /// Repeated texts (provider, model, project, …) are stored once and referenced by number.
    private var names: [Int: String] = [:]
    private var nameIds: [String: Int] = [:]
    private var writeError: Error?
    private var inSnapshot = false
    private var inWrite = false
    /// The files cannot be written (for example `aipet status` in a sandbox): what is there is shown, nothing is stored.
    private var readOnly = false
    private var lastHousekeeping = Date.distantPast

    static let schemaVersion = 1
    static let indexName = "usage-index.sqlite"

    /// `fileURL`: the ledger, or nil = in memory (tests).
    public convenience init(fileURL: URL?) { self.init(fileURL: fileURL, durabilityOps: .production) }

    /// For tests: `durabilityOps` can make writing the ledger fail.
    init(fileURL: URL?, durabilityOps: DurabilityOps) {
        journal = fileURL.map { LedgerJournal(url: $0, ops: durabilityOps) }
        open(refreshLockHeld: false)
    }

    private var folder: URL? { journal?.url.deletingLastPathComponent() }
    private var indexURL: URL? { folder?.appendingPathComponent(Self.indexName) }

    /// Called at the start of each refresh. Another process may have written to the ledger, and a full disk or a locked
    /// file must not stop the app until it is restarted.
    /// `refreshLockHeld`: the caller has `refresh.lock`, which making the index otherwise takes itself.
    public func recover(refreshLockHeld: Bool = false) {
        let failure = loadError ?? writeError
        if failure == nil, !readOnly, (try? isCurrent()) ?? false { return }
        loadError = nil
        writeError = nil
        if journal != nil || db == nil {   // an open connection can hold on to the damage after the file was repaired
            db = nil
            open(refreshLockHeld: refreshLockHeld, discardingIndex: failure.map(Self.isDamage) ?? false)
        }
        read("SELECT count(*) FROM (SELECT 1 FROM events LIMIT 1)") { _ in false }
        if readOnly, loadError == nil { loadError = Self.notWritable }
        localRevision &+= 1
    }

    private static let notWritable = SQLiteDB.Failure(code: 8, message: "ledger.jsonl cannot be written")

    // MARK: - Index

    private func open(refreshLockHeld: Bool, discardingIndex: Bool = false) {
        readOnly = false
        do {
            guard let indexURL, let folder else {
                db = try SQLiteDB(path: ":memory:")
                return try write(createTables)
            }
            // SQLite puts its journal next to the file, so the folder must be writable as well.
            let folderMissing = AtomicJSON.pathIsGenuinelyMissing(folder.path)
            if folderMissing || access(folder.path, W_OK) != 0 && [EACCES, EPERM, EROFS].contains(errno) {
                return try openReadOnly(indexURL)
            }
            var usable = false
            if !discardingIndex {
                do {
                    try connect(indexURL)
                    usable = try isCurrent()
                } catch where Self.isDamage(error) {
                    db = nil
                }
            }
            if usable { return }
            // Not while another process is between writing the ledger and the index.
            let lock = refreshLockHeld ? nil : FileLock(url: folder.appendingPathComponent("refresh.lock"))
            if let lock, !lock.acquire(timeout: 10) {
                throw SQLiteDB.Failure(code: 5, message: "another process is refreshing — usage is shown after the next refresh")
            }
            defer { lock?.release() }
            if db == nil {
                for suffix in ["", "-wal", "-shm"] { unlink(indexURL.path + suffix) }   // holds nothing of its own
                try connect(indexURL)
            }
            try rebuild()
        } catch {
            db = nil
            loadError = error
        }
    }

    private func connect(_ indexURL: URL) throws {
        // Holds local paths: readable by this user only (SQLite gives its side files the same mode).
        let fd = Darwin.open(indexURL.path, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else { throw errno == EACCES ? Self.notOurs : LedgerJournal.lastError() }
        fchmod(fd, 0o600)
        close(fd)
        let db = try SQLiteDB(path: indexURL.path)
        guard try [0, Self.schemaVersion].contains(version(of: db)) else { throw Self.otherVersion }
        // WAL: the app can read while the refresh writes. After a power cut the index can be a few commits behind, which
        // its stamp shows; only the ledger has to be on disk at once.
        try db.executeWaiting("PRAGMA journal_mode=WAL")
        try db.execute("PRAGMA synchronous=NORMAL; PRAGMA checkpoint_fullfsync=1; PRAGMA cache_size=-1024; PRAGMA cache_spill=256")
        self.db = db
    }

    private static let notOurs = SQLiteDB.Failure(code: 26, message: "the index may not be written")
    private static let otherVersion = SQLiteDB.Failure(code: 26, message: "the index was made by another app version")

    /// Errors that a new index solves: damaged, not a database, missing tables, or cut off.
    private static func isDamage(_ error: Error) -> Bool {
        guard let error = error as? SQLiteDB.Failure else { return false }
        return [1, 11, 26].contains(error.code & 0xFF) || error.code == 522
    }

    private func version(of db: SQLiteDB) throws -> Int {
        var version = 0
        try db.each("PRAGMA user_version") { version = $0.int(0); return false }
        return version
    }

    /// The index belongs to the ledger as it is now. Throws if its file was deleted: SQLite on macOS notices that.
    private func isCurrent() throws -> Bool {
        guard let db, let journal else { return db != nil }
        return try version(of: db) == Self.schemaVersion && storedStamp() == journal.stamp()
    }

    private func openReadOnly(_ indexURL: URL) throws {
        if !AtomicJSON.pathIsGenuinelyMissing(indexURL.path) {
            do {
                db = try SQLiteDB(readingOnly: indexURL.path)
                if try !isCurrent() { db = nil }
            } catch { db = nil }
        }
        if db == nil {
            db = try SQLiteDB(path: ":memory:")
            try rebuild(confirming: false)
        }
        readOnly = true
    }

    private func createTables(_ db: SQLiteDB) throws {
        guard try version(of: db) != Self.schemaVersion else { return }
        try db.execute("""
            CREATE TABLE names(id INTEGER PRIMARY KEY AUTOINCREMENT, text TEXT NOT NULL UNIQUE);
            CREATE TABLE events(seq INTEGER PRIMARY KEY, id TEXT NOT NULL UNIQUE, time REAL NOT NULL,
                provider INTEGER NOT NULL, account INTEGER, project INTEGER, projectName INTEGER, model INTEGER,
                kind INTEGER NOT NULL, input INTEGER NOT NULL, output INTEGER NOT NULL,
                cacheRead INTEGER NOT NULL, cacheWrite5m INTEGER NOT NULL, cacheWrite1h INTEGER NOT NULL,
                cacheWriteUnknown INTEGER NOT NULL, cost REAL, speed INTEGER);
            CREATE INDEX eventsByTime ON events(time);
            CREATE INDEX eventsByProvider ON events(provider, time);
            CREATE TABLE marks(provider TEXT NOT NULL, path TEXT NOT NULL, offset INTEGER NOT NULL,
                size INTEGER NOT NULL, context TEXT, PRIMARY KEY(provider, path)) WITHOUT ROWID;
            CREATE TABLE unreadable(id TEXT UNIQUE, provider TEXT);
            CREATE TABLE facts(name TEXT PRIMARY KEY, value INTEGER NOT NULL) WITHOUT ROWID;
            PRAGMA user_version=\(Self.schemaVersion)
            """)
    }

    /// Makes the index anew from the ledger. All or nothing.
    private func rebuild(confirming: Bool = true) throws {
        guard let journal else { return }
        try write { db in
            try createTables(db)
            // Another process may have done it while this one waited.
            guard try storedStamp() != journal.stamp() else { return }
            try db.execute("DELETE FROM marks")
            if confirming { try journal.confirmDurable() }
            let stamp = try journal.stamp()
            try fill(db, from: journal)
            guard try journal.stamp() == stamp else { throw LedgerJournal.Changed() }
            try store(stamp)
        }
        try db?.execute("PRAGMA wal_checkpoint(TRUNCATE)")   // its journal is now as large as the data
    }

    /// Replaces everything that comes from the ledger. Part of a transaction.
    private func fill(_ db: SQLiteDB, from journal: LedgerJournal) throws {
        for table in ["events", "unreadable", "names"] { try db.execute("DELETE FROM \(table)") }
        nameIds = [:]
        var found = 0, unreadable = 0
        try journal.forEachLine { line in
            if let event = try? Self.decoder.decode(UsageEvent.self, from: line) {
                found += 1
                try insert(event)
                return
            }
            // A cut-off line, or one this version cannot read. It stays in the ledger.
            unreadable += 1
            guard let row = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { return }
            let provider = (row["providerId"] as? String).map(UsageEvent.canonicalProviderId)
            try db.run("INSERT OR IGNORE INTO unreadable VALUES(?,?)", [row["id"] as? String, provider])
        }
        // Not a ledger at all: refuse, so the user can still rescue the file.
        if found == 0, unreadable > 0 { throw StateReadError.malformed(underlying: CocoaError(.fileReadCorruptFile)) }
    }

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            guard let date = ISO8601.parse(text, strict: true) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "bad timestamp"))
            }
            return date
        }
        return decoder
    }()

    private func fact(_ name: String) throws -> Int? {
        var value: Int?
        try db?.each("SELECT value FROM facts WHERE name = ?", [name]) { value = $0.int(0); return false }
        return value
    }

    private func setFact(_ name: String, _ value: Int) throws {
        try db?.run("INSERT OR REPLACE INTO facts VALUES(?,?)", [name, value])
    }

    /// nil: the index was never finished.
    private func storedStamp() throws -> LedgerJournal.Stamp? {
        guard let inode = try fact("inode"), let size = try fact("size"), let time = try fact("time") else { return nil }
        var stamp = LedgerJournal.Stamp()
        (stamp.inode, stamp.size, stamp.time) = (inode, size, time)
        return stamp
    }

    private func store(_ stamp: LedgerJournal.Stamp) throws {
        try setFact("inode", stamp.inode)
        try setFact("size", stamp.size)
        try setFact("time", stamp.time)
    }

    // MARK: - Writing

    /// Adds the events not stored yet (the first copy of an id wins) and returns how many were new. All or nothing.
    /// They are on disk in the ledger before the index commits. A crash in between leaves an index that does not match.
    @discardableResult
    public func append(_ newEvents: [UsageEvent]) throws -> Int {
        guard !newEvents.isEmpty else { return 0 }
        let added = try write { db in
            var added = 0
            func add(_ write: (Data) throws -> Void) throws {
                let encoder = AtomicJSON.encoder()
                for var event in newEvents {
                    // The ledger keeps whole seconds; the index must not know more than it.
                    event.timestamp = Date(timeIntervalSince1970: event.timestamp.timeIntervalSince1970.rounded(.down))
                    guard try !isReserved(event.id), try insert(event) else { continue }
                    try autoreleasepool { try write(encoder.encode(event)) }
                    added += 1
                }
            }
            guard let journal else { try add { _ in }; return added }
            guard let known = try storedStamp() else { throw LedgerJournal.Changed() }
            let stamp = try journal.append(after: known, add)
            if stamp != known { try store(stamp) }
            return added
        }
        if added > 0 { localRevision &+= 1 }
        return added
    }

    /// One transaction, also when nested. Ids of names are looked up anew in each: a rollback or another process may
    /// have removed some.
    private func write<T>(_ body: (SQLiteDB) throws -> T) throws -> T {
        let db = try writable()
        if inWrite { return try body(db) }
        inWrite = true
        defer { inWrite = false }
        nameIds = [:]
        do {
            return try db.transaction { try body(db) }
        } catch {
            names = [:]
            nameIds = [:]
            writeError = error
            throw error
        }
    }

    /// Into the index only. False if the id is already there.
    @discardableResult
    private func insert(_ e: UsageEvent) throws -> Bool {
        let t = e.tokens
        return try writable().run("""
            INSERT OR IGNORE INTO events(id, time, provider, account, project, projectName, model, kind, input,
                output, cacheRead, cacheWrite5m, cacheWrite1h, cacheWriteUnknown, cost, speed)
            VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
            """, [e.id, e.timestamp.timeIntervalSince1970,
                  try nameId(UsageEvent.canonicalProviderId(e.providerId)), try nameId(e.accountId),
                  try nameId(e.projectId), try nameId(e.projectName), try nameId(e.modelId), try nameId(e.sourceKind),
                  t.input, t.output, t.cacheRead, t.cacheWrite5m, t.cacheWrite1h,
                  t.cacheWriteUnknown, e.providerCostUSD, try nameId(e.speed)]) > 0
    }

    /// The id of a ledger line this version cannot read: another version may, so it must not be there twice.
    /// Only for new events. If a readable line with that id is in the ledger anyway, `fill` counts it.
    private func isReserved(_ id: String) throws -> Bool {
        var found = false
        try db?.each("SELECT 1 FROM unreadable WHERE id = ?", [id]) { _ in found = true; return false }
        return found
    }

    /// Removes events older than the retention period: from the index at once, from the ledger at most once a day,
    /// because that rewrites the whole file. An index made again in between has them until the next refresh; pages
    /// only ask for the retained period. The names (projects, paths) no event uses go once a day too.
    public func deleteExpired(retentionDays: Int, now: Date = Date()) throws {
        let cutoff = Self.retentionCutoff(retentionDays: retentionDays, now: now)
        let housekeeping = abs(now.timeIntervalSince(lastHousekeeping)) > 86400
        let deleted = try write { db in
            let deleted = try db.run("DELETE FROM events WHERE time < ?", [cutoff.timeIntervalSince1970])
            if deleted > 0 { try setFact("expired", 1) }
            if housekeeping {
                let used = ["provider", "account", "project", "projectName", "model", "kind", "speed"]
                    .map { "SELECT \($0) FROM events WHERE \($0) IS NOT NULL" }.joined(separator: " UNION ")
                try db.run("DELETE FROM names WHERE id NOT IN (\(used))")
            }
            return deleted
        }
        if deleted > 0 { localRevision &+= 1 }
        guard housekeeping else { return }
        lastHousekeeping = now
        names = [:]
        try removeExpiredLines(cutoff: cutoff, now: now)
    }

    private func removeExpiredLines(cutoff: Date, now: Date) throws {
        guard let journal, try fact("expired") == 1,
              try abs(Int(now.timeIntervalSince1970) - (fact("rewritten") ?? 0)) > 86400 else { return }
        struct Line: Decodable { let timestamp: String }
        try write { db in
            guard let known = try storedStamp() else { throw LedgerJournal.Changed() }
            let decoder = JSONDecoder()
            var kept = 0, hasEvent = false
            // A line without a time that is certain stays.
            let stamp = try journal.rewrite(from: known, keep: { line in
                if let text = try? decoder.decode(Line.self, from: line).timestamp,
                   let time = ISO8601.parse(text, strict: true), time < cutoff { return false }
                kept += 1
                if !hasEvent { hasEvent = (try? Self.decoder.decode(UsageEvent.self, from: line)) != nil }
                return true
            }, isUsable: { hasEvent || kept == 0 })   // with only unreadable lines it would be refused (see `fill`)
            guard stamp != known else { return }
            try store(stamp)
            try fill(db, from: journal)   // so it cannot differ from an index made anew; the scan marks stay
            try setFact("expired", 0)
            try setFact("rewritten", Int(now.timeIntervalSince1970))
        }
        localRevision &+= 1
        try db?.execute("PRAGMA wal_checkpoint(TRUNCATE)")   // as in `rebuild`
    }

    private func writable() throws -> SQLiteDB {
        if let loadError { throw loadError }
        if readOnly { throw Self.notWritable }
        guard let db else { throw CocoaError(.fileWriteUnknown) }
        return db
    }

    private func nameId(_ text: String?) throws -> Int? {
        guard let text else { return nil }
        if let id = nameIds[text] { return id }
        let db = try writable()
        var id: Int?
        func find() throws { try db.each("SELECT id FROM names WHERE text = ?", [text]) { id = $0.int(0); return false } }
        try find()
        if id == nil {   // looked up first: even an ignored insert would count as a change of the file
            try db.run("INSERT INTO names(text) VALUES(?)", [text])
            try find()
        }
        nameIds[text] = id
        return id
    }

    // MARK: - Scan marks

    func scanState(providerId: String) throws -> ScanState {
        var state = ScanState()
        try writable().each("SELECT path, offset, size, context FROM marks WHERE provider = ?", [providerId]) { row in
            state.files[row.string(0) ?? ""] = FileScanMark(offset: Int64(row.int(1)), size: Int64(row.int(2)),
                                                            context: try Self.decodeContext(row.string(3)))
            return true
        }
        return state
    }

    /// Stores only what differs between `old` and `new`.
    func saveScanState(_ new: ScanState, replacing old: ScanState, providerId: String) throws {
        guard new != old else { return }
        try write { db in
            for (path, mark) in new.files where old.files[path] != mark {
                let context = try mark.context.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }
                try db.run("INSERT OR REPLACE INTO marks VALUES(?,?,?,?,?)",
                           [providerId, path, Int(mark.offset), Int(mark.size), context])
            }
            for path in old.files.keys where new.files[path] == nil {
                try db.run("DELETE FROM marks WHERE provider = ? AND path = ?", [providerId, path])
            }
        }
    }

    private static func decodeContext(_ text: String?) throws -> [String: String]? {
        try text.map { try JSONDecoder().decode([String: String].self, from: Data($0.utf8)) }
    }

    /// OpenCode accounting treats ledger lines that cannot be read as evidence of past use.
    public func hasUnreadableLines(providerId: String) -> Bool {
        var found = false
        read("SELECT 1 FROM unreadable WHERE provider = ?", [providerId]) { _ in found = true; return false }
        return found
    }

    // MARK: - #50 R-retention:單一 retention predicate
    //
    // compaction 的丟棄判定與 #50 pending recovery 的過期判定**必須語義完全相同**,
    // 否則兩套獨立實作會產生 off-by-one drift(某個 timestamp 被 compaction 視為過期而刪除,
    // 卻被 recovery 視為未過期而去查它是否仍在帳本 —— 查不到就會誤判成「事件未落盤」)。
    // 兩者一律走這裡。

    /// settings.json can be hand-edited to 0 or a negative number, which would put the cutoff at or after now
    /// and delete the whole history on every refresh. Such a value is read as the default; the file stays as is.
    public static func effectiveRetentionDays(_ retentionDays: Int) -> Int {
        retentionDays >= 1 ? retentionDays : CoreSettings().retentionDays
    }

    public static func retentionCutoff(retentionDays: Int, now: Date) -> Date {
        now.addingTimeInterval(-Double(effectiveRetentionDays(retentionDays)) * 86400)
    }

    /// 與 compaction 的丟棄條件逐字同義:`timestamp < cutoff` 才算過期(等於 cutoff 不算)。
    public static func isExpired(_ timestamp: Date, retentionDays: Int, now: Date) -> Bool {
        timestamp < retentionCutoff(retentionDays: retentionDays, now: now)
    }

    // MARK: - Reading

    /// All reads in `body` see the same state, whatever another process stores meanwhile. Can be nested. Nothing may be
    /// written inside.
    func snapshot<T>(_ body: () -> T) -> T {
        guard let db, !inSnapshot else { return body() }
        do { try db.execute("BEGIN") } catch { loadError = error; return body() }
        inSnapshot = true
        defer {
            inSnapshot = false
            try? db.execute("COMMIT")
        }
        return body()
    }

    /// A failed read is reported through `loadError`, which stops the next refresh from writing.
    private func read(_ sql: String, _ values: [Any?] = [], _ body: (SQLiteDB.Row) throws -> Bool) {
        guard let db else { return }
        do { try db.each(sql, values, body) } catch { loadError = error }
    }

    private func name(_ row: SQLiteDB.Row, _ column: Int32) -> String? {
        guard !row.isNull(column) else { return nil }
        let id = row.int(column)
        if let text = names[id] { return text }
        var text: String?
        read("SELECT text FROM names WHERE id = ?", [id]) { text = $0.string(0); return false }
        names[id] = text
        return text
    }

    /// `sourcePath` is only in the ledger: nothing reads it back, and it is the only long, many-valued text.
    private static let columns = """
        id, time, provider, account, project, projectName, model, kind, input, output, cacheRead, cacheWrite5m, \
        cacheWrite1h, cacheWriteUnknown, cost, speed
        """

    private func event(_ row: SQLiteDB.Row) -> UsageEvent {
        UsageEvent(id: row.string(0) ?? "", providerId: name(row, 2) ?? "", accountId: name(row, 3),
                   projectId: name(row, 4), projectName: name(row, 5), modelId: name(row, 6),
                   timestamp: Date(timeIntervalSince1970: row.double(1)),
                   tokens: TokenBreakdown(input: row.int(8), output: row.int(9), cacheRead: row.int(10),
                                          cacheWrite5m: row.int(11), cacheWrite1h: row.int(12),
                                          cacheWriteUnknown: row.int(13)),
                   sourceKind: name(row, 7) ?? "", providerCostUSD: row.isNull(14) ? nil : row.double(14),
                   speed: name(row, 15))
    }

    public func containsEvent(id: String) -> Bool {
        var found = false
        read("SELECT 1 FROM events WHERE id = ?1 UNION ALL SELECT 1 FROM unreadable WHERE id = ?1", [id]) { _ in found = true; return false }
        return found
    }

    /// Number of full or partial walks over the events (tests count them).
    var forEachEventWalkCount = 0

    /// Calls `body` for each event in `[interval.start, interval.end)`, oldest first. `modelContaining` keeps
    /// only models whose id contains that text (ASCII letters in any case).
    public func forEachEvent(in interval: DateInterval, providerId: String? = nil, modelContaining: String? = nil,
                             _ body: (UsageEvent) -> Void) {
        forEachEventWalkCount += 1
        var values: [Any?] = [interval.start.timeIntervalSince1970, interval.end.timeIntervalSince1970]
        if let providerId { values.append(providerId) }
        if let modelContaining { values.append(modelContaining) }
        read("SELECT \(Self.columns) FROM events WHERE time >= ? AND time < ?"
             + (providerId == nil ? "" : " AND provider = (SELECT id FROM names WHERE text = ?)")
             + (modelContaining == nil ? "" : " AND model IN (SELECT id FROM names WHERE instr(lower(text), lower(?)) > 0)")
             + " ORDER BY time, seq", values) { row in
            autoreleasepool { body(event(row)) }
            return true
        }
    }

    public func newestEvent(providerId: String? = nil) -> UsageEvent? {
        var newest: UsageEvent?
        read("SELECT \(Self.columns) FROM events"
             + (providerId == nil ? "" : " WHERE provider = (SELECT id FROM names WHERE text = ?)")
             + " ORDER BY time DESC, seq DESC LIMIT 1", providerId.map { [$0] } ?? []) { newest = event($0); return false }
        return newest
    }

    public var oldestTimestamp: Date? {
        var oldest: Date?
        read("SELECT time FROM events ORDER BY time LIMIT 1") { oldest = Date(timeIntervalSince1970: $0.double(0)); return false }
        return oldest
    }

    public func totals(in interval: DateInterval, providerId: String? = nil) -> TokenBreakdown {
        var acc = TokenBreakdown.zero
        forEachEvent(in: interval, providerId: providerId) { acc = acc + $0.tokens }
        return acc
    }

    // MARK: - v3.3 shared logical retained view(design RAM_P0B_RETENTION §1;#50 R-retention
    // 單一 predicate 的延伸)。retention 是 shared LOGICAL visibility contract:
    // event 對產品可觀測 usage 可見 iff timestamp ≥ cutoff(`< cutoff` expired、`== cutoff` KEPT,
    // 與 isExpired / compact 丟棄條件逐字同義)。physical removal 降格為 housekeeping。
    // 禁止任何 consumer 自算 cutoff —— 一律經此三個 API。

    /// retained window = [cutoff, now]。
    public static func retainedInterval(retentionDays: Int, now: Date = Date()) -> DateInterval {
        DateInterval(start: retentionCutoff(retentionDays: retentionDays, now: now), end: now)
    }

    /// 把任意查詢區間的起點 clamp 進 retained window(end 不動;全區間過期 → 空區間)。
    public static func clampToRetained(_ interval: DateInterval, retentionDays: Int,
                                       now: Date = Date()) -> DateInterval {
        let cutoff = retentionCutoff(retentionDays: retentionDays, now: now)
        let start = max(interval.start, cutoff)
        return DateInterval(start: start, end: max(interval.end, start))
    }

    /// Newest event that is still inside the retention period (nil = the product shows "no data").
    public func newestRetainedEvent(providerId: String? = nil, retentionDays: Int, now: Date = Date()) -> UsageEvent? {
        newestEvent(providerId: providerId).flatMap {
            Self.isExpired($0.timestamp, retentionDays: retentionDays, now: now) ? nil : $0
        }
    }

    /// 尾隨窗口的燃燒率(tokens/小時)。
    public func burnRatePerHour(providerId: String? = nil, window: TimeInterval = 3600, now: Date = Date()) -> Double {
        let interval = DateInterval(start: now.addingTimeInterval(-window), end: now)
        let total = totals(in: interval, providerId: providerId).total
        return Double(total) / (window / 3600)
    }

    public func hourlyBuckets(in interval: DateInterval, calendar: Calendar = .current) -> [HourBucket] {
        struct Acc {
            var breakdown = TokenBreakdown.zero
            var byProvider: [String: Int] = [:]
            var byProject: [String: Int] = [:]
        }
        var buckets: [Date: Acc] = [:]
        forEachEvent(in: interval) { e in
            let comps = calendar.dateComponents([.year, .month, .day, .hour], from: e.timestamp)
            guard let hourStart = calendar.date(from: comps) else { return }
            var acc = buckets[hourStart] ?? Acc()
            acc.breakdown = acc.breakdown + e.tokens
            acc.byProvider[e.providerId, default: 0] += e.tokens.total
            acc.byProject[e.projectName ?? "(unknown)", default: 0] += e.tokens.total
            buckets[hourStart] = acc
        }
        return buckets.keys.sorted().map { start in
            let acc = buckets[start]!
            return HourBucket(start: start,
                              tokens: acc.breakdown.total,
                              byProvider: acc.byProvider,
                              breakdown: acc.breakdown,
                              topProject: acc.byProject.max { $0.value < $1.value }?.key)
        }
    }

    /// 依行事曆本地日聚合事件(hourlyBuckets 的日粒度版本);只回傳有用量的日、依日升序。
    /// 熱圖需要含零用量的日,由呼叫端在日期範圍上逐日查表補零。
    public func dailyBuckets(in interval: DateInterval, calendar: Calendar = .current,
                             pricing: PricingRegistry? = nil) -> [DayBucket] {
        struct Acc {
            var tokens = 0
            var byProvider: [String: Int] = [:]
            var byProject: [String: Int] = [:]
            var byModel: [String: Int] = [:]
            var cost = CostResult.zero
        }
        var buckets: [Date: Acc] = [:]
        forEachEvent(in: interval) { e in
            let day = calendar.startOfDay(for: e.timestamp)
            var acc = buckets[day] ?? Acc()
            acc.tokens += e.tokens.total
            acc.byProvider[e.providerId, default: 0] += e.tokens.total
            acc.byProject[e.projectName ?? "(unknown)", default: 0] += e.tokens.total
            // topModel 只自**歸屬**模型選出(§5):nil-model 事件不參與、也不再合成 "unknown" 字串;
            // 字面 "unknown" 是真實模型仍計入。無歸屬模型時 topModel = nil(絕不合成)。
            if let mid = e.modelId { acc.byModel[mid, default: 0] += e.tokens.total }
            if let pricing { acc.cost = acc.cost + pricing.cost(of: e) }   // 逐筆累加 ≡ cost(of: [events])
            buckets[day] = acc
        }
        return buckets.keys.sorted().map { day in
            let acc = buckets[day]!
            return DayBucket(day: day, tokens: acc.tokens, byProvider: acc.byProvider,
                             topProject: acc.byProject.max { $0.value < $1.value }?.key,
                             topModel: acc.byModel.max { $0.value < $1.value }?.key,
                             cost: acc.cost)
        }
    }

    /// 使用連續天數(current + longest)。以「有事件的本地日」集合計算;
    /// 相鄰判斷用日差(對 DST 安全),current 允許今天尚未使用時以昨天結尾。
    /// v3.3 §1 consumer 接線:迭代綁 retained window 的 streak(呼叫端傳
    /// `retainedInterval(retentionDays:now:)`;forEachEvent 對區間半開 [start,end),
    /// 故 end 直傳 now 時「此刻整秒」事件不計 —— streak 以日為粒度,無影響)。
    public func usageStreak(in interval: DateInterval, now: Date = Date(),
                            calendar: Calendar = .current) -> UsageStreak {
        var days = Set<Date>()
        forEachEvent(in: interval) { days.insert(calendar.startOfDay(for: $0.timestamp)) }
        return Self.streak(fromDays: days, now: now, calendar: calendar)
    }

    private static func streak(fromDays days: Set<Date>, now: Date, calendar: Calendar) -> UsageStreak {
        guard !days.isEmpty else { return UsageStreak(current: 0, longest: 0) }

        let sorted = days.sorted()
        var longest = 1, run = 1
        if sorted.count > 1 {
            for i in 1..<sorted.count {
                if calendar.dateComponents([.day], from: sorted[i - 1], to: sorted[i]).day == 1 {
                    run += 1
                    longest = max(longest, run)
                } else {
                    run = 1
                }
            }
        }

        let today = calendar.startOfDay(for: now)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today) ?? today
        var cursor: Date
        if days.contains(today) { cursor = today }
        else if days.contains(yesterday) { cursor = yesterday }
        else { return UsageStreak(current: 0, longest: longest) }

        var current = 0
        while days.contains(cursor) {
            current += 1
            guard let prev = calendar.date(byAdding: .day, value: -1, to: cursor) else { break }
            cursor = prev
        }
        return UsageStreak(current: current, longest: longest)
    }

    public func projectSummaries(in interval: DateInterval, pricing: PricingRegistry) -> [ProjectSummary] {
        projectAggregation(in: interval, pricing: pricing, collectModels: false).projects
    }

    /// Usage-M2b(§3/§10):與 `projectSummaries` **同一趟 walk** 同時產出 per-project 的模型明細
    /// `projectModels`,鍵與 `projectSummaries` 逐字相同(`projectId ?? "(unknown project)"`),
    /// 故與 `projects` 1:1 對齊(INV-2/INV-6)。**不新增任何 page-build walk、不保留 `UsageEvent`**。
    /// token/cost 語意沿用 M2a 的共用 `modelRows` 建構器;明細列以 §9.3 的**跨 provider 全序**
    /// `projectDrilldownOrder` 排好後交付,popover 純顯示、零重掃、零 coordinator lookup。
    public func projectSummariesWithModels(in interval: DateInterval, pricing: PricingRegistry)
        -> (projects: [ProjectSummary], projectModels: [String: [ModelUsageSummary]]) {
        projectAggregation(in: interval, pricing: pricing, collectModels: true)
    }

    /// 共用單趟聚合核心。`collectModels == false`(report / dashboard-topProjects / M0-3 tests):
    /// 不做**新增的 M2b** per-model 累加(`Acc.models` 與回傳 `projectModels` 保持空 dict —— Swift 空字典在
    /// 首次插入前不配置堆積,成本可略);legacy `acc.modelTokens`(供 topModel,非 M2b)照舊累加 —— 整體行為
    /// 與舊 `projectSummaries` 逐字等價。
    /// `true`(僅 `projectPage`):額外把 M2b 明細折入**同一趟** `forEachEvent`(§3/§10 M1)。
    private func projectAggregation(in interval: DateInterval, pricing: PricingRegistry, collectModels: Bool)
        -> (projects: [ProjectSummary], projectModels: [String: [ModelUsageSummary]]) {
        // 單趟累加(取代「分組保留整組事件再各自 reduce」):All time 下不再把 9 萬+ 筆
        // 複製進 per-project 陣列;成本逐筆累加 ≡ cost(of: [events])(定義即 reduce)。
        struct Acc {
            var tokens = TokenBreakdown.zero
            var cost = CostResult.zero
            var modelTokens: [String: Int] = [:]
            var providers: Set<String> = []
            var lastActive: Date?
            var lastProjectName: String??   // 語意同舊 group.last?.projectName(最後一筆,可為 nil)
            // M2b:per (provider, attribution) 的完整 breakdown + cost。僅 collectModels 時累加,
            // 且**不保留事件**(compact accumulator,守 RAM P0 的 no-copy 性質)。
            var models: [ModelAttributionKey: (tokens: TokenBreakdown, cost: CostResult)] = [:]
        }
        var periodTotal = 0
        var groups: [String: Acc] = [:]
        forEachEvent(in: interval) { e in
            periodTotal += e.tokens.total
            let ec = pricing.cost(of: e)                    // 每筆只算一次,供 project 與 per-model 共用(不重複計價)
            let pkey = e.projectId ?? "(unknown project)"
            var acc = groups[pkey] ?? Acc()
            acc.tokens = acc.tokens + e.tokens
            acc.cost = acc.cost + ec
            // topModel 只自**歸屬**模型選出(§5):nil-model 不參與、不合成 "unknown";nil when none。
            if let mid = e.modelId { acc.modelTokens[mid, default: 0] += e.tokens.total }
            if collectModels {
                // nil modelId → .unattributed;字面 "unknown"/"" 保留為精確 .model(id:)(§5,不合併);
                // 成對雜湊鍵不串接分隔符(同 modelSummaries)。
                let mkey = ModelAttributionKey(providerId: e.providerId,
                                               attribution: e.modelId.map { ModelAttribution.model(id: $0) } ?? .unattributed)
                var m = acc.models[mkey] ?? (.zero, .zero)
                m.tokens = m.tokens + e.tokens
                m.cost = m.cost + ec
                acc.models[mkey] = m
            }
            acc.providers.insert(e.providerId)
            acc.lastActive = max(acc.lastActive ?? .distantPast, e.timestamp)
            acc.lastProjectName = .some(e.projectName)
            groups[pkey] = acc
        }
        let denom = max(1, periodTotal)
        var projectModels: [String: [ModelUsageSummary]] = [:]
        let projects = groups.map { projectId, acc -> ProjectSummary in
            if collectModels {
                // 共用 M2a 建構器保 token/cost 語意(§4/M-DIVERGE);再套 §9.3 跨 provider 全序供 popover 直接顯示。
                projectModels[projectId] = Self.projectDrilldownOrder(Self.modelRows(from: acc.models))
            }
            return ProjectSummary(
                projectId: projectId,
                // 隱私:顯示名一律 basename 化(缺名或被塞入路徑時絕不外洩完整 cwd);
                // projectId 仍保留完整值供穩定分組。UI 與 HTML 皆消費此已淨化的 projectName。
                projectName: PrivacyRedaction.displayProjectName(projectName: acc.lastProjectName ?? nil, projectId: projectId),
                tokens: acc.tokens,
                cost: acc.cost,
                providers: acc.providers.sorted(),
                topModel: acc.modelTokens.max { $0.value < $1.value }?.key,
                lastActive: acc.lastActive,
                shareOfPeriod: Double(acc.tokens.total) / Double(denom)
            )
        }
        .sorted { $0.tokens.total > $1.tokens.total }
        return (projects, projectModels)
    }

    public func modelSummaries(in interval: DateInterval, pricing: PricingRegistry) -> [ModelUsageSummary] {
        var groups: [ModelAttributionKey: (tokens: TokenBreakdown, cost: CostResult)] = [:]
        forEachEvent(in: interval) { e in
            // nil modelId → .unattributed;字面 "unknown"/"" 保留為精確 .model(id:)(§5,不合併)。
            let key = ModelAttributionKey(providerId: e.providerId,
                                          attribution: e.modelId.map { ModelAttribution.model(id: $0) } ?? .unattributed)
            var acc = groups[key] ?? (.zero, .zero)
            acc.tokens = acc.tokens + e.tokens
            acc.cost = acc.cost + pricing.cost(of: e)
            groups[key] = acc
        }
        return Self.modelRows(from: groups)
    }

    /// 共用列建構器(§4):M2a 與 M2b 共**一份** token/cost 語意 + 決定性全序 —— 不得各自實作。
    /// M2a 餵 per-provider-global accumulator;M2b(後續)餵 per-project accumulator。
    static func modelRows(from groups: [ModelAttributionKey: (tokens: TokenBreakdown, cost: CostResult)]) -> [ModelUsageSummary] {
        let rows = groups.map {
            ModelUsageSummary(providerId: $0.key.providerId, attribution: $0.key.attribution,
                              tokens: $0.value.tokens, cost: $0.value.cost)
        }
        var providerTotals: [String: Int] = [:]
        for r in rows { providerTotals[r.providerId, default: 0] += r.tokens.total }
        // 全序(§2):provider 總量降序 → providerId 升序 → 組內 total 降序 → unattributed 殿後 →
        // exact modelId 升序。不依賴 dict 迭代序或不穩定排序(相同 key 已去重,故此序為全序)。
        return rows.sorted { a, b in
            let pa = providerTotals[a.providerId] ?? 0, pb = providerTotals[b.providerId] ?? 0
            if pa != pb { return pa > pb }
            if a.providerId != b.providerId { return a.providerId < b.providerId }
            if a.tokens.total != b.tokens.total { return a.tokens.total > b.tokens.total }
            let au = (a.modelId == nil), bu = (b.modelId == nil)   // 同 total 時 unattributed 殿後
            if au != bu { return !au }
            return (a.modelId ?? "") < (b.modelId ?? "")
        }
    }

    /// Usage-M2b 明細列的**跨 provider 全序**(§9.3,r2-corrected total order):M2b popover 是
    /// **跨 provider 的平面清單**,排序鍵必含 `providerId`,否則兩個不同 provider 的列(尤其兩個
    /// `.unattributed`)在同一 total 互撞、top-N 截斷不穩定。序 = `(−total, providerId,
    /// unattributedLast, exactModelIdOrEmpty)` —— **全序**(dict 迭代序不可靠,故必排;Swift 5 穩定排序
    /// 讓等鍵保持輸入序,但此鍵在同一 project 內對相異列即為嚴格全序,無等鍵)。與 M2a 的**組內**序
    /// (`modelRows`,已依 provider-total 分組)不同,故獨立一份 —— 不改動、不共用 M2a 的排序。
    public static func projectDrilldownOrder(_ rows: [ModelUsageSummary]) -> [ModelUsageSummary] {
        rows.sorted { a, b in
            if a.tokens.total != b.tokens.total { return a.tokens.total > b.tokens.total }   // −total
            if a.providerId != b.providerId { return a.providerId < b.providerId }           // providerId 升序(跨 provider tie-break)
            let au = (a.modelId == nil), bu = (b.modelId == nil)                              // 同 total/provider 時 unattributed 殿後
            if au != bu { return !au }
            return (a.modelId ?? "") < (b.modelId ?? "")                                      // exact modelId / "" 升序
        }
    }
}

public extension DateInterval {
    static func today(now: Date = Date(), calendar: Calendar = .current) -> DateInterval {
        let start = calendar.startOfDay(for: now)
        return DateInterval(start: start, end: now)
    }

    static func day(containing date: Date, calendar: Calendar = .current) -> DateInterval {
        let start = calendar.startOfDay(for: date)
        let next = calendar.date(byAdding: .day, value: 1, to: start)
            .map { calendar.startOfDay(for: $0) } ?? start.addingTimeInterval(86400)
        return DateInterval(start: start, end: next)
    }

    static func trailing(days: Int, now: Date = Date()) -> DateInterval {
        DateInterval(start: now.addingTimeInterval(-Double(days) * 86400), end: now)
    }
}
