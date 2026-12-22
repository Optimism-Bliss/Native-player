/// HDR10 / Dolby Vision pipeline selection (pure Dart, no I/O).
///
/// One place that decides, from what the *stream* says (Dolby Vision configuration record, colour
/// signalling) and what the *device* can do (DV decoders, display HDR types, engine), which way a
/// file is played. The decision is never based on the file name. Native code (Media3Host.kt /
/// HdrSupport.kt) only executes it; mpv gets the matching decoder mode. See docs/hdr-dolby-vision.md.
library;

import 'dovi_config.dart';

enum PlayerEngine { media3, mpv }

/// What the display and the decoders of this device offer (queried natively, see HdrSupport.kt).
class DeviceHdrCaps {
  const DeviceHdrCaps({
    this.displayHdr10 = false,
    this.displayHlg = false,
    this.displayHdr10Plus = false,
    this.displayDolbyVision = false,
    this.dvDecoderProfiles = const {},
    this.hevcMain10Hdr10Decoder = true,
    this.maxLuminance,
    this.known = true,
  });

  /// Nothing is known (desktop, iOS, native query failed): decisions stay conservative.
  const DeviceHdrCaps.unknown() : this(known: false);

  final bool displayHdr10;
  final bool displayHlg;
  final bool displayHdr10Plus;
  final bool displayDolbyVision;

  /// Dolby Vision profile numbers (4, 5, 7, 8, 9, 10…) some hardware decoder reports as supported.
  final Set<int> dvDecoderProfiles;

  /// An HEVC decoder with the Main10 HDR10 profile (needed to play a DV base layer as HDR10).
  final bool hevcMain10Hdr10Decoder;
  final double? maxLuminance;
  final bool known;

  bool get displayHdr => displayHdr10 || displayHlg || displayHdr10Plus;

  factory DeviceHdrCaps.fromMap(Map<Object?, Object?> m) => DeviceHdrCaps(
    displayHdr10: m['hdr10'] == true,
    displayHlg: m['hlg'] == true,
    displayHdr10Plus: m['hdr10plus'] == true,
    displayDolbyVision: m['dv'] == true,
    dvDecoderProfiles: {
      for (final p in (m['dvProfiles'] as List? ?? const []))
        (p as num).toInt(),
    },
    hevcMain10Hdr10Decoder: m['hevcHdr10'] != false,
    maxLuminance: (m['maxLuminance'] as num?)?.toDouble(),
  );

  Map<String, Object?> toMap() => {
    'hdr10': displayHdr10,
    'hlg': displayHlg,
    'hdr10plus': displayHdr10Plus,
    'dv': displayDolbyVision,
    'dvProfiles': dvDecoderProfiles.toList()..sort(),
    'hevcHdr10': hevcMain10Hdr10Decoder,
    'maxLuminance': maxLuminance,
  };
}

/// Transfer characteristic of the signal as the decoder reports it.
enum Transfer { sdr, pq, hlg, unknown }

Transfer transferFromMpv(String? gamma) => switch (gamma) {
  'pq' => Transfer.pq,
  'hlg' => Transfer.hlg,
  null || '' => Transfer.unknown,
  _ => Transfer.sdr,
};

/// Colour signal of the base picture (mpv `video-params`, Media3 `Format.colorInfo`).
class VideoSignal {
  const VideoSignal({
    this.transfer = Transfer.unknown,
    this.primaries,
    this.bitDepth,
  });
  final Transfer transfer;
  final String? primaries; // 'bt.2020', 'bt.709', …
  final int? bitDepth;
}

enum Pipeline {
  /// SDR: nothing special.
  standard,

  /// HDR10 / HLG sent to an HDR display untouched (PQ + BT.2020 + metadata).
  nativeHdr,

  /// HDR10 / HLG on an SDR output: one tone and gamut mapping step (the platform's or mpv's).
  toneMapToSdr,

  /// Dolby Vision decoded by a DV decoder of the device.
  nativeDolbyVision,

