#!/bin/bash
# chạy trong máy giả lập của CI: run.sh <RTT ms> <lạnh> <ấm> <bản…>
RTT=$1; COLD=$2; WARM=$3; shift 3; mkdir -p out
sed "s#CERTDIR#$PWD/ca#g" tool/td_android/nginx.conf > /tmp/td-nginx.conf
python3 tool/td_android/host.py out > out/host.log 2>&1 & H=$!
sudo systemctl stop nginx apache2 2>/dev/null; nginx -c /tmp/td-nginx.conf; sleep 1
bash tool/td_android/net.sh "$RTT"
curl -sk -o /dev/null -w 'bat tay tcp %{time_connect} tls %{time_appconnect} tong %{time_total} h%{http_version}\n' https://127.0.0.1:8443/health || { cat /tmp/td-nginx.err; exit 1; }
adb root; sleep 3; adb wait-for-device; for i in $(seq 60); do adb shell pm path android 2>/dev/null | grep -q package: && adb shell cmd activity help >/dev/null 2>&1 && break; sleep 5; done; sleep ${CALM:-0}; adb shell pm path android; adb shell settings put global package_verifier_enable 0; adb shell settings put secure immersive_mode_confirmations confirmed
for v in "$@"; do ls -l apk/$v.apk; adb install -r -g "apk/$v.apk"; done
sleep ${SETTLE:-20}
[ "$COLD" != 0 ] && python3 -u tool/td_android/drive.py "$COLD" "$WARM" "$@"
[ -n "$VIDEO" ] && python3 tool/td_android/video.py "$@" | tee out/video.txt
[ -n "$EYES" ] && python3 tool/td_android/hinh.py "$EYES" "$@" 2>&1 | tee out/hinh.txt
[ -n "$SCROLL" ] && { python3 tool/td_android/cuon.py "$@" 2>&1 | tee out/cuon.txt; python3 tool/td_android/tuyen.py "$@" 2>&1 | tee out/tuyen.txt; }
[ -n "$TRACE" ] && { pip install -q perfetto 2>&1 | tail -1; python3 tool/td_android/trace.py "$@" 2>&1 | tee out/vet.txt; }
[ -n "$CHECK" ] && python3 tool/td_android/check.py "$CHECK" 2>&1 | tee out/kiem.log
adb logcat -d | grep -i "FATAL\|AndroidRuntime\|TD " | tail -20
kill $H; kill $(cat /tmp/td-nginx.pid) 2>/dev/null; cat ~/td-net-clean 2>/dev/null; sudo tc qdisc del dev lo root; exit 0
