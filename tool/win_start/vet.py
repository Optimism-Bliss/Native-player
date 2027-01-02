"""One warm start with Chromium's own start-up trace. vet.py <exe> <out>"""
import os, subprocess, sys
exe, out = os.path.abspath(sys.argv[1]), os.path.abspath(sys.argv[2]); os.makedirs(out, exist_ok=True)
here = os.path.dirname(os.path.abspath(__file__))
for n in range(2):
    args = f'--trace-startup=toplevel,startup,browser,navigation,loading,ipc,mojom,base,ServiceWorker,content,net,netlog,sequence_manager,Java,process,views,ui,gpu,viz,cc --trace-startup-duration=4 --trace-startup-format=json --trace-startup-file={out}\\vet-{n}.json --trace-startup-record-mode=record-until-full'
    env = {**os.environ, 'SETTLE': '6'}
    subprocess.run([sys.executable, os.path.join(here, 'drive.py'), out, 'warm', '2', f'vet{n}={exe}?WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS={args}'], env=env)
print(os.listdir(out))
