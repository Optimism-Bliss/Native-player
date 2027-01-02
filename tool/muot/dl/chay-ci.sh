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
# ước lượng: một kết nối so với nhiều kết nối khi đường xa và rớt gói (100 ms đi về, rớt 0,3% mỗi chiều)
node srv.js 18080 0 300 0 > srv.log 2>&1 & P=$!; sleep 1
sudo tc qdisc add dev lo root netem delay 50ms loss 0.3% limit 100000 || exit 0
sudo sysctl -q net.ipv4.tcp_congestion_control; sysctl net.ipv4.tcp_rmem
for cc in cubic bbr; do
  sudo modprobe tcp_bbr 2>/dev/null; sudo sysctl -q -w net.ipv4.tcp_congestion_control=$cc || continue
  kill $P; wait $P 2>/dev/null; node srv.js 18080 0 300 0 > srv.log 2>&1 & P=$!; sleep 1
  for n in 1 2 4 8; do
    S=$((300*1048576)); K=$((S/n)); T0=$(date +%s.%N); PIDS=
    for i in $(seq 0 $((n-1))); do timeout 40 curl -s -o /dev/null -w '%{size_download}\n' -r $((i*K))-$(((i+1)*K-1)) --max-time 15 http://127.0.0.1:18080/cdn/film >> n.$cc.$n & PIDS="$PIDS $!"; done; wait $PIDS
    T1=$(date +%s.%N); echo "== $cc, $n kết nối: $(awk -v a=$T0 -v b=$T1 '{s+=$1} END {printf "%.1f MB/s", s/1048576/(b-a)}' n.$cc.$n)"
  done
done
sudo tc qdisc del dev lo root; kill $P; true
