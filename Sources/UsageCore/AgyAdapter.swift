import Foundation

final class QuotaFetchThrottle: @unchecked Sendable {
    private let lock = NSLock()
    private var lastAttempt: Date?
    private let minInterval: TimeInterval
    private let now: () -> Date

    init(minInterval: TimeInterval, now: @escaping () -> Date) {
        self.minInterval = minInterval.isFinite ? max(0, minInterval) : 300
        self.now = now
    }

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let current = now()
        guard let lastAttempt else {
            self.lastAttempt = current
            return true
        }
        guard current < lastAttempt || current.timeIntervalSince(lastAttempt) >= minInterval else {
            return false
        }
        self.lastAttempt = current
        return true
    }
}

/// Reads the Agy CLI (`agy`) local brain transcripts under
/// `~/.gemini/antigravity-cli/brain/<conversation-uuid>/.system_generated/logs/transcript.jsonl`.
/// Only per-turn token fields on model lines are decoded; prompts, thinking, and tool payloads
/// (`content`, `thinking`, `tool_calls`) are never decoded into retained objects.
/// Workspace paths come from a narrow read of `cache/conversation_metadata.json`
/// (`summary.WorkspaceURIs` only, keyed by conversation id matching the brain folder name).
/// Official quota buckets come from `agy -p "/usage"` at most once per 5 minutes per adapter instance (may use the CLI's network/auth).
/// Token totals remain transcript-only (`providerId: antigravity` / pricing namespace).
public struct AgyAdapter: ProviderAdapter {
    public let providerId = "antigravity"
    public var reportedLimitCapability: ReportedLimitCapability { .provides(windows: [.fiveHour, .weekly]) }
    public let displayName = "Antigravity"

    private let brainRoots: [URL]
    private let conversationMetadataURLs: [URL]
    /// When false, refresh only reads local transcripts (never spawns `agy /usage`).
    private let enableOfficialQuotaFetch: Bool
    private let quotaThrottle: QuotaFetchThrottle
    private let quotaFetcher: () -> AntigravityQuotaSnapshot?

    /// Whether refresh spawns `agy /usage`; when false a persisted snapshot is stale by definition.
    public var officialQuotaFetchEnabled: Bool { enableOfficialQuotaFetch }

