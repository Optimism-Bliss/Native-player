import 'dart:async';
import 'dart:io';

import 'package:iconsax_plus/iconsax_plus.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../news/episode_news.dart';
import '../util/tv_mode.dart';
import 'media_controls.dart';
import 'pip.dart';
import 'player_host.dart';
import 'hdr/renderer.dart';
import 'mpv_library.dart';
import 'picture_session.dart';
import 'picture_tuning.dart';
import 'player_settings.dart';
import 'subtitle_style.dart';
import 'tv_playback_prefs.dart';
import 'widgets/subtitle_style_sheet.dart';

/// Settings → Trình phát (after Fladder's player settings page). Changes apply from the next
/// film; [player] (opened from the player) also gets the subtitle style right away.
class PlayerSettingsScreen extends StatefulWidget {
  const PlayerSettingsScreen({super.key, this.player, this.os});
  final Player? player;

  /// System to show the settings of; null = the one this runs on.
  @visibleForTesting
  final String? os;

  static Future<void> open(BuildContext context, {Player? player}) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => PlayerSettingsScreen(player: player)));

  @override
  State<PlayerSettingsScreen> createState() => _PlayerSettingsScreenState();
}

class _PlayerSettingsScreenState extends State<PlayerSettingsScreen> {
  String _version = '';

  @override
  void initState() {
    super.initState();
    PackageInfo.fromPlatform().then((i) => mounted ? setState(() => _version = i.version) : null).ignore();
  }

  Future<void> _set(VoidCallback change) async {
    setState(change);
    await PlayerSettings.save();
  }

