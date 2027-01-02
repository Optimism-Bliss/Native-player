"""Many copies of the app at once (Windows): which ones live, does each window answer and show its page?
drive.py <exe> <scenario> <out>"""
import ctypes, http.server, json, os, subprocess, sys, threading, time
from ctypes import wintypes as w
from PIL import ImageGrab

exe, scenario, out = sys.argv[1:4]
os.makedirs(out, exist_ok=True)
u = ctypes.WinDLL('user32', use_last_error=True)
u.SetProcessDPIAware()
u.SendMessageTimeoutW.argtypes = [w.HWND, w.UINT, w.WPARAM, w.LPARAM, w.UINT, w.UINT, ctypes.POINTER(ctypes.c_size_t)]
PAGE = b'<!doctype html><title>t</title><body style="margin:0;background:#00c800"><h1>page</h1>'
hits = []


class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        hits.append(self.path)
        if scenario == 'cham': time.sleep(9)
        body = b'ok' if self.path.startswith('/health') else PAGE
        self.send_response(200); self.send_header('Content-Type', 'text/html'); self.send_header('Content-Length', str(len(body))); self.end_headers()
        self.wfile.write(body)

    def log_message(self, *a): pass


srv = http.server.ThreadingHTTPServer(('127.0.0.1', 18321), H)
threading.Thread(target=srv.serve_forever, daemon=True).start()
pref = os.path.join(os.environ['APPDATA'], 'io.github.optimismbliss', 'TorBox STRM')
os.makedirs(pref, exist_ok=True)
json.dump({'flutter.server_url': 'http://127.0.0.1:18321/'}, open(os.path.join(pref, 'shared_preferences.json'), 'w'))


def pids():
    o = subprocess.run(['tasklist', '/FI', f'IMAGENAME eq {os.path.basename(exe)}', '/FO', 'CSV', '/NH'], capture_output=True, text=True).stdout
    return sorted(int(l.split('","')[1]) for l in o.splitlines() if l.startswith('"'))


def windows():
    r = []

    @ctypes.WINFUNCTYPE(w.BOOL, w.HWND, w.LPARAM)
    def each(h, _):
        c = ctypes.create_unicode_buffer(64); t = ctypes.create_unicode_buffer(64); p = w.DWORD()
        u.GetClassNameW(h, c, 64); u.GetWindowTextW(h, t, 64); u.GetWindowThreadProcessId(h, ctypes.byref(p))
        if c.value in ('FLUTTER_RUNNER_WIN32_WINDOW', 'WebviewWindow'):
            r.append((h, c.value, t.value, p.value, bool(u.IsWindowVisible(h))))
        return True
    u.EnumWindows(each, 0)
    return r


def answers(h):
    x = ctypes.c_size_t()
    return bool(u.SendMessageTimeoutW(h, 0, 0, 0, 2, 2000, ctypes.byref(x)))


