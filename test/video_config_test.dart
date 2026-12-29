import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:torbox_strm_player/player/hdr/video_config.dart';

Uint8List hex(String s) =>
    Uint8List.fromList([for (var i = 0; i < s.length; i += 2) int.parse(s.substring(i, i + 2), radix: 16)]);

// Boxes written by ffmpeg with x264 / x265 (parameter sets only). The first byte count of the arrays is cut to VPS + SPS.
const avc4kUntagged = '0142c033ffe100196742c033da00f0010fb011000003000100000300300f1832a001000468ce0fc8';
const hevc4k709 =
    '01016000000090000000000096f000fcfdf8f800000f02200001001840010c01ffff01600000030090000003000003009695940921'
    '0001002f420101016000000300900000030000030096a001e020021c5965654a4c2f016a02020208000003000800000300c040';
const hevc4kPq =
    '01022000000090000000000096f000fcfdfafa00000f02200001001840010c01ffff02200000030090000003000003009695940921'
    '0001002e420101022000000300900000030000030096a001e020021c4d965654a4c2f016a122012080000003008000000c04';

VideoConfig make({int w = 1920, int h = 1080, int depth = 8, int? p, int? t, int? m}) =>
    VideoConfig(width: w, height: h, bitDepth: depth, primaries: p, transfer: t, matrix: m);

void main() {
  test('H.264 without colour tags', () {
    final v = VideoConfig.fromAvcC(hex(avc4kUntagged))!;
    expect((v.width, v.height, v.bitDepth), (3840, 2160, 8));
    expect((v.primaries, v.transfer, v.matrix), (null, null, null));
    expect(v.plainSdr, false, reason: 'Android takes it for BT.2020');
  });

  test('HEVC tagged BT.709', () {
    final v = VideoConfig.fromHvcC(hex(hevc4k709))!;
    expect((v.width, v.height, v.bitDepth), (3840, 2160, 8));
    expect((v.primaries, v.transfer, v.matrix), (1, 1, 1));
    expect(v.plainSdr, true);
  });

  test('HEVC tagged PQ', () {
    final v = VideoConfig.fromHvcC(hex(hevc4kPq))!;
    expect((v.width, v.height, v.bitDepth), (3840, 2160, 10));
    expect((v.primaries, v.transfer, v.matrix), (9, 16, 9));
    expect(v.plainSdr, false);
  });

  test('only films whose colours are certain skip the copy', () {
    expect(make().plainSdr, true);
    expect(make(m: 1).plainSdr, true);
    expect(make(m: 6).plainSdr, true);
    expect(make(depth: 10).plainSdr, false, reason: 'may be HDR that does not say so');
    expect(make(w: 3840, h: 1600).plainSdr, false);
    expect(make(w: 3840, h: 2160, m: 1).plainSdr, true);
    expect(make(p: 9).plainSdr, false);
    expect(make(p: 9, t: 18, m: 9).plainSdr, false);
    expect(make(t: 16, m: 1).plainSdr, false);
  });

  test('a header cut short or made of rubbish gives nothing and does not throw', () {
    final hevc = hex(hevc4k709), avc = hex(avc4kUntagged);
    for (var n = 0; n < 40; n++) {
      expect(VideoConfig.fromHvcC(Uint8List.sublistView(hevc, 0, n)), null);
    }
    for (var n = 0; n < 15; n++) {
      expect(VideoConfig.fromAvcC(Uint8List.sublistView(avc, 0, n)), null);
    }
    for (final fill in [0, 1, 0x55, 0xFF]) {
      final b = Uint8List(200)..fillRange(0, 200, fill);
      expect(() => VideoConfig.fromHvcC(b), returnsNormally);
      expect(() => VideoConfig.fromAvcC(b), returnsNormally);
    }
  });
}
