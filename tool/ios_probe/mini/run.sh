#!/bin/bash
# $1 = folder with mini.mp4, $2 = output folder, $3 = max | min (which installed iOS)
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd); mkdir -p "$2"
sdk=$(xcrun --sdk iphonesimulator --show-sdk-path)
mkdir -p Mini.app && cp "$here/Info.plist" Mini.app/ && cp "$1/mini.mp4" Mini.app/clip.mp4
xcrun -sdk iphonesimulator swiftc -swift-version 5 -sdk "$sdk" -target "$(uname -m)-apple-ios17.0-simulator" "$here/main.swift" -o Mini.app/Mini || exit 1
codesign -f -s - Mini.app
xcrun simctl list runtimes | tee "$2/runtimes.txt"
UDID=$(xcrun simctl list devices available -j | PICK=$3 python3 -c "
import json,sys,re,os
d=json.load(sys.stdin)['devices']
v=lambda k: tuple(map(int,re.search(r'iOS-(\d+)-(\d+)',k).groups()))
ks=[k for k in d if 'iOS-' in k and any('iPad' in x['name'] for x in d[k])]
k=(max if os.environ['PICK']=='max' else min)(ks,key=v)
x=[x for x in d[k] if 'iPad' in x['name']][0]
print(k,x['name'],file=sys.stderr); print(x['udid'])" 2> "$2/device.txt"); cat "$2/device.txt"
xcrun simctl boot "$UDID"; xcrun simctl bootstatus "$UDID" -b >/dev/null
xcrun simctl install booted Mini.app || exit 1
xcrun simctl launch booted com.apple.Preferences >/dev/null; sleep 15 # the first start is slow
for m in movie opaque clear clock nv12; do
  xcrun simctl launch --stdout="$PWD/$2/$m.log" --stderr="$PWD/$2/$m.err" booted com.example.mini $m
  sleep 12; xcrun simctl io booted screenshot "$2/${m}_app.png" 2>/dev/null
  xcrun simctl launch booted com.apple.Preferences >/dev/null
  sleep 12; xcrun simctl io booted screenshot "$2/${m}_pip.png" 2>/dev/null
  xcrun simctl terminate booted com.example.mini; sleep 3
  grep MINI "$2/$m.log" | tail -4
done
for f in "$2"/*.png; do sips -Z 900 "$f" >/dev/null 2>&1 || true; done
