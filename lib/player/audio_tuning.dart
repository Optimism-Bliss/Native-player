/// Sound adjustments made by mpv's audio filters (not available with Media3).
class AudioTuning {
  AudioTuning._();

  /// Clearer speech: less rumble, more of the range that carries consonants. Mostly cuts, so that loud scenes do not
  /// clip. Only `equalizer`: the Android libmpv is built without the other FFmpeg audio filters. The planar float
  /// format is the one it takes as is (nothing there converts samples inside the filter graph).
  static const voice =
      'format=floatp,'
      'lavfi=[equalizer=f=90:t=o:w=2:g=-8,equalizer=f=280:t=o:w=1.5:g=-3,equalizer=f=2600:t=o:w=1.8:g=4]';

  static String filters({required bool clearVoice}) => clearVoice ? voice : '';

  static const maxDelay = Duration(milliseconds: 1500);

  static Duration clampDelay(Duration d) => d > maxDelay ? maxDelay : (d < -maxDelay ? -maxDelay : d);
}
