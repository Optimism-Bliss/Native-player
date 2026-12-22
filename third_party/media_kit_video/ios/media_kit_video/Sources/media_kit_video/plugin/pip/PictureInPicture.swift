import AVFoundation
import AVKit
import CoreMedia
import Flutter
import UIKit

/// TorBox STRM: Picture in Picture on iPhone / iPad (iOS 15+). iOS draws the small window itself from an
/// AVSampleBufferDisplayLayer; every picture mpv draws goes there too (VideoOutput.setOnFrame). While the window is
/// up mpv draws with the CPU (VideoOutput.setSoftware), because the app is in the background then.
///
/// Dart side: lib/player/pip.dart, same channel as Android's MainActivity.kt. The way pictures reach the layer
/// follows media-kit's pull request #1410, the switch to CPU drawing #1462 (both MIT).
@available(iOS 15.0, *)
final class PictureInPicture: NSObject {
  private let channel: FlutterMethodChannel
  private let outputs: VideoOutputManager

  /// Made when the first film plays, given up when the player closes.
  private var session: Session?
  /// Player whose output still draws small CPU pictures; the GPU may only come back on the screen.
  private var small: Int64?

  init(messenger: FlutterBinaryMessenger, outputs: VideoOutputManager) {
    channel = FlutterMethodChannel(name: "torboxstrm/pip", binaryMessenger: messenger)
    self.outputs = outputs
    super.init()
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else { return result(nil) }
      self.handle(call, result)
    }
    NotificationCenter.default.addObserver(
      self, selector: #selector(active), name: UIApplication.didBecomeActiveNotification, object: nil)
  }

  private func handle(_ call: FlutterMethodCall, _ result: FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "supported":
      result(AVPictureInPictureController.isPictureInPictureSupported())
    case "arm":
      result(arm((args["handle"] as? NSNumber)?.int64Value ?? 0, on: args["on"] as? Bool ?? false))
    case "state":
      session?.update(
        playing: args["playing"] as? Bool ?? false,
        position: (args["position"] as? NSNumber)?.doubleValue ?? 0,
        duration: (args["duration"] as? NSNumber)?.doubleValue ?? 0,
        rate: (args["rate"] as? NSNumber)?.doubleValue ?? 1)
      result(nil)
    case "enter":
      result(session?.enter() ?? false)
    case "release":
      drop()
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  /// [on]: leaving the app now shrinks the film into the small window.
  private func arm(_ handle: Int64, on: Bool) -> Bool {
    if session?.handle != handle {
      guard on, let output = outputs.output(handle) else { return false }
      drop()
      guard let made = Session(handle: handle, owner: self) else { return false }
      session = made
      output.setOnFrame { [feed = made.feed] in feed.show($0) }
    }
    session?.arm(on)
    return on
  }

  private func drop() {
    guard let old = session else { return }
    session = nil
    outputs.output(old.handle)?.setOnFrame(nil)
    old.close()
    gpuBack()
  }

  @objc private func active() {
    // the app itself was opened again while the small window was up: the film goes back into it
    if session?.stopIfShown() != true { gpuBack() }
  }

  // MARK: from the session

  fileprivate func willStart(_ s: Session) {
    small = s.handle
    outputs.output(s.handle)?.setSoftware(true)
    channel.invokeMethod("pip", arguments: ["on": true, "dismissed": false])
  }

  /// [dismissed]: closed with ✕ (or never opened) while the app is in the background: nobody watches any more.
  fileprivate func ended(dismissed: Bool) {
    channel.invokeMethod("pip", arguments: ["on": false, "dismissed": dismissed])
    gpuBack()
  }

  fileprivate func setPlaying(_ on: Bool) { channel.invokeMethod("play", arguments: ["on": on]) }

  fileprivate func skip(_ seconds: Double) { channel.invokeMethod("skip", arguments: ["seconds": seconds]) }

  private func gpuBack() {
    guard let handle = small, session?.shown != true, UIApplication.shared.applicationState != .background else {
      return
    }
    small = nil
    outputs.output(handle)?.setSoftware(false)
  }
}

/// Pictures from mpv's drawing thread into the layer.
@available(iOS 15.0, *)
private final class Feed {
  let layer: AVSampleBufferDisplayLayer
  let clock: CMTimebase
  /// The small window is up: every picture. Otherwise the layer is hidden behind the app and only needs a recent
  /// one for the moment the window opens.
  let live = Flag()
  private var last = 0.0

  init(layer: AVSampleBufferDisplayLayer, clock: CMTimebase) {
    self.layer = layer
    self.clock = clock
  }

  func show(_ picture: CVPixelBuffer) {
    let now = CACurrentMediaTime()
    if !live.on && now - last < 0.5 { return }
    last = now
    if layer.status == .failed || layer.requiresFlushToResumeDecoding { layer.flush() }

    var described: CMVideoFormatDescription?
    CMVideoFormatDescriptionCreateForImageBuffer(
      allocator: kCFAllocatorDefault, imageBuffer: picture, formatDescriptionOut: &described)
    guard let format = described else { return }
    var timing = CMSampleTimingInfo(
      duration: .invalid, presentationTimeStamp: CMTimebaseGetTime(clock), decodeTimeStamp: .invalid)
    var made: CMSampleBuffer?
    CMSampleBufferCreateReadyWithImageBuffer(
      allocator: kCFAllocatorDefault, imageBuffer: picture, formatDescription: format, sampleTiming: &timing,
      sampleBufferOut: &made)
    guard let sample = made else { return }
    // mpv has already waited for the picture's time
    if let all = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as? [NSMutableDictionary],
      let first = all.first
    {
      first[kCMSampleAttachmentKey_DisplayImmediately as NSString] = kCFBooleanTrue
    }
    layer.enqueue(sample)
  }
}

/// One player's small window.
@available(iOS 15.0, *)
private final class Session: NSObject {
  let handle: Int64
  let feed: Feed
  private weak var owner: PictureInPicture?
  private let view: UIView
  private var controller: AVPictureInPictureController!

