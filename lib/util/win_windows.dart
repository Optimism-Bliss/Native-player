import 'dart:async';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';


final class _MonitorInfo extends Struct {
  @Uint32()
  external int cbSize;
  external _Rect rcMonitor;
  external _Rect rcWork;
  @Uint32()
  external int dwFlags;
}

final class _Rect extends Struct {
  @Int32()
  external int left;
  @Int32()
  external int top;
  @Int32()
  external int right;
  @Int32()
  external int bottom;
}

/// Windows only: one app window. The web UI's WebView2 window (desktop_webview_window, class
/// "WebviewWindow") is a child of the Flutter window and fills its client area. Playback
/// hides that child, so the player (drawn by Flutter) is simply what the window shows; closing
/// the player shows the page again. No second top-level window, no always-on-top, no z-order
/// fights: minimize, Win+D, Alt+Tab and the taskbar all treat the app as one window. The one exception is picking a film
/// while others play ([showPageOut]).
class WebWindowNative {
  static final DynamicLibrary? _user32 = Platform.isWindows ? DynamicLibrary.open('user32.dll') : null;
  static final DynamicLibrary? _kernel32 = Platform.isWindows ? DynamicLibrary.open('kernel32.dll') : null;

  static final _findWindowEx = _user32!
      .lookupFunction<
        IntPtr Function(IntPtr, IntPtr, Pointer<Utf16>, Pointer<Utf16>),
        int Function(int, int, Pointer<Utf16>, Pointer<Utf16>)
      >('FindWindowExW');
  static final _threadProcessId = _user32!
      .lookupFunction<Uint32 Function(IntPtr, Pointer<Uint32>), int Function(int, Pointer<Uint32>)>(
        'GetWindowThreadProcessId',
      );
  static final _currentProcessId = _kernel32!.lookupFunction<Uint32 Function(), int Function()>('GetCurrentProcessId');
  static final _showWindow = _user32!.lookupFunction<Int32 Function(IntPtr, Int32), int Function(int, int)>(
    'ShowWindow',
  );
  static final _getLong = _user32!.lookupFunction<IntPtr Function(IntPtr, Int32), int Function(int, int)>(
    'GetWindowLongPtrW',
  );
  static final _setLong = _user32!.lookupFunction<IntPtr Function(IntPtr, Int32, IntPtr), int Function(int, int, int)>(
    'SetWindowLongPtrW',
  );
  static final _setPos = _user32!
      .lookupFunction<
        Int32 Function(IntPtr, IntPtr, Int32, Int32, Int32, Int32, Uint32),
        int Function(int, int, int, int, int, int, int)
      >('SetWindowPos');
  static final _isWindow = _user32!.lookupFunction<Int32 Function(IntPtr), int Function(int)>('IsWindow');
  static final _postMessage = _user32!
      .lookupFunction<Int32 Function(IntPtr, Uint32, IntPtr, IntPtr), int Function(int, int, int, int)>('PostMessageW');
  static final _sendMessage = _user32!
      .lookupFunction<IntPtr Function(IntPtr, Uint32, IntPtr, IntPtr), int Function(int, int, int, int)>('SendMessageW');
  static final _setWindowText = _user32!
      .lookupFunction<Int32 Function(IntPtr, Pointer<Utf16>), int Function(int, Pointer<Utf16>)>('SetWindowTextW');
  static final _dpiForWindow = _user32!.lookupFunction<Uint32 Function(IntPtr), int Function(int)>('GetDpiForWindow');
  static final _isZoomed = _user32!.lookupFunction<Int32 Function(IntPtr), int Function(int)>('IsZoomed');
  static final _isIconic = _user32!.lookupFunction<Int32 Function(IntPtr), int Function(int)>('IsIconic');
  static final _windowRect = _user32!
      .lookupFunction<Int32 Function(IntPtr, Pointer<_Rect>), int Function(int, Pointer<_Rect>)>('GetWindowRect');
  static final _monitorFromWindow = _user32!.lookupFunction<IntPtr Function(IntPtr, Uint32), int Function(int, int)>(
    'MonitorFromWindow',
  );
  static final _monitorInfo = _user32!
      .lookupFunction<Int32 Function(IntPtr, Pointer<_MonitorInfo>), int Function(int, Pointer<_MonitorInfo>)>(
        'GetMonitorInfoW',
      );

