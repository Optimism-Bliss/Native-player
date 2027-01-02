#!/bin/bash
# So cách mở / tua trên mạng giả (100 Mbit/s, hàng đợi 100 ms)
export N=${N:-5}
b() { local t="$1"; shift; echo "## $t"; env "$@"; }
B="python3 tool/open_probe/bench/bench1.py"; O="stream-lavf-o=tcp_nodelay=1"; CD=$PWD/mpv-cache; mkdir -p $CD; export CD
b "gốc 0"                        SEEKS="600 610 300" $B film.mkv 0
b "gốc 403"                      SEEKS="600 610 300" $B film.mkv 403
b "thẳng 0"                      DIRECT=1 SEEKS="600 610 300" $B film.mkv 0 $O
b "thẳng 403"                    DIRECT=1 SEEKS="600 610 300" $B film.mkv 403 $O
b "thẳng 403, khung khoá"        DIRECT=1 SEEKS="603k 300k" $B film.mkv 403 $O hr-seek=no
for r in 262144 524288 1048576 2097152; do
b "thẳng 403, khoá, giữ kết nối, yêu cầu đầu $r" DIRECT=1 SHOW=$([ $r = 524288 ] && echo 1) SEEKS="603k 303k" $B film.mkv 403 $O,initial_request_size=$r hr-seek=no
done
b "như trên + request_size 8M"   DIRECT=1 SEEKS="603k 303k" $B film.mkv 403 $O,initial_request_size=524288,request_size=8388608 hr-seek=no
b "thẳng 403, framedrop"         DIRECT=1 SEEKS="603 303" $B film.mkv 403 $O hr-seek-framedrop=yes
b "thẳng, rcvbuf 1M"             DIRECT=1 SEEKS="603 303 603k 303k" $B film.mkv 403 $O,recv_buffer_size=1000000
b "thẳng, đệm 40M đã đầy"        DIRECT=1 GAP=5 SEEKS="603 303 603k 303k" $B film.mkv 403 $O demuxer-max-bytes=40M
b "thẳng, đệm 150M chưa đầy"     DIRECT=1 GAP=5 SEEKS="603 303 603k 303k" $B film.mkv 403 $O demuxer-max-bytes=150M
b "thẳng, đệm ra đĩa"            DIRECT=1 GAP=5 SEEKS="603 303" $B film.mkv 403 $O demuxer-max-bytes=150M cache-on-disk=yes demuxer-cache-dir=$CD
b "stream-buffer 128K"           DIRECT=1 SEEKS="603k 303k" $B film.mkv 403 $O hr-seek=no stream-buffer-size=128K
b "stream-buffer 1M"             DIRECT=1 SEEKS="603k 303k" $B film.mkv 403 $O hr-seek=no stream-buffer-size=1M
b "MP4 cuối gốc 403"             SEEKS="603 303" $B film-end.mp4 403
b "MP4 cuối thẳng 403"           DIRECT=1 SEEKS="603 303" $B film-end.mp4 403 $O
b "MP4 cuối thẳng 403 khoá"      DIRECT=1 SHOW=1 SEEKS="603k 303k" $B film-end.mp4 403 $O hr-seek=no
b "MP4 cuối khoá, giữ kết nối"   DIRECT=1 SHOW=1 SEEKS="603k 303k" $B film-end.mp4 403 $O,initial_request_size=524288 hr-seek=no
b "MP4 đầu thẳng 403 khoá"       DIRECT=1 $B film-fast.mp4 403 $O hr-seek=no
