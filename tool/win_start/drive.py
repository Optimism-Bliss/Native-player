"""Start-up of the app on Windows, measured from outside: process, window, first request, page on screen, close.
drive.py <out> <mode> <runs> <name>=<exe>[?ENV=VALUE&…] …
mode: warm (opened a moment ago), cold (nothing in the file cache, not even of Windows), fresh (no profile either), boot (Windows and
WebView2 have been used, this app has not: a restarted PC), reopen (closed and opened at once).
The server is a model of the real one: every request takes one round trip, a new connection two more (TCP, TLS 1.3)."""
import ctypes, http.server, json, os, re, shutil, statistics, subprocess, sys, threading, time
from ctypes import wintypes as w
import psutil
from PIL import ImageGrab

out, mode, runs = sys.argv[1], sys.argv[2], int(sys.argv[3])
variants = []
for a in sys.argv[4:]:
    name, rest = a.split('=', 1)
    exe, _, env = rest.partition('?')
    variants.append((name, os.path.abspath(exe), dict(e.split('=', 1) for e in env.split('&') if e)))
os.makedirs(out, exist_ok=True)
RTT = float(os.environ.get('RTT', '0.09'))
SLOW = float(os.environ.get('SLOW', '0'))  # seconds the server thinks about the first page
PORT = 18321
LIMIT = 25 if mode in ('warm', 'reopen') else 60
SETTLE = float(os.environ.get('SETTLE', '1.5'))  # before the memory is counted
u = ctypes.WinDLL('user32', use_last_error=True); g = ctypes.WinDLL('gdi32'); k = ctypes.WinDLL('kernel32', use_last_error=True)
u.SetProcessDPIAware()
u.GetDC.restype = ctypes.c_void_p; u.GetDC.argtypes = [w.HWND]; g.GetPixel.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_int]; g.GetPixel.restype = w.DWORD
W, H = u.GetSystemMetrics(0), u.GetSystemMetrics(1)
dc = u.GetDC(None)
for f in (g.CreateCompatibleDC, g.CreateCompatibleBitmap, g.SelectObject): f.restype = ctypes.c_void_p
g.CreateCompatibleDC.argtypes = [ctypes.c_void_p]; g.CreateCompatibleBitmap.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_int]; g.SelectObject.argtypes = [ctypes.c_void_p] * 2
g.BitBlt.argtypes = [ctypes.c_void_p] + [ctypes.c_int] * 4 + [ctypes.c_void_p, ctypes.c_int, ctypes.c_int, w.DWORD]
mem = g.CreateCompatibleDC(dc); g.SelectObject(mem, g.CreateCompatibleBitmap(dc, 1, H))
now = time.perf_counter

