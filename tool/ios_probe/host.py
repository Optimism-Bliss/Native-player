#!/usr/bin/env python3
"""Host side of the player probe: serves the clips, keeps the log, takes screenshots, sends keys (adb)."""
import http.server, os, subprocess, sys, threading, time, urllib.parse

root, out, kind = sys.argv[1], sys.argv[2], sys.argv[3]  # kind: android | x11 | ios
os.makedirs(out, exist_ok=True)
PKG = 'io.github.optimismbliss.torboxstrm'
IOS_ID = os.environ.get('IOS_ID', '')

def shot(path):
    if kind == 'android':
        with open(path, 'wb') as f:
            subprocess.run(['adb', 'exec-out', 'screencap', '-p'], stdout=f)
    elif kind == 'ios':
        subprocess.run(['xcrun', 'simctl', 'io', 'booted', 'screenshot', path], stderr=subprocess.DEVNULL)
    else:
        subprocess.run(['import', '-window', 'root', path])

def cmd(x):
    if kind == 'android':
        a = {'home': ['input', 'keyevent', 'HOME'],
             'front': ['am', 'start', '-n', PKG + '/io.github.optimismbliss.torbox_strm_player.MainActivity']}[x]
        subprocess.run(['adb', 'shell'] + a, stdout=subprocess.DEVNULL)
    elif kind == 'ios':
        subprocess.run(['xcrun', 'simctl', 'launch', 'booted', {'home': 'com.apple.Preferences', 'front': IOS_ID}[x]], stdout=subprocess.DEVNULL)
    else:
        w, h = x.split('x')
        wid = subprocess.run(['xdotool', 'search', '--name', 'TorBox STRM'], capture_output=True, text=True).stdout.split()[-1]
        subprocess.run(['xdotool', 'windowsize', wid, w, h])

# leaves the app (it may be suspended meanwhile), looks at the screen twice, comes back
trips = set()

def trip(name):
    cmd('home')  # returns once the other app is up; simulators in CI need many seconds for that
    for i, pause in enumerate((6, 3)):
        time.sleep(pause)
        shot(os.path.join(out, f'{name}_{i + 1}.png'))
    cmd('front')
    time.sleep(0.6)
    shot(os.path.join(out, f'{name}_back1.png'))
    time.sleep(2.5)
    shot(os.path.join(out, f'{name}_back2.png'))
    trips.add(name)

class H(http.server.SimpleHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'

    def __init__(self, *a, **k):
        super().__init__(*a, directory=root, **k)

    def log_message(self, *a):
        pass

    def ok(self):
        self.send_response(200)
        self.send_header('Content-Length', '0')
        self.end_headers()

    def do_POST(self):
        data = self.rfile.read(int(self.headers['Content-Length']))
        with open(os.path.join(out, os.path.basename(self.path)), 'wb') as f:
            f.write(data)
        self.ok()

    def do_GET(self):
        u = urllib.parse.urlparse(self.path)
        q = urllib.parse.parse_qs(u.query)
        if u.path == '/log':
            print(q['m'][0], flush=True)
            with open(os.path.join(out, 'probe.log'), 'a') as f:
                f.write(q['m'][0] + '\n')
        elif u.path == '/shot':
            shot(os.path.join(out, ''.join(c for c in q['name'][0] if c.isalnum() or c in '-_') + '.png'))
        elif u.path == '/cmd':
            cmd(q['x'][0])
        elif u.path == '/trip':
            threading.Thread(target=trip, args=(q['name'][0],), daemon=True).start()
        elif u.path == '/tripdone':
            if q['name'][0] not in trips:
                return self.send_error(404)
        elif u.path == '/done':
            open(os.path.join(out, 'done'), 'w').close()
        else:
            return self.range()
        self.ok()

    # the player needs byte ranges
    def range(self):
        path = self.translate_path(self.path)
        if not os.path.isfile(path):
            return self.send_error(404)
        size = os.path.getsize(path)
        r = self.headers.get('Range')
        a, b = 0, size - 1
        if r:
            s, _, e = r.split('=')[1].partition('-')
            a, b = int(s), min(int(e), b) if e else b
        self.send_response(206 if r else 200)
        self.send_header('Content-Type', 'video/x-matroska')
        self.send_header('Accept-Ranges', 'bytes')
        self.send_header('Content-Length', str(b - a + 1))
        if r:
            self.send_header('Content-Range', f'bytes {a}-{b}/{size}')
        self.end_headers()
        with open(path, 'rb') as f:
            f.seek(a)
            try:
                self.wfile.write(f.read(b - a + 1))
            except OSError:
                pass

http.server.ThreadingHTTPServer(('127.0.0.1', 8765), H).serve_forever()
