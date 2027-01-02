#!/usr/bin/env python3
"""Đo khởi động app trên máy giả lập: các bản cài cạnh nhau, chạy xen kẽ. drive.py <số lượt lạnh> <số lượt ấm> <bản…>"""
import json, os, re, statistics as st, subprocess, sys, time, urllib.request
OUT = 'out'; os.makedirs(OUT, exist_ok=True)
ACT = 'io.github.optimismbliss.torbox_strm_player.MainActivity'
SERVER = os.environ.get('TD_SERVER', 'https://10.0.2.2:8443/')
ROLE = os.environ.get('TD_ROLE') or 'mobile'
pkg = lambda v: f'io.github.optimismbliss.td.{v}'

def sh(c, timeout=60):
    try: return subprocess.run(['adb', 'shell', c], capture_output=True, text=True, timeout=timeout, errors='replace').stdout
    except subprocess.TimeoutExpired: return ''
def local(p): return urllib.request.urlopen('http://127.0.0.1:8787' + p, timeout=10).read()

def prefs(v, role=ROLE, server=SERVER):
    d = f'/data/data/{pkg(v)}'; now = int(time.time() * 1000)
    x = f"""<?xml version='1.0' encoding='utf-8' standalone='yes' ?>
<map>
<string name="flutter.device_role">{role}</string>
<string name="flutter.server_url">{server}</string>
<long name="flutter.update_last_check" value="{now + 86400000}" />
</map>
"""
    open('/tmp/p.xml', 'w').write(x); subprocess.run(['adb', 'push', '/tmp/p.xml', '/data/local/tmp/p.xml'], capture_output=True)
    print(v, 'prefs', sh(f'mkdir -p {d}/shared_prefs && cp /data/local/tmp/p.xml {d}/shared_prefs/FlutterSharedPreferences.xml && chown -R $(stat -c %u:%g {d}) {d}/shared_prefs && chmod 660 {d}/shared_prefs/*.xml && restorecon -R {d}/shared_prefs; ls -la {d}/shared_prefs').strip().splitlines()[-1:])

NUM = r'(\d+\.\d+)'
def parse(log, v):
    p = pkg(v); r = {}
    def first(rx, name):
        m = re.search(rx, log, re.M)
        if m and name not in r: r[name] = float(m.group(1)) * 1000
    first(rf'^\s*{NUM}.*START u0 .*cmp={re.escape(p)}/', 'T0')
    first(rf'^\s*{NUM}.*Start proc \d+:{re.escape(p)}/', 'proc')
    first(rf'^\s*{NUM}.*Displayed {re.escape(p)}/', 'displayed')
    first(rf'^\s*{NUM}.*Fully drawn {re.escape(p)}/', 'fully')
    for n in ('app', 'onCreate', 'dang-ky', 'mpv-nap', 'plugin-xong', 'onCreate-xong'): first(rf'^\s*{NUM}.* TD\s*: {n}\s*$', n)
    for n, rx in {'main': 'TD main', 'runApp': '(TD runApp|TD mark sẵn sàng)', 'khung': 'TD khung-dau', 'ghi-dau': 'start android', 'load': '(load http|TD mark gọi trang)', 'started': 'page started', 'finished': 'page finished'}.items():
        first(rf'^\s*{NUM}.* flutter\s*: {rx}', n)
    return r

def pids(v):
    a = sh(f'pidof {pkg(v)}').split(); b = [l.split()[1] for l in sh('ps -A -o USER,PID,NAME').splitlines() if 'sandboxed_process' in l]
    return a[:1], b
def resources(v):
    a, b = pids(v); r = {}
    for n, ps in (('app', a), ('web', b)):
        pss = cpu = 0
        for p in ps:
            m = re.search(r'Pss:\s+(\d+)', sh(f'cat /proc/{p}/smaps_rollup')); pss += int(m.group(1)) if m else 0
            s = sh(f'cat /proc/{p}/stat').rsplit(')', 1)[-1].split(); cpu += (int(s[11]) + int(s[12])) * 10 if len(s) > 12 else 0
        r[n + '_pss'] = pss // 1024; r[n + '_cpu'] = cpu
    return r

def launch(v, kind, rid, extra=''):
    rid = f'{SRV[0]}-{rid}'
    local('/td/run?' + rid); sh('logcat -b main,system,crash,events -c')
    am = sh(f'am start -W {extra} -n {pkg(v)}/{ACT}', 40)
    end = time.time() + (16 if ROLE == 'mobile' else 3.5); g = {}
    while time.time() < end:
        g = json.loads(local('/td/get?' + rid))
        if g['marks']: break
        time.sleep(0.15)
    time.sleep(0.2); log = sh('logcat -d -v epoch -b main,system,crash')
    r = parse(log, v); m = g.get('marks') or {}; t0 = r.get('T0')
    for k in ('t0', 'html', 'core', 'stats', 'api', 'home', 'homenew', 'bridge', 'imgs', 'first-contentful-paint'):
        if k in m: r['w:' + k] = m[k]
    x = {k: round(t - t0) for k, t in r.items() if t0 and k != 'T0'}
    t = re.search(r'TotalTime: (\d+)', am); x['total'] = int(t.group(1)) if t else None
    x.update(v=v, kind=kind, rid=rid, ok=bool(m), err=m.get('err') or m.get('caperr') or ('khong cau noi' if m.get('nobridge') else None), src=m.get('from'), navt=m.get('navt'), res=m.get('res'), caps=m.get('caps'), ua=m.get('ua'), size=m.get('size'), appjs=m.get('app'), reqs=[q[1:] for q in g.get('reqs', [])])
    x.update(resources(v)); open(f'{OUT}/log-{rid}.txt', 'w').write(log); return x

