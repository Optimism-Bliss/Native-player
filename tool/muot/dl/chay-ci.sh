#!/bin/bash
# đo tải phim + chuyển tiếp DLNA trên máy CI (Linux)
cd "$(dirname "$0")"; R=$(git rev-parse --show-toplevel)
mkdir -p util player cast/dlna certs out
openssl req -x509 -newkey rsa:2048 -nodes -keyout key.pem -out cert.pem -days 30 -subj "/CN=127.0.0.1" -addext "subjectAltName=IP:127.0.0.1" 2>/dev/null
cp cert.pem certs/$(openssl x509 -hash -noout -in cert.pem).0
echo 'void appLog(String m) {}' > util/log.dart
cp $R/lib/download/fetch.dart .; cp $R/lib/cast/dlna/relay.dart cast/dlna/; cp $R/lib/player/subtitle_cues.dart player/
sed -n '/^String mimeFor/,/^}/p;/^const dlnaFeatures/p' $R/lib/cast/dlna/avtransport.dart > cast/dlna/avtransport.dart
dart compile exe dl_bench.dart -o dl_bench | tail -1; dart compile exe relay_bench.dart -o relay_bench | tail -1
inroot(){ sudo unshare -m bash -c "mount --bind $PWD/certs /etc/ssl/certs; [ -d /etc/pki ] && mount -t tmpfs none /etc/pki; exec sudo -u $(id -un) $*"; }
for lim in 0 40 12; do
  MB=$([ $lim = 0 ] && echo 1024 || echo $((lim * 10)))
  node srv.js 18080 18443 $MB $lim > srv.log 2>&1 & P=$!
  sleep 1; echo "== giới hạn ${lim} MB/s, file ${MB} MB"
  for i in 1 2 3; do for k in cu moi; do for u in https://127.0.0.1:18443/s/film http://127.0.0.1:18080/s/film; do inroot $PWD/dl_bench $k $u $PWD/out/f.$k; done; done; done
  cmp out/f.cu out/f.moi && echo "hai file giống hệt từng byte"
  [ $lim = 40 ] || for i in 1 2 3; do inroot $PWD/relay_bench https://127.0.0.1:18443/s/film; done
  kill $P; wait $P 2>/dev/null
done