def look(name):
    live = pids(); print(f'== {name}: {len(live)} copies {live}; page asked {len(hits)}x', flush=True)
    for h, c, t, p, v in windows():
        if not v:
            print(f'   pid {p} {c} {t!r} hidden'); continue
        u.ShowWindow(h, 9) if u.IsIconic(h) else None
        # a window of another process only comes to the front after a key press of ours
        u.keybd_event(0x12, 0, 0, 0); u.SetForegroundWindow(h); u.keybd_event(0x12, 0, 2, 0); time.sleep(1.5)
        r = w.RECT(); u.GetWindowRect(h, ctypes.byref(r))
        im = ImageGrab.grab(all_screens=True); im.save(os.path.join(out, f'{name}-{p}.png'))
        px = im.getpixel((min(max((r.left + r.right) // 2, 0), im.width - 1), min((r.top + r.bottom) // 2, im.height - 1)))[:3]
        print(f'   pid {p} {c} {t!r} {r.right-r.left}x{r.bottom-r.top} answers={answers(h)} page={"YES" if px[1] > 150 and px[0] < 60 else "no"} {px}', flush=True)


def start(limited=False):
    if limited:
        subprocess.run(['runas', '/trustlevel:0x20000', f'"{exe}"'], capture_output=True)
    else:
        subprocess.Popen([exe], cwd=os.path.dirname(exe), creationflags=8)


def shut():
    for h, c, t, p, v in windows():
        if c.startswith('FLUTTER'): u.PostMessageW(h, 0x10, 0, 0)


if scenario == 'lan-luot':
    start(); time.sleep(20); look('1'); start(); time.sleep(15); look('2'); start(); time.sleep(15); look('3')
elif scenario == 'cung-luc':
    for _ in range(3): start()
    time.sleep(30); look('3')
elif scenario == 'dong-mo':
    start(); time.sleep(20)
    for i in range(4):
        shut(); time.sleep(.3); start(); time.sleep(15); look(f'{i+1}')
elif scenario == 'quyen-1':
    start(); time.sleep(20); look('1'); start(True); time.sleep(20); look('2')
elif scenario == 'quyen-2':
    start(True); time.sleep(20); look('1'); start(); time.sleep(20); look('2')
elif scenario == 'an':  # the first copy shows no window (closing slowly)
    start(); time.sleep(15); look('1')
    for h, c, t, p, v in windows(): u.ShowWindow(h, 0)
    start(); time.sleep(10); look('2-cho'); time.sleep(20); look('3')
elif scenario == 'cham':  # the page is late: what does the app's own window show meanwhile?
    start(); time.sleep(13); ImageGrab.grab().save(os.path.join(out, 'dang-cho.png')); time.sleep(14); look('1')
elif scenario == 'hong':  # the server is gone: the error page of the app
    srv.shutdown(); srv.server_close(); start(); time.sleep(25); ImageGrab.grab().save(os.path.join(out, 'loi.png'))
elif scenario == 'thu-nho':
    start(); time.sleep(15)
    for h, c, t, p, v in windows(): u.ShowWindow(h, 6) if v else None
    time.sleep(1); start(); time.sleep(5)
    print('minimized', [bool(u.IsIconic(h)) for h, c, t, p, v in windows() if v]); look('1')
elif scenario == 'treo':  # the first copy is stuck with its window on screen
    start(); time.sleep(15); look('1')
    k = ctypes.WinDLL('kernel32'); k.OpenProcess.restype = ctypes.c_void_p
    ctypes.WinDLL('ntdll').NtSuspendProcess(ctypes.c_void_p(k.OpenProcess(0x800, False, pids()[0])))
    for h, c, t, p, v in windows(): u.PostMessageW(h, 0, 0, 0)
    start(); time.sleep(17)
    u.FindWindowW.restype = w.HWND; d = u.FindWindowW('#32770', 'TorBox STRM'); print('dialog', bool(d))
    ImageGrab.grab().save(os.path.join(out, 'hoi.png')); u.PostMessageW(w.HWND(d), 0x111, 6, 0); time.sleep(20); look('2')
elif scenario == 'khoa-cam':  # the lock cannot be opened (the first copy has other rights)
    k = ctypes.WinDLL('kernel32', use_last_error=True); a = ctypes.WinDLL('advapi32')
    class SA(ctypes.Structure): _fields_ = [('n', w.DWORD), ('sd', ctypes.c_void_p), ('i', w.BOOL)]
    sd = ctypes.c_void_p(); a.ConvertStringSecurityDescriptorToSecurityDescriptorW('D:(D;;GA;;;WD)', 1, ctypes.byref(sd), None)
    sa = SA(ctypes.sizeof(SA), sd, False); k.CreateMutexW.restype = ctypes.c_void_p
    m = k.CreateMutexW(ctypes.byref(sa), False, 'Local\\TorBoxSTRM.running'); print('lock', bool(m))
    start(); time.sleep(15); look('1'); start(); time.sleep(20); look('2'); start(); time.sleep(20); look('3')
for root in (os.environ['LOCALAPPDATA'], os.environ['APPDATA'], os.environ['TEMP']):
    for d, _, fs in os.walk(root):
        for f in fs:
            if 'torbox' in (d + f).lower() and f.endswith('.log') and 'WebView' not in d and 'WebWindow' not in d:
                print('---', f); print(open(os.path.join(d, f), encoding='utf8', errors='replace').read()[-5000:])
for p in pids(): subprocess.run(['taskkill', '/F', '/PID', str(p)], capture_output=True)
