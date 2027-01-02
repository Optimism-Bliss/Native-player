#!/bin/bash
# độ trễ mạng chỉ cho cổng 8443 (máy chủ giả): $1 ms mỗi lượt đi về, kể cả bắt tay TCP + TLS
half=$(( ${1:-90} / 2 ))
sudo tc qdisc del dev lo root 2>/dev/null
sudo tc qdisc add dev lo root handle 1: prio bands 4 priomap 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
sudo tc qdisc add dev lo parent 1:4 handle 40: netem delay ${half}ms
for p in 8443 8445; do for w in sport dport; do sudo tc filter add dev lo protocol ip parent 1:0 prio 1 u32 match ip $w $p 0xffff flowid 1:4; done; done
sudo tc qdisc show dev lo
