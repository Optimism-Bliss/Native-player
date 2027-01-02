#!/bin/bash
# Lượt 8: tua dò cảnh (3 giây một lần) khi đọc trước 300 giây và khi chỉ 30 giây lúc mới nhảy
export N=${N:-5}; B=tool/open_probe/bench
for f in thuc.mkv thuc-end.mp4; do for g in 1.5 3; do
  echo "## $f, tua cách nhau $g giây: đọc trước 300 / 60 / 30 / 15 giây"
  for c in 300 60 30 15; do GAP=$g SEEKS="600 300 700 200" python3 $B/bench3.py mới $f 403 cache-secs=$c demuxer-readahead-secs=$((c<60?c:60)); done
done; done