KEYS = ['proc', 'app', 'onCreate', 'dang-ky', 'mpv-nap', 'plugin-xong', 'main', 'ghi-dau', 'runApp', 'onCreate-xong', 'load', 'khung', 'displayed', 'w:t0', 'w:html', 'w:core', 'w:stats', 'w:first-contentful-paint', 'w:home', 'w:bridge', 'w:homenew', 'w:imgs', 'app_pss', 'web_pss', 'app_cpu', 'web_cpu']
def table(rows, vs, title):
    lines = [f'\n### {title}', '| mốc | ' + ' | '.join(vs) + ' |', '|---|' + '---|' * len(vs)]
    for k in KEYS + (['total'] if 'lạnh' not in title else []):
        c = []
        for v in vs:
            a = [r[k] for r in rows if r['v'] == v and r.get(k) is not None]
            if not a: c.append('-'); continue
            q = sorted(a); c.append(f'{st.median(a):.0f} ({q[len(q)//4]}–{q[(len(q)*3)//4]}; {len(a)})')
        lines.append(f'| {k} | ' + ' | '.join(c) + ' |')
    print('\n'.join(lines), flush=True); open(f'{OUT}/ket-qua.md', 'a').write('\n'.join(lines) + '\n')

def main():
    cold, warm, vs = int(sys.argv[1]), int(sys.argv[2]), sys.argv[3:]
    print(sh("pm list features | grep -i vulkan")); print(sh('getprop ro.build.version.release; dumpsys webviewupdate | grep -i "current webview"; nproc; cat /proc/meminfo | head -2; wm size; wm density'))
    rows = []
    for srv, port in [(s, {'cũ': 8443, 'mới': 8445}[s]) for s in os.environ.get('TD_SERVERS', 'cũ').split()]: one(cold, warm, vs, srv, port, rows)
    json.dump(rows, open(f'{OUT}/rows.json', 'w'), ensure_ascii=False, indent=0)
SRV = ['k']
def one(cold, warm, vs, srv, port, all_rows):
    SRV[0] = {'cũ': 'c', 'mới': 'm'}[srv]
    rows = []; print(f'\n## máy chủ {srv}')
    for v in vs: sh(f'am force-stop {pkg(v)}'); prefs(v, server=f'https://10.0.2.2:{port}/')
    for v in vs:  # lượt mồi: cookie, kho tạm của WebView, tối ưu dex
        for i in range(3 if srv == 'mới' else 2): x = launch(v, 'moi', f'moi-{v}-{i}'); print('mồi', v, i, x.get('w:home'), x['ok'], x['err'], x['reqs'], flush=True); time.sleep(9); sh('input keyevent HOME'); time.sleep(1.5); sh(f'am force-stop {pkg(v)}')
        if os.environ.get('TD_DEXOPT'): print(sh(f'cmd package compile -m speed-profile -f {pkg(v)}', 120).strip())
    for i in range(cold):
        for v in vs[i % len(vs):] + vs[:i % len(vs)]:
            for o in vs: sh(f'am force-stop {pkg(o)}')
            time.sleep(1.5)
            x = launch(v, 'lanh', f'lanh-{v}-{i}'); rows.append(x)
            print(i, v, {k: x.get(k) for k in ('displayed', 'load', 'w:t0', 'w:home', 'w:bridge', 'w:homenew', 'ok', 'err', 'src')}, flush=True)
    table([r for r in rows if r['kind'] == 'lanh'], vs, f'lạnh, máy chủ {srv}')
    if warm:
        for v in vs:
            for o in vs: sh(f'am force-stop {pkg(o)}')
            launch(v, 'mo', f'mo-{v}')
            for i in range(warm):
                time.sleep(1.2); rows.append(launch(v, 'am', f'am-{v}-{i}', '-f 0x10008000'))
            for i in range(warm):
                sh('input keyevent HOME'); time.sleep(2)
                t = re.search(r'TotalTime: (\d+)', sh(f'am start -W -n {pkg(v)}/{ACT}', 40)); rows.append({'v': v, 'kind': 'nong', 'total': int(t.group(1)) if t else None}); time.sleep(1)
        table([r for r in rows if r['kind'] == 'am'], vs, 'ấm (tiến trình còn, mở lại màn hình)'); table([r for r in rows if r['kind'] == 'nong'], vs, 'từ nền trở lại')
    for r in rows: r['srv'] = srv
    all_rows += rows
    for v in vs:
        r = [x for x in rows if x['v'] == v and x['kind'] == 'lanh'][-1]
        print(v, 'yêu cầu:', r['reqs'], '\n  điều hướng:', r['navt'], '\n  tài nguyên:', r['res'], '\n  app:', r['appjs'], r['caps'], r['size'], r['ua'], 'nguồn', r['src'])
if __name__ == '__main__': main()
