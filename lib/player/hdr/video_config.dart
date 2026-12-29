/// Size, bit depth and colour tags of an HEVC / H.264 track, read from the sequence parameter set in the container
/// header: what the decoder itself goes by. Known before the film is opened.
library;

import 'dart:math';
import 'dart:typed_data';

class VideoConfig {
  const VideoConfig({
    required this.width,
    required this.height,
    required this.bitDepth,
    this.primaries,
    this.transfer,
    this.matrix,
  });

  final int width, height, bitDepth;

  /// Code points of ITU-T H.273; null when the stream does not say ("unspecified" included).
  final int? primaries, transfer, matrix;

  /// Whether Android turns the decoded picture into the right RGB by itself, so that it needs no copying through
  /// memory: SDR, and colours that are tagged or guessed right. Untagged pictures of 4K size are taken for BT.2020
  /// there (ColorUtils::setDefaultCodecColorAspectsIfNeeded), and HDR has to be tone-mapped from the original.
  bool get plainSdr {
    if (transfer == 16 || transfer == 18) return false;
    const sd = {5, 6};
    if (matrix != null) return (matrix == 1 || sd.contains(matrix)) && (primaries ?? 1) != 9;
    return primaries == null && bitDepth == 8 && width < 3840 && height < 3840 && width * height < 3840 * 1634;
  }

  @override
  String toString() => '$width×$height $bitDepth-bit màu ${primaries ?? '?'}/${transfer ?? '?'}/${matrix ?? '?'}';

  /// `hvcC` box / CodecPrivate of V_MPEGH/ISO/HEVC.
  static VideoConfig? fromHvcC(Uint8List b) => _guard(() {
    var at = 23;
    for (var arrays = b[22]; arrays > 0; arrays--) {
      final type = b[at] & 0x3F;
      final count = b[at + 1] << 8 | b[at + 2];
      at += 3;
      for (var i = 0; i < count; i++) {
        final length = b[at] << 8 | b[at + 1];
        at += 2;
        if (type == 33) return _hevc(_Bits(Uint8List.sublistView(b, at + 2, at + length)));
        at += length;
      }
    }
    return null;
  });

  /// `avcC` box / CodecPrivate of V_MPEG4/ISO/AVC.
  static VideoConfig? fromAvcC(Uint8List b) => _guard(() {
    if (b[5] & 0x1F == 0) return null;
    final length = b[6] << 8 | b[7];
    return _avc(_Bits(Uint8List.sublistView(b, 9, 8 + length)));
  });

  static VideoConfig? _guard(VideoConfig? Function() read) {
    try {
      final v = read();
      return v == null || v.width <= 0 || v.height <= 0 || v.width > 16384 || v.height > 16384 ? null : v;
    } on Error {
      return null; // cut short or not what it says it is
    } on FormatException {
      return null;
    }
  }

  static VideoConfig _hevc(_Bits r) {
    r.skip(4);
    final sub = r.u(3);
    r.skip(1 + 88 + 8);
    final present = [for (var i = 0; i < sub; i++) (r.flag, r.flag)];
    if (sub > 0) r.skip(2 * (8 - sub));
    for (final (profile, level) in present) {
      r.skip((profile ? 88 : 0) + (level ? 8 : 0));
    }
    r.ue();
    final chroma = r.ue();
    if (chroma == 3) r.skip(1);
    final width = r.ue(), height = r.ue();
    if (r.flag) r.ues(4);
    final depth = r.ue() + 8;
    r.ue();
    final pocBits = r.ue() + 4;
    r.ues(3 * (r.flag ? sub + 1 : 1));
    r.ues(6);
    if (r.flag && r.flag) _hevcScalingLists(r);
    r.skip(2);
    if (r.flag) {
      r.skip(8);
      r.ues(2);
      r.skip(1);
    }
    final sets = r.ue();
    if (sets > 64) throw const FormatException('sps');
    final deltas = <int>[];
    for (var i = 0; i < sets; i++) {
      if (i > 0 && r.flag) {
        r.skip(1);
        r.ue();
        var n = 0;
        for (var j = 0; j <= deltas[i - 1]; j++) {
          if (r.flag || r.flag) n++;
        }
        deltas.add(n);
      } else {
        final n = r.ue() + r.ue();
        if (n > 32) throw const FormatException('sps');
        for (var j = 0; j < n; j++) {
          r.ue();
          r.skip(1);
        }
        deltas.add(n);
      }
    }
    if (r.flag) {
      for (var n = r.ue(); n > 0; n--) {
        r.skip(pocBits + 1);
      }
    }
    r.skip(2);
    return _withColours(r, width, height, depth);
  }

