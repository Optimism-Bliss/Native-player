import 'package:shared_preferences/shared_preferences.dart';

import 'hdr/renderer.dart';
import 'media_controls.dart' show LockControls;
import 'picture_tuning.dart';

import '../util/tv_mode.dart';

/// Player settings (Settings → Trình phát), after Fladder's player settings page.
/// TV-only switches (Media3 / mpv, tunneling, frame rate) stay in [TvPlaybackPrefs].
class PlayerSettings {
  PlayerSettings._();

  /// Next episode starts when one ends.
  static bool autoNext = true;

  /// Seek steps (seconds): back / forward buttons, J / L, media keys, remote.
  static int seekBack = 10;
  static int seekForward = 30;

  /// Read-ahead cache in MB (0 = automatic: 64 on TVs, 150 elsewhere).
  static int bufferMb = 0;

  /// Preferred languages for embedded tracks, in order ("" = file's default).
  static String audioLang = 'vi';
  static String subLang = 'vi';

  /// Phones: double tap left / right to seek, vertical swipes for brightness / volume.
  static bool doubleTapSeek = true;
  static bool swipeGestures = true;

  /// Phones: horizontal swipe to seek, a held finger plays at 2×.
  static bool swipeSeek = true;
  static bool holdSpeed = true;

  /// Openings (and endings, when the next episode starts by itself) are skipped without asking.
  static bool autoSkip = false;

  /// "Bạn vẫn đang xem chứ?" before the next episode after so many hours without a touch (0 = never).
  static int askAfterHours = 3;
  static const askChoices = [0, 2, 3, 4];

  /// Desktop: how the picture is enlarged, for shows without a choice of their own.
  static Sharpen sharpen = Sharpen.off;

  /// libmpv: speech made clearer by an equalizer.
  static bool clearVoice = false;

  /// Android phones: Home while playing shrinks the film into a small window.
  static bool autoPip = true;

  /// Phones: play / pause, seek and episodes on the lock screen.
  static LockControls lockControls = LockControls.full;

  /// Windows, thử nghiệm (ẩn): nút ▦ Ô trên trang phim và màn hình xem 2–4 video cùng lúc.
  static bool multiView = false;

  /// libmpv: bộ kết xuất video. Tự động = GPU Next (libplacebo) khi bản libmpv hỗ trợ, nếu không thì GPU cũ.
  static VideoRenderer renderer = VideoRenderer.auto;

  /// GPU Next đã không khởi tạo được trên máy này (giữ giữa các lần mở app): Tự động dùng GPU cũ, có ghi log.
  static bool gpuNextFailed = false;

  /// iOS: times in a row the app died while the new libmpv opened its first film ([MpvLibrary.opening]).
  static int nextDied = 0;
  static Future<void> saveNextDied() async => (await SharedPreferences.getInstance()).setInt('ps_next_died', nextDied);

  /// Android phones: ask for a screen refresh rate that fits the film (24 fps → 120 Hz) while playing.
  static bool phoneFrameRate = true;

  /// Ghi nhớ giữa các lần mở trình phát: độ sáng (vuốt nửa trái, điện thoại), âm lượng của trình phát, tốc độ.
  /// Nút "Phát lên TV (DLNA)" trong trình phát (tuỳ chọn, mặc định tắt).
  static bool dlnaCast = false;

  static bool rememberBrightness = true;
  static bool rememberVolume = true;
  static bool rememberRate = true;
  static double? lastBrightness;
  static double? lastVolume;
  static double? lastRate;

  /// Lưu riêng giá trị vừa đổi (không ghi lại cả bảng cài đặt mỗi lần kéo thanh âm lượng).
  static Future<void> saveLast() async {
    final p = await SharedPreferences.getInstance();
    Future<void> put(String k, double? v) async {
      if (p.getDouble(k) == v) return;
      await (v == null ? p.remove(k) : p.setDouble(k, v));
    }

    await put('ps_last_brightness', lastBrightness);
    await put('ps_last_volume', lastVolume);
    await put('ps_last_rate', lastRate);
  }

  /// Diagnostics over the picture (decoder, frames, buffer, speed, memory). Off by default.
  static bool debugOverlay = false;

  static const seekChoices = [5, 10, 15, 30, 60];
  static const bufferChoices = [0, 32, 64, 150, 300, 500];
  static const langChoices = <(String, String)>[
    ('', 'Theo file'),
    ('vi', 'Tiếng Việt'),
    ('en', 'Tiếng Anh'),
    ('ja', 'Tiếng Nhật'),
    ('ko', 'Tiếng Hàn'),
    ('zh', 'Tiếng Trung'),
  ];

  static int get effectiveBufferMb => bufferMb > 0 ? bufferMb : (isTvDevice ? 64 : 150);

