#!/usr/bin/env python3
"""Ghi lời của bộ thử: host.py <thư mục ra>"""
import http.server, os, sys, time, urllib.parse
sys.stdout.reconfigure(encoding='utf-8', errors='replace')
out = sys.argv[1]; os.makedirs(out, exist_ok=True); T = time.time()
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_GET(self):
        m = urllib.parse.parse_qs(urllib.parse.urlparse(self.path).query).get('m', [''])[0]
        line = f'{time.time() - T:8.2f} {m}'; print(line, flush=True)
        with open(f'{out}/probe.txt', 'a', encoding='utf-8') as f: f.write(line + '\n')
        if m == 'DONE': open(f'{out}/done', 'w').close()
        self.send_response(200); self.send_header('Content-Length', '0'); self.end_headers()
    def do_POST(self):
        n = urllib.parse.parse_qs(urllib.parse.urlparse(self.path).query)['name'][0]
        open(os.path.join(out, os.path.basename(n)), 'wb').write(self.rfile.read(int(self.headers.get('content-length') or 0)) if self.headers.get('content-length') else b''.join(self.chunks()))
        self.send_response(200); self.send_header('Content-Length', '0'); self.end_headers()
    def chunks(self):
        while True:
            n = int(self.rfile.readline().strip() or b'0', 16)
            if not n: self.rfile.readline(); return
            yield self.rfile.read(n); self.rfile.readline()
http.server.ThreadingHTTPServer(('127.0.0.1', 8765), H).serve_forever()
