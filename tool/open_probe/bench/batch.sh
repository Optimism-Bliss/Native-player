#!/bin/bash
# Lượt 7: cũ / mới lần cuối, phim nhẹ và phim nặng; tua khi đường truyền đã rảnh
export N=${N:-5}; B=tool/open_probe/bench
F="ffmpeg -hide_banner -loglevel error -y"
(cd media; $F -f lavfi -i "testsrc2=s=1920x1080:r=24:d=30,noise=alls=12:allf=t" -f lavfi -i "sine=f=440:r=48000:d=30" -c:v libx264 -preset veryfast -b:v 24M -maxrate 30M -bufsize 40M \
  -x264-params "keyint=120:min-keyint=120:scenecut=0" -pix_fmt yuv420p -c:a aac -b:a 128k nangb.mkv
$F -stream_loop 29 -i nangb.mkv -i vi.srt -i en.srt -i ja.srt -map 0:v -map 0:a -map 0:a -map 1 -map 2 -map 3 -metadata:s:a:0 language=eng -metadata:s:a:1 language=jpn \
  -metadata:s:s:0 language=vie -metadata:s:s:1 language=eng -metadata:s:s:2 language=jpn -c:v copy -c:a copy -c:s srt nang.mkv; ls -la nang.mkv)
for f in thuc.mkv nang.mkv thuc-end.mp4; do
  echo "## $f"
  for m in cũ mới-nguội mới; do python3 $B/bench3.py $m $f 0; done
  for m in cũ mới-nguội mới; do SEEKS="600 300" python3 $B/bench3.py $m $f 403; done
done
for m in cũ mới; do SEEKS="150" python3 $B/bench3.py $m hdr.mkv 103; done
echo "## tua khi đường truyền đã rảnh (chờ 25 giây)"; for m in cũ mới; do N=2 GAP=25 SEEKS="600" python3 $B/bench3.py $m thuc.mkv 100; done
