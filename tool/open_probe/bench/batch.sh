#!/bin/bash
# Lượt 11: mở xong phim có chạy đều không
export N=${N:-5}; B=tool/open_probe/bench
L() { echo "stream-lavf-o=tcp_nodelay=1,initial_request_size=$1,short_seek_size=$1"; }
F="ffmpeg -hide_banner -loglevel error -y"
(cd media; $F -f lavfi -i "testsrc2=s=1920x1080:r=24:d=30,noise=alls=12:allf=t,fade=in:st=0:d=3" -f lavfi -i "sine=f=440:r=48000:d=30" -c:v libx264 -preset veryfast -b:v 24M -maxrate 30M -bufsize 40M \
  -x264-params "keyint=120:min-keyint=120:scenecut=0" -pix_fmt yuv420p -c:a aac -b:a 128k nangb.mkv
$F -stream_loop 29 -i nangb.mkv -i vi.srt -map 0:v -map 0:a -map 1 -c:v copy -c:a copy -c:s srt nang.mkv)
for t in 0 0.1; do for f in thuc.mkv nang.mkv thuc-end.mp4; do for s in 403 0; do
  echo "## $f @$s, CDN nghĩ $t giây trước mỗi câu trả lời"
  TTFB=$t python3 $B/bench4.py cũ $f $s
  echo -n "không yêu cầu nhỏ:  "; python3 $B/bench4.py mới $f $s stream-lavf-o=tcp_nodelay=1
  for z in 524288 1048576 2097152; do echo -n "$((z/1024)) KB:  "; python3 $B/bench4.py mới $f $s "$(L $z)"; done
done; done; done