GREEN, BLUE = (0, 200, 0), (0, 0, 200)
HTML = b'''<!doctype html><title>t</title><meta charset=utf-8><body style="margin:0;background:rgb(0,200,0)"><h1>page</h1>
<input id=i style="position:fixed;left:40%;top:60%;width:20%;height:40px" autofocus><script src="/ui.js?v=1"></script>'''
JS = b'''const say=(p)=>fetch('/probe/'+p).catch(()=>{});
new PerformanceObserver((l,o)=>{const e=l.getEntriesByName('first-contentful-paint')[0];if(e){o.disconnect();say('fcp?seen='+Math.round(performance.now())+'&at='+Math.round(e.startTime))}}).observe({type:'paint',buffered:true});
fetch('/api/home').then(r=>r.json()).then(()=>{document.body.style.background='rgb(0,0,200)';requestAnimationFrame(()=>say('painted'))});
(async()=>{for(let i=0;i<200&&!window.webviewAll;i++)await new Promise(r=>setTimeout(r,25));
 if(!window.webviewAll)return say('bridge?none');
 const t=performance.now(),r=await window.webviewAll.callHandler('torboxStrm',{type:'caps'});say('bridge?ok='+(r&&r.ok)+'&ms='+Math.round(performance.now()-t)+'&app='+encodeURIComponent(JSON.stringify(window.TorBoxStrmApp)))})();
addEventListener('keydown',e=>say('key?k='+encodeURIComponent(e.key)));addEventListener('mousedown',()=>say('click'));'''
# the next version of the server: the page lies in the browser's cache and draws the first screen of last time by itself
MEMORY = os.environ.get('UI') == 'nho'
if MEMORY:
    card = '<div class="c"><div class="p" style="background:linear-gradient(%ddeg,#234,#%03x)"></div><b>Phim %d</b><i>2026 · 4K</i></div>'
    HTML = ('''<!doctype html><title>t</title><meta charset=utf-8><style>body{margin:0;background:rgb(0,200,0);color:#eee;font:14px "Segoe UI"}.r{display:flex;gap:13px;padding:20px 140px;overflow:hidden}
.c{flex:0 0 184px}.p{height:276px;border-radius:10px;border:1px solid #333;box-shadow:0 2px 8px #0008}.c b,.c i{display:block;margin:6px 2px}#rows{margin-top:420px}''' + ''.join(f'.x{i}>.y{i}:hover{{color:#{i:03x};padding:{i % 9}px}}' for i in range(1500)) + '''</style>
<body><div id=rows></div><input id=i style="position:fixed;left:40%;top:60%;width:20%;height:40px" autofocus>
<script>if(localStorage.home){document.body.style.background='rgb(0,0,200)';document.getElementById('rows').innerHTML=localStorage.home}</script><script defer src="/ui.js?v=2"></script>''').encode()
    JS += ("localStorage.home=`" + ''.join('<div class=r>' + ''.join(card % (i * 7 % 360, i * 53 % 4096, i) for i in range(r * 12, r * 12 + 12)) + '</div>' for r in range(8)) + "`;").encode()
hits, conns = [], []


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'

    def setup(self):
        super().setup(); self.first = True; conns.append(now())

    def reply(self, code, body=b'', **h):
        self.send_response(code)
        for a, b in h.items(): self.send_header(a.replace('_', '-'), b)
        self.send_header('Content-Length', str(len(body))); self.end_headers(); self.wfile.write(body)

    def do_GET(self):
        hits.append((now(), self.path))
        p = self.path.split('?')[0]
        if p.startswith('/probe/'): return self.reply(200, b'ok')
        time.sleep(RTT * (3 if self.first else 1)); self.first = False
        if p == '/app': return self.reply(303, Location='/', Set_Cookie='tbs_app=1; Path=/; HttpOnly; SameSite=Lax; Max-Age=315360000')
        if p == '/health': return self.reply(200, b'ok')
        if p == '/ui.js': return self.reply(200, JS, Content_Type='text/javascript', Cache_Control='public, max-age=31536000, immutable')
        if p == '/favicon.ico': return self.reply(404)
        if p == '/api/home': return self.reply(200, b'{"ok":1}', Content_Type='application/json', Cache_Control='private, no-cache')
        time.sleep(SLOW)
        if self.headers.get('If-None-Match') == '"v1"': return self.reply(304, ETag='"v1"', Cache_Control='no-cache')
        self.reply(200, HTML, Content_Type='text/html', Cache_Control='private, max-age=31536000' if MEMORY else 'no-cache', ETag='"v1"')

    def log_message(self, *a): pass


class Server(http.server.ThreadingHTTPServer):
    daemon_threads = True; request_queue_size = 64
    def handle_error(self, *a): pass


HOST = os.environ.get('HOST', '127.0.0.1')  # another name: the way through DNS and proxy settings
srv = Server(('127.0.0.1' if HOST == '127.0.0.1' else '', PORT), Handler)
threading.Thread(target=srv.serve_forever, daemon=True).start()
pref = os.path.join(os.environ['APPDATA'], 'io.github.optimismbliss', 'TorBox STRM')
os.makedirs(pref, exist_ok=True)
json.dump({'flutter.server_url': f'http://{HOST}:{PORT}/'}, open(os.path.join(pref, 'shared_preferences.json'), 'w'))


def privilege(name):
    a = ctypes.WinDLL('advapi32', use_last_error=True); tok = w.HANDLE(); luid = ctypes.c_int64()
    k.GetCurrentProcess.restype = w.HANDLE
    a.OpenProcessToken(w.HANDLE(k.GetCurrentProcess()), 0x28, ctypes.byref(tok)); a.LookupPrivilegeValueW(None, name, ctypes.byref(luid))

    class TP(ctypes.Structure): _pack_ = 4; _fields_ = [('n', w.DWORD), ('luid', ctypes.c_int64), ('at', w.DWORD)]
    a.AdjustTokenPrivileges(tok, False, ctypes.byref(TP(1, luid.value, 2)), 0, None, None)


