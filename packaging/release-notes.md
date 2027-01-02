**Có gì mới trong 2.6.8**
- **Windows:** sửa lỗi mở app thêm lần nữa thì cửa sổ sau bị treo, chỉ có khung mà trang trống. Giờ mở lại app luôn đưa cửa sổ đang chạy lên trước. Bản đang chạy bị đơ thì app hỏi có đóng nó để mở lại không.

Bản này chỉ thay đổi trên Windows; Android, iPhone / iPad và Linux giống 2.6.7. Đã thử trên máy Windows ảo, chưa thử trên máy thật.

**Có gì mới trong 2.6.7**
- **Nhớ độ lệch phụ đề:** chỉnh phụ đề khớp một lần, lần sau mở lại phim đó với phụ đề đó là khớp sẵn. Phụ đề khác và tập khác bắt đầu lại từ 0.
- **Khớp theo câu đang nghe dùng được với phụ đề nằm trong file phim:** danh sách là các câu quanh đoạn đang xem. Phụ đề dạng hình ảnh (PGS, thường ở bản Blu-ray) thì không dùng được.
- **Windows – phím media:** phím ▶ ⏸ trên bàn phím, nút tai nghe và bảng hiện ra khi chỉnh âm lượng điều khiển được phim, kể cả khi app thu nhỏ. Ẩn tên phim hoặc tắt ở Cài đặt trình phát → **Phím media và bảng âm lượng**.
- **Báo tập mới (Android, iPhone / iPad; cần máy chủ từ 2.6.0):** bộ bạn theo dõi hoặc xem gần đây có tập mới trong kho thì điện thoại hiện thông báo, kể cả khi app đang đóng. Android hỏi máy chủ khoảng 3 giờ một lần; trên iPhone do iOS quyết định nên có thể trễ hơn nhiều. Tắt ở Cài đặt trình phát → **Báo tập mới**.
- Android: khoá máy khi đang xem cửa sổ nhỏ thì phim dừng ngay, trước đây trên Android 12 chạy thêm vài giây.

Đã thử trên Android giả lập (9, 12, 14, 16), iPhone giả lập và Windows; chưa thử trên máy thật. Trên iPhone chưa thử được phần hỏi máy chủ lúc app đang đóng, vì iOS tự quyết định khi nào cho chạy.

**Có gì mới trong 2.6.6**
- **Windows:** thanh tiêu đề của app giờ màu tối, liền với trang, thay cho thanh theo màu của Windows. Kéo, thu nhỏ, phóng to và đóng vẫn như cũ.
- **Windows:** sửa vài lỗi nhỏ về hình và cửa sổ.

Bản này chỉ thay đổi trên Windows; Android, iPhone / iPad và Linux giống 2.6.5. Đã thử trên máy Windows ảo không có card đồ hoạ, chưa thử trên máy thật.

**Có gì mới trong 2.6.5**
- **Phụ đề nét hơn (Android, Windows, Linux):** phim 720p hay 1080p xem trên màn hình 2K trở lên không còn bị nhoè chữ. Trước đây chữ được vẽ theo cỡ của phim rồi phóng to cùng hình, nên đổi font nào cũng nhoè; giờ chữ được vẽ đúng theo cỡ màn hình.
- **Bỏ qua mở đầu / kết phim cho cả phim không có chương** (cần máy chủ từ 2.5.42): app dùng mốc của cộng đồng (TheIntroDB) khi có. Mốc bạn tự đánh dấu ở nút ⋯ được lưu trên máy chủ, đánh một lần là dùng được trên mọi thiết bị.
- **Đổi bản / nguồn khi đang xem:** chờ nguồn chậm lâu hơn, hỏi trước khi mở bản TorBox chưa có sẵn, và giữ đúng chỗ đang xem khi link cũ hỏng.

Phần phụ đề đã thử trên Android giả lập (9, 14) và Windows. Cả bản này chưa thử trên máy thật.

**Có gì mới trong 2.6.4**
- **Điều khiển ngoài màn hình khoá (Android, iPhone / iPad):** màn hình khoá và thông báo hiện tên phim, ảnh, thanh tua, nút dừng / phát, tua lùi / tới, tập trước / tập sau. Nút trên tai nghe và đồng hồ cũng dùng được.
- Khoá máy hay rời app thì phim vẫn dừng như trước. Bấm ▶ từ ngoài thì phim **phát tiếp tiếng**, mở app là có hình lại.
- Không muốn người khác thấy tên phim: Cài đặt trình phát → **Điều khiển ngoài màn hình khoá** → Ẩn tên phim, hoặc Tắt.

Đã thử trên Android giả lập (9, 12, 14, 16), chưa thử trên máy thật. Trên iPhone / iPad chưa thử được nút ngoài màn hình khoá.

