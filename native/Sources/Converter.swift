import AppKit
import Foundation

// 转码复用现有 CLI 的关键帧/裁剪/调色板管线，app 只负责采集和交互。
enum Converter {
  static func cliURL() -> URL {
    Bundle.main.resourceURL!
      .appendingPathComponent("cli/bin/screen2gif")
  }

  /// Conversion watchdog. A fixed 10 minute cap kills long recordings
  /// (smooth mode especially); this budget grows with the input and still
  /// dies if ffmpeg wedges.
  ///
  /// budget = clamp(floor + rate × duration, floor, ceiling)
  ///   floor = 180 s, ceiling = 48 h
  ///   rate  = 20 when argv contains "--smooth", otherwise 4
  /// duration is the recording length when the caller knows it. Otherwise
  /// estimate seconds as fileBytes / 256 KiB (about 2 Mbit/s, deliberately
  /// low, so a large file gets a long budget). Neither → floor only.
  static let watchdogFloorSeconds: TimeInterval = 180
  static let watchdogCeilingSeconds: TimeInterval = 48 * 60 * 60
  static let watchdogPlainRate: TimeInterval = 4
  static let watchdogSmoothRate: TimeInterval = 20
  static let watchdogBytesPerSecond: Int64 = 256 * 1024

  static func watchdogTimeout(duration: TimeInterval?, fileBytes: Int64?, arguments: [String]) -> TimeInterval {
    let rate = arguments.contains("--smooth") ? watchdogSmoothRate : watchdogPlainRate
    let seconds = resolvedInputSeconds(duration: duration, fileBytes: fileBytes)
    let budget = watchdogFloorSeconds + rate * seconds
    return min(watchdogCeilingSeconds, max(watchdogFloorSeconds, budget))
  }

  static func resolvedInputSeconds(duration: TimeInterval?, fileBytes: Int64?) -> TimeInterval {
    if let duration, duration.isFinite, duration > 0 { return duration }
    if let fileBytes, fileBytes > 0 {
      return TimeInterval(fileBytes) / TimeInterval(watchdogBytesPerSecond)
    }
    return 0
  }

