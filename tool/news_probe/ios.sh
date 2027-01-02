#!/bin/bash
mkdir -p out; cp tool/news_probe/items.json out/items; python3 tool/news_probe/news_host.py out & H=$!
brew tap wix/brew >/dev/null 2>&1; brew trust wix/brew >/dev/null 2>&1; brew install applesimutils 2>&1 | tail -2
APP=$(ls -d build/ios/iphonesimulator/*.app | head -1); ID=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$APP/Info.plist")
U=$(xcrun simctl list devices available -j | python3 -c "import json,sys;d=json.load(sys.stdin)['devices'];print([x['udid'] for k in sorted(d) for x in d[k] if 'iPhone' in x['name']][-1])")
xcrun simctl boot $U; xcrun simctl bootstatus $U -b >/dev/null; xcrun simctl install $U "$APP"
applesimutils --byId $U --bundle "$ID" --setPermissions notifications=YES
xcrun simctl launch $U "$ID"; for i in $(seq 60); do grep -q HỎI out/host.log 2>/dev/null && break; sleep 2; done; for i in $(seq -w 1 24); do xcrun simctl io $U screenshot out/s$i.png >/dev/null 2>&1; date +%T; sleep 1; done
xcrun simctl spawn $U log show --last 4m --predicate 'process == "Runner" AND (eventMessage contains "news: " OR eventMessage contains[c] "notification" OR eventMessage contains[c] "UNUser")' 2>/dev/null | cut -c1-300 | tail -40 | tee out/log.txt
kill $H; grep -q 'token=w2.0.0.1.abc' out/host.log
