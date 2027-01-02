/// Glue between the file, the device and the pipeline choice (hdr_pipeline.dart).
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../util/log.dart';
import '../film_links.dart';
import '../mpv_library.dart';
import 'dovi_config.dart';
import 'dovi_probe.dart';
import 'hdr_pipeline.dart';
import 'video_config.dart';

class HdrPreflight {
  const HdrPreflight({required this.plan, required this.caps, this.dovi});
  final HdrPlan plan;
  final DeviceHdrCaps caps;

  /// The file's Dolby Vision record, null for a plain file or when it could not be read.
  final DoviConfig? dovi;
}

class HdrService {
  HdrService._();

  static const _channel = MethodChannel('torboxstrm/hdr');
  static Future<DeviceHdrCaps>? _caps;
  static final Map<String, DoviConfig?> _dovi = {};
  static final Map<String, VideoConfig> _video = {};

  /// What the header of a file read before says about its picture; null when it was not read or not understood.
  static VideoConfig? video(String key) => _video[key];

  static final Map<String, double> _rates = {};

  /// Pictures per second of a Matroska file read before, which ExoPlayer does not find out by itself.
  static double? frameRate(String key) => _rates[key];

  /// Android, and iOS with GPU Next: the platform tells us what it can do. iOS with media-kit's libmpv (mpv 0.36, no
  /// libplacebo, OpenGL ES into an 8-bit texture): one fixed behaviour, SDR output and no Dolby Vision reshaping.
  static bool get enabled =>
      defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS;

  /// Display HDR types and decoders of this device, asked once.
  static Future<DeviceHdrCaps> caps() => _caps ??= _query();

  static Future<DeviceHdrCaps> _query() async {
    if (!enabled) return const DeviceHdrCaps.unknown();
    if (MpvLibrary.iosLegacy) {
      appLog('hdr: iOS: libmpv xuất SDR (ánh xạ tông), không có bộ chuyển Dolby Vision');
      return const DeviceHdrCaps(); // known, SDR output only, no DV decoder
    }
    try {
      final m = await _channel
          .invokeMapMethod<Object?, Object?>('caps')
          .timeout(const Duration(seconds: 3));
      if (m == null) return const DeviceHdrCaps.unknown();
      final c = DeviceHdrCaps.fromMap(m);
      appLog(
        'hdr: display ${[if (c.displayHdr10) 'HDR10', if (c.displayHlg) 'HLG', if (c.displayHdr10Plus) 'HDR10+', if (c.displayDolbyVision) 'DV'].join('/')}'
        '${c.displayHdr ? '' : 'SDR'}'
        ' · giải mã DV profile ${c.dvDecoderProfiles.isEmpty ? 'không' : c.dvDecoderProfiles.join(',')}'
        ' · HEVC Main10 ${c.hevcMain10Hdr10Decoder ? 'có' : 'không'}',
      );
      return c;
    } catch (e) {
      appLog('hdr: không đọc được khả năng thiết bị ($e)');
      return const DeviceHdrCaps.unknown();
    }
  }

  /// Reads the Dolby Vision record of [url] (one ranged request, cached per [key]); never throws and
  /// never waits more than [budget] for the film itself: a file that cannot be probed plays as before. The time the
  /// server takes to say where the film is does not count: the player cannot start without that either.
  static Future<DoviConfig?> probe(
    String key,
    Uri url, {
    Duration budget = const Duration(milliseconds: 2500),
  }) async {
    if (!enabled || !(url.scheme == 'http' || url.scheme == 'https')) {
      return null;
    }
    if (_dovi.containsKey(key)) return _dovi[key];
    return _reading[key] ??= _read(key, url, budget).whenComplete(() {
      _reading.remove(key); // not returned: it would wait for itself
    });
  }

  static final Map<String, Future<DoviConfig?>> _reading = {};

  static Future<DoviConfig?> _read(String key, Uri url, Duration budget) async {
    HttpRangeSource? src;
    try {
      var film = url;
      if (FilmLinks.isStable(url)) {
        final found = await FilmLinks.instance.source(url);
        if (found.status >= 400) return null;
        film = Uri.parse(found.url);
      }
      src = HttpRangeSource(film, timeout: budget);
      final r = await probeDolbyVision(src, onVideo: (v) => _video[key] ??= v, onRate: (fps) => _rates[key] ??= fps)
          .timeout(budget + const Duration(milliseconds: 500));
      _dovi[key] = r;
      return r;
    } on Object {
      return null; // not cached: a later open may succeed
    } finally {
      src?.close();
    }
  }

  /// Reads the record of a file that is opened later, see [probe]. False when the file could not be read.
  static Future<bool> warm(String key, Uri url, {required Duration budget}) async {
    Future<void> read() async {
      if (FilmLinks.isStable(url)) await FilmLinks.instance.source(url, guess: true);
      await probe(key, url, budget: budget);
    }

    if (!_dovi.containsKey(key)) await read().timeout(budget, onTimeout: () {});
    return _dovi.containsKey(key);
  }

  /// Before the file is opened: the Dolby Vision record decides everything that cannot wait for the decoder.
  static Future<HdrPreflight> preflight({
    required String key,
    required Uri url,
    required PlayerEngine engine,
    required bool zeroCopy,
    bool gpuNext = false,
    bool metal = false,
  }) async {
    final caps = await HdrService.caps();
    final dovi = caps.known ? await probe(key, url) : null;
    final plan = planHdr(
      engine: engine,
      device: caps,
      dovi: dovi,
      zeroCopy: zeroCopy,
      gpuNext: gpuNext,
      metal: metal,
    );
    if (dovi != null) {
      appLog('hdr: ${dovi.label} level ${dovi.level} compat ${dovi.blCompat} -> $plan');
    }
    return HdrPreflight(plan: plan, caps: caps, dovi: dovi);
  }

  @visibleForTesting
  static void rememberForTest(String key, DoviConfig? record) => _dovi[key] = record;

  @visibleForTesting
  static void resetForTest() {
    _caps = null;
    _dovi.clear();
    _video.clear();
    _rates.clear();
    _reading.clear();
  }
}
