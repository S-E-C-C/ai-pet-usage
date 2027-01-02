import Foundation
import Observation
import UsageCore

/// Cursor IDE monthly plan usage (opt-in). Bearer file → `state.vscdb` plaintext only — no Keychain in this app.
/// then calls `GetCurrentPeriodUsage` on api2.cursor.sh.
@MainActor
@Observable
final class CursorQuotaChecker {
    struct Status: Equatable {
        var snapshot: CursorQuotaSnapshot?
        var lastAttemptAt: Date?
        var lastOutcome: CursorQuotaOutcome?
        var health: SourceHealth = .ok
    }

    private(set) var status = Status()

    var onDidUpdate: (() -> Void)?

    private let loop = CheckerLoop()
    @ObservationIgnored private lazy var session = CheckerFetch.makeSession()
    private var bearerFilePath: String?
    private var machine = SourceHealthMachine.State()

    init() { loop.fetch = { [weak self] _, isCurrent in await self?.fetch(isCurrent) } }

    func setBearerFilePath(_ path: String?) {
        let t = path?.trimmingCharacters(in: .whitespacesAndNewlines)
        let next = (t?.isEmpty == false) ? t : nil
        guard next != bearerFilePath else { return }
        bearerFilePath = next
        // Another file can mean another account: drop its numbers and any fetch still running for it.
        loop.accountChanged()
        clear()
    }

    func setEnabled(_ on: Bool) {
        if loop.setEnabled(on), !on { clear() }
    }

    func refreshNow() { loop.refreshNow() }

    private func clear() {
        status = Status()
        machine = SourceHealthMachine.State()
        onDidUpdate?()
    }

    func dataSourceStatus(now: Date = Date()) -> DataSourceStatus {
        let notLoggedIn = { () -> Bool in
            if case .noKey = status.lastOutcome { return true }
            return false
        }()
        let presence: SourcePresence = loop.enabled
            ? (notLoggedIn ? .unavailable(.notLoggedIn) : .active)
            : .disabled
        let window = CheckerLoop.interval
        let lastOk = status.snapshot?.fetchedAt
        let stale = Freshness.assessObservation(lastObservedOk: lastOk, window: window,
                                                currentlyStale: false, now: now)
        let health = HealthDisplay.effective(machine: machine.health, isStale: stale.isStale)
        return DataSourceStatus(
            providerId: "cursor-ide", kind: .officialAPI,
            presence: presence, health: health,
            lastObservedOk: lastOk, lastAttemptAt: status.lastAttemptAt,
            newestDataAt: lastOk,
            attemptCount: status.lastAttemptAt == nil ? 0 : 1,
            provenanceNote: stale.note,
            recoveryAction: HealthDisplay.recovery(
                for: health, presence: presence,
                instruction: "Paste a dashboard JWT into the bearer file (Settings path or default), or set CURSOR_ACCESS_TOKEN."))
    }

    private func fetch(_ isCurrent: @escaping @MainActor () -> Bool) async {
        let path = bearerFilePath
        let key = await Task.detached(priority: .utility) { CursorSessionToken.loadAccessToken(bearerFilePath: path) }.value
        guard isCurrent() else { return }

        let attemptAt = Date()
        var outcome: CursorQuotaOutcome? = .noKey
        if let key {
            outcome = await CheckerFetch.send(
                CursorQuotaEngine.request(token: key, appVersion: AppVersionInfo.current.displayVersion ?? "dev"),
                session: session, isTrusted: CursorQuotaEngine.isTrustedResponse,
                maxBytes: CursorQuotaEngine.maxResponseBytes, badReply: .badReply, networkError: .networkError
            ) { status, data, retryAfter in
                let outcome = CursorQuotaEngine.parseResponse(statusCode: status, data: data, now: Date())
                if case .rateLimited = outcome { return .rateLimited(retryAfterSeconds: retryAfter) }
                return outcome
            }
        }
        guard let outcome, isCurrent() else { return }
        machine = SourceHealthMachine.step(machine, outcome.observationEvent)
        if case .rateLimited(let seconds) = outcome { loop.pause(retryAfterSeconds: seconds) }

        var next = status
        next.lastAttemptAt = attemptAt
        next.lastOutcome = outcome
        next.health = machine.health
        switch outcome {
        case .success(let snap):
            next.snapshot = snap
        case .keyRejected, .noKey, .noUsageData, .schemaBreaking:
            // No JWT / expired bearer: must not keep showing last official % (OpenRouter credits uses the same rule).
            next.snapshot = nil
        case .rateLimited, .invalidBody, .endpointGone, .serverError, .badReply, .networkError:
            break
        }
        status = next
        onDidUpdate?()
    }
}