  /// Dolby Vision profile with a compatible base layer (P7, P8.x…) played as that base layer.
  dolbyVisionBaseLayer,

  /// Profile 5 (no compatible base layer) converted: needs a DV-aware decoder or renderer.
  dolbyVisionConvert,

  /// Cannot be shown with correct colour on this engine / device: explicit compatibility fallback.
  unsupported,

  /// Device capabilities are unknown (desktop, iOS, native query failed): the player decides alone.
  unmanaged,
}

/// What a Dolby Vision base layer carries.
enum BaseLayer { none, hdr10, hlg, sdr, unknown }

BaseLayer baseLayerOf(DoviConfig d, Transfer transfer) {
  switch (d.effectiveBlCompat) {
    case 0:
      return BaseLayer.none;
    case 1:
    case 6:
      return BaseLayer.hdr10;
    case 2:
      return BaseLayer.sdr;
    case 4:
      return BaseLayer.hlg;
  }
  // compatibility id not stated (codecs string only): the base layer's own signalling decides
  return switch (transfer) {
    Transfer.pq => BaseLayer.hdr10,
    Transfer.hlg => BaseLayer.hlg,
    Transfer.sdr => BaseLayer.sdr,
    Transfer.unknown => BaseLayer.unknown,
  };
}

class HdrPlan {
  const HdrPlan({
    required this.pipeline,
    required this.source,
    required this.output,
    this.reason = '',
    this.fallbackReason,
    this.rewriteToBaseLayer = false,
    this.forceCopyDecode = false,
    this.forceSoftwareDecode = false,
    this.blocked = false,
    this.baseLayer = BaseLayer.none,
  });

  final Pipeline pipeline;

  /// What the file is ("Dolby Vision P8.1", "HDR10", "SDR").
  final String source;

  /// What reaches the screen ("HDR10 trực tiếp", "SDR (ánh xạ tông)").
  final String output;
  final String reason;

  /// Set when the best path is not the ideal one.
  final String? fallbackReason;

  /// Media3: hand the decoder the HEVC/AVC/AV1 base layer instead of the DV stream.
  final bool rewriteToBaseLayer;

  /// mpv: zero-copy MediaCodec hides the PQ frames from mpv's renderer (washed-out colours);
  /// copy mode lets it tone-map.
  final bool forceCopyDecode;

  /// mpv + gpu-next: Dolby Vision RPU only reaches libplacebo from ffmpeg's software HEVC decoder
  /// (MediaCodec drops it), so profile 5 is decoded in software to be reshaped to a normal picture.
  final bool forceSoftwareDecode;

  /// Do not start playback; show [fallbackReason] and the "Đổi bản / nguồn" choices.
  final bool blocked;
  final BaseLayer baseLayer;

  bool get isDolbyVision => source.startsWith('Dolby Vision');

  Map<String, Object?> toMap() => {
    'pipeline': pipeline.name,
    'source': source,
    'output': output,
    'reason': reason,
    'fallback': fallbackReason,
    'baseLayerRewrite': rewriteToBaseLayer,
    'forceCopy': forceCopyDecode,
    'forceSoftware': forceSoftwareDecode,
    'blocked': blocked,
  };

  @override
  String toString() =>
      '$source → $output [${pipeline.name}]${reason.isEmpty ? '' : ' · $reason'}'
      '${fallbackReason == null ? '' : ' · dự phòng: $fallbackReason'}';
}

