import CoreGraphics
import CoreVideo
import Foundation

#if canImport(Flutter)
  import Flutter
#elseif canImport(FlutterMacOS)
  import FlutterMacOS
#endif

// This class avoids data race when called from a thread
public class SafeResizableTexture:
  NSObject,
  FlutterTexture,
  ResizableTextureProtocol
{
  private let lock = NSRecursiveLock()
  private let childLock = NSLock()
  private var _child: ResizableTextureProtocol

  init(_ child: ResizableTextureProtocol) {
    self._child = child
  }

  /// TorBox STRM: Flutter reads the picture from its own thread while [replace] may be changing what draws it.
  private(set) var child: ResizableTextureProtocol {
    get {
      childLock.lock()
      defer { childLock.unlock() }
      return _child
    }
    set {
      childLock.lock()
      defer { childLock.unlock() }
      _child = newValue
    }
  }

  /// TorBox STRM: another renderer behind the same Flutter texture. The old one lets go of mpv first: there can be
  /// only one render context per player.
  func replace(_ make: () -> ResizableTextureProtocol) {
    locked {
      child.dispose()
      child = make()
    }
  }

  public func resize(_ size: CGSize) {
    return locked {
      return child.resize(size)
    }
  }

  public func render(_ size: CGSize) {
    return locked {
      return child.render(size)
    }
  }

  public func dispose() {
    return locked {
      return child.dispose()
    }
  }

  public func finish() {
    return locked {
      return child.finish()
    }
  }

  public func copyPixelBuffer() -> Unmanaged<CVPixelBuffer>? {
    return child.copyPixelBuffer()
  }

  private func locked<T>(do block: () -> T) -> T {
    lock.lock()
    defer {
      lock.unlock()
    }

    return block()
  }
}
