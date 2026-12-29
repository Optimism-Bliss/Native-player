/// What a message from the player means for the film being watched.
enum PlayErrorKind {
  /// Playback goes on: nothing to do.
  none,

  /// Playback goes on without something (picture or sound): worth telling the viewer.
  notice,

  /// The link broke: opening the stable link again gets a fresh one.
  link,

  /// The file or the device: the same link would fail the same way.
  file,
}

/// Reads the messages of both players: libmpv's log lines and the reason a file ended (`end-file: …`, see real.dart),
/// and Media3's error code names (Media3Host.kt), which always mean that the player has stopped.
class PlayError {
  const PlayError(this.kind, [this.text = '']);

  final PlayErrorKind kind;

  /// For the viewer; shown when playback cannot go on.
  final String text;

  static const _switch = 'Bấm "Đổi bản / nguồn" để chọn bản khác.';
  static const _format = 'Định dạng file này không phát được trên thiết bị. $_switch';
  static const _network = 'Không mở được link phát. Kiểm tra mạng hoặc thử lại sau ít phút.';

  factory PlayError.of(String raw) {
    if (raw.startsWith('DOLBY_VISION_UNSUPPORTED')) {
      return PlayError(
        PlayErrorKind.file,
        'Dolby Vision không hiển thị đúng màu trên thiết bị này (${_after(raw)}). '
        'Bấm "Đổi bản / nguồn" để chọn bản HDR10 hoặc SDR.',
      );
    }
    if (raw.startsWith('VIDEO_UNSUPPORTED')) {
      return PlayError(PlayErrorKind.file, 'Thiết bị này không giải mã được hình của bản này (${_after(raw)}). $_switch');
    }
    if (raw.startsWith('ERROR_CODE_')) return _media3(raw);
    return _mpv(raw);
  }

  static String _after(String raw) => raw.substring(raw.indexOf(':') + 1).trim();

  /// Addresses out: file keys are full of digits, "…/s/94041f…" is not an HTTP 404.
  static String _plain(String raw) => raw.replaceAll(RegExp(r'[a-z][a-z0-9+.-]*://\S+', caseSensitive: false), '').toLowerCase();

  static int? _status(String plain) {
    final m = RegExp(r'(?:http error|response code:?)\s*(\d{3})\b').firstMatch(plain);
    return m == null ? null : int.parse(m[1]!);
  }

  static PlayError? _http(String plain) {
    final code = _status(plain);
    return switch (code) {
      null => null,
      404 => const PlayError(PlayErrorKind.link, 'File không còn trên TorBox (404).'),
      401 || 403 || 410 => const PlayError(PlayErrorKind.link, 'Link phát đã hết hạn hoặc bị từ chối.'),
      // asked for bytes past the end (a seek to the last second): the file itself is fine
      416 => const PlayError(PlayErrorKind.none),
      _ => PlayError(PlayErrorKind.link, 'Máy chủ phát đang lỗi hoặc quá tải (HTTP $code). Thử lại sau ít phút.'),
    };
  }

  static PlayError _mpv(String raw) {
    final plain = _plain(raw);
    final http = _http(plain);
    if (http != null) return http;
    if (plain.startsWith('end-file')) {
      if (plain.contains('unrecognized file format') || plain.contains('no audio or video')) {
        // an error page served instead of the film looks the same: worth opening again
        return const PlayError(PlayErrorKind.link, _format);
      }
      if (plain.contains('output initialization failed')) {
        return PlayError(PlayErrorKind.file, 'Không mở được đầu ra hình / tiếng của thiết bị (${_after(raw)}).');
      }
      return const PlayError(PlayErrorKind.link, _network);
    }
    if (plain.contains('failed to initialize a decoder for codec')) {
      final codec = RegExp(r"codec '([^']+)'").firstMatch(raw)?[1];
      return PlayError(PlayErrorKind.notice, 'Thiết bị không giải mã được ${codec ?? 'một phần của file'}');
    }
    if (plain.contains('failed to open') || plain.contains('timed out') || plain.contains('network')) {
      return const PlayError(PlayErrorKind.link, _network);
    }
    return const PlayError(PlayErrorKind.none);
  }

  static PlayError _media3(String raw) {
    final code = raw.split(':').first.trim();
    final http = _http(_plain(raw));
    if (http != null) return http.kind == PlayErrorKind.none ? const PlayError(PlayErrorKind.link, _network) : http;
    if (code.startsWith('ERROR_CODE_PARSING')) return const PlayError(PlayErrorKind.file, _format);
    if (code == 'ERROR_CODE_DECODING_RESOURCES_RECLAIMED') {
      return const PlayError(PlayErrorKind.link, 'Thiết bị đã lấy lại bộ giải mã cho ứng dụng khác. Bấm Thử lại.');
    }
    if (code.startsWith('ERROR_CODE_DECODER') || code.startsWith('ERROR_CODE_DECODING') || code.startsWith('ERROR_CODE_VIDEO_FRAME')) {
      return const PlayError(
        PlayErrorKind.file,
        'Thiết bị không giải mã được bản này. $_switch Hoặc đổi trình phát sang mpv trong Cài đặt trình phát.',
      );
    }
    if (code.startsWith('ERROR_CODE_AUDIO_TRACK')) {
      return const PlayError(PlayErrorKind.link, 'Không mở được đầu ra âm thanh của thiết bị. Kiểm tra TV / loa rồi bấm Thử lại.');
    }
    if (code == 'ERROR_CODE_IO_FILE_NOT_FOUND' || code == 'ERROR_CODE_IO_NO_PERMISSION') {
      return const PlayError(PlayErrorKind.file, 'Không đọc được file trên máy này.');
    }
    return const PlayError(PlayErrorKind.link, _network);
  }
}
