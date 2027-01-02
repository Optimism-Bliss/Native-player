#!/bin/bash
# Lượt 10: dòng thời gian cũ / mới của một lần xem dở; đổi tiếng / phụ đề sau khi bỏ đọc bù
B=tool/open_probe/bench
OLD=1 python3 $B/soi.py thuc.mkv 403
python3 $B/soi.py thuc.mkv 403
for o in index no; do echo "## đọc bù $o: đổi tiếng / phụ đề khi đang tải"; N=3 python3 $B/track2.py demuxer-mkv-subtitle-preroll=$o; echo "## đọc bù $o: khi đã đủ 30 giây phía trước"; N=3 WARM=6 python3 $B/track2.py cache-secs=30 demuxer-mkv-subtitle-preroll=$o; done