**Có gì mới trong 2.6.3**
- **Khớp phụ đề theo câu đang nghe:** phụ đề nhanh hoặc chậm hơn tiếng thì mở bảng Phụ đề → **Khớp theo câu đang nghe**. Nghe nhân vật bắt đầu nói thì bấm, phim tạm dừng, chọn đúng câu đó trong danh sách; app tự tính độ lệch rồi phát lại từ ngay trước câu ấy. Dùng được với phụ đề của máy chủ, phụ đề trên máy và phụ đề của phim đã tải; phụ đề nằm trong file phim thì chưa.
- **Android – phim 4K đi thẳng sang GPU (thử nghiệm, vẫn mặc định chưa dùng):** app xem trước đầu file để chỉ dùng cách này với phim chắc chắn đúng màu, phim HDR hoặc không ghi hệ màu vẫn chép khung hình như cũ. Muốn thử thì **tắt** Cài đặt trình phát → **Tương thích giải mã**.

Bản này chưa thử trên máy thật.

**Có gì mới trong 2.6.2**
- **Android – phim 4K (thử nghiệm, mặc định chưa dùng):** hình đi thẳng từ chip giải mã sang GPU thay vì chép từng khung qua bộ nhớ. Muốn thử thì **tắt** Cài đặt trình phát → **Tương thích giải mã**; phim sai màu hoặc không lên hình thì bật lại.
- **Chụm hai ngón để phóng to / thu nhỏ hình** ở mọi chế độ, hình theo ngay tay, kéo hai ngón để dời hình. Gần vừa màn hình hoặc lấp đầy thì tự khớp. Phụ đề giữ nguyên cỡ và chỗ. Vuốt một ngón vẫn là tua, độ sáng, âm lượng.
- **Chuyển tập nhanh hơn:** khi tập đang xem còn khoảng 3 phút, app xin sẵn link, đọc trước đầu file và gom phụ đề của tập kế. Không tải trước cả phim nên gần như không tốn thêm dung lượng.
- **iPhone / iPad – hình trong hình (PiP) dùng chip giải mã:** cửa sổ nhỏ chạy bằng chip của máy thay vì CPU, đỡ nóng máy và hao pin; phụ đề vẫn hiện trong cửa sổ nhỏ.
- **iPhone / iPad – phim HDR lên màn hình đúng HDR**, xem được Dolby Vision profile 5.
- **iPhone / iPad – cuộc gọi và tai nghe:** có cuộc gọi thì phim dừng, hết cuộc gọi phát tiếp; rút tai nghe thì phim dừng.
- Phim Dolby Vision profile 5 và phim đã chỉnh màu trong nút **⋯** không thu vào cửa sổ nhỏ được.
- **GPU Next trên iPhone / iPad vẫn là thử nghiệm**, mặc định không bật: app đã bị thoát khi bật nó trên máy ảo, chưa rõ máy thật có bị không.
- Nếu hình bị đen hoặc lạ trên iPhone / iPad: Cài đặt trình phát → Bộ kết xuất video → **GPU cũ**, rồi mở lại app.

**Sửa lỗi**
- **Windows:** app không còn tự thoát khi chuyển giữa hai phim khác cỡ hình.
- **Windows, Linux:** chọn bộ kết xuất "GPU cũ" giờ mới có tác dụng; phim HDR / Dolby Vision được xử lý đúng theo bộ kết xuất đang chạy.
- **Android:** hệ thống thu hồi bộ giải mã giữa chừng thì app xin lại, không còn giải mã bằng CPU tới hết phim.
- **iPhone / iPad:** tắt "Hình trong hình" thì rời app phim không còn tự thu nhỏ.

Bản này chưa thử trên máy thật.

**Có gì mới trong 2.6.1**
- **Vuốt ngang để tua** (điện thoại, máy tính bảng): hiện mốc giờ trong lúc vuốt, thả tay mới nhảy.
- **Giữ tay để chạy 2×:** thả ra là về tốc độ cũ.
- **Khoá màn hình:** chạm nhầm không còn tác dụng; chạm một cái để hiện nút mở khoá.
- **Bỏ qua mở đầu / kết phim:** nút tự hiện khi file có tên chương. File không có thì bấm **⋯** trong trình phát, đánh dấu một lần, dùng cho mọi tập của bộ (lưu trên máy này). Muốn tự bỏ qua thì bật trong Cài đặt trình phát.
- **Hẹn giờ tắt:** 15 – 90 phút hoặc hết tập này, trong nút **⋯**.
- **"Bạn vẫn đang xem chứ?":** sau 3 giờ không chạm vào máy, app hỏi trước khi tự sang tập kế. Đổi số giờ hoặc tắt trong Cài đặt trình phát.
- **Làm nét hình (Windows, Linux):** nút **⋯** → Hình ảnh. "Phim thường" phóng hình đúng cỡ màn hình; ba mức "Hoạt hình" thêm Anime4K cho phim từ Full HD trở xuống. Mức càng mạnh càng cần card đồ hoạ khoẻ, bị giật thì chọn mức nhẹ hơn. Mặc định tắt.
- **Chỉnh độ sáng, tương phản, độ đậm màu**, nhớ riêng cho từng bộ, cũng trong nút **⋯**.
- **Rõ lời thoại** và **chỉnh lệch tiếng** (tai nghe Bluetooth) trong nút **⋯**. Không áp dụng cho trình phát Media3 trên TV.

