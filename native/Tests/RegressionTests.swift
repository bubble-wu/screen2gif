import AppKit
import Foundation
import ServiceManagement

func dbg(_ message: String) { }

@MainActor
private final class MockLoginItem: LoginItemService {
  var status: SMAppService.Status = .notRegistered
  var registeredStatus: SMAppService.Status = .enabled
  var registrationCount = 0
  var unregistrationCount = 0
  var failure: Error?
  func register() throws {
    registrationCount += 1
    if let failure { throw failure }
    status = registeredStatus
  }
  func unregister() throws {
    unregistrationCount += 1
    if let failure { throw failure }
    status = .notRegistered
  }
}

private final class MemoryPreferences: PreferencesStorage {
  var values: [String: Any] = [:]
  func object(forKey key: String) -> Any? { values[key] }
  func set(_ value: Any?, forKey key: String) { values[key] = value }
}

@main
struct RegressionTests {
  @MainActor static func main() async throws {
    var passed = 0
    func check(_ label: String, _ body: () throws -> Void) rethrows {
      try body()
      passed += 1
      print("PASS \(label)")
    }
    func expect(_ value: @autoclosure () -> Bool, _ label: String = "assertion") {
      if !value() { fatalError(label) }
    }

    check("old session completion cannot finish its replacement") {
      var state = RecordingLifecycle()
      let old = state.begin()
      expect(state.started(old))
      expect(state.finish(old))
      let current = state.begin()
      expect(!state.started(old))
      expect(!state.finish(old))
      expect(state.accepts(current))
      expect(!state.isRecording)
      expect(state.started(current))
      expect(state.isRecording)
      expect(state.finish(current))
      expect(!state.isRecording && state.id == nil)
      expect(!state.finish(current))
    }

    check("starting is not recording; cancellation invalidates readiness") {
      var state = RecordingLifecycle()
      let id = state.begin()
      expect(!state.isRecording)
      state.finish(id)
      expect(!state.started(id))
    }

    let ready = CaptureResult<Int>()
    ready.resolve(.success(42))
    ready.resolve(.success(99))
    let earlyValue = try await ready.value()
    check("delegate readiness arriving before wait is retained once") { expect(earlyValue == 42) }

    let late = CaptureResult<Int>()
    let began = Date()
    do {
      _ = try await captureWithDeadline(seconds: 0.04) { try await late.value() }
      fatalError("missing timeout")
    } catch CaptureDeadlineError.timeout { }
    check("unresponsive operation returns at deadline") { expect(Date().timeIntervalSince(began) < 1) }
    late.resolve(.success(1)) // A late callback must not resume a continuation twice.

    let blocked = CaptureResult<Int>()
    let pending = Task { @MainActor in
      try await captureWithDeadline(seconds: 60) { try await blocked.value() }
    }
    try await Task.sleep(nanoseconds: 20_000_000)
    let cancelledAt = Date()
    pending.cancel()
    do { _ = try await pending.value; fatalError("cancellation ignored") }
    catch is CancellationError { }
    check("cancellation returns without waiting for SDK callback") { expect(Date().timeIntervalSince(cancelledAt) < 1) }
    blocked.resolve(.success(2))

    _ = NSApplication.shared
    check("cancelled selection windows and content views are released") {
      for _ in 0..<20 {
        weak var weakWindow: NSWindow?
        weak var weakView: NSView?
        var calls = 0
        autoreleasepool {
          var window: NSWindow? = RegionPicker.makeWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 240)) { rect in
            expect(rect == nil)
            calls += 1
          }
          weakWindow = window
          weakView = window?.contentView
          let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window!.windowNumber, context: nil, characters: "\u{1b}",
            charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
          window?.contentView?.keyDown(with: escape)
          window = nil
        }
        expect(calls == 1)
        expect(weakWindow == nil && weakView == nil, "selection retained after cancellation")
      }
    }

    check("menu icons support native template rendering in both states") {
      let idle = CaptureIcon.menuBar(recording: false)
      let active = CaptureIcon.menuBar(recording: true)
      expect(idle.isTemplate && active.isTemplate)
      expect(idle.size == NSSize(width: 18, height: 18))
      expect(idle.tiffRepresentation != active.tiffRepresentation)
    }
    check("settings bundle provides Noto Sans SC and outlined Lucide icons") {
      expect(SettingsStyle.nativeFont(13).familyName == "Noto Sans SC")
      for name in ["folder", "sliders-horizontal", "keyboard", "power", "type", "search", "rotate-ccw", "pencil", "circle-check"] {
        let image = NSImage(contentsOf: SettingsStyle.resourceURL.appendingPathComponent("Lucide/\(name).pdf"))
        expect(image != nil && image?.size == NSSize(width: 24, height: 24), "missing vector icon \(name)")
        if name == "power" || name == "rotate-ccw" {
          let bitmap = NSBitmapImageRep(data: image!.tiffRepresentation!)!
          expect(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh * 2 / 3)!.alphaComponent < 0.1,
            "outline icon has an accidental solid fill: \(name)")
        }
      }
    }

    check("shortcut recorder fits long states and preserves cancel, disable and modifier validation") {
      let view = ShortcutCaptureView(frame: .zero)
      let original = HotKeyAction.fullscreen.defaultCombo
      view.combo = original
      var commits = 0
      var committed: KeyCombo?
      view.onCommit = { value in commits += 1; committed = value; view.combo = value }
      @MainActor func key(_ code: UInt16, _ characters: String, _ modifiers: NSEvent.ModifierFlags = []) {
        view.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
          timestamp: 0, windowNumber: 0, context: nil, characters: characters,
          charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!)
      }
      @MainActor func fits() {
        let label = view.accessibilityValue() as? String ?? ""
        let width = (label as NSString).size(withAttributes: [.font: SettingsStyle.nativeFont(12.5, weight: 500)]).width
        expect(view.intrinsicContentSize.width >= width + 20)
      }
      _ = view.accessibilityPerformPress()
      fits()
      key(0, "a")
      expect(commits == 0 && view.accessibilityValue() as? String == "需含 ⌘/⌃/⌥")
      fits()
      key(53, "\u{1b}")
      expect(commits == 0 && view.combo == original)
      _ = view.accessibilityPerformPress()
      key(51, "\u{7f}")
      expect(commits == 1 && committed == nil)
      fits()
      _ = view.accessibilityPerformPress()
      key(49, " ", [.control, .option, .shift, .command])
      expect(commits == 2 && committed?.label == "⌃⌥⇧⌘空格")
      fits()
      view.onCommit = nil
    }

    check("settings defaults and legacy output folder survive migration without writes") {
      let storage = MemoryPreferences()
      let fresh = AppPreferences(storage: storage)
      expect(fresh.quality == .balanced && fresh.playSounds && fresh.revealAfterExport)
      expect(!fresh.watermarkEnabled && fresh.watermarkText.isEmpty)
      expect(storage.values.isEmpty)
      storage.values["outputDirectory"] = "/tmp/原有录制文件夹"
      storage.values["exportQuality"] = "unknown-future-value"
      let migrated = AppPreferences(storage: storage)
      expect(migrated.directory.path == "/tmp/原有录制文件夹")
      expect(migrated.quality == .balanced)
      expect(storage.values.count == 2)
    }

    check("settings persist and active recording retains its original snapshot") {
      let storage = MemoryPreferences()
      let preferences = AppPreferences(storage: storage)
      let active = preferences.snapshot
      preferences.directory = URL(fileURLWithPath: "/tmp/GIF output")
      preferences.quality = .clear
      preferences.playSounds = false
      preferences.revealAfterExport = false
      let reloaded = AppPreferences(storage: storage)
      expect(reloaded.directory.path == "/tmp/GIF output" && reloaded.quality == .clear)
      expect(!reloaded.playSounds && !reloaded.revealAfterExport)
      expect(active.directory != reloaded.directory && active.quality == .balanced)
      expect(active.playSounds && active.revealAfterExport)
    }

    check("reset restores defaults, persists them, and preserves an active recording snapshot") {
      let storage = MemoryPreferences()
      let preferences = AppPreferences(storage: storage)
      preferences.directory = URL(fileURLWithPath: "/tmp/custom")
      preferences.quality = .compact
      preferences.playSounds = false
      preferences.revealAfterExport = false
      preferences.watermarkEnabled = true
      preferences.watermarkText = "保留在正在录制的快照中"
      let active = preferences.snapshot
      preferences.resetAll()
      let reloaded = AppPreferences(storage: storage)
      expect(reloaded.directory == AppPreferences.defaultDirectory)
      expect(reloaded.quality == .balanced && reloaded.playSounds && reloaded.revealAfterExport)
      expect(!reloaded.watermarkEnabled && reloaded.watermarkText.isEmpty)
      expect(active.quality == .compact && active.effectiveWatermarkText == "保留在正在录制的快照中")
    }

    check("shortcut edits, disable, reload, and reset retain existing persistence keys") {
      let storage = MemoryPreferences()
      let shortcuts = ShortcutStore(storage: storage, registersGlobally: false)
      expect(storage.values.isEmpty)
      let custom = KeyCombo(keyCode: 15, modifiers: [.control, .option], display: "R")
      shortcuts.setCombo(custom, for: .fullscreen)
      shortcuts.setCombo(nil, for: .region)
      expect(storage.values["hotkey.region.key"] as? Int == -1)
      let reloaded = ShortcutStore(storage: storage, registersGlobally: false)
      expect(reloaded.combos[.fullscreen] == custom)
      expect(reloaded.combos.keys.contains(.region))
      expect((reloaded.combos[.region] ?? nil) == nil)
      reloaded.resetAll()
      let reset = ShortcutStore(storage: storage, registersGlobally: false)
      for action in HotKeyAction.allCases { expect(reset.combos[action] == action.defaultCombo) }
    }

    check("export presets reach the CLI and preserve explicit region framing") {
      let source = URL(fileURLWithPath: "/tmp/演示 录制.mov")
      let destination = URL(fileURLWithPath: "/tmp/自选文件夹/演示.gif")
      let expected = [(ExportQuality.clear, "0", "20", "600", "high"),
                      (.balanced, "1440", "12", "360", "default"),
                      (.compact, "720", "8", "180", "default")]
      let track = URL(fileURLWithPath: "/tmp/光标.json")
      for (quality, width, fps, cap, sensitivity) in expected {
        let settings = ExportSettings(directory: destination.deletingLastPathComponent(),
          quality: quality, playSounds: true, revealAfterExport: true)
        let args = settings.arguments(input: source, output: destination, regionPicked: false)
        expect(args == ["convert", source.path, "-o", destination.path, "--width", width,
                        "--fps", fps, "--max-frames", cap, "--sensitivity", sensitivity])
        expect(settings.arguments(input: source, output: destination, regionPicked: true)
          == args + ["--crop", "off"])
        expect(settings.smoothArguments(input: source, output: destination, track: track)
          == ["convert", source.path, "-o", destination.path, "--smooth", "--track", track.path,
              "--width", width, "--fps", fps, "--max-frames", cap])
      }
    }

    check("watermark text persists while disabled and recording freezes its text") {
      let storage = MemoryPreferences()
      let preferences = AppPreferences(storage: storage)
      preferences.watermarkText = "  演示 👩🏽‍💻 ✨\n第二行  "
      expect(preferences.snapshot.effectiveWatermarkText == nil)
      preferences.watermarkEnabled = true
      let recording = preferences.snapshot
      expect(recording.effectiveWatermarkText == "演示 👩🏽‍💻 ✨ 第二行")
      preferences.watermarkText = "下次录制"
      preferences.watermarkEnabled = false
      let reloaded = AppPreferences(storage: storage)
      expect(!reloaded.watermarkEnabled && reloaded.watermarkText == "下次录制")
      expect(recording.effectiveWatermarkText == "演示 👩🏽‍💻 ✨ 第二行")
      preferences.watermarkEnabled = true
      preferences.watermarkText = " \n\t "
      expect(preferences.snapshot.effectiveWatermarkText == nil)
      expect(TextWatermark.normalized(String(repeating: "👨‍👩‍👧‍👦", count: 45)).count == 40)
    }

    check("watermark limit applies to writes and legacy values without splitting emoji") {
      let storage = MemoryPreferences()
      let emoji = "👩🏽‍💻"
      storage.values["watermarkText"] = String(repeating: emoji, count: 45)
      let preferences = AppPreferences(storage: storage)
      expect(preferences.watermarkText == String(repeating: emoji, count: 40))
      expect((storage.values["watermarkText"] as? String)?.count == 45, "reading must not rewrite preferences")
      preferences.watermarkText = String(repeating: emoji, count: 50)
      expect(preferences.watermarkText.count == 40)
      expect((storage.values["watermarkText"] as? String)?.count == 40)
      expect(AppPreferences(storage: storage).watermarkText == preferences.watermarkText)
    }

    try check("watermark renders Chinese and color emoji with translucent pixels") {
      let bitmap = try TextWatermark.bitmap("制作 / 小吴 👩🏽‍💻 ✨")
      var visible = 0, colored = 0
      for y in 0..<bitmap.pixelsHigh {
        for x in 0..<bitmap.pixelsWide {
          let color = bitmap.colorAt(x: x, y: y)!.usingColorSpace(.deviceRGB)!
          expect(color.alphaComponent <= 0.51, "watermark must stay translucent, including emoji")
          if color.alphaComponent > 0.1 {
            visible += 1
            if abs(color.redComponent - color.blueComponent) > 0.15 { colored += 1 }
          }
        }
      }
      expect(visible > 300 && colored > 20, "missing text or color emoji pixels")
      expect(bitmap.colorAt(x: 0, y: 0)!.alphaComponent < 0.01)
      if let directory = ProcessInfo.processInfo.environment["S2G_TEST_ARTIFACT_DIR"] {
        try TextWatermark.png("制作 / 小吴 👩🏽‍💻 ✨").write(to:
          URL(fileURLWithPath: directory).appendingPathComponent("watermark.png"))
      }
    }

    check("login item enables once by default, with no registration in init") {
      let storage = MemoryPreferences()
      let service = MockLoginItem()
      let login = LaunchAtLogin(service: service, storage: storage)
      expect(service.registrationCount == 0 && storage.values.isEmpty)
      login.start()
      expect(login.isEnabled && service.registrationCount == 1)
      login.start()
      expect(service.registrationCount == 1)
      login.setEnabled(false)
      let reopened = LaunchAtLogin(service: service, storage: storage)
      reopened.start()
      expect(!reopened.isEnabled && service.registrationCount == 1 && service.unregistrationCount == 1)
    }

    check("external login-item changes remain authoritative after app restart") {
      let storage = MemoryPreferences()
      let service = MockLoginItem()
      let login = LaunchAtLogin(service: service, storage: storage)
      login.start()
      service.status = .requiresApproval
      login.refresh()
      expect(!login.isEnabled && login.needsApproval)
      login.start()
      expect(service.registrationCount == 1)
      service.status = .notRegistered
      LaunchAtLogin(service: service, storage: storage).start()
      expect(service.registrationCount == 1)
    }

    check("pending system approval is shown truthfully and not repeatedly registered") {
      let service = MockLoginItem()
      service.registeredStatus = .requiresApproval
      let login = LaunchAtLogin(service: service, storage: MemoryPreferences())
      login.start()
      expect(!login.isEnabled && login.needsApproval && login.detail.contains("尚未开启"))
      login.setEnabled(true)
      expect(service.registrationCount == 1)
      service.status = .enabled
      login.refresh()
      expect(login.isEnabled && !login.needsApproval)
    }

    check("failed login-item changes report errors without claiming success") {
      let storage = MemoryPreferences()
      let service = MockLoginItem()
      service.failure = NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "blocked"])
      let login = LaunchAtLogin(service: service, storage: storage)
      login.start()
      expect(!login.isEnabled && login.errorMessage?.contains("blocked") == true)
      login.start()
      expect(service.registrationCount == 1)
      service.failure = nil
      login.setEnabled(true)
      expect(login.isEnabled && login.errorMessage == nil)
      service.failure = NSError(domain: "test", code: 2)
      login.setEnabled(false)
      expect(login.isEnabled && login.errorMessage != nil)
    }

    check("existing login registration or disapproval is preserved on migration") {
      for status in [SMAppService.Status.enabled, .requiresApproval] {
        let service = MockLoginItem()
        service.status = status
        let login = LaunchAtLogin(service: service, storage: MemoryPreferences())
        login.start()
        expect(login.status == status && service.registrationCount == 0)
      }
    }
    check("display selection labels screens and falls back to the primary") {
      let infos = [
        CaptureScreenInfo(id: 1, name: "Built-in", points: CGSize(width: 1512, height: 982)),
        CaptureScreenInfo(id: 7, name: "DELL", points: CGSize(width: 1920, height: 1080)),
        CaptureScreenInfo(id: 8, name: "DELL", points: CGSize(width: 1920, height: 1080)),
      ]
      let selected = CaptureDisplays.list(infos: infos, preferredID: 8)
      expect(selected[0].menuLabel == "主屏 · Built-in · 1512×982" && selected[0].menuTitle == "主屏")
      expect(!selected[0].isSelected && selected[0].isPrimary)
      expect(selected[1].menuLabel == "DELL · 1920×1080 · 1" && !selected[1].isSelected)
      expect(selected[2].menuLabel == "DELL · 1920×1080 · 2" && selected[2].isSelected)
      expect(selected[2].menuTitle == "DELL")
      let fallback = CaptureDisplays.list(infos: infos, preferredID: 99)
      expect(fallback[0].isSelected && !fallback[2].isSelected)
      expect(CaptureDisplays.list(infos: infos, preferredID: 0)[0].isSelected)
      expect(CaptureDisplays.resolvedIndex(infos: [], preferredID: 8) == nil)
      let blank = CaptureDisplays.list(
        infos: [CaptureScreenInfo(id: 3, name: "  ", points: CGSize(width: 800.2, height: 599.6))],
        preferredID: 0)
      expect(blank[0].menuLabel == "主屏 · 显示器 · 800×600")

      let primary = DisplayRef(id: 1, frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
      let upper = DisplayRef(id: 5, frame: CGRect(x: 0, y: -1080, width: 1920, height: 1080))
      let displays = [upper, primary]
      expect(DisplayMatching.pick(displays: displays, preferredID: nil, region: nil)?.id == 1)
      expect(DisplayMatching.pick(displays: displays, preferredID: 0, region: nil)?.id == 1)
      expect(DisplayMatching.pick(displays: displays, preferredID: 5, region: nil)?.id == 5)
      expect(DisplayMatching.pick(displays: displays, preferredID: 42, region: nil)?.id == 1)
      let onUpper = CGRect(x: 100, y: -1000, width: 200, height: 100)
      expect(DisplayMatching.pick(displays: displays, preferredID: 1, region: onUpper)?.id == 5)
      let outside = CGRect(x: 9000, y: 9000, width: 10, height: 10)
      expect(DisplayMatching.pick(displays: displays, preferredID: 5, region: outside)?.id == 5)
      expect(DisplayMatching.pick(displays: [], preferredID: 5, region: onUpper) == nil)
    }

    check("region geometry uses the selected screen and keeps the primary placement") {
      let local = CGRect(x: 12, y: 34, width: 56, height: 78)
      let primary = CGRect(x: 0, y: 0, width: 1440, height: 900)
      let global = DisplayGeometry.globalCG(localTopLeft: local, screenFrame: primary, primaryHeight: 900)
      expect(global == local, "primary-screen local coordinates stay global CG")
      let border = DisplayGeometry.appKitRect(globalCG: global, primaryHeight: 900, pad: 28)
      expect(border == CGRect(x: 12 - 28, y: 900 - (34 + 78) - 28, width: 56 + 56, height: 78 + 56))
      let bar = CGSize(width: 220, height: 32)
      let full = DisplayGeometry.statusBarOrigin(region: nil, screenFrame: primary, primaryHeight: 900, barSize: bar)
      expect(full == CGPoint(x: 720 - 110, y: 900 - 32 - 45))
      let region = CGRect(x: 100, y: 80, width: 400, height: 300)
      let above = DisplayGeometry.statusBarOrigin(region: region, screenFrame: primary, primaryHeight: 900, barSize: bar)
      expect(above == CGPoint(x: 190, y: 828))
      let flush = DisplayGeometry.statusBarOrigin(
        region: CGRect(x: 100, y: 4, width: 400, height: 300),
        screenFrame: primary, primaryHeight: 900, barSize: bar)
      expect(flush.y == 856)

      // Secondary screen, bottom-aligned and shorter than the primary: local (40, 10) → CG y 310.
      let side = CGRect(x: 1440, y: 0, width: 800, height: 600)
      let sideLocal = CGRect(x: 40, y: 10, width: 200, height: 100)
      let sideGlobal = DisplayGeometry.globalCG(localTopLeft: sideLocal, screenFrame: side, primaryHeight: 900)
      expect(sideGlobal == CGRect(x: 1480, y: 310, width: 200, height: 100))
      let sideBar = DisplayGeometry.statusBarOrigin(region: sideGlobal, screenFrame: side, primaryHeight: 900, barSize: bar)
      // 10pt from the top is inside the selection, so the bar sits under that edge.
      expect(sideBar.y == 550)
      expect(sideBar.x == 1480 + 100 - 110)

      // Screen above the primary: AppKit frame (0, 900, 1440, 900), CG top at -900.
      let aboveScreen = CGRect(x: 0, y: 900, width: 1440, height: 900)
      let aboveGlobal = DisplayGeometry.globalCG(
        localTopLeft: CGRect(x: 10, y: 20, width: 100, height: 50),
        screenFrame: aboveScreen, primaryHeight: 900)
      expect(aboveGlobal == CGRect(x: 10, y: -880, width: 100, height: 50))
      let aboveFull = DisplayGeometry.statusBarOrigin(region: nil, screenFrame: aboveScreen, primaryHeight: 900, barSize: bar)
      expect(aboveFull == CGPoint(x: 720 - 110, y: 1800 - 32 - 45))
    }

    check("capture display preference persists and defaults to the primary") {
      let storage = MemoryPreferences()
      let fresh = AppPreferences(storage: storage)
      expect(fresh.captureDisplayID == 0 && storage.values["captureDisplayID"] == nil)
      fresh.captureDisplayID = 42
      expect(AppPreferences(storage: storage).captureDisplayID == 42)
      fresh.resetAll()
      expect(AppPreferences(storage: storage).captureDisplayID == 0)
      storage.values["captureDisplayID"] = -3
      expect(AppPreferences(storage: storage).captureDisplayID == 0)
      storage.values["captureDisplayID"] = "nope"
      expect(AppPreferences(storage: storage).captureDisplayID == 0)
    }

    try check("abandoned raw captures are removed and unrelated temp files stay") {
      let dir = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("s2g-sweep-\(UUID().uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: dir) }
      let stale = dir.appendingPathComponent("s2g-\(UUID().uuidString).mov")
      let sidecar = dir.appendingPathComponent("s2g-track.json")
      let keep = dir.appendingPathComponent("notes.mov")
      try Data("mov".utf8).write(to: stale)
      try Data("{}".utf8).write(to: sidecar)
      try Data("keep".utf8).write(to: keep)
      TempRecordings.sweepAbandonedCaptures(in: dir)
      expect(!FileManager.default.fileExists(atPath: stale.path))
      expect(FileManager.default.fileExists(atPath: sidecar.path))
      expect(FileManager.default.fileExists(atPath: keep.path))
    }

    check("conversion watchdog scales with duration and smooth mode") {
      let source = URL(fileURLWithPath: "/tmp/in.mov")
      let destination = URL(fileURLWithPath: "/tmp/out.gif")
      let track = URL(fileURLWithPath: "/tmp/track.json")
      let plain = ExportSettings(directory: destination.deletingLastPathComponent(),
        quality: .balanced, playSounds: true, revealAfterExport: true)
        .arguments(input: source, output: destination, regionPicked: false)
      let smooth = ExportSettings(directory: destination.deletingLastPathComponent(),
        quality: .balanced, playSounds: true, revealAfterExport: true, smooth: true)
        .smoothArguments(input: source, output: destination, track: track)
      expect(!plain.contains("--smooth") && smooth.contains("--smooth"))
      let floor = Converter.watchdogFloorSeconds
      let ceiling = Converter.watchdogCeilingSeconds
      expect(Converter.watchdogTimeout(duration: nil, fileBytes: nil, arguments: plain) == floor)
      expect(Converter.watchdogTimeout(duration: 0, fileBytes: nil, arguments: plain) == floor)
      expect(Converter.watchdogTimeout(duration: .infinity, fileBytes: nil, arguments: smooth) == floor)
      let shortPlain = Converter.watchdogTimeout(duration: 10, fileBytes: nil, arguments: plain)
      let shortSmooth = Converter.watchdogTimeout(duration: 10, fileBytes: 50_000_000, arguments: smooth)
      expect(shortPlain == floor + Converter.watchdogPlainRate * 10)
      expect(shortSmooth == floor + Converter.watchdogSmoothRate * 10)
      expect(shortSmooth > shortPlain)
      let tenMinutes = Converter.watchdogTimeout(duration: 600, fileBytes: nil, arguments: smooth)
      expect(tenMinutes > 600 && tenMinutes == floor + Converter.watchdogSmoothRate * 600)
      let fromSize = Converter.watchdogTimeout(duration: nil, fileBytes: Converter.watchdogBytesPerSecond * 100, arguments: plain)
      expect(fromSize == floor + Converter.watchdogPlainRate * 100)
      expect(Converter.resolvedInputSeconds(duration: .nan, fileBytes: Converter.watchdogBytesPerSecond) == 1)
      let huge = Converter.watchdogTimeout(duration: 100_000, fileBytes: nil, arguments: smooth)
      expect(huge == ceiling)
      expect(floor >= 180 && ceiling >= 24 * 60 * 60)
    }

    _ = NSApplication.shared
    check("connected screens default to the primary display") {
      let screens = NSScreen.screens
      if screens.isEmpty { return }
      let list = CaptureDisplays.list(screens: screens, preferredID: 0)
      expect(list.first?.isPrimary == true && list.first?.isSelected == true)
      expect(list.first?.menuLabel.hasPrefix("主屏 · ") == true)
      expect(list.filter(\.isSelected).count == 1)
      expect(list.allSatisfy { $0.menuLabel.contains("×") })
      expect(CaptureDisplays.resolve(preferredID: 0, screens: screens) === screens[0])
      expect(CaptureDisplays.resolve(preferredID: UInt32.max, screens: screens) === screens[0])
    }

    print("\(passed) native regression checks passed")
  }
}
