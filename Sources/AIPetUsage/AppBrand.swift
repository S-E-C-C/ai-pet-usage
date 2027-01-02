import AppKit
import CoreServices
import SwiftUI

/// Bundled app artwork (generated from `macOS/AppIcon/app-icon-source.png`).
enum AppBrand {
  private static let mark22Name = "AppMark-22"
  private static let mark32Name = "AppMark-32"

  /// Finder / Settings / About; set on `NSApp` at launch when running from a `.app` bundle.
  static func applicationIcon() -> NSImage? {
    if let named = NSImage(named: "AppIcon"), named.isValid { return named }
    guard let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns") else { return nil }
    return NSImage(contentsOf: url)
  }

  /// Menu bar / panel mark; nil when running outside a built `.app` bundle (e.g. `swift run`).
  static func menuMarkImage(points: CGFloat = 18) -> NSImage? {
    loadMarkedImage(named: mark32Name, pointSize: points)
      ?? loadMarkedImage(named: mark22Name, pointSize: points)
  }

  private static func loadMarkedImage(named: String, pointSize: CGFloat) -> NSImage? {
    guard let url = resourceURL(named: named, ext: "png"),
      let image = NSImage(contentsOf: url)
    else { return nil }
    image.size = NSSize(width: pointSize, height: pointSize)
    image.isTemplate = false
    return image
  }

  private static func resourceURL(named: String, ext: String) -> URL? {
    if let url = Bundle.main.url(forResource: named, withExtension: ext) { return url }
  // SwiftPM `swift run` has no copied Resources; built `.app` always has Contents/Resources.
    return Bundle.main.resourceURL?.appendingPathComponent("\(named).\(ext)")
  }

  /// Notification Center reads the app icon from Launch Services (cached per user on macOS 27+).
  /// Do not use `NSWorkspace.setIcon` here — it writes a Finder-only `Icon\\r` overlay and recent macOS
  /// still keeps a separate Notification Center bitmap until the usernoted cache is cleared / reboot.
  static func refreshSystemIconRegistration() {
    guard Bundle.main.bundlePath.hasSuffix(".app") else { return }
    let bundleURL = URL(fileURLWithPath: Bundle.main.bundlePath) as CFURL
    LSRegisterURL(bundleURL, true)
  }
}

/// In-window logo (settings, dashboard toolbar — not the menu bar label).
struct AppMarkSwiftUIView: View {
  let fallbackEmoji: String
  var pointSize: CGFloat = 18

  var body: some View {
    if let mark = AppBrand.menuMarkImage(points: pointSize) {
      Image(nsImage: mark)
        .resizable()
        .interpolation(.high)
        .frame(width: pointSize, height: pointSize)
    } else {
      Text(fallbackEmoji).font(.system(size: pointSize))
    }
  }
}