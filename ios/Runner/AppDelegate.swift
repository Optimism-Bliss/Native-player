import AVFoundation
import BackgroundTasks
import Flutter
import MediaPlayer
import UIKit
import UserNotifications
import WebKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    EpisodeNews.prepare()
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "TorBoxStrmLinks") {
      AppLinks.attach(messenger: registrar.messenger())
      ScreenHdr.attach(messenger: registrar.messenger())
      SoundFocus.attach(messenger: registrar.messenger())
      NowPlaying.attach(messenger: registrar.messenger())
      EpisodeNews.attach(messenger: registrar.messenger())
      PageStart.attach(messenger: registrar.messenger())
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

/// The first load of the server's page (lib/screens/embedded_page.dart): whether the server knows this device as the app
/// already, by the cookie it gave it. Then the page is opened directly, without the detour through `/app`.
enum PageStart {
  static func attach(messenger: FlutterBinaryMessenger) {
    FlutterMethodChannel(name: "torboxstrm/page", binaryMessenger: messenger).setMethodCallHandler { call, result in
      guard call.method == "use" else { return result(FlutterMethodNotImplemented) }
      let host = ((call.arguments as? [String: Any])?["url"] as? String).flatMap { URL(string: $0)?.host?.lowercased() }
      var answered = false
      let answer = { (known: Bool) in
        if !answered { result(known) }
        answered = true
      }
      WKWebsiteDataStore.default().httpCookieStore.getAllCookies { cookies in
        answer(cookies.contains { $0.name == "tbs_app" && $0.value == "1" && $0.domain.lowercased() == host })
      }
      // the page does not wait for it
      DispatchQueue.main.asyncAfter(deadline: .now() + 1) { answer(false) }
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

/// "Báo tập mới": asks the server for new episodes of the shows being followed, also while the app is closed, and shows
/// a notification for each show. iOS decides how often (from several times a day to hardly ever for an app rarely
/// opened), so it is asked at the start of the app too. Same as EpisodeNews.kt; where to ask comes from
/// lib/news/episode_news.dart.
enum EpisodeNews {
  private static let task = "torboxstrm.episodes"
  private static let hours: TimeInterval = 3 * 3600
  private static let tapped = Tapped()
  /// iOS gives an app in the background half a minute: a slow picture must not cost the notification.
  private static let pictures: URLSession = {
    let c = URLSessionConfiguration.ephemeral
    c.timeoutIntervalForResource = 5
    return URLSession(configuration: c)
  }()
  private static var store: UserDefaults { .standard }

  private enum Key {
    static let url = "episodeNews.url"
    static let token = "episodeNews.token"
    static let since = "episodeNews.since"
    static let refused = "episodeNews.refused"
    static let told = "episodeNews.told"
    static let asked = "episodeNews.asked"
    static let all = [url, token, since, refused, told, asked]
  }

  /// Before the app has finished launching: iOS may have started it for this alone.
  static func prepare() {
    UNUserNotificationCenter.current().delegate = tapped
    BGTaskScheduler.shared.register(forTaskWithIdentifier: task, using: .main) { work in
      plan()
      let asking = Task {
        let done = await check()
        work.setTaskCompleted(success: done)
      }
      work.expirationHandler = { asking.cancel() }
    }
  }

  static func attach(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "torboxstrm/news", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      switch call.method {
      case "start":
        let a = call.arguments as? [String: Any]
        if let url = a?["url"] as? String, let token = a?["token"] as? String { start(url: url, token: token) }
        result(nil)
      case "stop":
        stop()
        result(nil)
      case "forget":
        stop()
        Key.all.forEach(store.removeObject(forKey:))
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private static func start(url: String, token: String) {
    store.set(url, forKey: Key.url)
    store.set(token, forKey: Key.token)
    store.set(false, forKey: Key.refused)
    // nothing from before it was turned on
    if store.integer(forKey: Key.since) == 0 { store.set(Int(Date().timeIntervalSince1970), forKey: Key.since) }
    UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    plan()
    if Date().timeIntervalSince1970 - store.double(forKey: Key.asked) > hours { Task { _ = await check() } }
  }

  private static func stop() {
    BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: task)
    // turned on again later: nothing from the time in between
    store.removeObject(forKey: Key.since)
  }

  private static func plan() {
    guard store.integer(forKey: Key.since) != 0 else { return }
    let next = BGAppRefreshTaskRequest(identifier: task)
    next.earliestBeginDate = Date(timeIntervalSinceNow: hours)
    do { try BGTaskScheduler.shared.submit(next) } catch { NSLog("news: %@", "\(error)") }
  }

  /// False when it could not be asked.
  private static func check() async -> Bool {
    let since = store.integer(forKey: Key.since)
    guard since != 0, !store.bool(forKey: Key.refused), let token = store.string(forKey: Key.token),
      let url = store.string(forKey: Key.url), let ask = URL(string: "\(url)?since=\(since)")
    else { return true }
    store.set(Date().timeIntervalSince1970, forKey: Key.asked)
    var request = URLRequest(url: ask, timeoutInterval: 20)
    request.setValue(token, forHTTPHeaderField: "X-Watch-Token")
    guard let (data, response) = try? await URLSession.shared.data(for: request),
      let status = (response as? HTTPURLResponse)?.statusCode
    else { return false }
    // signed out elsewhere or not opened for a month: the page brings a new token
    if status == 401 { store.set(true, forKey: Key.refused) }
    guard status == 200, let answer = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let now = answer["now"] as? Int, let items = answer["items"] as? [[String: Any]]
    else { return status < 500 }
    // turned off, or somebody else signed in, while the server was thinking
    guard store.string(forKey: Key.token) == token, store.integer(forKey: Key.since) == since else { return true }
    store.set(now, forKey: Key.since)
    var told = store.dictionary(forKey: Key.told) as? [String: Int] ?? [:]
    for item in items {
      guard let show = item["show"] as? String, let title = item["title"] as? String,
        let first = item["first"] as? [Int], let last = item["last"] as? [Int], first.count == 2, last.count == 2
      else { continue }
      // files that moved come as new ones
      let number = last[0] * 100_000 + last[1]
      if told[show, default: 0] >= number { continue }
      told[show] = number
      await notify(
        show: show, title: title, text: text(first: first, last: last, count: item["count"] as? Int ?? 1),
        poster: item["poster"] as? String)
    }
    store.set(told, forKey: Key.told)
    return true
  }

  private static func text(first: [Int], last: [Int], count: Int) -> String {
    let season = last[0] > 1 ? "Mùa \(last[0]) tập " : "Tập "
    if count <= 1 { return "\(season)\(last[1]) đã có để xem" }
    if first[0] == last[0], last[1] - first[1] == count - 1 { return "\(season)\(first[1])–\(last[1]) đã có để xem" }
    return "\(count) tập mới, mới nhất: \(season.lowercased())\(last[1])"
  }

  private static func notify(show: String, title: String, text: String, poster: String?) async {
    let content = UNMutableNotificationContent()
    content.title = title
    content.body = text
    content.sound = .default
    content.userInfo = ["show": show]
    if let poster, let picture = await picture(poster) { content.attachments = [picture] }
    do {
      try await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: show, content: content, trigger: nil))
    } catch {
      NSLog("news: notify: %@", "\(error)")
    }
  }

  /// Posters from TMDB only: the others need a login.
  private static func picture(_ path: String) async -> UNNotificationAttachment? {
    guard path.range(of: #"^/[\w-]+\.(jpg|jpeg|png)$"#, options: .regularExpression) != nil,
      let url = URL(string: "https://image.tmdb.org/t/p/w342\(path)")
    else { return nil }
    do {
      let (data, response) = try await pictures.data(from: url)
      guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
      let file = FileManager.default.temporaryDirectory.appendingPathComponent("news-\(path.dropFirst())")
      try data.write(to: file)
      return try UNNotificationAttachment(identifier: "", url: file)
    } catch {
      NSLog("news: poster: %@", "\(error)")
      return nil
    }
  }

  private final class Tapped: NSObject, UNUserNotificationCenterDelegate {
    /// The app is on the screen: shown all the same.
    func userNotificationCenter(
      _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
      withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
      done([.banner, .list])
    }

    func userNotificationCenter(
      _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
      withCompletionHandler done: @escaping () -> Void
    ) {
      var link = URLComponents()
      link.scheme = "torboxstrm"
      link.host = "show"
      if let show = response.notification.request.content.userInfo["show"] as? String {
        link.queryItems = [URLQueryItem(name: "g", value: show)]
        if let url = link.url { AppLinks.deliver(url) }
      }
      done()
    }
  }
}
