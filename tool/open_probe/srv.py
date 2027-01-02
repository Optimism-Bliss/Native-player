#!/usr/bin/env python3
"""Máy chủ giả + CDN giả cho phép đo mở phim.
origin ORIGIN_IP:8443 (http: 8081)  /s/<tệp>            -> (chậm DELAY_S giây) 302 tới CDN
CDN    CDN_IP:8444    (http: 8082)  /cdn/<tệp>?sig=...  -> tệp, có Range, giữ kết nối
Mỗi yêu cầu ghi một dòng JSON vào LOG."""
import json, os, socket, ssl, sys, threading, time
ROOT = os.environ.get('ROOT', '/home/ubuntu/review/td-phim-data')
LOG = open(os.environ.get('LOG', '/dev/null'), 'a', buffering=1)
DELAY = float(os.environ.get('DELAY_S', '0'))
TLS = os.environ.get('TLS', '1.3')
REDIR_CC = os.environ.get('REDIR_CC', '')     # Cache-Control của câu trả lời 302
TTL = float(os.environ.get('LINK_TTL', '0'))  # > 0: link CDN hết hạn sau ngần ấy giây (403)
D = os.path.dirname(os.path.abspath(__file__))
OIP = os.environ.get('ORIGIN_IP', '127.0.0.2'); CIP = os.environ.get('CDN_IP', '127.0.0.3'); SEEN = os.environ.get('SEEN_AS', CIP)
lock = threading.Lock(); conns = [0]

def ctx():
    c = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    c.load_cert_chain(f'{D}/cert.pem', f'{D}/key.pem')
    if TLS == '1.2': c.maximum_version = ssl.TLSVersion.TLSv1_2
    return c

# Windows không có netem: giả thời gian đi về ngay trong máy chủ (bắt tay TCP, TLS, mỗi yêu cầu = một lượt)
RTT = {'origin': float(os.environ.get('FAKE_RTT_O', '0')) / 1000, 'cdn': float(os.environ.get('FAKE_RTT_C', '0')) / 1000}
BPS = float(os.environ.get('FAKE_MBIT', '0')) * 125000

TTFB = [0.0]

def log(**k):
    k['t'] = time.time()
    with lock: LOG.write(json.dumps(k) + '\n')

def serve(sock, role, c, raw_ok):
    sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
    with lock: conns[0] += 1; cid = conns[0]
    t0 = time.time()
    try:
        if RTT[role]: time.sleep(RTT[role])
        s = sock if raw_ok else c.wrap_socket(sock, server_side=True)
        if RTT[role] and not raw_ok: time.sleep(RTT[role])
    except Exception as e:
        log(role=role, conn=cid, err=f'tls {type(e).__name__}'); return
    log(role=role, conn=cid, ev='conn', hs=round((time.time()-t0)*1000))
    f = s.makefile('rb', 65536); n = 0
    try:
        while True:
            line = f.readline()
            if not line: break
            m, path, ver = line.decode().split()[:3]; h = {}
            while True:
                l = f.readline().strip()
                if not l: break
                k, v = l.decode('latin1').split(':', 1); h[k.strip().lower()] = v.strip()
            n += 1; rng = h.get('range', ''); close = h.get('connection', '').lower() == 'close'
            log(role=role, conn=cid, n=n, m=m, path=path.split('?')[0], range=rng, close=close, ua=h.get('user-agent', '')[:24])
            p = path.split('?')[0]; q = path.split('?')[1] if '?' in path else ''
            if RTT[role]: time.sleep(RTT[role])
            if p == '/ctl':  # /ctl?ttfb=0.08: CDN nghĩ ngần ấy giây trước mỗi câu trả lời
                TTFB[0] = float(q.split('ttfb=')[1]); s.sendall(b'HTTP/1.1 204 No Content\r\n\r\n'); continue
            if role == 'cdn' and TTFB[0]: time.sleep(TTFB[0])
            if role == 'origin':
                if p.startswith('/s/') or p.startswith('/x/'):
                    if DELAY: time.sleep(DELAY)
                    loc = (f'http://{SEEN}:8082' if raw_ok else f'https://{SEEN}:8444') + f'/cdn/{p[3:]}?sig={int(time.time())}'
                    cc = f'Cache-Control: {REDIR_CC}\r\n' if REDIR_CC else ''
                    s.sendall(f'HTTP/1.1 302 Found\r\nLocation: {loc}\r\n{cc}Content-Length: 0\r\n{"Connection: close" + chr(13) + chr(10) if close else ""}\r\n'.encode())
                else:
                    s.sendall(b'HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n')
                if close: break
                continue
            sig = int((q.split('sig=') + ['0'])[1] or 0)
            fp = os.path.join(ROOT, os.path.basename(p))
            if TTL and time.time() - sig > TTL:
                s.sendall(b'HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\n\r\n'); log(role=role, conn=cid, n=n, ev='403'); continue
            if not os.path.isfile(fp):
                s.sendall(b'HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n'); continue
            size = os.path.getsize(fp); a, b = 0, size - 1; code = '200 OK'; extra = ''
            if rng.startswith('bytes='):
                x, y = rng[6:].split('-'); a = int(x) if x else size - int(y); b = int(y) if (x and y) else size - 1
                b = min(b, size - 1)
                if a >= size: s.sendall(f'HTTP/1.1 416 Range Not Satisfiable\r\nContent-Range: bytes */{size}\r\nContent-Length: 0\r\n\r\n'.encode()); continue
                code = '206 Partial Content'; extra = f'Content-Range: bytes {a}-{b}/{size}\r\n'
            s.sendall(f'HTTP/1.1 {code}\r\nContent-Type: video/x-matroska\r\nAccept-Ranges: bytes\r\n{extra}Content-Length: {b-a+1}\r\n{"Connection: close" + chr(13) + chr(10) if close else "Connection: keep-alive" + chr(13) + chr(10)}\r\n'.encode())
            if m == 'HEAD': continue
            sent = 0
            with open(fp, 'rb') as g:
                g.seek(a); left = b - a + 1
                while left:
                    d = g.read(min(65536, left))
                    if not d: break
                    s.sendall(d); left -= len(d); sent += len(d)
                    if BPS: time.sleep(len(d) / BPS)
            log(role=role, conn=cid, n=n, ev='sent', bytes=sent)
            if close: break
    except (OSError, ssl.SSLError, ValueError) as e:
        log(role=role, conn=cid, n=n, ev='drop', err=type(e).__name__)
    finally:
        try: s.close()
        except OSError: pass

def listen(ip, port, role, plain=False):
    c = ctx(); l = socket.socket(); l.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    l.bind((ip, port)); l.listen(128)
    while True:
        a, _ = l.accept(); threading.Thread(target=serve, args=(a, role, c, plain), daemon=True).start()

for ip, port, role, plain in ((OIP, 8443, 'origin', False), (CIP, 8444, 'cdn', False), (OIP, 8081, 'origin', True), (CIP, 8082, 'cdn', True)):
    threading.Thread(target=listen, args=(ip, port, role, plain), daemon=True).start()
print('ready', flush=True)
threading.Event().wait()
