import SwiftUI
import UsageCore

enum SettingsTab: Hashable {
    case general, providers, dataHealth, limitsPricing, dataPrivacy
}

private func legibilityCaption(role: ColorLegibility.TextRole, hex: UInt32?) -> String? {
    guard let hex else { return nil }
    let rgb = ColorLegibility.RGB(hex: hex)
    let modes: [(String, ColorLegibility.Appearance)] = [("Light", .light), ("Dark", .dark)]
    let severityFailures = modes.filter { !ColorLegibility.passesSeverityDistance(rgb, appearance: $0.1) }
    let contrastFailures = modes.filter { !ColorLegibility.passesContrast(rgb, role: role, appearance: $0.1) }
    let failing = severityFailures.isEmpty ? contrastFailures : severityFailures
    guard !failing.isEmpty else { return nil }
    let appearanceText: String
    switch failing.count {
    case 1: appearanceText = "in \(failing[0].0) mode"
    default: appearanceText = "in Light and Dark mode"
    }
    if !severityFailures.isEmpty {
        return "Too close to the warning colours \(appearanceText) — system colour used."
    }
    return "Too little contrast \(appearanceText) — system colour used there."
}

struct SettingsRoot: View {
    @State private var tab: SettingsTab = .general

    var body: some View {
        TabView(selection: $tab) {
            GeneralSettings().tabItem { Label("General", systemImage: "gear") }.tag(SettingsTab.general)
            ProviderSettings().tabItem { Label("Providers", systemImage: "puzzlepiece.extension") }.tag(SettingsTab.providers)
            DataHealthSettings().tabItem { Label("Data Health", systemImage: "waveform.path.ecg") }.tag(SettingsTab.dataHealth)
            LimitsPricingSettings().tabItem { Label("Limits & Pricing", systemImage: "dollarsign.gauge.chart.lefthalf.righthalf") }
                .tag(SettingsTab.limitsPricing)
            DataPrivacySettings().tabItem { Label("Data & Privacy", systemImage: "lock.shield") }.tag(SettingsTab.dataPrivacy)
        }
        .frame(width: 560, height: 460)
    }
}

// MARK: - General

struct GeneralSettings: View {
    @Environment(AppModel.self) private var model
    @AppStorage(UpdateChecker.autoCheckDefaultsKey) private var autoUpdateCheck = false

