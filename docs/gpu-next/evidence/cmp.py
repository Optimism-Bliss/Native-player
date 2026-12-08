import subprocess,sys
def row(png, y=360):
    raw=subprocess.run(["ffmpeg","-v","error","-i",png,"-vf",f"crop=1280:1:0:{y},format=rgb24","-f","rawvideo","-"],capture_output=True).stdout
    return [(raw[i*3],raw[i*3+1],raw[i*3+2]) for i in range(1280)]
xs=[8,160,320,480,640,800,960,1120,1272]
for clip in ("sdr_ramp","hdr10_ramp"):
    a=row(f"{clip}_gpu.png"); b=row(f"{clip}_gpu-next.png")
    print(clip, " x:", xs)
    print("  gpu     R:", [a[x][0] for x in xs]); print("  gpu-next R:", [b[x][0] for x in xs])
    d=[max(abs(a[x][c]-b[x][c]) for c in range(3)) for x in range(1280)]
    print("  max|diff| =",max(d)," mean|diff| = %.2f"%(sum(d)/1280), " chroma-ish (R-B) gpu/next @640:", a[640][0]-a[640][2], b[640][0]-b[640][2])