**Sửa lỗi**
- **Mạng chập chờn, link hết hạn:** phim tự nối lại đúng chỗ đang xem, không đứng màn đen hay phát lại từ đầu; không nối được thì báo rõ lý do.
- **Windows:** đổi tập hoặc đổi cỡ cửa sổ không còn làm app tự thoát hay treo khi đóng phim; bấm phím không còn lạc sang trang web; mở app lần hai thì đưa cửa sổ đang chạy lên.
- **Android – cuộc gọi và tai nghe:** có cuộc gọi thì phim dừng, hết cuộc gọi phát tiếp; rút tai nghe hoặc app khác phát nhạc thì phim dừng.
- **Android TV:** đổi phụ đề không còn làm phim dừng để nạp lại; chỉnh được độ trễ, cỡ chữ và tự khớp thời gian; phim máy không giải mã được thì báo rõ thay vì chỉ có tiếng.
- **Android:** chọn file phụ đề trên máy không còn làm phim thu nhỏ thành cửa sổ.
- **Tải về máy:** đứt mạng thì tải tiếp, tên file dài không còn hỏng.

Bản này chưa thử trên máy thật.

**Có gì mới trong 2.6.0**
- **Đổi tỉ lệ khung hình không còn giật (Android):** chuyển giữa Vừa màn hình, Lấp đầy, Kéo giãn, Tự do là đổi ngay, phim không khựng.
- **Xoay dọc / ngang và thu nhỏ (PiP) mượt hơn (Android):** phim chạy tiếp, không phải tải lại hình.
- **Lấp đầy:** phụ đề dài không còn bị cắt ở hai mép màn hình.
- **Đang dừng phim mà xoay dọc / ngang (Android):** hình hiện lại ngay, không còn màn hình đen.
- **iPhone / iPad – hình trong hình (PiP):** đang xem mà về Màn hình chính hoặc mở app khác thì phim thu thành cửa sổ nhỏ, xem tiếp được, có nút dừng và tua; mở lại app là về trình phát. Cần iOS 15 trở lên. Tính năng mới, chưa thử trên iPhone thật: nếu cửa sổ nhỏ bị đen thì tắt ở Cài đặt trình phát → Hình trong hình.
- **iPhone / iPad – phim đã tải:** cập nhật app xong phim đã tải vẫn còn trong danh sách; đang tải mà rời app thì quay lại sẽ tải tiếp, không báo lỗi.
- **iPhone / iPad – vuốt mép màn hình** để chỉnh độ sáng (bên trái) và âm lượng (bên phải) như trên Android.
- **Mở lại phim đang xem dở khi mạng chậm:** phim không còn phát lại từ đầu.
- **Phim HDR mở nhanh** không còn bị nhận nhầm là phim thường; các nút trong trình phát bấm nhạy hơn.
- **Phát trên TV:** bản dịch phụ đề và giờ đã khớp trên điện thoại được chuyển sang TV.

Cần máy chủ bản 2.5.26 trở lên — hãy cập nhật máy chủ trước khi cập nhật app.

**Có gì mới trong 2.5.3**
- **Xem dọc trên điện thoại:** trong trình phát có nút **Xem dọc / Xem ngang** — tiện cho phim ngắn, clip quay dọc. Mở phim vẫn mặc định xem ngang như trước. Màn hình hẹp xếp các nút thành 2 hàng cho dễ bấm.
- **Chỉnh độ trễ phụ đề nhanh hơn:** thanh kéo ±10 giây, hoặc bấm vào con số để gõ đúng số giây.
- **iOS – phim HDR 10-bit đúng màu hơn:** phim HDR không còn nhạt màu. Phim Dolby Vision profile 5 (chưa phát đúng màu trên iOS) được báo rõ và gợi ý "Đổi bản / nguồn".

**Có gì mới trong 2.5.2**
- **Dịch phụ đề không phải chờ:** bấm Dịch là xem ngay với phụ đề gốc, câu đã dịch thay dần theo đoạn đang xem. Tắt phim giữa chừng máy chủ vẫn dịch tiếp đến hết và lưu thành phụ đề **"Tiếng Việt (AI)"** trong danh sách, lần sau chọn là có ngay. Bản dịch được biên tập lại lượt thứ hai cho tự nhiên hơn (câu đùa, thành ngữ, xưng hô).
- **Nút Thử lại khi dịch bị dừng:** hiện rõ lý do (sai khoá API, hết hạn mức, nhà cung cấp quá tải) và bấm **Thử lại** để dịch tiếp ngay, không phải chờ.
- **Tự khớp thời gian phụ đề:** phụ đề bị sớm / muộn hoặc lệch dần (bản 25 fps với phim 23,976 fps) thì vào bảng Phụ đề → **Khớp** (đối chiếu phụ đề kèm torrent) hoặc **Theo âm thanh** (dò lời thoại trong phim, mất khoảng 1 phút).
- **Sửa:** phụ đề có sẵn trong torrent không chọn được trong app.

Các tính năng dịch và khớp phụ đề cần máy chủ bản mới (2.5.8 trở lên).

