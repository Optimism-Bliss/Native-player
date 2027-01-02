import http.server, json, os, sys, time, urllib.parse
out = sys.argv[1]; os.makedirs(out, exist_ok=True)
def rd(n, d): 
    try: return open(os.path.join(out, n), encoding='utf-8').read()
    except OSError: return d
def note(m):
    with open(os.path.join(out, 'host.log'), 'a', encoding='utf-8') as f: f.write(time.strftime('%H:%M:%S ') + m + '\n')
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_GET(self):
        u = urllib.parse.urlparse(self.path); q = urllib.parse.parse_qs(u.query); st, body = 200, 'ok'
        if u.path == '/note': note(q['m'][0])
        elif u.path == '/mode': body = rd('mode', 'on')
        elif u.path == '/api/watch/news':
            st = int(rd('status', '200')); note(f"HỎI since={q['since'][0]} token={self.headers.get('X-Watch-Token')} -> {st}")
            body = json.dumps({'now': int(time.time()), 'items': json.loads(rd('items', '[]'))}, ensure_ascii=False)
        b = body.encode(); self.send_response(st); self.send_header('Content-Length', str(len(b))); self.end_headers(); self.wfile.write(b)
http.server.ThreadingHTTPServer(('127.0.0.1', 8766), H).serve_forever()
