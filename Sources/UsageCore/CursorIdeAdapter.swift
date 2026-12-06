import Foundation
import Darwin

/// The cache must return the old listing exactly; capture directory metadata before listing files so a concurrent change misses next time.
final class StructuredLogListingCache: @unchecked Sendable {
    private struct StatSnapshot {
        let mtime: timespec
        let ctime: timespec
        let device: dev_t
        let inode: ino_t
        let flags: UInt32
    }

    private struct DirectorySnapshot {
        let url: URL
        let stat: StatSnapshot
    }

    private struct FileSnapshot {
        let url: URL
        let size: Int64
        let stat: StatSnapshot
    }

    private struct Entry {
        let root: URL
        let dirs: [DirectorySnapshot]
        let files: [FileSnapshot]
    }

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private let coarseMtimeWindow: TimeInterval
    private(set) var fullWalks = 0

    init(coarseMtimeWindow: TimeInterval = 2) {
        self.coarseMtimeWindow = coarseMtimeWindow
    }

    func lookup(root: URL, listing: (URL) -> (files: [(url: URL, size: Int64)], complete: Bool)) -> [(url: URL, size: Int64)] {
        lock.lock()
        defer { lock.unlock() }

        let key = root.absoluteString
        if let entry = entries[key], entry.root == root, let hitFiles = hit(entry) {
            return hitFiles.map { file in
                var url = file.url
                url.removeAllCachedResourceValues()
                return (url: url, size: file.size)
            }
        }

        entries[key] = nil
        fullWalks += 1
        let captureStart = Date()
        var failed = false
        var dirs: [DirectorySnapshot] = []
        var capturedLogs: Set<String> = []
        if let rootStat = lstat(root), isDirectory(rootStat) {
            dirs.append(DirectorySnapshot(url: root, stat: snapshot(rootStat)))
            let fm = FileManager.default
            guard let enumerator = fm.enumerator(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [],
                errorHandler: { _, _ in failed = true; return true }
            ) else {
                failed = true
                return storeAndReturn(root: root, dirs: dirs, capturedLogs: capturedLogs, listing: listing(root), captureStart: captureStart, failed: failed)
            }
            for case let url as URL in enumerator {
                guard let st = lstat(url) else {
                    failed = true
                    continue
                }
                let isDir = isDirectory(st)
                if url.lastPathComponent.hasPrefix(".") {
                    if isDir { enumerator.skipDescendants() }
                    continue
                }
                if isHidden(st) { failed = true }
                if isDir {
                    dirs.append(DirectorySnapshot(url: url, stat: snapshot(st)))
                } else if isRegular(st), url.pathExtension == "log", CursorIdeAdapter.isStructuredLog(url) {
                    capturedLogs.insert(url.path)
                }
            }
        } else {
            failed = true
        }

        return storeAndReturn(root: root, dirs: dirs, capturedLogs: capturedLogs, listing: listing(root), captureStart: captureStart, failed: failed)
    }

    private func storeAndReturn(root: URL, dirs: [DirectorySnapshot], capturedLogs: Set<String>, listing: (files: [(url: URL, size: Int64)], complete: Bool), captureStart: Date, failed: Bool) -> [(url: URL, size: Int64)] {
        let files = listing.files.filter { CursorIdeAdapter.isStructuredLog($0.url) }
        let fileSnapshots = files.compactMap { file -> FileSnapshot? in
            guard let st = lstat(file.url), isRegular(st), !isHidden(st) else { return nil }
            return FileSnapshot(url: file.url, size: file.size, stat: snapshot(st))
        }
        let cutoff = captureStart.timeIntervalSince1970 - coarseMtimeWindow
        let oldEnough = dirs.allSatisfy {
            Double($0.stat.mtime.tv_sec) + Double($0.stat.mtime.tv_nsec) / 1e9 < cutoff
        }
        // A log seen by the capture walk but missing from the listing (e.g. hidden in between) would never be
        // re-checked on a hit, so only store a capture whose structured logs match the listing exactly.
        let consistent = Set(files.map { $0.url.path }) == capturedLogs
        if !failed && listing.complete && fileSnapshots.count == files.count && oldEnough && consistent {
            entries[root.absoluteString] = Entry(root: root, dirs: dirs, files: fileSnapshots)
        }
        return files
    }

