#!/bin/bash
# chay.sh <cảnh> <số lượt>: chạy xen kẽ bản gốc và bản mới. Cảnh "tai": máy chủ https cục bộ, chứng chỉ chỉ được tin trong namespace riêng
mkdir -p kq; D=$PWD/tool/muot/dl
if [[ ",$1," == *,tai,* ]]; then
  mkdir -p $D/certs; (cd $D && openssl req -x509 -newkey rsa:2048 -nodes -keyout key.pem -out cert.pem -days 30 -subj "/CN=127.0.0.1" -addext "subjectAltName=IP:127.0.0.1" 2>/dev/null; cp cert.pem certs/$(openssl x509 -hash -noout -in cert.pem).0)
  (cd $D && exec node srv.js 18080 18443 1200 ${TAI_MB:-40}) & P=$!; sleep 1; export BENCH_DL=https://127.0.0.1:18443/s/film
fi
for i in $(seq 1 "$2"); do for v in goc moi; do
  export BENCH=$1 BENCH_FILE=$PWD/film.mkv BENCH_OUT=$PWD/kq/$v.$i.json LIBGL_ALWAYS_SOFTWARE=1 GDK_BACKEND=x11
  C="timeout 600 xvfb-run -a -s '-screen 0 1280x720x24' $PWD/ra-$v/torbox_strm_player"
  if [ -n "$BENCH_DL" ]; then
    sudo -E unshare -m bash -c "mount --bind $D/certs /etc/ssl/certs; exec sudo -E -u $(id -un) bash -c \"$C\"" > kq/$v.$i.log 2>&1
  else bash -c "$C" > kq/$v.$i.log 2>&1; fi
  echo "== $v lượt $i: thoát $?"; grep -E "BENCH" kq/$v.$i.log | cut -c1-900
done; done
[ -n "$P" ] && kill $P
true
