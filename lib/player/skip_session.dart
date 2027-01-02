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
  Object? _server;
  Duration _duration = Duration.zero;
  int _load0 = 0, _ask0 = 0;
  bool _marked = false;
  bool _closed = false;

  /// Already skipped by itself in this file: going back to watch it is up to the viewer.
  final Set<SkipKind> _auto = {};

  String get _group => c.request.group ?? '';

  /// Marks belong to a show; a single film has none.
  bool get canMark => _group.isNotEmpty && c.request.queue.isNotEmpty;

  Future<void> _start() async {
    marks = await SkipMarks.load(_group);
    if (_closed) return;
    unawaited(_ask());
    await _load(c.player.state.duration);
  }

  Uri? get _url => c.request.watch?.url.resolve('skip');

  Map<String, String> get _item {
    final i = c.request.queue[c.index.value];
    return {if (RegExp(r'^[0-9a-f]{32}$').hasMatch(i.key)) 'key': i.key, 'mid': ?i.mid, 'spec': ?i.spec};
  }

  /// Marks kept on the server (shared by every device) and the times other viewers gave for this episode.
  Future<void> _ask() async {
    final target = c.request.watch, url = _url, item = canMark ? _item : const <String, String>{};
    if (target == null || url == null || item.isEmpty) return;
    final turn = ++_ask0;
    final res = await target.call(url.replace(queryParameters: item), read: true);
    final j = res?.json;
    if (_closed || turn != _ask0 || j is! Map) return;
    _server = j['segments'];
    if (!_marked) {
      if (marks.unsent || (j['marks'] == null && !marks.isEmpty)) {
        unawaited(_send(marks));
      } else if (j['marks'] case final Map<Object?, Object?> m) {
        marks = SkipMarks.fromJson(m);
        unawaited(marks.save(_group));
      }
    }
    _apply();
    if (_fromServer.isNotEmpty) appLog('skip: $_fromServer (TheIntroDB)');
  }

  Future<void> _send(SkipMarks m) async {
    final target = c.request.watch, url = _url;
    final res = target == null || url == null ? null : await target.call(url, body: {..._item, ...m.toJson()});
    await m.save(_group, unsent: target != null && (res == null || res.status >= 300));
  }

  List<SkipSegment> get _fromServer => segmentsFromServer(_server, _duration);

  /// Times from other viewers that are in use now (shown in the sheet where marks are set).
  List<SkipSegment> get community => [
    for (final s in _fromServer)
      if (_segments.contains(s)) s,
  ];

  void _newFile() {
    _load0++;
    _auto.clear();
    _chapters = _segments = const [];
    _server = null;
    _duration = Duration.zero;
    current.value = null;
    unawaited(_ask());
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
    _segments = marks.apply([
      ..._chapters,
      for (final s in _fromServer)
        if (!_chapters.any((x) => x.kind == s.kind)) s,
    ], _duration);
    _onPosition(c.player.state.position);
  }

  void _onPosition(Duration p) {
    if (_closed) return;
    final s = _segments.where((s) => s.covers(p) && _useful(s)).firstOrNull;
    if (s != current.value) current.value = s;
    if (s == null || !s.sure || !PlayerSettings.autoSkip || !c.player.state.playing || !_auto.add(s.kind)) return;
    // the next episode is not started by itself when the viewer turned that off, or is to be asked first
    if (_toNext(s) && (!PlayerSettings.autoNext || WatchGuard.instance.holds)) return;
    unawaited(skip(s));
    if (!_toNext(s)) c.say('Đã ${_what(s).toLowerCase()}');
  }

  /// Nothing worth seeing follows the ending: skipping it means the next episode.
  bool _toNext(SkipSegment s) => s.kind == SkipKind.outro && _duration - s.end < const Duration(seconds: 15);
  bool _useful(SkipSegment s) => !_toNext(s) || c.hasNext;

  String _what(SkipSegment s) => switch (s.kind) {
    SkipKind.recap => 'Bỏ qua tóm tắt',
    SkipKind.intro => 'Bỏ qua mở đầu',
    SkipKind.outro => 'Bỏ qua kết phim',
  };
  String label(SkipSegment s) => _toNext(s) ? 'Tập kế' : _what(s);

  Future<void> skip(SkipSegment s) => _toNext(s) ? c.next() : c.player.seek(s.end);

  Future<void> mark(SkipMarks next) async {
    marks = next;
    _marked = true;
    _apply();
    // just marked here: the film goes on from where it is, it is the next episodes that skip
    final here = current.value;
    if (here != null) _auto.add(here.kind);
    await next.save(_group);
    await _send(next);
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
