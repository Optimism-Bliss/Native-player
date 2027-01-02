#!/usr/bin/env python3
"""So cả cách mở cũ / mới của app: bench3.py <cũ|mới|mới-nguội> <tệp> <start> ; SEEKS="600 300"
mới = app hỏi /s/ bằng kết nối đang giữ (1 lượt đi về), cùng lúc mpv mở địa chỉ tại máy; nguội = kết nối mới (3 lượt)"""
import http.client, http.server, json, os, ssl, statistics as st, sys, threading, time
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import probe as p; from app_opts import BASE
mode, f, start = sys.argv[1:4]; N = int(os.environ.get('N', '5')); rows = []
O = os.environ.get('ORIGIN', '127.0.0.1:8443'); S = ssl._create_unverified_context()
found = {'ev': threading.Event(), 'url': ''}
class Local(http.server.BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'
    def log_message(self, *a): pass
    def do_GET(self):
        found['ev'].wait(20)
        self.send_response(302); self.send_header('Location', found['url']); self.send_header('Cache-Control', 'max-age=2400'); os.environ.get('AR') != '0' and self.send_header('Accept-Ranges', 'bytes'); self.send_header('Content-Length', '0'); self.end_headers()
srv = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Local); threading.Thread(target=srv.serve_forever, daemon=True).start()
def ask(c):
    c.request('GET', '/s/' + f, headers={'Range': 'bytes=0-0', 'User-Agent': 'libmpv'}); r = c.getresponse(); r.read(); found['url'] = r.getheader('Location'); found['ev'].set()
new = mode != 'cũ'; opts = dict(BASE)
if new: opts.update({'stream-lavf-o': 'tcp_nodelay=1,initial_request_size=1048576,short_seek_size=1048576' if start != '0' else 'tcp_nodelay=1', 'cache-secs': '300', 'demuxer-mkv-subtitle-preroll': 'no'})
for a in sys.argv[4:]: k, v = a.split('=', 1); opts[k] = v
for i in range(N):
    pl = p.P(opts); found['ev'].clear(); c = None
    if new:
        c = http.client.HTTPSConnection(*O.split(':'), context=S)
        if mode == 'mới': ask(c); found['ev'].clear(); time.sleep(.2)
    t0 = time.time(); r = {}
    if new:
        threading.Thread(target=ask, args=(c,), daemon=True).start()
        if start != '0': pl.set('hr-seek', 'no')
    if start != '0': pl.set('start', start)
    pl.cmd('loadfile', f'http://127.0.0.1:{srv.server_port}/{f}' if new else f'https://{O}/s/{f}')
    pl.wait([p.RESTART]); r['khung đầu'] = time.time() - t0
    if new: pl.set('hr-seek', 'yes')
    r['_pos'] = pl.get('time-pos'); r['_tracks'] = pl.get('track-list/count')
    for s in os.environ.get('SEEKS', '').split():
        time.sleep(float(os.environ.get('GAP', '1.5'))); t1 = time.time()
        if new: pl.set('cache-secs', '30'); pl.set('demuxer-readahead-secs', '30')
        pl.cmd('seek', s, 'absolute+keyframes' if new else 'absolute'); pl.wait([p.RESTART]); r[f'tua {s}'] = time.time() - t1; r[f'_p{s}'] = pl.get('time-pos')
    pl.close(); rows.append(r)
print(f'{mode:10} {f:13} @{start:4}', ' · '.join(f"{k} {st.median([r[k] for r in rows])*1000:5.0f} ({min(r[k] for r in rows)*1000:.0f}–{max(r[k] for r in rows)*1000:.0f})" for k in rows[0] if not k.startswith('_')), '|', {k: v for k, v in rows[-1].items() if k.startswith('_')}, flush=True)
