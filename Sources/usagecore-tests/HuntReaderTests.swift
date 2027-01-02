import Foundation
@testable import UsageCore

/// Group B: agy cache reads are per request, and a log replaced at the same path is read again.
/// Expected values are the contract (reported counts, fresh baselines, append deltas), not a sample run.
final class HuntReaderTests: XCTestCase {
    private let agyUUID = "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"

    func testAgyCacheReadIsPerRequest() {
        let loaded = AgyAdapter.FileContext(from: ["lastCacheRead": "999"])
        XCTAssertEqual(loaded.lastCacheRead, 999, "a saved scan mark still loads lastCacheRead")
        XCTAssertEqual(loaded.serialized()["lastCacheRead"], "999")

        var ctx = loaded
        var events: [UsageEvent] = []
        var errors = 0
        func feed(_ step: Int, _ cache: String?) {
            let field = cache.map { #","cache_read_tokens":\#($0)"# } ?? ""
            let line = #"{"step_index":\#(step),"created_at":"2026-12-01T00:00:0\#(step)Z","input_tokens":1\#(field)}"#
            AgyAdapter.parseLine(Data(line.utf8), decoder: JSONDecoder(), conversationId: "c", byteOffset: Int64(step),
                                 sourcePath: "/t", ctx: &ctx, events: &events, parseErrors: &errors)
        }
        // A stored 999 must not turn the next reported 5000 into 5000 − 999.
        feed(1, "5000")
        XCTAssertEqual(events.map(\.tokens.cacheRead), [5000])

        events = []
        ctx = AgyAdapter.FileContext(from: nil)
        feed(1, "0")
        feed(2, "5000")
        feed(3, "800")
        feed(4, nil)
        XCTAssertEqual(events.map(\.tokens.cacheRead), [0, 5000, 800, 0])
        XCTAssertEqual(errors, 0)
    }

    func testSameSizeReplacementIsRead() throws {
        let grokOld = grokLine(total: 5000, eventId: "old1")
        let grokNew = grokLine(total: 2000, eventId: "new1")
        XCTAssertEqual(grokOld.utf8.count, grokNew.utf8.count, "grok fixture")
        let (gAdapter, gFile) = try grok(grokOld)
        let (_, gState) = try gAdapter.refreshUsage(state: ScanState())
        try replaceDifferentFile(gFile, with: grokNew, "grok")
        let gResult = try gAdapter.refreshUsage(state: gState).0
        // New file, no baseline: the line's own total is the event. The old line is not repeated.
        XCTAssertEqual(gResult.events.map(\.tokens.input), [2000], "grok")
        XCTAssertEqual(gResult.events.map(\.id), ["gk:new1"], "grok")

        let codexOld = codexLine(input: 5000, second: 0)
        let codexNew = codexLine(input: 2000, second: 1)
        XCTAssertEqual(codexOld.utf8.count, codexNew.utf8.count, "codex fixture")
        let (cAdapter, cFile) = try codex(codexOld)
        let (_, cState) = try cAdapter.refreshUsage(state: ScanState())
        try replaceDifferentFile(cFile, with: codexNew, "codex")
        let cResult = try cAdapter.refreshUsage(state: cState).0
        XCTAssertEqual(cResult.events.map(\.tokens.input), [2000], "codex")

        let claudeOld = claudeLine(id: "aa", input: 10)
        let claudeNew = claudeLine(id: "bb", input: 20)
        XCTAssertEqual(claudeOld.utf8.count, claudeNew.utf8.count, "claude fixture")
        let (kAdapter, kFile) = try claude(claudeOld)
        let (_, kState) = try kAdapter.refreshUsage(state: ScanState())
        try replaceDifferentFile(kFile, with: claudeNew, "claude")
        let kResult = try kAdapter.refreshUsage(state: kState).0
        XCTAssertEqual(kResult.events.map(\.id), ["cc:bb:r"], "claude")
        XCTAssertEqual(kResult.events.map(\.tokens.input), [20], "claude")

        let agyOld = agyLine(step: 1, cache: 1000)
        let agyNew = agyLine(step: 2, cache: 2000)
        XCTAssertEqual(agyOld.utf8.count, agyNew.utf8.count, "agy fixture")
        let (aAdapter, aFile) = try agy(agyOld)
        let (_, aState) = try aAdapter.refreshUsage(state: ScanState())
        try replaceDifferentFile(aFile, with: agyNew, "agy")
        let aResult = try aAdapter.refreshUsage(state: aState).0
        XCTAssertEqual(aResult.events.map(\.id), ["ag:\(agyUUID):2"], "agy")
        XCTAssertEqual(aResult.events.map(\.tokens.cacheRead), [2000], "agy")
    }

    func testLargerReplacementIsReadFromZeroWithAFreshBaseline() throws {
        let grokOld = grokLine(total: 5000, eventId: "old1")
        let grok1 = grokLine(total: 1000, eventId: "new1")
        let grok2 = grokLine(total: 1600, eventId: "new2")
        XCTAssertEqual(grok1.utf8.count, grokOld.utf8.count, "grok: old offset would land on the second line")
        XCTAssertGreaterThan((grok1 + grok2).utf8.count, grokOld.utf8.count, "grok fixture")
        let (gAdapter, gFile) = try grok(grokOld)
        let (_, gState) = try gAdapter.refreshUsage(state: ScanState())
        try replaceDifferentFile(gFile, with: grok1 + grok2, "grok")
        let gResult = try gAdapter.refreshUsage(state: gState).0
        // Fresh baseline: 1000, then 1600 − 1000. A kept baseline of 5000 would drop the first line.
        XCTAssertEqual(gResult.events.map(\.tokens.input), [1000, 600], "grok")
        XCTAssertEqual(gResult.events.map(\.id), ["gk:new1", "gk:new2"], "grok")

        let codexOld = codexLine(input: 5000, second: 0)
        let codex1 = codexLine(input: 1000, second: 1)
        let codex2 = codexLine(input: 1600, second: 2)
        XCTAssertEqual(codex1.utf8.count, codexOld.utf8.count, "codex: old offset would land on the second line")
        XCTAssertGreaterThan((codex1 + codex2).utf8.count, codexOld.utf8.count, "codex fixture")
        let (cAdapter, cFile) = try codex(codexOld)
        let (_, cState) = try cAdapter.refreshUsage(state: ScanState())
        try replaceDifferentFile(cFile, with: codex1 + codex2, "codex")
        let cResult = try cAdapter.refreshUsage(state: cState).0
        XCTAssertEqual(cResult.events.map(\.tokens.input), [1000, 600], "codex")

        let claudeOld = claudeLine(id: "aa", input: 10)
        let claude1 = claudeLine(id: "bb", input: 20)
        let claude2 = claudeLine(id: "cc", input: 30)
        XCTAssertEqual(claude1.utf8.count, claudeOld.utf8.count, "claude fixture")
        let (kAdapter, kFile) = try claude(claudeOld)
        let (_, kState) = try kAdapter.refreshUsage(state: ScanState())
        try replaceDifferentFile(kFile, with: claude1 + claude2, "claude")
        let kResult = try kAdapter.refreshUsage(state: kState).0
        XCTAssertEqual(kResult.events.map(\.id), ["cc:bb:r", "cc:cc:r"], "claude")
        XCTAssertEqual(kResult.events.map(\.tokens.input), [20, 30], "claude")

        let agyOld = agyLine(step: 1, cache: 1000)
        let agy1 = agyLine(step: 2, cache: 2000)
        let agy2 = agyLine(step: 3, cache: 3000)
        XCTAssertEqual(agy1.utf8.count, agyOld.utf8.count, "agy fixture")
        let (aAdapter, aFile) = try agy(agyOld)
        let (_, aState) = try aAdapter.refreshUsage(state: ScanState())
        try replaceDifferentFile(aFile, with: agy1 + agy2, "agy")
        let aResult = try aAdapter.refreshUsage(state: aState).0
        XCTAssertEqual(aResult.events.map(\.id), ["ag:\(agyUUID):2", "ag:\(agyUUID):3"], "agy")
        XCTAssertEqual(aResult.events.map(\.tokens.cacheRead), [2000, 3000], "agy")
    }

    func testAppendReadsOnlyTheNewLine() throws {
        let (gAdapter, gFile) = try grok(grokLine(total: 5000, eventId: "aaaa"))
        let (g1, gState) = try gAdapter.refreshUsage(state: ScanState())
        XCTAssertEqual(g1.events.map(\.id), ["gk:aaaa"])
        XCTAssertTrue(try gAdapter.refreshUsage(state: gState).0.events.isEmpty, "grok unchanged")
        try append(grokLine(total: 5600, eventId: "bbbb"), to: gFile)
        let g2 = try gAdapter.refreshUsage(state: gState).0
        // Growth over the saved baseline is 600. The first line is not emitted again.
        XCTAssertEqual(g2.events.map(\.id), ["gk:bbbb"], "grok")
        XCTAssertEqual(g2.events.map(\.tokens.input), [600], "grok")

        let (cAdapter, cFile) = try codex(codexLine(input: 5000, second: 0))
        let (c1, cState) = try cAdapter.refreshUsage(state: ScanState())
        XCTAssertEqual(c1.events.map(\.tokens.input), [5000])
        let codexFirst = c1.events[0].id
        try append(codexLine(input: 5600, second: 1), to: cFile)
        let c2 = try cAdapter.refreshUsage(state: cState).0
        XCTAssertEqual(c2.events.map(\.tokens.input), [600], "codex")
        XCTAssertEqual(c2.events.count, 1, "codex")
        XCTAssertFalse(c2.events.first?.id == codexFirst, "codex append must not repeat the first line's id")

        let (kAdapter, kFile) = try claude(claudeLine(id: "aa", input: 10))
        let (_, kState) = try kAdapter.refreshUsage(state: ScanState())
        try append(claudeLine(id: "bb", input: 20), to: kFile)
        let k2 = try kAdapter.refreshUsage(state: kState).0
        XCTAssertEqual(k2.events.map(\.id), ["cc:bb:r"], "claude")
        XCTAssertEqual(k2.events.map(\.tokens.input), [20], "claude")

        let (aAdapter, aFile) = try agy(agyLine(step: 1, cache: 1000))
        let (_, aState) = try aAdapter.refreshUsage(state: ScanState())
        try append(agyLine(step: 2, cache: 9999), to: aFile)
        let a2 = try aAdapter.refreshUsage(state: aState).0
        XCTAssertEqual(a2.events.map(\.id), ["ag:\(agyUUID):2"], "agy")
        XCTAssertEqual(a2.events.map(\.tokens.cacheRead), [9999], "agy")
    }

    func testSavedStateWithoutIdentityIsNotReread() throws {
        let (gAdapter, gFile) = try grok(grokLine(total: 5000, eventId: "aaaa"))
        let (g1, gState) = try gAdapter.refreshUsage(state: ScanState())
        XCTAssertEqual(g1.events.map(\.tokens.input), [5000])
        let (gIdle, gNext) = try gAdapter.refreshUsage(state: dropInode(gState, gFile.path))
        XCTAssertTrue(gIdle.events.isEmpty, "grok")
        XCTAssertEqual(gNext.files[gFile.path]?.context?["inode"], CursorIdeAdapter.inode(of: gFile), "grok")
        try append(grokLine(total: 5600, eventId: "bbbb"), to: gFile)
        let gAppend = try gAdapter.refreshUsage(state: gNext).0
        XCTAssertEqual(gAppend.events.map(\.tokens.input), [600], "grok baseline kept")
        XCTAssertEqual(gAppend.events.map(\.id), ["gk:bbbb"], "grok")

        let (cAdapter, cFile) = try codex(codexLine(input: 5000, second: 0))
        let (_, cState) = try cAdapter.refreshUsage(state: ScanState())
        let (cIdle, cNext) = try cAdapter.refreshUsage(state: dropInode(cState, cFile.path))
        XCTAssertTrue(cIdle.events.isEmpty, "codex")
        XCTAssertEqual(cNext.files[cFile.path]?.context?["inode"], CursorIdeAdapter.inode(of: cFile), "codex")
        try append(codexLine(input: 5600, second: 1), to: cFile)
        XCTAssertEqual(try cAdapter.refreshUsage(state: cNext).0.events.map(\.tokens.input), [600], "codex baseline kept")

        let claudeNew = claudeLine(id: "bb", input: 20)
        XCTAssertEqual(claudeNew.utf8.count, claudeLine(id: "aa", input: 10).utf8.count, "claude fixture")
        let (kAdapter, kFile) = try claude(claudeLine(id: "aa", input: 10))
        let (_, kState) = try kAdapter.refreshUsage(state: ScanState())
        let (kIdle, kNext) = try kAdapter.refreshUsage(state: dropInode(kState, kFile.path))
        XCTAssertTrue(kIdle.events.isEmpty, "claude")
        XCTAssertEqual(kNext.files[kFile.path]?.context?["inode"], CursorIdeAdapter.inode(of: kFile), "claude")
        try replaceDifferentFile(kFile, with: claudeNew, "claude")
        XCTAssertEqual(try kAdapter.refreshUsage(state: kNext).0.events.map(\.id), ["cc:bb:r"], "claude")

        let agyNew = agyLine(step: 2, cache: 2000)
        XCTAssertEqual(agyNew.utf8.count, agyLine(step: 1, cache: 1000).utf8.count, "agy fixture")
        let (aAdapter, aFile) = try agy(agyLine(step: 1, cache: 1000))
        let (_, aState) = try aAdapter.refreshUsage(state: ScanState())
        let (aIdle, aNext) = try aAdapter.refreshUsage(state: dropInode(aState, aFile.path))
        XCTAssertTrue(aIdle.events.isEmpty, "agy")
        XCTAssertEqual(aNext.files[aFile.path]?.context?["inode"], CursorIdeAdapter.inode(of: aFile), "agy")
        try replaceDifferentFile(aFile, with: agyNew, "agy")
        let aResult = try aAdapter.refreshUsage(state: aNext).0
        XCTAssertEqual(aResult.events.map(\.id), ["ag:\(agyUUID):2"], "agy")
        XCTAssertEqual(aResult.events.map(\.tokens.cacheRead), [2000], "agy")
    }

    // MARK: - fixtures

    private func replace(_ url: URL, with text: String) throws {
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".replace-\(UUID().uuidString).tmp")
        try Data(text.utf8).write(to: tmp)
        _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
    }