def forget_files():
    """Empty the file cache, as after a restart of the PC."""
    for p in ('SeProfileSingleProcessPrivilege', 'SeIncreaseQuotaPrivilege'): privilege(p)
    nt = ctypes.WinDLL('ntdll'); r = []
    for cmd in (2, 3, 4):  # working sets, modified list, standby list
        c = ctypes.c_int(cmd); r.append(nt.NtSetSystemInformation(80, ctypes.byref(c), 4))
    time.sleep(1.5)
    return r


def warm_windows():
    """Another copy of the app, in a folder of its own, opens its page and goes: Windows and WebView2 are in memory again."""
    exe = os.path.abspath(os.environ['OTHER']); local = os.path.join(os.environ['LOCALAPPDATA'], 'do-am'); os.makedirs(local, exist_ok=True)
    hits.clear(); p = subprocess.Popen([exe], cwd=os.path.dirname(exe), creationflags=8, env={**os.environ, 'LOCALAPPDATA': local})
    t = now()
    while now() - t < 60 and not any(q.startswith('/api/home') for _, q in list(hits)): time.sleep(.1)
    time.sleep(1); fam = family(p.pid)
    for h, c, r in windows(p.pid):
        if c.startswith('FLUTTER'): u.PostMessageW(h, 0x10, 0, 0)
    psutil.wait_procs(fam, timeout=15); time.sleep(1)


def windows(pid):
    r = []

    @ctypes.WINFUNCTYPE(w.BOOL, w.HWND, w.LPARAM)
    def each(h, _):
        p = w.DWORD(); u.GetWindowThreadProcessId(h, ctypes.byref(p))
        if p.value == pid and u.IsWindowVisible(h):
            c = ctypes.create_unicode_buffer(64); u.GetClassNameW(h, c, 64)
            b = w.RECT(); u.GetWindowRect(h, ctypes.byref(b))
            if c.value in ('FLUTTER_RUNNER_WIN32_WINDOW', 'WebviewWindow'): r.append((h, c.value, (b.left, b.top, b.right, b.bottom)))
        return True
    u.EnumWindows(each, 0)
    return r


