import AppKit
import Foundation
import QuartzCore

/// Samples cursor position + button state during a recording so the smooth
/// export can drive its camera and render its own cursor. Polling
/// NSEvent (rather than a CGEvent tap) needs no Accessibility permission.
/// Coordinates are converted from AppKit global (bottom-left origin) into
/// recording source pixels (top-left origin of the captured region).
final class CursorLogger: @unchecked Sendable {
  struct Track: Codable, Sendable {
    struct Point: Codable, Sendable { let t: Double; let x: Int; let y: Int }
    var points: [Point] = []
    var clicks: [Double] = []
  }

  private struct Sample { let t: Double; let x: Double; let y: Double; let buttons: Int }

  private let lock = NSLock()
  private var samples: [Sample] = []
  private var timer: DispatchSourceTimer?
  private var t0: Double = 0
  private var region: CGRect = .zero
  private var scale: CGFloat = 1
  private var screenHeight: CGFloat = 0

  var isRunning: Bool { lock.withLock { timer != nil } }

  func start(region: CGRect, scale: CGFloat) {
    stop()
    let height = NSScreen.screens.first { $0.frame.origin == .zero }?.frame.height ?? 0
    lock.withLock {
      self.region = region
      self.scale = scale
      self.screenHeight = height
      self.samples.removeAll(keepingCapacity: true)
      self.t0 = CACurrentMediaTime()
      let t = DispatchSource.makeTimerSource(queue: .global(qos: .userInteractive))
      t.schedule(deadline: .now(), repeating: 1.0 / 120.0, leeway: .milliseconds(2))
      t.setEventHandler { [weak self] in self?.sample() }
      t.resume()
      self.timer = t
    }
  }

  private func sample() {
    let loc = NSEvent.mouseLocation
    let buttons = NSEvent.pressedMouseButtons
    let s = Sample(t: CACurrentMediaTime(), x: loc.x, y: loc.y, buttons: buttons)
    lock.withLock { samples.append(s) }
  }

  /// Stop sampling and reduce the raw samples into a cursor track whose times
  /// are relative to start() and whose coordinates are source pixels.
  @discardableResult
  func stop() -> Track {
    let (raw, region, scale, screenHeight, t0) = lock.withLock { () -> ([Sample], CGRect, CGFloat, CGFloat, Double) in
      let raw = samples
      timer?.cancel()
      timer = nil
      samples.removeAll(keepingCapacity: true)
      return (raw, self.region, self.scale, self.screenHeight, self.t0)
    }
    var track = Track()
    var lastButtons = 0
    var lastEmit = -1.0
    for (i, s) in raw.enumerated() {
      let t = s.t - t0
      if s.buttons != 0 && lastButtons == 0 && t >= 0 { track.clicks.append(round(t * 1000) / 1000) }
      lastButtons = s.buttons
      // 30 Hz is plenty for the eased camera/overlay and keeps the track small
      guard t - lastEmit >= 1.0 / 30.0 || i == raw.count - 1 else { continue }
      lastEmit = t
      let cgX = s.x
      let cgY = screenHeight - s.y
      let px = (cgX - region.minX) * scale
      let py = (cgY - region.minY) * scale
      track.points.append(.init(t: round(max(0, t) * 1000) / 1000, x: Int(px.rounded()), y: Int(py.rounded())))
    }
    return track
  }

  func write(_ track: Track, to url: URL) throws {
    let enc = JSONEncoder()
    enc.outputFormatting = [.sortedKeys]
    try enc.encode(track).write(to: url, options: .atomic)
  }
}
