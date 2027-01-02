#!/bin/bash
# Lượt 5: mổ từng mốc của một lần mở và một lần tua
B=tool/open_probe/bench
python3 $B/soi.py thuc.mkv 403
python3 $B/soi.py thuc.mkv 403 demuxer-mkv-subtitle-preroll=no
python3 $B/soi.py thuc-end.mp4 403
python3 $B/soi.py thuc.mkv 0
