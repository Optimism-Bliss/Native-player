#!/bin/bash
# Lượt 4: đọc bù phụ đề của demuxer MKV khi nhảy (demuxer-mkv-subtitle-preroll); phim nặng hơn
export N=${N:-5}; B=tool/open_probe/bench
# phim 24 Mbit/s (cỡ 4K WEB-DL), có phụ đề nhúng, khung khoá mỗi 5 giây
F="ffmpeg -hide_banner -loglevel error -y"
(cd media; $F -f lavfi -i "testsrc2=s=1920x1080:r=24:d=30,noise=alls=12:allf=t" -f lavfi -i "sine=f=440:r=48000:d=30" -c:v libx264 -preset veryfast -b:v 24M -maxrate 30M -bufsize 40M \
  -x264-params "keyint=120:min-keyint=120:scenecut=0" -pix_fmt yuv420p -c:a aac -b:a 128k nangb.mkv
$F -stream_loop 29 -i nangb.mkv -i vi.srt -i en.srt -i ja.srt -map 0:v -map 0:a -map 0:a -map 1 -map 2 -map 3 -metadata:s:a:0 language=eng -metadata:s:a:1 language=jpn \
  -metadata:s:s:0 language=vie -metadata:s:s:1 language=eng -metadata:s:s:2 language=jpn -c:v copy -c:a copy -c:s srt nang.mkv; ls -la nang.mkv)
for f in thuc.mkv nang.mkv; do
  echo "## $f"
  SEEKS="600 300" python3 $B/bench3.py cũ $f 403
  for o in index no; do echo "# đọc bù: $o"; for m in mới-nguội mới; do SEEKS="600 300" python3 $B/bench3.py $m $f 403 demuxer-mkv-subtitle-preroll=$o; done; done
  echo "# đọc bù: index, lùi nhiều nhất một khung khoá"; SEEKS="600 300" python3 $B/bench3.py mới $f 403 demuxer-mkv-subtitle-preroll-secs-index=0
done
