import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:torbox_strm_player/player/hdr/dovi_config.dart';
import 'package:torbox_strm_player/player/hdr/dovi_probe.dart';

// ---- tiny builders for MP4 boxes and EBML elements ----

Uint8List box(String type, List<int> payload) {
  final size = 8 + payload.length;
  return Uint8List.fromList([
    (size >> 24) & 255, (size >> 16) & 255, (size >> 8) & 255, size & 255, //
    ...type.codeUnits,
    ...payload,
  ]);
}

Uint8List cat(List<List<int>> parts) =>
    Uint8List.fromList([for (final p in parts) ...p]);

Uint8List mp4({
  required DoviConfig? dovi,
  bool moovAtEnd = false,
  String entry = 'hvc1',
  int mdatSize = 4000,
}) {
  final visualFixed = List<int>.filled(78, 0);
  final entryBox = box(entry, [
    ...visualFixed,
    if (dovi != null) ...box('dvcC', dovi.toRecord()),
    ...box('hvcC', [1, 2, 3]),
  ]);
  final stsd = box('stsd', [0, 0, 0, 0, 0, 0, 0, 1, ...entryBox]);
  final moov = box(
    'moov',
    box('trak', box('mdia', box('minf', box('stbl', stsd)))),
  );
  final ftyp = box('ftyp', 'isom\x00\x00\x02\x00isomiso2'.codeUnits);
  final mdat = box('mdat', List<int>.filled(mdatSize, 7));
  return cat(moovAtEnd ? [ftyp, mdat, moov] : [ftyp, moov, mdat]);
}

List<int> vint(int v) {
  if (v < 127) return [0x80 | v];
  if (v < 16383) return [0x40 | (v >> 8), v & 255];
  return [0x20 | (v >> 16), (v >> 8) & 255, v & 255];
}

Uint8List el(List<int> id, List<int> payload) =>
    Uint8List.fromList([...id, ...vint(payload.length), ...payload]);

Uint8List mkv({
  DoviConfig? dovi,
  int type = 0x64766343,
  bool unknownSegment = true,
}) {
  final mapping = dovi == null
      ? <int>[]
      : el(
          [0x41, 0xE4],
          [
            ...el(
              [0x41, 0xE7],
              [
                (type >> 24) & 255,
                (type >> 16) & 255,
                (type >> 8) & 255,
                type & 255,
              ],
            ),
            ...el([0x41, 0xED], dovi.toRecord()),
          ],
        );
  final video = el(
    [0xAE],
    [
      ...el([0xD7], [1]),
      ...el([0x83], [1]),
      ...el([0x23, 0xE3, 0x83], [0x02, 0x7C, 0x6A, 0x5D]), // 41,708,125 ns
      ...el([0x86], 'V_MPEGH/ISO/HEVC'.codeUnits),
      ...mapping,
    ],
  );
  final tracks = el([0x16, 0x54, 0xAE, 0x6B], video);
  final seekHead = el([0x11, 0x4D, 0x9B, 0x74], List<int>.filled(60, 0xEC));
  final segPayload = [
    ...seekHead,
    ...el([0x15, 0x49, 0xA9, 0x66], List<int>.filled(40, 0)),
    ...tracks,
    ...el([0x1F, 0x43, 0xB6, 0x75], List<int>.filled(100, 1)),
  ];
  final ebml = el(
    [0x1A, 0x45, 0xDF, 0xA3],
    [
      ...el([0x42, 0x82], 'matroska'.codeUnits),
    ],
  );
  final segment = unknownSegment
      ? Uint8List.fromList([
          0x18,
          0x53,
          0x80,
          0x67,
          0x01,
          0xFF,
          0xFF,
          0xFF,
          0xFF,
          0xFF,
          0xFF,
          0xFF,
          ...segPayload,
        ])
      : el([0x18, 0x53, 0x80, 0x67], segPayload);
  return cat([ebml, segment]);
}

