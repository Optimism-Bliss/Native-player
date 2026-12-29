import 'package:flutter_test/flutter_test.dart';
import 'package:torbox_strm_player/player/hdr/dovi_config.dart';
import 'package:torbox_strm_player/player/hdr/hdr_pipeline.dart';
import 'package:torbox_strm_player/player/hdr/hdr_session.dart';

const sdrTv = DeviceHdrCaps();
const hdr10Tv = DeviceHdrCaps(displayHdr10: true, displayHlg: true);
const dvTv = DeviceHdrCaps(
  displayHdr10: true,
  displayHlg: true,
  displayDolbyVision: true,
  dvDecoderProfiles: {5, 8},
);
const p5 = DoviConfig(profile: 5, level: 9, blCompat: 0);
const p7 = DoviConfig(profile: 7, level: 6, elPresent: true, blCompat: 6);
const p81 = DoviConfig(profile: 8, level: 6, blCompat: 1);
const p82 = DoviConfig(profile: 8, level: 6, blCompat: 2);
const p84 = DoviConfig(profile: 8, level: 6, blCompat: 4);
const pq = VideoSignal(
  transfer: Transfer.pq,
  primaries: 'bt.2020',
  bitDepth: 10,
);

HdrPlan plan(
  PlayerEngine e,
  DeviceHdrCaps d, {
  DoviConfig? dovi,
  VideoSignal? s,
  bool zero = false,
}) => planHdr(engine: e, device: d, dovi: dovi, signal: s, zeroCopy: zero);

