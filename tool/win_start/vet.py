"""One warm start with Chromium's own start-up trace. vet.py <exe> <out>"""
import glob, os, subprocess, sys, time
import psutil
exe, out = os.path.abspath(sys.argv[1]), os.path.abspath(sys.argv[2]); os.makedirs(out, exist_ok=True)
here = os.path.dirname(os.path.abspath(__file__))
cats = 'toplevel,startup,browser,navigation,loading,ipc,mojom,base,content,net,sequence_manager,views,ui,gpu,viz,cc'
args = f'--enable-tracing={cats} --enable-tracing-format=json --enable-tracing-output={out}\\vet-moi.json --trace-startup={cats} --trace-startup-duration=4 --trace-startup-format=json --trace-startup-file={out}\\vet-cu.json'
p = subprocess.Popen([sys.executable, os.path.join(here, 'drive.py'), out, 'warm', '2', f'vet={exe}?WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS={args}'], env={**os.environ, 'SETTLE': '7'})
seen = set()
while p.poll() is None:
    for q in psutil.process_iter(['pid', 'name']):
        if q.info['name'] == 'msedgewebview2.exe' and q.pid not in seen and len(seen) < 7:
            seen.add(q.pid)
            try: print('CMD', ' '.join(q.cmdline())[:3000], flush=True)
            except psutil.Error: pass
    time.sleep(.2)
for root in (out, os.environ['TEMP'], os.path.dirname(exe), os.environ['LOCALAPPDATA']):
    for pat in ('**/*trace*', '**/vet-*'):
        for f in glob.glob(os.path.join(root, pat), recursive=True):
            if os.path.isfile(f) and time.time() - os.path.getmtime(f) < 120: print('FILE', f, os.path.getsize(f))
