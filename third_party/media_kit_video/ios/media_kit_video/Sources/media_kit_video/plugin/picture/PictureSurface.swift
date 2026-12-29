import AVFoundation
import UIKit

/// TorBox STRM: where mpv's `avfoundation` output (tool/ios_mpv/vo_avfoundation.m, protocol MpvPictureSurface) puts
/// the pictures VideoToolbox decoded. iOS composes them itself: on the screen, and in the Picture in Picture window
/// while the app is in the background. mpv calls the @objc methods from its own thread.
final class PictureSurface: NSObject {
  /// To be put into a view.
  let root = CALayer()
  /// What [picture] may cover: a cropped or zoomed film reaches over it.
  private let area = CALayer()
  let picture = AVSampleBufferDisplayLayer()
  private let subtitles = CALayer()
  /// Runs with the film; the small window reads its progress from it.
  let clock: CMTimebase

  private struct Place {
    var picture = CGRect.zero
    var area = CGRect.zero
    var degrees = 0
  }

  // Shared with mpv's thread, under [lock].
  private let lock = NSLock()
  private var width: Int32 = 0
  private var height: Int32 = 0
  private var small = false
  private var lost = false
  private var place = Place()
  private var text: (image: CGImage, at: CGRect)?
  private var applying = false

  /// Held during the call, so that mpv's output is not gone in the middle of it.
  private let wakeLock = NSLock()
  private var wake: (() -> Void)?

  private var scale: CGFloat = 1

  override init() {
    var made: CMTimebase?
    CMTimebaseCreateWithSourceClock(
      allocator: kCFAllocatorDefault, sourceClock: CMClockGetHostTimeClock(), timebaseOut: &made)
    clock = made!
    super.init()
    picture.controlTimebase = clock
    // mpv says exactly where the picture goes, stretched pictures included
    picture.videoGravity = .resize
    if #available(iOS 17.0, *) { picture.wantsExtendedDynamicRangeContent = true }
    area.masksToBounds = true
    area.addSublayer(picture)
    root.addSublayer(area)
    root.addSublayer(subtitles)
    if #available(iOS 14.0, *) {
      NotificationCenter.default.addObserver(
        self, selector: #selector(mayHaveLost),
        name: .AVSampleBufferDisplayLayerRequiresFlushToResumeDecodingDidChange, object: picture)
    }
  }

  // MARK: app side, main thread

  func resize(_ bounds: CGRect, scale: CGFloat, pixels: CGSize) {
    self.scale = scale
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    root.frame = bounds
    subtitles.contentsScale = scale
    CATransaction.commit()
    change {
      width = Int32(pixels.width)
      height = Int32(pixels.height)
    }
  }

  /// The small window shows nothing but the picture: from now on subtitles are drawn into it.
  func setSmall(_ on: Bool) {
    // the window has a shape of its own
    picture.videoGravity = on ? .resizeAspect : .resize
    change { small = on }
  }

  /// The picture has to be shown again (the app is back on the screen, or the system dropped it).
  func redraw() { change { lost = true } }

  @available(iOS 14.0, *)
  @objc private func mayHaveLost() {
    if picture.requiresFlushToResumeDecoding { redraw() }
  }

  private func change(_ make: () -> Void) {
    lock.lock()
    make()
    lock.unlock()
    wakeLock.lock()
    wake?()
    wakeLock.unlock()
  }

  /// Brings the layers up to date with what mpv asked for last.
  private func apply() {
    lock.lock()
    applying = false
    let place = place, text = text
    lock.unlock()
    let k = 1 / scale
    func points(_ r: CGRect) -> CGRect { r.applying(CGAffineTransform(scaleX: k, y: k)) }

    CATransaction.begin()
    CATransaction.setDisableActions(true)
    let visible = points(place.area), whole = points(place.picture)
    area.frame = visible
    let lying = place.degrees % 180 != 0
    picture.setAffineTransform(CGAffineTransform(rotationAngle: CGFloat(place.degrees) * .pi / 180))
    picture.bounds = CGRect(
      x: 0, y: 0, width: lying ? whole.height : whole.width, height: lying ? whole.width : whole.height)
    picture.position = CGPoint(x: whole.midX - visible.minX, y: whole.midY - visible.minY)
    subtitles.contents = text?.image
    subtitles.frame = text.map { points($0.at) } ?? .zero
    CATransaction.commit()
  }

  // MARK: MpvPictureSurface, any thread

  @objc func displayLayer() -> AVSampleBufferDisplayLayer { picture }

  @objc func timebase() -> CMTimebase { clock }

  @objc(pixelWidth:height:)
  func pixels(_ w: UnsafeMutablePointer<Int32>, _ h: UnsafeMutablePointer<Int32>) {
    lock.lock()
    w.pointee = width
    h.pointee = height
    lock.unlock()
  }

  @objc func burnsSubtitles() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return small
  }

  @objc func takeLost() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    let was = lost
    lost = false
    return was
  }

  @objc func setWake(_ wake: (() -> Void)?) {
    wakeLock.lock()
    self.wake = wake
    wakeLock.unlock()
  }

  @objc(placePicture:within:rotated:)
  func placePicture(_ picture: CGRect, within area: CGRect, rotated degrees: Int32) {
    ask { place = Place(picture: picture, area: area, degrees: Int(degrees)) }
  }

  @objc(showSubtitles:at:)
  func showSubtitles(_ image: CGImage?, at rect: CGRect) {
    ask { text = image.map { ($0, rect) } }
  }

  /// Never waits for the main thread, which may be waiting for mpv.
  private func ask(_ make: () -> Void) {
    lock.lock()
    make()
    let first = !applying
    applying = true
    lock.unlock()
    if first { DispatchQueue.main.async { self.apply() } }
  }
}
