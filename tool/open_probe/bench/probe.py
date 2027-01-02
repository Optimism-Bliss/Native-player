#!/usr/bin/env python3
"""Mở phim bằng libmpv qua ctypes, ghi mốc thời gian. probe.py <kịch bản json>"""
import ctypes as C, json, os, sys, time, threading, signal
LIB = os.environ.get('LIBMPV', '/tmp/claude-1001/s/092220235276/scratchpad/src/deb/x/usr/lib/aarch64-linux-gnu/libmpv.so.2')
m = C.CDLL(LIB)
m.mpv_create.restype = C.c_void_p
for f in ('mpv_set_option_string', 'mpv_set_property_string'): getattr(m, f).argtypes = [C.c_void_p, C.c_char_p, C.c_char_p]
m.mpv_initialize.argtypes = [C.c_void_p]; m.mpv_terminate_destroy.argtypes = [C.c_void_p]
m.mpv_get_property_string.argtypes = [C.c_void_p, C.c_char_p]; m.mpv_get_property_string.restype = C.c_void_p
m.mpv_free.argtypes = [C.c_void_p]
m.mpv_command.argtypes = [C.c_void_p, C.POINTER(C.c_char_p)]
m.mpv_request_log_messages.argtypes = [C.c_void_p, C.c_char_p]
m.mpv_hook_add.argtypes = [C.c_void_p, C.c_uint64, C.c_char_p, C.c_int]
m.mpv_hook_continue.argtypes = [C.c_void_p, C.c_uint64]
class Ev(C.Structure): _fields_ = [('id', C.c_int), ('err', C.c_int), ('ud', C.c_uint64), ('data', C.c_void_p)]
class Log(C.Structure): _fields_ = [('prefix', C.c_char_p), ('level', C.c_char_p), ('text', C.c_char_p), ('ll', C.c_int)]
class Hook(C.Structure): _fields_ = [('name', C.c_char_p), ('id', C.c_uint64)]
m.mpv_wait_event.argtypes = [C.c_void_p, C.c_double]; m.mpv_wait_event.restype = C.POINTER(Ev)
START, END, LOADED, RESTART, SEEK, LOG, HOOK = 6, 7, 8, 21, 20, 2, 25

class P:
    def __init__(s, opts, log=None, hooks=()):
        s.h = m.mpv_create(); s.logf = log
        for k, v in opts.items():
            r = m.mpv_set_option_string(s.h, k.encode(), str(v).encode())
            if r < 0 and k not in ('osc', 'load-scripts', 'ytdl'): print('opt', k, v, r, file=sys.stderr)
        assert m.mpv_initialize(s.h) >= 0
        if log: m.mpv_request_log_messages(s.h, b'v')
        else: m.mpv_request_log_messages(s.h, b'warn')
        s.warn = []
        for h in hooks: m.mpv_hook_add(s.h, 0, h.encode(), 0)
        s.onhook = None
    def cmd(s, *a):
        arr = (C.c_char_p * (len(a) + 1))(*[str(x).encode() for x in a], None); return m.mpv_command(s.h, arr)
    def set(s, k, v): return m.mpv_set_property_string(s.h, k.encode(), str(v).encode())
    def get(s, k):
        p = m.mpv_get_property_string(s.h, k.encode())
        if not p: return ''
        v = C.cast(p, C.c_char_p).value.decode('utf8', 'replace'); m.mpv_free(p); return v
    def wait(s, ids, timeout=30):
        end = time.time() + timeout
        while time.time() < end:
            e = m.mpv_wait_event(s.h, 0.05).contents
            if e.id == LOG:
                l = C.cast(e.data, C.POINTER(Log)).contents; line = f'{l.prefix.decode()}: {l.text.decode("utf8","replace").strip()}'
                if s.logf: s.logf.write(f'{time.time():.3f} {line}\n')
                if l.level in (b'warn', b'error', b'fatal'): s.warn.append(line)
            if e.id == HOOK:
                h = C.cast(e.data, C.POINTER(Hook)).contents
                if s.onhook: s.onhook(s, h.name.decode())
                m.mpv_hook_continue(s.h, h.id)
            if e.id in ids: return e.id
        return 0
    def close(s): m.mpv_terminate_destroy(s.h)