  Widget _header(String text) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 24, 16, 6),
    child: Text(
      text,
      style: Theme.of(context).textTheme.titleSmall?.copyWith(color: Theme.of(context).colorScheme.primary),
    ),
  );

  Widget _switch(String title, String? subtitle, bool value, ValueChanged<bool> onChanged, {IconData? icon}) =>
      SwitchListTile(
        secondary: icon == null ? null : Icon(icon),
        title: Text(title),
        subtitle: subtitle == null ? null : Text(subtitle),
        value: value,
        onChanged: onChanged,
      );

  Widget _choices<T>(
    String title,
    String? subtitle,
    List<(T, String)> items,
    T selected,
    ValueChanged<T> onSelected, {
    IconData? icon,
  }) => ListTile(
    leading: icon == null ? null : Icon(icon),
    title: Text(title),
    subtitle: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (subtitle != null) Padding(padding: const EdgeInsets.only(bottom: 6), child: Text(subtitle)),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            for (final (v, label) in items)
              ChoiceChip(label: Text(label), selected: v == selected, onSelected: (_) => onSelected(v)),
          ],
        ),
      ],
    ),
  );

  /// Where the film can be stopped from outside the player: lock screen and headphones, or media keys and the panel by
  /// the volume of Windows.
  Widget _mediaControls(bool windows) => _choices<LockControls>(
    windows ? 'Phím media và bảng âm lượng' : 'Điều khiển ngoài màn hình khoá',
    windows
        ? 'Phím ▶ ⏸ trên bàn phím, nút tai nghe và bảng hiện ra khi chỉnh âm lượng điều khiển được phim. Ẩn tên phim: '
              'bảng đó không cho biết bạn đang xem gì.'
        : 'Khoá máy hay rời app thì phim dừng; bấm ▶ ngoài màn hình khoá hoặc trên tai nghe thì phát tiếp tiếng, mở app '
              'là có hình lại. Ẩn tên phim: người khác nhìn màn hình khoá không biết bạn đang xem gì.',
    [for (final v in LockControls.values) (v, v.label)],
    PlayerSettings.lockControls,
    (v) {
      _set(() => PlayerSettings.lockControls = v);
      MediaControls.refresh();
    },
    icon: windows ? IconsaxPlusLinear.keyboard : IconsaxPlusLinear.lock_1,
  );

  @override
  Widget build(BuildContext context) {
    final os = widget.os ?? Platform.operatingSystem;
    final windows = os == 'windows', android = os == 'android', ios = os == 'ios';
    final touch = android || ios;
    final tv = TvPlaybackPrefs.available;
    final mediaControls = MediaControls.neededOn(os) ? _mediaControls(windows) : null;
    return Scaffold(
      appBar: AppBar(title: const Text('Cài đặt trình phát')),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 32),
        children: [
          _header('Phát'),
          _switch(
            'Tự phát tập kế tiếp',
            'Hết tập thì phát tập sau trong danh sách',
            PlayerSettings.autoNext,
            (v) => _set(() => PlayerSettings.autoNext = v),
            icon: IconsaxPlusLinear.next,
          ),
          _switch(
            'Tự bỏ qua mở đầu / kết phim',
            'Theo mốc đã đánh dấu cho bộ (nút ⋯ trong trình phát), tên chương trong file, hoặc mốc cộng đồng khi khớp với file. Tắt: chỉ hiện nút để bấm',
            PlayerSettings.autoSkip,
            (v) => _set(() => PlayerSettings.autoSkip = v),
            icon: IconsaxPlusLinear.forward,
          ),
          _choices(
            'Hỏi "Bạn vẫn đang xem chứ?"',
            'Trước khi tự sang tập kế, nếu đã lâu không chạm vào máy',
            [for (final h in PlayerSettings.askChoices) (h, h == 0 ? 'Không hỏi' : 'Sau $h giờ')],
            PlayerSettings.askAfterHours,
            (v) => _set(() => PlayerSettings.askAfterHours = v),
            icon: IconsaxPlusLinear.moon,
          ),
          _choices(
            'Tua lùi',
            'Nút tua lùi, phím ◀ / J, remote',
            [for (final s in PlayerSettings.seekChoices) (s, '$s giây')],
            PlayerSettings.seekBack,
            (v) => _set(() => PlayerSettings.seekBack = v),
            icon: IconsaxPlusLinear.backward_10_seconds,
          ),
          _choices(
            'Tua tới',
            'Nút tua tới, phím L, nút tua nhanh của remote',
            [for (final s in PlayerSettings.seekChoices) (s, '$s giây')],
            PlayerSettings.seekForward,
            (v) => _set(() => PlayerSettings.seekForward = v),
            icon: IconsaxPlusLinear.forward_10_seconds,
          ),
          _choices(
            'Bộ đệm',
            'Lượng phim tải trước. Lớn hơn: ít dừng chờ mạng nhưng tốn RAM (TV box ít RAM nên để Tự động).',
            [for (final mb in PlayerSettings.bufferChoices) (mb, mb == 0 ? 'Tự động' : '$mb MB')],
            PlayerSettings.bufferMb,
            (v) => _set(() => PlayerSettings.bufferMb = v),
            icon: IconsaxPlusLinear.cpu,
          ),
          if (!touch) ?mediaControls,
          if (!isTvDevice && !ios) ...[
            _header('Phát lên TV'),
            _switch(
              'Phát lên TV qua DLNA',
              'Hiện nút chiếu trong trình phát: gửi phim sang TV LG / Samsung / Sony… cùng Wi-Fi, không cần cài gì lên TV. '
                  'TV đời cũ có thể cần điện thoại chuyển tiếp phim (giữ máy cùng Wi-Fi), hoặc không phát được 4K / HDR.',
              PlayerSettings.dlnaCast,
              (v) => _set(() => PlayerSettings.dlnaCast = v),
              icon: IconsaxPlusLinear.screenmirroring,
            ),
          ],
          _header('Ghi nhớ khi mở lại'),
          if (touch)
            _switch(
              'Nhớ độ sáng',
              'Mức sáng đã vuốt (nửa trái màn hình) được dùng lại lần sau; thoát trình phát thì trả lại độ sáng hệ thống',
              PlayerSettings.rememberBrightness,
              (v) => _set(() => PlayerSettings.rememberBrightness = v),
              icon: IconsaxPlusLinear.sun_1,
            ),
          _switch(
            'Nhớ âm lượng',
            'Âm lượng của trình phát (thanh âm lượng, phím ↑ ↓). Âm lượng hệ thống của điện thoại vốn tự giữ',
            PlayerSettings.rememberVolume,
            (v) => _set(() => PlayerSettings.rememberVolume = v),
            icon: IconsaxPlusLinear.volume_high,
          ),
          _switch(
            'Nhớ tốc độ phát',
            'Tốc độ đã chọn (0,5× – 2×) dùng lại cho phim sau',
            PlayerSettings.rememberRate,
            (v) => _set(() => PlayerSettings.rememberRate = v),
            icon: IconsaxPlusLinear.timer_1,
          ),
          _header('Ngôn ngữ'),
          _choices(
            'Âm thanh ưu tiên',
            'Khi file có nhiều rãnh âm thanh',
            PlayerSettings.langChoices,
            PlayerSettings.audioLang,
            (v) => _set(() => PlayerSettings.audioLang = v),
            icon: IconsaxPlusLinear.audio_square,
          ),
          _choices(
            'Phụ đề ưu tiên',
            'Phụ đề trong file được bật theo ngôn ngữ này',
            PlayerSettings.langChoices,
            PlayerSettings.subLang,
            (v) => _set(() => PlayerSettings.subLang = v),
            icon: IconsaxPlusLinear.subtitle,
          ),
          _header('Phụ đề'),
          ListTile(
            leading: const Icon(IconsaxPlusLinear.text),
            title: const Text('Kiểu chữ phụ đề'),
            subtitle: Text(
              'Cỡ ${(SubtitleStyle.current.scale * 100).round()}%'
              '${SubtitleStyle.current.bold ? ' · đậm' : ''}${SubtitleStyle.current.box ? ' · nền tối' : ''}',
            ),
            trailing: const Icon(IconsaxPlusLinear.arrow_right_3),
            onTap: () async {
              await showSubtitleStyleSheet(context, widget.player);
              if (mounted) setState(() {});
            },
          ),
          if (touch && !tv) ...[
            _header('Cử chỉ'),
            _switch(
              'Chạm đúp để tua',
              'Chạm đúp bên trái / phải để tua, giữa để tạm dừng',
              PlayerSettings.doubleTapSeek,
              (v) => _set(() => PlayerSettings.doubleTapSeek = v),
              icon: IconsaxPlusLinear.finger_scan,
            ),
            _switch(
              'Vuốt chỉnh độ sáng / âm lượng',
              'Vuốt dọc nửa trái: độ sáng, nửa phải: âm lượng',
              PlayerSettings.swipeGestures,
              (v) => _set(() => PlayerSettings.swipeGestures = v),
              icon: IconsaxPlusLinear.sun_1,
            ),
            _switch(
              'Vuốt ngang để tua',
              'Thả tay mới nhảy tới chỗ đã chọn',
              PlayerSettings.swipeSeek,
              (v) => _set(() => PlayerSettings.swipeSeek = v),
              icon: IconsaxPlusLinear.forward,
            ),
            _switch(
              'Giữ tay để chạy 2×',
              'Thả ra thì về tốc độ cũ',
              PlayerSettings.holdSpeed,
              (v) => _set(() => PlayerSettings.holdSpeed = v),
              icon: IconsaxPlusLinear.timer_1,
            ),
            if (android)
              _switch(
                'Khớp tần số màn hình',
                'Màn 90 / 120 Hz: xin tần số hợp với phim (24 fps → 120 Hz) khi phát, tránh giật đều khi máy tự hạ về 60 Hz',
                PlayerSettings.phoneFrameRate,
                (v) => _set(() => PlayerSettings.phoneFrameRate = v),
                icon: IconsaxPlusLinear.monitor,
              ),
            if (android && !tv)
              _switch(
                'Tương thích giải mã',
                'Nên để bật. Tắt (thử nghiệm): hình đi thẳng từ chip giải mã sang GPU, phim 4K có thể mượt hơn, nhưng có phim '
                    'sai màu hoặc không lên hình. Áp dụng từ phim tiếp theo.',
                TvPlaybackPrefs.compat,
                (v) async {
                  await TvPlaybackPrefs.setCompat(v);
                  await PlayerHost.applyDecodeMode();
                  setState(() {});
                },
                icon: IconsaxPlusLinear.cpu_setting,
              ),
            if (Pip.available)
              _switch(
                'Hình trong hình (PiP)',
                ios
                    ? 'Đang xem mà về Màn hình chính thì phim thu thành cửa sổ nhỏ. Không thấy cửa sổ thì bật mục tự động '
                          'bắt đầu trong Cài đặt iOS → Cài đặt chung → Hình trong hình'
                    : 'Đang xem mà bấm Home thì phim thu thành cửa sổ nhỏ',
                PlayerSettings.autoPip,
                (v) => _set(() => PlayerSettings.autoPip = v),
                icon: IconsaxPlusLinear.screenmirroring,
              ),
            ?mediaControls,
            if (EpisodeNews.available)
              _switch(
                'Báo tập mới',
                'Bộ đang theo dõi hoặc xem gần đây có tập mới trong kho thì máy hiện thông báo, kể cả khi app đang đóng. Hỏi '
                    'máy chủ vài giờ một lần.',
                EpisodeNews.on,
                (v) async {
                  await EpisodeNews.setOn(v);
                  if (mounted) setState(() {});
                },
                icon: IconsaxPlusLinear.notification,
              ),
          ],
          if (tv) ...[
            _header('TV'),
            _choices(
              'Trình phát',
              'Media3: giải mã thẳng ra màn hình, mượt trên box yếu. mpv: dùng khi Media3 không phát được.',
              const [(true, 'Media3'), (false, 'mpv')],
              TvPlaybackPrefs.nativePlayer,
              (v) async {
                await TvPlaybackPrefs.setNativePlayer(v);
                setState(() {});
              },
              icon: IconsaxPlusLinear.video_play,
            ),
            if (TvPlaybackPrefs.nativePlayer)
              _switch(
                'Tunneling',
                'Chip TV tự đồng bộ hình và tiếng. Thử khi vẫn giật; tắt nếu mất hình / tiếng.',
                TvPlaybackPrefs.tunneling,
                (v) async {
                  await TvPlaybackPrefs.setTunneling(v);
                  setState(() {});
                },
                icon: IconsaxPlusLinear.flash,
              ),
            _switch(
              'Khớp tần số màn hình',
              'Màn hình chuyển theo phim (24 / 25 / 30 Hz); có thể tối khoảng 1 giây',
              TvPlaybackPrefs.matchFrameRate,
              (v) async {
                await TvPlaybackPrefs.setMatchFrameRate(v);
                setState(() {});
              },
              icon: IconsaxPlusLinear.monitor,
            ),
            if (!TvPlaybackPrefs.nativePlayer)
              _switch(
                'Tương thích (mpv)',
                'Chép từng khung hình; dùng khi phim không lên hình. Áp dụng từ phim tiếp theo.',
                TvPlaybackPrefs.compat,
                (v) async {
                  await TvPlaybackPrefs.setCompat(v);
                  await PlayerHost.applyDecodeMode();
                  setState(() {});
                },
                icon: IconsaxPlusLinear.cpu_setting,
              ),
          ],
          if (windows) ...[
            _header('Thử nghiệm'),
            _switch(
              'Xem nhiều ô',
              'Nút ▦ Ô trên trang phim: chọn 2–4 video rồi phát cùng lúc, chia đều màn hình. Bật xong tải lại trang (menu → Tải lại trang). Trên trang: Ctrl+Shift+M bật / tắt nhanh.',
              PlayerSettings.multiView,
              (v) => _set(() => PlayerSettings.multiView = v),
              icon: IconsaxPlusLinear.element_3,
            ),
          ],
          if (android || windows || os == 'linux' || MpvLibrary.hasNext) ...[
            _header('Hình ảnh (mpv)'),
            if (PictureSession.canSharpen)
              _choices<Sharpen>(
                'Làm nét hình',
                'Cho mọi phim chưa chọn riêng (đổi riêng từng bộ: nút ⋯ trong trình phát). Phim thường: phóng hình đúng cỡ màn hình. '
                    'Hoạt hình: thêm Anime4K cho phim từ Full HD trở xuống, càng mạnh càng cần card đồ hoạ khoẻ.',
                [for (final v in Sharpen.values) (v, v.label)],
                PlayerSettings.sharpen,
                (v) => _set(() => PlayerSettings.sharpen = v),
                icon: IconsaxPlusLinear.magicpen,
              ),
            _choices<VideoRenderer>(
              'Bộ kết xuất video',
              ios
                  ? 'Tự động: chip giải mã rồi iOS hiện thẳng lên màn hình và cửa sổ nhỏ (PiP), HDR giữ nguyên; phim Dolby '
                        'Vision profile 5 tự chuyển sang GPU Next. GPU Next: mpv vẽ mọi phim bằng Metal, không có cửa sổ nhỏ. '
                        'GPU cũ: như các bản trước, dùng khi hai cách kia lỗi. Áp dụng khi mở lại app.'
                  : android
                  ? 'Tự động: phim thường dùng GPU cũ (nhẹ); phim HDR / Dolby Vision tự chuyển sang GPU Next (libplacebo, '
                        'ánh xạ tông và chuyển đổi Dolby Vision đúng chuẩn). Áp dụng khi mở lại app. Không áp dụng cho Media3.'
                  : 'Tự động: GPU Next (libplacebo, ánh xạ tông HDR và chuyển đổi Dolby Vision đúng chuẩn) khi bản libmpv hỗ trợ, '
                        'nếu không thì GPU cũ — lý do ghi trong chẩn đoán. Áp dụng khi mở lại app. Không áp dụng cho Media3.',
              [for (final v in VideoRenderer.values) (v, v.label)],
              PlayerSettings.renderer,
              (v) => _set(() {
                PlayerSettings.renderer = v;
                if (v == VideoRenderer.gpuNext || ios) PlayerSettings.gpuNextFailed = false;
                if (ios) {
                  PlayerSettings.nextDied = 0;
                  unawaited(PlayerSettings.saveNextDied());
                }
              }),
              icon: IconsaxPlusLinear.video_square,
            ),
          ],
          _header('Chẩn đoán'),
          _switch(
            'Hiện thông tin chẩn đoán',
            'Góc trên trình phát: trình phát đang dùng, bộ giải mã, khung hình rơi, bộ đệm, tốc độ tải, RAM. '
                'Dùng khi phim giật / không lên hình; phím tắt D.',
            PlayerSettings.debugOverlay,
            (v) => _set(() => PlayerSettings.debugOverlay = v),
            icon: IconsaxPlusLinear.code,
          ),
          if (!touch || isTvDevice) ...[_header('Phím tắt'), const _Shortcuts()],
          _header('Giới thiệu'),
          ListTile(
            leading: const Icon(IconsaxPlusLinear.info_circle),
            title: const Text('TorBox STRM'),
            subtitle: Text(_version.isEmpty ? '' : 'Phiên bản $_version · trình phát mpv${tv ? ' / Media3' : ''}'),
          ),
        ],
      ),
    );
  }
}

class _Shortcuts extends StatelessWidget {
  const _Shortcuts();

  static const _keys = [
    ('Space / K', 'Phát / tạm dừng'),
    ('← →', 'Tua 5 giây'),
    ('J / L', 'Tua lùi / tới (theo cài đặt)'),
    ('↑ ↓', 'Âm lượng'),
    ('M', 'Tắt / bật tiếng'),
    ('F / F11', 'Toàn màn hình'),
    ('N / P', 'Tập sau / trước'),
    ('PgUp / PgDn', 'Chương trước / sau'),
    ('Z / X', 'Lệch phụ đề −/+ 100 ms'),
    ('S / V', 'Ẩn / hiện phụ đề'),
    ('0 – 9', 'Nhảy tới 0 % – 90 % phim'),
    ('D', 'Bật / tắt thông tin chẩn đoán'),
    ('Esc', 'Thoát toàn màn hình / đóng'),
  ];

  @override
  Widget build(BuildContext context) {
    final mono = Theme.of(context).textTheme.labelLarge;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Column(
        children: [
          for (final (k, what) in _keys)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                children: [
                  SizedBox(width: 120, child: Text(k, style: mono)),
                  Expanded(child: Text(what)),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
