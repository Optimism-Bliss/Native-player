#if SWIFT_PACKAGE
  import Mpv
#endif

public class MPVVideoOutParams {
  public let dw: Int64
  public let dh: Int64
  public let rotate: Int64
  /// TorBox STRM: mpv's names ("pq", "bt.2020"…), empty when unknown.
  public let gamma: String
  public let primaries: String

  init(
    dw: Int64,
    dh: Int64,
    rotate: Int64,
    gamma: String = "",
    primaries: String = ""
  ) {
    self.dw = dw
    self.dh = dh
    self.rotate = rotate
    self.gamma = gamma
    self.primaries = primaries
  }

  public static let empty = MPVVideoOutParams(
    dw: 0,
    dh: 0,
    rotate: 0
  )

  public static func fromMPVNodeList(
    _ map: mpv_node_list
  ) -> MPVVideoOutParams {
    var dw: Int64 = 0
    var dh: Int64 = 0
    var rotate: Int64 = 0
    var gamma = ""
    var primaries = ""

    var kptr = map.keys!
    var vptr = map.values!
    for _ in 0 ..< map.num {
      let key = String(cString: kptr.pointee!)
      let value: mpv_node = vptr.pointee

      kptr = kptr.successor()
      vptr = vptr.successor()

      if value.format == MPV_FORMAT_INT64 {
        if key == "dw" {
          dw = value.u.int64
        } else if key == "dh" {
          dh = value.u.int64
        } else if key == "rotate" {
          rotate = value.u.int64
        }
      } else if value.format == MPV_FORMAT_STRING, let text = value.u.string {
        if key == "gamma" {
          gamma = String(cString: text)
        } else if key == "primaries" {
          primaries = String(cString: text)
        }
      }
    }

    return MPVVideoOutParams(
      dw: dw,
      dh: dh,
      rotate: rotate,
      gamma: gamma,
      primaries: primaries
    )
  }
}
