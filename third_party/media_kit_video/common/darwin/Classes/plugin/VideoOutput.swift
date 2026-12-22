import CoreGraphics
import Foundation

#if canImport(Flutter)
  import Flutter
#elseif canImport(FlutterMacOS)
  import FlutterMacOS
#endif

#if os(iOS)
  import UIKit
#endif

#if SWIFT_PACKAGE
  import Mpv
#endif

// This class creates and manipulates the different types of FlutterTexture,
// handles resizing, rendering calls, and notify Flutter when a new frame is
// available to render.
//
// To improve the user experience, a worker is used to execute heavy tasks on a
// dedicated thread.
public class VideoOutput: NSObject {
  // Will be called on the main thread
  public typealias TextureUpdateCallback = (Int64, CGSize) -> Void

  private static let isSimulator: Bool = {
    let isSim: Bool
    #if targetEnvironment(simulator)
      isSim = true
    #else
      isSim = false
    #endif
    return isSim
  }()

  private let handle: OpaquePointer
  private let enableHardwareAcceleration: Bool
  private let registry: FlutterTextureRegistry
  private let textureUpdateCallback: TextureUpdateCallback
  private let worker: Worker = .init()
  private var width: Int64?
  private var height: Int64?
  private var texture: SafeResizableTexture!
  private var textureId: Int64 = -1
  private var currentSize: CGSize = CGSize.zero
  private var disposed: Bool = false

  // TorBox STRM: Picture in Picture (see setSoftware). Worker thread only, except [background].
  private var software = false
  private var hwdecBefore: (own: String, copy: String)?
  private var onFrame: ((CVPixelBuffer) -> Void)?
  private let background = Flag()

  init(
    handle: Int64,
    configuration: VideoOutputConfiguration,
    registry: FlutterTextureRegistry,
    textureUpdateCallback: @escaping TextureUpdateCallback
  ) {
    let handle = OpaquePointer(bitPattern: Int(handle))
    assert(handle != nil, "handle casting")

    self.handle = handle!
    width = configuration.width
    height = configuration.height
    enableHardwareAcceleration = configuration.enableHardwareAcceleration
    self.registry = registry
    self.textureUpdateCallback = textureUpdateCallback

    super.init()

    worker.enqueue {
      self._init()
    }
    #if os(iOS)
      watchBackground()
    #endif
  }

  deinit {
    #if os(iOS)
      NotificationCenter.default.removeObserver(self)
    #endif
    worker.cancel()

    disposed = true
    disposeTextureId()
  }

  public func setSize(width: Int64?, height: Int64?) {
    worker.enqueue {
      self.width = width
      self.height = height
    }
  }

  private func _init() {
    let enableHardwareAcceleration =
      VideoOutput.isSimulator ? false : enableHardwareAcceleration

    NSLog(
      "VideoOutput: enableHardwareAcceleration: \(enableHardwareAcceleration)"
    )

    if VideoOutput.isSimulator {
      NSLog(
        "VideoOutput: warning: hardware rendering is disabled in the iOS simulator, due to an incompatibility with OpenGL ES"
      )
    }

    texture = SafeResizableTexture(makeTexture())

    DispatchQueue.main.sync { [weak self]() in
      guard let that = self else {
        return
      }
      that.registerTextureId()
    }
  }

  private func makeTexture() -> ResizableTextureProtocol {
    // Use `weak self` to prevent memory leaks
    let update: () -> Void = { [weak self] in self?.updateCallback() }
    if enableHardwareAcceleration && !VideoOutput.isSimulator && !software {
      return TextureHW(handle: handle, updateCallback: update)
    }
    let texture = TextureSW(handle: handle, updateCallback: update)
    if software {
      texture.finishing = { [weak self] picture in
        guard let self else { return }
        SmallPicture.toSDR(picture, gamma: self.signal.gamma, primaries: self.signal.primaries)
      }
    }
    return texture
  }

  // Must be run on the main thread
  private func registerTextureId() {
    // Textures must be registered on the platform thread.
    textureId = registry.register(texture)
    // textureUpdateCallback must run on the main thread
    textureUpdateCallback(textureId, CGSize(width: 0, height: 0))
  }

  private func disposeTextureId() {
    let registry_ = self.registry
    let textureId_ = self.textureId
    textureId = -1
    DispatchQueue.main.async {
      // Textures must be unregistered on the platform thread
      registry_.unregisterTexture(textureId_)
    }
  }

  public func updateCallback() {
    worker.enqueue {
      self._updateCallback()
    }
  }

  private func _updateCallback() {
    // TorBox STRM: iOS ends an app that draws with the GPU from the background
    if background.on && !software {
      return
    }

    let size = videoSize

    if size.width == 0 || size.height == 0 {
      return
    }

    if currentSize != size {
      currentSize = size

      texture.resize(size)
      // TorBox STRM: async (was sync): the main thread waits for this one when the app leaves the screen
      DispatchQueue.main.async { [weak self] in
        guard let that = self else { return }
        // textureUpdateCallback must run on the main thread
        that.textureUpdateCallback(that.textureId, size)
      }
    }

    if disposed {
      return
    }

    texture.render(size)
    if let onFrame, let picture = texture.copyPixelBuffer()?.takeRetainedValue() {
      onFrame(picture)
    }
    if background.on {
      return
    }
    DispatchQueue.main.async { [weak self] in
      guard let that = self else { return }
      // Textures must be marked as available from the main thread
      that.registry.textureFrameAvailable(that.textureId)
    }
  }

