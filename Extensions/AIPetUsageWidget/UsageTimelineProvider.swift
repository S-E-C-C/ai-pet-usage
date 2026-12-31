import Foundation
import WidgetKit
import UsageCore

struct UsageEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot
}

struct UsageTimelineProvider: TimelineProvider {
    func placeholder(in context: Context) -> UsageEntry {
        UsageEntry(date: Date(), snapshot: .preview)
    }

    func getSnapshot(in context: Context, completion: @escaping (UsageEntry) -> Void) {
        let snap = WidgetSnapshotStore.read(from: .widgetExtension) ?? .empty
        completion(UsageEntry(date: Date(), snapshot: snap))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<UsageEntry>) -> Void) {
        let snap = WidgetSnapshotStore.read(from: .widgetExtension) ?? .empty
        let now = Date()
        var entryDates: [Date] = [now]
        // Re-render at local midnight (the day `isFromSameDay` uses) and at limit resets, so expiry uses
        // `entry.date`, not only the reload policy.
        if let midnight = Calendar.current.nextDate(after: now, matching: DateComponents(hour: 0, minute: 0, second: 0),
                                        matchingPolicy: .nextTime) {
            entryDates.append(midnight)
        }
        for row in snap.rows {
            if let reset = row.fiveHourResetAt, reset > now { entryDates.append(reset) }
            if let reset = row.weeklyResetAt, reset > now { entryDates.append(reset) }
        }
        entryDates.sort()
        var seenDates = Set<Date>()
        entryDates = entryDates.filter { seenDates.insert($0).inserted }
        let entries = entryDates.map { UsageEntry(date: $0, snapshot: snap) }
        let next = Calendar.current.date(byAdding: .minute, value: 15, to: now) ?? now.addingTimeInterval(900)
        completion(Timeline(entries: entries, policy: .after(next)))
    }
}