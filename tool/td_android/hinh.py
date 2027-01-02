#!/usr/bin/env python3
"""Cái mắt thấy: quay màn hình lúc mở app, tính từ khung đầu tiên đổi (cửa sổ chờ hiện) tới lúc có ảnh bìa và tới lúc màn hình đủ như cuối. hinh.py <số lượt> <bản…>"""
import json, os, re, statistics as st, subprocess, sys, time
from drive import sh, pkg, ACT, OUT, launch, prefs, one, SRV
N, vs = int(sys.argv[1]), sys.argv[2:]; W, H = 90, 160
def read(f):
    p = subprocess.run(['ffmpeg', '-v', 'info', '-i', f, '-fps_mode', 'passthrough', '-vf', f'scale={W}:{H}:flags=area,format=gray,showinfo', '-f', 'rawvideo', '-'], capture_output=True)
    ts = [float(x) for x in re.findall(r'pts_time:([\d.]+)', p.stderr.decode(errors='replace'))]; b = p.stdout; z = W * H
    return [(t, b[i * z:(i + 1) * z]) for i, t in enumerate(ts) if (i + 1) * z <= len(b)]
for srv, port in [(s, {'cũ': 8443, 'mới': 8445}[s]) for s in os.environ.get('TD_SERVERS', 'cũ').split()]:
    SRV[0] = 'h' + {'cũ': 'c', 'mới': 'm'}[srv]; res = {v: [] for v in vs}
    for v in vs:
        sh(f'am force-stop {pkg(v)}'); prefs(v, server=f'https://10.0.2.2:{port}/')
        for i in range(3): launch(v, 'moi', f'moi-{v}-{i}'); time.sleep(9); sh('input keyevent HOME'); time.sleep(1.5); sh(f'am force-stop {pkg(v)}')
    for n in range(N):
        for v in vs[n % len(vs):] + vs[:n % len(vs)]:
            for o in vs: sh(f'am force-stop {pkg(o)}')
            sh('input keyevent HOME'); time.sleep(1.8)
            rec = subprocess.Popen(['adb', 'shell', 'screenrecord --size 360x640 --bit-rate 3000000 --time-limit 7 /sdcard/h.mp4'], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL); time.sleep(1.3)
            sh(f'am start -n {pkg(v)}/{ACT}'); rec.wait(); time.sleep(0.3); f = f'{OUT}/hinh-{SRV[0]}-{v}-{n}.mp4'; subprocess.run(['adb', 'pull', '/sdcard/h.mp4', f], capture_output=True)
            fr = read(f); rows = range(int(H * .05), int(H * .95)); first = fr[0][1]; last = fr[-1][1]; t0 = None; bia = du = None; trang = 0; pt = None
            idx = [y * W + x for y in rows for x in range(W)]; low = [y * W + x for y in range(int(H * .70), int(H * .92)) for x in range(W)]
            for t, x in fr:
                if t0 is None and sum(abs(x[i] - first[i]) for i in idx[::7]) / len(idx[::7]) > 3: t0 = t
                if t0 is None: continue
                if pt is not None and white > .5: trang += t - pt
                white = sum(x[i] > 225 for i in idx[::7]) / len(idx[::7]); pt = t
                near = sum(abs(x[i] - last[i]) < 14 for i in idx) / len(idx); m = [x[i] for i in low]; lit = sum(abs(x[i] - last[i]) < 14 for i in low) / len(low)
                if bia is None and lit > .9 and max(m) > 60: bia = t
                if near > .96: du = du if du is not None else t
                else: du = None
            r = {'bìa': (bia - t0) * 1000 if bia and t0 else None, 'đủ': (du - t0) * 1000 if du and t0 else None, 'trắng': trang * 1000}; res[v].append(r); print(srv, n, v, {k: round(a) if a is not None else None for k, a in r.items()}, flush=True)
    t = [f'\n### mắt thấy, máy chủ {srv} (ms từ khung đầu đổi)', '| | ' + ' | '.join(vs) + ' |', '|---|' + '---|' * len(vs)]
    for k, name in (('bìa', 'ảnh bìa hiện'), ('đủ', 'màn hình đủ như cuối'), ('trắng', 'thời gian màn trắng')):
        c = []
        for v in vs: a = sorted(r[k] for r in res[v] if r[k] is not None); c.append(f'{st.median(a):.0f} ({a[len(a)//4]:.0f}–{a[len(a)*3//4]:.0f}; {len(a)})' if a else '-')
        t.append(f'| {name} | ' + ' | '.join(c) + ' |')
    print('\n'.join(t), flush=True); open(f'{OUT}/ket-qua.md', 'a').write('\n'.join(t) + '\n')
