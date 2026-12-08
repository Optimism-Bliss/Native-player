# Native Player → libmpv `gpu-next` (libplacebo)

Nhánh: `feat/native-player-gpu-next` (dựng trên `fix/native-player-dolby-vision-hdr10`, chưa merge; cần nhánh đó trước).
Trạng thái: **sẵn sàng cho review độc lập; CHƯA có bằng chứng trên máy thật / màn hình HDR.** Không merge `main` khi chưa được duyệt.

## 1. Kiểm toán kiến trúc (Phase 1)

| Nền tảng | Cách app vẽ video | libmpv | Đầu ra |
|---|---|---|---|
| Android (điện thoại, TV khi tắt Media3) | `--wid` + `--gpu-context=android --opengl-es=yes`, `vo=gpu` do media_kit đặt (không dùng Render API) | libmpv-android-video-build, mpv `78d43740` (2023-10), FFmpeg 6.0, **không libplacebo** (v1.1.8) → bản dựng lại ở `Optimism-Bliss/libmpv-android-gpunext` (§3) | Surface của Flutter, SDR |
| Windows | **Render API** OpenGL qua **ANGLE** (GLES→D3D11), texture `DXGI_FORMAT_B8G8R8A8_UNORM` chia sẻ với Flutter | shinchiro/DonutWare `20260531` git-13a3e3a (mpv 0.42-dev, API 2.6-dev, chỉ renderer cũ) | 8-bit BGRA, SDR |
| Linux | Render API OpenGL (EGL, texture `GL_RGBA8`) | libmpv hệ thống (`libmpv.so.2` của distro) | 8-bit RGBA, SDR |
| iOS / macOS | media_kit darwin (ngoài phạm vi) | libmpv-darwin | không đổi |
| Android TV (mặc định) | Media3 ExoPlayer, không dùng libmpv | – | HDR/DV do hệ thống |

Hệ quả quan trọng cho yêu cầu "HDR10 đầu ra đúng":
- **Đường Flutter texture (Windows/Linux/Android mpv) là 8-bit, SDR.** Không có đường HDR passthrough tới màn hình qua Flutter texture; thay vì vậy mpv ánh xạ tông HDR→SDR bên trong. HDR10 *trực tiếp* chỉ có ở Media3 (đã có từ nhánh DV). Đổi framebuffer sang 10/16-bit chỉ có ý nghĩa nếu Flutter compositor nhận HDR — hiện không, nên **không làm** (rủi ro hồi quy, không có lợi ích kiểm chứng được).
- `vo=gpu-next` một mình **không đủ** cho Render API: renderer phải chọn bằng `MPV_RENDER_PARAM_RENDERER` (xem §2); với `--vo` (Android) thì chọn vo trực tiếp.
- Ghi chú điều tra cũ về màu DV/HDR10 sai: `docs/hdr-dolby-vision.md` (zero-copy mediacodec làm mpv không thấy khung PQ; Media3 thiếu lớp nền P7; P5 không có lớp nền).

## 2. Upstream (Phase 2) — đã xác minh từ nguồn

Nguồn: `DOCS/client-api-changes.rst`, `include/mpv/render.h`, `include/mpv/client.h`, `git log`:

| Tính năng | Phiên bản | Có trong bản phát hành? |
|---|---|---|
| `MPV_RENDER_API_TYPE_D3D11` + `render_d3d11.h` (API 2.6) | commit `4255130de4` (2026-10-15), **mpv 0.42.0** (tag 2026-11-05, `v0.42.0`) | **Có** |
| `MPV_RENDER_PARAM_RENDERER = 23`, `MPV_RENDER_RENDERER_GPU / _GPU_NEXT` (API 2.7) | commit `eb565a2376` (2026-11-22) | **Không**: chỉ trên `master` (0.43 dev). `v0.42.0` có `MPV_CLIENT_API_VERSION 2.6`, không có param này |
| gpu-next là renderer mặc định trong Render API (API 2.7) | commit `3e8aa53ec1` (2026-11-22) | **Không** (chỉ master) |

