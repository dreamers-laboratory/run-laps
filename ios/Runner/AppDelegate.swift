import AVFoundation
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var player: AVAudioPlayer?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let messenger = engineBridge.pluginRegistry.registrar(forPlugin: "laps")!.messenger()
    FlutterMethodChannel(name: "laps", binaryMessenger: messenger).setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "bell": result(self?.ring((call.arguments as! FlutterStandardTypedData).data))
      case "saver", "canSave": result(false)  // Low Power Mode is the user's switch on iPhone
      case "appVersion":
        let bundle = Bundle.main
        if let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
           let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String {
          result("\(version) (\(build))")
        } else {
          result(nil)
        }
      case "shareRunJson":
        guard let args = call.arguments as? [String: String],
              let name = args["name"], let json = args["json"], let self else {
          result(FlutterError(code: "share_failed", message: "Missing export data", details: nil))
          return
        }
        result(self.shareRunJson(name, json))
      default: result(nil)
      }
    }
  }

  private func shareRunJson(_ name: String, _ json: String) -> Bool {
    guard name.range(of: #"^run-laps-[0-9T-]+\.json$"#, options: .regularExpression) != nil,
          let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }),
          var presenter = scene.windows.first(where: \.isKeyWindow)?.rootViewController else { return false }
    while let next = presenter.presentedViewController { presenter = next }
    let manager = FileManager.default
    let directory = manager.temporaryDirectory.appendingPathComponent("run-exports", isDirectory: true)
    let shareDir = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    do {
      try manager.createDirectory(at: shareDir, withIntermediateDirectories: true)
      if let children = try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey]) {
        for child in children where child != shareDir {
          if let date = try? child.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
             Date().timeIntervalSince(date) > 86400 {
            try? manager.removeItem(at: child)
          }
        }
      }
      let file = shareDir.appendingPathComponent(name)
      try Data(json.utf8).write(to: file, options: .atomic)
      let activity = UIActivityViewController(activityItems: [file], applicationActivities: nil)
      if let popover = activity.popoverPresentationController {
        popover.sourceView = presenter.view
        let bounds = presenter.view.bounds
        popover.sourceRect = CGRect(x: bounds.midX, y: bounds.midY, width: 1, height: 1)
        popover.permittedArrowDirections = []
      }
      presenter.present(activity, animated: true)
      return true
    } catch {
      return false
    }
  }

  /// The bell is 16-bit mono PCM at 44.1 kHz; it plays over music without pausing it.
  private func ring(_ pcm: Data) -> Bool {
    func le<T: FixedWidthInteger>(_ v: T) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
    let header: [Data] = [
      Data("RIFF".utf8), le(UInt32(36 + pcm.count)), Data("WAVEfmt ".utf8), le(UInt32(16)), le(UInt16(1)),
      le(UInt16(1)), le(UInt32(44100)), le(UInt32(88200)), le(UInt16(2)), le(UInt16(16)), Data("data".utf8),
      le(UInt32(pcm.count)),
    ]
    let wav = header.reduce(Data(), +) + pcm
    try? AVAudioSession.sharedInstance().setCategory(.playback, options: .mixWithOthers)
    try? AVAudioSession.sharedInstance().setActive(true)
    player = try? AVAudioPlayer(data: wav)
    return player?.play() ?? false
  }
}
