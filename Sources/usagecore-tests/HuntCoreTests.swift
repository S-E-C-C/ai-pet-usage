import Foundation
@testable import UsageCore

final class HuntCoreTests: XCTestCase {
    private func event(_ id: String, provider: String, at date: Date = Date(timeIntervalSince1970: 1_800_000_000), input: Int = 1) -> UsageEvent {
        UsageEvent(id: id, providerId: provider, timestamp: date,
                   tokens: TokenBreakdown(input: input), sourceKind: "hunt")
    }

    private func raw(_ events: [UsageEvent]) throws -> Data {
        var out = Data()
        for e in events {
            out.append(try AtomicJSON.encoder().encode(e))
            out.append(0x0A)
        }
        return out
    }

    private func withProvider(_ data: Data, _ provider: String) throws -> Data {
        let text = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\"providerId\":\"antigravity\"",
                                                                                with: "\"providerId\":\"\(provider)\"")
        return Data(text.utf8)
    }

    func testLegacyProviderGatePassMissingAndChanged() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let baseEvent = event("agy-1", provider: "antigravity", at: now.addingTimeInterval(-3600), input: 7)
        let legacy = try withProvider(try raw([baseEvent]), "agy")
        let candidate = [event("agy-1", provider: "antigravity", at: baseEvent.timestamp, input: 7)]

        XCTAssertEqual(UsageCoordinator.monotonicGateDecision(baselineRaw: legacy, providerId: "antigravity",
                                                              candidate: candidate, retentionDays: 92, now: now), .pass)
        let missing = UsageCoordinator.monotonicGateDecision(baselineRaw: legacy, providerId: "antigravity",
                                                             candidate: [], retentionDays: 92, now: now)
        guard case .preserve(_, let missingCount, _, _, _) = missing else {
            XCTAssertTrue(false, "missing legacy row must preserve"); return
        }
        XCTAssertEqual(missingCount, 1)
        let changed = UsageCoordinator.monotonicGateDecision(
            baselineRaw: legacy, providerId: "antigravity",
            candidate: [event("agy-1", provider: "antigravity", at: baseEvent.timestamp, input: 8)],
            retentionDays: 92, now: now)
        guard case .preserve(_, _, let changedCount, _, _) = changed else {
            XCTAssertTrue(false, "changed legacy row must preserve"); return
        }
        XCTAssertEqual(changedCount, 1)
    }

    func testLegacyProviderFileReplaceCanonicalizesAndPreservesForeignBytes() throws {
        let dir = makeTempDir()
        let url = dir.appendingPathComponent("ledger.jsonl")
        let antigravity = event("shared", provider: "antigravity", input: 3)
        let foreign = event("foreign", provider: "codex", input: 11)
        let rawData = try withProvider(try raw([antigravity, foreign]), "agy")
        try rawData.write(to: url)
        let ledger = UsageLedger(fileURL: url)
        let accepted = try ledger.replaceProviderSlice("antigravity",
                                                       with: [event("shared", provider: "antigravity", input: 4),
                                                              event("new", provider: "antigravity", input: 5)],
                                                       expectedRevision: ledger.loadedRevision(), preservingRaw: rawData)
        XCTAssertEqual(accepted, 2)
        let disk = try Data(contentsOf: url)
        XCTAssertFalse(String(decoding: disk, as: UTF8.self).contains("\"providerId\":\"agy\""))
        XCTAssertEqual(disk.filter { $0 == 0x0A }.count, 3)
        let foreignLine = Data(rawData.split(separator: 0x0A)[1])
        XCTAssertNotNil(disk.range(of: foreignLine), "foreign raw line remains byte-for-byte")
        let reloaded = UsageLedger(fileURL: url)
        XCTAssertEqual(reloaded.events.filter { $0.providerId == "antigravity" }.map(\.id).sorted(), ["new", "shared"])
        XCTAssertEqual(reloaded.events.first(where: { $0.id == "foreign" })?.tokens.input, 11)
        XCTAssertEqual(reloaded.totals(in: DateInterval(start: .distantPast, end: .distantFuture)).total, 20)
    }

    func testTrendsClampExpiredIntervalsToZero() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let dir = makeTempDir()
        let old = event("old", provider: "codex", at: now.addingTimeInterval(-3 * 86400), input: 99)
        try raw([old]).write(to: dir.appendingPathComponent("ledger.jsonl"))
        var settings = CoreSettings()
        settings.retentionDays = 1
        let coordinator = UsageCoordinator(dataDir: dir, settings: settings, adapters: [])
        let sem = DispatchSemaphore(value: 0)
        var trends: TrendsData?
        Task { trends = await coordinator.trendsData(days: 7, now: now); sem.signal() }
        sem.wait()
        XCTAssertEqual(trends?.daily.count, 0)
        XCTAssertEqual(trends?.thisWeekTokens, 0)
        XCTAssertEqual(trends?.lastWeekTokens, 0)
        XCTAssertEqual(trends?.rangeDays, 7)
    }

    func testTrendsWeekComparisonNeedsAFullPreviousWeek() throws {
        // Noon, so the 13-day cutoff falls inside the first of the previous seven days.
        let now = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_800_000_000)).addingTimeInterval(12 * 3600)
        let dir = makeTempDir()
        try raw([event("a", provider: "codex", at: now.addingTimeInterval(-3600), input: 5)])
            .write(to: dir.appendingPathComponent("ledger.jsonl"))
        var settings = CoreSettings()
        settings.retentionDays = 14
        let coordinator = UsageCoordinator(dataDir: dir, settings: settings, adapters: [])
        var short = settings
        short.retentionDays = 13
        let shorter = short, longer = settings
        let sem = DispatchSemaphore(value: 0)
        var seen: [Bool] = [], recomputes = 0
        Task {
            seen.append(await coordinator.trendsData(days: 7, now: now).lastWeekComplete)
            await coordinator.updateSettings(shorter)
            seen.append(await coordinator.trendsData(days: 7, now: now.addingTimeInterval(1)).lastWeekComplete)
            await coordinator.updateSettings(longer)
            seen.append(await coordinator.trendsData(days: 7, now: now.addingTimeInterval(2)).lastWeekComplete)
            recomputes = await coordinator.trendsRecomputeCount
            sem.signal()
        }
        sem.wait()
        XCTAssertEqual(seen, [true, false, true])
        XCTAssertEqual(recomputes, 1, "the later answers come from the cache, with the flag brought up to date")
    }

    func testCodexLookupIgnoresBlankCodexHome() throws {
        let home = makeTempDir()
        let binary = home.appendingPathComponent(".codex/packages/standalone/current/bin/codex")
        try FileManager.default.createDirectory(at: binary.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\n".utf8).write(to: binary)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
        for blank in ["", "  "] {
            XCTAssertEqual(CodexAppServerLimits.discoverCodexBinary(env: ["CODEX_HOME": blank], home: home, globalPaths: [])?.path,
                           binary.path)
        }
        XCTAssertNil(CodexAppServerLimits.discoverCodexBinary(env: ["CODEX_HOME": "/nonexistent"], home: home, globalPaths: []))
    }

    private func calendar(_ timeZone: String) -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: timeZone)!
        return cal
    }

    private func localDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, calendar: Calendar) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    func testDSTIntervalsUseNextLocalDay() throws {
        let la = calendar("America/Los_Angeles")
        let fallNow = localDate(2026, 11, 2, 12, calendar: la)
        let fallYesterday = RangeSelection(preset: .yesterday).interval(now: fallNow, calendar: la)
        XCTAssertEqual(fallYesterday.duration, 25 * 3600)
        let fallCustom = RangeSelection(preset: .custom, customStart: localDate(2026, 11, 1, 12, calendar: la),
                                        customEnd: localDate(2026, 11, 1, 12, calendar: la)).interval(now: fallNow, calendar: la)
        XCTAssertEqual(fallCustom.duration, 25 * 3600)

        let springNow = localDate(2026, 3, 9, 12, calendar: la)
        XCTAssertEqual(RangeSelection(preset: .yesterday).interval(now: springNow, calendar: la).duration, 23 * 3600)
        let springDay = localDate(2026, 3, 8, 12, calendar: la)
        XCTAssertEqual(DateInterval.day(containing: springDay, calendar: la).duration, 23 * 3600)
        let ordinary = localDate(2026, 2, 1, 12, calendar: la)
        XCTAssertEqual(DateInterval.day(containing: ordinary, calendar: la).duration, 86400)

        let santiago = calendar("America/Santiago")
        let santiagoDay = DateInterval.day(containing: localDate(2026, 9, 6, 12, calendar: santiago), calendar: santiago)
        let components = santiago.dateComponents([.hour], from: santiagoDay.start)
        XCTAssertEqual(components.hour, 1)
    }

    func testClassifyLineAcceptsOnlyObjectResult() throws {
        func object(_ json: String) -> [String: Any] {
            (try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]) ?? [:]
        }
        for json in [#"{"id":2,"result":null}"#, #"{"id":2,"result":"x"}"#,
                     #"{"id":2,"result":1}"#, #"{"id":2,"result":true}"#,
                     #"{"id":2,"result":[]}"#, #"{"id":2}"#] {
            XCTAssertEqual(CodexAppServerLimits.classifyLine(object(json)), .rpcError, json)
        }
        if case .result(let data) = CodexAppServerLimits.classifyLine(object(#"{"id":2,"result":{}}"#)) {
            XCTAssertEqual(data, Data("{}".utf8))
        } else {
            XCTAssertTrue(false, "empty object result must be accepted")
        }
        XCTAssertEqual(CodexAppServerLimits.classifyLine(object(#"{"id":1,"result":"x"}"#)), .ignore)
    }

    func testWriteToExitedChildFailsWithoutKillingUs() throws {
        let pipe = CodexAppServerLimits.ProcessTransport.makeStdinPipe()
        try pipe.fileHandleForReading.close()   // what the parent sees once the child has exited
        var threw = false
        do { try pipe.fileHandleForWriting.write(contentsOf: Data("x\n".utf8)) } catch { threw = true }
        XCTAssertTrue(threw, "EPIPE must surface as an error")
    }

    func testExitedTransportThrowsRepeatedly() throws {
        let script = makeTempDir().appendingPathComponent("exit.sh")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let transport = CodexAppServerLimits.ProcessTransport(binary: script)
        for _ in 0..<20 {
            var threw = false
            do { _ = try transport.fetchRateLimitsResult(timeout: 0.2) } catch { threw = true }
            XCTAssertTrue(threw, "exited child must throw")
        }
    }
}
