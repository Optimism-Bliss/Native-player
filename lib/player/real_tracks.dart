import 'package:media_kit/media_kit.dart';

/// The tracks a file really has: mpv's lists also carry the entries "auto" and "no".
extension RealTracks on Tracks {
  List<AudioTrack> get realAudio => audio.where((t) => _real(t.id)).toList();
  List<SubtitleTrack> get realSubtitles => subtitle.where((t) => _real(t.id)).toList();

  static bool _real(String id) => id != 'auto' && id != 'no';
}
