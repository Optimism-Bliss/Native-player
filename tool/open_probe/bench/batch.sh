#!/bin/bash
# Lượt 6: 302 tại máy có / không Accept-Ranges (FFmpeg có dùng lại kết nối không); cỡ yêu cầu đầu
export N=${N:-5}; B=tool/open_probe/bench
L() { echo "stream-lavf-o=tcp_nodelay=1,initial_request_size=$1,short_seek_size=$1"; }
for f in thuc.mkv thuc-end.mp4; do
  echo "## $f @403: đang dùng (không Accept-Ranges)"; AR=0 SEEKS="600" python3 $B/bench3.py mới $f 403
  for s in 131072 262144 524288 1048576; do echo "## $f @403: Accept-Ranges, yêu cầu đầu $((s/1024)) KB"; SEEKS="600" python3 $B/bench3.py mới $f 403 "$(L $s)"; done
done
echo "## từ đầu"; AR=0 python3 $B/bench3.py mới thuc.mkv 0; for s in 131072 262144 524288; do python3 $B/bench3.py mới thuc.mkv 0 "$(L $s)"; done
echo "## HDR"; AR=0 python3 $B/bench3.py mới hdr.mkv 103; for s in 131072 262144 524288; do python3 $B/bench3.py mới hdr.mkv 103 "$(L $s)"; done
python3 $B/soi.py thuc.mkv 403
python3 $B/soi.py thuc-end.mp4 403
