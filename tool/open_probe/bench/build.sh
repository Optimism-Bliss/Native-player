#!/bin/bash
# FFmpeg 9.1 + libplacebo + mpv 0.42.0, như libmpv trong app Android (không hình, không tiếng thật)
set -e
B=$1; P=$B/out; mkdir -p $B; cd $B
export PKG_CONFIG_PATH=$P/lib/pkgconfig:$P/lib/x86_64-linux-gnu/pkgconfig
git clone -q --depth 1 -b n9.1 https://github.com/FFmpeg/FFmpeg ff & git clone -q --depth 1 -b v7.387.0 https://github.com/haasn/libplacebo & git clone -q --depth 1 -b v0.42.0 https://github.com/mpv-player/mpv & wait
cd ff && ./configure --prefix=$P --enable-shared --disable-static --disable-programs --disable-doc --disable-debug --disable-everything --enable-openssl --enable-version3 \
 --enable-demuxer=matroska,mov,srt,ass,webvtt,aac,ac3,mpegts,h264,hevc --enable-decoder=h264,hevc,aac,ac3,eac3,subrip,srt,ass,ssa,webvtt,movtext,pcm_s16le,opus,flac \
 --enable-parser=h264,hevc,aac,ac3,opus,flac --enable-protocol=file,http,https,tls,tcp,crypto,data,pipe,fd \
 --enable-filter=buffer,buffersink,abuffer,abuffersink,aformat,anull,null,scale,format,aresample,copy,acopy --enable-bsf=hevc_mp4toannexb,h264_mp4toannexb > conf.log 2>&1 || { tail conf.log; exit 1; }
make -j5 > make.log 2>&1 || { tail -30 make.log; exit 1; }; make install >/dev/null
cd ../libplacebo && git submodule update -q --init --depth 1 3rdparty/jinja 3rdparty/markupsafe 3rdparty/fast_float
meson setup bld --prefix=$P --buildtype=release -Dvulkan=disabled -Dopengl=disabled -Dglslang=disabled -Dshaderc=disabled -Dlcms=disabled -Ddovi=disabled -Dlibdovi=disabled -Ddemos=false >m.log 2>&1 || { tail m.log; exit 1; }
ninja -C bld install >n.log 2>&1 || { tail -20 n.log; exit 1; }
cd ../mpv && meson setup bld --prefix=$P --buildtype=release -Dlibmpv=true -Dcplayer=false -Dauto_features=disabled -Dgl=disabled -Dlua=disabled -Dmanpage-build=disabled >m.log 2>&1 || { tail -20 m.log; exit 1; }
ninja -C bld >n.log 2>&1 || { tail -30 n.log; exit 1; }
find bld -maxdepth 1 -name "libmpv.so*" ! -name "*.p" -exec cp -a {} $P/lib/ \;; rm -rf $B/ff $B/libplacebo $B/mpv; ls $P/lib | head -40
