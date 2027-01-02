"""Scale of the first screen, without signing out. dpi.py <percent>  (what Settings itself calls; not in the SDK's headers)"""
import ctypes, struct, sys
from ctypes import wintypes as w

u = ctypes.WinDLL('user32'); u.SetProcessDpiAwarenessContext.argtypes = [ctypes.c_void_p]; u.SetProcessDpiAwarenessContext(ctypes.c_void_p(-4))
steps = [100, 125, 150, 175, 200, 225, 250, 300, 350, 400, 450, 500]
paths, modes = w.UINT(0), w.UINT(0); print('sizes', u.GetDisplayConfigBufferSizes(2, ctypes.byref(paths), ctypes.byref(modes)), paths.value, modes.value)
p, m = ctypes.create_string_buffer(72 * paths.value), ctypes.create_string_buffer(64 * modes.value)
print('query', u.QueryDisplayConfig(2, ctypes.byref(paths), p, ctypes.byref(modes), m, None)); source = p.raw[:12]  # LUID of the adapter, id


def ask():
    b = ctypes.create_string_buffer(struct.pack('<iI', -3, 32) + source + b'\0' * 12, 32); r = u.DisplayConfigGetDeviceInfo(b); return r, struct.unpack('<iii', b.raw[20:32])


r, (low, now, high) = ask(); print('scale', r, 'of the recommended one:', low, now, high, '=', steps[now - low])
want = steps.index(int(sys.argv[1])) + low
if want > high: print('not allowed at this resolution:', [steps[i] for i in range(high - low + 1)]); sys.exit(1)
b = ctypes.create_string_buffer(struct.pack('<iI', -4, 24) + source + struct.pack('<i', want), 24); print('set', u.DisplayConfigSetDeviceInfo(b), ask())
mon = u.MonitorFromPoint(w.POINT(0, 0), 2); x, y = w.UINT(), w.UINT(); ctypes.WinDLL('shcore').GetDpiForMonitor(ctypes.c_void_p(mon), 0, ctypes.byref(x), ctypes.byref(y)); print('dpi', x.value, 'screen', u.GetSystemMetrics(0), u.GetSystemMetrics(1))
sys.exit(x.value != 96 * int(sys.argv[1]) // 100)
