"""Start-up of the app on Windows, the cases that must go on working. kiem.py <exe> <out> [case …]"""
import ctypes, http.server, json, os, re, shutil, subprocess, sys, threading, time
from ctypes import wintypes as w
import psutil
from PIL import ImageGrab

exe, out = os.path.abspath(sys.argv[1]), sys.argv[2]; only = sys.argv[3:]
os.makedirs(out, exist_ok=True); here = os.path.dirname(os.path.abspath(__file__))
u = ctypes.WinDLL('user32', use_last_error=True); u.SetProcessDpiAwarenessContext.argtypes = [ctypes.c_void_p]; u.SetProcessDpiAwarenessContext(ctypes.c_void_p(-4))
u.FindWindowExW.argtypes = [w.HWND, w.HWND, w.LPCWSTR, w.LPCWSTR]; u.FindWindowExW.restype = w.HWND
u.SetWindowPos.argtypes = [w.HWND, w.HWND] + [ctypes.c_int] * 4 + [w.UINT]
W, H = u.GetSystemMetrics(0), u.GetSystemMetrics(1)
FILM = open(os.path.join(here, 'phim.mkv'), 'rb').read()
BLUE, TEAL, FILMC = (0, 0, 200), (0, 160, 160), (192, 0, 192)
hits, gate, slow = [], [False], [0.0]


def page(color):
    return ('''<!doctype html><meta charset=utf-8><title>t</title><body style="margin:0;background:rgb%s;color:#fff"><h1>trang</h1>
<input id=i autofocus style="position:fixed;left:40%%;top:70%%"><script>const say=p=>fetch('/probe/'+p).catch(()=>{});
const play=()=>webviewAll.callHandler('torboxStrm',{type:'play',v:1,index:0,start:0,queue:[{key:'0123456789abcdef0123456789abcdef',url:location.origin+'/s/0123456789abcdef.mkv',title:'Phim thử'}]}).then(r=>say('play?'+encodeURIComponent(JSON.stringify(r))));
addEventListener('keydown',e=>{say('key?k='+e.key);if(e.key==='p'){e.preventDefault();play()}if(e.key==='r')location.reload();if(e.key==='x'){setInterval(()=>say('song?'+location.port),500);location.href='http://127.0.0.1:18322/ngoai'}});addEventListener('mousedown',()=>say('click'));
(async()=>{for(let i=0;i<400&&!window.webviewAll;i++)await new Promise(r=>setTimeout(r,25));if(!window.webviewAll)return say('bridge?none');const r=await webviewAll.callHandler('torboxStrm',{type:'caps'});say('bridge?'+(r&&r.ok)+'&dl='+TorBoxStrmApp.dl)})();
window.TorBoxStrmBridge={event:e=>say('event?'+encodeURIComponent(JSON.stringify(e)).slice(0,200))};</script>''' % (color,)).encode()


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'

    def reply(self, code, body=b'', **h):
        self.send_response(code)
        for a, b in h.items(): self.send_header(a.replace('_', '-'), b)
        self.send_header('Content-Length', str(len(body))); self.end_headers(); self.wfile.write(body)

    def do_GET(self):
        port = self.server.server_address[1]; hits.append((time.time(), port, self.path)); p = self.path.split('?')[0]
        if p == '/health': return self.reply(200, b'ok')
        if p == '/app': return self.reply(303, Location='/', Set_Cookie='tbs_app=1; Path=/; HttpOnly; SameSite=Lax; Max-Age=315360000')
        if gate[0] and 'tbs_app=1' not in (self.headers.get('Cookie') or ''): return self.reply(404, b'Not Found', Content_Type='text/plain')
        if p.startswith('/probe/'): return self.reply(200, b'ok')
        if p.startswith('/s/'):
            r = re.match(r'bytes=(\d+)-(\d*)', self.headers.get('Range') or '')
            a = int(r[1]) if r else 0; b = min(int(r[2]) if r and r[2] else len(FILM) - 1, len(FILM) - 1)
            return self.reply(206 if r else 200, FILM[a:b + 1], Content_Type='video/x-matroska', Accept_Ranges='bytes', **({'Content_Range': f'bytes {a}-{b}/{len(FILM)}'} if r else {}))
        if p != '/': return self.reply(404)
        time.sleep(slow[0])
        self.reply(200, page(BLUE if port == 18321 else TEAL), Content_Type='text/html', Cache_Control='no-cache')

    do_HEAD = do_GET
    def log_message(self, *a): pass