    private func hit(_ entry: Entry) -> [(url: URL, size: Int64)]? {
        for dir in entry.dirs {
            guard let current = lstat(dir.url), isDirectory(current), !isHidden(current), sameIdentity(current, dir.stat),
                  sameTime(current.st_mtimespec, dir.stat.mtime), sameTime(current.st_ctimespec, dir.stat.ctime) else { return nil }
        }
        var files: [(url: URL, size: Int64)] = []
        for file in entry.files {
            guard let current = lstat(file.url), isRegular(current), !isHidden(current), sameIdentity(current, file.stat) else { return nil }
            files.append((url: file.url, size: Int64(current.st_size)))
        }
        return files
    }

    private func lstat(_ url: URL) -> stat? {
        var result = stat()
        let status: Int32 = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return Darwin.lstat(path, &result)
        }
        return status == 0 ? result : nil
    }

    private func snapshot(_ st: stat) -> StatSnapshot {
        StatSnapshot(mtime: st.st_mtimespec, ctime: st.st_ctimespec, device: st.st_dev, inode: st.st_ino, flags: st.st_flags)
    }

    private func sameIdentity(_ st: stat, _ saved: StatSnapshot) -> Bool { st.st_dev == saved.device && st.st_ino == saved.inode }
    private func sameTime(_ lhs: timespec, _ rhs: timespec) -> Bool { lhs.tv_sec == rhs.tv_sec && lhs.tv_nsec == rhs.tv_nsec }
    private func isDirectory(_ st: stat) -> Bool { (st.st_mode & S_IFMT) == S_IFDIR }
    private func isRegular(_ st: stat) -> Bool { (st.st_mode & S_IFMT) == S_IFREG }
    private func isHidden(_ st: stat) -> Bool { (st.st_flags & UInt32(UF_HIDDEN)) != 0 }
}

/// Reads Cursor IDE usage from:
/// 1. `~/Library/Application Support/Cursor/logs/**/anysphere.cursor-always-local/Cursor Structured Logs*.log`
/// 2. `~/.grok/agent-host-daemon/daemon.log` (Molten / 3.33+ agent host; token lines use `meta={…}` not JSON)
///
/// Only lines with `Setting token details for client token ring` and (structured logs only)
/// `cursor_agent_exec.startup.workspace_paths` are decoded. Message bodies, chat DBs, and credentials are never read.
///
/// Each token-ring line is one model request (`usedTokens` = input + output against the context window), so
/// each line becomes one event; `inputTokens` includes cached tokens, which are split out as cache read/write.
public struct CursorIdeAdapter: ProviderAdapter {
    public let providerId = "cursor-ide"
    public var reportedLimitCapability: ReportedLimitCapability { .notProvided }
    public var historyModel: ProviderHistoryModel { .rebuildableHistory }
    public let displayName = "Cursor"

    private let candidateRoots: [URL]
    private let agentHostLogFile: URL?
    private let listingCache: StructuredLogListingCache