    var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    AppMarkSwiftUIView(fallbackEmoji: "🐾", pointSize: 48)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("AI Pet Usage").font(.headline)
                        Text("Local-first usage monitor").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }
            // Appearance V1:app 層級 System / Light / Dark(整 app 一體;選單列徽章例外,跟系統)。
            // caption 決定尚未定案 —— 此候選刻意不加說明行。
            Section {
                Picker("Appearance", selection: Binding(
                    get: { model.settings.appearance },
                    set: { v in model.updateSettings { $0.appearance = v } }
                )) {
                    ForEach(AppearancePreference.allCases, id: \.self) { pref in
                        Text(pref.displayName).tag(pref)
                    }
                }
                .pickerStyle(.segmented)
                Picker("Font style", selection: Binding(
                    get: { model.settings.fontDesign },
                    set: { v in model.updateSettings { $0.fontDesign = v } }
                )) {
                    ForEach(FontDesignPreference.allCases, id: \.self) { style in
                        Text(style.displayName).tag(style)
                    }
                }
                Picker("Text size", selection: Binding(
                    get: { model.settings.fontSize },
                    set: { v in model.updateSettings { $0.fontSize = v } }
                )) {
                    ForEach(FontSizePreference.allCases, id: \.self) { size in
                        Text(size.displayName).tag(size)
                    }
                }
                .pickerStyle(.segmented)
                Picker("Dashboard text color", selection: Binding(
                    get: { model.settings.dashboardTextColor },
                    set: { v in
                        model.updateSettings { s in
                            if v == .custom {
                                if s.dashboardTextPrimaryHex == nil {
                                    s.dashboardTextPrimaryHex = ColorHexCodec.hex(from: Theme.textPrimary)
                                }
                                if s.dashboardTextSecondaryHex == nil {
                                    s.dashboardTextSecondaryHex = ColorHexCodec.hex(from: Theme.textSecondary)
                                }
                            }
                            s.dashboardTextColor = v
                        }
                    }
                )) {
                    ForEach(DashboardTextColorPreference.allCases, id: \.self) { pref in
                        Text(pref.displayName).tag(pref)
                    }
                }
                if model.settings.dashboardTextColor == .custom {
                    ColorPicker("Main text", selection: hexColorBinding(
                        get: { model.settings.dashboardTextPrimaryHex },
                        set: { v in model.updateSettings { $0.dashboardTextPrimaryHex = v } }), supportsOpacity: false)
                    if let caption = legibilityCaption(role: .main, hex: model.settings.dashboardTextPrimaryHex) {
                        Text(caption).font(.caption).foregroundStyle(.secondary)
                    }
                    ColorPicker("Secondary text", selection: hexColorBinding(
                        get: { model.settings.dashboardTextSecondaryHex },
                        set: { v in model.updateSettings { $0.dashboardTextSecondaryHex = v } }), supportsOpacity: false)
                    if let caption = legibilityCaption(role: .secondary, hex: model.settings.dashboardTextSecondaryHex) {
                        Text(caption).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text("Font and colors apply to the dashboard, limits, and trends. Menu bar badge options are below.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Picker("Menu bar", selection: Binding(
                    get: { model.settings.menuBarDisplayMode },
                    set: { v in model.updateSettings { $0.menuBarDisplayMode = v } }
                )) {
                    ForEach(MenuBarDisplayMode.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                Picker("Badge label", selection: Binding(
                    get: { model.settings.menuBarBadgeLabelStyle },
                    set: { v in model.updateSettings { $0.menuBarBadgeLabelStyle = v } }
                )) {
                    ForEach(MenuBarBadgeLabelStyle.allCases, id: \.self) { style in
                        Text(style.displayName).tag(style)
                    }
                }
                Picker("Badge text color", selection: Binding(
                    get: { model.settings.menuBarBadgeInk },
                    set: { v in
                        model.updateSettings { s in
                            s.menuBarBadgeInk = v
                            if v == .custom, s.menuBarBadgeInkHex == nil {
                                s.menuBarBadgeInkHex = model.systemIsDark ? 0xF2F4F6 : 0x1A1A1A
                            }
                        }
                    }
                )) {
                    ForEach(MenuBarBadgeInkPreference.allCases, id: \.self) { ink in
                        Text(ink.displayName).tag(ink)
                    }
                }
                if model.settings.menuBarBadgeInk == .custom {
                    ColorPicker("Badge ink", selection: hexColorBinding(
                        get: { model.settings.menuBarBadgeInkHex },
                        set: { v in model.updateSettings { $0.menuBarBadgeInkHex = v } }), supportsOpacity: false)
                    if let caption = legibilityCaption(role: .badgeInk, hex: model.settings.menuBarBadgeInkHex) {
                        Text(caption).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text("Full lists every detected provider. Override badge labels per provider in the section below. Percent colors: orange ≥ warn, red ≥ alert.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Text("Limits shown in the menu bar and menu dropdown (the Today page always lists enabled providers).")
                    .font(.caption).foregroundStyle(.secondary)
                if model.chromeLimitStateOptions.isEmpty {
                    Text("Enable providers on the Providers tab, then refresh.")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    let split = ChromeMenuGrouping.partition(model.chromeLimitStateOptions)
                    ForEach(split.others, id: \.providerId) { st in
                        chromeLimitRow(st)
                    }
                    if !split.antigravity.isEmpty {
                        Text(AntigravityQuotaDisplay.categoryName)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.top, 4)
                        ForEach(split.antigravity, id: \.providerId) { st in
                            chromeLimitRow(st, indented: true)
                        }
                    }
                    if !split.claude.isEmpty {
                        Text("Claude Code")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.top, 4)
                        ForEach(split.claude, id: \.providerId) { st in
                            chromeLimitRow(st, indented: true)
                        }
                    }
                    if !split.cursor.isEmpty {
                        Text(CursorQuotaDisplay.categoryName)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.top, 4)
                        ForEach(split.cursor, id: \.providerId) { st in
                            chromeLimitRow(st, indented: true)
                        }
                    }
                    Button("Show all") { model.resetChromeProviderSelection() }
                        .disabled(model.settings.chromeProviderSelection == nil)
                }
            }

            Section {
                Slider(value: Binding(
                    get: { model.settings.effectiveRefreshIntervalSeconds },
                    set: { v in model.updateSettings { $0.refreshIntervalSeconds = v } }
                ), in: DisplaySettingLimits.refreshIntervalRange, step: 15) {
                    Text("Refresh every \(Int(model.settings.effectiveRefreshIntervalSeconds))s")
                }
                Toggle("Notifications (thresholds & resets)", isOn: Binding(
                    get: { model.settings.notificationsEnabled },
                    set: { v in
                        model.updateSettings { $0.notificationsEnabled = v }
                        if v { Notifier.requestAuthorization() }
                    }
                ))
                if !Notifier.available {
                    Text("System notifications need the bundled app (Scripts/build-app.sh). Running via `swift run` logs to console instead.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Toggle("Launch at login at startup", isOn: Binding(
                    get: { model.settings.launchAtLogin },
                    set: { v in model.setLaunchAtLogin(v) }
                ))
                if !LaunchAtLogin.available {
                    Text("Launch at login needs the bundled app (Scripts/build-app.sh).")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Toggle("Quiet mode (silence notifications)", isOn: Binding(
                    get: { model.settings.quietMode },
                    set: { v in model.updateSettings { $0.quietMode = v } }
                ))
                Toggle("Automatically check for updates", isOn: $autoUpdateCheck)
                Text("Off by default. When on, checks GitHub for new releases about once a day — a version check only, no usage data is sent. You can also check any time from the menu bar.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Check for Updates Now…") {
                    Task { @MainActor in await UpdateChecker.shared.checkForUpdates(manual: true) }
                }
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private func chromeLimitRow(_ st: ProviderLimitState, indented: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            chromeVisibilityToggle(st, indented: indented)
            chromeBadgeLabelField(st.providerId, indented: indented)
        }
    }

    private func chromeBadgeLabelField(_ providerId: String, indented: Bool) -> some View {
        TextField("Badge label (optional)", text: badgeLabelBinding(providerId))
        .textFieldStyle(.roundedBorder)
        .font(.caption)
        .padding(.leading, indented ? 28 : 0)
    }

    private func badgeLabelBinding(_ providerId: String) -> Binding<String> {
        Binding(
            get: { model.settings.chromeBadgeLabelOverrides?[providerId] ?? "" },
            set: { newValue in
                model.updateSettings { settings in
                    var overrides = settings.chromeBadgeLabelOverrides ?? [:]
                    // 存原字串(打字中的空白要保留);顯示時由 MenuBadgeLabel.resolve 清理。
                    if !newValue.isEmpty {
                        overrides[providerId] = newValue
                    } else {
                        overrides.removeValue(forKey: providerId)
                    }
                    settings.chromeBadgeLabelOverrides = overrides.isEmpty ? nil : overrides
                }
            })
    }

    private func hexColorBinding(get: @escaping () -> UInt32?, set: @escaping (UInt32?) -> Void) -> Binding<Color> {
        Binding(
            get: { ColorHexCodec.color(from: get()) ?? Color.primary },
            set: { set(ColorHexCodec.hex(from: $0)) })
    }

    @ViewBuilder
    private func chromeVisibilityToggle(_ st: ProviderLimitState, indented: Bool = false) -> some View {
        let label: String = {
            if st.providerId == "claude-code" { return "Account" }
            return AntigravityQuotaDisplay.meterLabel(forGroupId: st.providerId)
                ?? ClaudeScopedDisplay.meterLabel(forChromeId: st.providerId)
                ?? CursorQuotaDisplay.meterLabel(forChromeId: st.providerId)
                ?? model.providerName(st.providerId)
        }()
        let code = ProviderBrands.brand(for: st.providerId).code
        Toggle(isOn: Binding(
            get: { model.isChromeProviderVisible(st.providerId) },
            set: { on in model.setChromeProviderVisible(st.providerId, on) }
        )) {
            Text("\(label) (\(code))")
                .padding(.leading, indented ? 12 : 0)
        }
    }
}

// MARK: - Data Health(F17 信任層;契約 v5)

/// Connections & Data Health:每個 provider 的資料來源在此回答 —— 這個數字從哪來、
/// 新不新鮮、為什麼 unavailable/degraded、要做什麼恢復。分態呈現(絕不混成 generic
/// warning);disabled 依契約勝過其他一切;單一來源壞掉不影響其他來源或 dashboard。
struct DataHealthSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Section {
                if model.sourceStatuses.isEmpty {
                    Text("Collecting source status — refresh once to populate.")
                        .foregroundStyle(Theme.textSecondary)
                } else {
                    ForEach(model.sourceStatuses, id: \.sourceId) { status in
                        SourceHealthRow(status: status)
                    }
                }
            } header: {
                Text("Where every number comes from")
            } footer: {
                Text("""
                Each dashboard number is traceable to one of these sources. Local logs are read on this Mac only. \
                Cursor local logs use the provider toggle (on by default); official Cursor plan % is opt-in under Providers → Cursor (toggle + Allow). \
                Other opt-in sources under Providers: OpenRouter credits and Grok weekly % (network checks), Colab and Antigravity plan % (via their CLIs). \
                Codex official limits come from the Codex CLI's local helper when Codex is enabled and the Codex CLI is installed. \
                A degraded source never blanks the rest of the dashboard.
                """)
                    .font(Theme.FontScale.note)
                    .foregroundStyle(Theme.textSecondary)
            }
        }
        .formStyle(.grouped)
        .task { await model.refreshSourceStatuses() }
    }
}

