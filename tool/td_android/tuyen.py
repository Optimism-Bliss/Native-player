#!/usr/bin/env python3
"""Mở một màn hình của app đè lên trang rồi quay lại, trong lúc quay màn hình: có chớp đen / trắng không, trang còn cuộn được không. tuyen.py <bản…>"""
import re, subprocess, sys, time
from drive import sh, pkg, OUT, launch
W, H = map(int, re.search(r'(\d+)x(\d+)', sh('wm size')).groups())
tap = lambda x, y: sh(f'input tap {int(W * x)} {int(H * y)}')
def shot(n): open(f'{OUT}/{n}.png', 'wb').write(subprocess.run(['adb', 'exec-out', 'screencap -p'], capture_output=True).stdout)
for v in sys.argv[1:]:
    for o in sys.argv[1:]: sh(f'am force-stop {pkg(o)}')
    time.sleep(1); launch(v, 'tuyen', f'tuyen-{v}'); time.sleep(4); tap(.19, .436); time.sleep(2.5); shot(f'tuyen-{v}-1-bang')
    rec = subprocess.Popen(['adb', 'shell', 'screenrecord --size 360x640 --bit-rate 4000000 --time-limit 12 /sdcard/t.mp4'], stdout=subprocess.DEVNULL); time.sleep(1.5)
    tap(.35, .742); time.sleep(3); shot(f'tuyen-{v}-2-cai-dat'); sh('input keyevent BACK'); time.sleep(3); shot(f'tuyen-{v}-3-ve-trang'); sh('input swipe 500 1000 500 400 120'); time.sleep(1.5); shot(f'tuyen-{v}-4-cuon'); rec.wait(); time.sleep(.4)
    f = f'{OUT}/tuyen-{v}.mp4'; subprocess.run(['adb', 'pull', '/sdcard/t.mp4', f], capture_output=True)
    p = subprocess.run(['ffmpeg', '-v', 'info', '-i', f, '-fps_mode', 'passthrough', '-vf', 'scale=45:80:flags=area,format=gray,showinfo', '-f', 'rawvideo', '-'], capture_output=True)
    ts = [float(x) for x in re.findall(r'pts_time:([\d.]+)', p.stderr.decode(errors='replace'))]; b = p.stdout; z = 45 * 80; prev = None; line = []
    for i, t in enumerate(ts):
        x = b[i * z + 45 * 5:(i + 1) * z - 45 * 4]
        if not x: break
        d = sum(abs(m - n) for m, n in zip(x, prev)) / len(x) if prev else 0
        if prev is None or d > 1: line.append(f'{t:.2f}s sáng {sum(x) / len(x):.0f} (đổi {d:.0f})')
        prev = x
    print(v, ' | '.join(line), flush=True)
