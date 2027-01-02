#!/bin/bash
# Lượt 12: bản cuối so với bản cũ — hình đầu, chạy đều, tua dò cảnh 3 giây một lần
export N=${N:-5}; B=tool/open_probe/bench
F="ffmpeg -hide_banner -loglevel error -y"
[[ $FILES == nang.mkv ]] && (cd media; $F -f lavfi -i "testsrc2=s=1920x1080:r=24:d=30,noise=alls=12:allf=t,fade=in:st=0:d=3" -f lavfi -i "sine=f=440:r=48000:d=30" -c:v libx264 -preset veryfast -b:v 24M -maxrate 30M -bufsize 40M \
  -x264-params "keyint=120:min-keyint=120:scenecut=0" -pix_fmt yuv420p -c:a aac -b:a 128k nangb.mkv
$F -stream_loop 29 -i nangb.mkv -i vi.srt -map 0:v -map 0:a -map 1 -c:v copy -c:a copy -c:s srt nang.mkv)
[[ $FILES == thuc.mkv ]] && FILES="thuc.mkv thuc-end.mp4"
export TTFB=$TTFBS
echo "### CDN nghĩ $TTFB giây trước mỗi câu trả lời"
for f in $FILES; do
  for s in 403 0; do for m in cũ mới; do python3 $B/bench4.py $m $f $s; done; done
  for m in cũ mới; do GAP=3 SEEKS="600 300 700 200" python3 $B/bench3.py $m $f 403; done
done
# lượt 12 lần hai
