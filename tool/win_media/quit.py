import os, subprocess, sys, time, json
D = os.environ['PROBE_DIR']
for off in ('0', '1'):
    for how in ('x', 'quit', 'x-film'):
        for f in ('state.json', 'cmd.txt'):
            if os.path.exists(D + '/' + f): os.remove(D + '/' + f)
        p = subprocess.Popen([sys.argv[1]], env={**os.environ, 'PROBE_OFF': off})
        for _ in range(300):
            time.sleep(.1)
            try:
                if json.load(open(D + '/state.json'))['pos'] > 2: break
            except Exception: pass
        time.sleep(1.5)
        def cmd(x): open(D + '/cmd.txt', 'w').write(x); time.sleep(1.5)
        if how != 'x-film': cmd('close')
        cmd(how.split('-')[0])
        try: c = hex(p.wait(20))
        except subprocess.TimeoutExpired: c = 'không thoát'; p.kill()
        print('THOÁT', 'tắt phím media' if off == '1' else 'bật phím media', how, c, flush=True)
