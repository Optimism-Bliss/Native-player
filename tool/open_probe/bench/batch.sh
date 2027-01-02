#!/bin/bash
# Lượt 3: cả cách mở cũ / mới của app với FFmpeg 9.1; đổi tiếng / phụ đề
export N=${N:-5}; B=tool/open_probe/bench
for f in thuc.mkv thuc-end.mp4; do
  for m in cũ mới-nguội mới; do python3 $B/bench3.py $m $f 0; done
  for m in cũ mới-nguội mới; do SEEKS="600 300" python3 $B/bench3.py $m $f 403; done
done
for m in cũ mới; do SEEKS="150" python3 $B/bench3.py $m hdr.mkv 103; done
echo "## đổi tiếng / phụ đề khi đang tải hết tốc lực"; N=3 python3 $B/track2.py
echo "## khi đã đủ 30 giây phía trước"; N=3 WARM=6 python3 $B/track2.py cache-secs=30
