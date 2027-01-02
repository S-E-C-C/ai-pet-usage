import Foundation
@testable import UsageCore

final class WidgetSnapshotTests: XCTestCase {
    func testBuilderIncludesColabCreditRowWhenEnabled() {
        let now = Date()
        let dash = DashboardState(
            generatedAt: now,
            snapshots: [],
            limitStates: [],
            todayTotals: .zero,
            todayCost: .zero,
            todayByProvider: [],
            burnRateTokensPerHour: 0,
            burnCostPerHour: 0,
            hourly: [],
            topProjects: [],
            models: [],
            dataQuality: [],
            lastRefreshAt: now
        )
        let colab = ColabCreditsSnapshot(balanceUnits: 169.77, consumptionRatePerHour: 6.73,
                                         activeAssignments: 1, fetchedAt: now)
        let snap = WidgetSnapshotBuilder.build(
            dashboard: dash,
            limitStates: [],
            enabledProviders: [],
            colabCreditsEnabled: true,
            colabSnapshot: colab
        )
        XCTAssertEqual(snap.creditRows.count, 1)
        XCTAssertEqual(snap.creditRows[0].id, "colab")
        XCTAssertEqual(snap.creditRows[0].primary, "169.77CU")
        XCTAssertEqual(snap.creditRows[0].secondary, "6.73/h")
        XCTAssertTrue(WidgetSnapshotStore.isPopulated(snap))
        let off = WidgetSnapshotBuilder.build(
            dashboard: dash, limitStates: [], enabledProviders: [],
            colabCreditsEnabled: false, colabSnapshot: colab)
        XCTAssertTrue(off.creditRows.isEmpty)
    }

    func testBuilderFiltersDisabledProviders() {
        let now = Date()
        let limits = [
            ProviderLimitState(
                providerId: "codex",
                fiveHour: LimitWindowState(usedPercent: 40, windowMinutes: 300, confidence: .high),
                weekly: LimitWindowState(usedPercent: 55, windowMinutes: 10_080, confidence: .high)
            ),
            ProviderLimitState(
                providerId: "grok-code",
                fiveHour: LimitWindowState(usedPercent: 10, windowMinutes: 300, confidence: .estimated),
                weekly: LimitWindowState(usedPercent: 30, windowMinutes: 10_080, confidence: .estimated)
            ),
        ]
        let dash = DashboardState(
            generatedAt: now,
            snapshots: [],
            limitStates: limits,
            todayTotals: .zero,
            todayCost: .zero,
            todayByProvider: [],
            burnRateTokensPerHour: 0,
            burnCostPerHour: 0,
            hourly: [],
            topProjects: [],
            models: [],
            dataQuality: [],
            lastRefreshAt: now
        )
        let snap = WidgetSnapshotBuilder.build(
            dashboard: dash,
            limitStates: limits,
            enabledProviders: ["codex"]
        )
        XCTAssertEqual(snap.rows.map { $0.providerId }, ["codex"])

        // 契約:Grok 只出 weekly 欄;5h 即使有值(10)也永不發佈。
        let grokOnly = WidgetSnapshotBuilder.build(
            dashboard: dash,
            limitStates: limits,
            enabledProviders: ["grok-code"]
        )
        XCTAssertEqual(grokOnly.rows.map { $0.providerId }, ["grok-code"])
        XCTAssertNil(grokOnly.rows.first?.fiveHourPercent)
        XCTAssertEqual(grokOnly.rows.first?.weeklyPercent, 30)
        XCTAssertEqual(grokOnly.rows.first?.weeklyEstimated, true)
        XCTAssertEqual(grokOnly.rows.first?.hidesFiveHourMeter, true)
        XCTAssertTrue(grokOnly.rows.first?.widgetSinglePeriodColumn ?? false)
        // A missing 5h value on a two-window provider must keep its 5h slot ("–"), not collapse.
        let missingFive = WidgetSnapshotRow(providerId: "opencode", shortName: "OpenCode", code: "OC",
                                            dotColor: 0xCA8A04, fiveHourPercent: nil, weeklyPercent: 33, idle: false)
        XCTAssertFalse(missingFive.widgetSinglePeriodColumn)
        let claudeNoFive = WidgetSnapshotRow(providerId: "claude-code", shortName: "Claude", code: "CC",
                                             dotColor: 0xD97757, fiveHourPercent: nil, weeklyPercent: 20, idle: false)
        XCTAssertFalse(claudeNoFive.widgetSinglePeriodColumn)
        let cursorPlan = WidgetSnapshotRow(providerId: "cursor-ide-auto", shortName: "Cursor", code: "CU",
                                           dotColor: 0x000000, fiveHourPercent: nil, weeklyPercent: 40, idle: false)
        XCTAssertTrue(cursorPlan.widgetSinglePeriodColumn)
        XCTAssertEqual(cursorPlan.periodWindowName, "month")
        XCTAssertEqual(WidgetSnapshotRow(providerId: "cursor-ide-api", shortName: "Cursor API", code: "CA",
                                         dotColor: 0, fiveHourPercent: nil, weeklyPercent: 75, idle: false)
                        .periodWindowName, "month")
        XCTAssertEqual(grokOnly.rows.first?.periodWindowName, "week")
        XCTAssertEqual(claudeNoFive.periodWindowName, "week")
        let codexRow = snap.rows.first { $0.providerId == "codex" }
        XCTAssertEqual(codexRow?.weeklyEstimated, false)
    }