private struct SourceHealthRow: View {
    let status: DataSourceStatus

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: badge.icon)
                    .foregroundStyle(badge.color)
                    .frame(width: 18)
                Text(ProviderBrands.brand(for: status.providerId).displayName)
                    .fontWeight(.medium)
                Text(kindLabel)
                    .font(Theme.FontScale.note)
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(Theme.accentSubtle, in: Capsule())
                    .foregroundStyle(Theme.textSecondary)
                Spacer()
                Text(badge.label)
                    .font(Theme.FontScale.secondaryInfo)
                    .foregroundStyle(badge.color)
            }
            // freshness 兩層、各佔一行(契約 §3:觀測時刻 ≠ 資料時刻;idle 不是 stale)
            VStack(alignment: .leading, spacing: 2) {
                Label(observedLine, systemImage: "arrow.triangle.2.circlepath")
                Label(dataLine, systemImage: "clock")
                switch status.provenanceNote {
                case .parseWarnings:
                    Label("some lines unparsable", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                case .clockChanged:
                    Label("clock changed", systemImage: "clock.badge.questionmark")
                        .foregroundStyle(.orange)
                case .sourceNowOff:
                    Label("source now off — value retained", systemImage: "power")
                        .foregroundStyle(Theme.textMuted)
                case .conflictingSources:
                    Label("sources disagree", systemImage: "arrow.left.arrow.right")
                        .foregroundStyle(.orange)
                case .none:
                    EmptyView()
                }
            }
            .font(Theme.FontScale.note)
            .foregroundStyle(Theme.textSecondary)
            if let action = recoveryLine {
                Text(action)
                    .font(Theme.FontScale.note)
                    .foregroundStyle(Theme.textMuted)
            }
        }
        .padding(.vertical, 3)
        .opacity(status.presence == .disabled ? 0.55 : 1)
    }

    private var kindLabel: String {
        switch status.kind {
        case .localLogs: return "Local logs"
        case .officialAPI: return "Official API"
        case .providerCost: return "Provider-reported"
        case .derivedEstimate: return "Derived"
        }
    }

    /// 分態 badge(契約:auth/stale/conflict 等不得混成一個 generic warning)。
    private var badge: (icon: String, color: Color, label: String) {
        switch status.presence {
        case .disabled:
            return ("minus.circle", Theme.textMuted, "Disabled")
        case .unavailable(let reason):
            switch reason {
            case .notInstalled: return ("questionmark.circle", Theme.textMuted, "Not detected")
            case .notLoggedIn:  return ("person.crop.circle.badge.exclamationmark", .orange, "Sign-in needed")
            case .noSourceFiles: return ("doc.questionmark", Theme.textMuted, "No data files")
            }
        case .active:
            // 首次啟用:尚無任何成功觀測 → connecting 態勝過 Healthy(xcheck f17-r1)
            if status.health == .ok, status.lastObservedOk == nil {
                return ("ellipsis.circle", Theme.textMuted, "Connecting…")
            }
            switch status.health {
            case .ok:             return ("checkmark.circle.fill", .green, "Healthy")
            case .stale:          return ("clock.badge.exclamationmark", .orange, "Not scanning")
            case .transientError: return ("exclamationmark.triangle.fill", .orange, "Scan failing")
            case .rateLimited:    return ("hourglass", .orange, "Rate limited")
            case .authExpired:    return ("key.slash", .red, "Login expired")
            case .schemaKilled:   return ("wrench.and.screwdriver", .red, "Format changed")
            }
        }
    }

    private var observedLine: String {
        guard let t = status.lastObservedOk else {
            return status.attemptCount == 0 ? "connecting…" : "no successful check yet"
        }
        return "checked \(timeAgo(t))"
    }

    private var dataLine: String {
        guard let t = status.newestDataAt else { return "no usage yet" }
        if t > Date() { return "last activity: clock changed" }   // 資料時戳超前不顯誤導年齡
        return "last activity \(timeAgo(t))"
    }

    /// 封閉 recovery 文案(契約 §1;絕不顯示原始錯誤)。
    private var recoveryLine: String? {
        status.recoveryAction.displayText
    }
}