    public var roots: [URL] {
        brainRoots.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    public init(brainRoots: [URL]? = nil, conversationMetadataURLs: [URL]? = nil,
         enableOfficialQuotaFetch: Bool = false,
         quotaFetchMinInterval: TimeInterval = 300,
         now: @escaping () -> Date = Date.init,
         quotaFetcher: @escaping () -> AntigravityQuotaSnapshot? = { AntigravityQuotaFetcher.fetch() }) {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let cliHome = home.appendingPathComponent(".gemini/antigravity-cli")
        self.brainRoots = brainRoots ?? [cliHome.appendingPathComponent("brain")]
        self.conversationMetadataURLs = conversationMetadataURLs
            ?? [cliHome.appendingPathComponent("cache/conversation_metadata.json")]
        self.enableOfficialQuotaFetch = enableOfficialQuotaFetch
        self.quotaThrottle = QuotaFetchThrottle(minInterval: quotaFetchMinInterval, now: now)
        self.quotaFetcher = quotaFetcher
    }

    static func builtinRoots() -> [(url: URL, label: String)] {
        [(FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini/antigravity-cli/brain"),
          "~/.gemini/antigravity-cli/brain")]
    }

    public func detectAvailability() -> ProviderAvailability {
        let disclosure = RootDisclosure.classify(selectedRoot: roots.first,
                                                 candidates: brainRoots,
                                                 builtin: Self.builtinRoots())
        guard let root = roots.first else {
            return ProviderAvailability(available: false, detail: "~/.gemini/antigravity-cli/brain not found",
                                        disclosure: disclosure)
        }
        return ProviderAvailability(available: true, detail: "found \(root.path)", disclosure: disclosure)
    }

    public func explainDataSources() -> String {
        "Reads Antigravity CLI brain transcripts (transcript.jsonl) under ~/.gemini/antigravity-cli/brain — per-turn input/output tokens and per-request cache reads. Optional Settings → Antigravity official quota runs `agy -p \"/usage\" --output-format json` when enabled (may trigger agy sign-in). Workspace paths come from cache/conversation_metadata.json. Prompts and message bodies are never read."
    }

    public func explainRequiredPermissions() -> String {
        "Read-only access to ~/.gemini/antigravity-cli/brain and cache/conversation_metadata.json. Needed to attribute token usage per project and model. No credentials are read and nothing is uploaded."
    }

    public func refreshUsage(state: ScanState) throws -> (AdapterRefreshResult, ScanState) {
        var newState = state
        var events: [UsageEvent] = []
        var parseErrors = 0
        var scanned = 0
        let decoder = JSONDecoder()
        let workspaceByConversation = Self.loadConversationWorkspaces(from: conversationMetadataURLs)

        for root in roots {
            for (url, size) in LogFiles.list(root: root, pathExtension: "jsonl", includeHidden: true, where: Self.isTranscriptLog) {
                let key = url.path
                let resume = JSONLScanner.resume(saved: state.files[key], url: url)
                if resume.isUnchanged(size: size) {
                    if let learned = resume.markLearningIdentity(size: size) { newState.files[key] = learned }
                    continue
                }
                scanned += 1

                let conversationId = Self.conversationId(from: url)
                let projectId = conversationId.flatMap { workspaceByConversation[$0] }
                let mark = resume.mark
                var ctx = FileContext(from: resume.contextForResume(size: size))
                if ctx.model == nil, let cached = mark?.context?["model"], !cached.isEmpty {
                    ctx.model = cached
                }
                if let projectId {
                    ctx.projectId = projectId
                    ctx.projectName = URL(fileURLWithPath: projectId).lastPathComponent
                }

                let startOffset = resume.startOffset(size: size)
                do {
                    let newOffset = try JSONLScanner.scan(
                        url: url, from: startOffset, quickFilters: ["input_tokens"]
                    ) { hit in
                        Self.parseLine(hit.data, decoder: decoder, conversationId: conversationId,
                                       byteOffset: hit.byteOffset, sourcePath: url.path, ctx: &ctx,
                                       events: &events, parseErrors: &parseErrors)
                    }
                    newState.files[key] = FileScanMark(offset: newOffset, size: size,
                                                       context: resume.contextRecordingIdentity(ctx.serialized()))
                } catch {
                    parseErrors += 1
                }
            }
        }

        var rateLimits: [RateLimitReading] = []
        var quotaSnapshot: AntigravityQuotaSnapshot?
        if enableOfficialQuotaFetch, quotaThrottle.claim(),
           let snapshot = quotaFetcher(),
           let reading = AntigravityQuotaFetcher.geminiModelsRateLimit(from: snapshot) {
            quotaSnapshot = snapshot
            rateLimits = [reading]
        }
        return (AdapterRefreshResult(events: events, rateLimits: rateLimits, scannedFiles: scanned,
                                     parseErrors: parseErrors,
                                     antigravityQuota: quotaSnapshot),
                newState)
    }

    // MARK: - conversation metadata

    struct ConversationMetadataFile: Decodable {
        struct Entry: Decodable {
            struct Summary: Decodable { let WorkspaceURIs: [String]? }
            let summary: Summary?
        }
        let conversations: [String: Entry]?
    }

    /// conversation id → workspace path (first `file://` WorkspaceURI only).
    static func loadConversationWorkspaces(from urls: [URL]) -> [String: String] {
        let decoder = JSONDecoder()
        for url in urls {
            guard let data = try? Data(contentsOf: url),  // bounded: small JSON metadata
                  let parsed = try? decoder.decode(ConversationMetadataFile.self, from: data),
                  let conversations = parsed.conversations else { continue }
            var out: [String: String] = [:]
            for (cid, entry) in conversations {
                guard let uri = entry.summary?.WorkspaceURIs?.first,
                      let path = workspacePath(from: uri) else { continue }
                out[cid] = path
            }
            if !out.isEmpty { return out }
        }
        return [:]
    }

    static func workspacePath(from uri: String) -> String? {
        guard uri.hasPrefix("file://"), let url = URL(string: uri) else { return nil }
        let path = url.path
        return path.isEmpty ? nil : path
    }

    // MARK: - paths

    static func isTranscriptLog(_ url: URL) -> Bool {
        guard url.lastPathComponent == "transcript.jsonl" else { return false }
        let logs = url.deletingLastPathComponent()
        guard logs.lastPathComponent == "logs" else { return false }
        let generated = logs.deletingLastPathComponent()
        return generated.lastPathComponent == ".system_generated"
    }

    static func conversationId(from transcript: URL) -> String? {
        // …/brain/<uuid>/.system_generated/logs/transcript.jsonl
        let logs = transcript.deletingLastPathComponent()
        guard logs.lastPathComponent == "logs" else { return nil }
        let generated = logs.deletingLastPathComponent()
        guard generated.lastPathComponent == ".system_generated" else { return nil }
        let uuid = generated.deletingLastPathComponent().lastPathComponent
        return uuid.isEmpty ? nil : uuid
    }

    // MARK: - parse

    struct FileContext {
        var model: String?
        var projectId: String?
        var projectName: String?
        /// Last reported `cache_read_tokens`, kept so a saved scan mark from older versions still loads.
        /// It does not change the emitted cache read.
        var lastCacheRead: Int = 0

        init(from dict: [String: String]?) {
            guard let dict else { return }
            model = dict["model"]
            projectId = dict["projectId"]
            projectName = dict["projectName"]
            if let s = dict["lastCacheRead"], let v = Int(s) { lastCacheRead = v }
        }

        func serialized() -> [String: String] {
            var d: [String: String] = [:]
            if let model { d["model"] = model }
            if let projectId { d["projectId"] = projectId }
            if let projectName { d["projectName"] = projectName }
            d["lastCacheRead"] = String(lastCacheRead)
            return d
        }
    }

    /// `cache_read_tokens` is the cached prefix of this request's prompt, not a running total
    /// (a later line may be smaller without that meaning the counter was reset).
    /// Emit `max(0, raw)`. `lastCacheRead` is updated only so the saved scan mark still round-trips;
    /// it does not change the emitted value.
    static func cacheReadDelta(raw: Int, ctx: inout FileContext) -> Int {
        let reported = max(0, raw)
        ctx.lastCacheRead = reported
        return reported
    }

    struct TokenLine: Decodable {
        let step_index: Int?
        let created_at: String?
        let input_tokens: Int?
        let cache_read_tokens: Int?
        let output_tokens: Int?
        let model: String?
    }

    static func parseLine(_ data: Data, decoder: JSONDecoder, conversationId: String?, byteOffset: Int64,
                          sourcePath: String, ctx: inout FileContext, events: inout [UsageEvent],
                          parseErrors: inout Int) {
        guard let rec = try? decoder.decode(TokenLine.self, from: data) else {
            parseErrors += 1
            return
        }
        if let model = rec.model, !model.isEmpty { ctx.model = model }

        let input = rec.input_tokens ?? 0
        let output = rec.output_tokens ?? 0
        guard TokenBreakdown.isSaneCount(input), TokenBreakdown.isSaneCount(output),
              rec.cache_read_tokens.map(TokenBreakdown.isSaneCount) ?? true else {
            parseErrors += 1   // malformed counts: skipped before they touch the cache-read baseline
            return
        }
        // No `cache_read_tokens` field (the quick filter also matches a bare `input_tokens`) → 0,
        // and `lastCacheRead` stays as saved.
        let cacheRead = rec.cache_read_tokens.map { cacheReadDelta(raw: max(0, $0), ctx: &ctx) } ?? 0
        let tokens = TokenBreakdown(input: input, output: output, cacheRead: cacheRead)
        guard tokens.total > 0 else { return }

        guard let tsRaw = rec.created_at, let timestamp = ISO8601.parse(tsRaw) else { return }
        let step = rec.step_index ?? -1
        let cid = conversationId ?? "unknown"
        let id = step >= 0 ? "ag:\(cid):\(step)" : "ag:\(cid):\(byteOffset)"

        events.append(UsageEvent(
            id: id,
            providerId: "antigravity",
            projectId: ctx.projectId,
            projectName: ctx.projectName,
            modelId: ctx.model,
            timestamp: timestamp,
            tokens: tokens,
            sourceKind: "agy-transcript",
            sourcePath: sourcePath
        ))
    }
}