import 'package:flutter_test/flutter_test.dart';
import 'package:torbox_strm_player/player/subtitle_cues.dart';

String show(SubtitleCue c) => '${c.start.inMilliseconds}-${c.end.inMilliseconds}${c.top ? ' top' : ''} ${c.text}';

void main() {
  test('SRT: numbers missing, old line ends, no hours, sorted by time', () {
    const srt = '\u{feff}00:00:05,000 --> 00:00:06,000\rhai\r\r1\r00:01,500 --> 00:00:03,000\rmột\r';
    expect(readSubtitle(srt).map(show), ['1500-3000 một', '5000-6000 hai']);
  });

  test('WebVTT: cue settings and voices are dropped, italics stay', () {
    const vtt = 'WEBVTT\n\nNOTE x\n\na\n00:01.000 --> 00:02.000 line:90% align:center\n<v Anna><i>Hi</i> <00:01.500>you</v>\n';
    expect(readSubtitle(vtt).map(show), ['1000-2000 <i>Hi</i> you']);
  });

  test('ASS: text and time only', () {
    const ass =
        '[Script Info]\n[Events]\nFormat: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\n'
        r'Dialogue: 0,0:00:01.00,0:00:02.50,Default,,0,0,0,,{\b1}Chào, bạn\Nkhoẻ không';
    expect(readSubtitle(ass).map(show), ['1000-2500 Chào, bạn\nkhoẻ không']);
  });

  test('empty lines and lines that end before they start are left out', () {
    const srt = '1\n00:00:01,000 --> 00:00:02,000\n \n\n2\n00:00:05,000 --> 00:00:04,000\nx\n\n3\n00:00:06,000 --> 00:00:07,000\n{\\an8}\n';
    expect(readSubtitle(srt), isEmpty);
    expect(readSubtitle('not a subtitle'), isEmpty);
  });
}