// MARK: - Providers

struct ProviderSettings: View {
    @Environment(AppModel.self) private var model
    @State private var infos: [(providerId: String, displayName: String, availability: ProviderAvailability, dataSources: String, permissions: String)] = []
    @State private var showCursorPlanConsent = false

    /// Consent copy only inspects bearer *files* — no env, state DB, or network until the user allows.
    private var cursorPlanConsentMessage: String {
        let paths = CursorBearerFile.discoverReadableFilePaths(
            explicitPath: model.settings.cursorQuotaBearerFilePath)
        let defaultPath = CursorBearerFile.defaultBearerFilePath()
        let detect = paths.isEmpty
            ? "No bearer file found yet. After you allow, the app can also use CURSOR_ACCESS_TOKEN or read-only Cursor state (never Keychain). Paste a JWT into:\n\(defaultPath)"
            : "Found bearer file:\n\(paths[0])\nPlan usage loads immediately after you allow."
        return """
        Uses https://api2.cursor.sh for official Cursor models and Other models percentages. \
        Nothing is sent until you tap Allow. \(detect)
        """
    }

    var body: some View {
        Form {
            Section {
                Toggle("Show Colab compute-unit balance (colab CLI)", isOn: Binding(
                    get: { model.settings.colabCreditsEnabled },
                    set: { v in model.updateSettings { $0.colabCreditsEnabled = v } }
                ))
            } header: {
                Text("Colab credits")
            } footer: {
                Text("Runs `colab usage` about every 15 minutes. Also appears on Today, menu bar, and Data Health when enabled.")
                    .font(.caption2).foregroundStyle(.tertiary)
            }

            Section("OpenRouter credits") {
                Toggle("Show OpenRouter credit balance (opencode)", isOn: Binding(
                    get: { model.settings.openRouterCreditsEnabled },
                    set: { v in model.updateSettings { $0.openRouterCreditsEnabled = v } }
                ))
                Text("""
                Off by default. Reads opencode's OpenRouter API key and asks openrouter.ai for prepaid \
                credit totals — about every 15 minutes and on manual Refresh.
                """)
                    .font(.caption).foregroundStyle(.secondary)
            }

            ForEach(infos, id: \.providerId) { info in
                Section(info.displayName) {
                    Toggle("Enabled", isOn: Binding(
                        get: { model.settings.core.enabledProviders.contains(info.providerId) },
                        set: { on in
                            model.updateSettings {
                                if on { $0.core.enabledProviders.insert(info.providerId) }
                                else {
                                    $0.core.enabledProviders.remove(info.providerId)
                                    if info.providerId == "cursor-ide" {
                                        $0.cursorQuotaEnabled = false
                                    }
                                    if info.providerId == "antigravity" {
                                        $0.antigravityQuotaEnabled = false
                                    }
                                    if info.providerId == "grok-code" {
                                        $0.grokQuotaEnabled = false
                                    }
                                }
                            }
                            Task { await model.refreshNow() }
                        }
                    ))
                    if info.providerId == "cursor-ide" {
                        Group {
                            Toggle("Show plan usage % (Cursor dashboard)", isOn: Binding(
                                get: { model.settings.cursorQuotaEnabled },
                                set: { v in
                                    if v {
                                        if model.settings.cursorPlanQuotaNetworkConsentGiven {
                                            model.setCursorPlanQuotaEnabled(true, networkConsentGiven: false)
                                        } else {
                                            showCursorPlanConsent = true
                                        }
                                    } else {
                                        model.setCursorPlanQuotaEnabled(false, networkConsentGiven: false)
                                    }
                                }
                            ))
                            .disabled(!model.settings.core.enabledProviders.contains("cursor-ide"))
                            if model.settings.cursorQuotaEnabled,
                               !model.settings.cursorPlanQuotaNetworkConsentGiven {
                                Label("Allow api2.cursor.sh to load plan %", systemImage: "exclamationmark.circle")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.orange)
                                Button("Allow network access…") { showCursorPlanConsent = true }
                                    .font(.caption)
                            } else if model.cursorPlanQuotaActive {
                                Label("Official plan % from Cursor — live from api2.cursor.sh (about every 15 minutes and on Refresh).", systemImage: "checkmark.circle.fill")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else if model.settings.core.enabledProviders.contains("cursor-ide") {
                                Label("Plan usage % is off — menu bar and Today may show local token activity only, not your Cursor subscription %. Those numbers can look misleading (often high or unlike the dashboard). Turn on plan % and Allow for real plan meters.", systemImage: "exclamationmark.triangle")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                            }
                        }
                        .alert("Enable Cursor plan usage?", isPresented: $showCursorPlanConsent) {
                            Button("Allow (api2.cursor.sh)") {
                                model.setCursorPlanQuotaEnabled(true, networkConsentGiven: true)
                            }
                            Button("Not Now", role: .cancel) {}
                        } message: {
                            Text(cursorPlanConsentMessage)
                        }
                        TextField("Bearer file (optional)", text: Binding(
                            get: { model.settings.cursorQuotaBearerFilePath ?? "" },
                            set: { v in
                                model.updateSettings {
                                    let t = v.trimmingCharacters(in: .whitespacesAndNewlines)
                                    $0.cursorQuotaBearerFilePath = t.isEmpty ? nil : t
                                }
                            }
                        ))
                        .textFieldStyle(.roundedBorder)
                        .disabled(!model.settings.core.enabledProviders.contains("cursor-ide"))
                        Text("""
                        Local token totals come from Cursor structured logs (no network). Official plan % needs \
                        the toggle above, a one-time Allow (api2.cursor.sh) — saved across reboots — and a \
                        dashboard JWT (bearer file, CURSOR_ACCESS_TOKEN, or read-only Cursor state; never \
                        Keychain in this app). Default bearer file: \
                        ~/Library/Application Support/AIPetUsage/cursor-dashboard-bearer.txt. After Allow, \
                        the app fetches immediately, then about every 15 minutes. Meters: Cursor models and \
                        Other models.
                        """)
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if info.providerId == "antigravity" {
                        Toggle("Show plan usage % (agy /usage)", isOn: Binding(
                            get: { model.settings.antigravityQuotaEnabled },
                            set: { v in model.updateSettings { $0.antigravityQuotaEnabled = v } }
                        ))
                        .disabled(!model.settings.core.enabledProviders.contains("antigravity"))
                        Text("""
                        Off by default. Local token totals still come from agy brain transcripts with no network. \
                        When on, refresh runs `agy -p "/usage"` for official buckets (Gemini / Claude+GPT; Argon shares Gemini). \
                        Unsigned-in agy may open browser OAuth — run `agy -p "/usage"` once in Terminal if you prefer. \
                        Only the agy subprocess talks to Antigravity; transcripts are not uploaded by this toggle.
                        """)
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if info.providerId == "grok-code" {
                        Toggle("Show Grok weekly usage % (grok CLI)", isOn: Binding(
                            get: { model.settings.grokQuotaEnabled },
                            set: { v in model.updateSettings { $0.grokQuotaEnabled = v } }
                        ))
                        .disabled(!model.settings.core.enabledProviders.contains("grok-code"))
                        Text("""
                        Off by default. Uses the session token your grok CLI saved in `auth.json` (active account only) \
                        and asks cli-chat-proxy.grok.com for your weekly usage % (the same figure as `/usage` in the grok CLI) — \
                        about every 15 minutes and on Refresh. Token is sent only there over HTTPS; not stored by this app. \
                        On 401, run `grok` once to re-log in. Appears on the Grok weekly meter and in Data Health; \
                        a reply without the % gives no new reading (the last % stays, with its age, until its weekly reset).
                        """)
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    LabeledContent("Detected", value: info.availability.available ? "yes — \(info.availability.detail)" : "no")
                    Text(info.dataSources).font(.caption).foregroundStyle(.secondary)
                    Text(info.permissions).font(.caption2).foregroundStyle(.tertiary)
                }
            }

            // 選單列/量表短代號圖例(UIUX spec P2):dot = 身分色,恆定不變
            Section("Menu bar legend") {
                ForEach(ProviderBrands.known, id: \.id) { brand in
                    HStack(spacing: 8) {
                        ProviderDot(brand: brand)
                        Text(brand.code)
                            .font(.system(.caption, design: .monospaced).weight(.semibold))
                            .frame(width: 24, alignment: .leading)
                        Text(brand.displayName)
                        Spacer()
                    }
                }
                Text("""
                Dot color = provider identity (fixed). Percent text uses orange/red for severity. Cursor: without \
                plan % + Allow, badge % is local token activity, not subscription %. Antigravity: no local quota \
                rings — turn on plan % under Providers → Antigravity for official buckets.
                """)
                    .font(.caption2).foregroundStyle(.tertiary)
            }
        }
        .formStyle(.grouped)
        .task { infos = await model.coordinator.adapterInfos() }
    }
}

// MARK: - Limits & Pricing

struct LimitsPricingSettings: View {
    @Environment(AppModel.self) private var model
    @State private var seenModels: [(model: ModelUsageSummary, price: ModelPrice?)] = []
    @State private var editingModel: String?
    @State private var inputPrice = ""
    @State private var outputPrice = ""
    @State private var cachePrice = ""

    var body: some View {
        Form {
            Section("Warning thresholds") {
                Slider(value: Binding(
                    get: { model.settings.core.warnThresholdPercent },
                    set: { v in model.updateSettings { $0.core.warnThresholdPercent = v } }
                ), in: 50...95, step: 5) {
                    Text("Warn at \(Int(model.settings.core.warnThresholdPercent))%")
                }
                Slider(value: Binding(
                    get: { model.settings.core.dangerThresholdPercent },
                    set: { v in model.updateSettings { $0.core.dangerThresholdPercent = v } }
                ), in: 80...100, step: 5) {
                    Text("Alert again at \(Int(model.settings.core.dangerThresholdPercent))%")
                }
            }

            Section("Model pricing (last 30 days of models seen)") {
                if seenModels.isEmpty {
                    Text("No models seen yet.").foregroundStyle(.secondary)
                }
                ForEach(seenModels, id: \.model.id) { entry in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text("\(entry.model.providerId)/\(PrivacyRedaction.modelLabel(attribution: entry.model.attribution))").font(.callout)
                            Spacer()
                            if entry.model.cost.providerReportedUSD > 0 {
                                // provider 回報成本**先判**(R3 codex F1):override 存在也不得誤標
                                // registry —— 計價引擎實際用的是 provider 值。
                                Text("opencode-reported (models.dev rates, est.)")
                                    .font(.caption).foregroundStyle(.secondary)
                            } else if let price = entry.price {
                                Text("\(ReportGenerator.fmtUSD(price.inputPerMillion)) in / \(ReportGenerator.fmtUSD(price.outputPerMillion)) out per M\(price.userOverride ? " (override)" : "")")
                                    .font(.caption).foregroundStyle(.secondary)
                            } else {
                                Text("unknown — excluded from cost").font(.caption).foregroundStyle(.orange)
                            }
                            Button("Set price…") {
                                editingModel = entry.model.id
                                inputPrice = entry.price.map { String($0.inputPerMillion) } ?? ""
                                outputPrice = entry.price.map { String($0.outputPerMillion) } ?? ""
                                cachePrice = entry.price?.cacheReadPerMillion.map { String($0) } ?? ""
                            }
                            .controlSize(.small)
                        }
                        if editingModel == entry.model.id {
                            HStack {
                                TextField("$/M input", text: $inputPrice).frame(width: 90)
                                TextField("$/M output", text: $outputPrice).frame(width: 90)
                                TextField("$/M cache read", text: $cachePrice).frame(width: 110)
                                Button("Save") { saveOverride(entry.model) }
                                    .controlSize(.small)
                                    .disabled(parsedOverridePrices == nil)
                                Button("Cancel") { editingModel = nil }.controlSize(.small)
                            }
                            .textFieldStyle(.roundedBorder)
                            .font(.caption)
                        }
                    }
                }
                Text("Pricing snapshots ship with the app and may lag provider price changes — verify against the provider's pricing page. Overrides are stored locally in pricing-overrides.json.")
                    .font(.caption2).foregroundStyle(.tertiary)
            }
        }
        .formStyle(.grouped)
        .task { seenModels = await model.coordinator.modelsSeenWithPricing() }
    }

    private static func parseNonNegativePrice(_ raw: String) -> Double? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Double(trimmed), value.isFinite, value >= 0 else { return nil }
        return value == 0 ? 0 : value
    }

