#!/bin/bash
P=io.github.optimismbliss.torboxstrm; A=$P/io.github.optimismbliss.torbox_strm_player.MainActivity; bad=0
python3 tool/news_probe/news_host.py out >/dev/null 2>&1 &
trap 'kill $(jobs -p) 2>/dev/null' EXIT
ok() { if eval "$2"; then echo "ĐẠT  $1"; else echo "HỎNG $1"; bad=1; fi | tee -a out/ket-qua.txt; eval "$2" || bad=1; }
n() { adb shell dumpsys notification --noredact | tr -d '\r' > out/noti-$1.txt; }
job() { adb shell cmd jobscheduler run -f $P 4711; sleep 8; }
asks() { grep -c HỎI out/host.log || true; }
adb install -r "$1" >/dev/null; adb reverse tcp:8766 tcp:8766; adb shell pm grant $P android.permission.POST_NOTIFICATIONS 2>/dev/null
adb shell am start -n $A >/dev/null; sleep 12
adb shell dumpsys jobscheduler $P | tr -d '\r' > out/job.txt
ok "đã đặt lịch, sống qua khởi động lại" "grep -q 'EpisodeNewsJob' out/job.txt && grep -qi 'PERSISTED' out/job.txt"
adb shell input keyevent HOME; for i in 1 2 3 4 5 6; do sleep 3; adb shell am kill $P; sleep 1; [ -z "$(adb shell pidof $P)" ] && break; done
ok "app đã tắt" "[ -z \"\$(adb shell pidof $P)\" ]"
cp tool/news_probe/items.json out/items; b=$(asks); job; n 1
ok "có hỏi máy chủ kèm token" "[ \$(asks) -gt $b ] && tail -1 out/host.log | grep -q 'token=w2.0.0.1.abc'"
ok "hai thông báo đúng chữ" "grep -q 'Tập 205–206 đã có để xem' out/noti-1.txt && grep -q 'Mùa 2 tập 3 đã có để xem' out/noti-1.txt && grep -q 'Phàm Nhân Tu Tiên' out/noti-1.txt"
adb shell cmd statusbar expand-notifications; sleep 3; adb exec-out screencap -p > out/thong-bao.png
at() { adb shell uiautomator dump /sdcard/u.xml >/dev/null; adb pull /sdcard/u.xml out/u.xml >/dev/null; python3 - "$1" <<'PY'
import re,sys
s=open('out/u.xml',encoding='utf-8').read(); m=re.search(r'text="'+sys.argv[1]+r'"[^>]*bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]',s)
if m: print((int(m[1])+int(m[3]))//2,(int(m[2])+int(m[4]))//2)
PY
}
# Android 14+ gộp hai thông báo: mở nhóm ra
g=$(at 2); [ -n "$g" ] && { adb shell input tap $g; sleep 2; adb exec-out screencap -p > out/mo-nhom.png; }
xy=$(at "Tiên Nghịch")
echo "chạm $xy"; adb shell input tap $xy; sleep 10; adb exec-out screencap -p > out/sau-khi-cham.png
ok "chạm thông báo mở app đúng bộ" "grep -q 'LINK lúc mở: tv|凡人 & a|2026' out/host.log"
n 2; ok "chạm rồi thì thông báo đó mất" "! grep -q 'Mùa 2 tập 3 đã' <(grep -v -i 'history\|archive' out/noti-2.txt | sed '/NotificationRecord/,\$!d' | sed '/mArchive/,\$d')"
adb shell input keyevent HOME; sleep 1; job; n 3
ok "cùng tập thì không báo lại" "! grep -q 'Mùa 2 tập 3 đã' <(sed '/NotificationRecord/,\$!d' out/noti-3.txt | sed '/mArchive/,\$d')"
sed -i 's/206\]/207]/;s/"count":2/"count":3/' out/items; job; n 4
ok "tập mới hơn thì báo tiếp" "grep -q 'Tập 205–207 đã có để xem' out/noti-4.txt"
echo 401 > out/status; job; b=$(asks); job
ok "máy chủ từ chối thì thôi hỏi" "[ \$(asks) -eq $b ]"
echo 200 > out/status; adb shell am force-stop $P; adb shell am start -n $A >/dev/null; sleep 10; b=$(asks); job
ok "mở lại app thì hỏi tiếp" "[ \$(asks) -gt $b ]"
echo off > out/mode; adb shell am force-stop $P; adb shell am start -n $A >/dev/null; sleep 10; adb shell dumpsys jobscheduler $P | tr -d '\r' > out/job2.txt
ok "tắt thì bỏ lịch" "grep -q 'JOB #.*/4711' out/job.txt && ! grep -q 'JOB #.*/4711' out/job2.txt"
adb logcat -d | grep -i "EpisodeNews\|FATAL\|AndroidRuntime" | tail -30 > out/logcat.txt; cat out/host.log out/ket-qua.txt out/logcat.txt
grep -q HỎNG out/ket-qua.txt && exit 1 || exit 0
