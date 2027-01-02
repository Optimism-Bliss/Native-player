#!/usr/bin/env python3
"""Vết perfetto của một lần mở app: luồng chính làm gì, mất bao lâu. trace.py <bản…>"""
import subprocess, sys, time
from drive import sh, pkg, ACT, OUT, launch
from perfetto.trace_processor import TraceProcessor
for v in sys.argv[1:]:
    for o in sys.argv[1:]: sh(f'am force-stop {pkg(o)}')
    time.sleep(1.5); sh('rm -f /data/misc/perfetto-traces/t')
    p = subprocess.Popen(['adb', 'shell', f'perfetto -o /data/misc/perfetto-traces/t -t 6s -b 96mb sched/sched_switch am wm view gfx dalvik webview res -a {pkg(v)}'], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    time.sleep(1.5); x = launch(v, 'vet', f'vet-{v}'); p.wait(); f = f'{OUT}/vet-{v}.pftrace'
    subprocess.run(['adb', 'pull', '/data/misc/perfetto-traces/t', f], capture_output=True)
    print(f'== {v}: trang chủ {x.get("w:home")} gọi trang {x.get("load")} khung {x.get("khung")}')
    tp = TraceProcessor(trace=f)
    q = lambda s: list(tp.query(s))
    r = q("select t.upid as upid, min(s.ts) as ts from slice s join thread_track tt on s.track_id=tt.id join thread t using(utid) where s.name like 'FlutterLoader#startInit%' group by 1 order by ts desc limit 1")
    if not r: print('không thấy tiến trình'); continue
    up = r[0].upid; t0 = (q(f"select min(s.ts) as t from slice s join thread_track tt on s.track_id=tt.id join thread t using(utid) where t.upid={up} and s.name='bindApplication'")[0].t or r[0].ts)
    for name, cond in (('luồng chính', 't.is_main_thread=1'), ('luồng khác', 't.is_main_thread=0')):
        print(f'-- {name} (ms từ lúc có tiến trình: bắt đầu, dài)')
        mn = 3e6 if 'chính' in name else 12e6
        rows = q(f"""select s.ts, s.dur, s.name, s.depth, t.name as th from slice s join thread_track tt on s.track_id=tt.id join thread t using(utid)
                     where t.upid={up} and {cond} and s.dur>{mn} and s.depth<7 and s.ts < {t0}+2000000000 order by s.ts limit 150""")
        for r in rows: print(f'{(r.ts - t0) / 1e6:7.0f} {r.dur / 1e6:6.0f}  ' + '  ' * r.depth + (r.name or '')[:110] + ('' if 'chính' in name else f'   [{r.th}]'))
    cpu = q(f"""select t.name as th, sum(s.dur)/1e6 as ms from sched s join thread t using(utid) where t.upid={up} and s.ts < {t0}+1500000000 group by t.utid order by ms desc limit 14""")
    print('-- CPU trong 1,5 giây đầu theo luồng:', ', '.join(f'{r.th} {r.ms:.0f}' for r in cpu)); tp.close()