Hệ quả: mpv 0.42.0 phát hành **không** chọn được renderer qua Render API (vẫn renderer cũ); "gpu-next trong Render API" **chỉ có ở bản dev** (≥ `3e8aa53ec1`). Quyết định:
- **Ghim bản dev chính thức, không fork renderer**: Windows x64 dùng bản dựng hằng ngày chính thức của shinchiro `20261204`, `mpv v0.42.0-248-g97f1d5071` (commit `97f1d50712d2f1256a6a99a5031a91ba9804e65b`, 2026-12-03, ahead 30 commit so với `3e8aa53ec1`). Đã kiểm trên archive: `client.h` API **2.7**, `render.h` có `MPV_RENDER_PARAM_RENDERER`, `libmpv-2.dll` chứa `gpu-next`, `libplacebo version`. sha256 archive `eab23d8f7ccdc68e09c12372338a23fee8e279e6f74ddccc5b449cf2919ad201` (CMake kiểm md5 `8d48c36ebc43e9b859d75995657aba86`).
- **Không chuyển sang backend D3D11 Render API.** Lý do: pipeline Flutter hiện tại là ANGLE→texture D3D11 chia sẻ; backend D3D11 yêu cầu viết lại phần native (texture interop, fence), mà lợi ích (chạy gpu-next không qua ANGLE) chưa có số đo. Backend OpenGL của Render API cũng nhận `MPV_RENDER_PARAM_RENDERER` ("Both accept the same backend parameters"). Giữ kiến trúc, đổi renderer — đúng yêu cầu "không thay kiến trúc không cần thiết". D3D11 backend ghi là hướng tiếp theo.
- Windows ARM64 và Linux: vẫn bản cũ / libmpv hệ thống; code **kiểm API ≥ 2.7 lúc chạy** và tự dùng renderer cũ nếu thiếu (có log).

Rủi ro ổn định của bản dev (ghi rõ): mpv master chưa gắn tag; 248 commit sau 0.42.0; API 2.7 có thể đổi trước 0.43; build chung với libplacebo/FFmpeg master của shinchiro (GPL). Rollback: §8.

## 3. Phụ thuộc (Dependency upgrade report)

| Thành phần | Trước | Sau |
|---|---|---|
| libmpv Windows x64 | git-13a3e3a (2026-05-31, API 2.6-dev) | **git-97f1d50712 (v0.42.0-248, 2026-12-03, API 2.7)** |
| libmpv Android | media-kit v1.1.8, mpv 78d43740, FFmpeg 6.0, không libplacebo | fork `libmpv-android-gpunext` `gpunext-1` (media-kit v1.1.11 + **libplacebo v6.338.2**, GLES, `-Ddovi=enabled`, `-Dlcms/libdovi=disabled`), mpv/FFmpeg không đổi |
| libmpv Linux | hệ thống | hệ thống (không đổi; dùng gpu-next khi distro có API ≥ 2.7) |
| media_kit_video (vendored) | – | thêm `TorboxCreateRenderContext` (Windows + Linux) |

Android: mpv `78d43740` (0.37-dev) + libplacebo 6.338 là cặp tương thích đã dựng thành công (CI fork run 48009837760); nâng mpv Android lên ≥ API 2.7 **chưa làm** (Android dùng `--vo`, không cần Render API; nâng mpv kéo theo FFmpeg/libass, ngoài phạm vi).

## 4. Triển khai (Phase 3–4)

