# HDR10 / Dolby Vision trong trình phát native

Nhánh `fix/native-player-dolby-vision-hdr10` (từ `dev` 96cc8f1). Chưa gộp `main`; chờ Opus xem lại.

> **Chưa thử trên thiết bị thật.** Máy dựng không có Android SDK, không có màn hình HDR/DV, không có mẫu phim DV.
> Phần Dart có kiểm thử đơn vị (xem "Kiểm thử"). Phần Kotlin chỉ được biên dịch trên CI; hành vi trên máy
> thật nằm ở mục "Cần thử trên máy thật".

## 1. Hai trình phát, hai nguyên nhân

| | Mặc định | Giải mã | Hình ra màn hình |
| --- | --- | --- | --- |
| **libmpv** (media_kit, `libmpv-android-video-build` v1.1.8) | điện thoại, Windows, Linux, TV khi tắt "Media3" | `hwdec=mediacodec,mediacodec-copy` (zero-copy) hoặc `mediacodec-copy` | GL của mpv, **chỉ SDR** |
| **Media3 ExoPlayer 1.11.1** dưới giao diện Flutter trong suốt | Android TV | `MediaCodec` → `SurfaceView` | passthrough tới màn hình (HDR10 / DV do hệ thống) |

Đã kiểm trên file `full-arm64-v8a.jar` của libmpv thực dùng: `-Dgpl=false -Dlibplacebo=disabled -Dvulkan=disabled`,
không có `gpu-next`, không có `dolby-vision-profile` trong `track-list`, không có reshaping DV / IPTPQc2.

### Nguyên nhân gốc