  /// Colour signal of the picture being drawn (Picture in Picture).
  private var signal = MPVVideoOutParams.empty

    private var videoSize: CGSize {
        // Picture in Picture: a small picture in the film's own shape, whatever the player on the screen looks like
        if software {
            signal = MPVHelpers.getVideoOutParams(handle)
            return SmallPicture.size(signal)
        }

        // fixed size
        if width != nil && height != nil {
            return CGSize(
                width: Double(width!),
                height: Double(height!)
            )
        }
        
        let params = MPVHelpers.getVideoOutParams(handle)
        return CGSize(
            width: Double(width ?? (params.rotate == 0 || params.rotate == 180
                                    ? params.dw
                                    : params.dh)),
            height: Double(height ?? (params.rotate == 0 || params.rotate == 180
                                      ? params.dh
                                      : params.dw))
        )
  }
}

// MARK: - TorBox STRM: Picture in Picture

extension VideoOutput {
  /// Every picture drawn from now on, on the worker thread. nil: stop.
  func setOnFrame(_ callback: ((CVPixelBuffer) -> Void)?) {
    worker.enqueue { self.onFrame = callback }
  }

  /// Picture in Picture goes on while the app is in the background, where iOS does not let it use the GPU: mpv's
  /// OpenGL ES renderer makes way for its CPU renderer with a small picture, and comes back afterwards. Sound and
  /// position go on; the picture stands still for a moment (the decoder starts again at the current position).
  ///
  /// `false` only while the app is on the screen.
  func setSoftware(_ on: Bool) {
    worker.enqueue { self._setSoftware(on) }
  }

  private func _setSoftware(_ on: Bool) {
    if on == software || disposed || texture == nil {
      return
    }
    NSLog("VideoOutput: \(on ? "CPU, small picture" : "GPU, full picture")")
    // the choice ("auto"), not the track in use: the next episode chooses again
    let vid = mpvGet("options/vid")
    // media_kit: a film without sound is not at its end now (NativePlayer._betweenRenderers)
    mpvSet("user-data/torbox/changing-renderer", "yes")
    defer { mpvSet("user-data/torbox/changing-renderer", "no") }
    // closes mpv's video output first: taking the renderer away from a running one switches the video track off anyway,
    // at a moment of mpv's choosing
    mpvSet("vid", "no")
    if on {
      // decoded frames have to come back to memory
      let own = mpvGet("hwdec")
      if own != "no" && !own.contains("copy") {
        let copy = own.hasPrefix("auto") ? "auto-copy-safe" : "videotoolbox-copy"
        hwdecBefore = (own, copy)
        mpvSet("hwdec", copy)
      }
      // zimg clips HDR when it converts to SDR, swscale leaves the signal alone (SmallPicture.toSDR does the rest).
      // Not every libmpv has zimg, and then not this option either.
      mpvSet("sws-allow-zimg", "no")
      mpvSet("sws-scaler", "fast-bilinear")
    } else if let before = hwdecBefore {
      hwdecBefore = nil
      // the player may have chosen another decoder for a new file meanwhile
      if mpvGet("hwdec") == before.copy { mpvSet("hwdec", before.own) }
    }
    software = on
    texture.replace(makeTexture)
    currentSize = .zero
    if !vid.isEmpty && vid != "no" { mpvSet("vid", vid) }
  }

  private func mpvGet(_ name: String) -> String {
    guard let value = mpv_get_property_string(handle, name) else { return "" }
    defer { mpv_free(value) }
    return String(cString: value)
  }

  private func mpvSet(_ name: String, _ value: String) {
    let status = mpv_set_property_string(handle, name, value)
    if status < 0 {
      NSLog("VideoOutput: \(name)=\(value): \(String(cString: mpv_error_string(status)))")
    }
  }

  #if os(iOS)
    private func watchBackground() {
      let center = NotificationCenter.default
      center.addObserver(
        self, selector: #selector(leftScreen), name: UIApplication.didEnterBackgroundNotification, object: nil)
      center.addObserver(
        self, selector: #selector(backOnScreen), name: UIApplication.willEnterForegroundNotification, object: nil)
    }

    /// Returns only once the GPU has nothing left to do for the player (or after a second).
    @objc private func leftScreen() {
      background.on = true
      let done = DispatchSemaphore(value: 0)
      worker.enqueue {
        if !self.software { self.texture?.finish() }
        done.signal()
      }
      if done.wait(timeout: .now() + 1) == .timedOut {
        NSLog("VideoOutput: still busy while the app leaves the screen")
      }
    }

    @objc private func backOnScreen() {
      background.on = false
      // what was not drawn meanwhile
      updateCallback()
    }
  #endif
}

/// A Bool shared by threads.
final class Flag {
  private let lock = NSLock()
  private var value = false

  var on: Bool {
    get {
      lock.lock()
      defer { lock.unlock() }
      return value
    }
    set {
      lock.lock()
      defer { lock.unlock() }
      value = newValue
    }
  }
}
