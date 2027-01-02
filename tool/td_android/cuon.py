#!/usr/bin/env python3
"""Cuộn trang bằng tay giả, đếm khung hình thật sự hiện ra (quay màn hình) và CPU của app: cuon.py <bản…>"""
import re, statistics as st, subprocess, sys, time
from drive import sh, pkg, OUT, launch, pids
def cpu(v):
    a, b = pids(v); t = 0
    for p in a + b:
        s = sh(f'cat /proc/{p}/stat').rsplit(')', 1)[-1].split(); t += (int(s[11]) + int(s[12])) * 10 if len(s) > 12 else 0
    return t
vs = sys.argv[1:]
for n in range(3):
    for v in vs[n % len(vs):] + vs[:n % len(vs)]:
        for o in vs: sh(f'am force-stop {pkg(o)}')
        time.sleep(1); launch(v, 'cuon', f'cuon-{v}-{n}'); time.sleep(5); c0 = cpu(v)
        rec = subprocess.Popen(['adb', 'shell', 'screenrecord --time-limit 8 --bit-rate 12000000 /sdcard/c.mp4']); time.sleep(1.2)
        sh('for i in 1 2 3; do input swipe 500 1050 500 350 90; sleep 0.55; done; for i in 1 2 3; do input swipe 500 350 500 1050 90; sleep 0.55; done'); rec.wait(); c1 = cpu(v); time.sleep(0.4)
        f = f'{OUT}/cuon-{v}-{n}.mp4'; subprocess.run(['adb', 'pull', '/sdcard/c.mp4', f], capture_output=True)
        p = subprocess.run(['ffmpeg', '-v', 'info', '-i', f, '-fps_mode', 'passthrough', '-vf', 'scale=90:160,format=gray,showinfo', '-f', 'rawvideo', '-'], capture_output=True)
        ts = [float(x) for x in re.findall(r'pts_time:([\d.]+)', p.stderr.decode(errors='replace'))]; b = p.stdout; z = 90 * 160
        mv = [t for i, t in enumerate(ts) if i and sum(abs(x - y) for x, y in zip(b[i * z:(i + 1) * z:7], b[(i - 1) * z:i * z:7])) / (z / 7) > 0.6]
        g = sorted((b2 - a2) * 1000 for a2, b2 in zip(mv, mv[1:]) if b2 - a2 < 0.4)
        print(f'{v} #{n}: {len(mv)} khung có chuyển động, cách nhau giữa {st.median(g):.0f} ms, 90 % {g[int(len(g) * .9)]:.0f} ms, xấu nhất {g[-1]:.0f} ms; CPU {c1 - c0} ms' if len(g) > 3 else f'{v} #{n}: không đủ khung ({len(mv)})', flush=True)
