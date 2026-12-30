#!/usr/bin/env python3
"""Host side of the player probe: serves the clips, keeps the log, takes screenshots, sends keys (adb)."""
import http.server, os, subprocess, sys, time, urllib.parse

root, out, kind = sys.argv[1], sys.argv[2], sys.argv[3]  # kind: android | x11
os.makedirs(out, exist_ok=True)
PKG = 'io.github.optimismbliss.torboxstrm'

LOCK = {
    'lock': ['input keyevent SLEEP'],
    'peek': ['input keyevent WAKEUP'],
    'wake': ['input keyevent WAKEUP', 'wm dismiss-keyguard'],
    'play': ['cmd media_session dispatch play'],
    'pause': ['cmd media_session dispatch pause'],
    'next': ['cmd media_session dispatch next'],
    'trim': ['am send-trim-memory ' + PKG + ' BACKGROUND'],
    'shade': ['cmd statusbar expand-notifications'],
}

def shot(path):
    if kind == 'android':
        with open(path, 'wb') as f:
            subprocess.run(['adb', 'exec-out', 'screencap', '-p'], stdout=f)
    else:
        subprocess.run(['import', '-window', 'root', path])

def cmd(x):
    if kind == 'android' and x in ('call', 'hangup'):
        subprocess.run(['adb', 'emu', 'gsm', {'call': 'call', 'hangup': 'cancel'}[x], '5551234'])
    elif kind == 'android' and x.startswith('dump'):
        with open(os.path.join(out, x + '.txt'), 'w') as f:
            for c in ('dumpsys media_session', 'dumpsys activity services ' + PKG, 'dumpsys audio | grep -A12 "Audio Focus stack"'):
                f.write('=== ' + c + '\n')
                f.flush()
                subprocess.run(['adb', 'shell', c], stdout=f, stderr=f)
    elif kind == 'android' and x in LOCK:
        for a in LOCK[x]:
            r = subprocess.run(['adb', 'shell'] + a.split(), capture_output=True, text=True)
            if r.stderr: print(x, r.stderr.strip()[:200], flush=True)
            time.sleep(.6)
    elif kind == 'android' and x == 'noisy':
        r = subprocess.run(['adb', 'shell', 'am', 'broadcast', '-a', 'android.media.AUDIO_BECOMING_NOISY'], capture_output=True, text=True)
        print('noisy', r.stdout, r.stderr, flush=True)
    elif kind == 'android':
        if x == 'front': subprocess.run(['adb', 'shell', 'cmd', 'statusbar', 'collapse'])
        a = {'home': ['input', 'keyevent', 'HOME'],
             'front': ['am', 'start', '-n', PKG + '/io.github.optimismbliss.torbox_strm_player.MainActivity']}[x]
        subprocess.run(['adb', 'shell'] + a, stdout=subprocess.DEVNULL)
    else:
        w, h = x.split('x')
        wid = subprocess.run(['xdotool', 'search', '--name', 'TorBox STRM'], capture_output=True, text=True).stdout.split()[-1]
        subprocess.run(['xdotool', 'windowsize', wid, w, h])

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
