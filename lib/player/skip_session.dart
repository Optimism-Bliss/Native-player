import 'dart:async';

import 'package:flutter/foundation.dart';

import '../util/log.dart';
import 'playback_controller.dart';
import 'player_settings.dart';
import 'skip_marks.dart';
import 'watch_guard.dart';

/// "Bỏ qua mở đầu / kết phim" for the film playing in [c].
class SkipSession {
  SkipSession(this.c) {
    c.index.addListener(_newFile);
    _subs
      ..add(c.player.stream.duration.listen((d) => _load(d)))
      ..add(c.player.stream.position.listen(_onPosition));
    unawaited(_start());
  }

  final PlaybackController c;
  final List<StreamSubscription<Object?>> _subs = [];

  /// Part that can be skipped now.
  final ValueNotifier<SkipSegment?> current = ValueNotifier(null);

  SkipMarks marks = const SkipMarks();
  List<SkipSegment> _chapters = const [], _segments = const [];
  Duration _duration = Duration.zero;
  int _load0 = 0;
  bool _closed = false;

  /// Already skipped by itself in this file: going back to watch it is up to the viewer.
  final Set<SkipKind> _auto = {};

  String get _group => c.request.group ?? '';

  /// Marks belong to a show; a single film has none.
  bool get canMark => _group.isNotEmpty && c.request.queue.isNotEmpty;

  Future<void> _start() async {
    marks = await SkipMarks.load(_group);
    if (!_closed) await _load(c.player.state.duration);
  }

  void _newFile() {
    _load0++;
    _auto.clear();
    _chapters = _segments = const [];
    _duration = Duration.zero;
    current.value = null;
  }

  Future<void> _load(Duration duration) async {
    if (_closed || duration <= Duration.zero || duration == _duration) return;
    final turn = ++_load0;
    _duration = duration;
    final n = (int.tryParse(await c.prop('chapters')) ?? 0).clamp(0, 200);
    final values = n < 2 ? const <String>[] : await c.props([for (var i = 0; i < n; i++) ...['chapter-list/$i/title', 'chapter-list/$i/time']]);
    if (_closed || turn != _load0) return;
    _chapters = segmentsFromChapters([
      for (var i = 0; i + 1 < values.length; i += 2)
        (title: values[i], start: Duration(milliseconds: ((double.tryParse(values[i + 1]) ?? 0) * 1000).round())),
    ], duration);
    _apply();
    if (_segments.isNotEmpty) appLog('skip: $_segments');
  }

  void _apply() {
    _segments = marks.apply(_chapters, _duration);
    _onPosition(c.player.state.position);
  }

  void _onPosition(Duration p) {
    if (_closed) return;
    final s = _segments.where((s) => s.covers(p) && _useful(s)).firstOrNull;
    if (s != current.value) current.value = s;
    if (s == null || !PlayerSettings.autoSkip || !c.player.state.playing || !_auto.add(s.kind)) return;
    // the next episode is not started by itself when the viewer turned that off, or is to be asked first
    if (_toNext(s) && (!PlayerSettings.autoNext || WatchGuard.instance.holds)) return;
    unawaited(skip(s));
    if (!_toNext(s)) c.say(s.kind == SkipKind.intro ? 'Đã bỏ qua mở đầu' : 'Đã bỏ qua kết phim');
  }

  /// Nothing worth seeing follows the ending: skipping it means the next episode.
  bool _toNext(SkipSegment s) => s.kind == SkipKind.outro && _duration - s.end < const Duration(seconds: 15);
  bool _useful(SkipSegment s) => !_toNext(s) || c.hasNext;

  String label(SkipSegment s) => s.kind == SkipKind.intro ? 'Bỏ qua mở đầu' : (_toNext(s) ? 'Tập kế' : 'Bỏ qua kết phim');

  Future<void> skip(SkipSegment s) => _toNext(s) ? c.next() : c.player.seek(s.end);

  Future<void> mark(SkipMarks next) async {
    marks = next;
    _apply();
    // just marked here: the film goes on from where it is, it is the next episodes that skip
    final here = current.value;
    if (here != null) _auto.add(here.kind);
    await next.save(_group);
  }

  void dispose() {
    _closed = true;
    c.index.removeListener(_newFile);
    for (final s in _subs) {
      unawaited(s.cancel());
    }
    current.dispose();
  }
}