  static void _hevcScalingLists(_Bits r) {
    for (var size = 0; size < 4; size++) {
      for (var m = 0; m < 6; m += size == 3 ? 3 : 1) {
        if (!r.flag) {
          r.ue();
        } else {
          r.ues(min(64, 1 << (4 + (size << 1))) + (size > 1 ? 1 : 0));
        }
      }
    }
  }

  static VideoConfig _avc(_Bits r) {
    final profile = r.u(8);
    r.skip(16);
    r.ue();
    var depth = 8;
    if (const {100, 110, 122, 244, 44, 83, 86, 118, 128, 138, 139, 134, 135}.contains(profile)) {
      final chroma = r.ue();
      if (chroma == 3) r.skip(1);
      depth = r.ue() + 8;
      r.ue();
      r.skip(1);
      if (r.flag) {
        for (var i = 0; i < (chroma == 3 ? 12 : 8); i++) {
          if (!r.flag) continue;
          var last = 8, next = 8;
          for (var j = 0; j < (i < 6 ? 16 : 64) && next != 0; j++) {
            next = (last + r.se()) & 255;
            if (next != 0) last = next;
          }
        }
      }
    }
    r.ue();
    final poc = r.ue();
    if (poc == 0) r.ue();
    if (poc == 1) {
      r.skip(1);
      r.ues(2);
      r.ues(r.ue());
    }
    r.ue();
    r.skip(1);
    final width = (r.ue() + 1) * 16, map = (r.ue() + 1) * 16;
    final frames = r.flag;
    if (!frames) r.skip(1);
    r.skip(1);
    if (r.flag) r.ues(4);
    return _withColours(r, width, frames ? map : map * 2, depth);
  }

  /// The start of the VUI, the same in both.
  static VideoConfig _withColours(_Bits r, int width, int height, int depth) {
    int? primaries, transfer, matrix;
    if (r.flag) {
      if (r.flag && r.u(8) == 255) r.skip(32);
      if (r.flag) r.skip(1);
      if (r.flag) {
        r.skip(4);
        if (r.flag) {
          int? code() => switch (r.u(8)) {
            0 || 2 => null,
            final v => v,
          };
          primaries = code();
          transfer = code();
          matrix = code();
        }
      }
    }
    return VideoConfig(
      width: width,
      height: height,
      bitDepth: depth,
      primaries: primaries,
      transfer: transfer,
      matrix: matrix,
    );
  }
}

/// Bits of a NAL unit without its emulation prevention bytes. Reading past the end throws a [RangeError].
class _Bits {
  _Bits(Uint8List nal) {
    final out = BytesBuilder();
    var zeros = 0;
    for (final v in nal) {
      if (zeros >= 2 && v == 3) {
        zeros = 0;
        continue;
      }
      zeros = v == 0 ? zeros + 1 : 0;
      out.addByte(v);
    }
    _b = out.takeBytes();
  }

  late final Uint8List _b;
  int _at = 0;

  int u(int bits) {
    var v = 0;
    for (var i = 0; i < bits; i++, _at++) {
      v = v << 1 | (_b[_at >> 3] >> (7 - (_at & 7)) & 1);
    }
    return v;
  }

  bool get flag => u(1) == 1;
  void skip(int bits) => _at += bits;

  int ue() {
    var zeros = 0;
    while (!flag) {
      if (++zeros > 31) throw const FormatException('ue');
    }
    return (1 << zeros) - 1 + u(zeros);
  }

  int se() {
    final v = ue();
    return v.isOdd ? (v + 1) >> 1 : -(v >> 1);
  }

  void ues(int count) {
    for (var i = 0; i < count; i++) {
      ue();
    }
  }
}
