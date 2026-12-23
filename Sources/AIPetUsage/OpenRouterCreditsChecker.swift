import Foundation
import Observation
import UsageCore

/// OpenRouter credits 監控的 GUI 接線層(opt-in,預設關;純邏輯在 UsageCore.OpenRouterCredits*)。
/// 邊界(docs/DATA_SOURCES.md「OpenRouter credits」;R1 雙審定案):
///   - 停用 ⇒ 不開檔、不排程、清空狀態、取消進行中請求、丟棄晚到回應(世代守衛)。
///   - key 於**每次抓取時**才從 opencode 的 auth.json 讀出(key 會輪替),只存在於
///     fetch 呼叫的區域範疇;GUI 忽略 OPENROUTER_API_KEY env。無 key ⇒ 零網路。
///   - 專用 ephemeral session:無磁碟快取、無 cookie、**拒絕所有 redirect**
///     (Authorization header 絕不跟著轉址走)。
///   - 錯誤一律映射到 UsageCore 的封閉詞彙;不 log request/response/key,
///     不使用 error.localizedDescription。
///   - 15 分鐘輪詢 + 啟用當下 + 面板手動 Refresh;**不**掛在 FSEvents 刷新風暴上。
@MainActor
@Observable
final class OpenRouterCreditsChecker {
    private(set) var status = OpenRouterCreditsStatus()

    private let loop = CheckerLoop()
    @ObservationIgnored private lazy var session = CheckerFetch.makeSession()

    init() { loop.fetch = { [weak self] _, isCurrent in await self?.fetch(isCurrent) } }

    /// 設定開關的唯一入口(AppModel 於啟動與設定變更時呼叫)。冪等。
    func setEnabled(_ on: Bool) {
        if loop.setEnabled(on), !on { status = OpenRouterCreditsStatus() }   // 清空:停用後 UI 不得殘留餘額
    }

    func refreshNow() { loop.refreshNow() }

    private func fetch(_ isCurrent: @escaping @MainActor () -> Bool) async {
        let attemptAt = Date()
        // key 讀取移出 MainActor;讀取期間被停用/重開 → 連請求都不發。
        let key = await Task.detached(priority: .utility) { Self.loadKey() }.value
        guard isCurrent() else { return }
        var outcome: OpenRouterCreditsOutcome? = .noKey
        if let key {
            outcome = await CheckerFetch.send(
                OpenRouterCreditsEngine.request(key: key, appVersion: AppVersionInfo.current.displayVersion ?? "dev"),
                session: session, isTrusted: OpenRouterCreditsEngine.isTrustedResponse,
                maxBytes: OpenRouterCreditsEngine.maxResponseBytes, badReply: .badReply, networkError: .networkError
            ) { status, data, _ in OpenRouterCreditsEngine.parseResponse(statusCode: status, data: data, now: Date()) }
        }
        guard let outcome, isCurrent() else { return }
        status.lastAttemptAt = attemptAt
        status.lastOutcome = outcome
        switch outcome {
        case .success(let snap): status.snapshot = snap
        case .keyRejected, .noKey: status.snapshot = nil   // 帳號連結已斷:舊餘額不得再以「上次值」示人
        case .serverError, .badReply, .networkError: break // 保留舊快照;presentation 會標示失敗 + 年齡
        }
    }

    // MARK: - Key 定位(每次抓取時讀;不監看、不快取)

    /// opencode 資料目錄:尊重 XDG_DATA_HOME(opencode 在 macOS 也走 XDG;
    /// XDG 規範:**非絕對路徑必須忽略** —— R2 codex F3),否則 ~/.local/share/opencode。
    /// 僅此一檔;GUI 不讀 OPENROUTER_API_KEY env。
    nonisolated static func authFileURL() -> URL {
        if let xdg = ProcessInfo.processInfo.environment["XDG_DATA_HOME"], xdg.hasPrefix("/") {
            return URL(fileURLWithPath: xdg, isDirectory: true)
                .appendingPathComponent("opencode/auth.json")
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/share/opencode/auth.json")
    }

    nonisolated private static func loadKey() -> String? {
        // capped read(R2 codex F3):非 regular file 拒讀;讀「上限 + 1」bytes 界定實際讀取量。
        guard let data = CheckerFetch.cappedFile(authFileURL(), maxBytes: OpenRouterKeyParser.maxAuthFileBytes)
        else { return nil }
        return OpenRouterKeyParser.parse(data: data)   // 整檔 bytes 進、僅 openrouter 項被解碼
    }
}
