#!/usr/bin/env python3
"""Host side of the iOS probe: serves the clips, collects the app's log lines, takes simulator screenshots."""
import http.server, os, subprocess, sys, urllib.parse

root, out = sys.argv[1], sys.argv[2]
os.makedirs(out, exist_ok=True)

class H(http.server.SimpleHTTPRequestHandler):
    def __init__(self, *a, **k):
        super().__init__(*a, directory=root, **k)

    def log_message(self, *a):
        pass

    def do_GET(self):
        u = urllib.parse.urlparse(self.path)
        q = urllib.parse.parse_qs(u.query)
        if u.path == '/log':
            with open(os.path.join(out, 'probe.log'), 'a') as f:
                f.write(q.get('m', [''])[0] + '\n')
        elif u.path == '/shot':
            name = ''.join(c for c in q.get('name', ['x'])[0] if c.isalnum() or c in '-_')
            subprocess.run(['xcrun', 'simctl', 'io', 'booted', 'screenshot', os.path.join(out, name + '.png')],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        elif u.path == '/done':
            open(os.path.join(out, 'done'), 'w').close()
        else:
            return super().do_GET()
        self.send_response(200)
        self.send_header('Content-Length', '0')
        self.end_headers()

http.server.ThreadingHTTPServer(('127.0.0.1', 8765), H).serve_forever()