    public var roots: [URL] {
        candidateRoots.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Molten usage appends to a single shared file — file-level FSEvents, not only the logs tree.
    public var watchFiles: [URL] {
        guard let host = agentHostLogFile else { return [] }
        return [host]
    }

    /// Scan-state key written by a removed cross-source dedupe; dropped on refresh.
    static let legacyCrossSourceStateKey = "$cursor-ide.crossSourceDedupe"

    /// - Parameters:
    ///   - logRoots: Structured-log directory root(s). When nil, uses Application Support Cursor logs (or `CURSOR_LOGS`).
    ///   - agentHostLogFile: Explicit Molten daemon log path for tests; when nil and `includeDefaultAgentHostLog`,
    ///     uses `CURSOR_AGENT_HOST_LOG` or `~/.grok/agent-host-daemon/daemon.log`.
    ///   - includeDefaultAgentHostLog: When false, never scans the default Molten log (unit tests with temp structured logs).
    public init(logRoots: [URL]? = nil, agentHostLogFile: URL? = nil, includeDefaultAgentHostLog: Bool = true) {
        self.init(logRoots: logRoots, agentHostLogFile: agentHostLogFile,
                  includeDefaultAgentHostLog: includeDefaultAgentHostLog, listingCache: StructuredLogListingCache())
    }

    init(logRoots: [URL]? = nil, agentHostLogFile: URL? = nil, includeDefaultAgentHostLog: Bool = true,
         listingCache: StructuredLogListingCache) {
        self.listingCache = listingCache
        let home = FileManager.default.homeDirectoryForCurrentUser
        if let logRoots {
            self.candidateRoots = logRoots
        } else if let custom = ProcessInfo.processInfo.environment["CURSOR_LOGS"],
                  !custom.isEmpty {
            self.candidateRoots = [URL(fileURLWithPath: custom, isDirectory: true)]
        } else {
            self.candidateRoots = [
                home.appendingPathComponent("Library/Application Support/Cursor/logs", isDirectory: true),
            ]
        }
        if let agentHostLogFile {
            self.agentHostLogFile = agentHostLogFile
        } else if includeDefaultAgentHostLog {
            self.agentHostLogFile = Self.defaultAgentHostLogURL(home: home)
        } else {
            self.agentHostLogFile = nil
        }
    }

    static func defaultAgentHostLogURL(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        if let custom = ProcessInfo.processInfo.environment["CURSOR_AGENT_HOST_LOG"],
           !custom.isEmpty {
            return URL(fileURLWithPath: custom, isDirectory: false)
        }
        return home.appendingPathComponent(".grok/agent-host-daemon/daemon.log", isDirectory: false)
    }

    static func builtinRoots(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [(url: URL, label: String)] {
        let agentURL = defaultAgentHostLogURL(home: home)
        let agentLabel: String = {
            if let custom = ProcessInfo.processInfo.environment["CURSOR_AGENT_HOST_LOG"],
               !custom.isEmpty { return custom }
            return "~/.grok/agent-host-daemon/daemon.log"
        }()
        return [
            (home.appendingPathComponent("Library/Application Support/Cursor/logs", isDirectory: true),
             "~/Library/Application Support/Cursor/logs"),
            (agentURL, agentLabel),
        ]
    }

    private var disclosureCandidates: [URL] {
        var list = candidateRoots
        if let host = agentHostLogFile { list.append(host) }
        return list
    }

    private func disclosureSelectedRoot(structuredActive: Bool) -> URL? {
        if structuredActive, let root = roots.first { return root }
        if let host = agentHostLogFile, FileManager.default.fileExists(atPath: host.path) { return host }
        return roots.first
    }

    public func detectAvailability() -> ProviderAvailability {
        let hasStructured = roots.contains { hasStructuredLog(under: $0) }
        let disclosure = RootDisclosure.classify(selectedRoot: disclosureSelectedRoot(structuredActive: hasStructured),
                                                 candidates: disclosureCandidates,
                                                 builtin: Self.builtinRoots())
        let hasAgentHost = agentHostLogFile.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        guard hasStructured || hasAgentHost else {
            if roots.isEmpty, agentHostLogFile == nil {
                return ProviderAvailability(available: false,
                                            detail: "Cursor logs directory not found",
                                            disclosure: disclosure)
            }
            return ProviderAvailability(available: false,
                                        detail: "no Cursor structured logs or agent-host daemon log found",
                                        disclosure: disclosure)
        }
        let detail: String = switch (hasStructured, hasAgentHost) {
        case (true, true): "found structured Cursor logs and Molten agent-host log"
        case (true, false): "found structured Cursor logs"
        case (false, true): "found Molten agent-host log"
        case (false, false): "found Cursor usage sources"
        }
        return ProviderAvailability(available: true, detail: detail, disclosure: disclosure)
    }

    public func diagnosticSources() -> [DiagnosticSourceDescriptor] {
        var out: [DiagnosticSourceDescriptor] = []
        if let root = candidateRoots.first {
            out.append(DiagnosticSourceDescriptor(id: .cursorStructuredLogs, url: root))
        }
        if let host = agentHostLogFile {
            out.append(DiagnosticSourceDescriptor(id: .cursorAgentHostLog, url: host))
        }
        return out
    }

    public func explainDataSources() -> String {
        """
        Reads Cursor IDE structured logs (Cursor Structured Logs*.log) under ~/Library/Application Support/Cursor/logs \
        and, on Molten builds, ~/.grok/agent-host-daemon/daemon.log — only token-ring metadata \
        (input/output/cache token counts, model name, timestamp) and workspace path announcements on structured logs. \
        Chat transcripts, store.db, and Application Support credentials are never parsed. \
        Each token-ring line is counted as one model request. No local subscription usage-percent source is read.
        """
    }

    public func explainRequiredPermissions() -> String {
        """
        Read-only access to ~/Library/Application Support/Cursor/logs (or CURSOR_LOGS when set) and \
        ~/.grok/agent-host-daemon/daemon.log (or CURSOR_AGENT_HOST_LOG). Needed to attribute Cursor IDE token usage \
        per workspace and model. No credentials are read and nothing is uploaded.
        """
    }

    public func refreshUsage(state: ScanState) throws -> (AdapterRefreshResult, ScanState) {
        var newState = state
        var events: [UsageEvent] = []
        var parseErrors = 0
        var scanned = 0
        var structuredFileCount = 0
        var complete = true
        let decoder = JSONDecoder()

        if !roots.isEmpty {
            for root in roots {
                let files = structuredLogFiles(under: root)
                structuredFileCount += files.count
                for (url, size) in files {
                    let key = url.path
                    let mark = state.files[key]
                    if let mark, mark.size == size, mark.offset == size { continue }
                    scanned += 1

                    var ctx = FileContext(from: (mark?.offset ?? 0) <= size ? mark?.context : nil)
                    let startOffset = (mark != nil && mark!.offset <= size) ? mark!.offset : 0
                    do {
                        let newOffset = try StructuredLogScanner.scan(
                            url: url, from: startOffset,
                            quickFilters: ["Setting token details", "startup.workspace_paths"]
                        ) { hit in
                            Self.handleStructuredLine(hit, decoder: decoder, sourcePath: url.path, ctx: &ctx, events: &events, parseErrors: &parseErrors)
                        }
                        newState.files[key] = FileScanMark(offset: newOffset, size: size, context: ctx.serialized())
                    } catch {
                        parseErrors += 1
                        complete = false
                    }
                }
            }
        }

        let agentHostPresent = agentHostLogFile.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        if structuredFileCount == 0, !agentHostPresent {
            complete = false
        }

        if let hostURL = agentHostLogFile, FileManager.default.fileExists(atPath: hostURL.path) {
            let key = hostURL.path
            // Not `URL.resourceValues`: it caches on the URL instance, and this adapter (and its URL) lives
            // for the whole app session, so the daemon log would look frozen at its first-seen size.
            let attrs = try? FileManager.default.attributesOfItem(atPath: hostURL.path)
            let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
            // A rotated/replaced log is a new file (new inode): its saved offset means nothing, read it from 0.
            let inode = (attrs?[.systemFileNumber] as? NSNumber).map { String($0.uint64Value) }
            let savedInode = state.files[key]?.context?["inode"]
            let mark = Self.daemonMarkStillApplies(savedInode: savedInode, currentInode: inode) ? state.files[key] : nil
            if attrs == nil {
                parseErrors += 1
                complete = false
            } else if var unchanged = mark, unchanged.size == size, unchanged.offset == size {
                // Nothing new to read; still record the inode on marks saved before inode tracking.
                if savedInode == nil, let inode {
                    unchanged.context = (unchanged.context ?? [:]).merging(["inode": inode]) { $1 }
                    newState.files[key] = unchanged
                }
            } else {
                scanned += 1
                var ctx = FileContext(from: (mark?.offset ?? 0) <= size ? mark?.context : nil)
                let startOffset = (mark != nil && mark!.offset <= size) ? mark!.offset : 0
                do {
                    let newOffset = try StructuredLogScanner.scan(
                        url: hostURL, from: startOffset,
                        quickFilters: ["Setting token details for client token ring"]
                    ) { hit in
                        Self.handleAgentHostLine(hit, sourcePath: hostURL.path, ctx: &ctx,
                                                 events: &events, parseErrors: &parseErrors)
                    }
                    var context = ctx.serialized()
                    if let keep = Self.inodeToStore(current: inode, saved: savedInode) { context["inode"] = keep }
                    newState.files[key] = FileScanMark(offset: newOffset, size: size, context: context)
                } catch {
                    parseErrors += 1
                    complete = false
                }
            }
        }

        newState.files[Self.legacyCrossSourceStateKey] = nil

        return (AdapterRefreshResult(events: events, rateLimits: [], scannedFiles: scanned,
                                     parseErrors: parseErrors,
                                     completeness: (complete && parseErrors == 0) ? .complete
                                     : .incomplete("some sources unreadable or unparsable")),
                newState)
    }

    /// `cu:<file stem>:<byte offset>`: depends only on the file, never on scan state, so any re-read reproduces
    /// the ids the ledger already holds. Cursor's log names carry a timestamp and random suffix, so stems are unique.
    static func structuredEventId(sourcePath: String, byteOffset: Int64) -> String {
        let stem = URL(fileURLWithPath: sourcePath).deletingPathExtension().lastPathComponent
        return "cu:\(stem):\(byteOffset)"
    }

    /// Keep the last known inode when the current one cannot be read.
    static func inodeToStore(current: String?, saved: String?) -> String? { current ?? saved }

    /// A saved daemon.log mark is discarded only when both inodes are known and differ.
    static func daemonMarkStillApplies(savedInode: String?, currentInode: String?) -> Bool {
        guard let savedInode, let currentInode else { return true }
        return savedInode == currentInode
    }

    static func epochMilliseconds(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000).rounded())
    }

