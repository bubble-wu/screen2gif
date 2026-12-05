import AppKit

/// A connected screen, as shown in the menu. Index 0 is the primary display
/// (the menu bar, `NSScreen.screens.first`). `displayID` 0 is not a saved
/// choice: preferences use 0 to mean "follow the primary".
struct CaptureScreenInfo: Equatable {
  var id: UInt32
  var name: String
  var points: CGSize
}

struct CaptureDisplay: Identifiable, Equatable {
  var index: Int
  var displayID: UInt32
  var name: String
  var points: CGSize
  var isPrimary: Bool
  var isSelected: Bool
  var menuLabel: String
  var id: Int { index }

  /// Short name for the menu title: 「主屏」 or the localized display name.
  var menuTitle: String { isPrimary ? "主屏" : name }
}

enum CaptureDisplays {
  /// `preferredID` of 0, or an id that is not currently connected, selects the
  /// primary/first screen. Returns nil only when no screen is connected.
  static func resolve(preferredID: UInt32, screens: [NSScreen] = NSScreen.screens) -> NSScreen? {
    let infos = screens.map(info(of:))
    guard let index = resolvedIndex(infos: infos, preferredID: preferredID) else { return nil }
    return screens[index]
  }

  static func list(screens: [NSScreen] = NSScreen.screens, preferredID: UInt32) -> [CaptureDisplay] {
    list(infos: screens.map(info(of:)), preferredID: preferredID)
  }

  static func list(infos: [CaptureScreenInfo], preferredID: UInt32) -> [CaptureDisplay] {
    guard let selected = resolvedIndex(infos: infos, preferredID: preferredID) else { return [] }
    let bases = infos.enumerated().map { index, info in
      baseLabel(name: displayName(info.name), points: info.points, isPrimary: index == 0)
    }
    var counts: [String: Int] = [:]
    for label in bases { counts[label, default: 0] += 1 }
    var seen: [String: Int] = [:]
    return infos.enumerated().map { index, info in
      var label = bases[index]
      if counts[label, default: 0] > 1 {
        let n = (seen[label] ?? 0) + 1
        seen[label] = n
        label += " · \(n)"
      }
      return CaptureDisplay(
        index: index,
        displayID: info.id,
        name: displayName(info.name),
        points: info.points,
        isPrimary: index == 0,
        isSelected: index == selected,
        menuLabel: label)
    }
  }

  static func resolvedIndex(infos: [CaptureScreenInfo], preferredID: UInt32) -> Int? {
    guard !infos.isEmpty else { return nil }
    if preferredID != 0, let match = infos.firstIndex(where: { $0.id == preferredID }) {
      return match
    }
    return 0
  }

  static func displayID(of screen: NSScreen) -> UInt32 {
    let key = NSDeviceDescriptionKey("NSScreenNumber")
    guard let number = screen.deviceDescription[key] as? NSNumber else { return 0 }
    return number.uint32Value
  }

  private static func info(of screen: NSScreen) -> CaptureScreenInfo {
    CaptureScreenInfo(id: displayID(of: screen), name: screen.localizedName, points: screen.frame.size)
  }

  private static func displayName(_ name: String) -> String {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? "显示器" : trimmed
  }

  private static func baseLabel(name: String, points: CGSize, isPrimary: Bool) -> String {
    let resolution = "\(Int(points.width.rounded()))×\(Int(points.height.rounded()))"
    if isPrimary { return "主屏 · \(name) · \(resolution)" }
    return "\(name) · \(resolution)"
  }
}

/// ScreenCaptureKit / global-CG display, decoupled from SCDisplay so selection
/// can be tested without a capture session.
struct DisplayRef: Equatable {
  var id: UInt32
  var frame: CGRect
}

enum DisplayMatching {
  /// Region hit wins, then the saved display, then the CG primary (origin
  /// zero), then the first display. Nil only when `displays` is empty.
  static func pick(displays: [DisplayRef], preferredID: UInt32?, region: CGRect?) -> DisplayRef? {
    if let region {
      let center = CGPoint(x: region.midX, y: region.midY)
      if let hit = displays.first(where: { $0.frame.contains(center) }) { return hit }
    }
    if let preferredID, preferredID != 0,
       let match = displays.first(where: { $0.id == preferredID }) {
      return match
    }
    if let main = displays.first(where: { $0.frame.origin == .zero }) { return main }
    return displays.first
  }
}

/// Conversions between a screen's local top-left points, global CG (the space
/// ScreenCaptureKit uses), and AppKit global points. Primary-screen height is
/// the CG y origin — it is not "the display being recorded".
enum DisplayGeometry {
  static let fullscreenBarTopInset: CGFloat = 45
  static let regionBarGap: CGFloat = 8
  static let regionBarClearance: CGFloat = 12
  static let regionBarEdgePad: CGFloat = 8

  static func primaryHeight(screens: [NSScreen], fallback: CGFloat) -> CGFloat {
    let height = screens.first?.frame.height ?? 0
    return height > 0 ? height : fallback
  }

  /// `localTopLeft` is the drag rect inside the picker window: origin at the
  /// top-left of that screen, y downward. The result is global CG.
  static func globalCG(localTopLeft rect: CGRect, screenFrame: CGRect, primaryHeight: CGFloat) -> CGRect {
    CGRect(
      x: screenFrame.minX + rect.minX,
      y: primaryHeight - (screenFrame.maxY - rect.minY),
      width: rect.width,
      height: rect.height)
  }

  /// AppKit frame (bottom-left origin) of a global-CG rect, expanded by `pad`.
  static func appKitRect(globalCG rect: CGRect, primaryHeight: CGFloat, pad: CGFloat = 0) -> CGRect {
    CGRect(
      x: rect.minX - pad,
      y: primaryHeight - rect.maxY - pad,
      width: rect.width + pad * 2,
      height: rect.height + pad * 2)
  }

  /// CG y of the top edge of an AppKit screen frame.
  static func cgTop(screenFrame: CGRect, primaryHeight: CGFloat) -> CGFloat {
    primaryHeight - screenFrame.maxY
  }

  /// Status bar origin in AppKit global points. Full screen uses the selected
  /// screen's frame (45pt below its top, which clears the menu bar on the
  /// primary). A region uses that screen for horizontal clamping and for the
  /// "flush with the top" test; y is derived from global CG.
  static func statusBarOrigin(region: CGRect?, screenFrame: CGRect, primaryHeight: CGFloat, barSize: CGSize) -> CGPoint {
    guard let region else {
      return CGPoint(
        x: screenFrame.midX - barSize.width / 2,
        y: screenFrame.maxY - barSize.height - fullscreenBarTopInset)
    }
    let half = barSize.width / 2
    let minCenter = screenFrame.minX + half + regionBarEdgePad
    let maxCenter = screenFrame.maxX - half - regionBarEdgePad
    let centerX = min(max(region.midX, minCenter), maxCenter)
    let distanceFromTop = region.minY - cgTop(screenFrame: screenFrame, primaryHeight: primaryHeight)
    let regionTop = primaryHeight - region.minY
    let y = distanceFromTop >= barSize.height + regionBarClearance
      ? regionTop + regionBarGap
      : regionTop - barSize.height - regionBarGap
    return CGPoint(x: centerX - half, y: y)
  }
}
