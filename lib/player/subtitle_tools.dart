import 'dart:async';

import 'package:flutter/foundation.dart';

import '../bridge.dart';
import '../util/log.dart';
import 'subtitle_state.dart';

/// Sends a request about [subtitle] to the server through the page (a subtitle picked from this device goes along as
/// text). Completes with false when there is no page to ask.
typedef AskAboutSubtitle = Future<bool> Function(String type, ServerSubtitle subtitle, Map<String, Object?> request);

/// Live subtitle translation (server `/api/subs/translate`): the part being watched first, the track is reloaded as
/// more lines arrive.
class SubtitleTranslator {
  SubtitleTranslator({required this.ask, required this.position, required this.show, required this.say});

  final AskAboutSubtitle ask;
  final Duration Function() position;

  /// Puts the translated text on screen in place of the source.
  final Future<void> Function(ServerSubtitle source, String srt) show;
  final void Function(String message) say;

  /// Language the server translates subtitles into (null = admin has not turned it on).
  final ValueNotifier<String?> target = ValueNotifier(null);

  /// Progress of the running translation, null when none.
  final ValueNotifier<SubtitleTranslationState?> state = ValueNotifier(null);

  /// Subtitle being translated.
  ServerSubtitle? get source => _source;
  ServerSubtitle? _source;
  Timer? _poll;

  /// Number of the latest request: answers to older ones are dropped.
  int _req = 0;

  Future<void> start(ServerSubtitle source) async {
    if (target.value == null) return;
    _source = source;
    state.value = SubtitleTranslationState(source: source, running: true);
    if (await _send(first: true)) {
      say('Đang dịch nền — phụ đề gốc vẫn hiện, câu nào dịch xong sẽ thay dần');
    } else {
      stop();
    }
  }

  void stop() {
    _poll?.cancel();
    _source = null;
    _req++;
    state.value = null;
  }

  /// Manual retry: the server drops the providers' cool-down and wakes the background translation.
  Future<void> retry() => _send(retry: true);

  Future<bool> _send({bool first = false, bool retry = false}) async {
    _poll?.cancel();
    final src = _source;
    if (src == null) return false;
    return ask('subTr', src, {
      'at_ms': position().inMilliseconds,
      'have': first ? null : state.value?.done,
      'req': ++_req,
      'label': src.label,
      if (retry) 'retry': true,
    });
  }

  Future<void> onAnswer(SubtitleTranslation m) async {
    final src = _source;
    if (src == null || m.req != _req) return;
    if (m.error.isNotEmpty && m.done == 0) {
      appLog('subs: translate failed: ${m.error}');
      state.value = SubtitleTranslationState(source: src, error: m.error);
      say('Không dịch được phụ đề: ${m.error}');
      return;
    }
    final srt = m.srt;
    if (srt != null) await show(src, srt);
    if (_source != src) return;
    final finished = m.total > 0 && m.done >= m.total;
    state.value = SubtitleTranslationState(
      source: src,
      done: m.done,
      total: m.total,
      running: !finished && m.running,
      error: m.error,
      provider: m.provider,
      saved: m.saved != null,
    );
    if (finished) {
      say(m.saved != null ? 'Đã dịch xong — lưu trong danh sách phụ đề để lần sau chọn ngay' : 'Đã dịch xong phụ đề');
      // the saved copy shows up in the list the next time the page sends it
      if (m.saved == null) _pollIn(5);
    } else if (m.error.isEmpty || m.running) {
      // keep asking: the server translates ahead of the position sent with each poll (seeks included)
      _pollIn(m.done == 0 ? 2 : 4);
    }
  }

  void _pollIn(int seconds) {
    _poll?.cancel();
    _poll = Timer(Duration(seconds: seconds), () => unawaited(_send()));
  }

  /// Nothing more is asked; answers still on their way are dropped.
  void dispose() {
    _poll?.cancel();
    _source = null;
    _req++;
  }
}

/// Automatic subtitle timing (server `/api/subs/sync`): finds how far a subtitle is off, against a subtitle shipped
/// with the release, else the film's audio, and corrects it. The AI translation of the same subtitle follows.
class SubtitleTiming {
  SubtitleTiming({required this.ask, required this.correct, required this.say});

  final AskAboutSubtitle ask;

  /// Shows subtitle time t at [scale]·t + [offset] (1 and zero = as in the file).
  final Future<void> Function(double scale, Duration offset) correct;
  final void Function(String message) say;

  /// Progress / result of "Tự khớp thời gian", null when none for the subtitle on screen.
  final ValueNotifier<SubtitleSyncState?> state = ValueNotifier(null);

  ServerSubtitle? _source;
  Timer? _poll;
  int _req = 0;

  /// Id of the subtitle whose correction is on, to undo it for another one.
  String? _corrected;

  Future<void> start(ServerSubtitle source, {bool audio = false}) async {
    _source = source;
    state.value = SubtitleSyncState(source: source, state: 'running', step: 'Bắt đầu…');
    if (!await _send(audio)) state.value = null;
  }

  Future<bool> _send(bool audio) async {
    _poll?.cancel();
    final src = _source;
    if (src == null) return false;
    _audio = audio;
    return ask('subSync', src, {'audio': audio, 'req': ++_req});
  }

  bool _audio = false;

  Future<void> onAnswer(SubtitleSync m) async {
    final src = _source;
    if (src == null || m.req != _req) return;
    switch (m.state) {
      case 'running':
        state.value = SubtitleSyncState(source: src, state: 'running', step: m.step);
        _poll?.cancel();
        _poll = Timer(const Duration(seconds: 3), () => unawaited(_send(_audio)));
      case 'error':
        state.value = SubtitleSyncState(source: src, state: 'error', error: m.error);
        say('Không tự khớp được: ${m.error}');
      default:
        await correct(m.scale, m.offset);
        if (_source != src) return;
        _corrected = src.id;
        state.value = SubtitleSyncState(
          source: src,
          state: 'done',
          scale: m.scale,
          offset: m.offset,
          method: m.method,
          note: m.note,
          confident: m.confident,
        );
        final ms = m.offset.inMilliseconds;
        final sec = '${ms >= 0 ? '+' : '−'}${(ms.abs() / 1000).toStringAsFixed(1)} s';
        final fps = (m.scale - 1).abs() > 1e-6 ? ', chỉnh tốc độ ×${m.scale.toStringAsFixed(4)}' : '';
        say('Đã khớp phụ đề: $sec$fps${m.confident ? '' : ' (chưa chắc — thử "Theo âm thanh")'}');
    }
  }

  /// Subtitle [id] goes on screen (null = none of the server's): anything found for another one is dropped.
  Future<void> switchedTo(String? id) async {
    if (_source == null || _source!.id == id) return;
    _poll?.cancel();
    _source = null;
    _req++;
    state.value = null;
    if (_corrected == null) return;
    _corrected = null;
    await correct(1, Duration.zero);
  }

  /// Nothing more is asked; answers still on their way are dropped.
  void dispose() {
    _poll?.cancel();
    _source = null;
    _req++;
  }
}