  static func convert(mov: URL, regionPicked: Bool, settings: ExportSettings,
                      trackURL: URL? = nil,
                      inputDuration: TimeInterval? = nil,
                      completion: @escaping (Result<URL, Error>) -> Void) {
    let stampFormatter = DateFormatter()
    stampFormatter.dateFormat = "yyyyMMdd-HHmmss"
    let out = settings.directory
      .appendingPathComponent("screen2gif-\(stampFormatter.string(from: Date()))-\(UUID().uuidString.prefix(6)).gif")

    // The build embeds the full CLI; a missing file means an incomplete bundle.
    let cli = cliURL()
    guard FileManager.default.isExecutableFile(atPath: cli.path) else {
      completion(.failure(NSError(
        domain: "screen2gif", code: 2,
        userInfo: [NSLocalizedDescriptionKey:
          "找不到转码 CLI：\(cli.path)。应用资源不完整，请重新运行 native/build.sh"])))
      return
    }

    let watermarkURL: URL?
    do {
      if let text = settings.effectiveWatermarkText {
        let url = FileManager.default.temporaryDirectory
          .appendingPathComponent("s2g-watermark-\(UUID().uuidString).png")
        try TextWatermark.png(text).write(to: url, options: .atomic)
        watermarkURL = url
      } else { watermarkURL = nil }
    } catch {
      completion(.failure(error))
      return
    }

    let process = Process()
    process.executableURL = cli
    // 圈选录制时用户已经框定取景，禁用 auto 裁剪，避免成片被裁到只剩运动区域
    if settings.smooth, let trackURL {
      process.arguments = settings.smoothArguments(input: mov, output: out, track: trackURL)
    } else {
      process.arguments = settings.arguments(input: mov, output: out, regionPicked: regionPicked)
    }
    if let watermarkURL { process.arguments! += ["--watermark-overlay", watermarkURL.path] }
    var env = ProcessInfo.processInfo.environment
    env["PATH"] = searchPATH()
    process.environment = env
    // CLI 的具体诊断（node/ffmpeg 缺失、编码失败…）都写在 stderr，
    // 只透出 exit code 的话用户永远看不到真实原因。
    // stderr 量很小（< 64KB 管道缓冲），进程退出后一次读完即可，无死锁风险。
    let errPipe = Pipe()
    process.standardError = errPipe
    // 看门狗：CLI/ffmpeg 卡死时强杀并走失败路径，GUI 不至于永远停在「转码中…」。
    // 超时见 watchdogTimeout：随片长和是否 --smooth 伸缩，上下有界。
    let watchdog = DispatchWorkItem {
      if process.isRunning { process.terminate() }
    }
    let timeout = watchdogTimeout(
      duration: inputDuration, fileBytes: fileByteCount(mov), arguments: process.arguments ?? [])
    dbg("convert watchdog \(Int(timeout.rounded()))s")
    DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)
    process.terminationHandler = { proc in
      watchdog.cancel()
      if let watermarkURL { try? FileManager.default.removeItem(at: watermarkURL) }
      let errText = String(
        data: errPipe.fileHandleForReading.readDataToEndOfFile(),
        encoding: .utf8) ?? ""
      let lastLine = errText
        .split(separator: "\n")
        .map { $0.trimmingCharacters(in: .whitespaces) }
        .last(where: { !$0.isEmpty })
      if proc.terminationStatus == 0 {
        completion(.success(out))
      } else {
        let detail = lastLine.map { "：\($0)" } ?? ""
        completion(.failure(NSError(
          domain: "screen2gif", code: Int(proc.terminationStatus),
          userInfo: [NSLocalizedDescriptionKey:
            "转码失败（exit \(proc.terminationStatus)）\(detail)"])))
      }
    }
    do {
      try process.run()
    } catch {
      watchdog.cancel()
      if let watermarkURL { try? FileManager.default.removeItem(at: watermarkURL) }
      completion(.failure(error))
    }
  }

  // GUI app 继承的 PATH 只有 /usr/bin:/bin:/usr/sbin:/sbin，
  // CLI 的 shebang（env node）和它要调的 ffmpeg 都不在里面，必须自己拼。
  // 覆盖常见 node 版本管理器：nvm / fnm / volta / asdf。
  static func searchPATH() -> String {
    let home = FileManager.default.homeDirectoryForCurrentUser
    var dirs = ["/opt/homebrew/bin", "/opt/homebrew/sbin", "/usr/local/bin"]
    let nvm = home.appendingPathComponent(".nvm/versions/node")
    if let versions = try? FileManager.default.contentsOfDirectory(atPath: nvm.path) {
      // 字典序会把 v9 排在 v22 前面，按数字逐段比较、新版本优先
      dirs += versions
        .sorted(by: newestFirst)
        .map { nvm.appendingPathComponent("\($0)/bin").path }
    }
    let fnm = home.appendingPathComponent(".local/share/fnm/node-versions")
    if let versions = try? FileManager.default.contentsOfDirectory(atPath: fnm.path) {
      dirs += versions
        .sorted(by: newestFirst)
        .map { fnm.appendingPathComponent("\($0)/installation/bin").path }
    }
    dirs += [
      home.appendingPathComponent(".volta/bin").path,
      home.appendingPathComponent(".asdf/shims").path,
    ]
    dirs += ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]
    return dirs.joined(separator: ":")
  }

  private static func fileByteCount(_ url: URL) -> Int64? {
    guard let values = try? FileManager.default.attributesOfItem(atPath: url.path),
          let size = values[.size] else { return nil }
    let bytes: Int64
    if let number = size as? NSNumber { bytes = number.int64Value }
    else if let int = size as? Int { bytes = Int64(int) }
    else if let uint = size as? UInt64 { bytes = Int64(clamping: uint) }
    else { return nil }
    return bytes > 0 ? bytes : nil
  }

  private static func newestFirst(_ a: String, _ b: String) -> Bool {
    let x = versionNumbers(a)
    let y = versionNumbers(b)
    for i in 0..<max(x.count, y.count) {
      let l = i < x.count ? x[i] : 0
      let r = i < y.count ? y[i] : 0
      if l != r { return l > r }
    }
    return false
  }

  private static func versionNumbers(_ name: String) -> [Int] {
    name.split(separator: ".").map { Int($0.filter(\.isNumber)) ?? 0 }
  }
}


/// Abandoned raw captures (`s2g-*.mov` in the temp directory). Export deletes
/// its own file when it finishes; this sweep covers a crash or a killed process.
enum TempRecordings {
  static func sweepAbandonedCaptures(in directory: URL = FileManager.default.temporaryDirectory) {
    guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return }
    for name in names where name.hasPrefix("s2g-") && name.hasSuffix(".mov") {
      try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
    }
  }
}

// 依赖就位检查 + Homebrew 一键安装：GUI 侧对应 CLI 的 lib/deps.mjs。
// 启动时查一次，缺了直接在菜单里给「安装缺失依赖」按钮，
// 用户不用知道 ffmpeg/node/brew 是什么。
enum Deps {
  /// 缺失的依赖名（node / ffmpeg / ffprobe）
  static func missing() -> [String] {
    let dirs = Converter.searchPATH().split(separator: ":").map(String.init)
    func find(_ name: String) -> Bool {
      dirs.contains { FileManager.default.isExecutableFile(atPath: $0 + "/" + name) }
    }
    var result: [String] = []
    if !find("node") { result.append("node") }
    if !find("ffmpeg") { result.append("ffmpeg") }
    if !find("ffprobe") { result.append("ffprobe") }
    return result
  }

  static var brewURL: URL? {
    for path in ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"] {
      if FileManager.default.isExecutableFile(atPath: path) {
        return URL(fileURLWithPath: path)
      }
    }
    return nil
  }
}