    private func replaceDifferentFile(_ url: URL, with text: String, _ label: String) throws {
        let before = CursorIdeAdapter.inode(of: url)
        try replace(url, with: text)
        let after = CursorIdeAdapter.inode(of: url)
        XCTAssertNotNil(after, "\(label) inode")
        XCTAssertTrue(before != after, "\(label) replacement must be a different file")
    }

    private func append(_ text: String, to url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
    }

    private func dropInode(_ state: ScanState, _ path: String) -> ScanState {
        var copy = state
        guard var mark = copy.files[path] else { return copy }
        mark.context?.removeValue(forKey: "inode")
        copy.files[path] = mark
        return copy
    }

    private func grokLine(total: Int, eventId: String) -> String {
        #"{"timestamp":1700000000,"params":{"_meta":{"totalTokens":\#(total),"eventId":"\#(eventId)"}}}"# + "\n"
    }

    private func grok(_ text: String) throws -> (GrokCodeAdapter, URL) {
        let root = makeTempDir()
        let file = root.appendingPathComponent("sessions/cwd/11111111-1111-1111-1111-111111111111/updates.jsonl")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
        return (GrokCodeAdapter(roots: [root.appendingPathComponent("sessions")], billingLogFiles: []), file)
    }

    private func codexLine(input: Int, second: Int) -> String {
        #"{"timestamp":"2026-12-01T00:00:0\#(second)Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":\#(input),"cached_input_tokens":0,"output_tokens":0}}}}"# + "\n"
    }

