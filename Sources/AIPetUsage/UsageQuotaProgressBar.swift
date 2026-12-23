import SwiftUI
import UsageCore

/// Compact horizontal quota meter (OpenBot rail style): used % with warn/danger fill.
struct UsageQuotaProgressBar: View {
    var percent: Double?
    var warn: Double = 80
    var danger: Double = 99.5
    var width: CGFloat? = 72
    var height: CGFloat = 5
    /// Pro-rata marker (0...1 of the window elapsed): thin vertical line; nil = none.
    var paceFraction: Double? = nil
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Group {
            if let percent {
                GaugeBar(percent: percent, warn: warn, danger: danger)
            } else {
                Capsule().fill(.quaternary)
            }
        }
        .frame(maxWidth: width == nil ? .infinity : nil)
        .frame(width: width, height: height)
        .overlay(alignment: .leading) {
            if let paceFraction {
                GeometryReader { geo in
                    let m = MenuPanelMetrics.paceMarkerFrame(barWidth: geo.size.width, fraction: paceFraction,
                                                             scale: displayScale)
                    Rectangle()
                        .fill(Color.primary.opacity(0.55))
                        .frame(width: m.width, height: height + 4)
                        .offset(x: m.x, y: -2)
                }
            }
        }
        .opacity(percent == nil ? 0.35 : 1)
        .accessibilityHidden(true)
    }
}

/// One labeled quota row: short label + bar + % (menu panel / Today compact cards).
struct UsageQuotaMeterRow: View {
    let label: String
    var percent: Double?
    var warn: Double = 80
    var danger: Double = 99.5
    /// nil = fill the space between label and value (menu panel rows).
    var barWidth: CGFloat? = 72
    /// Trailing reset-day column (menu wk/mo lines); nil width = no column.
    var resetText: String? = nil
    var resetColumnWidth: CGFloat? = nil
    var paceFraction: Double? = nil

    var body: some View {
        HStack(spacing: 6) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(width: 28, alignment: .leading)
                .lineLimit(1)
            UsageQuotaProgressBar(percent: percent, warn: warn, danger: danger, width: barWidth,
                                  paceFraction: paceFraction)
            Text(displayValue)
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(valueColor)
                .frame(width: 38, alignment: .trailing)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            if let resetColumnWidth {
                Text(resetText ?? "")
                    .font(.caption2).monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: resetColumnWidth, alignment: .trailing)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
    }

    private var displayValue: String {
        guard let percent else { return "—" }
        return "\(Int(percent.rounded()))%"
    }

    private var valueColor: Color {
        guard let percent else { return .secondary }
        let severity = UsageSeverity.of(percent: percent, warn: warn, danger: danger)
        return severityColor(severity) ?? .primary
    }
}

struct GaugeBar: View {
    let percent: Double
    let warn: Double
    /// 紅色門檻:與 severity 上色一致改用 danger 閾值(預設維持既有 99.5 相容)。
    var danger: Double = 99.5

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                if percent > 0 {
                    Capsule()
                        .fill(color)
                        .frame(width: max(3, geo.size.width * min(1, percent / 100)))
                }
            }
        }
    }

    private var color: Color {
        if percent >= danger { return .red }
        if percent >= warn { return .orange }
        return .blue
    }
}
