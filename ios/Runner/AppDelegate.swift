import AVFoundation
import Flutter
import MediaPlayer
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "TorBoxStrmLinks") {
      AppLinks.attach(messenger: registrar.messenger())
      ScreenHdr.attach(messenger: registrar.messenger())
      SoundFocus.attach(messenger: registrar.messenger())
      NowPlaying.attach(messenger: registrar.messenger())
    }
  }
}

/// `torboxstrm://…` links (QR codes: phone ↔ TV pairing, server code) for the Dart side.
/// Same channel and methods as the Android MainActivity (lib/util/links.dart).
enum AppLinks {
  private static var channel: FlutterMethodChannel?
  /// Links that arrived before Dart asked for them.
  private static var pending: [String] = []
  private static var dartReady = false

  static func attach(messenger: FlutterBinaryMessenger) {
    let ch = FlutterMethodChannel(name: "torboxstrm/intent", binaryMessenger: messenger)
    ch.setMethodCallHandler { call, result in
      switch call.method {
      case "initialLink":
        dartReady = true
        result(pending.isEmpty ? nil : pending.removeFirst())
        // more than one waiting: hand the rest over as live links
        let rest = pending
        pending.removeAll()
        for link in rest { ch.invokeMethod("link", arguments: link) }
      case "isTv":
        result(false)
      case "getVolume":
        result(DeviceLevels.volume)
      case "setVolume":
        if let v = (call.arguments as? [String: Any])?["value"] as? Double { DeviceLevels.setVolume(v) }
        result(nil)
      case "getBrightness":
        result(DeviceLevels.brightness)
      case "setBrightness":
        DeviceLevels.setBrightness((call.arguments as? [String: Any])?["value"] as? Double)
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    channel = ch
  }

  static func deliver(_ url: URL) {
    guard url.scheme?.lowercased() == "torboxstrm" else { return }
    let link = url.absoluteString
    if dartReady, let ch = channel {
      ch.invokeMethod("link", arguments: link)
    } else {
      pending.append(link)
    }
  }
}

/// System volume and screen brightness for the player's swipes (lib/util/device_controls.dart).
enum DeviceLevels {
  /// iOS only lets an app move the system volume through this control; on screen (far outside) it also keeps the
  /// system's own volume banner away while swiping.
  private static let volumeView = MPVolumeView(frame: CGRect(x: -4000, y: -4000, width: 100, height: 40))
  /// Brightness before the player changed it, put back when the player closes or the app leaves the screen.
  private static var before: CGFloat?
  private static var wanted: CGFloat?
  private static var watching = false

  static var volume: Double { Double(AVAudioSession.sharedInstance().outputVolume) }

  private static var slider: UISlider? {
    if volumeView.superview == nil {
      let windows = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.windows }.joined()
      (windows.first { $0.isKeyWindow } ?? windows.first)?.addSubview(volumeView)
    }
    return volumeView.subviews.compactMap { $0 as? UISlider }.first
  }

  static func setVolume(_ value: Double) {
    let ready = volumeView.superview != nil
    let slider = slider
    // a slider added this moment has not taken over the system's level yet and would ignore the new one
    DispatchQueue.main.asyncAfter(deadline: .now() + (ready ? 0 : 0.1)) {
      slider?.setValue(Float(min(max(value, 0), 1)), animated: false)
      slider?.sendActions(for: .valueChanged)
    }
  }

  static var brightness: Double { Double(UIScreen.main.brightness) }

  /// nil gives the brightness back to the system.
  static func setBrightness(_ value: Double?) {
    guard let value else {
      wanted = nil
      restore()
      return
    }
    if !watching {
      watching = true
      let center = NotificationCenter.default
      center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { _ in restore() }
      center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
        if let w = wanted { apply(w) }
      }
    }
    wanted = CGFloat(min(max(value, 0), 1))
    apply(wanted!)
  }

  private static func apply(_ value: CGFloat) {
    if before == nil { before = UIScreen.main.brightness }
    UIScreen.main.brightness = value
  }

  private static func restore() {
    if let b = before { UIScreen.main.brightness = b }
    before = nil
  }
}

/// What the screen can show, asked once by lib/player/hdr/hdr_service.dart (same answer format as HdrSupport.kt).
enum ScreenHdr {
  static func attach(messenger: FlutterBinaryMessenger) {
    FlutterMethodChannel(name: "torboxstrm/hdr", binaryMessenger: messenger).setMethodCallHandler { call, result in
      guard call.method == "caps" else { return result(FlutterMethodNotImplemented) }
      var headroom: CGFloat = 1
      if #available(iOS 16.0, *) { headroom = UIScreen.main.potentialEDRHeadroom }
      // Dolby Vision goes through mpv's renderer, never to a DV decoder: "dv" stays false
      result([
        "hdr10": headroom > 1, "hlg": headroom > 1, "hdr10plus": false, "dv": false, "dvProfiles": [Int](),
        "hevcHdr10": true,
      ])
    }
  }
}

/// A call, another app's sound and headphones pulled out while a film plays (lib/player/sound_focus.dart, same events
/// as SoundFocus.kt).
enum SoundFocus {
  private static var channel: FlutterMethodChannel?
  /// A film is playing, or paused by a call.
  private static var taken = false

