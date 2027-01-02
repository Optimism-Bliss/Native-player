"""The whole app on Windows: its page asks for a film, the film shows, it is closed, the page is back.
drive.py <out> <name>=<exe> …   every copy in turn, several rounds, each request 90 ms late (a new connection 270 ms)."""
import ctypes, http.server, json, os, re, statistics as st, subprocess, sys, threading, time
from ctypes import wintypes as w
from PIL import ImageGrab

out = sys.argv[1]; apps = dict(a.split('=', 1) for a in sys.argv[2:]); ROUNDS = int(os.environ.get('ROUNDS', '4'))
os.makedirs(out, exist_ok=True)
u = ctypes.WinDLL('user32', use_last_error=True); u.SetProcessDPIAware()
KEY = '0123456789abcdef0123456789abcdef'
cmd, seen, LATE = {}, {}, .09
PAGE = b'''<!doctype html><title>t</title><body style="margin:0;background:#00c800"><h1>page</h1><script>
const send=m=>window.webviewAll.callHandler('torboxStrm',m);let last=0;
(async function f(){try{const c=await (await fetch('/cmd?'+last)).json();if(c.n>last&&window.webviewAll){last=c.n;navigator.sendBeacon('/t0');send(c.msg)}}catch(e){}setTimeout(f,60)})()
</script>'''


class H(http.server.BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'
    fresh = True

    def body(self, code, data, kind='text/html', **more):
        self.send_response(code); self.send_header('Content-Type', kind); self.send_header('Content-Length', str(len(data)))
        for k, v in more.items(): self.send_header(k.replace('_', '-'), v)
        self.end_headers()
        if self.command != 'HEAD': self.wfile.write(data)

    def do_POST(self):
        self.rfile.read(int(self.headers.get('Content-Length') or 0))
        if self.path == '/t0': seen['t0'] = time.perf_counter()
        self.body(204, b'')

    def do_HEAD(self): self.do_GET()

    def do_GET(self):
        p = self.path
        if p.startswith('/cmd'): return self.body(200, json.dumps(cmd or {'n': 0}).encode(), 'application/json', Cache_Control='no-store')
        time.sleep(LATE * 3 if self.fresh else LATE); self.fresh = False
        seen.setdefault('log', []).append(p.split('?')[0][:20] + ' ' + str(self.headers.get('Range') or ''))
        if p.startswith('/s/'):
            self.send_response(302); self.send_header('Location', f'http://127.0.0.1:18322/cdn{p[2:]}'); self.send_header('Content-Length', '0'); return self.end_headers()
        if p.startswith('/cdn/'): return self.film()
        if p.startswith('/health'): return self.body(200, b'ok')
        if p.startswith('/api'): return self.body(404, b'{}', 'application/json')
        self.body(200, PAGE)

    def film(self):
        size = os.path.getsize('film.mkv'); m = re.match(r'bytes=(\d+)-(\d*)', self.headers.get('Range') or ''); a = int(m[1]) if m else 0; b = int(m[2]) if m and m[2] else size - 1
        self.send_response(206 if m else 200); self.send_header('Content-Type', 'video/x-matroska'); self.send_header('Accept-Ranges', 'bytes'); self.send_header('Content-Length', str(b - a + 1))
        if m: self.send_header('Content-Range', f'bytes {a}-{b}/{size}')
        self.end_headers()
        try:
            with open('film.mkv', 'rb') as f:
                f.seek(a); left = b - a + 1
                while left > 0:
                    d = f.read(min(131072, left)); self.wfile.write(d); left -= len(d); time.sleep(.01)  # ~12 MB/s
        except OSError: pass

    def log_message(self, *a): pass


for port in (18321, 18322): threading.Thread(target=http.server.ThreadingHTTPServer(('127.0.0.1', port), H).serve_forever, daemon=True).start()
pref = os.path.join(os.environ['APPDATA'], 'io.github.optimismbliss', 'TorBox STRM'); os.makedirs(pref, exist_ok=True)
json.dump({'flutter.server_url': 'http://127.0.0.1:18321/'}, open(os.path.join(pref, 'shared_preferences.json'), 'w'))


def colour():
    px = ImageGrab.grab(bbox=(500, 300, 524, 324)).resize((1, 1)).getpixel((0, 0))[:3]
    return 'page' if px[1] > 150 and px[0] < 70 and px[2] < 70 else 'film' if px[0] > 120 and px[2] > 120 and px[1] < 110 else str(px)


def until(what, limit, t=None):
    t = t or time.perf_counter()
    while time.perf_counter() - t < limit:
        if colour() == what: return round((time.perf_counter() - t) * 1000)
        time.sleep(.01)
    return None


def key(vk): u.keybd_event(vk, 0, 0, 0); time.sleep(.03); u.keybd_event(vk, 0, 2, 0)


n = 0
def play(start=0):
    global n
    n += 1; seen.pop('t0', None); seen['log'] = []
    cmd.update(n=n, msg={'type': 'play', 'v': 1, 'queue': [{'key': KEY, 'url': f'http://127.0.0.1:18321/s/{KEY}.mkv', 'title': 'Phim thu', 'file': 'Phim.2024.1080p.mkv'}], 'index': 0, 'start': start})
    t = time.perf_counter()
    while 't0' not in seen and time.perf_counter() - t < 15: time.sleep(.005)
    return until('film', 40, seen.get('t0', t))


got = {a: {} for a in apps}; bad = 0
def note(a, k, v):
    global bad
    got[a].setdefault(k, []).append(v); bad += v is None
    print(f'   {a:5} {k}: {v}', flush=True)


for r in range(ROUNDS):
    for a, exe in apps.items():
        cmd.clear(); t = time.perf_counter(); p = subprocess.Popen([exe], cwd=os.path.dirname(exe), creationflags=8)
        note(a, 'mo app toi trang', until('page', 60, t)); time.sleep(9)
        for k, at in (('phim dau tien', 0), ('phim xem do (phut 4)', 240), ('phim mo lai', 0)):
            note(a, k, play(at))
            if r == 0: ImageGrab.grab().save(os.path.join(out, f'{a}-{n}.png')); print('      ', seen['log'][:9])
            time.sleep(2.5)
            key(0x1B); time.sleep(1.2)  # leaves full screen, the film goes on
            t = time.perf_counter(); key(0x1B); note(a, 'dong phim ve trang', until('page', 15, t)); time.sleep(1.5)
        for h in [None]:
            subprocess.run(['taskkill', '/PID', str(p.pid)], capture_output=True)
        t = time.perf_counter()
        try: p.wait(20); note(a, 'dong app', round((time.perf_counter() - t) * 1000))
        except subprocess.TimeoutExpired: note(a, 'dong app', None); p.kill()
        time.sleep(2)
print('\n== trung vi (ms)')
for k in next(iter(got.values())):
    print(f'== {k:24}', ' | '.join(f"{a}: {round(st.median([x for x in v.get(k, []) if x is not None] or [-1]))} {v.get(k)}" for a, v in got.items()))
log = os.path.join(os.environ['LOCALAPPDATA'], 'TorBoxSTRM', 'torbox-strm.log'); print(open(log, encoding='utf8', errors='replace').read()[-7000:])
sys.exit(1 if bad else 0)
