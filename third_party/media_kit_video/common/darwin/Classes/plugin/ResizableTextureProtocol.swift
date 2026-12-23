import CoreGraphics

#if canImport(Flutter)
  import Flutter
#elseif canImport(FlutterMacOS)
  import FlutterMacOS
#endif

public protocol ResizableTextureProtocol: NSObject, FlutterTexture {
  func resize(_ size: CGSize)
  func render(_ size: CGSize)

  /// TorBox STRM: gives mpv's render context back now, on the calling thread (mpv allows one per player). The object
  /// draws nothing afterwards; its last picture stays readable.
  func dispose()

  /// TorBox STRM: waits until the GPU is done with what [render] gave it.
  func finish()
}

extension ResizableTextureProtocol {
  public func dispose() {}
  public func finish() {}
}