  static func attach(messenger: FlutterBinaryMessenger) {
    let ch = FlutterMethodChannel(name: "torboxstrm/sound", binaryMessenger: messenger)
    ch.setMethodCallHandler { call, result in
      switch call.method {
      case "take":
        taken = true
        result(take())
      case "give":
        // the session stays active: a film paused in the small window has to go on from there
        taken = false
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    channel = ch
    let center = NotificationCenter.default
    center.addObserver(
      forName: AVAudioSession.interruptionNotification, object: nil, queue: .main, using: interrupted)
    center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main, using: routeChanged)
  }

  /// False: a call is going on.
  private static func take() -> Bool {
    let session = AVAudioSession.sharedInstance()
    do {
      if session.category != .playback { try session.setCategory(.playback, mode: .moviePlayback) }
      try session.setActive(true)
      return true
    } catch let error as NSError {
      NSLog("SoundFocus: \(error)")
      return error.code != AVAudioSession.ErrorCode.insufficientPriority.rawValue
        && error.code != AVAudioSession.ErrorCode.cannotInterruptOthers.rawValue
    }
  }

  private static func interrupted(_ n: Notification) {
    guard taken, let raw = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
      let type = AVAudioSession.InterruptionType(rawValue: raw)
    else { return }
    if type == .began {
      channel?.invokeMethod("interrupted", arguments: nil)
      return
    }
    let options = AVAudioSession.InterruptionOptions(
      rawValue: n.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
    if options.contains(.shouldResume) { channel?.invokeMethod("back", arguments: nil) }
  }

  private static func routeChanged(_ n: Notification) {
    guard taken, let raw = n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
      AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable
    else { return }
    channel?.invokeMethod("noisy", arguments: nil)
  }
}

/// The film on the lock screen, in Control Center and on the headphone buttons (lib/player/media_controls.dart, same
/// methods and events as MediaControls.kt).
enum NowPlaying {
  private static var channel: FlutterMethodChannel?
  private static var listening = false
  private static var poster: MPMediaItemArtwork?

  static func attach(messenger: FlutterBinaryMessenger) {
    let ch = FlutterMethodChannel(name: "torboxstrm/controls", binaryMessenger: messenger)
    ch.setMethodCallHandler { call, result in
      switch call.method {
      case "show":
        show(call.arguments as? [String: Any] ?? [:])
      case "poster":
        poster = (call.arguments as? FlutterStandardTypedData).flatMap { UIImage(data: $0.data) }.map { image in
          MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        }
        let center = MPNowPlayingInfoCenter.default()
        if var info = center.nowPlayingInfo {
          info[MPMediaItemPropertyArtwork] = poster
          center.nowPlayingInfo = info
        }
      case "hide":
        hide()
      default:
        return result(FlutterMethodNotImplemented)
      }
      result(nil)
    }
    channel = ch
  }

  private static func show(_ film: [String: Any]) {
    func number(_ name: String) -> Double { (film[name] as? NSNumber)?.doubleValue ?? 0 }
    func flag(_ name: String) -> Bool { film[name] as? Bool ?? false }
    if !listening {
      // nothing to show before the film has played
      guard flag("playing") else { return }
      listen()
    }
    let commands = MPRemoteCommandCenter.shared()
    commands.nextTrackCommand.isEnabled = flag("next")
    commands.previousTrackCommand.isEnabled = flag("previous")
    commands.skipBackwardCommand.preferredIntervals = [NSNumber(value: number("back"))]
    commands.skipForwardCommand.preferredIntervals = [NSNumber(value: number("forward"))]

    var info: [String: Any] = [
      MPMediaItemPropertyTitle: film["title"] as? String ?? "",
      MPMediaItemPropertyArtist: film["show"] as? String ?? "",
      MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue,
      MPNowPlayingInfoPropertyElapsedPlaybackTime: number("position") / 1000,
      MPNowPlayingInfoPropertyPlaybackRate: flag("playing") && !flag("buffering") ? number("rate") : 0,
      MPNowPlayingInfoPropertyDefaultPlaybackRate: 1,
    ]
    if number("duration") > 0 { info[MPMediaItemPropertyPlaybackDuration] = number("duration") / 1000 }
    if let poster { info[MPMediaItemPropertyArtwork] = poster }
    MPNowPlayingInfoCenter.default().nowPlayingInfo = info
  }

  private static func hide() {
    MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    guard listening else { return }
    listening = false
    for command in all() {
      command.removeTarget(nil)
      command.isEnabled = false
    }
  }

  private static func all() -> [MPRemoteCommand] {
    let c = MPRemoteCommandCenter.shared()
    return [
      c.playCommand, c.pauseCommand, c.togglePlayPauseCommand, c.nextTrackCommand, c.previousTrackCommand,
      c.skipBackwardCommand, c.skipForwardCommand, c.changePlaybackPositionCommand,
    ]
  }

  private static func listen() {
    listening = true
    let c = MPRemoteCommandCenter.shared()
    let events: [(MPRemoteCommand, String)] = [
      (c.playCommand, "play"), (c.pauseCommand, "pause"), (c.togglePlayPauseCommand, "toggle"),
      (c.nextTrackCommand, "next"), (c.previousTrackCommand, "previous"), (c.skipBackwardCommand, "back"),
      (c.skipForwardCommand, "forward"),
    ]
    for (command, event) in events {
      command.isEnabled = true
      command.addTarget { _ in
        channel?.invokeMethod(event, arguments: nil)
        return .success
      }
    }
    c.changePlaybackPositionCommand.isEnabled = true
    c.changePlaybackPositionCommand.addTarget { event in
      guard let e = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
      channel?.invokeMethod("seek", arguments: ["ms": Int(e.positionTime * 1000)])
      return .success
    }
  }
}
