#!/usr/bin/env python3
"""Quay màn hình lúc mở app, soi từng khung: video.py <bản…>. In mốc đổi màu của vùng giữa màn hình tính từ lúc hình nền máy bắt đầu đổi."""
import subprocess, sys, time, re, os
from drive import sh, pkg, ACT, local, OUT
for v in sys.argv[1:]:
    for n in range(2):
        for o in sys.argv[1:]: sh(f'am force-stop {pkg(o)}')
        sh('input keyevent HOME'); time.sleep(2); local(f'/td/run?video-{v}-{n}')
        rec = subprocess.Popen(['adb', 'shell', 'screenrecord --time-limit 7 --bit-rate 6000000 /sdcard/v.mp4']); time.sleep(1.2)
        sh('logcat -c'); sh(f'am start -n {pkg(v)}/{ACT}'); rec.wait(); time.sleep(0.5)
        f = f'{OUT}/video-{v}-{n}.mp4'; subprocess.run(['adb', 'pull', '/sdcard/v.mp4', f], capture_output=True)
        W, H = 36, 64
        p = subprocess.run(['ffmpeg', '-v', 'info', '-i', f, '-fps_mode', 'passthrough', '-vf', f'scale={W}:{H}:flags=area,format=rgb24,showinfo', '-f', 'rawvideo', '-'], capture_output=True)
        ts = [float(x) for x in re.findall(r'pts_time:([\d.]+)', p.stderr.decode(errors='replace'))]; b = p.stdout; size = W * H * 3
        fr = [b[i:i + size] for i in range(0, len(b) - size + 1, size)]; print(f'{v} #{n}: {len(fr)} khung')
        prev = None; t0 = None
        for t, x in zip(ts, fr):
            d = sum(abs(a - c) for a, c in zip(x, prev)) / size if prev else 0
            if prev is not None and d > 1.2:
                t0 = t0 if t0 is not None else t
                px = [x[i:i + 3] for i in range(0, size, 3)]; white = sum(min(q) > 225 for q in px) / len(px); dark = sum(max(q) < 30 for q in px) / len(px); mean = [sum(q[c] for q in px) // len(px) for c in range(3)]
                print(f'   +{(t - t0) * 1000:5.0f} ms  đổi {d:5.1f}  trắng {white:4.0%}  tối {dark:4.0%}  màu {mean}')
            prev = x
