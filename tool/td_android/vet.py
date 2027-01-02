import subprocess,sys,csv,io
f=sys.argv[1]; mn=float(sys.argv[2]) if len(sys.argv)>2 else 4; depth=int(sys.argv[3]) if len(sys.argv)>3 else 6; end=float(sys.argv[4]) if len(sys.argv)>4 else 2500
def q(s):
    open('tp/_q.sql','w').write(s); o=subprocess.run(['./tp/trace_processor_shell','-q','tp/_q.sql',f],capture_output=True,text=True).stdout
    return list(csv.DictReader(io.StringIO(o)))
r=q("select t.upid as upid, t.utid as utid, min(s.ts) as ts from slice s join thread_track tt on s.track_id=tt.id join thread t using(utid) where s.name='FlutterLoader#startInitialization' group by 1,2 order by ts desc limit 1;")[0]
up,ut=r['upid'],r['utid']
b=q(f"select ts from slice s join thread_track tt on s.track_id=tt.id where tt.utid={ut} and s.name='bindApplication' limit 1;")
t0=int(b[0]['ts']) if b else int(r['ts'])
print('luồng chính: bắt đầu, dài (ms từ bindApplication)')
for x in q(f"select s.ts as ts,s.dur as dur,s.name as name,s.depth as depth from slice s join thread_track tt on s.track_id=tt.id where tt.utid={ut} and s.dur>{mn*1e6} and s.depth<{depth} and s.ts<{t0+int(end*1e6)} order by s.ts;"):
    print(f"{(int(x['ts'])-t0)/1e6:7.0f} {int(x['dur'])/1e6:6.0f}  "+'  '*int(x['depth'])+x['name'][:105])
print('CPU 1,5 s đầu:', ', '.join(f"{x['n']} {float(x['ms']):.0f}" for x in q(f"select t.name as n,sum(s.dur)/1e6 as ms from sched s join thread t using(utid) where t.upid={up} and s.ts<{t0+1500000000} group by t.utid order by ms desc limit 16;")))
