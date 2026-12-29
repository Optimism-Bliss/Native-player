/// Video renderer selection for libmpv (libplacebo `gpu-next` or the legacy `gpu` renderer).
///
/// Android drives mpv with `--vo=` (wid / gpu-context=android); Windows and Linux use the client
/// Render API, where the renderer is chosen with `MPV_RENDER_PARAM_RENDERER` (client API 2.7, mpv
/// master since 2026-11-22). Dart only *requests*; the native side reports what is actually active in
/// `user-data/torbox/renderer(-note)`, and that is what the diagnostics and the HDR plan trust.
library;

import 'dart:convert';

enum VideoRenderer {
  /// GPU Next when the libmpv build supports it, otherwise the legacy renderer (reason logged).
  auto,

  /// Always ask for gpu-next (still reports a fallback if the build cannot).
  gpuNext,

  /// The legacy `gpu` renderer.
  legacy;

  static VideoRenderer parse(String? s) => switch (s) {
    'gpuNext' => VideoRenderer.gpuNext,
    'legacy' => VideoRenderer.legacy,
    _ => VideoRenderer.auto,
  };

  String get label => switch (this) {
    VideoRenderer.auto => 'Tự động (khuyên dùng)',
    VideoRenderer.gpuNext => 'GPU Next',
    VideoRenderer.legacy => 'GPU cũ',
  };
}

/// What was asked for and what is really running.
class RendererState {
  const RendererState({
    required this.requested,
    this.active,
    this.note = '',
  });

  /// "gpu-next" or "gpu" as sent to mpv (never "auto": auto is resolved before).
  final String requested;

  /// Verified at runtime ("gpu-next" | "gpu"); null until known.
  final String? active;
  final String note;

  bool get isGpuNext => (active ?? requested) == 'gpu-next';
  bool get fellBack => active != null && active != requested;

  /// [active] and [note] as mpv returns them: `user-data` values are JSON, so text comes in quotes.
  RendererState verified(String active, String note) =>
      RendererState(requested: requested, active: _unquote(active), note: _unquote(note));

  static String _unquote(String s) {
    if (s.length < 2 || !s.startsWith('"') || !s.endsWith('"')) return s;
    try {
      return '${jsonDecode(s)}';
    } catch (_) {
      return s.substring(1, s.length - 1);
    }
  }

  @override
  String toString() =>
      'renderer $requested → ${active ?? 'chưa xác nhận'}${note.isEmpty ? '' : ' ($note)'}';
}

/// Resolves the setting to the renderer to request. [supported] says whether this build of libmpv
/// can run gpu-next at all (Android: the bundled build; desktop: native side decides, so true).
/// [failedBefore] = gpu-next already failed to start on this device (kept across launches).
String resolveRenderer(
  VideoRenderer setting, {
  required bool supported,
  required bool failedBefore,
}) {
  switch (setting) {
    case VideoRenderer.legacy:
      return 'gpu';
    case VideoRenderer.gpuNext:
      return supported ? 'gpu-next' : 'gpu';
    case VideoRenderer.auto:
      return supported && !failedBefore ? 'gpu-next' : 'gpu';
  }
}