void main() {
  group('DoviConfig', () {
    test('record round trip, bit layout', () {
      const c = DoviConfig(
        profile: 8,
        level: 6,
        rpuPresent: true,
        elPresent: false,
        blPresent: true,
        blCompat: 1,
      );
      final r = DoviConfig.fromRecord(c.toRecord())!;
      expect(
        (
          r.profile,
          r.level,
          r.rpuPresent,
          r.elPresent,
          r.blPresent,
          r.blCompat,
        ),
        (8, 6, true, false, true, 1),
      );
      expect(r.label, 'Dolby Vision P8.1');
      // dvcC bytes of a real profile 5 level 9 file: 01 00 0A 4D(=level 9, rpu, bl) 00
      final p5 = DoviConfig.fromRecord([1, 0, 0x0A, 0x4D, 0x00, 0, 0, 0])!;
      expect(
        (
          p5.profile,
          p5.level,
          p5.rpuPresent,
          p5.elPresent,
          p5.blPresent,
          p5.blCompat,
        ),
        (5, 9, true, false, true, 0),
      );
    });
    test('level above 31 uses the low bit of the profile byte', () {
      const c = DoviConfig(profile: 7, level: 40, elPresent: true, blCompat: 6);
      final r = DoviConfig.fromRecord(c.toRecord())!;
      expect((r.profile, r.level, r.elPresent), (7, 40, true));
    });
    test('codecs string; compat id only implied for P5 / P7', () {
      final p7 = DoviConfig.fromCodecs('dvhe.07.06')!;
      expect(
        (p7.profile, p7.level, p7.blCompat, p7.effectiveBlCompat),
        (7, 6, null, 6),
      );
      expect(
        DoviConfig.fromCodecs('dvh1.05.09,mp4a.40.2')!.effectiveBlCompat,
        0,
      );
      expect(
        DoviConfig.fromCodecs('dvh1.08.06')!.effectiveBlCompat,
        isNull,
        reason: 'P8 may be 8.1, 8.2 or 8.4',
      );
      expect(DoviConfig.fromCodecs('hvc1.2.4.L150.B0'), isNull);
      expect(DoviConfig.fromCodecs(null), isNull);
    });
    test('rejects garbage', () {
      expect(DoviConfig.fromRecord([9, 9, 9, 9, 9]), isNull);
      expect(DoviConfig.fromRecord([1, 0, 0, 0, 0]), isNull);
      expect(DoviConfig.fromRecord([1, 0]), isNull);
    });
  });

  group('probe MP4', () {
    for (final entry in ['hvc1', 'dvh1', 'hev1', 'dvhe']) {
      test('moov first, $entry', () async {
        const d = DoviConfig(profile: 8, level: 6, blCompat: 1);
        final got = await probeDolbyVision(
          MemorySource(mp4(dovi: d, entry: entry)),
        );
        expect(got?.toString(), d.toString());
      });
    }
    test('profile 5 keeps its compat id 0', () async {
      const d = DoviConfig(profile: 5, level: 9, blCompat: 0);
      final got = await probeDolbyVision(MemorySource(mp4(dovi: d)));
      expect((got!.profile, got.blCompat), (5, 0));
    });
    test('moov at the end, far beyond the first MB (ranged reads)', () async {
      const d = DoviConfig(profile: 8, level: 5, blCompat: 4);
      final data = mp4(dovi: d, moovAtEnd: true, mdatSize: 3 << 20);
      final src = _CountingSource(data);
      final got = await probeDolbyVision(src);
      expect((got!.profile, got.blCompat), (8, 4));
      expect(
        src.bytesServed,
        lessThan(2 * (1 << 20) + 1024),
        reason: 'never downloads the 3 MB mdat twice',
      );
    });
    test('plain HEVC (no DV) and truncated files give null', () async {
      expect(await probeDolbyVision(MemorySource(mp4(dovi: null))), isNull);
      final full = mp4(
        dovi: const DoviConfig(profile: 8, level: 6, blCompat: 1),
      );
      expect(
        await probeDolbyVision(
          MemorySource(Uint8List.sublistView(full, 0, 60)),
        ),
        isNull,
      );
    });
  });

  group('probe Matroska', () {
    test('dvcC BlockAdditionMapping, unknown-size segment', () async {
      const d = DoviConfig(profile: 7, level: 6, elPresent: true, blCompat: 6);
      final got = await probeDolbyVision(MemorySource(mkv(dovi: d)));
      expect((got!.profile, got.elPresent, got.blCompat), (7, true, 6));
    });
    test('dvvC type and known-size segment', () async {
      const d = DoviConfig(profile: 8, level: 9, blCompat: 1);
      final got = await probeDolbyVision(
        MemorySource(mkv(dovi: d, type: 0x64767643, unknownSegment: false)),
      );
      expect((got!.profile, got.blCompat), (8, 1));
    });
    test('other BlockAddIDType is ignored; plain file is null', () async {
      const d = DoviConfig(profile: 8, level: 9, blCompat: 1);
      expect(
        await probeDolbyVision(MemorySource(mkv(dovi: d, type: 0x12345678))),
        isNull,
      );
      expect(await probeDolbyVision(MemorySource(mkv())), isNull);
    });
  });

  test('the frame rate of a Matroska file, only that of its picture', () async {
    final rates = <double>[];
    await probeDolbyVision(MemorySource(mkv()), onRate: rates.add);
    expect(rates.single, closeTo(23.976, 0.001));
  });

  test('unknown container and failing source give null', () async {
    expect(
      await probeDolbyVision(
        MemorySource(Uint8List.fromList(List.filled(64, 1))),
      ),
      isNull,
    );
    expect(await probeDolbyVision(_Failing()), isNull);
  });
}

class _CountingSource extends MemorySource {
  _CountingSource(super.bytes);
  int bytesServed = 0;
  @override
  Future<Uint8List?> read(int offset, int length) async {
    final r = await super.read(offset, length);
    bytesServed += r?.length ?? 0;
    return r;
  }
}

class _Failing implements RangeSource {
  @override
  Future<Uint8List?> read(int offset, int length) async => null;
}
