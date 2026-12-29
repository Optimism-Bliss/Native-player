import 'package:flutter_test/flutter_test.dart';
import 'package:torbox_strm_player/player/play_error.dart';

void main() {
  PlayErrorKind kind(String raw) => PlayError.of(raw).kind;

  test('Media3: every error code stops the player, so none may be ignored', () {
    for (final code in [
      'ERROR_CODE_UNSPECIFIED', 'ERROR_CODE_TIMEOUT', 'ERROR_CODE_IO_UNSPECIFIED', 'ERROR_CODE_IO_NETWORK_CONNECTION_FAILED', //
      'ERROR_CODE_IO_NETWORK_CONNECTION_TIMEOUT', 'ERROR_CODE_IO_READ_POSITION_OUT_OF_RANGE', 'ERROR_CODE_AUDIO_TRACK_INIT_FAILED',
      'ERROR_CODE_AUDIO_TRACK_WRITE_FAILED', 'ERROR_CODE_DECODING_RESOURCES_RECLAIMED',
    ]) {
      expect(kind('$code: null'), PlayErrorKind.link, reason: code);
      expect(PlayError.of('$code: null').text, isNotEmpty, reason: code);
    }
    for (final code in [
      'ERROR_CODE_DECODER_INIT_FAILED', 'ERROR_CODE_DECODER_QUERY_FAILED', 'ERROR_CODE_DECODING_FAILED', //
      'ERROR_CODE_DECODING_FORMAT_EXCEEDS_CAPABILITIES', 'ERROR_CODE_DECODING_FORMAT_UNSUPPORTED', 'ERROR_CODE_PARSING_CONTAINER_UNSUPPORTED',
      'ERROR_CODE_PARSING_CONTAINER_MALFORMED',
    ]) {
      expect(kind('$code: Decoder failed: OMX.x'), PlayErrorKind.file, reason: code);
      expect(PlayError.of('$code: x').text, contains('Đổi bản'), reason: code);
    }
  });

  test('HTTP answers: what the viewer is told', () {
    expect(PlayError.of('ERROR_CODE_IO_BAD_HTTP_STATUS: Response code: 404').text, contains('404'));
    expect(PlayError.of('https: HTTP error 403 Forbidden').text, contains('hết hạn'));
    expect(PlayError.of('https: HTTP error 503 Service Unavailable').text, contains('503'));
    expect(kind('https: HTTP error 416 Range Not Satisfiable'), PlayErrorKind.none);
    expect(kind('ERROR_CODE_IO_BAD_HTTP_STATUS: Response code: 416'), PlayErrorKind.link);
  });

  test('digits inside an address are not an HTTP status', () {
    final e = PlayError.of('Failed to open https://s.example/s/94041f403aa410.mkv.');
    expect(e.kind, PlayErrorKind.link);
    expect(e.text, contains('Kiểm tra mạng'));
    expect(kind('Error while decoding frame at 403!'), PlayErrorKind.none);
  });

  test('libmpv: why the file ended', () {
    expect(PlayError.of('end-file: loading failed').text, contains('Kiểm tra mạng'));
    expect(PlayError.of('end-file: unrecognized file format').text, contains('Định dạng'));
    expect(PlayError.of('end-file: no audio or video data played').text, contains('Định dạng'));
    expect(kind('end-file: video output initialization failed'), PlayErrorKind.file);
    expect(kind('tcp: ffurl_read returned 0xffffff92 Connection timed out'), PlayErrorKind.link);
    final d = PlayError.of("Failed to initialize a decoder for codec 'av1'.");
    expect(d.kind, PlayErrorKind.notice);
    expect(d.text, contains('av1'));
    expect(kind('Could not update timestamps for skipped samples.'), PlayErrorKind.none);
  });

  test('unsupported picture (Media3Host.kt)', () {
    expect(PlayError.of('DOLBY_VISION_UNSUPPORTED: P5').text, contains('(P5)'));
    expect(kind('VIDEO_UNSUPPORTED: av1 3840x2160'), PlayErrorKind.file);
  });
}