    func testWidgetExtensionReadPrefersSupportBeforeShared() {
        let dir = makeTempDir()
        setenv("AIPET_DATA_DIR", dir.path, 1)
        defer { unsetenv("AIPET_DATA_DIR") }
        let root = makeTempDir()
        setenv("AIPET_SHARED_MIRROR_ROOT", root.path, 1)
        defer { unsetenv("AIPET_SHARED_MIRROR_ROOT") }
        try? FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: 0o1777)], ofItemAtPath: root.path)

        let support = WidgetSnapshotPaths.supportFileURL()
        let shared = WidgetSnapshotPaths.sharedFileURL()
        try? FileManager.default.createDirectory(at: shared.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        try? FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: 0o700)],
            ofItemAtPath: shared.deletingLastPathComponent().path)
        let inSupport = WidgetSnapshot(generatedAt: Date(timeIntervalSince1970: 100),
                                       todayTokens: 1, todayCostUSD: nil, todayCostIsEstimated: false, rows: [])
        let inShared = WidgetSnapshot(generatedAt: Date(timeIntervalSince1970: 200),
                                      todayTokens: 2, todayCostUSD: nil, todayCostIsEstimated: false, rows: [])
        try? AtomicJSON.write(inSupport, to: support)
        WidgetSnapshotPaths.writeSharedMirror(inShared)
        defer {
            try? FileManager.default.removeItem(at: support)
            try? FileManager.default.removeItem(at: shared)
        }

        let fromWidget = WidgetSnapshotStore.read(from: .widgetExtension)
        XCTAssertEqual(fromWidget?.todayTokens, 2, "sandboxed widget reads shared mirror before App Support")
        let fromDefault = WidgetSnapshotStore.read(from: .default)
        XCTAssertEqual(fromDefault?.todayTokens, 2)
    }

    func testBuilderIgnoresNonFinitePercents() {
        let now = Date()
        var bad = ProviderLimitState(
            providerId: "codex",
            fiveHour: LimitWindowState(usedPercent: 1, windowMinutes: 300, confidence: .high),
            weekly: LimitWindowState(usedPercent: 10, windowMinutes: 10_080, confidence: .high)
        )
        bad.fiveHour.usedPercent = .nan
        let dash = DashboardState(
            generatedAt: now, snapshots: [], limitStates: [bad], todayTotals: .zero, todayCost: .zero,
            todayByProvider: [], burnRateTokensPerHour: 0, burnCostPerHour: 0, hourly: [], topProjects: [],
            models: [], dataQuality: [], lastRefreshAt: now)
        let snap = WidgetSnapshotBuilder.build(dashboard: dash, limitStates: [bad], enabledProviders: ["codex"])
        XCTAssertEqual(snap.rows.first?.fiveHourPercent, nil)
        XCTAssertEqual(snap.rows.first?.weeklyPercent, 10)
    }

    func testBuilderMarksEstimatedFiveHour() {
        let now = Date()
        let st = ProviderLimitState(
            providerId: "codex",
            fiveHour: LimitWindowState(usedPercent: 55, windowMinutes: 300, confidence: .estimated),
            weekly: LimitWindowState(usedPercent: 10, windowMinutes: 10_080, confidence: .high)
        )
        let dash = DashboardState(
            generatedAt: now, snapshots: [], limitStates: [st], todayTotals: .zero, todayCost: .zero,
            todayByProvider: [], burnRateTokensPerHour: 0, burnCostPerHour: 0, hourly: [], topProjects: [],
            models: [], dataQuality: [], lastRefreshAt: now)
        let snap = WidgetSnapshotBuilder.build(dashboard: dash, limitStates: [st], enabledProviders: ["codex"])
        XCTAssertTrue(snap.rows.first?.fiveHourEstimated == true)
        XCTAssertEqual(snap.rows.count, 1)
        let row = snap.rows[0]
        let urgent = WidgetSnapshot.urgentCandidates(row, now: now).first { $0.window == .fiveHour }
        XCTAssertTrue(urgent?.estimated == true)
    }

    func testBuilderOmitsUnknownConfidencePercents() {
        let now = Date()
        let st = ProviderLimitState(
            providerId: "codex",
            fiveHour: LimitWindowState(usedPercent: 44, windowMinutes: 300, confidence: .unknown),
            weekly: LimitWindowState(usedPercent: 66, windowMinutes: 10_080, confidence: .high)
        )
        let dash = DashboardState(
            generatedAt: now, snapshots: [], limitStates: [st], todayTotals: .zero, todayCost: .zero,
            todayByProvider: [], burnRateTokensPerHour: 0, burnCostPerHour: 0, hourly: [], topProjects: [],
            models: [], dataQuality: [], lastRefreshAt: now)
        let snap = WidgetSnapshotBuilder.build(dashboard: dash, limitStates: [st], enabledProviders: ["codex"])
        XCTAssertNil(snap.rows.first?.fiveHourPercent)
        XCTAssertEqual(snap.rows.first?.weeklyPercent, 66)
    }

    func testStaleFiveHourDoesNotBeatLivePeriodUrgency() {
        let now = Date()
        let staleFive = ProviderLimitState(
            providerId: "codex",
            fiveHour: LimitWindowState(usedPercent: 95, windowMinutes: 300, confidence: .stale),
            weekly: LimitWindowState(usedPercent: 20, windowMinutes: 10_080, confidence: .high)
        )
        let dash = DashboardState(
            generatedAt: now, snapshots: [], limitStates: [staleFive], todayTotals: .zero, todayCost: .zero,
            todayByProvider: [], burnRateTokensPerHour: 0, burnCostPerHour: 0, hourly: [], topProjects: [],
            models: [], dataQuality: [], lastRefreshAt: now)
        let snap = WidgetSnapshotBuilder.build(
            dashboard: dash, limitStates: [staleFive], enabledProviders: ["codex"])
        let urgent = snap.mostUrgentLimit(now: now)
        XCTAssertEqual(urgent?.window, .period)
        XCTAssertEqual(urgent?.percent, 20)
    }

    /// Regression (2026-11-19): with 7 other providers, the 8-row cap plus Cursor sorting last
    /// (api < auto by id) silently dropped "Cursor Auto". Every provider must reach the widget.
    func testBuilderKeepsBothCursorQuotaRowsAfterOtherProviders() {
        let now = Date()
        func st(_ id: String, _ five: Double?, _ week: Double) -> ProviderLimitState {
            ProviderLimitState(
                providerId: id,
                fiveHour: LimitWindowState(usedPercent: five, windowMinutes: 300, confidence: .high),
                weekly: LimitWindowState(usedPercent: week, windowMinutes: 10_080, confidence: .high))
        }
        let limits = [
            st("cursor-ide-api", nil, 61), st("cursor-ide-auto", nil, 12),
            st("codex", 7, 78), st("claude-code", 28, 94), st("claude-code-fable", nil, 41),
            st("antigravity-gemini", 78, 51), st("antigravity-claude-gpt", 0, 0),
            st("antigravity-argon", nil, 22), st("grok-code", nil, 100),
        ]
        let dash = DashboardState(
            generatedAt: now, snapshots: [], limitStates: limits, todayTotals: .zero, todayCost: .zero,
            todayByProvider: [], burnRateTokensPerHour: 0, burnCostPerHour: 0, hourly: [], topProjects: [],
            models: [], dataQuality: [], lastRefreshAt: now)
        let snap = WidgetSnapshotBuilder.build(
            dashboard: dash, limitStates: limits,
            enabledProviders: ["codex", "claude-code", "antigravity", "grok-code", "cursor-ide"])
        XCTAssertEqual(snap.rows.map { $0.providerId }, [
            "codex", "claude-code", "claude-code-fable",
            "antigravity-gemini", "antigravity-claude-gpt", "antigravity-argon",
            "grok-code", "cursor-ide-auto", "cursor-ide-api",
        ])
        XCTAssertEqual(snap.rows.first { $0.providerId == "cursor-ide-auto" }?.shortName, "Cursor")
    }

    /// Review fix (sol3/grok8): an unknown provider with an empty display name must not render a blank row.
    func testUnknownProviderEmptyNameFallsBackToId() {
        XCTAssertEqual(WidgetProviderChrome.meta(for: "custom-x", displayName: "").shortName, "custom-x")
        XCTAssertEqual(WidgetProviderChrome.meta(for: "custom-x", displayName: "  ").shortName, "custom-x")
        XCTAssertEqual(WidgetProviderChrome.meta(for: "custom-x", displayName: "Foo").shortName, "Foo")
        XCTAssertEqual(WidgetProviderChrome.meta(for: "custom-x", displayName: "").code, "CU")
    }

    func testIsPopulatedRejectsEmptyPreviewShapedSnapshot() {
        let stale = WidgetSnapshot(generatedAt: .distantPast, todayTokens: 0, todayCostUSD: nil,
                                   todayCostIsEstimated: false, rows: [])
        XCTAssertFalse(WidgetSnapshotStore.isPopulated(stale))
    }

    func testOverrideMirrorRootIsNeverChmodded() throws {
        let root = makeTempDir()
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: 0o700)], ofItemAtPath: root.path)
        setenv("AIPET_SHARED_MIRROR_ROOT", root.path, 1)
        defer { unsetenv("AIPET_SHARED_MIRROR_ROOT") }
        XCTAssertNil(SharedMirrorGate.prepareWriteContext(), "non-sticky override root must skip the mirror")
        let mode = try FileManager.default.attributesOfItem(atPath: root.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o700, "override root mode must not be changed to 1777")
    }

    func testSharedMirrorRejectsSymlinkedUIDDirectory() throws {
        let root = makeTempDir()
        setenv("AIPET_SHARED_MIRROR_ROOT", root.path, 1)
        defer { unsetenv("AIPET_SHARED_MIRROR_ROOT") }
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: 0o1777)], ofItemAtPath: root.path)
        let uidDir = root.appendingPathComponent("\(getuid())")
        try FileManager.default.createDirectory(at: uidDir, withIntermediateDirectories: true)
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: 0o700)], ofItemAtPath: uidDir.path)
        let snap = WidgetSnapshot(
            generatedAt: Date(timeIntervalSince1970: 50),
            todayTokens: 7,
            todayCostUSD: nil,
            todayCostIsEstimated: false,
            rows: [])
        WidgetSnapshotPaths.writeSharedMirror(snap)
        XCTAssertEqual(SharedMirrorGate.readSnapshotJSON().flatMap {
            try? AtomicJSON.decoder().decode(WidgetSnapshot.self, from: $0)
        }?.todayTokens, 7)
        try FileManager.default.removeItem(at: uidDir)
        let other = makeTempDir()
        try FileManager.default.createSymbolicLink(atPath: uidDir.path, withDestinationPath: other.path)
        XCTAssertNil(SharedMirrorGate.readSnapshotJSON())
        XCTAssertNil(SharedMirrorGate.prepareWriteContext())
    }

    func testACLAbsentErrnoClassification() {
        // acl_get_fd_np 回 nil 的 errno 分類(codex code-r15 #2 + r16 #1)。純函式,可攜、不需
        // 真的 ACL-unsupported FS:良性(無 ACL / FS 不支援)= 無 ACL;真失敗要 fail closed。
        for e in [ENOENT, EOPNOTSUPP, ENOTSUP] {
            XCTAssertTrue(ExtendedACL.aclAbsentErrno(e), "errno \(e) 應視為『無 ACL』")
        }
        for e in [EACCES, EPERM, EINVAL, EBADF, ENOMEM] {
            XCTAssertFalse(ExtendedACL.aclAbsentErrno(e), "errno \(e) 是真查詢失敗,必須 fail closed")
        }
        // EOPNOTSUPP 與 ENOTSUP 在 Darwin 上是不同值(grok code-r13 實測),兩者都要涵蓋
        XCTAssertTrue(EOPNOTSUPP != ENOTSUP, "Darwin 上兩者不同值,分類必須各自涵蓋")
    }

    func testEmptyExtendedACLObjectAllowed() throws {
        let path = makeTempDir().appendingPathComponent("probe").path
        FileManager.default.createFile(atPath: path, contents: Data([0x41]), attributes: nil)
        let fd = open(path, O_RDWR)
        guard fd >= 0 else {
            throw XCTSkip("open failed")
        }
        defer { close(fd) }
        guard let empty = acl_init(0) else {
            throw XCTSkip("acl_init failed")
        }
        defer { acl_free(UnsafeMutableRawPointer(empty)) }
        guard acl_set_fd_np(fd, empty, ACL_TYPE_EXTENDED) == 0 else {
            throw XCTSkip("acl_set_fd_np unsupported")
        }
        XCTAssertTrue(ExtendedACL.fdHasNoEffectiveExtendedACL(fd))
    }

    /// 真的帶 ACE 的檔:必須偵測得到,clearExtendedACL 後必須確實清掉。
    func testRealExtendedACLIsDetectedAndCleared() throws {
        let path = makeTempDir().appendingPathComponent("probe").path
        FileManager.default.createFile(atPath: path, contents: Data([0x41]), attributes: nil)
        let setACL = Process()
        setACL.executableURL = URL(fileURLWithPath: "/bin/chmod")
        setACL.arguments = ["+a", "everyone allow read", path]
        setACL.standardError = Pipe()
        try setACL.run(); setACL.waitUntilExit()
        guard setACL.terminationStatus == 0 else {
            throw XCTSkip("chmod +a unsupported here")
        }
        let fd = open(path, O_RDWR)
        XCTAssertTrue(fd >= 0, "open failed")
        defer { close(fd) }
        XCTAssertFalse(ExtendedACL.fdHasNoEffectiveExtendedACL(fd), "帶 ACE 的檔必須被偵測到")
        XCTAssertTrue(ExtendedACL.clearExtendedACL(fd))
        XCTAssertTrue(ExtendedACL.fdHasNoEffectiveExtendedACL(fd), "清除後不得再帶 ACE")
    }

    func testReadPrefersNewestPopulatedSnapshotAcrossLocations() throws {
        let dir = makeTempDir()
        setenv("AIPET_DATA_DIR", dir.path, 1)
        defer { unsetenv("AIPET_DATA_DIR") }
        let root = makeTempDir()
        setenv("AIPET_SHARED_MIRROR_ROOT", root.path, 1)
        defer { unsetenv("AIPET_SHARED_MIRROR_ROOT") }
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: 0o1777)], ofItemAtPath: root.path)
        let support = WidgetSnapshotPaths.supportFileURL()
        let shared = WidgetSnapshotPaths.sharedFileURL()
        try FileManager.default.createDirectory(
            at: shared.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: 0o700)],
            ofItemAtPath: shared.deletingLastPathComponent().path)
        let stale = WidgetSnapshot(
            generatedAt: Date(timeIntervalSince1970: 10),
            todayTokens: 1, todayCostUSD: nil, todayCostIsEstimated: false, rows: [])
        let fresh = WidgetSnapshot(
            generatedAt: Date(timeIntervalSince1970: 900),
            todayTokens: 9, todayCostUSD: nil, todayCostIsEstimated: false, rows: [])
        try? AtomicJSON.write(stale, to: support)
        WidgetSnapshotPaths.writeSharedMirror(fresh)
        defer {
            try? FileManager.default.removeItem(at: support)
            try? FileManager.default.removeItem(at: shared)
        }
        XCTAssertEqual(WidgetSnapshotStore.read(from: .default)?.todayTokens, 9)
    }

    func testReadNewestEmptySnapshotClearsStaleData() throws {
        let dir = makeTempDir()
        setenv("AIPET_DATA_DIR", dir.path, 1)
        defer { unsetenv("AIPET_DATA_DIR") }
        let root = makeTempDir()
        setenv("AIPET_SHARED_MIRROR_ROOT", root.path, 1)
        defer { unsetenv("AIPET_SHARED_MIRROR_ROOT") }
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: 0o1777)], ofItemAtPath: root.path)
        let support = WidgetSnapshotPaths.supportFileURL()
        let shared = WidgetSnapshotPaths.sharedFileURL()
        try FileManager.default.createDirectory(
            at: shared.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: 0o700)],
            ofItemAtPath: shared.deletingLastPathComponent().path)
        let stale = WidgetSnapshot(
            generatedAt: Date(timeIntervalSince1970: 10),
            todayTokens: 42, todayCostUSD: nil, todayCostIsEstimated: false, rows: [])
        let cleared = WidgetSnapshot.empty
        var freshCleared = cleared
        freshCleared.generatedAt = Date(timeIntervalSince1970: 900)
        try? AtomicJSON.write(stale, to: support)
        WidgetSnapshotPaths.writeSharedMirror(freshCleared)
        defer {
            try? FileManager.default.removeItem(at: support)
            try? FileManager.default.removeItem(at: shared)
        }
        let read = WidgetSnapshotStore.read(from: .default)
        XCTAssertEqual(read?.generatedAt, freshCleared.generatedAt)
        XCTAssertFalse(WidgetSnapshotStore.isPopulated(read ?? .empty))
    }

    func testStoreRoundTripInSupportPath() {
        let dir = makeTempDir()
        setenv("AIPET_DATA_DIR", dir.path, 1)
        defer { unsetenv("AIPET_DATA_DIR") }
        // write() also mirrors to the shared root — keep it off the real /Users/Shared mirror.
        let root = makeTempDir()
        setenv("AIPET_SHARED_MIRROR_ROOT", root.path, 1)
        defer { unsetenv("AIPET_SHARED_MIRROR_ROOT") }
        try? FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: 0o1777)], ofItemAtPath: root.path)

        let snap = WidgetSnapshot(
            generatedAt: Date(),
            todayTokens: 99,
            todayCostUSD: 1.5,
            todayCostIsEstimated: true,
            rows: []
        )
        WidgetSnapshotStore.write(snap)
        let read = WidgetSnapshotStore.read()
        XCTAssertEqual(read?.todayTokens, 99)
        XCTAssertEqual(read?.todayCostUSD, 1.5)
    }

    func testDataDirOnlyReadSkipsProductionSharedMirror() {
        // Inspect the candidate list only: never write to (or delete) the real /Users/Shared mirror.
        let dir = makeTempDir()
        setenv("AIPET_DATA_DIR", dir.path, 1)
        defer { unsetenv("AIPET_DATA_DIR") }
        let support = WidgetSnapshotPaths.supportFileURL()
        XCTAssertTrue(support.path.hasPrefix(dir.path))
        XCTAssertEqual(WidgetSnapshotStore.WidgetReadContext.default.candidateURLs, [support])
    }

    func testEmptyMirrorOverrideKeepsDataDirIsolation() {
        // An empty override falls back to the production mirror root, so it must not re-enable shared I/O.
        let dir = makeTempDir()
        setenv("AIPET_DATA_DIR", dir.path, 1)
        setenv("AIPET_SHARED_MIRROR_ROOT", "", 1)
        defer { unsetenv("AIPET_DATA_DIR"); unsetenv("AIPET_SHARED_MIRROR_ROOT") }
        XCTAssertEqual(
            WidgetSnapshotStore.WidgetReadContext.default.candidateURLs,
            [WidgetSnapshotPaths.supportFileURL()])
    }

    func testMirrorOverrideAloneSkipsAppGroupReadsAndWrites() {
        let root = makeTempDir()
        setenv("AIPET_SHARED_MIRROR_ROOT", root.path, 1)
        defer { unsetenv("AIPET_SHARED_MIRROR_ROOT") }
        XCTAssertFalse(WidgetSnapshotStore.usesAppGroup)
        unsetenv("AIPET_SHARED_MIRROR_ROOT")
        XCTAssertTrue(WidgetSnapshotStore.usesAppGroup)
    }

    func testWeeklyStaleLabelNilWhenNoAsOf() {
        let now = Date()
        let row = WidgetSnapshotRow(
            providerId: "claude-code",
            shortName: "Claude",
            code: "cc",
            dotColor: 0,
            fiveHourPercent: 10,
            weeklyPercent: 40,
            idle: false,
            weeklyAsOf: nil,
            weeklyResetAt: now.addingTimeInterval(3600)
        )
        XCTAssertNil(row.weeklyStaleLabel(now: now))
        XCTAssertFalse(row.isWeeklyStale(now: now))
    }

    func testWeeklyStaleWhenResetPassedAndNoAsOf() {
        let now = Date()
        let row = WidgetSnapshotRow(
            providerId: "codex",
            shortName: "Codex",
            code: "cx",
            dotColor: 0,
            fiveHourPercent: 10,
            weeklyPercent: 99,
            idle: false,
            weeklyAsOf: nil,
            weeklyResetAt: now.addingTimeInterval(-1)
        )
        XCTAssertNil(row.weeklyStaleLabel(now: now))
        XCTAssertTrue(row.isWeeklyStale(now: now))
    }

    func testFiveHourStaleAtResetBoundary() {
        let reset = Date(timeIntervalSince1970: 3_000_000)
        let row = WidgetSnapshotRow(
            providerId: "codex",
            shortName: "Codex",
            code: "cx",
            dotColor: 0,
            fiveHourPercent: 90,
            weeklyPercent: 10,
            idle: false,
            fiveHourResetAt: reset
        )
        XCTAssertFalse(row.isFiveHourStale(now: reset.addingTimeInterval(-1)))
        XCTAssertTrue(row.isFiveHourStale(now: reset))
        XCTAssertEqual(row.fiveHourStaleLabel(now: reset), "past reset")
        XCTAssertNil(row.fiveHourStaleLabel(now: reset.addingTimeInterval(-1)))
    }

    func testPeriodStaleDetailPastResetWithoutAsOf() {
        let now = Date()
        let row = WidgetSnapshotRow(
            providerId: "codex",
            shortName: "Codex",
            code: "cx",
            dotColor: 0,
            fiveHourPercent: 1,
            weeklyPercent: 80,
            idle: false,
            weeklyAsOf: nil,
            weeklyResetAt: now.addingTimeInterval(-60)
        )
        XCTAssertEqual(row.periodStaleDetail(now: now), "past reset")
        XCTAssertEqual(row.urgentStaleDetail(window: .period, now: now), "past reset")
    }

    func testUrgentStaleDetailFiveHourVersusWeekly() {
        let now = Date()
        let row = WidgetSnapshotRow(
            providerId: "codex",
            shortName: "Codex",
            code: "cx",
            dotColor: 0,
            fiveHourPercent: 99,
            weeklyPercent: 40,
            idle: false,
            weeklyAsOf: now.addingTimeInterval(-3600),
            fiveHourResetAt: now.addingTimeInterval(-1)
        )
        XCTAssertEqual(row.urgentStaleDetail(window: .fiveHour, now: now), "past reset")
        XCTAssertEqual(row.urgentStaleDetail(window: .period, now: now), "as of 1h ago")
    }

    func testWeeklyStaleAtResetBoundary() {
        let reset = Date(timeIntervalSince1970: 2_000_000)
        let row = WidgetSnapshotRow(
            providerId: "codex",
            shortName: "Codex",
            code: "cx",
            dotColor: 0,
            fiveHourPercent: nil,
            weeklyPercent: 50,
            idle: false,
            weeklyResetAt: reset
        )
        XCTAssertFalse(row.isWeeklyStale(now: reset.addingTimeInterval(-1)))
        XCTAssertTrue(row.isWeeklyStale(now: reset))
    }

    func testWeeklyStaleLabelNilWhenNoWeeklyPercent() {
        let now = Date()
        let row = WidgetSnapshotRow(
            providerId: "claude-code",
            shortName: "Claude",
            code: "cc",
            dotColor: 0,
            fiveHourPercent: 10,
            weeklyPercent: nil,
            idle: false,
            weeklyAsOf: now.addingTimeInterval(-3600)
        )
        XCTAssertNil(row.weeklyStaleLabel(now: now))
        XCTAssertFalse(row.isWeeklyStale(now: now))
    }

    func testWeeklyStaleLabelTenHoursAgo() {
        let now = Date()
        let row = WidgetSnapshotRow(
            providerId: "claude-code",
            shortName: "Claude",
            code: "cc",
            dotColor: 0,
            fiveHourPercent: 10,
            weeklyPercent: 39,
            idle: false,
            weeklyAsOf: now.addingTimeInterval(-10 * 3600)
        )
        XCTAssertEqual(row.weeklyStaleLabel(now: now), "as of 10h ago")
        XCTAssertTrue(row.isWeeklyStale(now: now))
    }

    func testWeeklyStaleLabelFutureSkew() {
        let now = Date()
        let row = WidgetSnapshotRow(
            providerId: "claude-code",
            shortName: "Claude",
            code: "cc",
            dotColor: 0,
            fiveHourPercent: 10,
            weeklyPercent: 39,
            idle: false,
            weeklyAsOf: now.addingTimeInterval(5 * 60)
        )
        XCTAssertEqual(row.weeklyStaleLabel(now: now), "stale")
        XCTAssertTrue(row.isWeeklyStale(now: now))
    }

    func testWeeklyStaleLabelUnderThreshold() {
        let now = Date()
        let row = WidgetSnapshotRow(
            providerId: "claude-code",
            shortName: "Claude",
            code: "cc",
            dotColor: 0,
            fiveHourPercent: 10,
            weeklyPercent: 39,
            idle: false,
            weeklyAsOf: now.addingTimeInterval(-10 * 60)
        )
        XCTAssertNil(row.weeklyStaleLabel(now: now))
        XCTAssertFalse(row.isWeeklyStale(now: now))
    }

    func testWeeklyStaleLabelAgesAfterSnapshotBuild() {
        let builtAt = Date(timeIntervalSince1970: 1_000_000)
        let observed = builtAt.addingTimeInterval(-20 * 60)
        let row = WidgetSnapshotRow(
            providerId: "claude-code",
            shortName: "Claude",
            code: "cc",
            dotColor: 0,
            fiveHourPercent: 10,
            weeklyPercent: 39,
            idle: false,
            weeklyAsOf: observed
        )
        XCTAssertNil(row.weeklyStaleLabel(now: builtAt))
        let twoHoursLater = builtAt.addingTimeInterval(2 * 3600)
        XCTAssertEqual(row.weeklyStaleLabel(now: twoHoursLater), "as of 2h ago")
    }

    func testWidgetSnapshotRowWeeklyAsOfJSONRoundTrip() throws {
        let asOf = Date(timeIntervalSince1970: 1_700_000_000)
        let row = WidgetSnapshotRow(
            providerId: "claude-code",
            shortName: "Claude",
            code: "cc",
            dotColor: 0xFF0000,
            fiveHourPercent: 5,
            weeklyPercent: 39,
            idle: false,
            weeklyAsOf: asOf
        )
        let data = try JSONEncoder().encode(row)
        let decoded = try JSONDecoder().decode(WidgetSnapshotRow.self, from: data)
        XCTAssertEqual(decoded.weeklyAsOf, asOf)
        XCTAssertEqual(decoded.weeklyPercent, 39)
    }

    /// Snapshots written before today became the local day (no `todayIsLocalDay` key) carry UTC-day totals;
    /// the widget must not show them as local "today" even when `generatedAt` falls on the local day.
    func testLegacyUTCDaySnapshotIsNotTodayAfterLocalDaySwitch() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        let generated = Date(timeIntervalSince1970: 1_798_734_600) // 2026-12-30T15:30Z = Dec 31 00:30 Tokyo
        let now = generated.addingTimeInterval(1_800)              // Dec 31 01:00 Tokyo
        let snap = WidgetSnapshot(generatedAt: generated, todayTokens: 500, todayCostUSD: 1, todayCostIsEstimated: false,
                                  rows: [], creditRows: [])
        XCTAssertTrue(snap.isFromSameDay(as: now, calendar: cal))
        let data = try JSONEncoder().encode(snap)
        let roundTrip = try JSONDecoder().decode(WidgetSnapshot.self, from: data)
        XCTAssertTrue(roundTrip.isFromSameDay(as: now, calendar: cal))
        guard var obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return XCTAssertTrue(false, "snapshot JSON is not an object") }
        XCTAssertNotNil(obj.removeValue(forKey: "todayIsLocalDay"))
        let legacy = try JSONDecoder().decode(WidgetSnapshot.self, from: JSONSerialization.data(withJSONObject: obj))
        XCTAssertFalse(legacy.isFromSameDay(as: now, calendar: cal))
        XCTAssertEqual(legacy.todayTokens, 500)
    }

    // MARK: small widget — most urgent limit

    private func urow(_ id: String, five: Int?, week: Int?, idle: Bool = false, est: Bool = false,
                      fiveReset: Date? = nil, weekReset: Date? = nil, asOf: Date? = nil,
                      hides: Bool = false) -> WidgetSnapshotRow {
        WidgetSnapshotRow(providerId: id, shortName: id, code: "XX", dotColor: 0,
                          fiveHourPercent: five, weeklyPercent: week, idle: idle, weeklyAsOf: asOf,
                          weeklyEstimated: est, hidesFiveHourMeter: hides,
                          fiveHourResetAt: fiveReset, weeklyResetAt: weekReset)
    }

    private func usnap(_ rows: [WidgetSnapshotRow]) -> WidgetSnapshot {
        WidgetSnapshot(generatedAt: Date(), todayTokens: 0, todayCostUSD: nil, todayCostIsEstimated: false,
                       rows: rows, creditRows: [])
    }

    func testMostUrgentPicksHighestLiveWindow() {
        let now = Date()
        let s = usnap([urow("codex", five: 3, week: 100), urow("claude-code", five: 7, week: 31),
                       urow("grok-code", five: nil, week: 7, est: true, hides: true)])
        let u = s.mostUrgentLimit(now: now)
        XCTAssertEqual(u?.row.providerId, "codex")
        XCTAssertEqual(u?.window, .period)
        XCTAssertEqual(u?.percent, 100)
        XCTAssertEqual(u?.windowTag, "wk")
        // Cursor plan quota reads as monthly.
        let c = usnap([urow("cursor-ide-auto", five: nil, week: 41, hides: true)]).mostUrgentLimit(now: now)
        XCTAssertEqual(c?.windowTag, "mo")
        // Weekly-only provider's 5h value never competes.
        let g = usnap([urow("grok-code", five: 99, week: 10, hides: true)]).mostUrgentLimit(now: now)
        XCTAssertEqual(g?.percent, 10)
    }

    func testMostUrgentTieGoesToEarlierReset() {
        let now = Date()
        let s = usnap([urow("b", five: nil, week: 90, weekReset: now.addingTimeInterval(3 * 86400)),
                       urow("a", five: 90, week: 10, fiveReset: now.addingTimeInterval(3600))])
        XCTAssertEqual(s.mostUrgentLimit(now: now)?.row.providerId, "a")
        XCTAssertEqual(s.mostUrgentLimit(now: now)?.window, .fiveHour)
        // Known reset beats unknown; full tie keeps row order.
        let t = usnap([urow("x", five: 50, week: nil), urow("y", five: 50, week: nil, fiveReset: now.addingTimeInterval(3600))])
        XCTAssertEqual(t.mostUrgentLimit(now: now)?.row.providerId, "y")
        let f = usnap([urow("x", five: 50, week: nil), urow("y", five: 50, week: nil)])
        XCTAssertEqual(f.mostUrgentLimit(now: now)?.row.providerId, "x")
    }

    func testMostUrgentSkipsExpiredWeeklyResetWhenLiveFiveHourExists() {
        let now = Date()
        let expiredWeek = now.addingTimeInterval(-3600)
        let s = usnap([
            urow("codex", five: 40, week: 99, weekReset: expiredWeek),
            urow("claude-code", five: 95, week: 10, fiveReset: now.addingTimeInterval(3600)),
        ])
        let u = s.mostUrgentLimit(now: now)
        XCTAssertEqual(u?.row.providerId, "claude-code")
        XCTAssertEqual(u?.window, .fiveHour)
    }

    func testMostUrgentPicksLiveFiveHourOverExpiredFiveHourReading() {
        let now = Date()
        let expired5h = now.addingTimeInterval(-60)
        let s = usnap([
            urow("codex", five: 99, week: 40, fiveReset: expired5h),
            urow("claude-code", five: 95, week: 30, fiveReset: now.addingTimeInterval(3600)),
        ])
        let u = s.mostUrgentLimit(now: now)
        XCTAssertEqual(u?.row.providerId, "claude-code")
        XCTAssertEqual(u?.window, .fiveHour)
        XCTAssertFalse(u?.stale ?? true)
    }

    func testMostUrgentSkipsStaleWeeklyWhenLiveExists() {
        let now = Date()
        let old = now.addingTimeInterval(-3 * 86400)
        let s = usnap([urow("claude-code", five: nil, week: 99, asOf: old), urow("codex", five: 50, week: nil)])
        let u = s.mostUrgentLimit(now: now)
        XCTAssertEqual(u?.row.providerId, "codex")
        XCTAssertEqual(u?.stale, false)
        // Only stale data left → still shown, flagged stale.
        let only = usnap([urow("claude-code", five: nil, week: 99, asOf: old)]).mostUrgentLimit(now: now)
        XCTAssertEqual(only?.percent, 99)
        XCTAssertEqual(only?.stale, true)
    }

    func testMostUrgentNilWhenNoReadings() {
        let now = Date()
        XCTAssertNil(usnap([]).mostUrgentLimit(now: now))
        XCTAssertNil(usnap([urow("codex", five: nil, week: nil, idle: true)]).mostUrgentLimit(now: now))
        // Out-of-range percents clamp.
        XCTAssertEqual(usnap([urow("codex", five: 140, week: nil)]).mostUrgentLimit(now: now)?.percent, 100)
    }

    func testOtherProvidersNearCountsProvidersNotWindows() {
        let now = Date()
        let old = now.addingTimeInterval(-3 * 86400)
        let s = usnap([urow("codex", five: 3, week: 100),
                       urow("claude-code", five: 85, week: 90),                    // two windows → counts once
                       urow("cursor-ide-auto", five: nil, week: 80, hides: true),  // boundary 80 counts
                       urow("opencode", five: 79, week: nil),                      // below
                       urow("claude-code-fable", five: nil, week: 95, asOf: old)]) // stale → excluded
        XCTAssertNotNil(s.mostUrgentLimit(now: now)); guard let u = s.mostUrgentLimit(now: now) else { return }
        XCTAssertEqual(u.row.providerId, "codex")
        XCTAssertEqual(s.otherProvidersNear(limit: u, now: now), 2)
    }

    func testResetTimesRoundTripAndOldJSONDecodes() throws {
        let r = Date(timeIntervalSince1970: 1_800_000_000)
        let row = urow("codex", five: 10, week: 20, fiveReset: r, weekReset: r.addingTimeInterval(60))
        let back = try JSONDecoder().decode(WidgetSnapshotRow.self, from: JSONEncoder().encode(row))
        XCTAssertEqual(back.fiveHourResetAt, r)
        XCTAssertEqual(back.weeklyResetAt, r.addingTimeInterval(60))
        let legacy = #"{"providerId":"codex","shortName":"Codex","code":"CX","dotColor":1,"idle":false}"#
        let old = try JSONDecoder().decode(WidgetSnapshotRow.self, from: Data(legacy.utf8))
        XCTAssertNil(old.fiveHourResetAt)
        XCTAssertNil(old.weeklyResetAt)
    }

    func testBuilderCarriesResetTimes() {
        let now = Date()
        let r5 = now.addingTimeInterval(3600), rw = now.addingTimeInterval(86400)
        let limits = [
            ProviderLimitState(providerId: "codex",
                fiveHour: LimitWindowState(usedPercent: 40, resetAt: r5, windowMinutes: 300, confidence: .high),
                weekly: LimitWindowState(usedPercent: 55, resetAt: rw, windowMinutes: 10_080, confidence: .high)),
            // Grok: 5h never published, so its 5h reset must not leak either.
            ProviderLimitState(providerId: "grok-code",
                fiveHour: LimitWindowState(usedPercent: 10, resetAt: r5, windowMinutes: 300, confidence: .estimated),
                weekly: LimitWindowState(usedPercent: 30, resetAt: rw, windowMinutes: 10_080, confidence: .estimated)),
        ]
        let dash = DashboardState(generatedAt: now, snapshots: [], limitStates: limits, todayTotals: .zero,
                                  todayCost: .zero, todayByProvider: [], burnRateTokensPerHour: 0,
                                  burnCostPerHour: 0, hourly: [], topProjects: [], models: [],
                                  dataQuality: [], lastRefreshAt: now)
        let snap = WidgetSnapshotBuilder.build(dashboard: dash, limitStates: limits,
                                               enabledProviders: ["codex", "grok-code"])
        let codex = snap.rows.first { $0.providerId == "codex" }
        XCTAssertEqual(codex?.fiveHourResetAt, r5)
        XCTAssertEqual(codex?.weeklyResetAt, rw)
        let grok = snap.rows.first { $0.providerId == "grok-code" }
        XCTAssertNil(grok?.fiveHourResetAt)
        XCTAssertEqual(grok?.weeklyResetAt, rw)
    }

    func testLegendNamesMonthlyColumn() {
        XCTAssertEqual(usnap([urow("codex", five: 5, week: 100),
                              urow("cursor-ide-api", five: nil, week: 75)]).legendCaption, "5h · wk · mo")
        XCTAssertEqual(usnap([urow("grok-code", five: nil, week: 7, hides: true),
                              urow("cursor-ide-auto", five: nil, week: 41)]).legendCaption, "wk · mo")
        XCTAssertEqual(usnap([urow("cursor-ide-api", five: nil, week: 75)]).legendCaption, "mo")
        XCTAssertEqual(usnap([urow("codex", five: 5, week: 10),
                              urow("claude-code", five: nil, week: 30, est: true)]).legendCaption, "5h · ~wk")
        XCTAssertEqual(usnap([urow("cursor-ide-api", five: nil, week: nil, idle: true)]).legendCaption, "wk")
        XCTAssertEqual(usnap([]).legendCaption, "wk")
    }

    // Ported from PR #153.
    private func port153Dashboard(limits: [ProviderLimitState], cost: CostResult = .zero) -> DashboardState {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        return DashboardState(
            generatedAt: now, snapshots: [], limitStates: limits,
            todayTotals: TokenBreakdown(input: 111), todayCost: cost, todayByProvider: [],
            burnRateTokensPerHour: 0, burnCostPerHour: 0, hourly: [],
            topProjects: [], models: [], dataQuality: [], lastRefreshAt: now,
        )
    }

    private func port153Limit(_ id: String, five: Double?, week: Double?) -> ProviderLimitState {
        ProviderLimitState(
            providerId: id,
            fiveHour: LimitWindowState(usedPercent: five, windowMinutes: 300, confidence: .high),
            weekly: LimitWindowState(usedPercent: week, windowMinutes: 10_080, confidence: .high)
        )
    }

    func testDuplicateProviderStatesKeepFirstRowBeforeCap() {
        let limits = [
            port153Limit("codex", five: 40, week: 55),
            port153Limit("codex", five: 90, week: 95),
            port153Limit("claude-code", five: 10, week: 20),
        ]
        let snap = WidgetSnapshotBuilder.build(
            dashboard: port153Dashboard(limits: limits),
            limitStates: limits,
            enabledProviders: ["codex", "claude-code"],
            maxRows: 2
        )
        XCTAssertEqual(Set(snap.rows.map { $0.providerId }), ["codex", "claude-code"])
        XCTAssertEqual(snap.rows.count, 2)
        XCTAssertEqual(snap.rows.first { $0.providerId == "codex" }?.fiveHourPercent, 40)
    }

    func testDuplicateNoDataStateDoesNotClaimRow() {
        let limits = [
            port153Limit("codex", five: nil, week: nil),
            port153Limit("codex", five: 40, week: 55),
            port153Limit("claude-code", five: 10, week: 20),
        ]
        let snap = WidgetSnapshotBuilder.build(
            dashboard: port153Dashboard(limits: limits),
            limitStates: limits,
            enabledProviders: ["codex", "claude-code"],
            maxRows: 2
        )
        XCTAssertEqual(Set(snap.rows.map { $0.providerId }), ["codex", "claude-code"])
        XCTAssertEqual(snap.rows.first { $0.providerId == "codex" }?.fiveHourPercent, 40)
    }

    func testDuplicateWithDataWinsOverNoReadingState() {
        let noReading = port153Limit("codex", five: nil, week: nil)
        for limits in [
            [noReading, port153Limit("codex", five: 40, week: 55)],
            [port153Limit("codex", five: 40, week: 55), noReading],
        ] {
            let snap = WidgetSnapshotBuilder.build(
                dashboard: port153Dashboard(limits: limits),
                limitStates: limits,
                enabledProviders: ["codex"]
            )
            XCTAssertEqual(snap.rows.count, 1)
            XCTAssertEqual(snap.rows.first?.fiveHourPercent, 40)
            XCTAssertEqual(snap.rows.first?.weeklyPercent, 55)
            XCTAssertEqual(snap.rows.first?.idle, false)
        }
        // 只有無讀數的 state → 不給 row(也不給 idle 佔位)。
        XCTAssertEqual(WidgetSnapshotBuilder.build(dashboard: port153Dashboard(limits: [noReading]), limitStates: [noReading],
                                                   enabledProviders: ["codex"]).rows.count, 0)
    }

    func testBuilderSanitizesNonFiniteTodayCost() throws {
        for value in [Double.nan, Double.infinity, -Double.infinity] {
            let snap = WidgetSnapshotBuilder.build(
                dashboard: port153Dashboard(limits: [], cost: CostResult(knownUSD: value, isEstimated: true)),
                limitStates: [], enabledProviders: []
            )
            XCTAssertNil(snap.todayCostUSD)
            _ = try JSONEncoder().encode(snap)
        }
        let finite = WidgetSnapshotBuilder.build(
            dashboard: port153Dashboard(limits: [], cost: CostResult(knownUSD: 12.5, isEstimated: false)),
            limitStates: [], enabledProviders: []
        )
        XCTAssertEqual(finite.todayCostUSD, 12.5)
        XCTAssertEqual(finite.todayTokens, 111, "widget today line reads local todayTotals")
        _ = try JSONEncoder().encode(finite)
    }

    func testWidgetTodayCostTextCoversKnownAndPartialPricing() {
        XCTAssertEqual(WidgetSnapshot.todayCostText(knownCost: 1, estimated: false, unpricedTokens: 0), "$1.00")
        XCTAssertEqual(WidgetSnapshot.todayCostText(knownCost: 1, estimated: true, unpricedTokens: 0), "~$1.00")
        XCTAssertEqual(WidgetSnapshot.todayCostText(knownCost: 1, estimated: false, unpricedTokens: 7), "$1.00+")
        XCTAssertEqual(WidgetSnapshot.todayCostText(knownCost: 0, estimated: false, unpricedTokens: 7), "Pricing unavailable")
        XCTAssertEqual(WidgetSnapshot.todayCostText(knownCost: nil, estimated: false, unpricedTokens: 7), "Pricing unavailable")
        XCTAssertEqual(WidgetSnapshot.todayCostText(knownCost: 0.004, estimated: true, unpricedTokens: 7), "~<$0.01+")
        XCTAssertEqual(WidgetSnapshot.todayCostText(knownCost: .nan, estimated: false, unpricedTokens: 7), "Pricing unavailable")
        XCTAssertEqual(WidgetSnapshot.todayCostText(knownCost: 1, estimated: false, unpricedTokens: -1), "$1.00")
        XCTAssertEqual(WidgetSnapshot.todayCostText(knownCost: 1, estimated: false, unpricedTokens: Int.max), "$1.00+")
    }

    func testWidgetSnapshotNewFieldsLegacyDecodeAndRoundTrip() throws {
        let legacy = Data(#"{"generatedAt":0,"todayTokens":3,"todayCostUSD":0,"todayCostIsEstimated":false,"rows":[],"creditRows":[]}"#.utf8)
        let decoded = try JSONDecoder().decode(WidgetSnapshot.self, from: legacy)
        XCTAssertEqual(decoded.todayUnpricedTokens, 0)
        XCTAssertTrue(decoded.todayTokensKnown)

        let snapshot = WidgetSnapshot(generatedAt: Date(timeIntervalSince1970: 1), todayTokens: 3,
                                      todayCostUSD: 1, todayCostIsEstimated: false, rows: [],
                                      todayUnpricedTokens: -9, todayTokensKnown: false)
        let encoded = try JSONEncoder().encode(snapshot)
        let roundTrip = try JSONDecoder().decode(WidgetSnapshot.self, from: encoded)
        XCTAssertEqual(roundTrip.todayUnpricedTokens, 0)
        XCTAssertFalse(roundTrip.todayTokensKnown)
        XCTAssertTrue(String(decoding: encoded, as: UTF8.self).contains("todayUnpricedTokens"))
        XCTAssertTrue(String(decoding: encoded, as: UTF8.self).contains("todayTokensKnown"))
    }

    func testBuilderDistinguishesUnavailableFromSuccessfulZeroTokenRead() {
        let now = Date()
        func dashboard(_ status: ProviderStatus, providerId: String = "codex") -> DashboardState {
            DashboardState(generatedAt: now, snapshots: [UsageSnapshot(
                providerId: providerId, displayName: providerId, status: status,
                tokenInput: 0, tokenOutput: 0, tokenCache: 0, sourceDescription: "local logs"
            )], limitStates: [], todayTotals: .zero, todayCost: .zero, todayByProvider: [],
            burnRateTokensPerHour: 0, burnCostPerHour: 0, hourly: [], topProjects: [], models: [],
            dataQuality: [], lastRefreshAt: now)
        }
        let unavailable = WidgetSnapshotBuilder.build(dashboard: dashboard(.unavailable), limitStates: [],
                                                       enabledProviders: ["codex"])
        XCTAssertFalse(unavailable.todayTokensKnown)
        let zero = WidgetSnapshotBuilder.build(dashboard: dashboard(.healthy), limitStates: [],
                                               enabledProviders: ["codex"])
        XCTAssertTrue(zero.todayTokensKnown)
        XCTAssertEqual(zero.todayTokens, 0)
        let noEnabled = WidgetSnapshotBuilder.build(dashboard: dashboard(.healthy), limitStates: [],
                                                    enabledProviders: [])
        XCTAssertFalse(noEnabled.todayTokensKnown)
        // No snapshots and nothing enabled → unknown (not the `.empty` placeholder path).
        let bothEmpty = WidgetSnapshotBuilder.build(dashboard: port153Dashboard(limits: []), limitStates: [],
                                                    enabledProviders: [])
        XCTAssertFalse(bothEmpty.todayTokensKnown)
        XCTAssertFalse(WidgetSnapshotBuilder.build(dashboard: dashboard(.error), limitStates: [],
                                                   enabledProviders: ["codex"]).todayTokensKnown)
        // .noData = no retained local logs → unknown. (Logs read with zero today surface as .healthy/.stale.)
        XCTAssertFalse(WidgetSnapshotBuilder.build(dashboard: dashboard(.noData), limitStates: [],
                                                   enabledProviders: ["codex"]).todayTokensKnown)
        XCTAssertTrue(WidgetSnapshotBuilder.build(dashboard: dashboard(.stale), limitStates: [],
                                                  enabledProviders: ["codex"]).todayTokensKnown)
        // Sub-provider id matches its enabled root.
        XCTAssertTrue(WidgetSnapshotBuilder.build(dashboard: dashboard(.healthy, providerId: "claude-code-fable"),
                                                  limitStates: [], enabledProviders: ["claude-code"]).todayTokensKnown)
        XCTAssertTrue(WidgetSnapshot.empty.todayTokensKnown)
        XCTAssertEqual(WidgetSnapshot.empty.todayUnpricedTokens, 0)
    }

    func testBuilderCarriesUnpricedTokensAlongsideKnownCost() {
        let snap = WidgetSnapshotBuilder.build(
            dashboard: port153Dashboard(limits: [], cost: CostResult(knownUSD: 2.5, unknownModelTokens: 1234)),
            limitStates: [], enabledProviders: [])
        XCTAssertEqual(snap.todayUnpricedTokens, 1234)
        XCTAssertEqual(snap.todayCostUSD, 2.5)
        XCTAssertEqual(WidgetSnapshot.todayCostText(knownCost: snap.todayCostUSD, estimated: snap.todayCostIsEstimated,
                                                   unpricedTokens: snap.todayUnpricedTokens), "$2.50+")
    }
}
