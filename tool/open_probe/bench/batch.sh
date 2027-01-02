#!/bin/bash
# Lượt 2: giữ kết nối, giới hạn tải trước, đổi track
export N=${N:-5}
b() { local t="$1"; shift; echo "## $t"; env "$@"; }
B="python3 tool/open_probe/bench/bench1.py"; O="stream-lavf-o=tcp_nodelay=1"
for f in thuc.mkv thuc-end.mp4 hdr.mkv; do
at=403; [ $f = hdr.mkv ] && at=103
b "$f cũ"                         $B $f $at
b "$f thẳng, khoá"                DIRECT=1 $B $f $at $O hr-seek=no
for c in "1048576 0" "1048576 1048576" "524288 524288" "262144 262144" "2097152 2097152"; do set -- $c
b "$f + đầu $1, short $2"         DIRECT=1 SHOW=$([ "$f$1$2" = thuc.mkv10485761048576 ] && echo 1) $B $f $at $O,initial_request_size=$1,short_seek_size=$2 hr-seek=no
done; done
R="$O,initial_request_size=1048576,short_seek_size=1048576"
b "tua khi đang tải hết tốc lực"  DIRECT=1 GAP=14 SEEKS="603 303 703k 203k" $B thuc.mkv 403 $R
b "tua khi đã đủ 60 s"            DIRECT=1 GAP=14 SEEKS="603 303 703k 203k" $B thuc.mkv 403 $R cache-secs=60
b "đổi tiếng, phụ đề"             DIRECT=1 TRACKS="aid=2 sid=2 aid=1" $B thuc.mkv 403 $R
b "đổi tiếng, phụ đề (cũ)"        TRACKS="aid=2 sid=2 aid=1" $B thuc.mkv 403
