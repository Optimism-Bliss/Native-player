// Test branch only: what does the small window of a simulator show? One case per launch (first argument):
//   movie   Apple's own player layer with an mp4
//   opaque  our kind of picture (CPU, BGRA) with alpha 255, host clock
//   clear   the same with alpha 0, as mpv leaves it
//   clock   opaque, with the layer's own timebase as the app uses it
//   nv12    opaque content as 4:2:0
import AVFoundation
import AVKit
import UIKit

let mode = CommandLine.arguments.dropFirst().first ?? "opaque"

final class Screen: UIViewController, AVPictureInPictureControllerDelegate, AVPictureInPictureSampleBufferPlaybackDelegate {
  var pip: AVPictureInPictureController!
  let layer = AVSampleBufferDisplayLayer()
  var player: AVPlayer?
  var movie: AVPlayerLayer?
  var clock: CMTimebase?
  var n = 0
  let queue = DispatchQueue(label: "draw")
  var timer: DispatchSourceTimer?

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .darkGray
    try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
    try? AVAudioSession.sharedInstance().setActive(true)
    if mode == "movie" {
      let p = AVPlayer(url: URL(fileURLWithPath: Bundle.main.path(forResource: "clip", ofType: "mp4")!))
      let l = AVPlayerLayer(player: p)
      view.layer.addSublayer(l)
      player = p
      movie = l
      pip = AVPictureInPictureController(playerLayer: l)
      p.play()
    } else {
      layer.videoGravity = .resizeAspect
      view.layer.addSublayer(layer)
      if mode == "clock" {
        CMTimebaseCreateWithSourceClock(
          allocator: kCFAllocatorDefault, sourceClock: CMClockGetHostTimeClock(), timebaseOut: &clock)
        layer.controlTimebase = clock
        CMTimebaseSetTime(clock!, time: CMTime(seconds: 100, preferredTimescale: 600))
        CMTimebaseSetRate(clock!, rate: 1)
      }
      pip = AVPictureInPictureController(contentSource: .init(sampleBufferDisplayLayer: layer, playbackDelegate: self))
      let t = DispatchSource.makeTimerSource(queue: queue)
      t.schedule(deadline: .now(), repeating: 0.1)
      t.setEventHandler { [weak self] in self?.draw() }
      t.resume()
      timer = t
    }
    pip.delegate = self
    pip.canStartPictureInPictureAutomaticallyFromInline = true
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    let f = view.bounds.insetBy(dx: 40, dy: 200)
    layer.frame = f
    movie?.frame = f
  }

  func draw() {
    let w = 640, h = 360
    var made: CVPixelBuffer?
    let nv12 = mode == "nv12"
    CVPixelBufferCreate(
      nil, w, h, nv12 ? kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange : kCVPixelFormatType_32BGRA,
      [kCVPixelBufferMetalCompatibilityKey: true, kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]] as CFDictionary, &made)
    guard let b = made else { return }
    n += 1
    CVPixelBufferLockBaseAddress(b, [])
    if nv12 {
      let y = CVPixelBufferGetBaseAddressOfPlane(b, 0)!, ys = CVPixelBufferGetBytesPerRowOfPlane(b, 0)
      let c = CVPixelBufferGetBaseAddressOfPlane(b, 1)!, cs = CVPixelBufferGetBytesPerRowOfPlane(b, 1)
      for r in 0..<h { memset(y + r * ys, Int32(60 + (r + n * 8) % 160), w) }
      for r in 0..<h / 2 { memset(c + r * cs, 90, w) }
    } else {
      let p = CVPixelBufferGetBaseAddress(b)!.assumingMemoryBound(to: UInt8.self), s = CVPixelBufferGetBytesPerRow(b)
      let bars: [(UInt8, UInt8, UInt8)] = [(0, 0, 255), (0, 200, 0), (0, 230, 255), (255, 0, 0), (255, 0, 255), (255, 230, 0)]
      for r in 0..<h {
        for x in 0..<w {
          let c = bars[((x + n * 8) * 6 / w) % 6], i = r * s + x * 4
          p[i] = c.0; p[i + 1] = c.1; p[i + 2] = c.2; p[i + 3] = mode == "clear" ? 0 : 255
        }
      }
    }
    CVPixelBufferUnlockBaseAddress(b, [])
    var f: CMVideoFormatDescription?
    CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: b, formatDescriptionOut: &f)
    var timing = CMSampleTimingInfo(
      duration: .invalid, presentationTimeStamp: clock.map { CMTimebaseGetTime($0) } ?? CMClockGetTime(CMClockGetHostTimeClock()),
      decodeTimeStamp: .invalid)
    var sample: CMSampleBuffer?
    CMSampleBufferCreateReadyWithImageBuffer(
      allocator: nil, imageBuffer: b, formatDescription: f!, sampleTiming: &timing, sampleBufferOut: &sample)
    let list = CMSampleBufferGetSampleAttachmentsArray(sample!, createIfNecessary: true) as? [NSMutableDictionary]
    list?.first?[kCMSampleAttachmentKey_DisplayImmediately as NSString] = kCFBooleanTrue
    if layer.status == .failed || layer.requiresFlushToResumeDecoding { layer.flush() }
    layer.enqueue(sample!)
    if n % 20 == 1 {
      print("MINI \(mode) picture \(n) attachments=\(list?.count ?? -1) status=\(layer.status.rawValue) error=\(String(describing: layer.error))")
    }
  }

  func pictureInPictureControllerDidStartPictureInPicture(_ c: AVPictureInPictureController) { print("MINI \(mode) PIP OPEN") }
  func pictureInPictureController(_ c: AVPictureInPictureController, failedToStartPictureInPictureWithError e: Error) {
    print("MINI \(mode) PIP FAILED \(e)")
  }
  func pictureInPictureController(_ c: AVPictureInPictureController, setPlaying on: Bool) {}
  func pictureInPictureControllerTimeRangeForPlayback(_ c: AVPictureInPictureController) -> CMTimeRange {
    CMTimeRange(start: .zero, duration: CMTime(seconds: 7200, preferredTimescale: 600))
  }
  func pictureInPictureControllerIsPlaybackPaused(_ c: AVPictureInPictureController) -> Bool { false }
  func pictureInPictureController(_ c: AVPictureInPictureController, didTransitionToRenderSize s: CMVideoDimensions) {
    print("MINI \(mode) window \(s.width)x\(s.height)")
  }
  func pictureInPictureController(
    _ c: AVPictureInPictureController, skipByInterval i: CMTime, completion done: @escaping () -> Void
  ) { done() }
}

final class App: UIResponder, UIApplicationDelegate {
  var window: UIWindow?
  func application(_ a: UIApplication, didFinishLaunchingWithOptions o: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
    setvbuf(stdout, nil, _IONBF, 0)
    let w = UIWindow(frame: UIScreen.main.bounds)
    w.rootViewController = Screen()
    w.makeKeyAndVisible()
    window = w
    return true
  }
}

UIApplicationMain(CommandLine.argc, CommandLine.unsafeArgv, nil, NSStringFromClass(App.self))
