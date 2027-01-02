#!/usr/bin/env python3
"""Mở xong có chạy đều không: bench4.py <cũ|mới> <tệp> <start> [tuỳ chọn=giá trị…]
khung đầu = bấm → hình đầu; chạy đều = bấm → lúc phim đã đi được 3 giây, trừ 3 giây; đứng = tổng thời gian chờ dữ liệu trong 3 giây đó"""
import http.client, http.server, os, ssl, statistics as st, sys, threading, time
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import probe as p; from app_opts import BASE
mode, f, start = sys.argv[1:4]; N = int(os.environ.get('N', '5')); O = os.environ.get('ORIGIN', '127.0.0.1:8443'); S = ssl._create_unverified_context()
found = {'ev': threading.Event(), 'url': ''}
class Local(http.server.BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'
    def log_message(self, *a): pass
    def do_GET(self):
        found['ev'].wait(20); self.send_response(302); self.send_header('Location', found['url']); self.send_header('Cache-Control', 'max-age=2400')
        if os.environ.get('AR') != '0': self.send_header('Accept-Ranges', 'bytes')
        self.send_header('Content-Length', '0'); self.end_headers()
srv = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Local); threading.Thread(target=srv.serve_forever, daemon=True).start()
def ask(c):
    c.request('GET', '/s/' + f, headers={'Range': 'bytes=0-0', 'User-Agent': 'libmpv'}); r = c.getresponse(); r.read(); found['url'] = r.getheader('Location'); found['ev'].set()
new = mode != 'cũ'; opts = dict(BASE)
if new: opts.update({'stream-lavf-o': 'tcp_nodelay=1,initial_request_size=1048576,short_seek_size=1048576' if start != '0' else 'tcp_nodelay=1', 'cache-secs': '300', 'demuxer-mkv-subtitle-preroll': 'no'})
for a in sys.argv[4:]: k, v = a.split('=', 1); opts[k] = v
if os.environ.get('TTFB'):
    c = http.client.HTTPSConnection(*O.split(':'), context=S); c.request('GET', '/ctl?ttfb=' + os.environ['TTFB']); c.getresponse().read(); c.close()
rows = []
for i in range(N):
    pl = p.P(opts); found['ev'].clear()
    if new: c = http.client.HTTPSConnection(*O.split(':'), context=S); ask(c); found['ev'].clear(); time.sleep(.2)
    t0 = time.time()
    if new:
        threading.Thread(target=ask, args=(c,), daemon=True).start()
        if start != '0': pl.set('hr-seek', 'no')
    if start != '0': pl.set('start', start)
    pl.cmd('loadfile', f'http://127.0.0.1:{srv.server_port}/{f}' if new else f'https://{O}/s/{f}')
    pl.wait([p.RESTART]); first = time.time() - t0; at = float(pl.get('time-pos') or 0); still = 0.0; last = time.time()
    while time.time() - t0 < 30:
        pl.wait([], .01); now = time.time()
        if pl.get('paused-for-cache') == 'yes': still += now - last
        last = now
        if float(pl.get('time-pos') or 0) >= at + 3: break
    rows.append((first, time.time() - t0 - 3, still)); pl.close()
m = lambda i: st.median(r[i] for r in rows) * 1000
print(f'{mode:4} {f:12} @{start:4} khung đầu {m(0):5.0f} · chạy đều {m(1):5.0f} ({min(r[1] for r in rows)*1000:.0f}–{max(r[1] for r in rows)*1000:.0f}) · đứng {m(2):5.0f}', flush=True)
