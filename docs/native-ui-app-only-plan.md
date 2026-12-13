# Lộ trình bỏ WebView, chuyển sang Native Flutter UI (`feat/native-ui-app-only`)

Nhánh này tách từ `main` (độc lập với nhánh `feat/ios-ksplayer-hdr`) để từng bước loại bỏ `BrowserScreen`, `web_window.dart`, `webview_all*`, `desktop_webview_window` và cầu nối JS `TorBoxStrmBridge`, đưa app sang giao diện Flutter 100% đồng bộ với cơ chế `ACCESS_MODE=app` bên server `Torbox-Strm`.

## Kiến trúc đích phía App

1. **`lib/auth/` & `lib/api/torbox_api.dart`:**
   - Lưu token thiết bị (`Authorization: Bearer <token>`) trong bộ nhớ an toàn của từng hệ điều hành thay cho cookie WebView.
   - `LoginScreen` (User/Password + hỗ trợ QR/mã thiết bị cho Android TV) nối sau `ConnectScreen`.
2. **`DirectApiPageLink` thay cho WebView `PageLink`:**
   - Giữ nguyên `PlaybackController` và hai backend `MpvBackend` (Android/Desktop) + `IosKsBackend` (iOS HDR10/Dolby Vision từ nhánh `feat/ios-ksplayer-hdr`).
   - Đọc danh sách phụ đề (`/api/subs`), tải phụ đề (`/api/subs/get`), tìm phụ đề online (`/api/subs/search`) và đồng bộ tiến độ (`/api/progress`) trực tiếp qua HTTP API.
3. **Port bộ chọn bản video (`verScore` + `decCaps`) sang Dart:**
   - Tính điểm chọn bản trực tiếp trong app dựa trên khả năng phần cứng thật của thiết bị (`hevc`, `av1`, `hdr10`, `dv`, `edr`).
4. **Màn hình Native theo từng pha:**
   - **Pha 1:** `TorboxApiClient`, `AuthStore`, `LoginScreen`, token cho `PlayerScreen` (`/s/{key}` header).
   - **Pha 2:** `HomeScreen`, `LibraryScreen`, `DetailScreen`, bộ chọn bản + `DirectApiPageLink`.
   - **Pha 3:** `DiscoverScreen`, `MyList` / `Follows` / `History`, `ProfileSwitcher`, `DevicesScreen`, TV casting trực tiếp.
   - **Pha 4:** Xóa `browser_screen.dart`, `web_window.dart`, gỡ `webview_all*` và `desktop_webview_window` khỏi `pubspec.yaml`.

Xem tài liệu thiết kế chi tiết đầy đủ (gồm hợp đồng API & `ACCESS_MODE=app` phía server) trong repo `Torbox-Strm/docs/native-ui-app-only-plan.md`.
