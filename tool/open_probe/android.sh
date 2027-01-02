#!/bin/bash
# Chạy trong máy giả lập: cài app thử rồi chờ nó xong
adb root; sleep 3; adb wait-for-device
adb shell settings put global hide_error_dialogs 1
# màn hình nhỏ: máy giả lập vẽ bằng CPU, màn to thì vòng quay chờ ăn hết máy
adb shell wm size 360x780; adb shell wm density 160
adb reverse tcp:8765 tcp:8765
python3 tool/open_probe/host.py out &
ROOT=$PWD/media ORIGIN_IP=127.0.0.1 CDN_IP=127.0.0.1 SEEN_AS=10.0.2.2 LOG=out/requests.jsonl python3 tool/open_probe/srv.py &
adb install -r "$1"
adb logcat -c; adb logcat > out/logcat.txt &
sleep 5
adb shell am start -n io.github.optimismbliss.torboxstrm/io.github.optimismbliss.torbox_strm_player.MainActivity
for i in $(seq 1 130); do [ -f out/done ] && break; sleep 4; done
[ -f out/done ] && echo finished || { echo TIMEOUT; adb exec-out screencap -p > out/timeout.png; timeout 60 adb shell 'debuggerd -b $(pidof io.github.optimismbliss.torboxstrm)' > out/stacks.txt 2>&1; }
adb logcat -d -b crash > out/crash.txt
kill $(jobs -p) 2>/dev/null
[ -f out/done ]