- `lib/player/hdr/renderer.dart`: `VideoRenderer {auto, gpuNext, legacy}`, `resolveRenderer`, `RendererState` (yêu cầu vs đã xác nhận).
- Cài đặt **Cài đặt trình phát → Hình ảnh (mpv) → Bộ kết xuất video**: *Tự động (khuyên dùng)* / *GPU Next* / *GPU cũ* (Android, Windows, Linux). Mặc định Tự động.
  - Tự động = GPU Next khi bản libmpv hỗ trợ; nếu GPU Next từng không khởi tạo được trên máy (2 lỗi `selected video_out` trước khung hình đầu) thì dùng GPU cũ **và ghi log lý do**.
  - Không âm thầm quay về renderer sai màu: DV profile 5 chỉ phát khi renderer thật sự là gpu-next (đã có từ nhánh DV: `planHdr(gpuNext: …)`); renderer cũ + P5 → chặn kèm hướng dẫn đổi bản.
- **Windows/Linux (Render API):** Dart ghi `user-data/torbox/renderer-request` trước khi tạo output. `TorboxCreateRenderContext` (C++): nếu `mpv_client_api_version() ≥ 2.7` thì truyền `MPV_RENDER_PARAM_RENDERER` = `gpu-next` (Tự động/GPU Next) hoặc `gpu` (GPU cũ); nếu tạo gpu-next lỗi thì thử `gpu` rồi ghi **lý do** vào `user-data/torbox/renderer-note` + log `media_kit: renderer request=… active=… note=…`. API < 2.7: renderer cũ, note "libmpv API < 2.7".
- **Android:** `vo` = `gpu-next` hoặc `gpu` qua `VideoControllerConfiguration(vo:)`. Chỉ Android được truyền `vo` (sửa lỗi ở nhánh DV từng truyền `vo:'gpu'` cho cả desktop).
- **Xác nhận lúc chạy:** sau khi mở file, `_verifyRenderer()` đọc `current-vo` (Android) hoặc `user-data/torbox/renderer` (desktop), log khi đổi và ghi vào `PlayerHost.renderer`; lớp phủ chẩn đoán có dòng **Bộ kết xuất** (yêu cầu → thực tế, vo, `mpv-version`, cài đặt).
- Giữ nguyên: UI, hwdec (zero-copy/copy/auto-safe, ghi đè theo file đã sửa ở nhánh DV), phụ đề (libass), tốc độ, tua/resume, direct streaming. Không đặt tone-mapping/gamma/độ sáng thủ công → mpv tự quyết định, không tone-map hai lần (một renderer duy nhất).
- Metadata Dolby Vision: libplacebo (`-Ddovi=enabled`) đọc RPU/metadata từ khung FFmpeg; P5 cần giải mã mềm (xem `docs/hdr-dolby-vision.md` §8).

- **Xem nhiều ô (Windows):** mỗi ô là một Player + output riêng; trước đây không đặt yêu cầu renderer nên native mặc định gpu-next. Nay mỗi ô đặt `user-data/torbox/renderer-request` trước khi tạo output (`PlayerHost.desktopRendererRequest(multiView: true)`): **Tự động → GPU cũ** (2–4 context libplacebo cùng lúc chưa đo trên iGPU), "GPU Next" chọn tay vẫn được tôn trọng, "GPU cũ" luôn GPU cũ.
- `resolveRenderer(supported:)` luôn nhận `true`: trên desktop, việc build có hỗ trợ hay không do **native** quyết định (API < 2.7 → renderer cũ + note); chỉ Android dựa vào cờ `gpuNextFailed` (lỗi `selected video_out`). Chẩn đoán hiện cả `renderer-note` (nằm trong `RendererState.toString`).

## 5. Bằng chứng kỹ thuật đã có (Phase 5, phần làm được trên máy này)

Máy này không có GPU, màn hình HDR, thiết bị Android hay mẫu DV. Chỉ làm được **so sánh renderer của mpv 0.41 (libplacebo 7.360) trên llvmpipe** với clip tổng hợp (`docs/gpu-next/evidence/`: `make_clips.sh`, `shot.py`, `cmp.py`, ảnh chụp). Đây là bằng chứng về **hành vi hai renderer của mpv**, không phải của app.

