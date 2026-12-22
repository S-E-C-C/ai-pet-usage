import Foundation

/// Plain-language result of a requested Full Reindex, one line per provider.
/// Count-only, like the quality notes: never an event id, path or payload.
public enum ReindexSummary {
    public static func lines(outcomes: [String: ProviderDataAction], skipped: Bool = false,
                             name: (String) -> String) -> [String] {
        if skipped { return ["Reindex did not run. Your history is unchanged; try again in a moment."] }
        return outcomes.map { (name: name($0.key), action: $0.value) }
            .sorted { $0.name < $1.name }
            .map { "\($0.name): \(text($0.action))" }
    }

    static func text(_ action: ProviderDataAction) -> String {
        switch action {
        case .replaced:
            return "rebuilt from its logs."
        case .appendedCumulative:
            return "history kept; new usage added."
        case let .preservedHistoryMismatch(_, missing, changed, _, _):
            var reasons: [String] = []
            if missing > 0 {
                reasons.append(missing == 1 ? "1 saved entry is no longer in its logs"
                                            : "\(grouped(missing)) saved entries are no longer in its logs")
            }
            if changed > 0 {
                reasons.append(changed == 1 ? "1 saved entry differs from its logs"
                                            : "\(grouped(changed)) saved entries differ from its logs")
            }
            return reasons.isEmpty ? "history kept: its logs could not be compared safely."
                                   : "history kept: \(reasons.joined(separator: ", and "))."
        case .preservedIncomplete:
            return "history kept: some of its logs could not be read."
        case .preservedUnavailable:
            return "history kept: no logs found."
        case .notAttempted:
            return "history kept: not reindexed this time."
        case .failedBeforeCommit:
            return "history kept: the reindex failed."
        }
    }

    private static func grouped(_ n: Int) -> String {
        n.formatted(.number.locale(Locale(identifier: "en_US")))
    }
}
