import Foundation
import Observation
import UsageCore

/// Colab compute-unit balance (opt-in). Spawns `colab usage`; OAuth stays inside the CLI.
@MainActor
@Observable
final class ColabCreditsChecker {
    private(set) var status = ColabCreditsStatus()

    /// Called after status changes so the menu widget snapshot can refresh.
    var onDidUpdate: (() -> Void)?

    private let loop = CheckerLoop()

    init() { loop.fetch = { [weak self] _, isCurrent in await self?.fetch(isCurrent) } }

    func setEnabled(_ on: Bool) {
        guard loop.setEnabled(on), !on else { return }
        status = ColabCreditsStatus()
        onDidUpdate?()
    }

    func refreshNow() { loop.refreshNow() }

    func dataSourceStatus(now: Date = Date()) -> DataSourceStatus {
        let presence: SourcePresence
        if !loop.enabled {
            presence = .disabled
        } else if status.lastOutcome == .cliMissing {   // never look the binary up here: main actor, every refresh
            presence = .unavailable(.notInstalled)
        } else if status.lastOutcome == .notLoggedIn || status.lastOutcome == .authFailed {
            presence = .unavailable(.notLoggedIn)
        } else {
            presence = .active
        }
        let window = CheckerLoop.interval
        let lastOk = status.snapshot?.fetchedAt
        let stale = Freshness.assessObservation(lastObservedOk: lastOk, window: window,
                                                currentlyStale: false, now: now)
        let health: SourceHealth = {
            guard loop.enabled, presence == .active else { return stale.isStale ? .stale : .ok }
            switch status.lastOutcome {
            case .none: return .ok
            case .success: return stale.isStale ? .stale : .ok
            case .timedOut, .networkError, .badReply: return .transientError
            default: return stale.isStale ? .stale : .ok
            }
        }()
        return DataSourceStatus(
            providerId: "colab", kind: .officialAPI,
            presence: presence, health: health,
            lastObservedOk: lastOk, lastAttemptAt: status.lastAttemptAt,
            newestDataAt: lastOk,
            attemptCount: status.lastAttemptAt == nil ? 0 : 1,
            provenanceNote: stale.note,
            recoveryAction: HealthDisplay.recovery(for: health, presence: presence, cli: "colab"))
    }

    private func fetch(_ isCurrent: @escaping @MainActor () -> Bool) async {
        let attemptAt = Date()
        let outcome = await Task.detached(priority: .utility) { ColabCreditsFetcher.fetch(now: attemptAt) }.value
        guard isCurrent() else { return }
        status.lastAttemptAt = attemptAt
        status.lastOutcome = outcome
        switch outcome {
        case .success(let snap): status.snapshot = snap
        case .notLoggedIn, .authFailed, .cliMissing: status.snapshot = nil
        case .badReply, .timedOut, .networkError: break
        }
        onDidUpdate?()
    }
}
