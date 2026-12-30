#!/bin/bash
# Runs inside the emulator action: installs the probe and waits for it.
adb root; sleep 3; adb wait-for-device
adb shell wm size 720x1600; adb shell wm density 320
adb shell settings put global window_animation_scale 0
adb shell settings put secure immersive_mode_confirmations confirmed
adb shell locksettings set-disabled false
adb shell settings put secure lock_screen_show_notifications 1
adb reverse tcp:8765 tcp:8765
python3 tool/player_probe/host.py work out android &
adb install -r "$1"
adb logcat -c; adb logcat > out/logcat.txt &
adb shell settings put global hide_error_dialogs 1
adb shell am force-stop com.google.android.apps.nexuslauncher
adb shell am broadcast -a android.intent.action.CLOSE_SYSTEM_DIALOGS >/dev/null 2>&1 || true
sleep 5
adb shell am start -n io.github.optimismbliss.torboxstrm/io.github.optimismbliss.torbox_strm_player.MainActivity
# finished, or nothing from the app for 80 s: stuck
last=0; quiet=0
for i in $(seq 1 150); do
  [ -f out/done ] && break
  sleep 4
  n=$(grep -c 'flutter :' out/logcat.txt); if [ "$n" = "$last" ]; then quiet=$((quiet+1)); else quiet=0; last=$n; fi
  [ $quiet -ge 20 ] && break
done
[ -f out/done ] || timeout 60 adb shell 'debuggerd -b $(pidof io.github.optimismbliss.torboxstrm)' > out/stacks.txt 2>&1
[ -f out/done ] && echo finished || { echo TIMEOUT; adb exec-out screencap -p > out/timeout.png; }
adb logcat -d -b crash > out/crash.txt
kill $(jobs -p) 2>/dev/null
[ -f out/done ]
