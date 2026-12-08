#!/bin/bash
set -ex
cd /tmp/gn/old
P=/tmp/gn/old/prefix
export PKG_CONFIG_PATH=$P/lib/pkgconfig:$P/lib/x86_64-linux-gnu/pkgconfig:$P/lib/aarch64-linux-gnu/pkgconfig
[ -d ffmpeg ] || git clone -q --depth 1 --branch n6.0 https://github.com/FFmpeg/FFmpeg.git ffmpeg
(cd ffmpeg && ./configure --prefix=$P --disable-programs --disable-doc --disable-debug --enable-static --disable-shared --enable-pic --disable-gpl --enable-version3 --disable-vulkan --disable-iconv --disable-autodetect >/dev/null && make -j4 >/dev/null && make install >/dev/null)
[ -d libplacebo ] || git clone -q --depth 1 --branch v6.338.2 --recursive --shallow-submodules https://code.videolan.org/videolan/libplacebo.git libplacebo
(cd libplacebo && meson setup _b --prefix=$P --default-library static -Dvulkan=disabled -Dopengl=enabled -Dd3d11=disabled -Dglslang=disabled -Dshaderc=disabled -Dlcms=disabled -Ddovi=enabled -Dlibdovi=disabled -Ddemos=false -Dtests=false -Dunwind=disabled -Dxxhash=disabled && ninja -C _b install)
[ -d mpv ] || { git clone -q https://github.com/mpv-player/mpv.git mpv && (cd mpv && git reset -q --hard 78d43740f52db817d98bcf24fb30a76ab6fa13ff); }
(cd mpv && meson setup _b --prefix=$P -Dgpl=false -Dlua=disabled -Dlibmpv=false -Dcplayer=true -Dlibplacebo=enabled -Dvulkan=disabled -Dgl=enabled -Dx11=enabled -Degl-x11=enabled -Dmanpage-build=disabled -Diconv=disabled -Dlibarchive=disabled -Duchardet=disabled -Dalsa=disabled -Dpulse=disabled && ninja -C _b)
echo BUILD_DONE
