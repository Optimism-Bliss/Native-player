#!/bin/bash
# Lượt 9: phim bắt đầu bằng hình đen (như phim thật: khung đầu rất nhỏ); cỡ yêu cầu đầu
export N=${N:-5}; B=tool/open_probe/bench
L() { echo "stream-lavf-o=tcp_nodelay=1,initial_request_size=$1,short_seek_size=$1"; }
F="ffmpeg -hide_banner -loglevel error -y"
(cd media; for v in "den 6M 8M 12M 5" "dennang 24M 30M 40M 12"; do set -- $v
  $F -f lavfi -i "testsrc2=s=1920x1080:r=24:d=30,noise=alls=$5:allf=t,fade=in:st=0:d=3" -f lavfi -i "sine=f=440:r=48000:d=30" -c:v libx264 -preset veryfast -b:v $2 -maxrate $3 -bufsize $4 \
    -x264-params "keyint=120:min-keyint=120:scenecut=0" -pix_fmt yuv420p -c:a aac -b:a 128k $1b.mkv
  $F -stream_loop 29 -i $1b.mkv -i vi.srt -i en.srt -i ja.srt -map 0:v -map 0:a -map 0:a -map 1 -map 2 -map 3 -metadata:s:a:0 language=eng -metadata:s:a:1 language=jpn \
    -metadata:s:s:0 language=vie -metadata:s:s:1 language=eng -metadata:s:s:2 language=jpn -c:v copy -c:a copy -c:s srt $1.mkv
  ls -la $1.mkv; ffprobe -v error -select_streams v -show_entries packet=size -read_intervals %+0.2 -of csv=p=0 $1.mkv | head -3 | tr '\n' ' '; echo; done)
for f in den.mkv dennang.mkv nang.mkv; do [ -f media/$f ] || continue
  for s in 65536 131072 262144 524288 1048576 2097152; do echo "## $f @403: yêu cầu đầu $((s/1024)) KB"; python3 $B/bench3.py mới $f 403 "$(L $s)"; done
done
echo "## không có"; python3 $B/bench3.py mới den.mkv 403 stream-lavf-o=tcp_nodelay=1
python3 $B/soi.py den.mkv 403