    private func codex(_ text: String) throws -> (CodexAdapter, URL) {
        let root = makeTempDir()
        let file = root.appendingPathComponent("rollout-hunt.jsonl")
        try Data(text.utf8).write(to: file)
        return (CodexAdapter(roots: [root]), file)
    }

    private func claudeLine(id: String, input: Int) -> String {
        #"{"type":"assistant","timestamp":"2026-12-01T00:00:00Z","requestId":"r","message":{"id":"\#(id)","model":"m","usage":{"input_tokens":\#(input),"output_tokens":1}}}"# + "\n"
    }

    private func claude(_ text: String) throws -> (ClaudeCodeAdapter, URL) {
        let root = makeTempDir()
        let file = root.appendingPathComponent("proj/s.jsonl")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
        return (ClaudeCodeAdapter(roots: [root], statuslineFiles: [], planConfigFiles: []), file)
    }

    private func agyLine(step: Int, cache: Int) -> String {
        #"{"step_index":\#(step),"created_at":"2026-12-01T00:00:0\#(step)Z","input_tokens":10,"output_tokens":1,"cache_read_tokens":\#(cache)}"# + "\n"
    }

    private func agy(_ text: String) throws -> (AgyAdapter, URL) {
        let brain = makeTempDir().appendingPathComponent("brain")
        let file = brain.appendingPathComponent("\(agyUUID)/.system_generated/logs/transcript.jsonl")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
        return (AgyAdapter(brainRoots: [brain], conversationMetadataURLs: [], quotaFetcher: { nil }), file)
    }
}
