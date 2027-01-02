"""The cover over a page that is drawn through DirectComposition, as on a PC with a graphics card (here by WARP). gpu.py <exe> <out>"""
import ctypes, http.server, json, os, subprocess, sys, threading, time
from ctypes import wintypes as w
from PIL import ImageGrab

exe, out = os.path.abspath(sys.argv[1]), sys.argv[2]; os.makedirs(out, exist_ok=True); slow, hits, bad = [0.0], [], []
u = ctypes.WinDLL('user32'); u.SetProcessDpiAwarenessContext.argtypes = [ctypes.c_void_p]; u.SetProcessDpiAwarenessContext(ctypes.c_void_p(-4)); W, H = u.GetSystemMetrics(0), u.GetSystemMetrics(1)
PAGE = b'''<!doctype html><title>t</title><body style="margin:0;background:rgb(0,0,200);color:#fff"><h1>trang</h1><canvas id=c width=300 height=200 style="position:fixed;left:60px;top:300px"></canvas><pre id=p></pre>
<script>const g=c.getContext('webgl'),d=g&&g.getExtension('WEBGL_debug_renderer_info');fetch('/gl?'+encodeURIComponent(d?g.getParameter(d.UNMASKED_RENDERER_WEBGL):'none'));if(g){g.clearColor(0,.6,0,1);g.clear(16384)}addEventListener('keydown',e=>fetch('/key?'+e.key))</script>'''


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'
    def do_GET(self):
        hits.append(self.path); p = self.path.split('?')[0]; b = PAGE if p == '/' else b'ok'; time.sleep(slow[0] if p == '/' else 0)
        self.send_response(200); self.send_header('Content-Type', 'text/html'); self.send_header('Cache-Control', 'no-cache'); self.send_header('Content-Length', str(len(b))); self.end_headers(); self.wfile.write(b)
    def log_message(self, *a): pass


srv = http.server.ThreadingHTTPServer(('127.0.0.1', 18321), Handler); srv.daemon_threads = True; threading.Thread(target=srv.serve_forever, daemon=True).start()
pref = os.path.join(os.environ['APPDATA'], 'io.github.optimismbliss', 'TorBox STRM', 'shared_preferences.json'); os.makedirs(os.path.dirname(pref), exist_ok=True); json.dump({'flutter.server_url': 'http://127.0.0.1:18321/'}, open(pref, 'w'))


def tops(pid):
    r = []

    @ctypes.WINFUNCTYPE(w.BOOL, w.HWND, w.LPARAM)
    def each(h, _):
        o = w.DWORD(); u.GetWindowThreadProcessId(h, ctypes.byref(o)); c = ctypes.create_unicode_buffer(64); u.GetClassNameW(h, c, 64)
        if o.value == pid and u.IsWindowVisible(h) and c.value.startswith('FLUTTER'): r.append(h)
        return True
    u.EnumWindows(each, 0); return r


def inside(h):
    r = []

    @ctypes.WINFUNCTYPE(w.BOOL, w.HWND, w.LPARAM)
    def each(c, _):
        n = ctypes.create_unicode_buffer(64); u.GetClassNameW(c, n, 64); r.append(n.value); return True
    u.EnumChildWindows(h, each, 0); return r


def look():
    im = ImageGrab.grab().convert('RGB'); s = u.GetDpiForSystem() / 96
    return im, im.getpixel((W // 2, round(32 + 26))), im.getpixel((120, 200))  # the search box of the outline, bare ground


def until(f, s):
    t = time.time()
    while time.time() - t < s:
        if f(): return round(time.time() - t, 2)
        time.sleep(.05)


def check(what, ok, more=''):
    print('ĐẠT  ' if ok else 'HỎNG ', what, more, flush=True)
    if not ok: bad.append(what)


for name, flags in (('thường', ''), ('gpu', '--ignore-gpu-blocklist --use-angle=d3d11-warp'), ('gpu-2', '--ignore-gpu-blocklist --enable-gpu-rasterization --use-angle=d3d11-warp --enable-zero-copy')):
    env = {**os.environ, 'LOCALAPPDATA': os.path.join(os.environ['LOCALAPPDATA'], 'gpu-' + name), **({'TBS_CO': flags} if flags else {})}; os.makedirs(env['LOCALAPPDATA'], exist_ok=True)
    for i in range(4):
        slow[0] = 0 if i in (0, 3) else 3.0; hits.clear(); p = subprocess.Popen([exe], cwd=os.path.dirname(exe), creationflags=8, env=env); until(lambda: tops(p.pid), 30)
        if slow[0]:
            time.sleep(1.2); im, box, ground = look(); im.save(f'{out}/{name}-{i}-cho.png'); check(f'{name} lần {i}: thấy khung chờ trên trang', max(box) - max(ground) >= 8, (box, ground, sorted(set(inside(tops(p.pid)[0])))))
        t = until(lambda: look()[2] == (0, 0, 200), 30); im = look()[0]; im.save(f'{out}/{name}-{i}-trang.png'); check(f'{name} lần {i}: thấy trang', t is not None, (t, sorted(set(inside(tops(p.pid)[0]))), [h for h in hits if h.startswith('/gl')]))
        time.sleep(2.5); check(f'{name} lần {i}: vẫn là trang', look()[2] == (0, 0, 200)); u.keybd_event(0x42, 0, 0, 0); u.keybd_event(0x42, 0, 2, 0); check(f'{name} lần {i}: bàn phím vào trang', until(lambda: '/key?b' in hits, 3))
        for h in tops(p.pid): u.PostMessageW(h, 0x10, 0, 0)
        try: p.wait(15)
        except subprocess.TimeoutExpired: p.kill(); check('đóng', False)
        time.sleep(2)
print('KẾT QUẢ', 'ĐẠT HẾT' if not bad else bad)
