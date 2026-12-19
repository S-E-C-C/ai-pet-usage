import AppKit

/// Bundled app artwork (generated from `macOS/AppIcon/app-icon-source.png`).
enum AppBrand {
  private static let mark22Name = "AppMark-22"
  private static let mark32Name = "AppMark-32"

  /// Menu bar / panel mark; nil when running outside a built `.app` bundle (e.g. `swift run`).
  static var menuMarkImage: NSImage? {
    loadMarkedImage(named: mark22Name, pointSize: 22)
      ?? loadMarkedImage(named: mark32Name, pointSize: 22)
  }

  /// Larger mark (settings header, dashboard chrome).
  static var panelMarkImage: NSImage? {
    loadMarkedImage(named: mark32Name, pointSize: 32)
      ?? menuMarkImage
  }

  private static func loadMarkedImage(named: String, pointSize: CGFloat) -> NSImage? {
    guard let url = Bundle.main.url(forResource: named, withExtension: "png"),
      let image = NSImage(contentsOf: url)
    else { return nil }
    image.size = NSSize(width: pointSize, height: pointSize)
    return image
  }
}