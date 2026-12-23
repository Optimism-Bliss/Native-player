import Accelerate
import CoreGraphics
import CoreVideo
import Foundation

/// TorBox STRM: the picture for the Picture in Picture window, drawn by the CPU (VideoOutput.setSoftware).
enum SmallPicture {
  /// The window is at most about this many pixels across on a phone.
  static let longSide = 1280.0

  /// The film's shape, not larger than [longSide]; even numbers. Zero while there is no video.
  static func size(_ p: MPVVideoOutParams) -> CGSize {
    let turned = p.rotate == 90 || p.rotate == 270
    let w = Double(turned ? p.dh : p.dw)
    let h = Double(turned ? p.dw : p.dh)
    guard w > 0, h > 0 else { return .zero }
    let k = min(1, longSide / max(w, h))
    func even(_ v: Double) -> Double { max(2, (v * k / 2).rounded() * 2) }
    return CGSize(width: even(w), height: even(h))
  }

  /// mpv leaves 0 in the fourth byte of every pixel ("bgr0"), the pixel buffer calls that byte alpha: iOS' small window
  /// takes such a picture for a fully transparent one and stays black. The buffer must be locked for writing.
  static func makeOpaque(_ picture: CVPixelBuffer) {
    guard let base = CVPixelBufferGetBaseAddress(picture) else { return }
    let buffer = vImage_Buffer(
      data: base,
      height: vImagePixelCount(CVPixelBufferGetHeight(picture)),
      width: vImagePixelCount(CVPixelBufferGetWidth(picture)),
      rowBytes: CVPixelBufferGetBytesPerRow(picture))
    // mask 1: the last of the four bytes
    _ = withUnsafePointer(to: buffer) {
      vImageOverwriteChannelsWithScalar_ARGB8888(255, $0, $0, 1, vImage_Flags(kvImageNoFlags))
    }
  }

  /// mpv's CPU renderer does not tone-map: an HDR10 / Dolby Vision film comes out with its PQ signal in 8 bits, dark
  /// and grey when shown as it is. Brings it to SDR brightness with one table for the three colours, in place. The
  /// wide primaries are only named: the system converts them. HLG is made to be shown on SDR screens as it is.
  static func toSDR(_ picture: CVPixelBuffer, gamma: String, primaries: String) {
    if gamma == "pq" {
      CVPixelBufferLockBaseAddress(picture, [])
      defer { CVPixelBufferUnlockBaseAddress(picture, []) }
      if let base = CVPixelBufferGetBaseAddress(picture) {
        let buffer = vImage_Buffer(
          data: base,
          height: vImagePixelCount(CVPixelBufferGetHeight(picture)),
          width: vImagePixelCount(CVPixelBufferGetWidth(picture)),
          rowBytes: CVPixelBufferGetBytesPerRow(picture))
        // bytes are B, G, R, unused: the names of the parameters do not matter, their order does
        _ = withUnsafePointer(to: buffer) {
          vImageTableLookUp_ARGB8888($0, $0, pqToSDR, pqToSDR, pqToSDR, nil, vImage_Flags(kvImageNoFlags))
        }
      }
    }
    let wide = primaries == "bt.2020"
    let tags: [(CFString, CFString)] = [
      (kCVImageBufferColorPrimariesKey,
        wide ? kCVImageBufferColorPrimaries_ITU_R_2020 : kCVImageBufferColorPrimaries_ITU_R_709_2),
      (kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2),
    ]
    for (key, value) in tags { CVBufferSetAttachment(picture, key, value, .shouldPropagate) }
  }

  /// PQ code (0…255) → SDR code. Up to half of SDR white the brightness is kept, above it is rolled off so that
  /// highlights of 1000 nits and more still end below white.
  static let pqToSDR: [UInt8] = (0...255).map { code in
    let e = pow(Double(code) / 255, 1 / 78.84375)
    let nits = 10000 * pow(max(e - 0.8359375, 0) / (18.8515625 - 18.6875 * e), 1 / 0.1593017578125)
    let light = nits / 203
    let knee = 0.5
    let mapped = light <= knee ? light : knee + (1 - knee) * tanh((light - knee) / (1 - knee))
    return UInt8((pow(mapped, 1 / 2.2) * 255).rounded())
  }
}