**Có gì mới trong 2.5.1**
- **Dịch phụ đề sang tiếng Việt bằng AI:** trong bảng Phụ đề có nút **Dịch** — dịch phụ đề đang bật (của máy chủ, tìm online hoặc file trên máy), ưu tiên đoạn đang xem, vừa xem vừa nạp thêm câu mới. Cần máy chủ bản 2.5.6 trở lên và quản trị bật trong Cài đặt → Dịch (Claude / Gemini / OpenAI). Phụ đề nhúng trong file chưa dịch được.
- **Phát lên TV qua DLNA (tuỳ chọn):** chiếu phim lên TV Samsung / LG / Panasonic… trong mạng nhà, kèm phụ đề, chỉnh âm lượng, đổi phụ đề trên TV, lưu tiến độ Xem tiếp. Mặc định tắt — bật ở Cài đặt trình phát → Phát lên TV. TV cũ không phát được bản 4K / HDR thì app gợi ý bản hợp hơn.
- **Nhớ độ sáng, âm lượng và tốc độ** giữa các lần mở trình phát (tắt được ở Cài đặt trình phát → Ghi nhớ khi mở lại).
- **Android "Tự động" nhẹ hơn:** phim thường dùng GPU cũ, phim HDR10 / HLG / Dolby Vision tự bật GPU Next cho riêng file đó; GPU Next lỗi thì tự quay về GPU cũ và ghi nhớ.

**Có gì mới trong 2.5.0**
- **Dolby Vision hết xanh / tím (Android):** phim Dolby Vision profile 5 (nhiều anime / phim web 4K) trước đây ra màu xanh lá – tím; nay được chuyển đổi đúng màu bằng libplacebo. App tự nhận ra loại file và tự chọn cách phát phù hợp, không cần chỉnh gì.
- **Trình phát Android nâng cấp lõi:** mpv 0.42 + FFmpeg 9.1 + libplacebo 7.387 (trước đây là bản 2023). Kết nối HTTPS có kiểm chứng chỉ.
- **Android TV (Media3):** Dolby Vision profile 7 / 8 trên máy không có giải mã Dolby Vision tương ứng nay phát bằng lớp HDR10 thay vì ra hình xám nhạt; file không thể hiện đúng màu thì báo rõ và gợi ý "Đổi bản / nguồn".
- **Bộ kết xuất GPU Next (Android, Windows, Linux):** ánh xạ tông HDR đúng chuẩn hơn. Mặc định "Tự động"; nếu thấy hình lạ hoặc giật, vào Cài đặt trình phát → Hình ảnh (mpv) → Bộ kết xuất video → chọn "GPU cũ" rồi mở lại app.
- **Windows:** lõi mpv mới (0.42).
- **Đổi Vừa / Lấp đầy khi đang xem không còn khựng.**
- **Chẩn đoán trình phát:** thêm tín hiệu HDR / Dolby Vision, bộ kết xuất, và nút **Copy thông số** để gửi khi cần hỗ trợ.

**Có gì mới trong 2.4.2**
- **Xem tiếp đồng bộ mọi thiết bị:** trình phát (điện thoại, Android TV, Windows, Linux, iOS) tự gửi vị trí đang xem thẳng về máy chủ — xem dở trên điện thoại, mở TV hay máy tính là tiếp tục đúng chỗ. Phát trên TV cũng lưu được dù điện thoại đã tắt màn hình.
- **Đổi bản / đổi nguồn không mất tiến độ:** tiến độ lưu theo phim / tập, không theo file. Bản khác thời lượng (cắt mở đầu, PAL…) thì tiếp tục theo tỉ lệ cho khớp.
- **Mất mạng vẫn không mất vị trí:** lưu tạm trên máy, có mạng lại thì gửi bù.
- **Đã xem / chưa xem:** xem quá 90 % tự đánh dấu đã xem; phim xem từ AIOStreams (chưa có trong kho) cũng lưu được.
- Cần máy chủ bản 2.3.0 trở lên (bản máy chủ cũ vẫn dùng được, tiến độ lưu qua trang như trước).

**Có gì mới trong 2.3.1**
- **Nhớ tiếng / phụ đề theo bộ:** chọn tay âm thanh hoặc phụ đề (trong file, từ máy chủ, hay tắt) ở một tập thì các tập sau của cùng bộ tự chọn giống vậy, kể cả lần mở sau. Cần máy chủ bản 2.2.13 trở lên.
- **Ra ngoài dùng 4G:** bấm phát không còn hỏi "phát trên điện thoại hay TV" khi TV ở nhà không cùng mạng — phát luôn trên điện thoại. Về Wi-Fi nhà thì hỏi như cũ.
- **Android: nút "Thoát app"** trong bảng chọn đóng hẳn app (trước đây bấm không có tác dụng).
- **Hạ phụ đề xuống viền đen:** ở chế độ "Vừa màn hình", phim có viền đen trên / dưới thì phụ đề hạ được xuống phần viền (tới đáy màn hình), không còn bị kẹt ở mép dưới của hình (điện thoại, máy tính).

