import Foundation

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

    public var roots: [URL] {
        candidateRoots.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Molten usage appends to a single shared file — file-level FSEvents, not only the logs tree.
    public var watchFiles: [URL] {
        guard let host = agentHostLogFile else { return [] }
        return [host]
    }

    /// Persisted across refreshes so structured + agent-host halves of one round dedupe when they arrive separately.
    static let crossSourceStateKey = "$cursor-ide.crossSourceDedupe"
    private static let crossSourceContextKey = "entries"
    private static let crossSourceMaxEntries = 256
    private static let crossSourceMaxAgeMs: Int64 = 7 * 24 * 3_600 * 1_000

    /// - Parameters:
    ///   - logRoots: Structured-log directory root(s). When nil, uses Application Support Cursor logs (or `CURSOR_LOGS`).
    ///   - agentHostLogFile: Explicit Molten daemon log path for tests; when nil and `includeDefaultAgentHostLog`,
    ///     uses `CURSOR_AGENT_HOST_LOG` or `~/.grok/agent-host-daemon/daemon.log`.
    ///   - includeDefaultAgentHostLog: When false, never scans the default Molten log (unit tests with temp structured logs).
    public init(logRoots: [URL]? = nil, agentHostLogFile: URL? = nil, includeDefaultAgentHostLog: Bool = true) {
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

    private var disclosureSelectedRoot: URL? {
        let structuredActive = roots.contains { !structuredLogFiles(under: $0).isEmpty }
        if structuredActive, let root = roots.first { return root }
        if let host = agentHostLogFile, FileManager.default.fileExists(atPath: host.path) { return host }
        return roots.first
    }

    public func detectAvailability() -> ProviderAvailability {
        let disclosure = RootDisclosure.classify(selectedRoot: disclosureSelectedRoot,
                                                 candidates: disclosureCandidates,
                                                 builtin: Self.builtinRoots())
        let hasStructured: Bool = roots.contains { !structuredLogFiles(under: $0).isEmpty }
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
        var complete = true
        let decoder = JSONDecoder()

        if !roots.isEmpty {
            for root in roots {
                let files = structuredLogFiles(under: root)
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
                            Self.handleStructuredLine(hit, decoder: decoder, sourcePath: url.path, ctx: &ctx,
                                                    events: &events, parseErrors: &parseErrors)
                        }
                        newState.files[key] = FileScanMark(offset: newOffset, size: size, context: ctx.serialized())
                    } catch {
                        parseErrors += 1
                        complete = false
                    }
                }
            }
        }

        let structuredFileCount = roots.reduce(0) { $0 + structuredLogFiles(under: $1).count }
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
            let mark = (savedInode == nil || savedInode == inode) ? state.files[key] : nil
            if attrs == nil {
                parseErrors += 1
                complete = false
            } else if !(mark?.size == size && mark?.offset == size) {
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
                    if let inode { context["inode"] = inode }
                    newState.files[key] = FileScanMark(offset: newOffset, size: size, context: context)
                } catch {
                    parseErrors += 1
                    complete = false
                }
            }
        }

        var persistedCross = Self.loadCrossSourceRecords(from: state)
        events = Self.dropEventsMatchingPersistedCrossSource(events, persisted: &persistedCross)
        events = Self.dedupeCrossSourceEvents(events)
        Self.storeCrossSourceRecords(events, persisted: &persistedCross, into: &newState)

        return (AdapterRefreshResult(events: events, rateLimits: [], scannedFiles: scanned,
                                     parseErrors: parseErrors,
                                     completeness: (complete && parseErrors == 0) ? .complete
                                     : .incomplete("some sources unreadable or unparsable")),
                newState)
    }

    /// Cross-refresh fingerprints for legacy structured logs vs Molten `daemon.log` duplicates.
    /// Same-refresh pairing prefers structured (`dedupeCrossSourceEvents`); across refreshes the ledger keeps
    /// whichever source arrived first and drops the late duplicate here (1:1 match on model + per-request token counts, ~2s skew).
    struct CrossSourceRecord: Equatable {
        var sourceKind: String
        var tokenKey: String
        var timestampMs: Int64
    }

    static func loadCrossSourceRecords(from state: ScanState) -> [CrossSourceRecord] {
        guard let raw = state.files[crossSourceStateKey]?.context?[crossSourceContextKey] else { return [] }
        return raw.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3,
                  let ms = Int64(parts[1]) else { return nil }
            return CrossSourceRecord(sourceKind: String(parts[0]), tokenKey: String(parts[2]), timestampMs: ms)
        }
    }

    static func dropEventsMatchingPersistedCrossSource(_ events: [UsageEvent],
                                                       persisted: inout [CrossSourceRecord],
                                                       maxSkewMs: Int64 = 2_000) -> [UsageEvent] {
        guard !persisted.isEmpty else { return events }
        var kept: [UsageEvent] = []
        for event in events {
            let key = tokenModelKey(event)
            let ms = epochMilliseconds(event.timestamp)
            let opposite = event.sourceKind == "cursor-agent-host-log" ? "cursor-structured-log" : "cursor-agent-host-log"
            if let idx = persisted.firstIndex(where: { record in
                record.sourceKind == opposite && record.tokenKey == key && abs(record.timestampMs - ms) <= maxSkewMs
            }) {
                persisted.remove(at: idx)
                // First source to land in the ledger wins across refreshes (avoids double-count);
                // same-refresh pairing in `dedupeCrossSourceEvents` still prefers structured.
            } else {
                kept.append(event)
            }
        }
        return kept
    }

    static func storeCrossSourceRecords(_ emitted: [UsageEvent], persisted: inout [CrossSourceRecord],
                                        into state: inout ScanState) {
        let nowMs = epochMilliseconds(Date())
        for event in emitted {
            persisted.append(CrossSourceRecord(sourceKind: event.sourceKind,
                                               tokenKey: tokenModelKey(event),
                                               timestampMs: epochMilliseconds(event.timestamp)))
        }
        persisted = persisted.filter { nowMs - $0.timestampMs <= crossSourceMaxAgeMs }
        if persisted.count > crossSourceMaxEntries {
            persisted.removeFirst(persisted.count - crossSourceMaxEntries)
        }
        let serialized = persisted.map { "\($0.sourceKind)\t\($0.timestampMs)\t\($0.tokenKey)" }.joined(separator: "\n")
        state.files[crossSourceStateKey] = FileScanMark(
            offset: 0, size: 0,
            context: serialized.isEmpty ? nil : [crossSourceContextKey: serialized])
    }

    /// Pair each structured event with at most one agent-host duplicate within `maxSkewMs` (structured wins).
    static func dedupeCrossSourceEvents(_ events: [UsageEvent], maxSkewMs: Int64 = 2_000) -> [UsageEvent] {
        guard events.count > 1 else { return events }
        var structured: [UsageEvent] = []
        var agentHost: [UsageEvent] = []
        for e in events {
            if e.sourceKind == "cursor-agent-host-log" { agentHost.append(e) }
            else { structured.append(e) }
        }
        guard !structured.isEmpty, !agentHost.isEmpty else {
            return events.sorted { $0.timestamp < $1.timestamp }
        }

        var adjacency: [[Int]] = Array(repeating: [], count: structured.count)
        for (si, st) in structured.enumerated() {
            let key = tokenModelKey(st)
            let stMs = epochMilliseconds(st.timestamp)
            for (ai, ah) in agentHost.enumerated() where tokenModelKey(ah) == key {
                guard abs(epochMilliseconds(ah.timestamp) - stMs) <= maxSkewMs else { continue }
                adjacency[si].append(ai)
            }
        }
        var agentMatch: [Int: Int] = [:]
        func augment(_ si: Int, _ seen: inout Set<Int>) -> Bool {
            for ai in adjacency[si] {
                if seen.contains(ai) { continue }
                seen.insert(ai)
                if agentMatch[ai] == nil || augment(agentMatch[ai]!, &seen) {
                    agentMatch[ai] = si
                    return true
                }
            }
            return false
        }
        for si in structured.indices {
            var seen = Set<Int>()
            _ = augment(si, &seen)
        }
        let keptAgentHost = agentHost.enumerated().compactMap { agentMatch[$0.offset] != nil ? nil : $0.element }
        return (structured + keptAgentHost).sorted { $0.timestamp < $1.timestamp }
    }

    static func tokenModelKey(_ event: UsageEvent) -> String {
        "\(event.modelId ?? "")|\(event.tokens.input)|\(event.tokens.output)|" +
            "\(event.tokens.cacheRead)|\(event.tokens.cacheWriteUnknown)"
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
        let listing = JSONLScanner.listFiles(root: root, pathExtension: "log")
        return listing.files.filter { Self.isStructuredLog($0.url) }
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
        let stem = URL(fileURLWithPath: sourcePath).deletingPathExtension().lastPathComponent
        emitRequest(meta: meta, timestamp: ts, sourcePath: sourcePath, sourceKind: "cursor-structured-log",
                    id: "cu:\(stem):\(hit.byteOffset)", ctx: &ctx, events: &events)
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
        let keys = ["modelName", "inputTokens", "outputTokens", "cacheReadTokens", "cacheWriteTokens"]
        var out: [String: String] = [:]
        for key in keys {
            if let quoted = firstRegexCapture("(?<![A-Za-z0-9_])\(key):\\s*\"([^\"]*)\"", in: body) {
                out[key] = quoted
            } else if let num = firstRegexCapture("(?<![A-Za-z0-9_])\(key):\\s*(\\d+)", in: body) {
                out[key] = num
            }
        }
        guard out["inputTokens"] != nil || out["outputTokens"] != nil else { return nil }
        return out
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

    static func firstRegexCapture(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: range), match.numberOfRanges > 1,
              let cap = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[cap])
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

    @available(*, deprecated, renamed: "parseStructuredLogTimestamp")
    static func parseLogTimestamp(_ line: Data) -> Date? {
        parseStructuredLogTimestamp(line)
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