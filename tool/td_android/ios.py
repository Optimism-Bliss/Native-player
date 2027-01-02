#!/usr/bin/env python3
"""Đo khởi động trên máy giả lập iPhone: ios.py <số lượt> <tên=đường dẫn .app…>. Bản debug (máy giả lập không chạy được bản release): chỉ so hai bản với nhau."""
import json, os, plistlib, statistics as st, subprocess, sys, time, urllib.request, psutil
N = int(sys.argv[1]); apps = dict(a.split('=') for a in sys.argv[2:]); os.makedirs('out', exist_ok=True)
run = lambda *a, **k: subprocess.run(a, capture_output=True, text=True, **k).stdout.strip()
local = lambda p: urllib.request.urlopen('http://127.0.0.1:8787' + p, timeout=10).read()
d = json.loads(run('xcrun', 'simctl', 'list', 'devices', 'available', '-j'))['devices']
U = [x['udid'] for k in sorted(d) if 'iOS' in k for x in d[k] if 'iPhone' in x['name']][-1]
print('máy', [x['name'] + ' ' + k.split('.')[-1] for k in d for x in d[k] if x['udid'] == U])
subprocess.run(['xcrun', 'simctl', 'boot', U]); subprocess.run(['xcrun', 'simctl', 'bootstatus', U, '-b'], stdout=subprocess.DEVNULL)
subprocess.run(['xcrun', 'simctl', 'keychain', U, 'add-root-cert', 'ca/ca.pem'])
ids = {}
for v, a in apps.items():
    ids[v] = plistlib.load(open(a + '/Info.plist', 'rb'))['CFBundleIdentifier']
    subprocess.run(['xcrun', 'simctl', 'install', U, a]); c = run('xcrun', 'simctl', 'get_app_container', U, ids[v], 'data')
    os.makedirs(c + '/Library/Preferences', exist_ok=True); ids[v + ':c'] = c
def prefs(v, port):
    d = f'{ids[v + ":c"]}/Library/Preferences/{ids[v]}'
    subprocess.run(['xcrun', 'simctl', 'spawn', U, 'defaults', 'write', d, 'flutter.server_url', '-string', f'https://127.0.0.1:{port}/'])
    subprocess.run(['xcrun', 'simctl', 'spawn', U, 'defaults', 'write', d, 'flutter.update_last_check', '-int', str(int(time.time() * 1000) + 86400000)])
time.sleep(15); rows = []
def one(v, rid):
    local('/td/run?' + rid); out = run('xcrun', 'simctl', 'launch', U, ids[v]); pid = int(out.split(':')[-1]); t0 = psutil.Process(pid).create_time() * 1000
    end = time.time() + 20; m = None
    while time.time() < end and not m:
        g = json.loads(local('/td/get?' + rid)); m = g['marks']; time.sleep(0.2)
    m = m or {}; r = {k: round(m[k] - t0) for k in ('t0', 'html', 'core', 'stats', 'home', 'bridge', 'homenew', 'imgs', 'first-contentful-paint') if k in m}
    r.update(v=v, rid=rid, ok=bool(m), err=m.get('err') or m.get('caperr') or ('khong cau noi' if m.get('nobridge') else None), reqs=[q[1:] for q in g['reqs']], appjs=m.get('app'), caps=m.get('caps'), ua=m.get('ua'))
    return r
for srv, port in (('cu', 8443), ('moi', 8446)):
    rows = []
    for v in apps: prefs(v, port)
    for v in apps:
        for i in range(3): x = one(v, f'moi-{srv}-{v}-{i}'); print('mồi', x); time.sleep(6); run('xcrun', 'simctl', 'io', U, 'screenshot', f'out/{v}-{port}-{i}.png'); run('xcrun', 'simctl', 'terminate', U, ids[v]); time.sleep(1)
    for i in range(N):
        for v in (list(apps) if i % 2 else list(apps)[::-1]):
            x = one(v, f'lanh-{srv}-{v}-{i}'); rows.append(x); print(i, {k: x.get(k) for k in ('v', 't0', 'html', 'home', 'bridge', 'homenew', 'ok', 'err')}, flush=True)
            time.sleep(1); run('xcrun', 'simctl', 'terminate', U, ids[v]); time.sleep(2)
    t = [f'| máy chủ {srv} (ms từ lúc có tiến trình) | ' + ' | '.join(apps) + ' |', '|---|' + '---|' * len(apps)]
    for k in ('t0', 'html', 'core', 'stats', 'first-contentful-paint', 'home', 'bridge', 'homenew', 'imgs'):
        c = []
        for v in apps:
            a = sorted(r[k] for r in rows if r['v'] == v and k in r); c.append(f'{st.median(a):.0f} ({a[len(a)//4]}–{a[len(a)*3//4]}; {len(a)})' if a else '-')
        t.append(f'| {k} | ' + ' | '.join(c) + ' |')
    print('\n'.join(t)); open('out/ket-qua.md', 'a').write('\n'.join(t) + '\n')
    for v in apps: r = [x for x in rows if x['v'] == v][-1]; print(v, r['reqs'], r['appjs'], r['caps'], r['ua'])
for v in apps:
    c = run('xcrun', 'simctl', 'get_app_container', U, ids[v], 'data'); p = c + '/Documents/torbox-strm.log'
    if os.path.exists(p): s = open(p).read(); open(f'out/nhat-ky-{v}.txt', 'w').write(s); print(v, s[-1500:])