**Có gì mới trong 2.2.3**
- **Windows: toàn màn hình thật** — phim phủ kín màn hình, không còn thanh tiêu đề và thanh tác vụ (trước đây chỉ phóng to cửa sổ). Thoát toàn màn hình trả cửa sổ về như cũ.
- **Windows: một thanh tiêu đề** — bỏ thanh nút thứ hai của trang web trong cửa sổ app (tải lại / về trang chủ trong bảng chọn, Alt+← để lùi trang).
- **Nền phụ đề 3 mức:** Không / Đen mờ / Đen đặc (Đen đặc che được cả phụ đề in sẵn trong phim), lề quanh chữ rộng hơn cho đỡ thô.
- Trình phát có thư mục bộ đệm riêng (hết lỗi "Failed to create file cache" trên Windows / Android).

**Có gì mới trong 2.2.2**
- **Font phụ đề hợp tiếng Việt:** mặc định chuyển sang **Be Vietnam Pro** (dấu đặt gọn, dễ đọc); đổi được Roboto / Noto Sans / Droid Sans (cũ) trong bảng Kiểu chữ phụ đề (nút **T** hoặc "Kiểu chữ" trong bảng phụ đề). Áp dụng cả điện thoại, máy tính và TV.
- **Điện thoại: khớp tần số màn hình** — phim 24 fps chạy ở 120 Hz, 30 fps ở 60 Hz, tránh giật đều khi máy tự hạ về 60 Hz. Tắt được trong Cài đặt trình phát.
- **Thông tin chẩn đoán** (mặc định tắt): Cài đặt trình phát → Chẩn đoán, hoặc phím **D** — trình phát, bộ giải mã, tần số màn hình, khung hình rơi, bộ đệm, tốc độ tải, RAM.
- Bỏ nút ⋯ trùng trên trình phát: bấm nhãn "1080p · HEVC" để xem thông tin phát.

**Có gì mới trong 2.2.1** (gồm cả 2.2.0)
- **TV: trình phát Media3 dùng chung giao diện với điện thoại / PC.** Hình đi thẳng từ chip giải mã ra màn hình (không qua GPU), giao diện điều khiển của app phủ lên trên: thanh tiến trình tua bằng remote, bảng phụ đề / âm thanh, phụ đề server, tìm phụ đề online, **đổi khung hình** (vừa / lấp đầy / kéo giãn), tốc độ, cài đặt, thông tin phát. Media3 chưa có lệch phụ đề và chương phim (chọn "mpv" trong Cài đặt trình phát nếu cần).
- **TV chỉ còn nhận phim từ điện thoại:** bỏ duyệt phim trên TV (khó dùng bằng remote trên box yếu). Chọn phim trên điện thoại rồi bấm "Phát trên TV"; TV không cần đăng nhập.
- **TV: nút "Đặt lại cấu hình"** (thay "Dùng như điện thoại"): xoá máy chủ, điện thoại đã ghép, vai trò máy và cài đặt, quay về màn hình chọn vai trò.
- **TV: lệnh phát mới luôn mở được phim** (trước đây có lúc bị bỏ qua khi trình phát cũ chưa đóng hẳn).
- **Điện thoại: nút Back / vuốt cạnh:** đang mở chi tiết phim, trình phát hay hộp thoại thì đóng nó; ở **Trang chủ** thì hiện bảng chọn; ở các tab khác (Phim, Shows, Khám phá…) thì quay lại.
- **Trình phát trên TV:** Back lần 1 hiện thanh thông tin / điều khiển, lần 2 thì thoát.
- App không tự cập nhật lên bản thử (pre-release).

**Có gì mới trong 2.1.1**
- **Cài đặt trình phát** (học theo Fladder): menu app → "Cài đặt trình phát", nút ⚙ khi đang xem, hoặc nút trên màn hình chính TV. Gồm: tự phát tập kế, bước tua lùi / tới (5–60 giây), bộ đệm, ngôn ngữ âm thanh / phụ đề ưu tiên, kiểu chữ phụ đề, cử chỉ chạm đúp / vuốt, PiP, tuỳ chọn TV (Media3 / mpv, tunneling, khớp tần số, tương thích) và bảng phím tắt.
- **TV: đổi chế độ giải mã không cần mở lại app** — áp dụng từ phim tiếp theo.

