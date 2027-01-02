"""Does looking the server's name up early help? dns.py <exe> <runs>   A name server of our own answers after a while, as at home
(the name is hardly ever in the resolver's cache). Everything else is passed on to the one that was there."""
import ctypes, http.server, json, os, re, socket, statistics, struct, subprocess, sys, threading, time
from ctypes import wintypes as w
import psutil

exe, runs = os.path.abspath(sys.argv[1]), int(sys.argv[2]); DELAY, UP = float(os.environ.get('DELAY', '.08')), os.environ['UPSTREAM']; asked, hits = [], []; wpad = ['answer']; known, near = {}, [False]  # near: the resolver remembers, as a router's or a provider's does
NAME = 'may.nha-thu.net'


def one(s, data, peer):
    q, i = [], 12
    while data[i]: q.append(data[i + 1:i + 1 + data[i]].decode('latin1')); i += data[i] + 1
    kind = struct.unpack('>H', data[i + 1:i + 3])[0]; name = '.'.join(q).lower(); question = data[12:i + 5]; asked.append((time.time(), name, kind, peer[1]))
    if name == NAME:
        if not near[0] or time.time() - known.get(kind, 0) > 2: time.sleep(DELAY); known[kind] = time.time()
        a = b'\xc0\x0c\0\1\0\1\0\0\0\2\0\4\x7f\0\0\1' if kind == 1 else b''
        return s.sendto(data[:2] + struct.pack('>HHHHH', 0x8180, 1, 1 if a else 0, 0, 0) + question + a, peer)
    if name.startswith('wpad'):
        if wpad[0] == 'silent': return
        return s.sendto(data[:2] + struct.pack('>HHHHH', 0x8183, 1, 0, 0, 0) + question, peer)
    t = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); t.settimeout(3)
    try: t.sendto(data, (UP, 53)); s.sendto(t.recvfrom(4096)[0], peer)
    except OSError: pass
    finally: t.close()


def serve():
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s.bind(('127.0.0.1', 53)); print('name server is up', flush=True)
    while True:
        try: data, peer = s.recvfrom(4096); threading.Thread(target=one, args=(s, data, peer), daemon=True).start()
        except OSError as e: print('dns', e)


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'
    def do_GET(self):
        hits.append((time.time(), self.path)); p = self.path.split('?')[0]; b = b'ok' if p != '/' else b'<!doctype html><title>t</title><body style="background:#00c"><h1>trang</h1><script>new PerformanceObserver(()=>fetch("/probe/fcp")).observe({type:"paint",buffered:true})</script>'
        self.send_response(200 if p != '/favicon.ico' else 404); self.send_header('Content-Type', 'text/html'); self.send_header('Cache-Control', 'no-cache'); self.send_header('Content-Length', str(len(b))); self.end_headers(); self.wfile.write(b)
    def log_message(self, *a): pass


threading.Thread(target=serve, daemon=True).start(); srv = http.server.ThreadingHTTPServer(('127.0.0.1', 18321), Handler); srv.daemon_threads = True; threading.Thread(target=srv.serve_forever, daemon=True).start()
ps = lambda c: subprocess.run(['powershell', '-NoProfile', '-c', c], capture_output=True, text=True).stdout.strip()
print(ps("Get-DnsClientServerAddress -AddressFamily IPv4 | ft InterfaceAlias,ServerAddresses | Out-String")); nic = ps("(Get-NetRoute -DestinationPrefix 0.0.0.0/0 | Sort-Object RouteMetric | Select-Object -First 1).InterfaceAlias"); print('nic', nic)
ps(f"Set-DnsClientServerAddress -InterfaceAlias '{nic}' -ServerAddresses 127.0.0.1; Clear-DnsClientCache"); time.sleep(2)
try: print('resolves', socket.getaddrinfo(NAME, 1)[0][4], [a[1:] for a in asked])
except OSError as e: print('does not resolve', e, flush=True); ps(f"Set-DnsClientServerAddress -InterfaceAlias '{nic}' -ResetServerAddresses"); sys.exit(1)
pref = os.path.join(os.environ['APPDATA'], 'io.github.optimismbliss', 'TorBox STRM', 'shared_preferences.json'); os.makedirs(os.path.dirname(pref), exist_ok=True); json.dump({'flutter.server_url': f'http://{NAME}:18321/'}, open(pref, 'w'))
u = ctypes.WinDLL('user32')


def close(p):
    @ctypes.WINFUNCTYPE(w.BOOL, w.HWND, w.LPARAM)
    def each(h, _):
        o = w.DWORD(); u.GetWindowThreadProcessId(h, ctypes.byref(o)); c = ctypes.create_unicode_buffer(64); u.GetClassNameW(h, c, 64)
        if o.value == p.pid and c.value.startswith('FLUTTER'): u.PostMessageW(h, 0x10, 0, 0)
        return True
    u.EnumWindows(each, 0)
    try: p.wait(15)
    except subprocess.TimeoutExpired: p.kill()


def start(env, tell=False):
    asked.clear(); hits.clear(); p = subprocess.Popen([exe], cwd=os.path.dirname(exe), creationflags=8, env={**os.environ, **env}); t = psutil.Process(p.pid).create_time(); end = time.time() + 30
    while time.time() < end and not any(q.startswith('/probe') for _, q in hits): time.sleep(.01)
    time.sleep(3); close(p); time.sleep(3); ms = lambda x: round((x - t) * 1000); first = next((ms(a) for a, q in hits if q == '/'), None); seen = next((ms(a) for a, q in hits if q.startswith('/probe')), None)
    if tell: print('  ', env, 'hỏi trang', first, 'vẽ', seen, '| tên:', [(ms(a), n, {1: 'A', 28: 'AAAA', 65: 'HTTPS'}.get(k, k), port) for a, n, k, port in asked if n == NAME or n.startswith('wpad')][:14], flush=True)
    return first, seen


try:
    for _ in range(2): start({})
    for state in ('answer', 'near', 'silent'):
        wpad[0] = 'silent' if state == 'silent' else 'answer'; near[0] = state == 'near'; r = {'': [], '1': []}
        for i in range(runs if state != 'silent' else 3):
            for v in (('', '1') if i % 2 else ('1', '')): r[v].append(start({'TBS_DNS': v} if v else {}, i < 3))
        for v, x in r.items(): print(f'KQ {state} tra tên trước={"có" if v else "không"}:', 'hỏi trang', statistics.median(a for a, _ in x if a), [a for a, _ in x], 'vẽ', statistics.median(b for _, b in x if b), flush=True)
finally:
    ps(f"Set-DnsClientServerAddress -InterfaceAlias '{nic}' -ResetServerAddresses")
log = os.path.join(os.environ['LOCALAPPDATA'], 'TorBoxSTRM', 'torbox-strm.log'); print('\n'.join([l for l in open(log, encoding='utf8') if 'start-up' in l][-6:]))
