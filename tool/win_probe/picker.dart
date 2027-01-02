// Xem nhiều ô on Windows (test branch only): the real app on a stand-in web page; a film is picked in the page's own
// window. Host side: host.py.
// ignore_for_file: avoid_print
import 'dart:async';
import 'dart:ffi' hide Size;
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/widgets.dart';
import 'package:window_manager/window_manager.dart';

import 'package:torbox_strm_player/main.dart' as app;
import 'package:torbox_strm_player/player/multi_view_screen.dart';
import 'package:torbox_strm_player/settings.dart';
import 'package:torbox_strm_player/util/log.dart';

const base = 'http://127.0.0.1:8765';
final _http = HttpClient();

Future<void> host(String path, [Map<String, String> q = const {}]) async {
  try {
    await (await (await _http.getUrl(Uri.parse('$base/$path').replace(queryParameters: q.isEmpty ? null : q))).close()).drain<void>();
  } catch (e) {
    print('PROBE host error $e');
  }
}

Future<void> log(String m) => host('log', {'m': '${DateTime.now().toUtc().toIso8601String().substring(11, 21)} $m'});
Future<void> wait(int ms) => Future<void>.delayed(Duration(milliseconds: ms));
Future<void> shot(String n) async {
  await wait(400);
  await host('shot', {'name': n});
}

Future<void> page(String cmd) => host('page', {'set': cmd});

Future<String> ask(String path, [Map<String, String> q = const {}]) async {
  final r = await (await _http.getUrl(Uri.parse('$base/$path').replace(queryParameters: q.isEmpty ? null : q))).close();
  return (await r.transform(const SystemEncoding().decoder).join()).trim();
}

final _u = DynamicLibrary.open('user32.dll');
final _client = _u.lookupFunction<Int32 Function(IntPtr, Pointer<Int32>), int Function(int, Pointer<Int32>)>('GetClientRect');
final _toScreen = _u.lookupFunction<Int32 Function(IntPtr, Pointer<Int32>), int Function(int, Pointer<Int32>)>('ClientToScreen');

/// Client area on the screen: left, top, width, height.
List<int> client(int h) {
  final r = calloc<Int32>(4), p = calloc<Int32>(2);
  _client(h, r);
  _toScreen(h, p);
  final v = [p[0], p[1], r[2], r[3]];
  calloc.free(r);
  calloc.free(p);
  return v;
}

/// The page fills [h] below [top], and is really drawn there: its red heading at the top, its blue box in the corner.
Future<void> drawn(String what, int h, int top) async {
  final c = client(h);
  await wait(500);
  final size = await ask('size'), head = await ask('pixel', {'x': '${c[0] + c[2] - 40}', 'y': '${c[1] + top + 8}'});
  final corner = await ask('pixel', {'x': '${c[0] + c[2] - 6}', 'y': '${c[1] + c[3] - 6}'});
  await check(what, size == '${c[2]}x${c[3] - top}' && head == '204 34 34' && corner == '34 102 204', 'vùng ${c[2]}x${c[3]}, trang $size, đầu [$head], góc [$corner]');
}
final _find = _u.lookupFunction<IntPtr Function(IntPtr, IntPtr, Pointer<Utf16>, Pointer<Utf16>), int Function(int, int, Pointer<Utf16>, Pointer<Utf16>)>('FindWindowExW');
final _visible = _u.lookupFunction<Int32 Function(IntPtr), int Function(int)>('IsWindowVisible');
final _rect = _u.lookupFunction<Int32 Function(IntPtr, Pointer<Int32>), int Function(int, Pointer<Int32>)>('GetWindowRect');
final _post = _u.lookupFunction<Int32 Function(IntPtr, Uint32, IntPtr, IntPtr), int Function(int, int, int, int)>('PostMessageW');
final _move = _u.lookupFunction<Int32 Function(IntPtr, Int32, Int32, Int32, Int32, Int32), int Function(int, int, int, int, int, int)>('MoveWindow');
final _key = _u.lookupFunction<Void Function(Uint8, Uint8, Uint32, IntPtr), void Function(int, int, int, int)>('keybd_event');
final _front = _u.lookupFunction<IntPtr Function(), int Function()>('GetForegroundWindow');

int find(String cls, [int parent = 0]) {
  final c = cls.toNativeUtf16();
  final h = _find(parent, 0, c, nullptr);
  malloc.free(c);
  return h;
}

int get picker => find('TORBOX_PICKER_WINDOW');
int get mainWindow => find('FLUTTER_RUNNER_WIN32_WINDOW');

String rect(int h) {
  final r = calloc<Int32>(4);
  _rect(h, r);
  final s = '${r[0]},${r[1]} ${r[2] - r[0]}x${r[3] - r[1]}';
  calloc.free(r);
  return s;
}

Future<void> key(int vk) async {
  _key(vk, 0, 0, 0);
  await wait(40);
  _key(vk, 0, 2, 0);
}

int bad = 0;
Future<void> check(String what, bool ok, [String more = '']) async {
  if (!ok) bad++;
  await log('${ok ? 'OK   ' : 'FAIL '} $what $more');
}

bool get multi {
  var found = false;
  void visit(Element e) {
    if (e.widget is MultiViewScreen) found = true;
    if (!found) e.visitChildren(visit);
  }

  WidgetsBinding.instance.rootElement?.visitChildren(visit);
  return found;
}