**Có gì mới trong 2.1.0** (bản lớn trình phát, học theo Fladder; gồm cả 2.0.5 chưa phát hành)
- **TV: trình phát mới Media3** (như Fladder trên Android TV): hình đi thẳng từ chip giải mã ra màn hình, không qua GPU — mượt hơn hẳn trên box yếu (Mi Box S). Âm thanh DTS / TrueHD box không tự giải mã được thì dùng FFmpeg; phụ đề ASS vẽ bằng libass; phụ đề từ server vẫn tự bật như trước. Remote: ◀ ▶ tua 10 giây (giữ: 30 giây), OK / ▲ ▼ hiện thanh điều khiển, Back ẩn thanh rồi thoát. Màn hình chính TV có nút **"Trình phát: Media3 / mpv"** để quay về mpv nếu phim nào không phát được, và **"Tunneling"** (thử khi vẫn giật).
- **TV: khớp tần số màn hình** chờ TV chuyển chế độ xong mới phát tiếp, và trả lại tần số cũ trước khi đóng trình phát (tránh màn đen ở loa / amply HDMI).
- **Windows: một cửa sổ duy nhất.** Trang web nằm trong cửa sổ app; bấm ▶ thì phim phát ngay trong cửa sổ đó (toàn màn hình), đóng phim là trang hiện lại. Hết cảnh trình phát nằm sau, cửa sổ "đứng hình", Win+D không ẩn được. Esc lần đầu thoát toàn màn hình, lần hai đóng phim.
- **Chương phim:** nút chương trước / sau (phím PgUp / PgDn) khi file có chương, kèm tên chương.
- **Phím tắt phụ đề:** Z / X lệch phụ đề ∓100 ms, S hoặc V ẩn / hiện phụ đề, phím số 0–9 nhảy tới 0 %–90 % phim.
- **Kiểu chữ phụ đề:** nút **T** (hoặc "Kiểu chữ" trong bảng phụ đề trên điện thoại): cỡ chữ, viền, chữ đậm, màu (trắng / vàng / xanh nhạt / xám), nền tối sau chữ. Lưu cho lần sau.
- **Điện thoại Android: hình trong hình (PiP).** Đang xem mà bấm Home là phim thu thành cửa sổ nhỏ; vuốt bỏ cửa sổ nhỏ thì phim tạm dừng.

**Có gì mới trong 2.0.5**
- **Phát mượt hơn trên TV box** (học theo mpv-android): giải mã không chép từng khung hình (khung hình đi thẳng vào GPU, phụ đề ASS / PGS vẫn hiện) và vẽ hình nhẹ (bộ phóng hình đơn giản, bỏ khử viền màu / dithering) cho GPU yếu như Mi Box S. Nếu phim không lên hình: màn hình chính TV → "Tương thích: bật" rồi mở lại app.
- **Khớp tần số màn hình** (tuỳ chọn, màn hình chính TV): màn hình chuyển theo phim (24 / 25 / 30 Hz) khi phát, hết giật đều; màn hình có thể tối khoảng 1 giây khi chuyển. Cần TV / màn hình nhận được các chế độ đó.
- **Bỏ chế độ "giải mã trực tiếp"** (không lên hình trên một số box).
- **Quét QR trong app** đọc được QR ghép TV ở màn hình chính TV.
- **Menu app cuộn được**, phần TV (Remote, Xem nhật ký TV) lên đầu.
- **Nhật ký** ghi thêm cảnh báo / lỗi của trình phát (libmpv) để chẩn đoán màn hình đen, giật.

**Có gì mới trong 2.0.4**
- **Windows:** bấm ▶ thì cửa sổ duyệt phim tự thu nhỏ xuống thanh tác vụ để trình phát hiện ra ngay (trước đây trình phát nằm phía sau, phải đóng cửa sổ web mới thấy); đóng trình phát thì cửa sổ web hiện lại.
- **Windows:** thanh tiêu đề cửa sổ web không còn hiện địa chỉ máy chủ.
- **Icon mới** (nút ▶ đỏ TorBox STRM) cho Windows và Android thay cho logo Flutter.
- **Cập nhật:** nếu bản mới đang được tải lên GitHub, app báo thử lại sau 1–2 phút thay vì "HTTP 404". TV box 32-bit (như onn 4K) dùng file `armeabi-v7a`; app tự chọn đúng file khi cập nhật.

**Có gì mới trong 2.0.3**
- **Quét QR ngay trong app** (điện thoại): menu → "Quét mã QR", hoặc nút quét ở màn hình nhập máy chủ. Đọc QR ghép TV, QR đăng nhập TV và mã máy chủ; dùng khi camera của máy mở link `torboxstrm://` bằng trình duyệt. Lần đầu app xin quyền camera.
- **Sửa link đăng nhập TV** (`torboxstrm://device`) không mở được app trên Android.
- **Phụ đề ở chế độ giải mã trực tiếp (TV):** app tự vẽ phụ đề trên cùng (chữ trắng viền đen); phụ đề dạng ảnh (PGS / VobSub) có thông báo thay vì không hiện gì.
- **Remote trên điện thoại tự kết nối lại** khi bật màn hình hoặc bấm phím.
- **Windows:** trình phát luôn hiện trên cửa sổ web khi bấm ▶ (trước đây nằm phía sau); đóng menu app không còn để lại cửa sổ trống.
- **TV box ít RAM:** bộ đệm phát trên TV giảm còn 64 MB để Android không tắt app; nhật ký ghi RAM còn trống và lý do lần chạy trước bị tắt (thiếu RAM, crash…).

**Có gì mới trong 2.0.2** (tự chọn bản theo màn hình cần server `2.0.3-dev` trở lên)
- **Tua bằng remote trên thanh tiến trình:** ▲ ▼ di chuyển lên thanh tiến trình, ◀ ▶ tua xem trước (giờ hiện trên thanh, giữ phím thì tua 10 giây → 30 giây → 1 phút), bấm OK hoặc dừng tay là nhảy tới đó.
- **TV box giải mã nhẹ hơn:** âm thanh DTS-HD Master Audio chỉ giải mã phần lõi DTS (phần lossless chạy bằng CPU, quá nặng với box như onn 4K và làm giật cả hình); nghe qua loa TV không khác.
- **Tự chọn bản vừa màn hình:** app báo độ phân giải màn hình cho trang web; TV box nối màn 1080p ưu tiên bản 1080p thay vì 4K, màn 4K vẫn ưu tiên 4K.