| Clip | Xác nhận renderer | Kết quả (hàng giữa ảnh, R, x = 8,160,320,480,640,…) |
|---|---|---|
| SDR BT.709 ramp | `current-vo` = `gpu` / `gpu-next` | gpu `8,159,254,255…` vs gpu-next `8,160,255,255…`; **max |Δ| = 3/255, trung bình 0,65** → độ chính xác SDR giữ nguyên |
| HDR10 (BT.2020/PQ, MaxCLL 1000) ramp | `video-params`: pq / bt.2020 cả hai | gpu `0,28,223,243,244…` vs gpu-next `1,59,248,255…`; max |Δ| 64, trung bình 16,2 |

Diễn giải (không nâng thành "parity" khi chưa có thiết bị): gpu-next sáng hơn rõ ở vùng tối-trung và bão hoà trắng sớm hơn; phù hợp việc libplacebo dùng mức trắng tham chiếu SDR 203 nit (BT.2408) và đường cong bt.2390, trong khi renderer cũ dùng 100 nit/spline. Nghĩa là **kết quả khác nhau theo thiết kế**; "đúng" nên chốt bằng so với mpv độc lập trên cùng màn hình (§6), không bằng ảnh llvmpipe.

Phát hiện hữu ích: libplacebo từ chối bộ vẽ phần mềm (`allow_software` = false → `Failed initializing opengl context`, `--gpu-sw` mới chạy). Trên Windows/Android emulator hoặc VM không GPU, GPU Next sẽ không khởi tạo → Tự động quay về GPU cũ **có log** (đúng thiết kế fallback).

CI (không phải bằng chứng hiển thị): `flutter analyze` sạch, 80 test (có `test/renderer_test.dart`); Windows build với libmpv API 2.7 và Android build với jar libplacebo thành công (run 48014210208); Linux x64 + arm64 sau khi sửa include (run 48015350329) xanh. Windows/Linux chỉ *biên dịch* phần C++ mới; chưa chạy thật.

### 5b. Nguyên nhân gốc DV P5 màu xanh trên Android (tái hiện được trên máy này)

Máy thật (Android, mpv gpunext-1) cho P5 xanh/tím dù đã giải mã mềm và `libplacebo chuyển đổi`; mpv-android chính thức (stack mới) đúng. Tái hiện bằng mẫu công khai Jellyfin "Test Jellyfin 1080p DV P5 / P8.1" (`repo.jellyfin.org/test-videos/HDR/Dolby Vision/`), `vo=gpu-next`, `hwdec=no`, llvmpipe; so P5 (reshape) với P8.1 (lớp nền HDR10, làm chuẩn) bằng PSNR:

| Stack | Chế độ GL | PSNR P5 vs P8.1 | Kết luận |
|---|---|---|---|
| mpv 0.41 + FFmpeg 8.0.1 + libplacebo 7.360 | desktop GL | 45,1 dB | đúng |
| mpv 0.41 + FFmpeg 8.0.1 + libplacebo 7.360 | **GLES 3.2** (`--opengl-es=yes`) | **46,3 dB** | đúng |
| **mpv 78d43740 + FFmpeg n6.0 + libplacebo v6.338.2** (đúng stack `gpunext-1`, dựng lại bằng `evidence/build_old_stack.sh`) | desktop GL | 46,2 dB | đúng |
| **cùng stack cũ** | **GLES 3.2** | **24,8 dB** | **SAI: xanh lục** (`dv_p5_old_es.jpg`) |