    // MARK: - discovery

    static func isStructuredLog(_ url: URL) -> Bool {
        url.path.contains("anysphere.cursor-always-local")
            && url.lastPathComponent.contains("Cursor Structured Logs")
            && url.pathExtension == "log"
    }

    func structuredLogFiles(under root: URL) -> [(url: URL, size: Int64)] {
        listingCache.lookup(root: root) { root in
            JSONLScanner.listFiles(root: root, pathExtension: "log")
        }
    }

    func hasStructuredLog(under root: URL) -> Bool {
        JSONLScanner.containsFile(root: root, pathExtension: "log", where: Self.isStructuredLog)
    }

    // MARK: - parse

    struct FileContext {
        var model: String?
        var projectId: String?
        var projectName: String?

        init(from dict: [String: String]?) {
            guard let dict else { return }
            model = dict["model"]
            projectId = dict["projectId"]
            projectName = dict["projectName"]
        }

        func serialized() -> [String: String] {
            var d: [String: String] = [:]
            if let model { d["model"] = model }
            if let projectId { d["projectId"] = projectId }
            if let projectName { d["projectName"] = projectName }
            return d
        }
    }

    /// Narrow JSON envelope — only fields needed for routing; `metadata` decoded separately.
    struct LogEnvelope: Decodable {
        let message: String?
    }