    private var parsedOverridePrices: (input: Double, output: Double, cacheRead: Double?)? {
        guard let input = Self.parseNonNegativePrice(inputPrice),
              let output = Self.parseNonNegativePrice(outputPrice) else { return nil }
        let trimmedCache = cachePrice.trimmingCharacters(in: .whitespacesAndNewlines)
        let cacheRead: Double?
        if trimmedCache.isEmpty {
            cacheRead = nil
        } else {
            guard let parsedCache = Self.parseNonNegativePrice(trimmedCache) else { return nil }
            cacheRead = parsedCache
        }
        return (input, output, cacheRead)
    }

    private func saveOverride(_ m: ModelUsageSummary) {
        // .unattributed(nil modelId)無模型可定價 —— D1 已將其自清單過濾,此 guard 為防禦性兜底。
        guard let modelId = m.modelId else { return }
        guard let parsed = parsedOverridePrices else { return }
        let existing = seenModels.first { $0.model.id == m.id }?.price
        let price = ModelPrice.userOverride(
            basedOn: existing,
            providerId: m.providerId,
            modelId: modelId,
            input: parsed.input,
            output: parsed.output,
            cacheRead: parsed.cacheRead,
            effectiveFrom: PricingRegistry.dayKey(for: Date())
        )
        editingModel = nil
        Task {
            await model.coordinator.addPricingOverride(price)
            seenModels = await model.coordinator.modelsSeenWithPricing()
            await model.refreshNow()
        }
    }
}

