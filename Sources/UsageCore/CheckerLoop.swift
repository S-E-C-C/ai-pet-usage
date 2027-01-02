import Foundation

/// The 15-minute polling shared by the opt-in checkers (OpenRouter, Colab, Grok, Cursor): one fetch at a time, and a
/// result only counts while the checker is still the one that asked for it.
@MainActor
public final class CheckerLoop {
    public nonisolated static let interval: TimeInterval = 15 * 60

    /// Does one fetch. It must call `isCurrent` after every `await` and drop its result when that is false:
    /// the checker was turned off, or on again, or its account changed meanwhile.
    public typealias Fetch = @MainActor (_ isManual: Bool, _ isCurrent: @escaping @MainActor () -> Bool) async -> Void

    public private(set) var enabled = false
    public var fetch: Fetch = { _, _ in }
    private var gate = OpenRouterFetchGate()
    private var loop: Task<Void, Never>?
    private var manual: Task<Void, Never>?
    private var pausedUntil: Date?
    private let interval: TimeInterval

    public init(interval: TimeInterval = CheckerLoop.interval) { self.interval = interval }

    /// Turns polling on (first fetch at once) or off. Returns false if nothing changed.
    @discardableResult
    public func setEnabled(_ on: Bool) -> Bool {
        guard on != enabled else { return false }
        enabled = on
        discardRunning()
        loop?.cancel()
        loop = nil
        if on {
            loop = Task { [weak self, interval] in
                while !Task.isCancelled {
                    if let self, let token = self.gate.tryBegin() { await self.run(token, isManual: false) }
                    try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
                }
            }
        }
        return true
    }

    /// Refresh button. Skipped while a fetch is running. The slot is taken here, not when the task starts, so an old
    /// queued task cannot take it from a loop started later.
    public func refreshNow() {
        guard enabled, let token = gate.tryBegin() else { return }
        manual = Task { await self.run(token, isManual: true) }
    }

    /// Another login is used from now on: the running fetch and the server's pause belonged to the old one.
    public func accountChanged() {
        discardRunning()
        pausedUntil = nil
    }

    private func discardRunning() {
        gate.bumpGeneration()
        manual?.cancel()
        manual = nil
    }

    /// After HTTP 429: no request, not even a manual one or after switching off and on, until the server's `Retry-After` (at most 4 h) or, without a
    /// usable value, one interval from now.
    public func pause(retryAfterSeconds: Double?, now: Date = Date()) {
        let seconds = retryAfterSeconds.flatMap { $0.isFinite && $0 > 0 ? min($0, 4 * 3600) : nil } ?? interval
        pausedUntil = now.addingTimeInterval(seconds)
    }

    public func isPaused(now: Date = Date()) -> Bool { pausedUntil.map { now < $0 } ?? false }

    private func run(_ token: Int, isManual: Bool) async {
        defer { gate.end(token) }
        let isCurrent: @MainActor () -> Bool = { [weak self] in
            guard let self else { return false }
            return self.enabled && self.gate.shouldCommit(token) && !Task.isCancelled
        }
        guard isCurrent(), !isPaused() else { return }
        await fetch(isManual, isCurrent)
    }
}
