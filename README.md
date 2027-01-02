# TorBox STRM app

App native cho [TorBox STRM](https://github.com/Optimism-Bliss/Torbox-Strm) trên **Android, Android TV, Windows, Linux và iOS / iPadOS** (IPA chưa ký). Người dùng quét hoặc dán mã máy chủ (hoặc nhập địa chỉ), đăng nhập và duyệt thư viện ngay trên giao diện web của TorBox STRM trong app. Bấm ▶ sẽ mở trình phát native dùng **libmpv** (`media_kit`, cùng bản fork mà [Fladder](https://github.com/DonutWare/Fladder) dùng; Android TV dùng **Media3**), với giao diện điều khiển theo phong cách Fladder. Video đi thẳng từ TorBox CDN tới thiết bị và được giải mã tại chỗ. Không cần Jellyfin, không chuyển mã trên VPS.

## Luồng hoạt động

```
Màn hình kết nối ──GET /health──▶ máy chủ TorBox STRM
        │
        ▼
WebView (giao diện web, đăng nhập bằng cookie của server)
        │  window.webviewAll.callHandler('torboxStrm', {type:'play', …})
        │  (chỉ origin của máy chủ đã cấu hình, chỉ main frame)
        ▼
Player (libmpv) ──/s/<key>.<ext>──▶ server ──302──▶ TorBox CDN
        │
        └─ TorBoxStrmBridge.event({type:'progress'|'closed'}) ──▶ trang web ──▶ /api/progress
```

- App **không** giữ mật khẩu hay cookie. Đăng nhập, tiến độ xem và phụ đề đều đi qua trang web.
- App chỉ mở link phát ổn định `/s/<key>.<ext>` (thư viện) hoặc `/x/<key>.<ext>` (nguồn addon). Mọi URL khác đều bị từ chối (xem `lib/bridge.dart` và `test/bridge_test.dart`).
- Khi link CDN hết hạn hoặc mạng chập chờn, player mở lại link ổn định ở đúng vị trí đang xem (tự thử 2 lần, sau đó hiện nút "Thử lại").

Phía server cần TorBox STRM `1.7.0-dev.5` trở lên (có cầu nối trình phát trong app và logo TMDB). Với server cũ, app vẫn duyệt được thư viện nhưng nút ▶ vẫn dùng player ngoài. Dịch phụ đề khi xem và tự khớp thời gian phụ đề cần server `2.5.x`.

## Kết nối

- **Mã máy chủ**: quản trị viên lấy mã `TBS1-…` hoặc mã QR trên trang web; app quét bằng camera hoặc dán mã, không cần gõ địa chỉ.
- **Thiết bị không có bàn phím** (TV, TV box): màn hình hiện mã và QR, duyệt đăng nhập từ điện thoại bằng một lần chạm.
- Lần mở đầu app hỏi vai trò thiết bị: điện thoại / máy tính, hoặc TV.

App tự kiểm tra bản mới trên GitHub Releases của repo này (menu ⋯ / nút Back ở trang đầu → **Kiểm tra cập nhật**).

## Trình phát

- Điều khiển kiểu Fladder: dải mờ trên/dưới, "Kết thúc lúc …", nhãn chất lượng như trên poster (4K DOLBY VISION / HDR10+ / HDR10, codec, TrueHD ATMOS / DTS:X), thanh tiến độ có phần đã tải, nút ±10/30 giây, tập trước/sau, âm lượng, toàn màn hình.
- Chọn audio/phụ đề (track nhúng và phụ đề từ server), chỉnh độ trễ và cỡ chữ phụ đề. libass vẽ mọi định dạng phụ đề, kể cả ASS có style. Phụ đề tự đẩy lên khi bảng điều khiển hiện.
- Desktop: click để phát/dừng, double-click để toàn màn hình. Phím: Space/K, ←/→ ±5 s, J/L −10/+30 s, ↑/↓ âm lượng, M tắt tiếng, F/F11 toàn màn hình, N/P tập sau/trước, Esc thoát.
- Cảm ứng: chạm để hiện/ẩn điều khiển, chạm đúp trái/phải để tua ±10 s, vuốt ngang để tua, giữ tay để chạy 2×, khoá màn hình.
- Làm nét hình trên máy tính (mpv phóng đúng cỡ màn hình, tuỳ chọn thêm [Anime4K](https://github.com/bloc97/Anime4K), MIT) và chỉnh sáng / tương phản / màu, nhớ riêng theo bộ.
- Nút ⋯: hẹn giờ tắt, đánh dấu mở đầu / kết phim cho cả bộ, rõ lời thoại, chỉnh lệch tiếng. Nút "Bỏ qua mở đầu" tự hiện khi file có tên chương, bộ đã có mốc đánh dấu (lưu trên máy chủ, dùng chung mọi thiết bị) hoặc có mốc cộng đồng (TheIntroDB).
- Hộp "Thông tin phát" hiện container, codec, pixel format, màu/HDR, giải mã phần cứng. Dùng nó khi kiểm thử trên thiết bị thật.
- Phát trên TV: app trên Android TV hiện mã QR; điện thoại quét để kết nối, rồi chọn "Phát trên TV" khi bấm ▶. TV phát thẳng từ server, điện thoại làm điều khiển (tua, đổi tập, âm thanh, phụ đề, gõ chữ). TV chỉ nhận phim từ điện thoại, không duyệt thư viện trên TV. Remote TV: ◀ ▶ tua, OK phát/dừng, Back thoát.
- Phát lên TV qua **DLNA** (tuỳ chọn, mặc định tắt; bật ở Cài đặt trình phát → Phát lên TV): tìm TV trong mạng nhà, chỉnh âm lượng và phụ đề trên TV. TV không phát được bản đang chọn thì app đề xuất bản khác. Chi tiết: [`docs/dlna.md`](docs/dlna.md).
- Tự chuyển tập kế khi hết tập. Tiến độ được gửi thẳng về máy chủ, có hàng chờ khi mất mạng.
- Điều khiển ngoài màn hình khoá, trong thông báo và bằng nút tai nghe (Android, iPhone / iPad); bằng phím media và bảng cạnh thanh âm lượng (Windows): dừng / phát, tua, đổi tập. Trên điện thoại, phát từ ngoài thì chỉ có tiếng, mở app là có hình lại; có thể ẩn tên phim.
- **Báo tập mới** (Android, iPhone / iPad): bộ đang theo dõi hoặc xem gần đây có tập mới trong kho thì điện thoại hiện thông báo, kể cả khi app đóng. Cần máy chủ từ 2.6.0.
- Nhớ tiếng và phụ đề đã chọn theo từng bộ; nhớ độ sáng, âm lượng và tốc độ giữa các lần mở.
- Chương phim, hình trong hình (PiP) trên Android và iPhone / iPad (iOS 15 trở lên; phần iOS mới chạy trên máy ảo, chưa thử trên máy thật), khớp tần số quét màn hình với phim, ba kiểu khung hình (vừa / lấp đầy / kéo giãn) kèm phóng to và kéo hình trên màn cảm ứng.

### Phụ đề

- Phụ đề trong file, phụ đề kèm torrent, phụ đề do máy chủ tìm online; kiểu chữ, phông hợp tiếng Việt, nền chữ ba mức, vị trí hạ xuống viền đen.
- **Dịch khi xem bằng AI**: nút *Dịch* trong bảng phụ đề, bản dịch nạp dần từ máy chủ và vẫn chạy tiếp khi tắt phim. Lỗi hiện lý do kèm nút *Thử lại*. Quản trị viên bật tính năng này trên máy chủ.
- **Khớp theo câu đang nghe**: bấm lúc nghe một câu, chọn câu đó trong phụ đề, app tự tính độ lệch. Phụ đề nằm trong file phim thì chọn trong các câu quanh đoạn đang xem; phụ đề dạng hình (PGS) không dùng được.
- Độ lệch đã chỉnh được nhớ theo phim và phụ đề, mở lại là khớp sẵn.
- **Tự khớp thời gian** phụ đề lệch; độ trễ chỉnh tay bằng thanh kéo ±10 giây hoặc nhập số.

### Bộ kết xuất, HDR và Dolby Vision

- Chọn bộ kết xuất: **Tự động** (phim thường dùng GPU cũ, HDR10 / HLG / Dolby Vision bật GPU Next cho riêng file đó), **GPU Next**, hoặc **GPU cũ**.
- Android dùng libmpv tự dựng ([libmpv-android-gpunext](https://github.com/Optimism-Bliss/libmpv-android-gpunext): mpv 0.42, FFmpeg 9.1, libplacebo) để Dolby Vision profile 5 ra đúng màu.
- iOS: **Tự động** dùng libmpv mới (mpv 0.42, `tool/ios_mpv`): chip giải mã rồi iOS hiện thẳng lên màn hình và cửa sổ PiP, HDR10 / HLG giữ nguyên; Dolby Vision profile 5 và phim đã chỉnh màu do **GPU Next** (libplacebo trên Metal) vẽ, các phim đó không có PiP. **GPU cũ** là libmpv của media-kit như trước (SDR). Libmpv mới lỗi thì app tự về GPU cũ. Phần này chưa thử trên máy thật.
- Nguyên nhân, đường phát và giới hạn: [`docs/hdr-dolby-vision.md`](docs/hdr-dolby-vision.md), [`docs/gpu-next-migration.md`](docs/gpu-next-migration.md).

## Tải về xem không cần mạng

Tải phim về máy kèm phụ đề, có hàng đợi và tải tiếp khi đứt mạng; màn hình *Phim đã tải*. Trên Android việc tải chạy nền bằng DownloadManager, vẫn tải khi tắt app.

## Build

Flutter 3.50.1 (stable).

```sh
flutter pub get
flutter analyze && flutter test

# Linux: cần clang cmake ninja-build pkg-config libgtk-3-dev libwebkit2gtk-4.1-dev libmpv-dev
flutter build linux --release
# Windows (trên Windows)
flutter build windows --release
# Android
flutter build apk --release --split-per-abi
```

GitHub Actions (`.github/workflows/build.yml`) build cả Linux x64/arm64, Windows x64 và Android; chạy tay thì chọn được nền tảng. iOS dựng ở workflow riêng (`.github/workflows/ios.yml`) và gắn IPA chưa ký vào cùng bản phát hành. Khi đẩy tag `v*`, workflow tạo GitHub Release kèm `SHA256SUMS.txt`; tag `dev-*` là bản thử (pre-release), trình cập nhật trong app bỏ qua. APK được ký bằng khoá release nếu repo có các secret `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD`; nếu không có thì ký bằng khoá debug.

## Mã nguồn

| Đường dẫn | Nội dung |
| --- | --- |
| `lib/bridge.dart` | Hợp đồng lệnh giữa web và app, kiểm tra URL |
| `lib/screens/connect_screen.dart`, `lib/connect_code.dart` | Kết nối bằng mã máy chủ hoặc địa chỉ |
| `lib/screens/qr_scan_screen.dart`, `lib/screens/role_screen.dart` | Quét QR, chọn vai trò thiết bị |
| `lib/screens/browser_screen.dart` | WebView, cầu nối JS (giới hạn theo origin), chặn điều hướng ra ngoài |
| `lib/player/playback_controller.dart` | Lõi phát: libmpv dùng chung (`PlayerHost`), mở/thử lại, track, tiến độ |
| `lib/player/player_screen.dart` | Màn hình phát và điều khiển kiểu Fladder |
| `lib/player/widgets/` | Thanh tiến độ, bảng chọn track, hộp thông tin |
| `lib/player/media3_player.dart` | Trình phát Media3 cho Android TV |
| `lib/player/hdr/` | Chọn đường phát HDR10 / Dolby Vision, đọc cấu hình DV từ container |
| `lib/player/watch_sync.dart` | Gửi tiến độ về máy chủ, hàng chờ khi mất mạng |
| `lib/cast/` | Phát lên TV qua DLNA |
| `lib/download/` | Tải về xem không cần mạng |
| `lib/update/` | Kiểm tra và cài bản mới từ GitHub Releases |
| `lib/tv/` | Phát trên TV: ghép đôi bằng QR, máy chủ LAN trên TV, điều khiển từ điện thoại |
| `third_party/` | Bản `media_kit` (MIT) từ fork DonutWare đưa thẳng vào repo; `media_kit_video` có vá phần dọn EGL trên Linux (xem `docs/HANDOFF.md`) |

Thông tin bàn giao, kết quả kiểm thử và các việc làm sau nằm trong [`docs/HANDOFF.md`](docs/HANDOFF.md).

## Bên thứ ba

- [media_kit](https://github.com/media-kit/media-kit) / [DonutWare fork](https://github.com/DonutWare/media-kit): MIT. libmpv/FFmpeg đi kèm theo giấy phép LGPL/GPL của bản build tương ứng.
- [webview_all](https://pub.dev/packages/webview_all): MIT.
- [desktop_webview_window](https://pub.dev/packages/desktop_webview_window): Apache-2.0 (cửa sổ web riêng trên Windows).
- [qr_flutter](https://pub.dev/packages/qr_flutter): BSD-3-Clause (mã QR trên TV).
- [mobile_scanner](https://pub.dev/packages/mobile_scanner): BSD-3-Clause (quét QR trong app).
- Phông Be Vietnam Pro, Noto Sans, Roboto (SIL OFL 1.1) và Droid Sans Fallback (Apache 2.0).
- Giao diện player tham khảo bố cục của Fladder (GPLv3).

## Giấy phép

GPL-3.0, xem [`LICENSE`](LICENSE). Mã trong `third_party/` giữ giấy phép MIT gốc.
