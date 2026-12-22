import Foundation
import Darwin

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
    private let listingCache: FileListingCache
    /// Test seam: runs after a file's inode is read and before the file is opened.
    var beforeScan: (@Sendable (URL) -> Void)?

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
                  includeDefaultAgentHostLog: includeDefaultAgentHostLog,
                  listingCache: FileListingCache(pathExtension: "log", includeHiddenFiles: false,
                                                 include: CursorIdeAdapter.isStructuredLog))
    }

    init(logRoots: [URL]? = nil, agentHostLogFile: URL? = nil, includeDefaultAgentHostLog: Bool = true,
         listingCache: FileListingCache) {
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
        // Fixed paths only: a `CURSOR_AGENT_HOST_LOG` override is a custom root, so its raw path stays hidden.
        return [
            (home.appendingPathComponent("Library/Application Support/Cursor/logs", isDirectory: true),
             "~/Library/Application Support/Cursor/logs"),
            (home.appendingPathComponent(".grok/agent-host-daemon/daemon.log", isDirectory: false),
             "~/.grok/agent-host-daemon/daemon.log"),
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
            // Rotation renames files, so a mark is also found by the inode it was saved for.
            let marksByInode = Dictionary(state.files.compactMap { path, mark in
                mark.context?["inode"].map { ($0, (path: path, mark: mark)) }
            }, uniquingKeysWith: { first, _ in first })
            for root in roots {
                let files = structuredLogFiles(under: root)
                structuredFileCount += files.count
                // Oldest part first (`X.2.log`, `X.1.log`, `X.log`): the workspace is logged once, at startup, so each
                // part starts with the context the older part ended with.
                var streamContext: [String: [String: String]] = [:]
                let parts = files.map { (url: $0.url, size: $0.size, part: Self.rotationPart(of: $0.url)) }
                    .sorted { $0.part.number > $1.part.number }
                for (url, size, part) in parts {
                    let key = url.path
                    let inode = Self.inode(of: url)
                    var saved = state.files[key]
                    // Rotation puts another file at this path: use the mark of the file itself, not of the path.
                    if saved == nil || !Self.markStillApplies(savedInode: saved?.context?["inode"], currentInode: inode) {
                        saved = inode.flatMap { marksByInode[$0] }
                            .flatMap { Self.rotationPart(of: URL(fileURLWithPath: $0.path)).stream == part.stream ? $0.mark : nil }
                    }
                    let mark = saved
                    if var unchanged = mark, unchanged.size == size, unchanged.offset == size {
                        // Nothing new to read; still record the path and the inode for the next rotation.
                        if let inode { unchanged.context = (unchanged.context ?? [:]).merging(["inode": inode]) { $1 } }
                        newState.files[key] = unchanged
                        streamContext[part.stream] = unchanged.context
                        continue
                    }
                    scanned += 1

                    let resumes = mark.map { $0.offset <= size } ?? false
                    var ctx = FileContext(from: resumes ? mark?.context : streamContext[part.stream])
                    let startOffset = (mark != nil && mark!.offset <= size) ? mark!.offset : 0
                    let eventsBefore = events.count, errorsBefore = parseErrors
                    beforeScan?(url)
                    do {
                        let newOffset = try StructuredLogScanner.scan(
                            url: url, from: startOffset,
                            quickFilters: ["Setting token details", "startup.workspace_paths"]
                        ) { hit in
                            Self.handleStructuredLine(hit, decoder: decoder, sourcePath: url.path, ctx: &ctx, events: &events, parseErrors: &parseErrors)
                        }
                        // Rotated between reading the inode and opening the path: the offset belongs to another file.
                        // Drop this read and keep the old mark; the next refresh reads both files.
                        guard Self.inode(of: url) == inode else {
                            events.removeSubrange(eventsBefore...)
                            parseErrors = errorsBefore
                            complete = false
                            continue
                        }
                        var context = ctx.serialized()
                        if let keep = Self.inodeToStore(current: inode, saved: mark?.context?["inode"]) { context["inode"] = keep }
                        newState.files[key] = FileScanMark(offset: newOffset, size: size, context: context)
                        streamContext[part.stream] = context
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
            let mark = Self.markStillApplies(savedInode: savedInode, currentInode: inode) ? state.files[key] : nil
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
                beforeScan?(hostURL)
                // No inode re-check here: a mark saved under the replaced file's inode is dropped next time.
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

    /// `cu:<file stem>:<line time>:<byte offset>`: depends only on the line and its file, never on scan state, so any
    /// re-read reproduces the ids the ledger already holds. Cursor rotates `X.log` to `X.1.log` at about 5 MB, so the
    /// rotation number is left out of the stem, and the line's own time tells the new file's offsets from the old
    /// one's. The time is the logged text, not an instant: those stamps are local, and a time-zone change must not
    /// change the id. There is no migration from the earlier `cu:<stem>:<offset>` ids: this adapter has not been in a
    /// release, and re-reading old marks to convert them would count those requests twice.
    static func structuredEventId(sourcePath: String, lineTime: String, byteOffset: Int64) -> String {
        let stem = URL(fileURLWithPath: rotationPart(of: URL(fileURLWithPath: sourcePath)).stream).lastPathComponent
        return "cu:\(stem):\(lineTime.filter(\.isNumber)):\(byteOffset)"
    }

    /// `…/X.2.log` → (`…/X`, 2); the live `…/X.log` → (`…/X`, 0).
    static func rotationPart(of url: URL) -> (stream: String, number: Int) {
        let base = url.deletingPathExtension()
        guard let number = Int(base.pathExtension), (0..<1000).contains(number) else { return (base.path, 0) }
        return (base.deletingPathExtension().path, number)
    }

    /// Keep the last known inode when the current one cannot be read.
    static func inodeToStore(current: String?, saved: String?) -> String? { current ?? saved }

    static func inode(of url: URL) -> String? {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.systemFileNumber] as? NSNumber)
            .map { String($0.uint64Value) }
    }

    /// A saved mark is discarded only when both inodes are known and differ.
    static func markStillApplies(savedInode: String?, currentInode: String?) -> Bool {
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
        listingCache.lookup(root: root).files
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
                    id: structuredEventId(sourcePath: sourcePath, lineTime: String(decoding: hit.data.prefix(23), as: UTF8.self),
                                          byteOffset: hit.byteOffset),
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

    static func parseAgentHostLogTimestamp(_ line: Data) -> Date? {
        guard let text = String(data: line, encoding: .utf8),
              let end = text.firstIndex(of: " ") else { return nil }
        return ISO8601.parseInternetDateTime(String(text[..<end]))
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