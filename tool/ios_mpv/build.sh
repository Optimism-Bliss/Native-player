#!/bin/bash
# Builds MpvNext.framework for iOS: one dynamic library with mpv v0.42 + FFmpeg + libplacebo + MoltenVK, from MPVKit's
# LGPL static libraries (deps.txt, checksums verified) and context_moltenvk.m from this folder. macOS + Xcode only.
#
#   tool/ios_mpv/build.sh [work dir]
#
# Result: third_party/media_kit_libs_ios_video/ios/media_kit_libs_ios_video/Frameworks/MpvNext.xcframework (not in git).
# Without it the app builds as before and "GPU Next" is not offered on iOS.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
work=${1:-$root/build/ios_mpv}
out=$root/third_party/media_kit_libs_ios_video/ios/media_kit_libs_ios_video/Frameworks
MPV_TAG=v0.42.0
VULKAN_TAG=v1.4.337
MIN_IOS=15.0
mkdir -p "$work/dl" "$work/x" "$out"

fetch() {
  local name=$1 url=$2 sha=$3 f="$work/dl/$1.zip"
  if [ ! -f "$f" ] || [ "$(shasum -a 256 "$f" | cut -d' ' -f1)" != "$sha" ]; then
    curl -fsSL --retry 4 --retry-delay 5 -o "$f" "$url"
    [ "$(shasum -a 256 "$f" | cut -d' ' -f1)" = "$sha" ] || { echo "$name: checksum mismatch" >&2; return 1; }
  fi
  [ -d "$work/x/$name.xcframework" ] || unzip -qo "$f" -d "$work/x"
}
pids=()
while read -r name url sha; do
  case $name in ''|\#*) continue ;; esac
  fetch "$name" "$url" "$sha" & pids+=($!)
done < "$here/deps.txt"
for p in "${pids[@]}"; do wait "$p"; done

[ -d "$work/mpv" ] || git clone -q --depth 1 -b $MPV_TAG https://github.com/mpv-player/mpv.git "$work/mpv"
[ -d "$work/vulkan" ] || git clone -q --depth 1 -b $VULKAN_TAG https://github.com/KhronosGroup/Vulkan-Headers.git "$work/vulkan"

# The static library of one dependency for a slice, thinned to arm64.
thin() {
  local name=$1 slice=$2 dst=$3 src
  src=$(find "$work/x/$name.xcframework/$slice" -maxdepth 2 -type f \( -name "$name" -o -name "lib*.a" \) | head -1)
  [ -n "$src" ] || { echo "$name: no library for $slice" >&2; return 1; }
  lipo "$src" -thin arm64 -output "$dst" 2>/dev/null || cp "$src" "$dst"
}

build() {
  local sdk=$1 slice=$2 target=$3 b="$work/$1"
  local fw="$b/MpvNext.framework" sysroot
  sysroot=$(xcrun --sdk "$sdk" --show-sdk-path)
  rm -rf "$b"; mkdir -p "$b/lib" "$b/include" "$fw"
  ln -s "$work/x/Libplacebo.xcframework/$slice/Libplacebo.framework/Headers" "$b/include/libplacebo"

  xcrun --sdk "$sdk" clang -target "$target" -isysroot "$sysroot" -std=gnu11 -O2 -fno-objc-arc \
    -I "$here" -I "$work/mpv" -I "$b/include" -I "$work/vulkan/include" \
    -c "$here/context_moltenvk.m" -o "$b/context_moltenvk.o"

  local libs=()
  while read -r name _; do
    case $name in ''|\#*) continue ;; esac
    thin "$name" "$slice" "$b/lib/$name.a"
    [ "$name" = Libmpv ] || libs+=("$b/lib/$name.a")
  done < "$here/deps.txt"
  chmod u+w "$b/lib/"*.a
  # our object takes the place of MPVKit's
  xcrun ar -d "$b/lib/Libmpv.a" video_out_vulkan_context_moltenvk.m.o
  xcrun ranlib "$b/lib/Libmpv.a" 2>/dev/null

  xcrun --sdk "$sdk" clang++ -dynamiclib -target "$target" -isysroot "$sysroot" \
    -install_name @rpath/MpvNext.framework/MpvNext -o "$fw/MpvNext" \
    "$b/context_moltenvk.o" -Wl,-force_load,"$b/lib/Libmpv.a" "${libs[@]}" \
    -Wl,-exported_symbol,'_mpv_*' -Wl,-dead_strip -Wl,-no_warn_duplicate_libraries \
    -framework AVFoundation -framework AudioToolbox -framework CoreAudio -framework CoreFoundation \
    -framework CoreGraphics -framework CoreMedia -framework CoreText -framework CoreVideo -framework Foundation \
    -framework IOSurface -framework Metal -framework OpenGLES -framework QuartzCore -framework Security \
    -framework UIKit -framework VideoToolbox \
    -lbz2 -liconv -lexpat -lresolv -lxml2 -lz
  xcrun strip -x "$fw/MpvNext"
  cat > "$fw/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundleExecutable</key><string>MpvNext</string>
<key>CFBundleIdentifier</key><string>io.github.optimismbliss.MpvNext</string>
<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
<key>CFBundleName</key><string>MpvNext</string>
<key>CFBundlePackageType</key><string>FMWK</string>
<key>CFBundleShortVersionString</key><string>0.42.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>MinimumOSVersion</key><string>$MIN_IOS</string>
<key>CFBundleSupportedPlatforms</key><array><string>$([ "$sdk" = iphoneos ] && echo iPhoneOS || echo iPhoneSimulator)</string></array>
</dict></plist>
P
  local n
  n=$(xcrun nm -gU "$fw/MpvNext" | grep -c ' _mpv_' || true)
  echo "$sdk: $(du -h "$fw/MpvNext" | cut -f1), $n mpv_* symbols"
  [ "$n" -gt 40 ]
}
build iphoneos ios-arm64 arm64-apple-ios$MIN_IOS
build iphonesimulator ios-arm64_x86_64-simulator arm64-apple-ios$MIN_IOS-simulator

rm -rf "$out/MpvNext.xcframework"
xcodebuild -create-xcframework -framework "$work/iphoneos/MpvNext.framework" \
  -framework "$work/iphonesimulator/MpvNext.framework" -output "$out/MpvNext.xcframework"