// MARK: - Data & Privacy

struct DataPrivacySettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Section("Local data") {
                LabeledContent("App data folder", value: AppPaths.dataDirectory().path)
                HStack {
                    Button("Open Data Folder") {
                        NSWorkspace.shared.open(AppPaths.dataDirectory())
                    }
                }
            }
            Section("Scheduled export") {
                Toggle("Daily auto-export (HTML report)", isOn: Binding(
                    get: { model.settings.dailyExportEnabled },
                    set: { v in
                        model.updateSettings { $0.dailyExportEnabled = v }
                        model.applyScheduledExport()
                    }
                ))
                if model.settings.dailyExportEnabled {
                    DatePicker("Time", selection: Binding(
                        get: {
                            var c = DateComponents()
                            c.hour = model.settings.dailyExportHour
                            c.minute = model.settings.dailyExportMinute
                            return Calendar.current.date(from: c) ?? Date()
                        },
                        set: { d in
                            let comps = Calendar.current.dateComponents([.hour, .minute], from: d)
                            model.updateSettings {
                                $0.dailyExportHour = comps.hour ?? 9
                                $0.dailyExportMinute = comps.minute ?? 0
                            }
                            model.applyScheduledExport()
                        }
                    ), displayedComponents: .hourAndMinute)

                    Picker("Range", selection: Binding(
                        get: { model.settings.dailyExportRangeDays },
                        set: { v in
                            model.updateSettings { $0.dailyExportRangeDays = v }
                            model.applyScheduledExport()
                        }
                    )) {
                        Text("7 days").tag(7)
                        Text("30 days").tag(30)
                        Text("90 days").tag(90)
                    }

                    HStack {
                        Text("Folder")
                        Spacer()
                        Text(model.settings.dailyExportFolderPath.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "Not set")
                            .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        Button("Choose…") { chooseExportFolder() }
                    }
                }
                if !ScheduledReportManager.available {
                    Text("Scheduled export needs the bundled app (Scripts/build-app.sh); it runs the bundled aipet CLI via a per-user LaunchAgent.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Privacy") {
                Text("""
                • Usage data is parsed and stored only on this Mac and is never uploaded — no telemetry, no account login. The app itself makes four kinds of optional network check: a GitHub version check for updates (automatic checking is off by default; you can also check manually — Settings → General), and an OpenRouter credit-balance check, a Grok quota check and a Cursor plan-usage check (opt-in, off by default — Settings → Providers). None of them sends usage data. When Codex is enabled (the default) and the Codex CLI is installed, the app also starts the Codex CLI's local helper to read your Codex limits; the helper is part of the Codex CLI, and this list does not describe its own behavior. When Claude Code is enabled (the default) and the claude CLI is installed, the app also runs claude /usage in a hidden terminal, at most every 5 minutes, to read your Claude limits; each run is a short Claude Code session that uses the CLI's own login, may contact Anthropic, runs your SessionStart hooks and statusline command, and leaves a small session file under ~/.claude/projects. Turning off the Claude Code provider stops it. The opt-in Colab and Antigravity checks run the colab and agy command-line tools, which use their own logins.
                • Only usage metadata is read — token counts, model IDs, project paths, timestamps, rate-limit numbers, plan/tier labels, and costs a tool records itself — never prompts or message contents. Each enabled monitor additionally reads one credential narrowly — the OpenRouter key from opencode's auth.json, the Grok session token from ~/.grok/auth.json, or the Cursor token from a bearer file, the CURSOR_ACCESS_TOKEN environment variable, or Cursor's state.vscdb (never the Keychain) — used only as its request's auth headers and never stored or shown (a locked Cursor database is briefly copied to a temporary folder for the read, then deleted).
                • HTML reports are local files and redact full project paths by default.
                """)
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func chooseExportFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url {
            model.updateSettings { $0.dailyExportFolderPath = url.path }
            model.applyScheduledExport()
        }
    }
}