Kết luận: lỗi chỉ xuất hiện khi **stack cũ chạy đường OpenGL ES** (libplacebo 6.338 / mpv 2023-10), không phải do RPU không tới decoder (FFmpeg 6.0 gắn `AV_FRAME_DATA_DOVI_METADATA` khi giải mã mềm, mpv ghi nhận) và không phải do hwdec. Stack mới đúng cả hai chế độ GL. Việc nâng libmpv Android lên mpv/FFmpeg/libplacebo mới (đang làm ở repo `libmpv-android-gpunext`, phiên Opus) là hướng sửa đã được bằng chứng ủng hộ; còn phải thử lại trên điện thoại thật, và thử `hwdec=mediacodec` / `mediacodec-copy` trước khi giữ đường giải mã mềm cho P5 (`forceSoftwareDecode` có thể không cần).
Ghi chú: llvmpipe ≠ GPU di động (Mali/Adreno); đây là tái hiện logic, không thay thế thử máy thật.

## 6. Việc phải làm trên máy thật (chưa làm — KHÔNG tuyên bố parity)

Ma trận (mỗi ô: ảnh chụp cùng khung + chẩn đoán "Bộ kết xuất" + số liệu): mpv độc lập (cùng bản `97f1d5071`) / app cũ / app mới × {SDR BT.709, HDR10, HDR10+, DV P5, P7, P8.1, HEVC Main10 4K, AV1} × {màn SDR, màn HDR} × {cửa sổ, toàn màn hình} + phụ đề (SRT/ASS), đồng bộ âm thanh, tua/resume, GPU %, khung rơi (`vo-drop-frame-count`, `decoder-frame-drop-count`), RAM. Lệnh gợi ý mpv độc lập: `mpv --vo=gpu-next --hwdec=auto <file>` rồi `Shift+I` / `Shift+O`.

## 7. Giới hạn tương thích

- Windows x64 chạy libmpv **dev chưa phát hành** (nguồn shinchiro; `DonutWare/mpv-winbuild-cmake` không có commit riêng nên đổi nguồn không mất bản vá; CMake chỉ kiểm MD5, sha256 chỉ ở comment). **Windows aarch64 vẫn bản 2024 (API < 2.7) → luôn renderer cũ.** ARM64/Linux/macOS/iOS không hưởng; Linux chỉ khi distro có API ≥ 2.7.
- Đầu ra Flutter texture 8-bit SDR: không HDR passthrough qua mpv; HDR trực tiếp chỉ ở Media3.
- libplacebo Android chỉ GLES (cần GLES ≥ 3.0; GPU rất cũ chưa kiểm), không Vulkan, không lcms (không ICC/3DLUT).
- libplacebo qua ANGLE (GLES 3.0/3.1 trên D3D11): dò đỉnh sáng (peak detection) cần compute shader (GLES 3.1) — chưa thử iGPU Intel/AMD cũ; thiếu thì tự bỏ tính năng hoặc không khởi tạo (có log + fallback).
- Tự động đổi renderer cho **mọi** người dùng Windows + Android mpv: cần A/B SDR + phụ đề libass (vị trí, `sub-use-margins`, viền đen), Xem nhiều ô và hiệu năng trên máy thật **trước khi phát hành**; ghi chú phát hành phải nêu cách quay về "GPU cũ".
- GPU Next từ chối GPU phần mềm / không có GPU (§5).
- DV P5 trong mpv = giải mã mềm (nặng ở 4K). P7/P8.x = lớp nền HDR10 (không EL).
- Bản Windows shinchiro là GPL (như bản trước); Android vẫn `-Dgpl=false`.
- Chưa đo hiệu năng, khung rơi, bộ nhớ.

## 8. Rollback

1. Người dùng: Cài đặt → Bộ kết xuất video → **GPU cũ** (áp dụng khi mở lại app).
2. Nguồn: đổi `LIBMPV*` trong `third_party/media_kit_libs_windows_video/windows/CMakeLists.txt` về `20260531`/`13a3e3a` (md5 `69141eef…`, ghi sẵn trong comment); Android: trỏ `build.gradle` về v1.1.8 (md5 cũ ở lịch sử git); code C++ tự dùng renderer cũ khi API < 2.7, nên rollback DLL không cần đổi code.
3. Không merge nhánh → không ảnh hưởng `main`/`dev`.