1. **Media3 1.11.1, Dolby Vision profile 7** (androidx/media#3486). `MediaCodecUtil.getAlternativeCodecMimeType`
   chỉ cho lùi về HEVC với `dvhe.04/08` (`DvheDtr`, `DvheSt`), không cho `dvhe.07` (`DvheDtb`). Máy không có
   decoder DV cho profile 7 → `getDecoderInfosSoftMatch` trả về *mọi* decoder `video/dolby-vision` bất kể profile
   → decoder DV của profile khác giải mã luồng P7 → hình xám, HDR nhạt. Upstream đã sửa trên `main`
   (`23f3065`, `70e9447`, có trong 1.12.0-rc01) nhưng 1.11.1 chưa có.
2. **libmpv + zero-copy MediaCodec, HDR10 / lớp nền DV**: ở chế độ zero-copy khung PQ đi thẳng vào texture, bộ
   dựng hình của mpv không thấy `gamma=pq` → không ánh xạ tông → hình nhạt (như mpv-android). `mediacodec-copy`
   cho mpv thấy khung YUV có tham số màu nên ánh xạ tông đúng.
3. **Profile 5 (IPTPQc2)** không có lớp nền: giải mã bằng decoder HEVC thường cho màu xanh/tím. Không có đường
   nào đúng trên libmpv-android (không libplacebo) và Media3 chỉ đúng khi máy có decoder DV.
4. Không có mã nào trong app biết tới DV: `codec()` ở `Media3Host.kt` gộp DV thành "hevc"; không có chẩn đoán HDR.

## 2. Đường phát cũ và mới

Cũ: mở file → decoder do Media3 / mpv chọn → hình (không ai kiểm profile, không ai kiểm màn hình).

Mới:

```
mở file ─► HdrService.preflight
            ├─ caps thiết bị (Kotlin HdrSupport.query): màn hình HDR10/HLG/HDR10+/DV, profile DV của decoder, HEVC Main10
            └─ probe 1 request ≤1 MB: dvcC/dvvC của MKV (BlockAdditionMapping) hoặc MP4 (stsd; moov cuối file thì đọc thêm moov)
          ─► planHdr (lib/player/hdr/hdr_pipeline.dart, thuần Dart, có test)
          ─► blocked? → màn lỗi + "Đổi bản / nguồn"   (P5 không decoder DV)
          ─► mpv: HDR + zero-copy → hwdec=mediacodec-copy
          ─► Media3: gửi `dv` (profile, level, blCompat) cho DvPolicy
sau khi hình lên ─► đọc tín hiệu thật (mpv video-params / Media3 colorInfo) → plan lại (HDR10 không DV chỉ biết lúc này) → log + chẩn đoán
```

Quyết định (bảng ở `planHdr`; Kotlin `DvPolicy.plan` dùng cùng quy tắc):

| Nguồn | Máy / màn hình | Kết quả |
| --- | --- | --- |
| SDR | bất kỳ | chuẩn, không đụng |
| HDR10 / HLG | Media3 + màn hình nhận | **HDR trực tiếp** (PQ, BT.2020, 10 bit, metadata nguyên vẹn) |
| HDR10 / HLG | màn hình SDR (hoặc mpv) | **một** bước ánh xạ tông (Media3: hệ thống; mpv: bộ dựng của mpv); mpv zero-copy → copy |
| DV | decoder DV hỗ trợ profile **và** màn hình nhận DV (hoặc không có lớp nền) | DV native |
| DV P7 / P8.x / P4 / P9 / P10, không native | lớp nền HEVC / AVC / AV1 | phát lớp nền; màu lấy từ compat id nếu container để trống; bỏ EL (ghi trong "Dự phòng") |
| DV P5 hoặc `dv_bl_signal_compatibility_id = 0`, không decoder DV | — | **chặn**, giải thích, "Đổi bản / nguồn"; không coi là HDR10, không "bỏ RPU là xong" |
| DV, thiếu HEVC Main10 | — | chặn, giải thích |
| thiết bị không xác định (Windows, Linux, iOS) | — | `unmanaged`: chỉ mô tả, không đổi hành vi (mpv desktop có thể tự làm DV) |

`dv_bl_signal_compatibility_id` là thứ phân biệt P8.1 (HDR10), P8.2 (SDR), P8.4 (HLG): lấy từ **bản ghi dvcC của
file**, không từ tên file; chuỗi `dvhe.PP.LL` của Media3 không có nó. Không biết → không đoán là HDR10, lớp nền
tự mang tín hiệu (VUI) của nó.

### Media3 (Kotlin)

- `HdrSupport.kt`: `DvPolicy` (quyết định theo `Format`), `DvAwareRenderersFactory`, `DvAwareVideoRenderer`
  (kế thừa `MediaCodecVideoRenderer`, chỉ ghi đè `supportsFormat`, `getDecoderInfos`, `getMediaCodecConfiguration`; với
  định dạng không phải DV gọi thẳng `super` với cùng `Format`, cấu hình builder y hệt `DefaultRenderersFactory`).
- Vì sao không viết lại `Format` ở tầng extractor: `ass-media` thay `MatroskaExtractor` bằng `AssMatroskaExtractor`
  theo `instanceof` trên danh sách extractor, bọc lại sẽ làm mất phụ đề ASS trong MKV.
- Vì sao không nâng Media3 lên 1.12.0-rc01: 948 commit, bản rc, kèm `ass-media` (reflection trên trường riêng của
  `MatroskaExtractor`) và decoder ffmpeg của jellyfin (biên dịch cho 1.9.0) không có cách kiểm trên máy này.
- `Media3Host.kt`: tạo `DvPolicy`; `open` nhận `dv`; `state.hdr` gửi lên Dart (màu đầu vào, ghi chú DV, HW/SW, `blocked`);
  lỗi do `blocked` đổi thành `DOLBY_VISION_UNSUPPORTED: …` (dự phòng nếu probe không đọc được).
- `MainActivity.kt`: kênh `torboxstrm/hdr` → `HdrSupport.query`.

### mpv (Dart)

- `PlaybackController._applyDecodeFor` / `_hdrAfterLoad`: zero-copy → `mediacodec-copy` khi file HDR; trả lại ở `dispose`
  (libmpv dùng chung giữa các lần xem).
- Không đổi `tone-mapping`, `target-trc`, độ sáng, bão hoà, gamma: giữ mặc định của mpv (không mẹo chỉnh màu).

## 3. Chẩn đoán (Cài đặt trình phát → Chẩn đoán / phím D)

Hàng mới: `HDR` (nguồn → ra), `Đường phát`, `Dự phòng` (lý do), `Dolby Vision` (profile, level, compat, lớp nền, RPU/EL),
`Giải mã DV` (quyết định của DvPolicy), `Tín hiệu` (primaries, transfer, range, bit depth, MaxCLL/MaxFALL; mpv: thêm
ma trận, pixel format, sig-peak), `Ánh xạ tông`, `Thiết bị HDR` (màn hình, decoder DV, nit), `Giải mã` HW/SW. Sẵn có:
decoder, khung rơi. Log: dòng `hdr:` và `media3: Dolby Vision …` ở "Xem nhật ký". Chip trên thanh tiến độ hiện
"Dolby Vision P8.1" và (Media3) HDR10 từ colorInfo.

## 4. File đổi

| File | |
| --- | --- |
| `lib/player/hdr/dovi_config.dart` | bản ghi dvcC/dvvC, chuỗi codecs |
| `lib/player/hdr/dovi_probe.dart` | đọc MKV / MP4 qua range request |
| `lib/player/hdr/hdr_pipeline.dart` | bảng quyết định |
| `lib/player/hdr/hdr_service.dart` | caps + probe + preflight |
| `lib/player/playback_controller.dart` | preflight trước `open`, chặn, copy decode, plan lại, `hdrRows` |
| `lib/player/media3_player.dart` | gửi `dv`, `hdr`, `VideoParams` primaries/gamma |
| `lib/player/player_screen.dart`, `widgets/debug_overlay.dart` | chip, hàng chẩn đoán |
| `android/.../HdrSupport.kt` (mới), `Media3Host.kt`, `MainActivity.kt` | Kotlin |
| `test/hdr_pipeline_test.dart`, `test/hdr_dovi_probe_test.dart` | 37 test |

## 5. Kiểm thử

Đã chạy (Linux, `flutter test`, tất cả 69 test của repo xanh; `flutter analyze` sạch):

- `DoviConfig`: bố cục bit (profile 7 bit, level 6 bit, cờ, compat id), mẫu dvcC thật của P5, level > 31, chuỗi codecs,
  rác.
- Probe: MP4 moov đầu / moov cuối (sau mdat 3 MB; không tải mdat), `hvc1`/`dvh1`/`hev1`/`dvhe`, MKV segment độ dài
  không xác định và có xác định, `dvcC` và `dvvC`, loại BlockAddID khác bị bỏ qua, file thường → null, file cụt → null, nguồn lỗi → null.
- `planHdr`: toàn bộ bảng ở trên (SDR, HDR10/HLG × màn hình × engine, P5 mọi trường hợp, P7, P8.1/8.2/8.4, compat không rõ,
  decoder DV thiếu profile, decoder DV + màn hình không DV, thiếu HEVC Main10, thiết bị không xác định).

Không làm được ở môi trường này:

| Việc | Trạng thái |
| --- | --- |
| Biên dịch Kotlin | CI xanh: run 48008058509 (job `android` dựng APK, `check` = analyze + test), commit 7a6f1ac… xem `git log` |
| So sánh với trình phát tham chiếu (mpv/VLC/Kodi trên cùng màn hình) | **chưa làm** |
| SDR H.264, SDR HEVC, HDR10 HEVC Main10, DV P5, DV P7 MEL/FEL, DV P8.1, HDR10+ trên máy SDR / HDR10 / DV | **chưa thử trên máy thật** |
| Phụ đề, âm thanh, tua, tiếp tục, tốc độ sau thay đổi | không đụng tới ngoài `open` (Dart thêm một bước preflight ≤ 3 s; thất bại thì mở như cũ) và renderer video; chưa chạy trên máy |

## 6. Cần thử trên máy thật (đề nghị cho người kiểm)

Mở "Chẩn đoán" rồi ghi lại các hàng HDR, ảnh chụp màn hình và so với một trình phát tham chiếu cùng màn hình.

| Mẫu | Máy | Mong đợi |
| --- | --- | --- |
| SDR H.264, SDR HEVC | mọi máy | giống trước (không `hdr:` nào ngoài `SDR`) |
| HDR10 HEVC Main10 | TV HDR10 + Media3 | `nativeHdr`; màn hình chuyển HDR; màu đúng |
| HDR10 HEVC Main10 | máy / màn hình SDR (Media3 và mpv) | `toneMapToSdr`; **không** nhạt; không tối quá |
| HDR10 + zero-copy (TV, mpv) | | log `hdr: giải mã mediacodec-copy…`; không nhạt |
| DV P8.1 | TV HDR10 không DV | `dolbyVisionBaseLayer`, `HDR10 trực tiếp` |
| DV P7 (MEL, FEL) | máy không decoder DV profile 7 | lớp nền HDR10, không xám (lỗi 3486 cũ) |
| DV P5 | máy không decoder DV | chặn có lý do + Đổi bản / nguồn |
| DV P5 | máy có decoder DV (Shield, Fire TV…) | `nativeDolbyVision`, màu đúng |
| HDR10+ | | như HDR10 (metadata động không dùng) |

## 7. Giới hạn đã biết

- libmpv (điện thoại, Windows, Linux) chỉ ra SDR; không có Dolby Vision và không có đường chuyển P5. Muốn có
  phải dựng lại libmpv với libplacebo + libdovi (`gpu-next`) hoặc cho Media3 chạy dưới giao diện Flutter trên điện thoại
  (hiện chỉ TV). Chưa làm: ngoài phạm vi sửa lỗi.
- Phát lớp nền DV bỏ lớp tăng cường (FEL không dựng lại 12 bit) và RPU (không có tông theo cảnh của DV); hình vẫn là
  HDR10 đúng, chỉ không phải DV.
- MaxCLL/MaxFALL/mastering lấy từ container (Matroska Colour, MP4 `mdcv`/`clli`) qua Media3; mpv dùng `sig-peak`.
  HDR10 thiếu metadata → ánh xạ theo đỉnh mặc định.
- Probe cần máy chủ hỗ trợ `Range`; không hỗ trợ / lỗi / quá 2,5 s → coi như không DV (phát như cũ, DvPolicy vẫn
  chặn sau cùng nếu là P5). Thêm 1 request ≤ 1 MB mỗi lần mở trên Android (kết quả nhớ theo file).
- HLS/DASH, DV trong TS: không đọc dvcC, chỉ có `Format.codecs`; P7 vẫn được xử lý, compat id suy ra (P5 → không lớp nền,
  P7 → HDR10).
- Hành vi "màn hình nhận DV" lấy từ `Display.HdrCapabilities`; nếu TV bật chế độ HDR khác trong cài đặt hệ thống,
  hệ thống có thể bỏ qua.
