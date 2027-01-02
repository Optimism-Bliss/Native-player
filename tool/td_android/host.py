#!/usr/bin/env python3
"""Máy chủ giả để đo khởi động app trên máy giả lập: trang có khung, kích thước và thứ tự gọi giống trang thật
(HTML ~150 KB no-cache + ETag, core.js ~330 KB giữ vĩnh viễn, ba API gọi ngay trong <head>), nội dung tự sinh.
nginx đứng trước lo TLS + HTTP/2, netem lo độ trễ mạng. Trang gửi các mốc thời gian về /td/mark."""
import json, random, struct, sys, threading, time, zlib, hashlib, gzip
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

OUT = sys.argv[1] if len(sys.argv) > 1 else 'out'
STATE = {'run': '', 'marks': {}, 'reqs': [], 'apponly': True, 'rev': 0}
LOCK = threading.Lock()
R = random.Random(7)

def png(seed, w=150, h=225):
    r = random.Random(seed); a, b = r.randrange(40, 200), r.randrange(40, 200)
    rows = b''.join(b'\0' + bytes((((x * a) // w + r.randrange(0, 2)) & 255 if c == 0 else ((y * b) // h + (x & 7)) & 255 if c == 1 else (x + y + seed * 20) & 255)
                                  for x in range(w) for c in range(3)) for y in range(h))
    ch = lambda t, d: struct.pack('>I', len(d)) + t + d + struct.pack('>I', zlib.crc32(t + d))
    return b'\x89PNG\r\n\x1a\n' + ch(b'IHDR', struct.pack('>IIBBBBB', w, h, 8, 2, 0, 0, 0)) + ch(b'IDAT', zlib.compress(rows, 6)) + ch(b'IEND', b'')

IMGS = [png(i) for i in range(12)]
WORDS = 'phim series tập mùa kho danh sách xem tiếp hành động hài kịch tình cảm viễn tưởng hoạt hình tài liệu gia đình'.split()
title = lambda r: ' '.join(r.choice(WORDS) for _ in range(r.randrange(2, 5))).capitalize()

def home(rev=0):
    r = random.Random(3)
    item = lambda i: {'group': f'g{i}', 'title': title(r), 'original_title': title(r), 'year': 1990 + i % 36, 'media_type': 'movie', 'rating': round(r.random() * 9, 1),
                      'poster': f'/img/{i % 12}.png', 'titles': {'vi': title(r), 'en': title(r), 'romaji': title(r)}, 'genres': [r.choice(WORDS) for _ in range(4)], 'overview': ' '.join(r.choice(WORDS) for _ in range(18))}
    return {'rev': rev, 'hero': [item(i) for i in range(6)], 'rows': [{'id': f'r{k}', 'title': title(r), 'items': [item(k * 24 + i) for i in range(24)]} for k in range(9)]}

def core_js():
    r = random.Random(11); out = []
    for i in range(1150):
        v = [r.choice('abcdefghijk') + str(r.randrange(99)) for _ in range(4)]
        out.append(f"function f{i}({v[0]},{v[1]}){{const o={{}};if(!{v[0]}||{v[0]}.length<{r.randrange(3)})return {v[1]}||'{title(r)}';for(let q=0;q<{r.randrange(2,9)};q++){{o['k'+q]=String({v[0]}).slice(q,q+{r.randrange(2,7)}).toUpperCase()+q*{r.randrange(9)};}}"
                   f"return Object.entries(o).map(([k,x])=>k+':'+x).join('{r.choice('|,;-')}')+`<div class=\"c{i%90}\" data-x=\"${{{v[0]}}}\">${{{v[1]}}}</div>`}}")
    out.append('let SUM=0;for(let i=0;i<260;i++){const F=window["f"+i];if(typeof F==="function")SUM+=F("torbox"+i,"x").length}')
    return '\n'.join(out) + CORE

CORE = r'''
mk('core');window.__ask();
const $=s=>document.querySelector(s),LS={get(k,d){try{return localStorage.getItem(k)??d}catch{return d}},set(k,v){try{localStorage.setItem(k,v)}catch{}}};
const esc=s=>String(s).replace(/[&<>"]/g,c=>'&#'+c.charCodeAt(0)+';');
async function api(p){const b=window.__boot[p];delete window.__boot[p];const r=await(b||fetch(p));if(r.status===401){location.href='/login';throw 1}return r.json()}
const card=it=>`<div class="card" data-g="${esc(it.group)}"><div class="ph"><img src="${esc(it.poster)}" alt="" decoding="async"></div><div class="ct">${esc(it.titles.vi)}</div><div class="cy">${it.year} · ${it.rating}</div></div>`;
const row=r=>`<div class="rowh"><h2>${esc(r.title)}</h2></div><div class="scroller">${r.items.map(card).join('')}</div>`;
function render(d,from){$('#hero').innerHTML=`<div class="hero"><h1>${esc(d.hero[0].titles.vi)}</h1><p>${esc(d.hero[0].overview)}</p><button class="btn" id="menu">MENU</button></div>`;
  const rows=$('#rows');rows.innerHTML='';const put=i=>{const s=document.createElement('section');s.className='rowsec';s.innerHTML=row(d.rows[i]);rows.append(s)};
  if(window.__NEWSRV){window.__d=d;const h=$('#hero').innerHTML,r=d.rows.slice(0,3).map(x=>'<section class="rowsec">'+row(x)+'</section>').join('');setTimeout(()=>LS.set('hinh',JSON.stringify({h,r})),300)}
  let i=0;for(;i<3;i++)put(i);const more=()=>{if(i<d.rows.length){put(i++);(window.requestIdleCallback||(f=>setTimeout(f,16)))(more)}};more();
  $('#menu').onclick=()=>{mk('tap');window.webviewAll&&window.webviewAll.callHandler('torboxStrm',{type:'menu',v:1})};
  after(()=>{M.from=M.from||from;mk('home')});
  Promise.all([...rows.querySelectorAll('img')].slice(0,8).map(x=>x.complete?0:new Promise(r=>{x.onload=x.onerror=r}))).then(()=>after(()=>mk('imgs')))}
(async()=>{const st=await api('/api/stats');mk('stats');api('/api/userkv?prefix=priv').catch(()=>{});
  const want=api('/api/home');const k='home:'+st.me.uid;
  const fresh=await Promise.race([want.catch(()=>null),new Promise(r=>setTimeout(r,30,null))]);let shown='';
  if(!fresh){const c=JSON.parse(LS.get(k,'null'));if(c){render(c,'nho');shown=JSON.stringify(c)}}
  (async()=>{M.inapp=!!window.TorBoxStrmApp;if(!window.webviewAll||!window.webviewAll.callHandler){M.nobridge=1;return}
    try{const r=await window.webviewAll.callHandler('torboxStrm',{type:'caps',v:1});M.caps=JSON.stringify(r);mk('bridge')}catch(e){M.caperr=String(e)}})();
  const d=fresh||await want,js=JSON.stringify(d);mk('api');if(js!==shown){LS.set(k,js);render(d,'mang')}after(()=>mk('homenew'));
})().catch(e=>{M.err=String(e&&e.stack||e);send()});
window.TorBoxStrmBridge={event(e){M.event=JSON.stringify(e).slice(0,200)}};
'''

HEAD = r'''<!DOCTYPE html><html lang="vi"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover"><meta name="color-scheme" content="dark"><title>TD</title>
<script>const M={t0:performance.timeOrigin},done=()=>{if(M.homenew&&M.bridge&&M.imgs)setTimeout(send,400)},mk=n=>{if(!(n in M)){M[n]=performance.timeOrigin+performance.now();done()}};let sent=0;mk('html');
const after=f=>requestAnimationFrame(()=>requestAnimationFrame(f));
function send(){if(sent++)return;const n=performance.getEntriesByType('navigation')[0];if(n)M.navt=Object.fromEntries(['type','redirectCount','fetchStart','domainLookupStart','connectStart','secureConnectionStart','connectEnd','requestStart','responseStart','responseEnd','domContentLoadedEventEnd','loadEventEnd','transferSize','nextHopProtocol'].map(k=>[k,n[k]]));
 for(const p of performance.getEntriesByType('paint'))M[p.name]=performance.timeOrigin+p.startTime;
 M.res=performance.getEntriesByType('resource').filter(r=>!/img/.test(r.name)).map(r=>[r.name.replace(/^https?:\/\/[^/]+/,''),Math.round(r.startTime),Math.round(r.responseStart),Math.round(r.responseEnd),r.transferSize]);
 M.ua=navigator.userAgent;M.size=innerWidth+'x'+innerHeight+'@'+devicePixelRatio;M.app=window.TorBoxStrmApp||null;
 fetch('/td/mark',{method:'POST',body:JSON.stringify(M)}).catch(()=>{})}
setTimeout(send,12000);
window.__ask=function(){window.__ask=()=>{};const b=window.__boot={};['/api/stats','/api/userkv?prefix=priv','/api/home'].forEach(p=>{(b[p]=fetch(p)).catch(()=>{})});if(window.__NEWSRV){const n=performance.getEntriesByType('navigation')[0];if(!(n&&n.transferSize>0))fetch(window.__E,{cache:'no-cache'}).catch(()=>{})}};</script>
<script>__NEW__</script>
<script defer src="/ui/core.js?v=__V__"></script>
<style>:root{--bg:#0a0a0c}html,body{margin:0;background:#0a0a0c;color:#eee;font:15px/1.4 sans-serif}.nav{height:54px;background:#15151a;display:flex;align-items:center;padding:0 14px;position:sticky;top:0}
.hero{height:260px;padding:20px;background:linear-gradient(#2a2140,#0a0a0c)}.btn{background:#fff;color:#000;border:0;border-radius:8px;padding:12px 26px;font-size:16px}.rowh h2{font-size:17px;margin:14px}.scroller{display:flex;gap:10px;overflow-x:auto;padding:0 14px}
.card{flex:0 0 118px}.ph{height:177px;background:#222;border-radius:8px;overflow:hidden}.ph img{width:100%;height:100%;object-fit:cover}.ct{font-size:13px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}.cy{font-size:12px;color:#999}
__CSS__</style></head><body><header class="nav" id="nav"><b id="logo">TorBox</b></header><main id="main"><div id="hero"></div><div id="rows"></div><script>if(window.__shot){const s=window.__shot;document.getElementById('hero').innerHTML=s.h;document.getElementById('rows').innerHTML=s.r;M.from='hinh';after(()=>{mk('home');window.__ask()})}</script></main>__PAD__</body></html>'''

def page(v):
    r = random.Random(5)
    css = '\n'.join(f'.c{i%90} .x{i},.c{i%90}:hover>.y{i}{{padding:{r.randrange(20)}px {r.randrange(20)}px;border-radius:{r.randrange(12)}px;color:rgba({r.randrange(255)},{r.randrange(255)},{r.randrange(255)},.{r.randrange(1,9)});display:flex;align-items:center}}' for i in range(620))
    pad = ''.join(f'<div id="d{i}" class="ovl c{i%90}" hidden role="dialog" aria-label="{title(r)}"><div class="box"><span>{title(r)}</span><button class="btn">{title(r)}</button></div></div>' for i in range(220))
    return HEAD.replace('__V__', v).replace('__CSS__', css).replace('__PAD__', pad)

JS = core_js().encode(); JSV = hashlib.sha256(JS).hexdigest()[:12]
NEWJS = "window.__NEWSRV=1;window.__E=location.pathname+location.search;if(location.pathname==='/app')history.replaceState(null,'',new URLSearchParams(location.search).get('next')||'/');try{if(location.pathname+location.search==='/')window.__shot=JSON.parse(localStorage.getItem('hinh')||'null')}catch(e){}if(!window.__shot)window.__ask();"
def html(new=False): h = page(JSV).replace('<title>TD', '<title>TD%d' % STATE['rev']).replace('__NEW__', NEWJS if new else 'window.__ask();').encode(); return h, hashlib.sha256(h).hexdigest()[:12]
GZ = {}
def gz(b): 
    k = hash(b); GZ[k] = GZ.get(k) or gzip.compress(b, 6); return GZ[k]
print('html', len(html()[0]), 'js', len(JS), 'home', len(json.dumps(home())), 'img', len(IMGS[0]), flush=True)

class H(BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'
    def log_message(self, *a): pass
    def out(self, code, body=b'', mime='text/plain', **h):
        enc = 'gzip' in (self.headers.get('accept-encoding') or '') and len(body) > 900 and 'image' not in mime
        if enc: body = gz(body)
        self.send_response(code); self.send_header('content-type', mime); self.send_header('content-length', str(len(body)))
        if enc: self.send_header('content-encoding', 'gzip')
        for k, v in h.items(): self.send_header(k.replace('_', '-'), v)
        self.end_headers()
        if self.command != 'HEAD': self.wfile.write(body)
    def note(self, code):
        if not self.path.startswith('/td/'):
            with LOCK: STATE['reqs'].append([round(time.time() * 1000), self.command + ('' if 'Chrome' in (self.headers.get('user-agent') or '') and ',' in (self.headers.get('accept') or '*/*,') or self.headers.get('sec-fetch-mode') else '*'), self.path, code])
    def do_GET(self):
        p, _, q = self.path.partition('?'); ck = self.headers.get('cookie') or ''; new = bool(self.headers.get('x-td-new'))
        js = lambda o, t=0: (time.sleep(t / 1000), self.note(200), self.out(200, json.dumps(o, ensure_ascii=False).encode(), 'application/json', cache_control='no-store'))
        if p == '/td/get':
            with LOCK: return self.out(200, json.dumps({'marks': STATE['marks'].get(q), 'reqs': STATE['reqs']}).encode(), 'application/json')
        if p == '/td/run':
            with LOCK: STATE.update(run=q, reqs=[])
            return self.out(200, b'ok')
        if p == '/td/reqs':
            with LOCK: return self.out(200, json.dumps(STATE['reqs']).encode(), 'application/json')
        if p == '/td/login': STATE['login'] = q != 'out'; return self.out(200, b'ok')
        if p == '/td/rev': STATE['rev'] += 1; return self.out(200, b'ok')
        if p == '/app':
            from urllib.parse import parse_qs
            self.note(200 if new else 302); nx = parse_qs(q).get('next', ['/'])[0]
            ck1 = 'tbs_app=1; Path=/; HttpOnly; SameSite=Lax; Max-Age=315360000' + ('' if self.headers.get('x-td-http') else '; Secure')
            if new and nx.split('?')[0] == '/' and STATE.get('login', True):
                h, tag = html(True); return self.out(200, h, 'text/html; charset=utf-8', etag=f'W/"{tag}"', cache_control='private, max-age=2592000' if nx == '/' else 'no-cache', vary='accept-encoding', set_cookie=ck1)
            return self.out(302, b'', location=nx, set_cookie=ck1)
        if STATE['apponly'] and 'tbs_app=1' not in ck and p != '/health': self.note(404); return self.out(404, b'Not Found')
        if not STATE.get('login', True):
            if p.startswith('/api/'): self.note(401); return self.out(401, b'{}', 'application/json')
            if p == '/login': self.note(200); return self.out(200, b'<!DOCTYPE html><html><head><meta name=viewport content="width=device-width"></head><body style="background:#123;color:#fff"><h1>DANG NHAP</h1></body></html>', 'text/html; charset=utf-8', cache_control='no-store')
            if p == '/': self.note(302); return self.out(302, b'', location='/login?next=/')
        if p == '/':
            h, tag = html(new); tag = f'W/"{tag}"'; keep = 'private, max-age=2592000' if new and not q else 'no-cache'
            if self.headers.get('if-none-match') == tag: self.note(304); self.send_response(304); self.send_header('etag', tag); self.send_header('cache-control', keep); self.end_headers(); return
            self.note(200); return self.out(200, h, 'text/html; charset=utf-8', etag=tag, cache_control=keep, vary='accept-encoding')
        if p == '/ui/core.js': self.note(200); return self.out(200, JS, 'text/javascript; charset=utf-8', cache_control='public, max-age=31536000, immutable')
        if p.startswith('/img/'): self.note(200); return self.out(200, IMGS[int(p[5:].split('.')[0])], 'image/png', cache_control='public, max-age=31536000, immutable')
        if p == '/api/stats': return js({'me': {'uid': 1, 'name': 'Thu', 'admin': True, 'perms': {}}, 'total': 1234, 'types': [{'id': i, 'n': i * 7} for i in range(60)]}, 12)
        if p == '/api/userkv': return js({}, 6)
        if p == '/api/home': return js(home(), 40)
        if p == '/health': return self.out(200, b'ok')
        self.note(404); self.out(404, b'?')
    def do_POST(self):
        b = self.rfile.read(int(self.headers.get('content-length') or 0))
        if self.path == '/td/mark':
            with LOCK: STATE['marks'][STATE['run']] = json.loads(b)
            return self.out(200, b'ok')
        self.note(200); self.out(200, b'{}', 'application/json')

ThreadingHTTPServer(('127.0.0.1', 8787), H).serve_forever()
