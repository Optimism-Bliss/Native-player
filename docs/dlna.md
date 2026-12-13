# Phát lên TV qua DLNA (UPnP AV)

Nút **Phát lên TV** trong trình phát (điện thoại Android, Windows, Linux) gửi phim đang xem, đúng vị trí, sang TV
cùng mạng. Không cần cài gì lên TV và không cần trình duyệt, nên vẫn dùng được sau khi máy chủ đóng web
(chế độ chỉ app).

Mã nguồn: `lib/cast/dlna/` (`ssdp.dart`, `device.dart`, `avtransport.dart`, `relay.dart`, `subtitle_srt.dart`,
`session.dart`), giao diện `lib/cast/dlna_ui.dart`, nút ở `player_screen.dart`. Khoá multicast Android:
`MainActivity.kt` (`multicastLock`).

## 1. Cách chạy

```
App (điện thoại / máy tính)                    TV (DLNA Media Renderer)
 1. SSDP M-SEARCH 239.255.255.250:1900  ─────►  trả LOCATION
 2. GET mô tả thiết bị (XML)            ─────►  AVTransport controlURL
 3. SetAVTransportURI(link, DIDL) + Play ────►  TV tự tải link và phát (giải mã phần cứng của TV)
 4. 2 s / lần: GetTransportInfo + GetPositionInfo → thanh tiến độ, gửi "Xem tiếp" về máy chủ
```

**Hai đường phát:**

| Đường | Khi nào | Điện thoại phải mở app? |
|---|---|---|
| **Trực tiếp**: TV tải thẳng link `/s/…` (có chữ ký) từ máy chủ / CDN | Mặc định, thử trước | Không (chỉ để điều khiển và ghi tiến độ) |
| **Relay**: app mở cổng HTTP trong mạng nhà, chuyển tiếp từng đoạn (Range) từ máy chủ, thêm header DLNA | TV không bắt đầu phát trong 10 s (HTTPS, chuyển hướng 302, thiếu header), hoặc khi có phụ đề | Có. Màn điều khiển nói rõ |

Relay chỉ trả lời địa chỉ IP của TV đã chọn, đường dẫn là mã ngẫu nhiên, đóng khi thoát màn điều khiển.

## 2. Tương thích (nghiên cứu, chưa thử hết trên máy thật)

### 2.1 Thiết bị có / không có DLNA Renderer sẵn

| Nền tảng | Renderer sẵn | Ghi chú |
|---|---|---|
| **Samsung Tizen** (2016+) | Có (AllShare / "Screen Mirroring" DMR) | Đòi header DLNA (`contentFeatures.dlna.org`), nhận phụ đề qua `sec:CaptionInfoEx` và header `CaptionInfo.sec` (relay có cả hai). Một số đời cần bật "Truy cập thiết bị" / cho phép thiết bị trong Kết nối thiết bị ngoài |
| **LG webOS** | Có (DLNA DMR, tên dạng `[LG] webOS TV …`) | Nhận phụ đề qua `res` `text/srt` (relay cung cấp); đời cũ chỉ nhận SRT cùng tên trên máy chủ DLNA. Cần bật "LG Connect Apps" / chia sẻ trên một số đời |
| **Sony Bravia** (Android TV) | Có (app Sony "Media Renderer") | Tương thích tốt, SRT qua `res` |
| **Android TV / Google TV** thường (Mi Box, onn, Chromecast with Google TV, TCL/Hisense Google TV) | **Không** | Dùng chính app TorBox STRM bản TV (đầy đủ hơn), hoặc cài BubbleUPnP / Kodi / VLC để làm renderer |
| **TCL / Hisense VIDAA, Philips, Panasonic** | Đa số có | Panasonic đọc `pv:subtitleFileUri` (đã gửi) |
| **Xiaomi Mi TV (PatchWall)** | Thường có ("Mi Cast" / DLNA) | |
| **Fire TV, Apple TV, Roku** | Không | Apple TV chỉ AirPlay; Roku có "Play on Roku" hạn chế |
| **Kodi, BubbleUPnP Renderer** (app cài thêm) | Có (Kodi: bật "Cho phép điều khiển qua UPnP") | Dùng được trên mọi Android TV / máy tính để thử |

### 2.2 Container / codec

TV tự giải mã bằng phần cứng; khả năng phụ thuộc chip và năm sản xuất:

| | TV đời mới (2018+) | TV đời cũ (2012–2017) |
|---|---|---|
| MP4 / MKV, H.264 | Hầu như mọi máy | Hầu như mọi máy |
| HEVC 8/10 bit, 4K | Có | Đa số TV 4K có; TV FHD thường không |
| HDR10 / HLG | Có (TV HDR) | Hạn chế |
| Dolby Vision trong MKV / MP4 | LG (2017+), Samsung **không** Dolby Vision (chỉ HDR10+) → phát lớp nền HDR10 (P7/P8) hoặc sai màu (P5) | Không |
| AV1 | TV 2021+ | Không |
| Âm thanh AAC / AC3 / EAC3 | Có | Có |
| DTS / TrueHD | Tuỳ hãng (Samsung 2018–2022 bỏ DTS) | Tuỳ hãng |
| MKV qua DLNA | Đa số; vài TV đời cũ chỉ nhận MKV từ USB | MIME `video/x-matroska` (một số nhận `video/x-mkv`) |

### 2.3 Phụ đề

TV không vẽ được ASS (hiệu ứng, vị trí). App lấy phụ đề của file đang phát, đổi WebVTT / ASS sang **SRT**
(`subtitle_srt.dart`: giữ chữ và thời gian, bỏ kiểu chữ, bỏ hình vẽ `\p1`) và báo cho TV theo mọi cách đã biết.
Phụ đề nhúng trong MKV: TV tự xử lý (đa số đọc được SRT/ASS nhúng dạng chữ; PGS tuỳ máy).

### 2.4 HTTP / HTTPS / chuyển hướng

- Nhiều TV **không mở được HTTPS** (kho chứng chỉ cũ, TLS 1.3, SNI) và một số **không đi theo 302** → đường relay.
- Link có chữ ký theo tài khoản (`playlink.rs`) nằm ngay trong URL: TV không cần cookie / header, nên vẫn đúng
  khi máy chủ đóng web (chế độ chỉ app).
- Mạng khách / "AP isolation" chặn thiết bị thấy nhau: không tìm thấy TV (màn chọn TV hướng dẫn).

## 3. Phương án dự phòng khi TV không phát được

Theo thứ tự đã làm / sẽ làm:

1. **Đã làm:** trực tiếp → relay (HTTP thường, có header DLNA, Range).
2. **Đã làm:** phụ đề luôn qua relay dạng SRT.
3. **Sẽ làm (bước sau):** báo lỗi rõ và gợi ý **Đổi bản / nguồn**: chọn bản MP4 / H.264 / không Dolby Vision
   (dùng lại `hdr/alt_pick.dart` + danh sách bản thay thế của máy chủ).
4. **Sẽ làm (nếu cần):** máy chủ **remux** sang MPEG-TS / MP4 khi chỉ container không hợp (không mã hoá lại,
   ít tốn CPU); **chuyển mã** (transcode) chỉ là tuỳ chọn cuối vì tốn CPU máy chủ.

## 4. Giới hạn đã biết

- **iOS:** iOS 14+ chặn multicast nếu app không có quyền `com.apple.developer.networking.multicast` (Apple phải
  duyệt, cần tài khoản nhà phát triển có trả phí). IPA tự ký không có quyền này → nút ẩn trên iOS.
- **Đường relay** cần app mở và máy cùng Wi-Fi suốt lúc xem (Android có thể dừng app khi tắt màn hình lâu).
- Chọn rãnh tiếng / phụ đề nhúng từ app: DLNA không có lệnh chung; chọn trên remote TV.
- Mỗi lần chỉ một TV, một phim (chưa có hàng chờ tập tiếp theo).

## 5. Kiểm thử

| Mức | Nội dung | Kết quả |
|---|---|---|
| Đơn vị | `test/dlna_test.dart`: mô tả thiết bị Samsung / LG (URL tương đối, URLBase, thiết bị lồng), SSDP, thời gian UPnP, MIME, DIDL (XML hợp lệ, escape, phụ đề 4 kiểu), WebVTT / ASS → SRT | 8/8 qua |
| Tích hợp (renderer phần mềm) | `test/dlna_live_test.dart` với **gmediarender** (libupnp + GStreamer) trên LAN: tìm TV, phát trực tiếp, tự tua tới vị trí xem dở, tua, tạm dừng, dừng; lặp lại qua relay | Qua |
| **Chưa thử** | TV Samsung / LG / Sony thật, phụ đề trên TV thật, HTTPS trực tiếp, Android tắt màn hình khi đang relay | Cần thử trên máy thật |

Lỗi tìm ra nhờ renderer phần mềm và đã sửa: libupnp đóng kết nối sau mỗi yêu cầu (tắt keep-alive cho SOAP);
`Seek` cần giờ 2 chữ số (`00:00:30`) — nhiều renderer không hiểu `0:00:30`.

Chạy lại test tích hợp:

```
sudo apt install gmediarender
gmediarender -f TestTV -I <card mạng> --gstout-videopipe "fakesink sync=true" --gstout-audiopipe "fakesink sync=true"
# máy chủ HTTP có Range phục vụ một file thử
DLNA_IT=http://<ip>:<port>/clip.mkv flutter test --run-skipped -t live test/dlna_live_test.dart
```