/// Chooses the pipeline. [dovi] comes from the file's configuration record (dovi_probe.dart);
/// [signal] from the decoder once the stream is open (null before that: a Dolby Vision plan is
/// already possible, a plain HDR10 one waits for the signal). [metal]: iOS GPU Next, where mpv sends HDR to the screen
/// itself and VideoToolbox leaves the Dolby Vision RPU on the frames (ffmpeg parses the stream, the chip only decodes).
HdrPlan planHdr({
  required PlayerEngine engine,
  required DeviceHdrCaps device,
  DoviConfig? dovi,
  VideoSignal? signal,
  bool zeroCopy = false,
  bool gpuNext = false,
  bool metal = false,
}) {
  final transfer = signal?.transfer ?? Transfer.unknown;
  if (!device.known) {
    // Nothing is known about the display or the decoders (desktop builds of mpv may well do Dolby Vision
    // themselves): describe the stream, change nothing.
    final src =
        dovi?.label ??
        switch (transfer) {
          Transfer.pq => 'HDR10',
          Transfer.hlg => 'HLG',
          _ => 'SDR',
        };
    return HdrPlan(
      pipeline: Pipeline.unmanaged,
      source: src,
      output: 'do trình phát tự xử lý',
      reason: 'không biết khả năng của thiết bị',
    );
  }
  // mpv shows HDR through its own renderer: SDR output only on Android GL (no HDR swapchain), HDR on iOS Metal.
  final canOutputHdr = engine == PlayerEngine.media3 || metal;
  final copyNeeded = engine == PlayerEngine.mpv && zeroCopy;

  HdrPlan baseOrHdr(
    String source,
    BaseLayer base, {
    bool dv = false,
    bool rewrite = false,
    String? reason,
    String? fallback,
  }) {
    final hdrSignal = base == BaseLayer.hdr10 || base == BaseLayer.hlg;
    final displayOk = base == BaseLayer.hdr10
        ? device.displayHdr10 || device.displayHdr10Plus
        : device.displayHlg;
    final pipeline = dv
        ? Pipeline.dolbyVisionBaseLayer
        : !hdrSignal
        ? Pipeline.standard
        : canOutputHdr && displayOk
        ? Pipeline.nativeHdr
        : Pipeline.toneMapToSdr;
    final String output;
    if (!hdrSignal) {
      output = base == BaseLayer.unknown ? 'theo tín hiệu của lớp nền' : 'SDR';
    } else if (canOutputHdr && displayOk) {
      output = base == BaseLayer.hlg ? 'HLG trực tiếp' : 'HDR10 trực tiếp';
    } else if (!canOutputHdr) {
      output =
          'SDR (mpv ánh xạ tông, màn hình không nhận HDR từ trình phát này)';
    } else {
      output =
          'SDR (ánh xạ tông; màn hình không báo hỗ trợ ${base == BaseLayer.hlg ? 'HLG' : 'HDR10'})';
    }
    return HdrPlan(
      pipeline: pipeline,
      source: source,
      output: output,
      reason: reason ?? '',
      fallbackReason: fallback,
      rewriteToBaseLayer: rewrite,
      forceCopyDecode: hdrSignal && copyNeeded,
      baseLayer: base,
    );
  }

  if (dovi != null) {
    final label = dovi.label;
    final base = baseLayerOf(dovi, transfer);
    // Same rule as DvPolicy.plan (HdrSupport.kt): a DV decoder is used when it supports the profile and the
    // display shows Dolby Vision, or when there is no base layer to fall back to (profile 5).
    final nativeOk =
        engine == PlayerEngine.media3 &&
        device.dvDecoderProfiles.contains(dovi.profile) &&
        (device.displayDolbyVision || base == BaseLayer.none);
    if (nativeOk) {
      return HdrPlan(
        pipeline: Pipeline.nativeDolbyVision,
        source: label,
        output: device.displayDolbyVision
            ? 'Dolby Vision trực tiếp'
            : 'Dolby Vision (bộ giải mã tự chuyển cho màn hình)',
        reason: 'bộ giải mã DV của máy hỗ trợ profile ${dovi.profile}',
        baseLayer: base,
      );
    }
    final why = engine == PlayerEngine.mpv
        ? 'libmpv không dùng bộ giải mã Dolby Vision'
        : device.dvDecoderProfiles.isEmpty
        ? 'máy không có bộ giải mã Dolby Vision'
        : device.dvDecoderProfiles.contains(dovi.profile)
        ? 'màn hình không hiển thị Dolby Vision nên dùng lớp nền'
        : 'bộ giải mã DV của máy không hỗ trợ profile ${dovi.profile}';
    if (base == BaseLayer.none && metal) {
      return HdrPlan(
        pipeline: Pipeline.dolbyVisionConvert,
        source: label,
        output: device.displayHdr ? 'HDR10 (libplacebo chuyển đổi Dolby Vision)' : 'SDR (libplacebo chuyển đổi Dolby Vision)',
        reason: 'gpu-next đọc RPU của ${dovi.label}',
        baseLayer: base,
      );
    }
    if (base == BaseLayer.none && engine == PlayerEngine.mpv && gpuNext) {
      // libplacebo (gpu-next) reshapes IPTPQc2 using the RPU; ffmpeg only exposes the RPU when it decodes
      // HEVC itself, so this path is software decoding (heavy at 4K): said out loud, never silent.
      return HdrPlan(
        pipeline: Pipeline.dolbyVisionConvert,
        source: label,
        output: 'SDR (libplacebo chuyển đổi Dolby Vision bằng RPU)',
        reason: 'gpu-next đọc RPU của ${dovi.label}',
        fallbackReason:
            'giải mã mềm (không dùng phần cứng) để lấy RPU; có thể giật ở 4K trên máy yếu. '
            'Nếu giật, chọn bản HDR10/SDR qua "Đổi bản / nguồn".',
        forceSoftwareDecode: true,
        baseLayer: base,
      );
    }
    if (base == BaseLayer.none) {
      // Profile 5 (and any profile without a compatible base layer): the picture is IPTPQc2,
      // which only a DV-aware decoder / renderer can show. Never pass it off as HDR10, never
      // assume that dropping the RPU leaves a valid HDR10 stream.
      return HdrPlan(
        pipeline: Pipeline.unsupported,
        source: label,
        output: 'không hiển thị đúng màu',
        reason: 'không có lớp nền tương thích HDR10/SDR (IPTPQc2)',
        fallbackReason:
            '$why; ${dovi.label} không có lớp nền tương thích nên không thể phát sang HDR10/SDR đúng màu '
            '(sẽ ra màu xanh/tím). Chọn bản khác (HDR10 hoặc SDR), hoặc dùng thiết bị có Dolby Vision.',
        blocked: true,
      );
    }
    if (!device.hevcMain10Hdr10Decoder &&
        (base == BaseLayer.hdr10 || base == BaseLayer.hlg)) {
      return HdrPlan(
        pipeline: Pipeline.unsupported,
        source: label,
        output: 'không giải mã được lớp nền',
        reason: 'thiếu bộ giải mã HEVC Main10 HDR10',
        fallbackReason:
            'máy không có bộ giải mã HEVC Main10 HDR10 để phát lớp nền của ${dovi.label}.',
        blocked: true,
      );
    }
    return baseOrHdr(
      label,
      base,
      dv: true,
      rewrite: engine == PlayerEngine.media3,
      reason: 'phát lớp nền ${_baseName(base)} ($why)',
      fallback: dovi.hasEnhancementLayer
          ? 'bỏ lớp tăng cường (${dovi.elKind})'
          : null,
    );
  }

  switch (transfer) {
    case Transfer.pq:
      return baseOrHdr('HDR10', BaseLayer.hdr10);
    case Transfer.hlg:
      return baseOrHdr('HLG', BaseLayer.hlg);
    case Transfer.sdr:
    case Transfer.unknown:
      return HdrPlan(pipeline: Pipeline.standard, source: 'SDR', output: 'SDR');
  }
}

String _baseName(BaseLayer b) => switch (b) {
  BaseLayer.hdr10 => 'HDR10',
  BaseLayer.hlg => 'HLG',
  BaseLayer.sdr => 'SDR',
  _ => 'không rõ',
};
