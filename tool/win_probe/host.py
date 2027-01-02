#!/usr/bin/env python3
"""Host side of the player probe: serves the clips, keeps the log, takes screenshots, sends keys (adb)."""
import http.server, os, re, subprocess, sys, threading, time, urllib.parse

root, out, kind = sys.argv[1], sys.argv[2], sys.argv[3]  # kind: android | x11 | ios
os.makedirs(out, exist_ok=True)
PKG = 'io.github.optimismbliss.torboxstrm'
IOS_ID = os.environ.get('IOS_ID', '')

def shot(path):
    if kind == 'android':
        with open(path, 'wb') as f:
            subprocess.run(['adb', 'exec-out', 'screencap', '-p'], stdout=f)
    elif kind == 'win':
        from PIL import ImageGrab
        ImageGrab.grab().save(path)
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

def note(m):
    line = time.strftime('%H:%M:%S', time.gmtime()) + '    host: ' + m
    print(line.encode('ascii', 'replace').decode(), flush=True)
    with open(os.path.join(out, 'probe.log'), 'a', encoding='utf-8') as f:
        f.write(line + '\n')

life = ''
page_cmd = ''
page_size = ''

# simulators in CI need many seconds to change apps: go by what the app reports, not by the clock
def until(test, seconds=45):
    end = time.time() + seconds
    while time.time() < end and not test():
        time.sleep(0.2)
    note(f'life={life}')

def trip(name):
    note('home'); cmd('home'); note('home done')
    until(lambda: life != 'resumed')
    for i, pause in enumerate((5, 3)):
        time.sleep(pause)
        shot(os.path.join(out, f'{name}_{i + 1}.png')); note(f'shot {name}_{i + 1}')
    note('front'); cmd('front'); note('front done')
    until(lambda: life == 'resumed')
    for i, pause in enumerate((1, 4)):
        time.sleep(pause)
        shot(os.path.join(out, f'{name}_back{i + 1}.png')); note(f'shot {name}_back{i + 1}')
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
            global life
            m = re.search(r'life=(\w+)', q['m'][0])
            life = m.group(1) if m else life
            print(q['m'][0].encode('ascii', 'replace').decode(), flush=True)
            with open(os.path.join(out, 'probe.log'), 'a', encoding='utf-8') as f:
                f.write(q['m'][0] + '\n')
        elif u.path in ('/', '/app'):
            body = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'page.html'), 'rb').read()
            self.send_response(200)
            self.send_header('Content-Type', 'text/html; charset=utf-8')
            self.send_header('Content-Length', str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        elif u.path in ('/size', '/pixel'):
            global page_size
            if 'set' in q:
                page_size = q['set'][0]
                return self.ok()
            if u.path == '/pixel':
                from PIL import ImageGrab
                body = ' '.join(map(str, ImageGrab.grab().convert('RGB').getpixel((int(q['x'][0]), int(q['y'][0]))))).encode()
            else:
                body = page_size.encode()
            self.send_response(200)
            self.send_header('Content-Type', 'text/plain')
            self.send_header('Content-Length', str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        elif u.path == '/page':
            global page_cmd
            if 'set' in q:
                page_cmd = q['set'][0]
                return self.ok()
            body, page_cmd = page_cmd.encode(), ''
            self.send_response(200)
            self.send_header('Content-Type', 'text/plain')
            self.send_header('Content-Length', str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        elif u.path.startswith('/s/'):
            name = u.path.split('/')[2].split('.')[0]
            self.path = '/media/' + {'wide': 'wide.mkv', 'scop': 'scope.mkv', 'smal': 'small.mkv', 'tenb': 'ten.mkv'}[name[:4]]
            return self.range()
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