    struct TokenRingMetadata: Decodable {
        let modelName: String?
        let inputTokens: String?
        let outputTokens: String?
        let cacheReadTokens: String?
        let cacheWriteTokens: String?
        let workspacePaths: String?
    }

    static func handleStructuredLine(_ hit: StructuredLogScanner.LineHit, decoder: JSONDecoder, sourcePath: String,
                                     ctx: inout FileContext, events: inout [UsageEvent], parseErrors: inout Int) {
        guard let ts = parseStructuredLogTimestamp(hit.data) else { return }
        guard let jsonStart = hit.data.firstIndex(of: UInt8(ascii: "{")) else { return }
        let jsonData = Data(hit.data[jsonStart...])
        guard let envelope = try? decoder.decode(LogEnvelope.self, from: jsonData),
              let message = envelope.message else { return }

        if message == "cursor_agent_exec.startup.workspace_paths" {
            if let meta = try? decoder.decode(WrappedMetadata.self, from: jsonData),
               let path = firstWorkspacePath(from: meta.metadata?.workspacePaths) {
                ctx.projectId = path
                ctx.projectName = URL(fileURLWithPath: path).lastPathComponent
            }
            return
        }

        guard message == "Setting token details for client token ring" else { return }

        struct Wrapped: Decodable {
            let metadata: TokenRingMetadata?
        }
        guard let wrapped = try? decoder.decode(Wrapped.self, from: jsonData),
              let meta = wrapped.metadata else {
            parseErrors += 1
            return
        }
        emitRequest(meta: meta, timestamp: ts, sourcePath: sourcePath, sourceKind: "cursor-structured-log",
                    id: structuredEventId(sourcePath: sourcePath, byteOffset: hit.byteOffset),
                    ctx: &ctx, events: &events)
    }