**Có gì mới trong 2.0.1** (cần server `2.0.2`; cài lên cả TV lẫn điện thoại)
- **Điện thoại thành remote TV:** menu → "Remote <tên TV&gt;": ▲ ▼ ◀ ▶ (giữ để lặp), OK, Quay lại, Màn hình chính TV, Phát / tạm dừng. TV nhận phím như remote thật ở mọi màn hình (màn hình chính, trang web, trình phát, hộp thoại). Chọn ô nhập trên TV là ô gõ chữ hiện trên cùng và bàn phím điện thoại tự bật.
- **TV tự kiểm tra cập nhật** và có nút "Cập nhật" ở màn hình chính; hộp thoại cập nhật bấm được bằng remote (OK = Cập nhật).
- **Duyệt đăng nhập TV một chạm** chạy đúng trên Android (link `torboxstrm://device` trước đó bị bỏ qua).
- **Chẩn đoán giật:** nhật ký ghi mỗi lần phải chờ tải (bao lâu, tốc độ tải, bitrate phim, số giây đệm) và thông số phim khi bắt đầu phát; điện thoại xem được **nhật ký của TV** (menu → "Xem nhật ký <tên TV&gt;", có nút Chép).
- **Bớt dừng vặt khi mạng chậm:** hết đệm thì chờ đủ 3 giây dữ liệu mới phát tiếp, tải trước tới 60 giây.

**Có gì mới trong 2.0.0** (cần server `2.0.1`)
- **Phát trên TV mượt hơn:** TV box giải mã **trực tiếp ra màn hình** (trước đây mỗi khung hình bị chép lại để vẽ bằng GPU, 4K / HEVC dễ giật). Mặc định bật trên TV; đổi ở nút "Giải mã" trên màn hình chính của TV hoặc menu app, mở lại app để áp dụng. Ở chế độ này phụ đề hiện dạng chữ thường.
- **Đăng nhập TV bằng QR, duyệt một chạm:** TV hiện QR ngay ở trang đăng nhập; quét bằng camera điện thoại có app, app tự mở trang xác nhận, bấm **Cho phép** là TV vào.
- **Sửa lỗi app bị thoát** khi quét QR / mở link `torboxstrm://` (ghép TV, mã máy chủ).
- **Thông tin phát** có thêm fps, số khung hình bị rơi và số giây đã tải sẵn, để chẩn đoán giật.
- **iPhone / iPad (thử nghiệm):** file `TorBox-STRM-ios.ipa` chưa ký. Tự cài bằng TrollStore (vĩnh viễn), AltStore / SideStore (Apple ID thường, ký lại 7 ngày một lần) hoặc eSign / chứng chỉ riêng. Ghép TV bằng quét QR; nhật ký nằm trong ứng dụng Tệp → Trên iPhone → TorBox STRM. Cập nhật: tải IPA mới rồi cài đè bằng cùng công cụ.
- **Server 2.0.x:** tab Anime và HHTQ, khám phá JAV theo diễn viên (hot trong tháng, phim mới nhất trước, lọc hãng / thể loại, ＋ thêm nhanh bản TorBox có sẵn). Có ngay trong app khi server cập nhật.

**Có gì mới trong 1.1.5** (cần server `1.7.0-dev.12`)
- **Chọn vai trò khi mở lần đầu:** "Điện thoại / máy tính" hay "TV" (Android). Đổi lại: menu điện thoại → "Dùng máy này làm TV"; trên TV → "Dùng như điện thoại".
- **Gõ chữ cho TV từ điện thoại:** chọn ô nhập trên TV (tìm phim, tài khoản, mật khẩu, mã máy chủ), rồi trên điện thoại mở menu → "Điều khiển / gõ chữ trên TV".
- **Đăng nhập trên TV bằng điện thoại:** trang đăng nhập có nút "📱 Đăng nhập bằng điện thoại"; TV hiện QR, điện thoại quét rồi bấm "Cho phép".
- **TV tự nhận máy chủ** khi điện thoại ghép đôi (không phải gõ địa chỉ, địa chỉ vẫn được ẩn).