  static const _swHide = 0;
  static const _swShow = 5;
  static const _gwlStyle = -16;
  static const _gwlExStyle = -20;
  static const _swpNoZOrder = 0x0004;
  static const _swpNoActivate = 0x0010;
  static const _swpFrameChanged = 0x0020;

  static int _web = 0;
  static int _main = 0;
  static Timer? _picker;

  /// kPickerWindow in windows/runner/picker_window.h.
  static const _wmPicker = 0x8000 + 72;

  /// kFitPage in windows/runner/win32_window.h: the page back to its place in the app window, which it otherwise follows.
  static const _wmFitPage = 0x8000 + 75;

  /// kUncover in windows/runner/cover_window.h: takes away the outline of the page that the runner shows until the page
  /// has drawn itself. Flutter has something to show there instead.
  static const _wmUncover = 0x8000 + 74;

  static void uncover() {
    final h = appWindow;
    if (h != 0) _sendMessage(h, _wmUncover, 0, 0);
  }

  /// The app's own title bar (logical pixels), absent in full screen.
  static const captionHeight = 32.0;

  /// The page is in a window of its own, until [_back]; called when the viewer closes that.
  static void Function()? _onPickerClosed;

  /// The page fills the app window (true once [adopt] worked).
  static bool get embedded => _web != 0 && _main != 0 && _isWindow(_web) != 0;

  /// The app's window, 0 elsewhere than on Windows.
  static int get appWindow => Platform.isWindows ? _app() : 0;

  /// The title bar in physical pixels: where the page begins.
  static int get captionPixels {
    final h = appWindow;
    return h == 0 || _full ? 0 : (captionHeight * _dpiForWindow(h) / 96).round();
  }

  /// This process's top-level window of [cls], 0 when none.
  static int _find(String cls) {
    final name = cls.toNativeUtf16();
    final pid = calloc<Uint32>();
    try {
      final me = _currentProcessId();
      var h = 0;
      while (true) {
        h = _findWindowEx(0, h, name, nullptr);
        if (h == 0) return 0;
        _threadProcessId(h, pid);
        if (pid.value == me) return h;
      }
    } finally {
      malloc.free(name);
      calloc.free(pid);
    }
  }

  /// [web], the page's window, lies in the app window (it was made there: WebWindow.open). False when it does not; the
  /// caller then goes on with two windows.
  static bool adopt(int web) {
    final main = appWindow;
    if (web == 0 || main == 0) return false;
    _web = web;
    _main = main;
    return true;
  }

  /// The page is in a window of its own ([showPageOut]): has the viewer closed that?
  static void _watchPicker() {
    final out = _onPickerClosed;
    if (out == null || _isWindow(_web) != 0 && _sendMessage(_main, _wmPicker, 2, 0) == 0) return;
    _back();
    out();
  }

  /// Player or app menu on screen: the page steps aside (Flutter draws underneath it), and the keyboard with it.
  static void hidePage() {
    if (!embedded) return;
    _back();
    uncover();
    _showWindow(_web, _swHide);
    _moveKeyboard();
  }

  /// Back to the page, with the keyboard.
  static void showPage() {
    if (!embedded) return;
    _back();
    _sendMessage(_main, _wmFitPage, 0, 0);
    _showWindow(_web, _swShow);
    _moveKeyboard();
  }

  /// The page in a window of its own above the app's, which goes on playing: to pick another film. False = not possible.
  /// [onClosed]: the viewer closed it; the page is back by then.
  static bool showPageOut(String title, void Function() onClosed) {
    if (!embedded) return false;
    final window = _sendMessage(_main, _wmPicker, 1, 0);
    if (window == 0) return false;
    _onPickerClosed = onClosed;
    _picker = Timer.periodic(const Duration(milliseconds: 250), (_) => _watchPicker());
    final text = title.toNativeUtf16();
    _setWindowText(window, text);
    malloc.free(text);
    return true;
  }

