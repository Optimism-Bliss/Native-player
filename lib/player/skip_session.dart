import 'dart:async';

import 'package:flutter/foundation.dart';

import '../util/log.dart';
import 'playback_controller.dart';
import 'player_settings.dart';
import 'skip_marks.dart';
import 'watch_guard.dart';

/// The episode is about to end, and the next one to start by itself.
@immutable
class NextOffer {
  const NextOffer(this.title, this.left);
  final String title;

  /// Whole seconds.
  final Duration left;

  @override
  bool operator ==(Object other) => other is NextOffer && other.title == title && other.left == left;
  @override
  int get hashCode => Object.hash(title, left);
}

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

  /// Said this long before an episode ends, whether it has marks for its ending or not (most have none).
  static const offerAt = Duration(seconds: 30);
  final ValueNotifier<NextOffer?> next = ValueNotifier(null);

  /// Chapters of the file, in order; empty when it has none.
  final ValueNotifier<List<Chapter>> chapters = ValueNotifier(const []);

  SkipMarks marks = const SkipMarks();
  List<SkipSegment> _chapters = const [], _segments = const [];
  Object? _server;
  Duration _duration = Duration.zero;
  int _load0 = 0, _ask0 = 0;

  /// Set by the viewer here / not on the server yet.
  bool _marked = false, _unsent = false;
  Future<void> _sending = Future.value();
  bool _closed = false;

  /// Already skipped by itself in this file: going back to watch it is up to the viewer.
  final Set<SkipKind> _auto = {};

  String get _group => c.request.group ?? '';

  /// Marks belong to a show; a single film has none. An episode played from a source outside the library has no group
  /// here, its show is known to the server by [QueueItem.spec].
  bool get canMark => c.request.queue.isNotEmpty && (_group.isNotEmpty || (c.current.spec ?? '').startsWith('tv:'));

  Future<void> _start() async {
    marks = await SkipMarks.load(_group);
    if (_closed) return;
    _unsent = marks.unsent;
    unawaited(_ask());
    await _load(c.player.state.duration);
  }

  Uri? get _url => c.request.watch?.url.resolve('skip');

  Map<String, String> get _item {
    final i = c.current;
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
    if (_unsent || (!_marked && j['marks'] == null && !marks.isEmpty)) {
      unawaited(_send());
    } else if (j['marks'] case final Map<Object?, Object?> m when !_marked) {
      marks = SkipMarks.fromJson(m);
      unawaited(marks.save(_group));
    }
    _apply();
    if (_fromServer.isNotEmpty) appLog('skip: $_fromServer (TheIntroDB)');
  }

  /// Keeps the marks here, then tells the server: one call at a time, so that the last marks are the ones it ends up
  /// with. Until it has them they count as unsent, also when the player is closed in between.
  Future<void> _send() async {
    final target = c.request.watch, url = _url, item = _item;
    _unsent = target != null && url != null;
    await marks.save(_group, unsent: _unsent);
    if (target == null || url == null) return;
    await (_sending = _sending.then((_) async {
      final m = marks;
      if (!_unsent) return;
      final res = await target.call(url, body: {...item, ...m.toJson()});
      if (res == null || res.status >= 300 || !identical(m, marks)) return;
      _unsent = false;
      await m.save(_group);
    }));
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
    chapters.value = const [];
    _server = null;
    _duration = Duration.zero;
    current.value = null;
    next.value = null;
    unawaited(_ask());
  }

  Future<void> _load(Duration duration) async {
    if (_closed || duration == _duration) return;
    final turn = ++_load0;
    _duration = duration;
    // told between two files: what comes next is another file, even when it is just as long
    if (duration <= Duration.zero) {
      _chapters = _segments = const [];
      chapters.value = const [];
      return;
    }
    final n = (int.tryParse(await c.prop('chapters')) ?? 0).clamp(0, 200);
    final values = n < 2 ? const <String>[] : await c.props([for (var i = 0; i < n; i++) ...['chapter-list/$i/title', 'chapter-list/$i/time']]);
    if (_closed || turn != _load0) return;
    chapters.value = [
      for (var i = 0; i + 1 < values.length; i += 2)
        (title: values[i], start: Duration(milliseconds: ((double.tryParse(values[i + 1]) ?? 0) * 1000).round())),
    ];
    _chapters = segmentsFromChapters(chapters.value, duration);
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
    final offer = _offer(p);
    if (offer != next.value) next.value = offer;
    // the card has the same button
    final shown = offer != null && s != null && _toNext(s) ? null : s;
    if (shown != current.value) current.value = shown;
    if (s == null || !s.sure || !PlayerSettings.autoSkip || !c.player.state.playing || !_auto.add(s.kind)) return;
    // the next episode is not started by itself when the viewer turned that off, or is to be asked first
    if (_toNext(s) && (!PlayerSettings.autoNext || WatchGuard.instance.holds)) return;
    unawaited(skip(s));
    if (!_toNext(s)) c.say('Đã ${_what(s).toLowerCase()}');
  }

  NextOffer? _offer(Duration p) {
    final left = _duration - p;
    if (_duration < const Duration(minutes: 3) || left > offerAt || left <= Duration.zero) return null;
    if (!c.hasNext || !PlayerSettings.autoNext || c.stayHere || WatchGuard.instance.holds) return null;
    return NextOffer(c.request.queue[c.index.value + 1].title, Duration(seconds: left.inSeconds));
  }

  /// The viewer stays with this episode: nothing starts by itself after it.
  void stay() {
    c.stayHere = true;
    next.value = null;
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

  // exactly: a little earlier would be the intro again
  Future<void> skip(SkipSegment s) => _toNext(s) ? c.next() : c.seekExactly(s.end);

  Future<void> mark(SkipMarks next) async {
    marks = next;
    _marked = true;
    _apply();
    // just marked here: the film goes on from where it is, it is the next episodes that skip
    final here = current.value;
    if (here != null) _auto.add(here.kind);
    await _send();
  }

  void dispose() {
    _closed = true;
    c.index.removeListener(_newFile);
    for (final s in _subs) {
      unawaited(s.cancel());
    }
    current.dispose();
    next.dispose();
    chapters.dispose();
  }
}