**1.1.4** (cần server `1.7.0-dev.11`)
- **Mã máy chủ:** admin vào Cài đặt → Tài khoản → "📱 Mã máy chủ cho app" để lấy mã `TBS1-…` và QR. Người dùng quét QR bằng camera hoặc dán mã thay cho địa chỉ; app sẽ hiện "Máy chủ riêng" thay cho domain ở mọi chỗ, nhật ký cũng che domain.
- **🎲 Ngẫu nhiên** ở tab Phim / Series / JAV (không lẫn nhau, theo bộ lọc đang xem): xúc xắc lăn, rồi tự phát sau 5 giây.
- **Tìm torrent thêm 6 nguồn:** Knaben, torrents-csv, LimeTorrents, RuTor, SubsPlease, Knaben JAV. Bản đã cache trên TorBox vẫn lên đầu và được kiểm nhanh hơn.
- **Tìm bản cả mùa:** lấy thêm gói từ AIOStreams, ghi rõ "Đủ mùa (10/10)" / "Thiếu tập (4/10)" / "Chỉ 1 tập"; tự lấy chỉ chọn gói, không lấy bản lẻ một tập.
- **Phát nhanh hơn:** mở trang phim là tải sẵn link phát và phụ đề; khi tập đang xem qua 70% thì chuẩn bị sẵn tập kế.
- **Kết nối TV:** có nút "Tìm TV trong mạng".
- **Cập nhật:** vẫn kiểm tra được khi GitHub giới hạn lượt hỏi (HTTP 403).

**1.1.3** (cần server `1.7.0-dev.10`)
- **Phát nhanh hơn:** mở trang phim là server xin sẵn link phát; bấm ▶ là phụ đề được tải cùng lúc; server hỏi các nguồn phụ đề song song. Nhật ký ghi thời gian từng bước để đo tiếp trên máy thật.
- **Windows:** khi duyệt phim chỉ còn cửa sổ web; bấm ▶ thì player mở toàn màn hình, Esc quay lại web.
- **Android:** app tự kiểm tra cập nhật 30 phút một lần và mỗi lần quay lại app. Menu của app (cập nhật, máy chủ, kết nối TV, nhật ký) mở được từ nút tài khoản 👤 ▾ trên trang web → "📱 Ứng dụng". Android cũng có mục Nhật ký.

**1.1.2** (cần server `1.7.0-dev.9`)
- **Android TV:** cài cùng APK lên TV box / TV Android (`arm64-v8a`; máy 32-bit dùng `armeabi-v7a`). App trên TV hiện mã QR. Quét bằng camera điện thoại để kết nối, rồi bấm ▶ trên điện thoại và chọn "Phát trên TV". TV phát thẳng từ server, điện thoại thành remote (tua, tập, âm thanh, phụ đề, âm lượng). Remote TV: ◀ ▶ tua, OK phát/dừng, Back thoát. Duyệt phim ngay trên TV thì trang tự bật chế độ TV. TV và điện thoại phải cùng mạng Wi-Fi.
- **Windows:** trang web mở trong cửa sổ WebView2 riêng (sửa lỗi cửa sổ tối, không hiện trang đăng nhập); bấm ▶ thì phát trong app. Menu → "Hiện web trong cửa sổ app" để quay về cách cũ. Có mục **Nhật ký** để gửi log khi gặp lỗi.
- **Chỉ phát trong app:** bỏ nút mở bằng player ngoài, copy link video và playlist .m3u. Trong app mọi nút ▶ mở player của app; trên trình duyệt thì mở player web.
- **Thư viện:** phim/tập đã chọn khi phát từ AIOStreams được gán đúng, không còn rơi vào "Khác" / "Cần xem lại". Phim phát trước đây cũng được sửa lại tự động.
- **Android:** trang trong app hiển thị giống Chrome (hết khoảng trống lớn, chữ không bị phóng to).

Native TorBox STRM app: browse the TorBox STRM web UI and play in a libmpv player (Fladder-style controls).

**Server:** needs TorBox STRM `2.0.2` or later (`1.7.0-dev.12` for the app features before 2.0.0) for everything above (`1.7.0-dev.5`+ for the in-app player).

**Updates:** the app checks this page for new releases and installs them (Android asks for permission to install apps once). Builds from 0.4.3 on are signed with a fixed release key; if you installed 0.4.0–0.4.2, uninstall it once before installing this version.

| Platform | File |
| --- | --- |
| Windows 10/11 x64 | `TorBox-STRM-windows-x64-setup.exe` (installer, no admin rights, Start menu shortcut) or `TorBox-STRM-windows-x64-portable.zip` (extract the whole folder, then run `TorBoxSTRM.exe`). Uses the system WebView2 runtime. |
| Linux x64 / arm64 | `TorBox-STRM-linux-*.tar.gz` (needs `libwebkit2gtk-4.1-0` and `libmpv2`, see README-linux.txt) |
| iPhone / iPad (iOS 15+) | `TorBox-STRM-ios.ipa`: unsigned, install with TrollStore, AltStore, SideStore or your own certificate. Pair a TV by scanning its QR code (iOS blocks LAN discovery). |
| Android 7.0+ | `TorBox-STRM-android-arm64-v8a.apk` for most phones; `armeabi-v7a` for 32-bit Android (many TV boxes such as onn 4K, older phones). The app picks the right one when it updates itself |

The Android APKs are signed with a @ANDROID_SIGNING@. Checksums are in `SHA256SUMS.txt`.

Verified end to end on Linux arm64 against a local server (browse, login, play, seek, track switching, next episode, progress sync, error/retry). Windows and Android builds come from CI and still need checking on real devices, including HDR output and hardware decoding.
