import AVFoundation
import AVKit
import Cocoa
import FlutterMacOS

final class LocalVideoPreviewFactory: NSObject, FlutterPlatformViewFactory {
  static let viewType = "com.lightarrives.readyagent/local-video"
  private let messenger: FlutterBinaryMessenger

  init(messenger: FlutterBinaryMessenger) {
    self.messenger = messenger
  }

  func create(withViewIdentifier viewId: Int64, arguments args: Any?) -> NSView {
    LocalVideoPreview(channel: FlutterMethodChannel(
      name: "\(Self.viewType)/\(viewId)", binaryMessenger: messenger))
  }
}

private final class LocalVideoPreview: NSView {
  private let video = AVPlayerView()
  private let channel: FlutterMethodChannel
  private var observation: NSKeyValueObservation?
  private var pending: FlutterResult?

  init(channel: FlutterMethodChannel) {
    self.channel = channel
    super.init(frame: .zero)
    video.frame = bounds
    video.autoresizingMask = [.width, .height]
    video.controlsStyle = .floating
    video.videoGravity = .resizeAspect
    addSubview(video)
    channel.setMethodCallHandler { [weak self] call, result in
      guard call.method == "open" else { result(FlutterMethodNotImplemented); return }
      guard let self, self.video.player == nil,
            let path = call.arguments as? String,
            path.hasPrefix("/"), !path.hasPrefix("//"),
            !path.utf8.contains(0) else { result(false); return }
      let url = URL(fileURLWithPath: path, isDirectory: false)
      guard ["mp4", "m4v", "mov", "webm", "ogv"].contains(url.pathExtension.lowercased())
        else { result(false); return }

      // An attachment must not load other files or network resources by reference.
      let asset = AVURLAsset(url: url, options: [
        AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue
      ])
      let item = AVPlayerItem(asset: asset)
      self.pending = result
      self.observation = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
        let status = item.status
        guard status != .unknown else { return }
        DispatchQueue.main.async {
          guard let self, let reply = self.pending else { return }
          self.pending = nil
          self.observation = nil
          reply(status == .readyToPlay)
        }
      }
      self.video.player = AVPlayer(playerItem: item)
    }
  }

  required init?(coder: NSCoder) { fatalError("Use init(channel:)") }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if newWindow == nil { video.player?.pause() }
    super.viewWillMove(toWindow: newWindow)
  }

  deinit {
    channel.setMethodCallHandler(nil)
    observation?.invalidate()
    video.player?.pause()
    video.player = nil
    pending?(false)
  }
}
