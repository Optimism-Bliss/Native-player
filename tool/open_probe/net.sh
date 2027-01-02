#!/bin/bash
# Mạng giả: máy chủ ở xa (RTT 90 ms), CDN gần hơn (RTT 40 ms, 100 Mbit/s), phân theo cổng trên lo
set -e
RO=${RTT_O:-90}; RC=${RTT_C:-40}; BW=${MBIT:-100}
modprobe sch_netem || { apt-get update -q; apt-get install -yq linux-modules-extra-$(uname -r) >/dev/null; modprobe sch_netem; }
ip link set lo mtu 1500; ethtool -K lo tso off gso off gro off || true
tc qdisc add dev lo root handle 1: prio bands 4 priomap 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
tc qdisc add dev lo parent 1:2 handle 20: netem delay $((RO/2))ms limit 20000
tc qdisc add dev lo parent 1:3 handle 30: netem delay $((RC/2))ms limit 20000
# hàng đợi của bộ định tuyến nhà: ~100 ms ở tốc độ đường truyền (không phải vô hạn)
tc qdisc add dev lo parent 1:4 handle 40: tbf rate ${BW}mbit burst 32kb latency ${QUEUE_MS:-100}ms
tc qdisc add dev lo parent 40:1 handle 41: netem delay $((RC/2))ms limit 20000
f() { tc filter add dev lo protocol ip parent 1: prio 1 u32 match ip $1 $2 0xffff flowid 1:$3; }
for p in 8443 8081; do f dport $p 2; f sport $p 2; done
for p in 8444 8082; do f dport $p 3; f sport $p 4; done
tc qdisc show dev lo
