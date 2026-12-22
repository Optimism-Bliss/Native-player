#!/bin/bash
# Clips with a red border (shows cropping), long GOP like films (a seek costs seconds), Vietnamese subtitle, sound.
set -e
mkdir -p "$1/media"
printf '1\n00:00:00,000 --> 00:05:00,000\nPhụ đề thử nghiệm: đổi tỉ lệ\n' > "$1/s.srt"
gen() {
  ffmpeg -v error -y -f lavfi -i "testsrc2=s=$2x$3:r=24:d=$4" -f lavfi -i "sine=440:d=$4:r=48000" -i "$1/s.srt" \
    -vf "drawbox=0:0:iw:ih:red:12,format=yuv420p" -c:v libx264 -preset veryfast -crf 30 -g 240 -keyint_min 240 \
    -sc_threshold 0 -bf 3 -c:a aac -b:a 48k -c:s srt -metadata:s:s:0 language=vie -shortest "$1/media/$5"
}
gen "$1" 1280 720 240 wide.mkv & gen "$1" 1920 800 60 scope.mkv & wait
ls -l "$1/media"