/// The page is in the app window / in the picker; -1 = nowhere.
String get where => find('WebviewWindow', mainWindow) != 0 ? 'app' : picker != 0 && find('WebviewWindow', picker) != 0 ? 'ngoài' : '?';
bool get out => picker != 0 && _visible(picker) != 0;

Future<void> until(bool Function() test, [int ms = 8000]) async {
  final sw = Stopwatch()..start();
  while (!test() && sw.elapsedMilliseconds < ms) {
    await wait(50);
  }
}

Future<void> openPicker(String n) async {
  await key(0x43); // C
  await until(() => out);
  await wait(1200);
  await check('$n: phím C mở cửa sổ chọn phim', out && where == 'ngoài', 'trang ở $where, ${rect(picker)}, đứng trước=${_front() == picker}');
}

Future<void> run() async {
  await until(() => find('WebviewWindow', mainWindow) != 0, 30000);
  for (var i = 0; i < 60 && (await ask('size')).isEmpty; i++) { // the window is there long before the page is
    await wait(500);
  }
  await wait(4000);
  await log('cửa sổ app ${rect(mainWindow)}');
  await drawn('trang nằm ngay dưới thanh tiêu đề', mainWindow, 32);
  final bar = client(mainWindow);
  final colour = await ask('pixel', {'x': '${bar[0] + 700}', 'y': '${bar[1] + 16}'});
  await check('thanh tiêu đề cùng màu nền trang', colour == '10 10 12', colour);
  await page('state');
  await shot('p1_trang');
  await page('multi');
  await until(() => multi, 10000);
  await wait(6000);
  await check('mở 4 ô', multi, 'app ${rect(mainWindow)}');
  await shot('p2_bon_o');

  await openPicker('lần 1');
  final first = rect(picker);
  await drawn('lần 1: trang vẽ đầy cửa sổ chọn phim', picker, 0);
  await key(0x58); // x: typed into the page
  await wait(300);
  await page('state');
  await wait(600);
  await shot('p3_cua_so');
  _post(picker, 0x10, 0, 0); // ✕
  await until(() => where == 'app');
  await wait(800);
  await check('✕: cửa sổ ẩn, trang về app, 4 ô vẫn đó', !out && where == 'app' && multi, 'đứng trước=${_front() == mainWindow}');
  await shot('p4_sau_khi_dong');

  await openPicker('lần 2');
  await check('mở lại đúng chỗ cũ', rect(picker) == first, rect(picker));
  _move(picker, 60, 40, 900, 620, 1);
  await wait(900);
  await page('state');
  await wait(600);
  await drawn('kéo nhỏ: trang theo cỡ mới', picker, 0);
  await shot('p5_thu_nho');
  await page('pick');
  await until(() => !out);
  await wait(3500);
  await check('▶ trong cửa sổ đó: phim vào ô, cửa sổ tự đóng', !out && where == 'app' && multi);
  await shot('p6_da_doi_phim');

  await openPicker('lần 3');
  await check('nhớ chỗ và cỡ người dùng kéo', rect(picker) == '60,40 900x620', rect(picker));
  _post(mainWindow, 0x112, 0xF020, 0); // app minimised with it
  await wait(1500);
  await log('thu nhỏ app: cửa sổ chọn phim hiện=$out');
  _post(mainWindow, 0x112, 0xF120, 0);
  await wait(1500);
  await check('mở lại app: cửa sổ chọn phim vẫn còn', out && where == 'ngoài');
  _post(picker, 0x10, 0, 0);
  await until(() => where == 'app');
  await wait(600);
  await key(0x1B); // Esc closes the tiles
  await until(() => !multi);
  await wait(2000);
  await check('đóng 4 ô: trang hiện lại đầy cửa sổ app', !multi && where == 'app' && _visible(find('WebviewWindow', mainWindow)) != 0);
  await drawn('trang về đúng chỗ dưới thanh tiêu đề', mainWindow, 32);
  await shot('p7_ve_trang');
  // the window restored, made smaller by its edge, and maximised again through the app's own buttons
  await windowManager.unmaximize();
  await wait(900);
  await drawn('cửa sổ thường: trang vừa khít', mainWindow, 32);
  await shot('p8_cua_so_thuong');
  await windowManager.setSize(const Size(900, 600));
  await wait(900);
  await drawn('thu nhỏ cửa sổ app: trang theo', mainWindow, 32);
  await windowManager.maximize();
  await wait(900);
  await drawn('phóng to lại', mainWindow, 32);

  await page('multi');
  await until(() => multi, 10000);
  await wait(3000);
  await openPicker('lần 4');
  await log('SUMMARY bad=$bad');
  try {
    final r = await _http.postUrl(Uri.parse('$base/app.log'));
    final data = await File(logFilePath).readAsBytes();
    r.contentLength = data.length;
    r.add(data);
    await (await r.close()).drain<void>();
  } catch (e) {
    await log('upload: $e');
  }
  if (bad == 0) await host('done');
  await wait(500);
  await windowManager.close(); // while a film is being picked
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await ServerStore.save(Uri.parse(base));
  await app.main();
  unawaited(run().catchError((Object e, StackTrace s) => log('FAILED $e\n$s')));
}