void main() {
  group('SDR and HDR10 (no Dolby Vision)', () {
    test('SDR is the standard pipeline on every engine', () {
      for (final e in PlayerEngine.values) {
        final p = plan(
          e,
          hdr10Tv,
          s: const VideoSignal(transfer: Transfer.sdr, primaries: 'bt.709'),
        );
        expect(p.pipeline, Pipeline.standard);
        expect(p.forceCopyDecode, isFalse);
      }
      expect(
        plan(PlayerEngine.media3, sdrTv).pipeline,
        Pipeline.standard,
        reason: 'nothing known yet',
      );
    });
    test('HDR10 + HDR display on Media3 = native, untouched', () {
      final p = plan(PlayerEngine.media3, hdr10Tv, s: pq);
      expect(p.pipeline, Pipeline.nativeHdr);
      expect(p.output, contains('HDR10 trực tiếp'));
    });
    test(
      'HDR10 + SDR display on Media3 = one tone-mapping step (platform)',
      () {
        expect(
          plan(PlayerEngine.media3, sdrTv, s: pq).pipeline,
          Pipeline.toneMapToSdr,
        );
      },
    );
    test('HDR10 on mpv always goes through mpv tone mapping, and zero-copy is switched to copy', () {
      final zero = plan(PlayerEngine.mpv, hdr10Tv, s: pq, zero: true);
      expect(
        zero.pipeline,
        Pipeline.toneMapToSdr,
        reason: 'libmpv has no HDR output on Android',
      );
      expect(
        zero.forceCopyDecode,
        isTrue,
        reason: 'zero-copy hides the PQ frames from the renderer (washed out)',
      );
      final copy = plan(PlayerEngine.mpv, hdr10Tv, s: pq);
      expect(copy.forceCopyDecode, isFalse);
      // SDR never needs it
      expect(
        plan(
          PlayerEngine.mpv,
          hdr10Tv,
          zero: true,
          s: const VideoSignal(transfer: Transfer.sdr),
        ).forceCopyDecode,
        isFalse,
      );
    });
    test('HLG follows its own display flag', () {
      const hlg = VideoSignal(transfer: Transfer.hlg);
      expect(
        plan(PlayerEngine.media3, hdr10Tv, s: hlg).pipeline,
        Pipeline.nativeHdr,
      );
      const pqOnly = DeviceHdrCaps(displayHdr10: true);
      expect(
        plan(PlayerEngine.media3, pqOnly, s: hlg).pipeline,
        Pipeline.toneMapToSdr,
      );
    });
    test('mpv transfer names', () {
      expect(transferFromMpv('pq'), Transfer.pq);
      expect(transferFromMpv('hlg'), Transfer.hlg);
      expect(transferFromMpv('bt.1886'), Transfer.sdr);
      expect(transferFromMpv(''), Transfer.unknown);
    });
  });

  group('Dolby Vision profile 5', () {
    test('native when a DV decoder supports P5', () {
      final p = plan(PlayerEngine.media3, dvTv, dovi: p5);
      expect(p.pipeline, Pipeline.nativeDolbyVision);
      expect(p.blocked, isFalse);
    });
    test('never treated as HDR10: no DV decoder -> explicit fallback, blocked, even on an HDR10 display', () {
      for (final e in PlayerEngine.values) {
        final p = plan(
          e,
          hdr10Tv,
          dovi: p5,
          s: pq,
        ); // the file even claims PQ: still not HDR10
        expect(p.pipeline, Pipeline.unsupported);
        expect(p.blocked, isTrue);
        expect(
          p.rewriteToBaseLayer,
          isFalse,
          reason: 'dropping the RPU does not give valid HDR10',
        );
        expect(p.fallbackReason, contains('Dolby Vision P5'));
      }
    });
    test('mpv cannot use the DV decoder even when the device has one', () {
      expect(
        plan(PlayerEngine.mpv, dvTv, dovi: p5).pipeline,
        Pipeline.unsupported,
      );
    });
    test('a DV decoder that lacks profile 5 does not count', () {
      const p8Only = DeviceHdrCaps(displayHdr10: true, dvDecoderProfiles: {8});
      expect(
        plan(PlayerEngine.media3, p8Only, dovi: p5).pipeline,
        Pipeline.unsupported,
      );
    });
    test('codecs string only: P5 is still known to have no base layer', () {
      final fromCodecs = DoviConfig.fromCodecs('dvh1.05.06')!;
      expect(
        plan(PlayerEngine.media3, hdr10Tv, dovi: fromCodecs).blocked,
        isTrue,
      );
    });
  });

  group('Dolby Vision profile 7 and 8.x', () {
    test('P7 without a DV decoder -> HDR10 base layer through Media3 (rewrite), native HDR on an HDR display', () {
      final p = plan(PlayerEngine.media3, hdr10Tv, dovi: p7);
      expect(p.pipeline, Pipeline.dolbyVisionBaseLayer);
      expect(p.rewriteToBaseLayer, isTrue);
      expect(p.baseLayer, BaseLayer.hdr10);
      expect(p.output, contains('HDR10 trực tiếp'));
      expect(p.fallbackReason, contains('lớp tăng cường'));
    });
    test(
      'P7 / P8.1 prefer the native decoder when it supports the profile',
      () {
        const dv7 = DeviceHdrCaps(
          displayHdr10: true,
          displayDolbyVision: true,
          dvDecoderProfiles: {7, 8},
        );
        expect(
          plan(PlayerEngine.media3, dv7, dovi: p7).pipeline,
          Pipeline.nativeDolbyVision,
        );
        expect(
          plan(PlayerEngine.media3, dvTv, dovi: p81).pipeline,
          Pipeline.nativeDolbyVision,
        );
      },
    );
    test('DV decoder but a display without DV: base layer (same rule as the Kotlin policy)', () {
      const dvDecoderOnly = DeviceHdrCaps(
        displayHdr10: true,
        dvDecoderProfiles: {5, 7, 8},
      );
      final p = plan(PlayerEngine.media3, dvDecoderOnly, dovi: p81);
      expect(p.pipeline, Pipeline.dolbyVisionBaseLayer);
      expect(p.reason, contains('màn hình không hiển thị Dolby Vision'));
      // profile 5 has no base layer: the DV decoder is still the only way
      expect(
        plan(PlayerEngine.media3, dvDecoderOnly, dovi: p5).pipeline,
        Pipeline.nativeDolbyVision,
      );
    });
    test(
      'a DV decoder without profile 7 does not block the base-layer fallback',
      () {
        final p = plan(PlayerEngine.media3, dvTv, dovi: p7); // dvTv: {5, 8}
        expect(p.pipeline, Pipeline.dolbyVisionBaseLayer);
        expect(p.reason, contains('không hỗ trợ profile 7'));
      },
    );
    test('P8.1 on an SDR display: base layer, tone-mapped once', () {
      final p = plan(PlayerEngine.media3, sdrTv, dovi: p81);
      expect(p.pipeline, Pipeline.dolbyVisionBaseLayer);
      expect(p.output, startsWith('SDR'));
    });
    test('P8.2 is an SDR base layer and P8.4 HLG: not assumed HDR10', () {
      expect(
        plan(PlayerEngine.media3, hdr10Tv, dovi: p82).baseLayer,
        BaseLayer.sdr,
      );
      expect(plan(PlayerEngine.media3, hdr10Tv, dovi: p82).output, 'SDR');
      expect(
        plan(PlayerEngine.media3, hdr10Tv, dovi: p84).baseLayer,
        BaseLayer.hlg,
      );
      expect(
        plan(PlayerEngine.media3, hdr10Tv, dovi: p84).output,
        contains('HLG'),
      );
    });
    test('P8 with an unstated compat id takes the base layer from its own signalling', () {
      final p8 = DoviConfig.fromCodecs('dvhe.08.06')!;
      expect(
        plan(PlayerEngine.media3, hdr10Tv, dovi: p8, s: pq).baseLayer,
        BaseLayer.hdr10,
      );
      expect(
        plan(PlayerEngine.media3, hdr10Tv, dovi: p8).baseLayer,
        BaseLayer.unknown,
      );
      expect(plan(PlayerEngine.media3, hdr10Tv, dovi: p8).blocked, isFalse);
    });
    test('mpv plays the base layer through its renderer (copy decode), no rewrite needed', () {
      final p = plan(PlayerEngine.mpv, hdr10Tv, dovi: p81, zero: true);
      expect(p.pipeline, Pipeline.dolbyVisionBaseLayer);
      expect(p.rewriteToBaseLayer, isFalse);
      expect(p.forceCopyDecode, isTrue);
      expect(p.output, contains('SDR'));
    });
    test('no HEVC Main10 HDR10 decoder -> explicit fallback instead of a wrong picture', () {
      const noHevc = DeviceHdrCaps(
        displayHdr10: true,
        hevcMain10Hdr10Decoder: false,
      );
      expect(plan(PlayerEngine.media3, noHevc, dovi: p81).blocked, isTrue);
    });
  });

  test(
    'unknown device (desktop, iOS): describe only, never block or rewrite',
    () {
      for (final d in [p5, p7, p81, null]) {
        final p = plan(
          PlayerEngine.mpv,
          const DeviceHdrCaps.unknown(),
          dovi: d,
          s: pq,
        );
        expect(p.pipeline, Pipeline.unmanaged);
        expect(p.blocked, isFalse);
        expect(p.rewriteToBaseLayer, isFalse);
        expect(p.forceCopyDecode, isFalse);
      }
      expect(
        plan(PlayerEngine.mpv, const DeviceHdrCaps.unknown(), dovi: p5).source,
        'Dolby Vision P5',
      );
    },
  );

  test('plan serialises for the diagnostics overlay', () {
    final m = plan(PlayerEngine.media3, hdr10Tv, dovi: p7).toMap();
    expect(m['pipeline'], 'dolbyVisionBaseLayer');
    expect(m['baseLayerRewrite'], true);
    expect(DeviceHdrCaps.fromMap(dvTv.toMap()).dvDecoderProfiles, {5, 8});
  });

  group('mpv with gpu-next (libplacebo)', () {
    HdrPlan gn(DoviConfig? dovi, {DeviceHdrCaps? dev, Transfer t = Transfer.unknown}) => planHdr(
      engine: PlayerEngine.mpv,
      device: dev ?? hdr10Tv,
      dovi: dovi,
      signal: VideoSignal(transfer: t),
      gpuNext: true,
    );

    test('P5 is converted by libplacebo with software decoding, not blocked', () {
      final p = gn(p5);
      expect(p.pipeline, Pipeline.dolbyVisionConvert);
      expect(p.blocked, false);
      expect(p.forceSoftwareDecode, true);
      expect(p.fallbackReason, contains('giải mã mềm'));
      expect(p.toMap()['forceSoftware'], true);
    });

    test('without gpu-next P5 stays blocked', () {
      final p = planHdr(engine: PlayerEngine.mpv, device: hdr10Tv, dovi: p5);
      expect(p.blocked, true);
      expect(p.forceSoftwareDecode, false);
    });

    test('P7 / P8.1 keep the hardware-decoded base layer', () {
      for (final d in [p7, p81]) {
        final p = gn(d);
        expect(p.pipeline, Pipeline.dolbyVisionBaseLayer);
        expect(p.forceSoftwareDecode, false);
      }
    });

    test('media3 ignores the flag', () {
      final p = planHdr(engine: PlayerEngine.media3, device: hdr10Tv, dovi: p5, gpuNext: true);
      expect(p.blocked, true);
    });

    test('plain HDR10 is unchanged', () {
      expect(gn(null, t: Transfer.pq).pipeline, Pipeline.toneMapToSdr);
    });
  });

  test('an SDR film said to be BT.2020 by Android is copied, HDR and BT.709 are not touched', () {
    expect(HdrSession.guessedColours(Transfer.sdr, 'bt.2020'), true);
    expect(HdrSession.guessedColours(Transfer.sdr, 'bt.709'), false);
    expect(HdrSession.guessedColours(Transfer.sdr, null), false);
    expect(HdrSession.guessedColours(Transfer.pq, 'bt.2020'), false);
    expect(HdrSession.guessedColours(Transfer.hlg, 'bt.2020'), false);
  });

  test('light rendering is for pictures of about 4K', () {
    expect(HdrSession.isLarge(3840, 2160), true);
    expect(HdrSession.isLarge(3840, 1600), true);
    expect(HdrSession.isLarge(2560, 1440), false);
    expect(HdrSession.isLarge(0, 0), false);
  });
}