  static const _codes = {'vi': 'vi,vie,vn', 'en': 'en,eng', 'ja': 'ja,jpn', 'ko': 'ko,kor', 'zh': 'zh,chi,zho,chs,cht'};

  /// mpv `alang` / `slang` list: the chosen language first, then Vietnamese / English.
  static String mpvLangs(String first, {bool audio = false}) {
    final order = [first, 'vi', 'en', if (audio) 'ja'].where((l) => l.isNotEmpty).toSet();
    return order.map((l) => _codes[l]!).join(',');
  }

  static Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    autoNext = p.getBool('ps_auto_next') ?? true;
    seekBack = p.getInt('ps_seek_back') ?? 10;
    seekForward = p.getInt('ps_seek_forward') ?? 30;
    bufferMb = p.getInt('ps_buffer_mb') ?? 0;
    audioLang = p.getString('ps_audio_lang') ?? 'vi';
    subLang = p.getString('ps_sub_lang') ?? 'vi';
    doubleTapSeek = p.getBool('ps_double_tap') ?? true;
    swipeGestures = p.getBool('ps_swipe') ?? true;
    swipeSeek = p.getBool('ps_swipe_seek') ?? true;
    holdSpeed = p.getBool('ps_hold_speed') ?? true;
    autoSkip = p.getBool('ps_auto_skip') ?? false;
    askAfterHours = p.getInt('ps_ask_hours') ?? 3;
    clearVoice = p.getBool('ps_clear_voice') ?? false;
    sharpen = Sharpen.parse(p.getString('ps_sharpen'));
    autoPip = p.getBool('ps_auto_pip') ?? true;
    lockControls = LockControls.parse(p.getString('ps_lock_controls'));
    multiView = p.getBool('ps_multi_view') ?? false;
    renderer = VideoRenderer.parse(p.getString('ps_renderer'));
    gpuNextFailed = p.getBool('ps_gpu_next_failed') ?? false;
    nextDied = p.getInt('ps_next_died') ?? 0;
    phoneFrameRate = p.getBool('ps_phone_fps') ?? true;
    dlnaCast = p.getBool('ps_dlna') ?? false;
    rememberBrightness = p.getBool('ps_rem_brightness') ?? true;
    rememberVolume = p.getBool('ps_rem_volume') ?? true;
    rememberRate = p.getBool('ps_rem_rate') ?? true;
    lastBrightness = p.getDouble('ps_last_brightness');
    lastVolume = p.getDouble('ps_last_volume');
    lastRate = p.getDouble('ps_last_rate');
    debugOverlay = p.getBool('ps_debug') ?? false;
    _onDisk
      ..clear()
      ..addAll({for (final MapEntry(:key, :value) in _kept.entries) key: value()});
  }

  /// What [save] keeps.
  static final Map<String, Object Function()> _kept = {
    'ps_auto_next': () => autoNext,
    'ps_seek_back': () => seekBack,
    'ps_seek_forward': () => seekForward,
    'ps_buffer_mb': () => bufferMb,
    'ps_audio_lang': () => audioLang,
    'ps_sub_lang': () => subLang,
    'ps_double_tap': () => doubleTapSeek,
    'ps_swipe': () => swipeGestures,
    'ps_swipe_seek': () => swipeSeek,
    'ps_hold_speed': () => holdSpeed,
    'ps_auto_skip': () => autoSkip,
    'ps_ask_hours': () => askAfterHours,
    'ps_clear_voice': () => clearVoice,
    'ps_sharpen': () => sharpen.name,
    'ps_auto_pip': () => autoPip,
    'ps_lock_controls': () => lockControls.name,
    'ps_multi_view': () => multiView,
    'ps_renderer': () => renderer.name,
    'ps_gpu_next_failed': () => gpuNextFailed,
    'ps_phone_fps': () => phoneFrameRate,
    'ps_dlna': () => dlnaCast,
    'ps_rem_brightness': () => rememberBrightness,
    'ps_rem_volume': () => rememberVolume,
    'ps_rem_rate': () => rememberRate,
    'ps_debug': () => debugOverlay,
  };

  /// As loaded or last written. Windows and Linux write all preferences of the app to disk for every single value that
  /// is set, on the UI thread: only what has changed is.
  static final Map<String, Object> _onDisk = {};

  static Future<void> save() async {
    final p = await SharedPreferences.getInstance();
    for (final MapEntry(:key, :value) in _kept.entries) {
      final now = value();
      if (_onDisk[key] == now) continue;
      _onDisk[key] = now;
      await switch (now) {
        final bool v => p.setBool(key, v),
        final int v => p.setInt(key, v),
        _ => p.setString(key, '$now'),
      };
    }
  }
}
