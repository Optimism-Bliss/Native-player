import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../util/log.dart';

/// Where a subtitle is moved to: time t of it is shown at [scale]·t + [delay].
@immutable
class SubtitleShift {
  const SubtitleShift({this.scale = 1, this.delay = Duration.zero});

  /// As in the file.
  static const none = SubtitleShift();

  final double scale;
  final Duration delay;

  @override
  bool operator ==(Object other) => other is SubtitleShift && other.scale == scale && other.delay == delay;

  @override
  int get hashCode => Object.hash(scale, delay);
}

/// How each subtitle of each film was moved, by hand or by "Tự khớp thời gian": used again when the same subtitle is on
/// with the same film.
class SubtitleShifts {
  static const _prefsKey = 'subtitle_shifts';

  /// Remembered at most; those not touched for longest are dropped.
  static const keep = 400;

  /// "film\nsubtitle" → shift, the latest one last.
  static Map<String, SubtitleShift>? _all;
  static Timer? _saving;

  static Future<Map<String, SubtitleShift>> _load() async {
    final raw = (await SharedPreferences.getInstance()).getString(_prefsKey);
    if (_all case final all?) return all;
    final all = <String, SubtitleShift>{};
    try {
      if (raw != null) {
        for (final MapEntry(:key, :value) in (jsonDecode(raw) as Map).entries) {
          if (value case [final num scale, final num ms] when scale > 0) {
            all['$key'] = SubtitleShift(scale: scale.toDouble(), delay: Duration(milliseconds: ms.round()));
          }
        }
      }
    } catch (e) {
      appLog('subs: độ lệch đã nhớ: $e');
    }
    return _all = all;
  }

  static Future<SubtitleShift> of(String film, String subtitle) async => (await _load())['$film\n$subtitle'] ?? SubtitleShift.none;

  static Future<void> save(String film, String subtitle, SubtitleShift shift) async {
    final all = await _load();
    final key = '$film\n$subtitle';
    all.remove(key);
    if (shift != SubtitleShift.none) all[key] = shift;
    while (all.length > keep) {
      all.remove(all.keys.first);
    }
    // a slider being dragged says a lot
    _saving?.cancel();
    _saving = Timer(const Duration(milliseconds: 400), flush);
  }

  static Future<void> flush() async {
    if (_saving == null) return;
    _saving?.cancel();
    _saving = null;
    final all = _all;
    if (all == null) return;
    final p = await SharedPreferences.getInstance();
    await p.setString(_prefsKey, jsonEncode({for (final e in all.entries) e.key: [e.value.scale, e.value.delay.inMilliseconds]}));
  }

  @visibleForTesting
  static void forget() {
    _saving?.cancel();
    _saving = null;
    _all = null;
  }
}