  private var playing = true
  private var duration = 0.0
  private var restoring = false
  /// From the moment iOS says the window opens until it is gone.
  private(set) var shown = false

  init?(handle: Int64, owner: PictureInPicture) {
    let windows = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.windows }.joined()
    var made: CMTimebase?
    CMTimebaseCreateWithSourceClock(
      allocator: kCFAllocatorDefault, sourceClock: CMClockGetHostTimeClock(), timebaseOut: &made)
    guard let window = windows.first(where: { $0.isKeyWindow }) ?? windows.first, let clock = made else { return nil }
    self.handle = handle
    self.owner = owner

    // iOS opens the window by itself only for a layer that is in the app's window: behind Flutter's view, which covers it
    view = UIView(frame: window.bounds)
    view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    view.isUserInteractionEnabled = false
    let layer = AVSampleBufferDisplayLayer()
    layer.videoGravity = .resizeAspect
    layer.frame = view.bounds
    layer.controlTimebase = clock
    view.layer.addSublayer(layer)
    window.insertSubview(view, at: 0)
    feed = Feed(layer: layer, clock: clock)
    super.init()

    // the small window needs an app that plays films; mpv asks for the same when it opens the sound
    let audio = AVAudioSession.sharedInstance()
    do {
      if audio.category != .playback { try audio.setCategory(.playback, mode: .moviePlayback) }
      try audio.setActive(true)
    } catch {
      NSLog("PictureInPicture: audio session: \(error)")
    }
    controller = AVPictureInPictureController(
      contentSource: .init(sampleBufferDisplayLayer: layer, playbackDelegate: self))
    controller.delegate = self
  }

  func arm(_ on: Bool) {
    controller.canStartPictureInPictureAutomaticallyFromInline = on
  }

  func enter() -> Bool {
    guard controller.isPictureInPicturePossible else { return false }
    controller.startPictureInPicture()
    return true
  }

  func stopIfShown() -> Bool {
    guard controller.isPictureInPictureActive else { return false }
    controller.stopPictureInPicture()
    return true
  }

  func close() {
    arm(false)
    feed.live.on = false
    shown = false
    controller.delegate = nil
    if controller.isPictureInPictureActive { controller.stopPictureInPicture() }
    view.removeFromSuperview()
    feed.layer.flushAndRemoveImage()
  }

  /// What the window shows: play / pause button, progress, skip buttons.
  func update(playing: Bool, position: Double, duration: Double, rate: Double) {
    let jumped = abs(CMTimebaseGetTime(feed.clock).seconds - position) > 1
    if jumped { CMTimebaseSetTime(feed.clock, time: CMTime(seconds: position, preferredTimescale: 600)) }
    CMTimebaseSetRate(feed.clock, rate: playing ? rate : 0)
    let changed = jumped || playing != self.playing || duration != self.duration
    self.playing = playing
    self.duration = duration
    if changed { controller.invalidatePlaybackState() }
  }
}

@available(iOS 15.0, *)
extension Session: AVPictureInPictureControllerDelegate {
  func pictureInPictureControllerWillStartPictureInPicture(_ c: AVPictureInPictureController) {
    NSLog("PictureInPicture: opens")
    restoring = false
    shown = true
    feed.live.on = true
    owner?.willStart(self)
  }

  func pictureInPictureController(
    _ c: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error
  ) {
    NSLog("PictureInPicture: did not open: \(error)")
    ended()
  }

  func pictureInPictureController(
    _ c: AVPictureInPictureController,
    restoreUserInterfaceForPictureInPictureStopWithCompletionHandler done: @escaping (Bool) -> Void
  ) {
    // the player is still on the app's screen: nothing to build up again
    restoring = true
    done(true)
  }

  func pictureInPictureControllerDidStopPictureInPicture(_ c: AVPictureInPictureController) {
    NSLog("PictureInPicture: closed\(restoring ? ", back to the app" : "")")
    ended()
  }

  private func ended() {
    shown = false
    feed.live.on = false
    owner?.ended(dismissed: !restoring && UIApplication.shared.applicationState == .background)
  }
}

@available(iOS 15.0, *)
extension Session: AVPictureInPictureSampleBufferPlaybackDelegate {
  func pictureInPictureController(_ c: AVPictureInPictureController, setPlaying on: Bool) {
    owner?.setPlaying(on)
  }

  func pictureInPictureControllerTimeRangeForPlayback(_ c: AVPictureInPictureController) -> CMTimeRange {
    // unknown length: iOS shows it as live, without progress and skip buttons
    guard duration > 0 else { return CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity) }
    return CMTimeRange(start: .zero, duration: CMTime(seconds: duration, preferredTimescale: 600))
  }

  func pictureInPictureControllerIsPlaybackPaused(_ c: AVPictureInPictureController) -> Bool { !playing }

  func pictureInPictureController(
    _ c: AVPictureInPictureController, didTransitionToRenderSize newRenderSize: CMVideoDimensions
  ) {}

  func pictureInPictureController(
    _ c: AVPictureInPictureController, skipByInterval interval: CMTime, completion done: @escaping () -> Void
  ) {
    owner?.skip(interval.seconds)
    done()
  }
}
