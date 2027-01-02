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
# the app takes films of a few seconds for a "file not found" notice
ffmpeg -v error -y -stream_loop 11 -i "$(dirname "$0")/media/hdr10.mkv" -c copy "$1/media/hdrlong.mkv"
# 10-bit SDR HEVC, and a phone film lying on its side
ffmpeg -v error -y -i "$1/media/wide.mkv" -map 0:v -map 0:a -t 100 -vf format=yuv420p10le -c:v libx265 -preset ultrafast -x265-params log-level=none -c:a copy "$1/media/ten.mkv" &
ffmpeg -v error -y -i "$1/media/wide.mkv" -map 0:v -map 0:a -t 100 -c copy "$1/media/up0.mp4" && ffmpeg -v error -y -display_rotation 90 -i "$1/media/up0.mp4" -c copy "$1/media/up.mp4"
wait
ls -l "$1/media"