class Server(http.server.ThreadingHTTPServer):
    daemon_threads = True; request_queue_size = 64
    def handle_error(self, *a): pass


for port in (18321, 18322): threading.Thread(target=Server(('127.0.0.1', port), Handler).serve_forever, daemon=True).start()
pref = os.path.join(os.environ['APPDATA'], 'io.github.optimismbliss', 'TorBox STRM', 'shared_preferences.json'); os.makedirs(os.path.dirname(pref), exist_ok=True)
bad, running = [], []


def prefs(server='http://127.0.0.1:18321/', **more): json.dump({**({'flutter.server_url': server} if server else {}), **{'flutter.' + k: v for k, v in more.items()}}, open(pref, 'w'))


def home(name): return os.path.join(os.environ['LOCALAPPDATA'], 'kiem-' + name)


def start(name, **env):
    os.makedirs(home(name), exist_ok=True); hits.clear()
    p = subprocess.Popen([exe], cwd=os.path.dirname(exe), creationflags=8, env={**os.environ, 'LOCALAPPDATA': home(name), **env}); running.append(p); return p


def windows(pid):
    r = []

    @ctypes.WINFUNCTYPE(w.BOOL, w.HWND, w.LPARAM)
    def each(h, _):
        p = w.DWORD(); u.GetWindowThreadProcessId(h, ctypes.byref(p))
        if p.value == pid and u.IsWindowVisible(h):
            c = ctypes.create_unicode_buffer(64); u.GetClassNameW(h, c, 64)
            if c.value in ('FLUTTER_RUNNER_WIN32_WINDOW', 'WebviewWindow', 'TORBOX_PICKER_WINDOW'): r.append((h, c.value))
        return True
    u.EnumWindows(each, 0); return r


