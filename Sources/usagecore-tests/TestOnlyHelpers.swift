import AppKit
@testable import UsageCore

// Helpers only the tests use. They used to live in UsageCore, where the app never called them.

extension GrokCodeAdapter {
    static func readWeeklyCreditsUsage(from urls: [URL], tailBytes: Int = 2 * 1024 * 1024,
                                       now: Date = Date()) -> GrokWeeklyCreditsUsage? {
        readBillingTail(from: urls, tailBytes: tailBytes, needTier: false, needWeekly: true, now: now).weekly
    }

    static func readSubscriptionTier(from urls: [URL], tailBytes: Int = 2 * 1024 * 1024) -> String? {
        readBillingTail(from: urls, tailBytes: tailBytes, needTier: true, needWeekly: false).tier
    }
}

extension AppVersionInfo {
    /// Mirrors the updater's fail-closed guard (`UpdateChecker`: release channel with no valid releaseVersion).
    var hasMalformedReleaseMetadata: Bool { buildChannel == .release && releaseVersion == nil }
}

extension CanonicalVersion {
    /// Release asset name, the Swift side of the parity check against Scripts/release-version.sh.
    var assetName: String { "AI-Pet-Usage-\(tag)-arm64.zip" }
}

extension MenuPanelMetrics {
    /// Reset-column content width: caption2 monospacedDigit, same font as UsageQuotaMeterRow's reset Text.
    static func measuredMeterResetWidth(_ text: String) -> CGFloat {
        let size = NSFont.preferredFont(forTextStyle: .caption2).pointSize
        let font = NSFont.monospacedDigitSystemFont(ofSize: size, weight: .regular)
        return (text as NSString).size(withAttributes: [.font: font]).width
    }
}
