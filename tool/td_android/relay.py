#!/usr/bin/env python3
"""Giả độ trễ mạng trên máy Mac (không có netem): relay.py <cổng vào> <cổng ra> <RTT ms>"""
import asyncio, sys, time
inp, outp, rtt = int(sys.argv[1]), int(sys.argv[2]), int(sys.argv[3]) / 1000
async def pump(r, w, first=0.0):
    q = asyncio.Queue()
    async def send():
        while True:
            at, b = await q.get()
            await asyncio.sleep(max(0, at - time.monotonic()))
            if b is None:
                try: w.close()
                except Exception: pass
                return
            w.write(b); await w.drain()
    t = asyncio.create_task(send()); base = time.monotonic() + first
    try:
        while b := await r.read(65536): q.put_nowait((max(time.monotonic(), base) + rtt / 2, b))
    except Exception: pass
    q.put_nowait((time.monotonic() + rtt / 2, None)); await asyncio.gather(t, return_exceptions=True)
async def conn(r, w):
    try: r2, w2 = await asyncio.open_connection('127.0.0.1', outp)
    except OSError: w.close(); return
    # bắt tay TCP: máy khách thật chỉ gửi được sau một lượt đi về
    await asyncio.gather(pump(r, w2, rtt), pump(r2, w))
async def main():
    s = await asyncio.start_server(conn, '127.0.0.1', inp)
    async with s: await s.serve_forever()
asyncio.run(main())