    static func handleAgentHostLine(_ hit: StructuredLogScanner.LineHit, sourcePath: String,
                                    ctx: inout FileContext, events: inout [UsageEvent], parseErrors: inout Int) {
        // Every hit passed the token-ring quick filter, so a line we cannot read is a lost request: report it.
        guard let line = String(data: hit.data, encoding: .utf8),
              let ts = parseAgentHostLogTimestamp(hit.data) else {
            parseErrors += 1
            return
        }
        guard line.contains("Setting token details for client token ring") else { return }
        guard let fields = parseAgentHostMeta(line) else {
            parseErrors += 1
            return
        }
        let meta = TokenRingMetadata(
            modelName: fields["modelName"],
            inputTokens: fields["inputTokens"],
            outputTokens: fields["outputTokens"],
            cacheReadTokens: fields["cacheReadTokens"],
            cacheWriteTokens: fields["cacheWriteTokens"],
            workspacePaths: nil
        )
        // One shared, never-renamed file: the byte offset alone repeats after truncation/rotation and the
        // ledger drops a repeated id, so the line's own timestamp is part of the id.
        emitRequest(meta: meta, timestamp: ts, sourcePath: sourcePath, sourceKind: "cursor-agent-host-log",
                    id: "cu:daemon:\(epochMilliseconds(ts)):\(hit.byteOffset)", ctx: &ctx, events: &events)
    }

    /// One token-ring line = one model request. `inputTokens` is the whole prompt (cached tokens included),
    /// so uncached input = input − cacheRead − cacheWrite; output and cache counts are per request.
    private static func emitRequest(meta: TokenRingMetadata, timestamp: Date, sourcePath: String, sourceKind: String,
                                    id: String, ctx: inout FileContext, events: inout [UsageEvent]) {
        if let model = meta.modelName, !model.isEmpty { ctx.model = model }
        let tokens = requestTokens(input: parseInt(meta.inputTokens), output: parseInt(meta.outputTokens),
                                   cacheRead: parseInt(meta.cacheReadTokens),
                                   cacheWrite: parseInt(meta.cacheWriteTokens))
        guard tokens.total > 0 else { return }
        events.append(UsageEvent(
            id: id,
            providerId: "cursor-ide",
            projectId: ctx.projectId,
            projectName: ctx.projectName,
            modelId: ctx.model,
            timestamp: timestamp,
            tokens: tokens,
            sourceKind: sourceKind,
            sourcePath: sourcePath
        ))
    }

    static func requestTokens(input: Int, output: Int, cacheRead: Int, cacheWrite: Int) -> TokenBreakdown {
        TokenBreakdown(input: max(0, input - cacheRead - cacheWrite), output: output,
                       cacheRead: cacheRead, cacheWriteUnknown: cacheWrite)
    }

    struct WrappedMetadata: Decodable {
        let metadata: TokenRingMetadata?
    }

