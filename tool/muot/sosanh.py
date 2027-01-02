import sys,os
a,b=sys.argv[1:3]
la={f for f in os.listdir(a) if f.endswith('.rgba')}; lb={f for f in os.listdir(b) if f.endswith('.rgba')}
for f in sorted(la|lb):
    if f not in la or f not in lb: print('ANH',f,'thiếu một bên'); continue
    x,y=open(os.path.join(a,f),'rb').read(),open(os.path.join(b,f),'rb').read(); w=int(f.split('.')[-2])*4
    if x==y: print('ANH',f,'giống hệt'); continue
    if len(x)!=len(y): print('ANH',f,'khác cỡ'); continue
    rows=[r for r in range(len(x)//w) if x[r*w:r*w+w]!=y[r*w:r*w+w]]
    n=0;m=0;l=w;rt=0
    for r in rows:
        p,q=x[r*w:r*w+w],y[r*w:r*w+w]
        for i in range(0,w,4):
            if p[i:i+4]!=q[i:i+4]:
                n+=1;m=max(m,*(abs(p[i+k]-q[i+k]) for k in range(4)));l=min(l,i//4);rt=max(rt,i//4)
    print('ANH',f,f'khác {n} điểm, lệch nhất {m}, hàng {rows[0]}–{rows[-1]}, cột {l}–{rt}')
