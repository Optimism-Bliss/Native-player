import asyncio, ctypes, json, os, subprocess, sys, time
from winrt.windows.media.control import GlobalSystemMediaTransportControlsSessionManager as M
D = os.environ['PROBE_DIR']; exe = sys.argv[1]; bad = []; u = ctypes.windll.user32
def st():
    for _ in range(20):
        try: return json.load(open(D + '/state.json'))
        except Exception: time.sleep(.05)
    return {}
def cmd(x): open(D + '/cmd.txt', 'w').write(x)
def check(n, ok, more=''):
    print(('ĐẠT  ' if ok else 'HỎNG ') + n, more, flush=True)
    if not ok: bad.append(n)
async def until(f, s=10):
    end = time.time() + s
    while time.time() < end:
        try:
            if await f(): return True
        except Exception as e: last = e
        await asyncio.sleep(.1)
    return False
def toggles(): return [l for l in open(D + '/app.txt', encoding='utf-8') if 'playing=' in l]
async def main():
    p = subprocess.Popen([exe]); mgr = await M.request_async()
    def s():
        x = mgr.get_sessions(); return x[0] if len(x) else None
    async def playing(v): return st().get('playing') == v
    check('có phiên media', await until(lambda: up(s), 60), [x.source_app_user_model_id for x in mgr.get_sessions()])
    check('phim chạy', await until(lambda: pos_over(3), 40), st())
    i = await s().try_get_media_properties_async()
    check('tên phim', i.title == 'Tập 1: Mở đầu' and i.subtitle == 'Phim thử', [i.title, i.subtitle])
    await asyncio.sleep(4); i = await s().try_get_media_properties_async()
    check('ảnh bìa', i.thumbnail is not None)
    if i.thumbnail:
        r = await i.thumbnail.open_read_async(); check('ảnh đọc được', r.size > 1000, [r.size, r.content_type])
    b = s().get_playback_info(); c = b.controls
    check('trạng thái đang phát', int(b.playback_status) == 4, b.playback_status)
    check('nút', c.is_pause_enabled and c.is_next_enabled and not c.is_previous_enabled and c.is_rewind_enabled and c.is_playback_position_enabled)
    t = s().get_timeline_properties(); check('thanh thời gian', abs(t.position.total_seconds() - st()['pos']) < 7 and t.end_time.total_seconds() > 100, [str(t.position), str(t.end_time), st()['pos']])
    await s().try_pause_async(); check('bấm ⏸', await until(lambda: playing(False)))
    await asyncio.sleep(.5); check('trạng thái tạm dừng', int(s().get_playback_info().playback_status) == 5)
    await s().try_play_async(); check('bấm ▶', await until(lambda: playing(True)))
    await s().try_change_playback_position_async(60 * 10000000); await asyncio.sleep(1.5); check('kéo tới 60 s', 58 < st()['pos'] < 66, st())
    a = st()['pos']; await s().try_rewind_async(); await asyncio.sleep(1); check('lùi', st()['pos'] < a, [a, st()['pos']])
    def key(): u.keybd_event(0xB3, 0, 1, 0); time.sleep(.05); u.keybd_event(0xB3, 0, 3, 0)
    hwnd = u.FindWindowW('FLUTTER_RUNNER_WIN32_WINDOW', None)
    for where in ('cửa sổ đang mở', 'app khác ở trên', 'thu nhỏ'):
        if where == 'cửa sổ đang mở': u.keybd_event(0x12,0,0,0); u.keybd_event(0x12,0,2,0); u.SetForegroundWindow(hwnd)
        if where == 'app khác ở trên': o = subprocess.Popen(['notepad']); await asyncio.sleep(3)
        if where == 'thu nhỏ': o.kill(); u.ShowWindow(hwnd, 6); await asyncio.sleep(1)
        front = u.GetForegroundWindow() == hwnd
        for want in (False, True):
            n = len(toggles()); key(); await asyncio.sleep(2); k = len(toggles()) - n
            check(f'phím media, {where}, {"phát" if want else "dừng"}', st()['playing'] == want and k == 1, f'đổi {k} lần, trước mặt={front}')
            if st()['playing'] != want: await (s().try_play_async() if want else s().try_pause_async()); await asyncio.sleep(1)
    a = st()['pos']; await asyncio.sleep(2); check('thu nhỏ vẫn phát', st()['pos'] > a + 1)
    u.ShowWindow(hwnd, 9)
    await s().try_skip_next_async(); check('tập kế', await until(lambda: is_file('b.mkv'), 15), st())
    await asyncio.sleep(2); i = await s().try_get_media_properties_async(); c = s().get_playback_info().controls
    check('tên tập kế', i.title == 'Tập 2' and not c.is_next_enabled and c.is_previous_enabled, i.title)
    cmd('hide-title'); await asyncio.sleep(1.5); i = await s().try_get_media_properties_async(); check('ẩn tên', i.title == 'Đang phát' and not i.subtitle and i.thumbnail is None, [i.title, i.subtitle, i.thumbnail])
    cmd('off'); check('tắt thì mất bảng', await until(lambda: gone(s)))
    cmd('full'); check('bật lại', await until(lambda: up(s)))
    await asyncio.sleep(1.5); i = await s().try_get_media_properties_async(); check('bật lại đủ tên và ảnh', i.title == 'Tập 2' and i.thumbnail is not None, [i.title, i.thumbnail])
    cmd('close'); check('đóng phim thì mất bảng', await until(lambda: gone(s)))
    await asyncio.sleep(1); cmd('quit'); 
    try: check('thoát sạch', p.wait(20) == 0, p.returncode)
    except subprocess.TimeoutExpired: check('thoát sạch', False); p.kill()
async def up(s): return s() is not None
async def gone(s): return s() is None
async def pos_over(x): return st().get('pos', 0) > x
async def is_file(f): return st().get('file', '').endswith(f)
try: asyncio.run(asyncio.wait_for(main(), 300))
except BaseException as e:
    import traceback; traceback.print_exc(); bad.append(repr(e))
print('--- app.txt'); print(open(D + '/app.txt', encoding='utf-8').read() if os.path.exists(D + '/app.txt') else 'không có')
print('KẾT QUẢ', 'ĐẠT HẾT' if not bad else bad); sys.exit(bool(bad))