    static func parseInt(_ raw: String?) -> Int {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return 0 }
        guard let value = Int(raw) else {
            // All digits but too large for Int: saturate instead of silently counting 0.
            return raw.allSatisfy({ $0.isASCII && $0.isNumber }) ? maxTokenCount : 0
        }
        return min(max(value, 0), maxTokenCount)
    }

    static let maxTokenCount = 1_000_000_000_000

    static func firstWorkspacePath(from jsonArrayString: String?) -> String? {
        guard let raw = jsonArrayString?.data(using: .utf8),
              let arr = try? JSONSerialization.jsonObject(with: raw) as? [String],
              let first = arr.first?.trimmingCharacters(in: .whitespacesAndNewlines),
              !first.isEmpty else { return nil }
        return first
    }

    // MARK: - Agent host meta (`meta={key: "str", key2: 42}` — not JSON)

    static func parseAgentHostMeta(_ line: String) -> [String: String]? {
        guard let metaStart = line.range(of: "meta={")?.upperBound else { return nil }
        let slice = line[metaStart...]
        guard let end = matchingBraceEnd(in: slice) else { return nil }
        let body = String(slice[..<end])
        let keys: Set<String> = ["modelName", "inputTokens", "outputTokens", "cacheReadTokens", "cacheWriteTokens"]
        var out: [String: String] = [:]
        for (key, value) in topLevelMetaPairs(body) where keys.contains(key) && out[key] == nil {
            out[key] = value
        }
        guard out["inputTokens"] != nil || out["outputTokens"] != nil else { return nil }
        return out
    }

    /// Splits `key: "str", key2: 42` at top-level commas, skipping commas and text inside quoted values,
    /// so a key name that appears inside a string value is never read as a field.
    static func topLevelMetaPairs(_ body: String) -> [(String, String)] {
        var pairs: [(String, String)] = []
        var field = ""
        var inQuote = false
        var escaped = false
        func flush() {
            if let colon = field.firstIndex(of: ":") {
                let key = field[..<colon].trimmingCharacters(in: .whitespaces)
                var value = field[field.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") {
                    value = String(value.dropFirst().dropLast())
                } else if value.isEmpty || !value.allSatisfy({ $0.isASCII && $0.isNumber }) {
                    field = ""
                    return   // only quoted strings and plain digit runs are values (e.g. `null` is not)
                }
                pairs.append((key, value))
            }
            field = ""
        }
        for c in body {
            if inQuote {
                if escaped { escaped = false } else if c == "\\" { escaped = true } else if c == "\"" { inQuote = false }
                field.append(c)
            } else if c == "," {
                flush()
            } else {
                if c == "\"" { inQuote = true }
                field.append(c)
            }
        }
        flush()
        return pairs
    }

    static func matchingBraceEnd(in slice: Substring) -> String.Index? {
        var depth = 1
        var inQuote = false
        var i = slice.startIndex
        while i < slice.endIndex {
            let c = slice[i]
            if inQuote {
                if c == "\\" {
                    i = slice.index(after: i)
                    if i == slice.endIndex { break }
                } else if c == "\"" {
                    inQuote = false
                }
                i = slice.index(after: i)
                continue
            }
            if c == "\"" { inQuote = true }
            if c == "{" { depth += 1 }
            if c == "}" {
                depth -= 1
                if depth == 0 { return i }
            }
            i = slice.index(after: i)
        }
        return nil
    }

    private static let structuredLogTimestampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        f.timeZone = .current
        return f
    }()

    static func parseStructuredLogTimestamp(_ line: Data) -> Date? {
        guard let prefix = String(data: line.prefix(23), encoding: .utf8) else { return nil }
        return structuredLogTimestampFormatter.date(from: prefix)
    }

    private static let agentHostTimestampFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    static func parseAgentHostLogTimestamp(_ line: Data) -> Date? {
        guard let text = String(data: line, encoding: .utf8),
              let end = text.firstIndex(of: " ") else { return nil }
        let stamp = String(text[..<end])
        if let d = agentHostTimestampFormatter.date(from: stamp) { return d }
        let whole = ISO8601DateFormatter()
        whole.formatOptions = [.withInternetDateTime]
        return whole.date(from: stamp)
    }
}

// MARK: - Structured log scanner (.log lines, not JSONL)

enum StructuredLogScanner {

    struct LineHit {
        let data: Data
        let byteOffset: Int64
    }

    @discardableResult
    static func scan(url: URL, from offset: Int64, quickFilters: [String],
                     handler: (LineHit) -> Void) throws -> Int64 {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        let fileSize = (try? handle.seekToEnd()) ?? 0
        var start = offset
        if start > fileSize { start = 0 }
        try handle.seek(toOffset: UInt64(start))

        let filters = quickFilters.map { Data($0.utf8) }
        let chunkSize = 4 * 1024 * 1024
        var carry = Data()
        var carryStart = start
        var consumed = start

        while true {
            guard let chunk = try handle.read(upToCount: chunkSize), !chunk.isEmpty else { break }
            carry.append(chunk)

            var lineStartIndex = carry.startIndex
            var lineStartOffset = carryStart
            var searchFrom = carry.startIndex
            while let nl = carry[searchFrom...].firstIndex(of: 0x0A) {
                let line = carry[lineStartIndex..<nl]
                let lineLen = Int64(carry.distance(from: lineStartIndex, to: nl)) + 1
                if !line.isEmpty, matches(line, filters: filters) {
                    handler(LineHit(data: Data(line), byteOffset: lineStartOffset))
                }
                lineStartOffset += lineLen
                consumed = lineStartOffset
                lineStartIndex = carry.index(after: nl)
                searchFrom = lineStartIndex
            }
            if lineStartIndex > carry.startIndex {
                carry.removeSubrange(carry.startIndex..<lineStartIndex)
                carryStart = consumed
            }
        }
        return consumed
    }

    private static func matches(_ line: some Collection<UInt8>, filters: [Data]) -> Bool {
        let lineData = Data(line)
        if filters.isEmpty { return true }
        for f in filters where lineData.range(of: f) != nil { return true }
        return false
    }
}