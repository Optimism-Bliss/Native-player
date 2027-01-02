#!/bin/bash
# Phim thử 15 phút: khung khoá mỗi 5 giây, hai tiếng, ba phụ đề; moov ở cuối; HDR10 HEVC 10-bit
set -e
D=$1; mkdir -p "$D"; cd "$D"
F="ffmpeg -hide_banner -loglevel error -y"
$F -f lavfi -i "testsrc2=s=${SIZE:-1280x720}:r=24:d=30,noise=alls=18:allf=t" -f lavfi -i "sine=f=440:r=48000:d=30" -c:v libx264 -preset ${PRESET:-ultrafast} -b:v ${RATE:-6M} -maxrate ${RATE:-6M} -bufsize 20M \
  -x264-params "keyint=120:min-keyint=120:scenecut=0" -pix_fmt yuv420p -color_primaries bt709 -color_trc bt709 -colorspace bt709 -c:a aac -b:a 128k base.mkv
for l in vi en ja; do for i in $(seq 0 299); do t=$((i*3)); printf '%d\n%02d:%02d:%02d,000 --> %02d:%02d:%02d,500\n%s câu %d\n\n' $((i+1)) $((t/3600)) $((t/60%60)) $((t%60)) $((t/3600)) $((t/60%60)) $((t%60+2)) $l $i; done > $l.srt; done
$F -stream_loop 29 -i base.mkv -i vi.srt -i en.srt -i ja.srt -map 0:v -map 0:a -map 0:a -map 1 -map 2 -map 3 -metadata:s:a:0 language=eng -metadata:s:a:1 language=jpn \
  -metadata:s:s:0 language=vie -metadata:s:s:1 language=eng -metadata:s:s:2 language=jpn -c:v copy -c:a copy -c:s srt film.mkv
cp film.mkv film2.mkv
$F -i film.mkv -t 40 -map 0 -c copy ngan.mkv
$F -stream_loop 29 -i base.mkv -map 0:v -map 0:a -map 0:a -c copy film-end.mp4
$F -f lavfi -i "testsrc2=s=1280x720:r=24:d=20,format=yuv420p10le" -f lavfi -i "sine=f=440:r=48000:d=20" -c:v libx265 -preset ultrafast -b:v 4M \
  -x265-params "log-level=error:keyint=48:hdr10=1:repeat-headers=1:colorprim=bt2020:transfer=smpte2084:colormatrix=bt2020nc:master-display=G(13250,34500)B(7500,3000)R(34000,16000)WP(15635,16450)L(10000000,1):max-cll=1000,400" \
  -color_primaries bt2020 -color_trc smpte2084 -colorspace bt2020nc -c:a aac hdrbase.mkv
$F -stream_loop 9 -i hdrbase.mkv -c copy hdr.mkv
# giống phim thật hơn: nhiễu nhẹ, có khung B, khung khoá ~200-300 KB
if [ -n "$REAL" ]; then
$F -f lavfi -i "testsrc2=s=1920x1080:r=24:d=30,noise=alls=5:allf=t" -f lavfi -i "sine=f=440:r=48000:d=30" -c:v libx264 -preset veryfast -b:v 6M -maxrate 8M -bufsize 12M \
  -x264-params "keyint=120:min-keyint=120:scenecut=0" -pix_fmt yuv420p -color_primaries bt709 -color_trc bt709 -colorspace bt709 -c:a aac -b:a 128k real.mkv
$F -stream_loop 29 -i real.mkv -i vi.srt -i en.srt -i ja.srt -map 0:v -map 0:a -map 0:a -map 1 -map 2 -map 3 -metadata:s:a:0 language=eng -metadata:s:a:1 language=jpn \
  -metadata:s:s:0 language=vie -metadata:s:s:1 language=eng -metadata:s:s:2 language=jpn -c:v copy -c:a copy -c:s srt thuc.mkv
$F -stream_loop 29 -i real.mkv -map 0:v -map 0:a -map 0:a -c copy thuc-end.mp4
ffprobe -v error -select_streams v -skip_frame nokey -show_entries frame=pkt_size -of csv=p=0 real.mkv | head -4
fi
ls -la
