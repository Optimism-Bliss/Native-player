#!/bin/bash
# chuan-bi.sh: thư mục ../goc = bản gốc (f1e5e32) với cùng bộ đo; bộ đo vào lib/ của cả hai bản
set -euo pipefail
# [ham]: "goc" là chính bản này nhưng không xếp sẵn chữ của các bảng
if [[ "${TIN:-}" == *'[ham]'* ]]; then
  git worktree add -f ../goc HEAD
  sed -i 's/^bool _warm = false;/bool _warm = true;/' ../goc/lib/theme.dart; grep -n '^bool _warm = true;' ../goc/lib/theme.dart
else
  git worktree add -f ../goc f1e5e32
fi
sed -i 's/else if (_videoVisible)\r\?$/else if (_videoVisible \&\& c.video != null)/' ../goc/lib/player/player_screen.dart
for d in . ../goc; do cp tool/muot/bench_main.dart $d/lib/; cp tool/muot/rebuild_count_test.dart tool/muot/leak_test.dart $d/test/; done
(cd ../goc && flutter pub get)
flutter pub get
