#!/bin/bash
# chay.sh <cảnh> <số lượt>: chạy xen kẽ bản gốc và bản mới
mkdir -p kq
for i in $(seq 1 "$2"); do for v in goc moi; do
  BENCH=$1 BENCH_FILE=$PWD/film.mkv BENCH_OUT=$PWD/kq/$v.$i.json LIBGL_ALWAYS_SOFTWARE=1 GDK_BACKEND=x11 \
    timeout 600 xvfb-run -a -s "-screen 0 1280x720x24" ./ra-$v/torbox_strm_player > kq/$v.$i.log 2>&1
  echo "== $v lượt $i: thoát $?"; grep -E "BENCH" kq/$v.$i.log | cut -c1-900
done; done
