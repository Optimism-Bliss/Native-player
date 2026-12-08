import os
import socket, json, subprocess, sys, time, os
clip, vo, out, extra = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4:]
sock = f"/tmp/gn/val/{vo}.sock"
if os.path.exists(sock): os.remove(sock)
p = subprocess.Popen([os.environ.get("MPVBIN","mpv"),"--no-config","--no-audio","--hwdec=no","--vo="+vo,"--gpu-api=opengl","--gpu-context=x11egl","--gpu-sw","--pause","--start=3","--geometry=1280x720","--osd-level=0","--input-ipc-server="+sock,"--msg-level=all=v",clip,*extra],stdout=open(out+".log","w"),stderr=subprocess.STDOUT)
for _ in range(100):
    if os.path.exists(sock): break
    time.sleep(0.1)
s = socket.socket(socket.AF_UNIX); s.connect(sock); f = s.makefile("rw")
def cmd(*a):
    f.write(json.dumps({"command":list(a)})+"\n"); f.flush()
    while True:
        r = json.loads(f.readline())
        if "error" in r: return r
time.sleep(2.5)
cmd("screenshot-to-file", out, "window")
r = {k: cmd("get_property",k).get("data") for k in ("current-vo","video-params/gamma","video-params/primaries","video-out-params/gamma","video-out-params/primaries","tone-mapping")}
print(vo, r)
cmd("quit")
p.wait(timeout=10)
