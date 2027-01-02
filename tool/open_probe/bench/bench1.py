#!/usr/bin/env python3
"""Mốc thời gian mở phim: bench1.py <tệp> <start|0> [k=v tuỳ chọn mpv]…  (URL mặc định = /s/ của máy chủ giả; DIRECT=1 = link CDN thẳng)"""
import json, os, sys, time, statistics as st
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import probe as p; from app_opts import BASE
f, start = sys.argv[1], sys.argv[2]; extra = dict(a.split('=', 1) for a in sys.argv[3:])
N = int(os.environ.get('N', '5')); LOGS = os.environ.get('LOG')
direct = os.environ.get('DIRECT'); rows = []
def logpos(): return os.path.getsize(LOGS) if LOGS else 0
for i in range(N):
    url = f'https://127.0.0.1:8444/cdn/{f}?sig={int(time.time())}' if direct else f'https://127.0.0.1:8443/s/{f}'
    pl = p.P({**BASE, **extra}, log=open(os.environ['MPVLOG'], 'w') if os.environ.get('MPVLOG') else None)
    lp = logpos(); t0 = time.time()
    if start != '0': pl.set('start', start)
    pl.cmd('loadfile', url)
    r = {}
    if pl.wait([p.LOADED, p.END]) == p.END: print('END?', pl.warn); pl.close(); continue
    r['mở xong tệp'] = time.time() - t0
    pl.wait([p.RESTART]); r['khung đầu'] = time.time() - t0
    time.sleep(0.3); r['_pos'] = pl.get('time-pos'); r['_tracks'] = pl.get('track-list/count')
    for a in os.environ.get('TRACKS', '').split():
        # đổi tiếng / phụ đề giữa phim: tới khi tiếng / hình chạy lại đều
        time.sleep(2); k, v = a.split('='); lq = logpos(); t1 = time.time(); pl.set(k, v); last = None; gap = 0; prev = time.time()
        while time.time() - t1 < 4:
            x = pl.get('audio-pts') if k == 'aid' else pl.get('time-pos'); now = time.time()
            if x != last: gap = max(gap, now - prev); last = x; prev = now
            time.sleep(0.005)
        r['đứng khi ' + a] = gap; r['_yc ' + a] = sum(1 for l in open(LOGS).read()[lq:].splitlines() if '"m"' in l) if LOGS else ''
    for s in os.environ.get('SEEKS', '').split():
        # tua khi đã phát được một chút
        time.sleep(float(os.environ.get('GAP', '1.0')))
        t1 = time.time(); pl.cmd('seek', s.rstrip('k'), 'absolute+keyframes' if s.endswith('k') else 'absolute'); pl.wait([p.RESTART]); r[f'tua {s}'] = time.time() - t1; r[f'_p{s}'] = pl.get('time-pos')
    if 'cache-on-disk' in extra: r['_đĩa MB'] = os.environ.get('CD') and round(sum(os.stat('/proc/self/fd/' + x).st_size for x in os.listdir('/proc/self/fd') if 'mpv-cache' in (os.readlink('/proc/self/fd/' + x) if os.path.islink('/proc/self/fd/' + x) else '')) / 1e6)
    pl.close(); rows.append(r)
    if LOGS and i == N - 1 and os.environ.get('SHOW'):
        for l in open(LOGS).read()[lp:].splitlines():
            e = json.loads(l); print('   %6.0f ms %s' % ((e['t'] - t0) * 1000, {k: v for k, v in e.items() if k != 't'}))
if rows:
    print(' · '.join(f"{k} {st.median([r[k] for r in rows if k in r])*1000:.0f}" + (f" ({min(r[k] for r in rows)*1000:.0f}–{max(r[k] for r in rows)*1000:.0f})") for k in rows[0] if not k.startswith('_')),
      '|', {k: v for k, v in rows[-1].items() if k.startswith('_')}, pl.warn[:3])
