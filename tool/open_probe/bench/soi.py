#!/usr/bin/env python3
"""Mổ một lần mở theo cách mới: soi.py <tệp> <start> [tuỳ chọn=giá trị…] — lời của mpv và yêu cầu tới máy chủ trên một trục thời gian"""
import http.client, http.server, json, os, re, ssl, sys, threading, time
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import probe as p; from app_opts import BASE
f, start = sys.argv[1:3]; O = os.environ.get('ORIGIN', '127.0.0.1:8443'); S = ssl._create_unverified_context(); R = os.environ['LOG']
found = {'ev': threading.Event(), 'url': ''}; out = []
class Local(http.server.BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'
    def log_message(self, *a): pass
    def do_GET(self):
        t = time.time(); found['ev'].wait(20); out.append((t, 'app', 'mpv hỏi địa chỉ tại máy')); out.append((time.time(), 'app', 'trả 302'))
        self.send_response(302); self.send_header('Location', found['url']); self.send_header('Cache-Control', 'max-age=2400'); os.environ.get('AR') != '0' and self.send_header('Accept-Ranges', 'bytes'); self.send_header('Content-Length', '0'); self.end_headers()
srv = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Local); threading.Thread(target=srv.serve_forever, daemon=True).start()
def ask(c):
    c.request('GET', '/s/' + f, headers={'Range': 'bytes=0-0', 'User-Agent': 'libmpv'}); r = c.getresponse(); r.read(); found['url'] = r.getheader('Location'); found['ev'].set()
OLD = os.environ.get('OLD') == '1'; opts = dict(BASE); OLD or opts.update({'stream-lavf-o': 'tcp_nodelay=1,initial_request_size=524288,short_seek_size=524288', 'cache-secs': '300', 'demuxer-mkv-subtitle-preroll': 'no'})
for a in sys.argv[3:]: k, v = a.split('=', 1); opts[k] = v
class Lines:
    def write(s, x):
        t, l = x.rstrip('\n').split(' ', 1); out.append((float(t), 'mpv', l))
pl = p.P(opts, log=Lines()); c = http.client.HTTPSConnection(*O.split(':'), context=S); ask(c); found['ev'].clear(); time.sleep(.3); out.clear()
t0 = time.time(); OLD or threading.Thread(target=ask, args=(c,), daemon=True).start()
if start != '0': OLD or pl.set('hr-seek', 'no'); pl.set('start', start)
pl.cmd('loadfile', f'https://{O}/s/{f}' if OLD else f'http://127.0.0.1:{srv.server_port}/{f}'); pl.wait([p.RESTART]); t1 = time.time(); pl.set('hr-seek', 'yes')
time.sleep(1.5); t2 = time.time(); out.append((t2, 'app', 'TUA 600')); pl.cmd('seek', '600', 'absolute' if OLD else 'absolute+keyframes'); pl.wait([p.RESTART]); t3 = time.time()
for l in open(R):
    e = json.loads(l)
    if e['t'] >= t0: out.append((e.pop('t'), e.pop('role', ''), ' '.join(f'{k}={v}' for k, v in e.items() if k in ('conn', 'ev', 'hs', 'path', 'range', 'bytes'))))
print(f'== {"CŨ " if OLD else ""}{f} @{start} {" ".join(sys.argv[3:])}: khung đầu {(t1-t0)*1000:.0f} ms, tua 600 {(t3-t2)*1000:.0f} ms')
skip = re.compile(r'Set property|osd|Command line|Setting option|ao/|vo/null|libass|fontselect|user-data|Available|Loading|\+ |lua')
for t, who, l in sorted(out):
    if t0 <= t <= t1 + .05 or t2 - .001 <= t <= t3 + .05:
        if not skip.search(l): print(f'{(t - (t0 if t < t2 - .001 else t2)) * 1000:7.0f} {who:6} {l[:170]}')
pl.close()