  static void _back() {
    if (_onPickerClosed == null) return;
    _onPickerClosed = null;
    _picker?.cancel();
    _sendMessage(_main, _wmPicker, 0, 0);
  }

  /// The runner gives the keyboard to what the window shows now, the page or Flutter: kFocusContent in
  /// windows/runner/win32_window.h. Only the thread that owns the windows can do that, and the page takes it through
  /// WebView2, not through SetFocus.
  static void _moveKeyboard() => _postMessage(_main, 0x8000 + 71, 0, 0);

  // ---------------- full screen (Win32, like Chrome) ----------------
  // window_manager's setFullScreen leaves the title bar on a maximized window (the app opens maximized).

  static int _savedStyle = 0, _savedEx = 0;
  static bool _savedZoomed = false;
  static List<int>? _savedRect;
  static bool _full = false;

  static int _app() => _main != 0 ? _main : _find('FLUTTER_RUNNER_WIN32_WINDOW');

  static const _wsCaption = 0x00C00000, _wsThickFrame = 0x00040000, _wsMaximize = 0x01000000;
  static const _exEdges = 0x00000001 | 0x00000100 | 0x00000200 | 0x00020000; // dlgmodal, window, client, static edge

  static bool setFullScreen(bool on) {
    if (!Platform.isWindows) return false;
    final h = _app();
    if (h == 0 || on == _full) return h != 0;
    if (on) {
      _savedStyle = _getLong(h, _gwlStyle);
      _savedEx = _getLong(h, _gwlExStyle);
      _savedZoomed = _isZoomed(h) != 0;
      if (_savedZoomed) _showWindow(h, 9); // restore first: a maximized window keeps its frame
      final r = calloc<_Rect>();
      final mi = calloc<_MonitorInfo>()..ref.cbSize = sizeOf<_MonitorInfo>();
      try {
        _windowRect(h, r);
        _savedRect = [r.ref.left, r.ref.top, r.ref.right, r.ref.bottom];
        _setLong(h, _gwlStyle, _savedStyle & ~(_wsCaption | _wsThickFrame | _wsMaximize));
        _setLong(h, _gwlExStyle, _savedEx & ~_exEdges);
        _monitorInfo(_monitorFromWindow(h, 2), mi); // MONITOR_DEFAULTTONEAREST
        final m = mi.ref.rcMonitor;
        _setPos(h, 0, m.left, m.top, m.right - m.left, m.bottom - m.top, _swpNoZOrder | _swpFrameChanged);
      } finally {
        calloc.free(r);
        calloc.free(mi);
      }
    } else {
      // without the maximized bit: with it Windows takes the window for maximized already, and SW_MAXIMIZE below
      // would leave it at the size of the restored one
      _setLong(h, _gwlStyle, _savedStyle & ~_wsMaximize);
      _setLong(h, _gwlExStyle, _savedEx);
      final r = _savedRect;
      if (r != null) {
        _setPos(h, 0, r[0], r[1], r[2] - r[0], r[3] - r[1], _swpNoZOrder | _swpNoActivate | _swpFrameChanged);
      }
      if (_savedZoomed) _showWindow(h, 3); // SW_MAXIMIZE
    }
    _full = on;
    return true;
  }

  // Two-window fallback (embedding failed): the web window is minimized while the player plays.
  static void minimize() {
    if (embedded || !Platform.isWindows) return;
    final h = _find('WebviewWindow');
    if (h != 0) _showWindow(h, 6);
  }

  static void restore() {
    if (embedded || !Platform.isWindows) return;
    final h = _find('WebviewWindow');
    if (h != 0 && _isIconic(h) != 0) _showWindow(h, 9); // on a maximized window this would shrink it
  }
}
