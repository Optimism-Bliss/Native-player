#!/bin/bash
mkdir -p out; cp tool/news_probe/items.json out/items; python3 tool/news_probe/news_host.py out & H=$!
brew tap wix/brew >/dev/null 2>&1; brew trust wix/brew >/dev/null 2>&1; brew install applesimutils 2>&1 | tail -2
APP=$(ls -d build/ios/iphonesimulator/*.app | head -1); ID=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$APP/Info.plist")
U=$(xcrun simctl list devices available -j | python3 -c "import json,sys;d=json.load(sys.stdin)['devices'];print([x['udid'] for k in sorted(d) for x in d[k] if 'iPhone' in x['name']][-1])")
xcrun simctl boot $U; xcrun simctl bootstatus $U -b >/dev/null; xcrun simctl install $U "$APP"
applesimutils --byId $U --bundle "$ID" --setPermissions notifications=YES
xcrun simctl launch $U "$ID"; for i in $(seq 60); do grep -q HỎI out/host.log 2>/dev/null && break; sleep 2; done; for i in $(seq 90); do grep -q 'GIAO.*;' out/host.log && break; sleep 2; done; xcrun simctl io $U screenshot out/cuoi.png >/dev/null 2>&1; cat out/host.log
kill $H; grep -q 'GIAO.*Phàm Nhân Tu Tiên.*Tiên Nghịch' out/host.log
