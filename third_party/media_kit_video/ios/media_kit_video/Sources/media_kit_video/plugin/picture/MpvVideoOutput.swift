import Flutter
import UIKit

/// TorBox STRM: mpv puts the picture on the screen itself, into layers of a platform view (wid = the layer). Used with
/// the newer libmpv (MpvNext.framework); the texture outputs in this plugin belong to media-kit's libmpv. Two ways:
/// - vo=avfoundation: decoded pictures go straight to iOS (PictureSurface.swift), also in Picture in Picture;
/// - vo=gpu-next, gpu-context=moltenvk: libplacebo draws into a CAMetalLayer.
/// This side only owns the layers: all mpv options are set from Dart (layer_video_controller.dart).
final class MpvMetalLayer: CAMetalLayer {
  /// MoltenVK sets 1×1 to force a presentation through; keeping it would leave the picture at that size.
  override var drawableSize: CGSize {
    get { super.drawableSize }
    set {
      if newValue.width > 1 && newValue.height > 1 { super.drawableSize = newValue }
    }
  }

  /// MoltenVK switches HDR on from mpv's thread; the screen only follows when it is set on the main thread.
  @available(iOS 16.0, *)
  override var wantsExtendedDynamicRangeContent: Bool {
    get { super.wantsExtendedDynamicRangeContent }
    set {
      if Thread.isMainThread {
        super.wantsExtendedDynamicRangeContent = newValue
      } else {
        // not sync: the main thread may be waiting for mpv's thread at this moment
        DispatchQueue.main.async { self.setExtendedRange(newValue) }
      }
    }
  }

  @available(iOS 16.0, *)
  private func setExtendedRange(_ on: Bool) { super.wantsExtendedDynamicRangeContent = on }
}

final class MpvLayerView: UIView {
  let metalLayer = MpvMetalLayer()
  let surface = PictureSurface()
  /// New size of the picture area in pixels, or the view is back on screen: mpv has to draw again.
  var onChange: ((CGSize) -> Void)?
  private var lastSize = CGSize.zero

  /// Which of the two is in use; the other one would show its last picture.
  var usesSurface = false {
    didSet {
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      metalLayer.isHidden = usesSurface
      surface.root.isHidden = !usesSurface
      CATransaction.commit()
    }
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .black
    isUserInteractionEnabled = false
    metalLayer.framebufferOnly = true
    metalLayer.backgroundColor = UIColor.black.cgColor
    layer.addSublayer(metalLayer)
    layer.addSublayer(surface.root)
    // a real size before the view is laid out: mpv may start its output first
    let screen = UIScreen.main
    metalLayer.contentsScale = screen.nativeScale
    metalLayer.drawableSize = screen.nativeBounds.size
    surface.resize(frame, scale: screen.nativeScale, pixels: screen.nativeBounds.size)
    NotificationCenter.default.addObserver(
      self, selector: #selector(foreground), name: UIApplication.didBecomeActiveNotification, object: nil)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

  @objc private func foreground() {
    surface.redraw()
    if window != nil { onChange?(metalLayer.drawableSize) }
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    guard bounds.width > 0, bounds.height > 0 else { return }
    let scale = (window?.screen ?? UIScreen.main).nativeScale
    let size = CGSize(width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    metalLayer.frame = bounds
    metalLayer.contentsScale = scale
    metalLayer.drawableSize = size
    CATransaction.commit()
    if size != lastSize {
      lastSize = size
      surface.resize(bounds, scale: scale, pixels: size)
      onChange?(size)
    }
  }
}

/// One view per mpv handle, created before mpv opens its output and shown by whichever platform view was made last.
final class LayerVideoOutputs: NSObject, FlutterPlatformViewFactory {
  static let viewType = "media_kit_video/layer"
  private let channel: FlutterMethodChannel
  private var views: [String: MpvLayerView] = [:]

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: LayerVideoOutputs.viewType, binaryMessenger: messenger)
    super.init()
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self, let handle = (call.arguments as? [String: Any])?["handle"] as? String else {
        return result(FlutterMethodNotImplemented)
      }
      switch call.method {
      case "create":
        result(self.create(handle))
      case "use":
        self.views[handle]?.usesSurface = (call.arguments as? [String: Any])?["vo"] as? String == "avfoundation"
        result(nil)
      case "small":  // probe only: subtitles drawn into the picture without the small window
        self.views[handle]?.surface.setSmall((call.arguments as? [String: Any])?["on"] as? Bool ?? false)
        result(nil)
      case "dispose":
        self.views.removeValue(forKey: handle)?.removeFromSuperview()
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  /// Where the pictures of this player go when iOS shows them itself; nil while mpv draws them.
  func surface(_ handle: Int64) -> PictureSurface? {
    guard let view = views[String(handle)], view.usesSurface else { return nil }
    return view.surface
  }

  private static func id(_ object: AnyObject) -> String {
    String(Int(bitPattern: Unmanaged.passUnretained(object).toOpaque()))
  }

  private func create(_ handle: String) -> [String: Any] {
    let view = views[handle] ?? MpvLayerView(frame: UIScreen.main.bounds)
    views[handle] = view
    view.onChange = { [weak self] size in
      self?.channel.invokeMethod(
        "changed", arguments: ["handle": handle, "width": size.width, "height": size.height])
    }
    var headroom = 1.0
    if #available(iOS 16.0, *) { headroom = Double(UIScreen.main.potentialEDRHeadroom) }
    return [
      "metal": Self.id(view.metalLayer),
      "surface": Self.id(view.surface),
      "headroom": headroom,
      "width": view.metalLayer.drawableSize.width,
      "height": view.metalLayer.drawableSize.height,
    ]
  }

  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol { FlutterStandardMessageCodec.sharedInstance() }

  func create(withFrame frame: CGRect, viewIdentifier viewId: Int64, arguments args: Any?) -> FlutterPlatformView {
    let handle = (args as? [String: Any])?["handle"] as? String ?? ""
    return LayerPlatformView(frame: frame, picture: views[handle])
  }
}

private final class LayerPlatformView: NSObject, FlutterPlatformView {
  private let container: UIView

  init(frame: CGRect, picture: MpvLayerView?) {
    container = UIView(frame: frame)
    container.backgroundColor = .black
    container.isUserInteractionEnabled = false
    super.init()
    guard let picture else { return }
    picture.frame = container.bounds
    picture.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    container.addSubview(picture)
    picture.setNeedsLayout()
  }

  func view() -> UIView { container }
}