def column(*ys):
    """Pixels in the middle of the screen, all of one moment (reading the screen waits for the next picture)."""
    g.BitBlt(mem, 0, 0, 1, H, dc, W // 2, 0, 0xCC0020)
    return [(c & 255, c >> 8 & 255, c >> 16 & 255) for c in (g.GetPixel(mem, 0, y) for y in ys)]


def near(a, b): return all(abs(x - y) < 40 for x, y in zip(a, b))


def outline(c): return 18 <= c[0] <= 40 and abs(c[0] - c[1]) < 3 and 2 <= c[2] - c[0] <= 9


def family(pid):
    try: p = psutil.Process(pid); return [p] + p.children(recursive=True)
    except psutil.Error: return []


def key(vk):
    u.keybd_event(vk, 0, 0, 0); u.keybd_event(vk, 0, 2, 0)


def run(name, exe, env, i):
    local = os.path.join(os.environ['LOCALAPPDATA'], 'do-' + name); base = os.path.join(local, 'TorBoxSTRM')
    os.makedirs(local, exist_ok=True)
    if mode == 'fresh': shutil.rmtree(base, ignore_errors=True)
    if mode in ('cold', 'fresh', 'boot'): forget_files()
    if mode == 'boot': warm_windows()
    log = os.path.join(base, 'torbox-strm.log'); seen = os.path.getsize(log) if os.path.exists(log) else 0
    u.SetCursorPos(W - 3, H // 2)
    hits.clear(); conns.clear()
    m, story, last = {}, [], None
    wall = time.time(); t0 = now()
    p = subprocess.Popen([exe], cwd=os.path.dirname(exe), creationflags=8, env={**os.environ, 'LOCALAPPDATA': local, **env})
    desk = None; shots = []
    at = lambda: round((now() - t0) * 1000)
    while now() - t0 < LIMIT:
        if p.poll() is not None: print('   DIED', p.poll(), at()); break
        ws = windows(p.pid); c, bar, pill = column(H // 3, 10, 52); t = at()
        state = ([(a[1][:7], a[2]) for a in ws], c, bar, pill)
        if state != last: story.append((t, *state)); last = state
        if desk is None: desk = c
        if SLOW and len(shots) < 4 and t > (150, 700, 3000, 7000)[len(shots)]:
            ImageGrab.grab().save(os.path.join(out, f'cho-{name}-{i}-{t}.png')); shots.append(t)
        if ws and 'cua_so' not in m: m['cua_so'] = t
        if ws and 'vung_lam_viec' not in m and any(r[2] - r[0] >= W for _, _, r in ws): m['vung_lam_viec'] = t
        if ws and outline(pill) and 'khung_cho' not in m: m['khung_cho'] = t
        if near(c, GREEN) and 'trang' not in m: m['trang'] = t
        if near(c, BLUE):
            m.setdefault('trang', t); m['nha'] = t; break
        time.sleep(.002)
    bright = [x for x in story if x[0] >= m.get('cua_so', 0) and x[0] < m.get('trang', 1e9) and max(x[2]) > 120 and x[1]]
    after = [x for x in story if 'khung_cho' in m and m['khung_cho'] < x[0] < m.get('trang', 0) and not outline(x[4])]
    shot = ImageGrab.grab(); shot.save(os.path.join(out, f'{mode}-{name}-{i}.png'))
    first = lambda s: next((round((t - t0) * 1000) for t, q in list(hits) if q.startswith(s)), None)
    if conns: m['ket_noi'] = round((conns[0] - t0) * 1000)
    if hits: m['yeu_cau'] = round((hits[0][0] - t0) * 1000)
    m['html'] = first('/?') if first('/?') is not None else next((round((t - t0) * 1000) for t, q in hits if q == '/'), None)
    m['goi_api'] = first('/api/home')
    # the page has the keyboard, and answers a click
    time.sleep(.6); key(0x41); time.sleep(.3)
    b = [r for _, c, r in windows(p.pid)]
    if b:
        x, y = (b[0][0] + b[0][2]) // 2, b[0][1] + (b[0][3] - b[0][1]) // 4
        u.SetCursorPos(x, y); u.mouse_event(2, 0, 0, 0, 0); u.mouse_event(4, 0, 0, 0, 0)
    time.sleep(.4)
    probes = [q for _, q in list(hits) if q.startswith('/probe/')]
    m['cau_noi'] = first('/probe/bridge')
    ok = {'phim': any('key' in q for q in probes), 'bam': any('click' in q for q in probes), 'cau': [q for q in probes if 'bridge' in q][:1], 'fcp': [q[11:] for q in probes if 'fcp' in q][:1],
          'mot_cua_so': len(windows(p.pid)) == 1, 'yeu_cau': [q for _, q in list(hits) if not q.startswith('/probe')]}
    time.sleep(SETTLE)
    fam = family(p.pid); web = [q for q in fam if q.pid != p.pid and 'webview2' in q.name().lower()]
    ram = lambda ps: round(sum(q.memory_full_info().uss for q in ps) / 1048576)
    try: m['tien_trinh'], m['ram_app'], m['ram_web'] = len(fam), ram([psutil.Process(p.pid)]), ram(web)
    except psutil.Error as e: print('ram', e)
    m['tt_web'] = ' '.join(f"{(re.search(r'--type=([a-z-]+)(?:.*--utility-sub-type=([a-zA-Z_.]+))?', ' '.join(q.cmdline())) or [0, 'browser'])[1][:8]}+{round((q.create_time() - wall) * 1000)}" for q in sorted(web, key=lambda q: q.create_time())) if i <= 2 else ''
    profiles = {}
    for q in web:
        try: a = ' '.join(q.cmdline())
        except psutil.Error: continue
        d = re.search(r'user-data-dir="?([^" ]+)', a); profiles[os.path.basename(os.path.dirname(d[1].rstrip('\\'))) if d else '?'] = profiles.get(os.path.basename(os.path.dirname(d[1].rstrip('\\'))) if d else '?', 0) + 1
    ok['ho_so'] = profiles; ok['nhay_sang'] = len(bright); ok['mat_khung'] = [(x[0], x[4]) for x in after][:4]
    # close, the way the viewer does
    ws = windows(p.pid); t1 = now()
    for h, c, r in ws:
        if c.startswith('FLUTTER'): u.PostMessageW(h, 0x10, 0, 0)
    if mode == 'reopen':  # and open again at once
        print(f'{mode} {name} #{i}', json.dumps(m), json.dumps(ok, ensure_ascii=False), flush=True)
        time.sleep((.03, .15, .4, .8)[i % 4])
        return m
    gone = None
    while now() - t1 < 25:
        if gone is None and not windows(p.pid): gone = round((now() - t1) * 1000)
        if p.poll() is not None: break
        time.sleep(.003)
    m['dong_khuat'] = gone; m['dong_het'] = round((now() - t1) * 1000) if p.poll() is not None else None
    left = [q for q in fam if q.is_running()]
    psutil.wait_procs(left, timeout=15); m['dong_web'] = round((now() - t1) * 1000)
    for q in fam:
        if q.is_running():
            print('   left over', q.pid); q.kill()
    lines = []
    if os.path.exists(log):
        with open(log, encoding='utf8', errors='replace') as f: f.seek(seen); lines = f.read().splitlines()
    marks = []
    for l in lines:
        try: marks.append((round((time.mktime(time.strptime(l[:19], '%Y-%m-%dT%H:%M:%S')) + float('0' + l[19:26]) - wall) * 1000), l[27:900]))
        except ValueError: pass
    json.dump({'mode': mode, 'name': name, 'i': i, 'ms': m, 'ok': ok, 'story': story, 'log': marks}, results, ensure_ascii=False); results.write('\n'); results.flush()
    print(f'{mode} {name} #{i}', json.dumps(m), json.dumps(ok, ensure_ascii=False), flush=True)
    if i <= 1 or not (ok['phim'] and ok['bam'] and ok['cau'] and ok['mot_cua_so'] and m.get('nha')):
        for s in story[:60]: print('     ', s)
        for s in marks[:30]: print('      log', s)
    time.sleep(1)
    return m


print(f'{mode}: screen {W}x{H}, {psutil.cpu_count()} cores, {round(psutil.virtual_memory().total/2**30)} GB, RTT {RTT*1000:.0f} ms', flush=True)
results = open(os.path.join(out, f'{mode}.jsonl'), 'a', encoding='utf8')
table = {n: [] for n, _, _ in variants}
for i in range(0 if mode in ('warm', 'reopen') else 1, runs + 1):  # warm: the first round only fills the caches
    for v in (variants if i % 2 else variants[::-1]):
        m = run(*v, i)
        if i: table[v[0]].append(m)
cols = ['cua_so', 'vung_lam_viec', 'khung_cho', 'ket_noi', 'yeu_cau', 'html', 'trang', 'goi_api', 'nha', 'cau_noi', 'tien_trinh', 'ram_app', 'ram_web', 'dong_khuat', 'dong_het', 'dong_web']
text = f'### {mode} (trung vị [nhỏ nhất – lớn nhất] của {runs} lần)\n\n| bản | ' + ' | '.join(cols) + ' |\n|' + '---|' * (len(cols) + 1) + '\n'
for n, ms in table.items():
    cell = []
    for c in cols:
        v = [m[c] for m in ms if m.get(c) is not None]
        cell.append(f'**{statistics.median(v):.0f}** [{min(v)}–{max(v)}]' + ('' if len(v) == len(ms) else f' ({len(v)}/{len(ms)})') if v else '—')
    text += f'| {n} | ' + ' | '.join(cell) + ' |\n'
print(text)
if mode == 'reopen':
    time.sleep(5); left = [q.pid for q in psutil.process_iter(['name']) if q.info['name'] in ('TorBoxSTRM.exe',)]; print('left over:', left)
if os.environ.get('GITHUB_STEP_SUMMARY'): open(os.environ['GITHUB_STEP_SUMMARY'], 'a', encoding='utf8').write(text + '\n')
