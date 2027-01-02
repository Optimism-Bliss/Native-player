#!/usr/bin/env python3
"""Kiểm app vẫn chạy đúng sau khi sửa phần khởi động: check.py <bản>. Ảnh ở out/kiem-*.png"""
import json, subprocess, sys, time, os, re
from drive import sh, pkg, ACT, local, OUT, prefs, launch
v = sys.argv[1]; bad = 0
def ok(name, cond, more=''):
    global bad; bad += not cond; print(('ĐẠT  ' if cond else 'HỎNG ') + name, more, flush=True)
def shot(n): open(f'{OUT}/kiem-{v}-{n}.png', 'wb').write(subprocess.run(['adb', 'exec-out', 'screencap -p'], capture_output=True).stdout)
def reqs(): return [q[1:] for q in json.loads(local('/td/reqs'))]
def stop(): sh(f'am force-stop {pkg(v)}'); time.sleep(1)
def log(): return sh('logcat -d -v epoch -b main,crash')
def pages(r): return [q for q in r if q[1].split('?')[0] in ('/', '/app', '/login', '/device') and not q[0].endswith('*')]
W, H = map(int, re.search(r'(\d+)x(\d+)', sh('wm size')).groups())
prefs(v); stop(); sh(f'rm -rf /data/data/{pkg(v)}/app_webview /data/data/{pkg(v)}/no_backup/page')
x = launch(v, 'k', 'k1'); ok('lần đầu: qua /app, trang chạy, cầu nối trả lời', x['ok'] and not x['err'] and ['GET', '/app?next=%2F', 302] in x['reqs'], str(pages(x['reqs'])) + str(x['caps'])); shot('1-lan-dau')
time.sleep(10); sh('input keyevent HOME'); time.sleep(1.5); stop()
x = launch(v, 'k', 'k2'); ok('lần sau: không qua /app', x['ok'] and not x['err'] and not any('/app' in q[1] for q in x['reqs']), str(x['reqs'])); print('   app báo cho trang:', x['appjs'])
# nút trên trang gọi bảng chọn của app; Back đóng nó; Back ở trang chủ mở nó
sh(f'input tap {int(W*.19)} {int(H*.436)}'); time.sleep(2.5); shot('2-bang-chon'); sh('input keyevent BACK'); time.sleep(1.5); shot('3-dong-bang'); sh('input keyevent BACK'); time.sleep(2); shot('4-back'); sh('input keyevent BACK'); time.sleep(1)
ok('app còn sống sau Back', bool(sh(f'pidof {pkg(v)}').strip()))
sh('settings put system accelerometer_rotation 0; settings put system user_rotation 1'); time.sleep(3); shot('5-xoay-ngang'); sh('settings put system user_rotation 0'); time.sleep(2.5); shot('6-xoay-doc')
ok('xoay không khởi động lại', log().count('TD main') == 1)
sh('settings put secure font_weight_adjustment 300'); time.sleep(3); ok('đổi cấu hình máy (chữ đậm) không khởi động lại app', log().count('TD main') == 1, str(log().count('TD main'))); sh('settings put secure font_weight_adjustment 0'); time.sleep(2)
# bản HTML mới trên máy chủ: hiện bản giữ sẵn rồi tự tải lại
stop(); local('/td/rev'); x = launch(v, 'k', 'k3'); time.sleep(3); r = reqs(); ok('máy chủ có bản mới: trang được tải lại từ máy chủ', any(q == ['GET', '/', 200] for q in r) or any(q == ['GET', '/', 304] for q in r), str([q for q in r if q[1] == '/']))
stop(); x = launch(v, 'k', 'k4'); time.sleep(2); ok('lần sau nữa: không tải lại', len([q for q in reqs() if q[1] == '/' and not q[0].endswith('*')]) <= (0 if x['res'] and not any('/' == q[1] and q[0] == 'GET' for q in x['reqs']) else 1), str([q for q in reqs() if q[1] == '/']))
# liên kết thông báo tập mới
stop(); local('/td/run?k5'); sh('logcat -c'); sh(f"am start -a android.intent.action.VIEW -d 'torboxstrm://show?g=tv%7Cabc' -n {pkg(v)}/{ACT}"); time.sleep(6); r = reqs(); shot('7-thong-bao'); print('   yêu cầu:', r); ok('chạm thông báo lúc app tắt: mở đúng bộ', 'tv%7Cabc' in log() or any('tv%7Cabc' in q[1] for q in r))
local('/td/run?k6'); sh(f"am start -a android.intent.action.VIEW -d 'torboxstrm://show?g=tv%7Cxyz' -n {pkg(v)}/{ACT}"); time.sleep(4); r = reqs(); ok('chạm thông báo lúc app đang mở', any('xyz' in q[1] for q in r), str(r[:3]))
# hệ thống tắt tiến trình hiển thị trang lúc app ở nền: quay lại phải thấy trang
def renderer(): return [l.split()[1] for l in sh('ps -A -o USER,PID,NAME').splitlines() if 'sandboxed_process' in l]
sh('input keyevent HOME'); time.sleep(2); ps = renderer(); [sh(f'kill -9 {p}') for p in ps]; time.sleep(2); local('/td/run?k6b'); sh(f'am start -n {pkg(v)}/{ACT}'); time.sleep(6); r = reqs(); shot('7b-mat-tien-trinh-trang'); ok('trang mất lúc ở nền: quay lại tự mở đúng chỗ', bool(ps) and bool(sh(f'pidof {pkg(v)}').strip()) and any(q[1] == '/api/stats' for q in r), str(ps) + str(r[:4]))
# đăng xuất ở nơi khác: tới trang đăng nhập
stop(); local('/td/login?out'); local('/td/run?k7'); sh(f'am start -n {pkg(v)}/{ACT}'); time.sleep(6); r = reqs(); shot('8-het-phien'); ok('hết phiên: tới trang đăng nhập', any(q[1].startswith('/login') for q in r), str(r))
stop(); local('/td/run?k8'); sh(f'am start -n {pkg(v)}/{ACT}'); time.sleep(5); r = reqs(); ok('hết phiên, lần sau: thẳng tới đăng nhập', not any(q[1].startswith('/api') for q in r), str(r)); local('/td/login?in')
stop(); x = launch(v, 'k', 'k9'); ok('vào lại được', x['ok'] and not x['err'])
time.sleep(10)
# mất máy chủ
stop(); subprocess.run('kill $(cat /tmp/td-nginx.pid)', shell=True); time.sleep(1); sh('logcat -c'); sh(f'am start -n {pkg(v)}/{ACT}'); time.sleep(6); shot('9-mat-may-chu'); l = log(); ok('mất máy chủ: báo lỗi của app', 'page error' in l)
subprocess.run(['nginx', '-c', '/tmp/td-nginx.conf']); time.sleep(1)
# vai trò TV
stop(); prefs(v, role='tv'); sh('logcat -c'); sh(f'am start -n {pkg(v)}/{ACT}'); time.sleep(6); shot('10-tv'); l = log(); ok('vai trò TV: mở màn nhận phim, không nạp WebView', 'tv receiver on' in l and 'WebViewFactory: Loading' not in l.split('TD main')[-1])
stop(); sh(f'rm -f /data/data/{pkg(v)}/shared_prefs/FlutterSharedPreferences.xml'); sh(f'am start -n {pkg(v)}/{ACT}'); time.sleep(5); shot('11-chon-vai-tro'); ok('chưa chọn vai trò: còn chạy', bool(sh(f'pidof {pkg(v)}').strip()))
l = log(); ok('không có lỗi trong nhật ký', 'FATAL EXCEPTION' not in l and 'uncaught:' not in l, '\n'.join(x for x in l.splitlines() if 'FATAL' in x or 'uncaught' in x)[:600])
print('HỎNG', bad); open(f'{OUT}/kiem.txt', 'w').write(f'hỏng {bad}\n')
