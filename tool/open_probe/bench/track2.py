import os, sys, time
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import probe as p; from app_opts import BASE
URL = os.environ.get('CDN', '127.0.0.1:8444'); F = os.environ.get('FILM', 'thuc.mkv')
import statistics as st
def frozen(pl, s, k='time-pos'):
    """Tổng thời gian đồng hồ phim đứng (các đoạn > 80 ms) trong s giây"""
    t1 = time.time(); last = pl.get(k); prev = t1; tot = 0
    while time.time() - t1 < s:
        pl.wait([99], 0.006); x = pl.get(k); now = time.time()
        if x != last:
            if now - prev > .08: tot += now - prev
            last = x; prev = now
    if time.time() - prev > .08: tot += time.time() - prev
    return tot * 1000
def run(name, act, n=int(os.environ.get('N', '3'))):
    v = []
    for i in range(n):
        pl = p.P({**BASE, 'stream-lavf-o': 'tcp_nodelay=1,initial_request_size=524288,short_seek_size=524288', 'hr-seek': 'no', **dict(a.split('=', 1) for a in sys.argv[1:])})
        pl.set('start', '403'); pl.cmd('loadfile', f'https://{URL}/cdn/{F}?sig={int(time.time())}'); pl.wait([p.RESTART]); pl.set('hr-seek', 'yes')
        frozen(pl, float(os.environ.get('WARM', '3'))); a = float(pl.get('time-pos')); act(pl); v.append(frozen(pl, 5)); b = float(pl.get('time-pos')); pl.close()
    print(f'{name:46} phim đứng {st.median(v):5.0f} ms  {[round(x) for x in v]}  (trôi {b-a:.1f} s sau 5 s)', flush=True)
def both(k, v, gap):
    def f(pl):
        pl.set(k, v)
        if gap is not None:
            if gap: time.sleep(gap)
            pl.cmd('seek', '0', 'relative+exact')
    return f
run('đổi tiếng: chỉ aid (đang dùng)', both('aid', '2', None))
run('đổi tiếng: aid + tua tại chỗ', both('aid', '2', 0))
run('đổi phụ đề: chỉ sid', both('sid', '2', None))
run('đổi phụ đề: sid, 15 ms sau tua (đang dùng)', both('sid', '2', .015))
run('đổi phụ đề: sid + tua tại chỗ liền nhau', both('sid', '2', 0))
