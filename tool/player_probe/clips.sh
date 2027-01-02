#!/bin/bash
# Clips with a red border (shows cropping), long GOP like films (a seek costs seconds), Vietnamese subtitle, sound.
set -e
mkdir -p "$1/media"
# one line every 2 s: a single long line would be missing after the start seek
for i in $(seq 0 119); do
  t=$((i * 2)); printf '%d\n00:%02d:%02d,000 --> 00:%02d:%02d,950\nPhụ đề thử nghiệm số %d: một câu thật dài để kiểm hai mép màn hình có bị cắt chữ hay không\n\n' $((i + 1)) $((t / 60)) $((t % 60)) $((t / 60)) $((t % 60 + 1)) $i
done > "$1/s.srt"
gen() {
  ffmpeg -v error -y -f lavfi -i "testsrc2=s=$2x$3:r=24:d=$4" -f lavfi -i "sine=440:d=$4:r=48000" -i "$1/s.srt" \
    -vf "drawbox=0:0:iw:ih:red:12,format=yuv420p" -c:v libx264 -preset veryfast -crf 30 -g 240 -keyint_min 240 \
    -sc_threshold 0 -bf 3 -c:a aac -b:a 48k -c:s srt -metadata:s:s:0 language=vie -shortest "$1/media/$5"
}
gen "$1" 1280 720 240 wide.mkv & gen "$1" 1920 800 60 scope.mkv & gen "$1" 640 360 120 small.mkv & wait
ffmpeg -v error -y -f lavfi -i "testsrc2=s=3840x2160:r=60:d=70" -f lavfi -i "sine=440:d=70:r=48000" -vf "drawbox=0:0:iw:ih:red:36,format=yuv420p" -c:v libx264 -preset ultrafast -b:v 25M -g 120 -c:a aac "$1/media/uhd60.mp4"
ffmpeg -v error -y -i "$1/media/uhd60.mp4" -c copy -bsf:v h264_metadata=colour_primaries=1:transfer_characteristics=1:matrix_coefficients=1:video_full_range_flag=0 "$1/media/uhd60tag.mp4"
ls -l "$1/media"