def rect(h): r = w.RECT(); u.GetWindowRect(h, ctypes.byref(r)); return r.left, r.top, r.right, r.bottom
def near(a, b): return all(abs(x - y) < 45 for x, y in zip(a, b))
def middle(): return ImageGrab.grab().convert('RGB').getpixel((W // 2, H // 3))


def until(f, s=25):
    t = time.time()
    while time.time() - t < s:
        if f(): return round(time.time() - t, 2)
        time.sleep(.1)
    return None


def see(color, s=25): return until(lambda: near(middle(), color), s)
def said(x): return any(x in q for _, _, q in hits)
def key(vk): u.keybd_event(vk, 0, 0, 0); time.sleep(.03); u.keybd_event(vk, 0, 2, 0); time.sleep(.15)
def typed(text):
    for ch in text + '\r':
        k = u.VkKeyScanW(ctypes.c_wchar(ch)); vk = k & 255; scan = u.MapVirtualKeyW(vk, 0)
        if k >> 8 & 1: u.keybd_event(0x10, 0x2A, 0, 0)
        u.keybd_event(vk, scan, 0, 0); u.keybd_event(vk, scan, 2, 0)
        if k >> 8 & 1: u.keybd_event(0x10, 0x2A, 2, 0)
        time.sleep(.03)


def shot(name): ImageGrab.grab().save(os.path.join(out, name + '.png'))


def check(case, what, ok, more=''):
    print(('ĐẠT   ' if ok is not None and ok is not False else 'HỎNG  ') + f'{case}: {what}', more, flush=True)
    if ok is None or ok is False: bad.append(f'{case}: {what}'); shot(f'HONG-{case}-{len(bad)}')


def close(p, s=20):
    for h, c in windows(p.pid):
        if c.startswith('FLUTTER'): u.PostMessageW(h, 0x10, 0, 0)
    t = until(lambda: p.poll() is not None, s)
    if t is None: p.kill()
    time.sleep(1); return t


def log(name):
    f = os.path.join(home(name), 'TorBoxSTRM', 'torbox-strm.log')
    return open(f, encoding='utf8', errors='replace').read() if os.path.exists(f) else ''


def phim(c):
    """Opened twice; a film from the page, back to the page, the keyboard with it."""
    prefs(); p = start(c); check(c, 'lần đầu: thấy trang', see(BLUE, 60)); check(c, 'cầu nối', until(lambda: said('bridge?true'), 10)); check(c, 'đóng', close(p))
    p = start(c); check(c, 'lần hai: thấy trang', see(BLUE)); check(c, 'cầu nối', until(lambda: said('bridge?true'), 10)); check(c, 'một cửa sổ', len(windows(p.pid)) == 1, windows(p.pid)); shot(c + '-trang')
    check(c, 'không gọi /app nữa', not said('/app'), [q for _, _, q in hits][:5])
    key(0x50); check(c, 'phim hiện', see(FILMC, 30)); shot(c + '-phim')
    for i in range(4):
        key(0x1B)
        if see(BLUE, 2.5): break
    check(c, 'đóng phim thấy lại trang', see(BLUE, 3)); hits.clear(); key(0x42); check(c, 'bàn phím về trang', until(lambda: said('key?k=b'), 3)); check(c, 'đóng hẳn', close(p))


def ket_noi(c):
    """The very first start: the form, an address typed in, and then the page, with the keyboard."""
    for wait in (6, 2):
        prefs(None); shutil.rmtree(home(c), ignore_errors=True); p = start(c); check(c, 'cửa sổ hiện', until(lambda: windows(p.pid), 20)); time.sleep(wait); h = windows(p.pid)[0][0]
        check(c, f'chờ {wait} giây: cửa sổ cỡ thường', not u.IsZoomed(h)); shot(f'{c}-{wait}'); web = [q for q in psutil.process_iter(['name', 'cmdline']) if q.info['name'] == 'msedgewebview2.exe' and c in ' '.join(q.info['cmdline'] or [])]
        typed('http://127.0.0.1:18321'); t = time.time(); hits.clear(); a = see(BLUE, 40); q = [x for x in hits if x[2] == '/']; check(c, 'thấy trang', a, [x for _, _, x in hits][:5])
        print('   KN', os.path.basename(os.path.dirname(exe)), f'chờ={wait} trình duyệt={len(web)} hỏi={round((q[0][0] - t) * 1000) if q else None} thấy={round(a * 1000) if a else None}', flush=True)
        check(c, 'cầu nối', until(lambda: said('bridge?true'), 10)); time.sleep(.6); check(c, 'phóng to', u.IsZoomed(h)); check(c, 'một cửa sổ', len(windows(p.pid)) == 1, windows(p.pid)); check(c, 'vẫn là trang', near(middle(), BLUE), middle())
        hits.clear(); key(0x42); check(c, 'bàn phím vào trang', until(lambda: said('key?k=b'), 3)); shot(f'{c}-{wait}-xong'); check(c, 'đóng', close(p))
    p = start(c); check(c, 'lần sau mở thẳng trang', see(BLUE)); close(p)


def tai_lai(c):
    """Loaded again by itself; a link to another site opens in the system's browser, not here."""
    prefs(); p = start(c); see(BLUE, 60); close(p); p = start(c); check(c, 'thấy trang', see(BLUE)); until(lambda: said('bridge?true'), 10); hits.clear()
    key(0x52); check(c, 'tải lại: máy chủ được hỏi', until(lambda: any(q == '/' for _, _, q in hits), 5)); check(c, 'tải lại: cầu nối', until(lambda: said('bridge?true'), 10)); check(c, 'tải lại: thấy trang', see(BLUE, 5)); time.sleep(.5)
    hits.clear(); key(0x58); time.sleep(4); alive = [q for _, port, q in hits if 'song?18321' in q]; check(c, 'trang khác không mở trong app', len(alive) > 3, [q for _, _, q in hits][:12])
    subprocess.run(['taskkill', '/F', '/IM', 'msedge.exe'], capture_output=True); close(p)


def ngay(c):
    """▶ the moment the page is there: the player's libraries are not loaded yet."""
    prefs(); p = start(c); see(BLUE, 60); close(p); p = start(c); check(c, 'thấy trang', see(BLUE)); key(0x50); check(c, 'phim hiện', see(FILMC, 30)); close(p)


def cong(c):
    """A server that only lets the app in (404 without its mark)."""
    prefs(); gate[0] = True
    for i in (1, 2, 3):
        if i == 3: shutil.rmtree(os.path.join(home(c), 'TorBoxSTRM', 'WebWindow'), ignore_errors=True)  # the mark is lost, the note is not
        p = start(c); check(c, f'lần {i}: thấy trang', see(BLUE, 60), [q for _, _, q in hits][:6]); close(p)
    gate[0] = False


def mat_mang(c):
    """Nobody answers; then somebody does."""
    prefs(); p = start(c); see(BLUE, 60); close(p); prefs('http://127.0.0.1:18399/')
    for i in (1, 2):
        p = start(c); time.sleep(8); shot(f'{c}-{i}'); check(c, f'lần {i}: app nói không mở được', 'load error' in log(c)); check(c, 'không phải trang cũ', not near(middle(), BLUE) and not near(middle(), TEAL), middle())
        if i == 1: close(p)
    threading.Thread(target=Server(('127.0.0.1', 18399), Handler).serve_forever, daemon=True).start()
    close(p); p = start(c); check(c, 'có lại mạng: thấy trang', see(TEAL, 40)); close(p)


def doi_may(c):
    """Another server than the one remembered."""
    prefs(); p = start(c); see(BLUE, 60); close(p); prefs('http://127.0.0.1:18322/')
    p = start(c); check(c, 'thấy trang máy chủ mới', see(TEAL)); time.sleep(1.5); check(c, 'vẫn là nó', near(middle(), TEAL), middle()); check(c, 'cầu nối', said('bridge?true')); close(p)
    p = start(c); check(c, 'lần sau mở thẳng máy chủ mới', see(TEAL)); check(c, 'không hỏi máy chủ cũ', not any(q[1] == 18321 for q in hits)); close(p)


def khong_may(c):
    """No server any more: the form, not a page."""
    prefs(); p = start(c); see(BLUE, 60); close(p); prefs(None); p = start(c); time.sleep(6); shot(c); check(c, 'không còn trang', not near(middle(), BLUE), middle()); close(p)
    p = start(c); until(lambda: windows(p.pid), 10); time.sleep(.3); z = u.IsZoomed(windows(p.pid)[0][0]); time.sleep(4); shot(c + '-2'); check(c, 'lần sau nữa: cửa sổ cỡ thường ngay từ đầu', not z and not u.IsZoomed(windows(p.pid)[0][0])); close(p)


def thieu(c):
    """WebView2 is not there."""
    prefs(); p = start(c); see(BLUE, 60); close(p); time.sleep(2)
    here = [d for d in (r'C:\Program Files (x86)\Microsoft\EdgeWebView',) if os.path.isdir(d)]
    for d in here: subprocess.run(['taskkill', '/F', '/IM', 'msedgewebview2.exe'], capture_output=True); os.rename(d, d + '-x')
    p = start(c); time.sleep(9); shot(c); check(c, 'nhật ký nói thiếu', 'WebView2 Runtime' in log(c), (here, log(c)[-400:])); close(p)
    for d in here: os.rename(d + '-x', d)
    p = start(c); check(c, 'có lại thì mở được', see(BLUE, 40)); close(p)


def khac_ban(c):
    """The note was written by another version of the app: its page is not kept."""
    prefs(); p = start(c); see(BLUE, 60); until(lambda: said('bridge?true'), 10); close(p); f = os.path.join(home(c), 'TorBoxSTRM', 'first-page')
    note = open(f, 'rb').read(); check(c, 'có ghi nhớ', b'dl: 1' in note, len(note)); open(f, 'wb').write(note.replace(b'dl: 1', b'dl: 7'))
    p = start(c); check(c, 'bản mở sớm dùng mã cũ', until(lambda: said('dl=7') or said('dl=1'), 15)); check(c, 'trang cuối dùng mã mới', until(lambda: said('dl=1'), 15), [q for _, _, q in hits]); check(c, 'thấy trang', see(BLUE)); time.sleep(3)
    check(c, 'vẫn thấy', near(middle(), BLUE), middle()); check(c, 'nhật ký: bỏ bản mở sớm', 'dropped=' in log(c)); close(p)
    p = start(c); check(c, 'lần sau giữ bản mở sớm', see(BLUE)); time.sleep(3); check(c, 'nhật ký: giữ', 'kept=' in log(c).splitlines()[-1] or 'kept=' in log(c)); close(p)
    open(f, 'wb').write(b'rac\0' * 9); p = start(c); check(c, 'ghi nhớ hỏng: vẫn mở được', see(BLUE, 40)); close(p)
    os.remove(f); p = start(c); until(lambda: windows(p.pid), 10); time.sleep(.1); z = u.IsZoomed(windows(p.pid)[0][0]); check(c, 'từ bản cũ lên (chưa có ghi nhớ): phóng to ngay', z); check(c, 'thấy trang', see(BLUE)); close(p)


def dong_som(c):
    """Closed before Flutter is there."""
    prefs(); p = start(c); see(BLUE, 60); close(p)
    for wait in (.03, .12, .25, .5):
        p = start(c); t = until(lambda: windows(p.pid), 10); time.sleep(wait); t = close(p, 8); check(c, f'đóng sau {wait} giây: thoát hẳn', t, (t, p.poll()))
    time.sleep(3); web = [q.pid for q in psutil.process_iter(['name', 'cmdline']) if q.info['name'] == 'msedgewebview2.exe' and c in ' '.join(q.info['cmdline'] or [])]; check(c, 'không còn tiến trình trình duyệt', not web, web)
    p = start(c); check(c, 'mở lại được', see(BLUE, 40)); close(p)


def nhung(c):
    """The page inside the Flutter window (the other kind of web view)."""
    prefs(); p = start(c); see(BLUE, 60); close(p); prefs(web_window=False); p = start(c); t = see(BLUE, 40); shot(c); check(c, 'thấy trang', t or 'page finished' in log(c), middle()); close(p)


def co_gian(c):
    """The page follows the window at once."""
    prefs(); p = start(c); see(BLUE, 60); close(p); p = start(c); see(BLUE); until(lambda: said('bridge?true'), 10); time.sleep(1); h = windows(p.pid)[0][0]
    for name, f in (('thu về cỡ thường', lambda: u.ShowWindow(h, 9)), ('kéo nhỏ', lambda: u.SetWindowPos(h, None, 60, 40, 820, 560, 4)), ('phóng to', lambda: u.ShowWindow(h, 3))):
        f(); time.sleep(.06); q = u.FindWindowExW(h, None, 'WebviewWindow', None); a = rect(q); b = w.RECT(); u.GetClientRect(h, ctypes.byref(b)); o = w.POINT(0, 0); u.ClientToScreen(h, ctypes.byref(o))
        check(c, name, a == (o.x, o.y + round(32 * u.GetDpiForWindow(h) / 96), o.x + b.right, o.y + b.bottom), (a, (o.x, o.y, b.right, b.bottom)))
        time.sleep(.5); shot(f'{c}-{name}')
    close(p)


def hai_lan(c):
    """Started twice at once."""
    prefs(); p = start(c); see(BLUE, 60); close(p); a = start(c); b = start(c); t = see(BLUE); time.sleep(3); live = [q for q in (a, b) if q.poll() is None]
    check(c, 'một bản sống', len(live) == 1 and t, len(live)); [close(q) for q in live]


def cham(c):
    """A server that takes its time: something to look at from the first moment."""
    prefs(); p = start(c); see(BLUE, 60); close(p); slow[0] = 7
    p = start(c)
    for t, n in ((.25, 1), (.6, 2), (2, 3), (4, 4)): time.sleep(t); shot(f'{c}-{n}')
    check(c, 'thấy trang', see(BLUE)); slow[0] = 0; close(p)


cases = [phim, ket_noi, tai_lai, ngay, cong, mat_mang, doi_may, khong_may, khac_ban, dong_som, thieu, co_gian, hai_lan, cham] + ([nhung] if 'nhung' in only else [])  # nhung: no graphics capture on CI, the released app fails there too
for f in cases:
    if only and f.__name__ not in only: continue
    c = f.__name__
    try: f(c)
    except Exception as e:
        import traceback; traceback.print_exc(); bad.append(f'{c}: {e!r}')
    gate[0] = False; slow[0] = 0
    for q in running:
        if q.poll() is None: print('   còn chạy', q.pid); q.kill()
    time.sleep(1); print('   ---', '\n       '.join(log(c).splitlines()[-14:]), flush=True); running.clear()
    left = [q.pid for q in psutil.process_iter(['name']) if q.info['name'] == 'TorBoxSTRM.exe']
    if left: check(c, 'không còn tiến trình', False, left)
print('KẾT QUẢ', 'ĐẠT HẾT' if not bad else bad); sys.exit(bool(bad))
