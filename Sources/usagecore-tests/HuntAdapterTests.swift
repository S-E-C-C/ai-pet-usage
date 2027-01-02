import Foundation
@testable import UsageCore

final class HuntAdapterTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func withEnv(_ key: String, _ value: String?, body: () throws -> Void) rethrows {
        let prev = getenv(key).map { String(cString: $0) }
        if let value { setenv(key, value, 1) } else { unsetenv(key) }
        defer {
            if let prev { setenv(key, prev, 1) } else { unsetenv(key) }
        }
        try body()
    }

    /// 候選根(未經存在性過濾)是 private 且不進 `roots`;以反射讀出,才能不依賴本機有哪些目錄。
    private func candidatePaths(_ adapter: Any) -> [String] {
        (Mirror(reflecting: adapter).descendant("candidateRoots") as? [URL] ?? []).map(\.path)
    }

    // MARK: 1. Empty / whitespace env overrides treated as unset

    func testEmptyOrWhitespaceEnvOverridesAreIgnored() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        for blank in ["", "   ", "\t \n"] {
            withEnv("CODEX_HOME", blank) {
                let urls = candidatePaths(CodexAdapter())
                XCTAssertEqual(urls, [
                    home.appendingPathComponent(".codex/sessions").path,
                    home.appendingPathComponent(".codex/archived_sessions").path,
                ])
            }
            withEnv("GROK_HOME", blank) {
                let urls = candidatePaths(GrokCodeAdapter())
                XCTAssertEqual(urls, [home.appendingPathComponent(".grok/sessions").path])
            }
            withEnv("CLAUDE_CONFIG_DIR", blank) {
                let projUrls = candidatePaths(ClaudeCodeAdapter())
                XCTAssertEqual(projUrls, [
                    home.appendingPathComponent(".claude/projects").path,
                    home.appendingPathComponent(".config/claude/projects").path,
                ])
                let cfgUrls = ClaudeCodeAdapter.defaultConfigFiles().map(\.path)
                XCTAssertEqual(cfgUrls, [home.appendingPathComponent(".claude.json").path])
            }
        }
        // Non-empty relative path still resolves relative to cwd as before.
        withEnv("CODEX_HOME", "rel-codex") {
            let urls = candidatePaths(CodexAdapter())
            XCTAssertEqual(urls.first, URL(fileURLWithPath: "rel-codex").appendingPathComponent("sessions").path)
        }
        withEnv("GROK_HOME", "rel-grok") {
            let urls = candidatePaths(GrokCodeAdapter())
            XCTAssertEqual(urls.first, URL(fileURLWithPath: "rel-grok").appendingPathComponent("sessions").path)
        }
        withEnv("CLAUDE_CONFIG_DIR", "rel-claude") {
            let projUrls = candidatePaths(ClaudeCodeAdapter())
            XCTAssertTrue(projUrls.contains(URL(fileURLWithPath: "rel-claude").appendingPathComponent("projects").path))
            let cfgUrls = ClaudeCodeAdapter.defaultConfigFiles().map(\.path)
            XCTAssertEqual(cfgUrls.first, URL(fileURLWithPath: "rel-claude").appendingPathComponent(".claude.json").path)
        }
    }

    // MARK: 2. ClaudeCodeAdapter.scopedPercent treats JSON null as absent

    func testClaudeScopedPercentTreatsJSONNullAsAbsent() throws {
        let file = makeTempDir().appendingPathComponent("claude-statusline.json")
        let future = Int(now.timeIntervalSince1970) + 3600
        try Data("""
        {
          "captured_at": "2027-01-15T07:00:00Z",
          "model_scoped": [
            {"display_name": "NullUsed", "used_percentage": null, "utilization": 25, "resets_at": \(future)},
            {"display_name": "NullShort", "used_percent": null, "utilization": 0.4, "resets_at": \(future)},
            {"display_name": "BadUsed", "used_percentage": "oops", "utilization": 25, "resets_at": \(future)},
            {"display_name": "BadShort", "used_percent": {}, "utilization": 25, "resets_at": \(future)}
          ]
        }
        """.utf8).write(to: file)
        let rows = ClaudeCodeAdapter.readModelScopedLimits(from: [file], now: now)
        XCTAssertEqual(rows.map(\.displayName), ["NullUsed", "NullShort"])
        XCTAssertEqual(rows.map { ($0.usedPercent * 10).rounded() / 10 }, [25, 40])
    }

    // MARK: 3. ColabCreditsEngine.classifyFailure offline macOS & gateway errors

    func testColabClassifyFailureOfflineMacOSErrors() {
        let networkCases = [
            "socket.gaierror: [Errno 8] nodename nor servname provided, or not known",
            "HTTPSConnectionPool: Failed to resolve 'colab.research.google.com'",
            "urllib3.exceptions.NameResolutionError: dns failed",
            "Temporary failure in name resolution",
            "OSError: [Errno 65] No route to host",
            "ConnectionResetError: Connection reset by peer",
            "HTTP 503 Service Unavailable",
            "HTTP 502 Bad Gateway",
            "HTTP 504 Gateway Timeout",
        ]
        for msg in networkCases {
            XCTAssertEqual(ColabCreditsEngine.classifyFailure(stderr: Data(msg.utf8), exitCode: 1),
                           .networkError, "expected .networkError for: \(msg)")
        }
        // Order preserved: timeout still wins before network errors, and unknown defaults to .authFailed.
        XCTAssertEqual(ColabCreditsEngine.classifyFailure(stderr: Data("timed out: bad gateway".utf8), exitCode: 1),
                       .timedOut)
        XCTAssertEqual(ColabCreditsEngine.classifyFailure(stderr: Data("failed to resolve credentials".utf8), exitCode: 1),
                       .authFailed)
        XCTAssertEqual(ColabCreditsEngine.classifyFailure(stderr: Data("unexpected failure".utf8), exitCode: 1),
                       .authFailed)
    }

    // MARK: 4. ColabCreditsFetcher.whichViaLoginShell uses last non-empty line

    func testColabWhichViaLoginShellUsesLastNonEmptyLine() throws {
        let dir = makeTempDir()
        func shell(_ name: String, _ body: String) throws -> URL {
            let url = dir.appendingPathComponent(name)
            try Data("#!/bin/bash\n\(body)\n".utf8).write(to: url)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            return url
        }
        let noisyProfile = try shell("banner", "echo 'Welcome!'\necho '  '\necho '  /opt/homebrew/bin/colab  '\necho ''")
        XCTAssertEqual(ColabCreditsFetcher.whichViaLoginShell("colab", shell: noisyProfile, timeout: 5)?.path,
                       "/opt/homebrew/bin/colab")
        XCTAssertNil(ColabCreditsFetcher.whichViaLoginShell("colab", shell: try shell("empty", "true"), timeout: 5))
        XCTAssertNil(ColabCreditsFetcher.whichViaLoginShell("colab", shell: try shell("blanks", "printf ' \\n\\t\\n'"), timeout: 5))
        XCTAssertNil(ColabCreditsFetcher.whichViaLoginShell("colab", shell: try shell("trailing", "echo /opt/homebrew/bin/colab\necho bye"), timeout: 5))
        let longPath = "/" + String(repeating: "a", count: 511)
        XCTAssertNil(ColabCreditsFetcher.whichViaLoginShell("colab", shell: try shell("long", "echo '\(longPath)'"), timeout: 5))
    }

    // MARK: 5. Subprocess stdin is /dev/null (does not block waiting on terminal/pipe)

    func testSubprocessStdInIsNullDevice() throws {
        let dir = makeTempDir()
        func script(_ name: String, _ body: String) throws -> URL {
            let url = dir.appendingPathComponent(name)
            try Data("#!/bin/bash\n\(body)\n".utf8).write(to: url)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            return url
        }
        // Replace fd 0 with an open pipe whose write end stays open: a child inheriting stdin hangs on `cat`.
        var fds: [Int32] = [0, 0]
        XCTAssertEqual(pipe(&fds), 0)
        let savedStdin = dup(STDIN_FILENO)
        XCTAssertEqual(dup2(fds[0], STDIN_FILENO), STDIN_FILENO)
        defer {
            _ = dup2(savedStdin, STDIN_FILENO)
            close(savedStdin)
            close(fds[0])
            close(fds[1])
        }

        let shell = try script("which-cat", "cat >/dev/null\necho /usr/local/bin/colab")
        XCTAssertEqual(ColabCreditsFetcher.whichViaLoginShell("colab", shell: shell, timeout: 2)?.path,
                       "/usr/local/bin/colab")

        let colab = try script("colab-cat", "cat >/dev/null\necho 'Current balance: 12.5 compute units'\necho 'Usage rate: 1.0/hr'\necho 'Active assignments: 1'")
        let colabOut = ColabCreditsFetcher.fetch(now: now, executableURL: colab)
        if case .success(let snap) = colabOut {
            XCTAssertEqual(snap.balanceUnits, 12.5, accuracy: 0.001)
        } else {
            XCTAssertTrue(false, "expected colab .success, got \(colabOut)")
        }

        let agy = try script("agy-cat", """
        cat >/dev/null
        echo '{"command":{"data":{"groups":[{"name":"Gemini Models","buckets":[{"id":"g1","name":"5h","window":"5h","remaining_fraction":0.8,"reset_time":"1970-01-01T00:00:00Z"}]}]}}}'
        """)
        let agySnap = AntigravityQuotaFetcher.fetch(now: now, executableURL: agy)
        XCTAssertNotNil(agySnap)
    }

    // MARK: 6. CursorQuotaEngine: reject non-finite & booleans; accept plan_usage

    func testCursorQuotaRejectsNonFiniteAndBooleansAndReadsSnakeCasePlan() {
        func parse(_ json: String) -> CursorQuotaOutcome {
            CursorQuotaEngine.parseResponse(statusCode: 200, data: Data(json.utf8), now: now)
        }
        // Non-finite strings and booleans rejected in percentField.
        for bad in [#""NaN""#, #""Infinity""#, #""-Infinity""#, "true", "false"] {
            XCTAssertEqual(parse(#"{"planUsage":{"autoPercentUsed":\#(bad),"apiPercentUsed":\#(bad)}}"#),
                           .noUsageData, "expected .noUsageData for \(bad)")
        }
        // Booleans rejected in millisDate; numeric strings, 0, 100, Int, Double still work.
        let ok = parse(#"{"planUsage":{"autoPercentUsed":"35.5","apiPercentUsed":100},"billingCycleStart":true,"billingCycleEnd":false}"#)
        if case .success(let snap) = ok {
            XCTAssertEqual(snap.autoPercentUsed, 35.5, accuracy: 0.001)
            XCTAssertEqual(snap.apiPercentUsed, 100.0, accuracy: 0.001)
            XCTAssertNil(snap.billingCycleStart)
            XCTAssertNil(snap.billingCycleEnd)
        } else {
            XCTAssertTrue(false, "expected .success, got \(ok)")
        }
        // Zero Int/Double works (not confused with false).
        let zeros = parse(#"{"planUsage":{"autoPercentUsed":0,"apiPercentUsed":0.0}}"#)
        if case .success(let snap) = zeros {
            XCTAssertEqual(snap.autoPercentUsed, 0.0, accuracy: 0.001)
            XCTAssertEqual(snap.apiPercentUsed, 0.0, accuracy: 0.001)
        } else {
            XCTAssertTrue(false, "expected .success for zeros, got \(zeros)")
        }
        // plan_usage accepted when planUsage is absent or JSON null, but not when planUsage is non-null invalid.
        for json in [
            #"{"plan_usage":{"auto_percent_used":42}}"#,
            #"{"planUsage":null,"plan_usage":{"autoPercentUsed":42}}"#,
        ] {
            if case .success(let snap) = parse(json) {
                XCTAssertEqual(snap.autoPercentUsed, 42.0, accuracy: 0.001)
            } else {
                XCTAssertTrue(false, "expected .success for \(json)")
            }
        }
        XCTAssertEqual(parse(#"{"planUsage":"bad","plan_usage":{"autoPercentUsed":42}}"#), .schemaBreaking)
    }

    // MARK: 7. ReportGenerator pricing table uses PricingRegistry (user wildcard beats longer built-in)

    func testReportPricingTableUserWildcardBeatsLongerBuiltin() {
        let builtinLonger = ModelPrice(
            providerId: "claude-code", modelId: "claude-opus-5-5*", displayName: "Opus 5.5",
            inputPerMillion: 4, outputPerMillion: 20, cacheReadPerMillion: 0.4,
            effectiveFrom: "2026-10-12", source: "builtin", userOverride: false)
        let userShorter = ModelPrice(
            providerId: "claude-code", modelId: "claude-opus-5*", displayName: "Opus 5 override",
            inputPerMillion: 9, outputPerMillion: 45, cacheReadPerMillion: 0.9,
            effectiveFrom: "2026-10-12", source: "custom", userOverride: true)
        let model = ModelUsageSummary(
            providerId: "claude-code", attribution: .model(id: "claude-opus-5-5-20260401"),
            tokens: TokenBreakdown(input: 1_000, output: 1_000), cost: CostResult(knownUSD: 1.0))
        let data = ReportData(
            title: "t", period: DateInterval(start: now, duration: 86_400), generatedAt: now,
            timezoneName: "UTC", totals: .zero, cost: .zero, byProvider: [], limitStates: [],
            projects: [], models: [model], buckets: [], pricingRows: [builtinLonger, userShorter],
            unknownModels: [], dataQuality: [])
        let html = ReportGenerator.generateHTML(data)
        XCTAssertTrue(html.contains("$9.000"))
        XCTAssertTrue(html.contains("(user override)"))
        XCTAssertFalse(html.contains("$4.000"))
    }

    // MARK: 8. StatusRenderer top-projects row handles non-ASCII and preserves ASCII byte-for-byte

    func testStatusRendererTopProjectsNonASCIIAndLongNames() {
        let longName = String(repeating: "x", count: 38)
        let projects = [
            ProjectSummary(projectId: "/tmp/café", projectName: "café",
                           tokens: TokenBreakdown(input: 1_000, output: 0), cost: .zero,
                           providers: ["claude-code"], topModel: nil, lastActive: now, shareOfPeriod: 0.5),
            ProjectSummary(projectId: "/tmp/alpha", projectName: "alpha",
                           tokens: TokenBreakdown(input: 600, output: 0), cost: .zero,
                           providers: ["claude-code"], topModel: nil, lastActive: now, shareOfPeriod: 0.3),
            ProjectSummary(projectId: "/tmp/\(longName)", projectName: longName,
                           tokens: TokenBreakdown(input: 400, output: 0), cost: .zero,
                           providers: ["claude-code"], topModel: nil, lastActive: now, shareOfPeriod: 0.2),
        ]
        let dash = DashboardState(
            generatedAt: now, snapshots: [], limitStates: [],
            todayTotals: TokenBreakdown(input: 2_000, output: 0), todayCost: .zero,
            todayByProvider: [], burnRateTokensPerHour: 0, burnCostPerHour: 0,
            hourly: [], topProjects: projects, models: [], dataQuality: [], lastRefreshAt: now)
        let out = StatusRenderer.statusText(dashboard: dash, headline: "test", full: false, now: now)
        let lines = out.split(separator: "\n").map(String.init)
        XCTAssertTrue(lines.contains("  café                                   1.0k   50.0%"), "non-ASCII row: \(lines)")
        XCTAssertFalse(out.contains("caf√©"))
        XCTAssertTrue(lines.contains("  alpha                                   600   30.0%"))
        XCTAssertTrue(lines.contains("  \(longName)        400   20.0%"))
    }

    // MARK: 9. ReportGenerator.activitySection survives midnight DST spring-forward (America/Santiago)

    func testReportActivitySectionDSTSpringForwardSantiago() {
        let prevTZ = NSTimeZone.default
        guard let santiago = TimeZone(identifier: "America/Santiago") else {
            return XCTAssertTrue(false, "America/Santiago timezone unavailable")
        }
        NSTimeZone.default = santiago
        defer { NSTimeZone.default = prevTZ }

        var cal = Calendar.current
        cal.timeZone = santiago
        func day(_ y: Int, _ m: Int, _ d: Int) -> Date {
            cal.startOfDay(for: cal.date(from: DateComponents(timeZone: santiago, year: y, month: m, day: d, hour: 12))!)
        }
        let d5 = day(2026, 9, 5)
        let d6 = day(2026, 9, 6) // midnight DST spring-forward: 00:00 -> 01:00
        let d7 = day(2026, 9, 7)
        let d8 = day(2026, 9, 8)
        let d9 = day(2026, 9, 9)
        let d10 = day(2026, 9, 10)
        let heat = [
            DayBucket(day: d5, tokens: 100),
            DayBucket(day: d6, tokens: 200),
            DayBucket(day: d7, tokens: 300),
            DayBucket(day: d8, tokens: 400),
            DayBucket(day: d9, tokens: 500),
        ]
        let data = ReportData(
            title: "dst", period: DateInterval(start: d5, end: d10), generatedAt: d10,
            timezoneName: "America/Santiago", totals: .zero, cost: .zero, byProvider: [],
            limitStates: [], projects: [], models: [], buckets: [], pricingRows: [],
            unknownModels: [], dataQuality: [], dailyHeat: heat)
        let html = ReportGenerator.generateHTML(data)
        XCTAssertTrue(html.contains("title=\"2026-09-06 · 200 tokens\""))
        XCTAssertTrue(html.contains("title=\"2026-09-07 · 300 tokens\""))
        XCTAssertTrue(html.contains("title=\"2026-09-08 · 400 tokens\""))
        XCTAssertTrue(html.contains("title=\"2026-09-09 · 500 tokens\""))
    }

    // MARK: 10. ClaudeScopedDisplay propagates .stale confidence from base.weekly

    func testClaudeScopedDisplayPropagatesStaleConfidence() {
        let row = ModelScopedLimitWindow(displayName: "Fable", usedPercent: 50,
                                         resetsAt: now.addingTimeInterval(3600), observedAt: now)
        func expandedConfidence(baseWeeklyConfidence: Confidence) -> Confidence? {
            let base = ProviderLimitState(
                providerId: "claude-code",
                fiveHour: LimitWindowState(windowMinutes: 300, confidence: .high),
                weekly: LimitWindowState(usedPercent: 10, windowMinutes: 10_080, confidence: baseWeeklyConfidence),
                modelScopedWeekly: [row])
            return ClaudeScopedDisplay.expandLimitStates([base])
                .first(where: { $0.providerId == ClaudeScopedDisplay.fableId })?.weekly.confidence
        }
        XCTAssertEqual(expandedConfidence(baseWeeklyConfidence: .stale), .stale)
        XCTAssertEqual(expandedConfidence(baseWeeklyConfidence: .high), .high)
        XCTAssertEqual(expandedConfidence(baseWeeklyConfidence: .estimated), .high)
    }

    // MARK: 11. UsageCLIJSON.localDayFormatter produces POSIX Gregorian date_local

    func testUsageCLIJSONLocalDayFormatterUsesPOSIXLocale() throws {
        let saved = NSTimeZone.default
        NSTimeZone.default = TimeZone(identifier: "Asia/Tokyo")!
        defer { NSTimeZone.default = saved }
        let fixed = Date(timeIntervalSince1970: 1_798_012_800) // 2026-12-23T08:00:00Z, local 17:00
        let json = UsageCLIJSON.renderSchema1(dashboard: .empty, enabledProviders: [], pricesAsOf: "2026-12-01", now: fixed)
        let obj = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
        XCTAssertEqual(obj?["date_local"] as? String, "2026-12-23")
        XCTAssertNil(obj?["date_" + "utc"])
        // Local date differs from the UTC date: 2026-12-23T16:00Z is 2026-12-24 01:00 in Tokyo.
        let lateUTC = Date(timeIntervalSince1970: 1_798_012_800 + 8 * 3600)
        let late = UsageCLIJSON.renderSchema1(dashboard: .empty, enabledProviders: [], pricesAsOf: "2026-12-01", now: lateUTC)
        let lateObj = try JSONSerialization.jsonObject(with: Data(late.utf8)) as? [String: Any]
        XCTAssertEqual(lateObj?["date_local"] as? String, "2026-12-24")
    }
}
