// Bản đo riêng (không thuộc app): mở trình phát thật với libmpv thật, đo luồng / khung hình.
import 'dart:async';
import 'dart:convert';
import 'dart:ffi' hide Size;
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'dart:ui' show FrameTiming;

import 'package:ffi/ffi.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart' show NativePlayer;
import 'package:media_kit_video/media_kit_video.dart' show Video;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:window_manager/window_manager.dart';

import 'bridge.dart';
import 'download/downloads.dart';
import 'player/mpv_library.dart';
import 'player/multi_view_screen.dart';
import 'player/page_link.dart';
import 'player/playback_controller.dart';
import 'player/player_host.dart';
import 'player/player_screen.dart';
import 'player/player_settings.dart';
import 'player/subtitle_style.dart';
import 'player/tv_playback_prefs.dart';
import 'player/player_settings_screen.dart';
import 'player/widgets/subtitle_style_sheet.dart';
import 'player/widgets/progress_bar.dart';
import 'player/widgets/track_sheets.dart';
import 'theme.dart';
import 'util/tv_mode.dart';

final nav = GlobalKey<NavigatorState>();
final frames = <FrameTiming>[];
final out = <String, Object?>{};

int _pid = pid;

/// In ra, và ghi vào file (Windows: app cửa sổ không phải lúc nào cũng có đầu ra).
void say(String line) {
  final log = Platform.environment['BENCH_LOG'];
  if (log != null) File(log).writeAsStringSync('$line\n', mode: FileMode.append);
  stdout.writeln(line);
}

/// Windows: từng luồng của tiến trình (tên luồng, không có tên thì tên file .dll đã mở nó) và cả tiến trình, tính bằng ns.
Map<String, int> _winThreads() {
  final k = DynamicLibrary.open('kernel32.dll'), nt = DynamicLibrary.open('ntdll.dll');
  final t = calloc<Uint64>(4), e = calloc<Uint32>(8), p = calloc<IntPtr>(2), name = calloc<Uint16>(600);
  final times = k.lookupFunction<
    Int32 Function(IntPtr, Pointer<Uint64>, Pointer<Uint64>, Pointer<Uint64>, Pointer<Uint64>),
    int Function(int, Pointer<Uint64>, Pointer<Uint64>, Pointer<Uint64>, Pointer<Uint64>)
  >('GetThreadTimes');
  final whole = k.lookupFunction<
    Int32 Function(IntPtr, Pointer<Uint64>, Pointer<Uint64>, Pointer<Uint64>, Pointer<Uint64>),
    int Function(int, Pointer<Uint64>, Pointer<Uint64>, Pointer<Uint64>, Pointer<Uint64>)
  >('GetProcessTimes');
  int id(String fn) => k.lookupFunction<Uint32 Function(), int Function()>(fn)();
  final open = k.lookupFunction<IntPtr Function(Uint32, Int32, Uint32), int Function(int, int, int)>('OpenThread');
  final close = k.lookupFunction<Int32 Function(IntPtr), int Function(int)>('CloseHandle');
  final desc = k.lookupFunction<Int32 Function(IntPtr, Pointer<IntPtr>), int Function(int, Pointer<IntPtr>)>('GetThreadDescription');
  final query = nt.lookupFunction<Int32 Function(IntPtr, Int32, Pointer<IntPtr>, Uint32, Pointer<Uint32>), int Function(int, int, Pointer<IntPtr>, int, Pointer<Uint32>)>('NtQueryInformationThread');
  final module = k.lookupFunction<Int32 Function(Uint32, IntPtr, Pointer<IntPtr>), int Function(int, int, Pointer<IntPtr>)>('GetModuleHandleExW');
  final file = k.lookupFunction<Uint32 Function(IntPtr, Pointer<Uint16>, Uint32), int Function(int, Pointer<Uint16>, int)>('GetModuleFileNameW');
  final me = id('GetCurrentProcessId'), self = id('GetCurrentThreadId');
  final snap = k.lookupFunction<IntPtr Function(Uint32, Uint32), int Function(int, int)>('CreateToolhelp32Snapshot')(4, 0);
  final next = k.lookupFunction<Int32 Function(IntPtr, Pointer<Uint32>), int Function(int, Pointer<Uint32>)>('Thread32Next');
  final r = <String, int>{};
  e[0] = 28;
  var more = k.lookupFunction<Int32 Function(IntPtr, Pointer<Uint32>), int Function(int, Pointer<Uint32>)>('Thread32First')(snap, e);
  while (more != 0) {
    if (e[3] == me) {
      final h = open(0x40, 0, e[2]);
      if (h != 0) {
        var n = '?';
        if (e[2] == self) {
          n = 'MAIN';
        } else {
          p[0] = 0;
          if (desc(h, p) >= 0 && p[0] != 0) n = Pointer<Utf16>.fromAddress(p[0]).toDartString();
          if (n.isEmpty || n == '?') {
            p[0] = p[1] = 0;
            if (query(h, 9, p, 8, nullptr) >= 0 && module(6, p[0], p + 1) != 0) {
              final len = file(p[1], name, 599);
              n = String.fromCharCodes([for (var i = 0; i < len; i++) name[i]]).split(r'\').last;
            }
          }
        }
        if (times(h, t, t + 1, t + 2, t + 3) != 0) r[n] = (r[n] ?? 0) + (t[2] + t[3]) * 100;
        close(h);
      }
    }
    e[0] = 28;
    more = next(snap, e);
  }
  close(snap);
  if (whole(-1, t, t + 1, t + 2, t + 3) != 0) r['TIENTRINH'] = (t[2] + t[3]) * 100;
  for (final x in <Pointer>[t, e, p, name]) {
    calloc.free(x);
  }
  return r;
}

/// tên luồng → ns đã chạy trên CPU
Map<String, int> threads() {
  if (Platform.isWindows) return _winThreads();
  final m = <String, int>{};
  for (final d in Directory('/proc/self/task').listSync()) {
    try {
      final tid = d.path.split('/').last;
      final name = tid == '$_pid' ? 'MAIN' : File('${d.path}/comm').readAsStringSync().trim();
      final ns = int.parse(File('${d.path}/schedstat').readAsStringSync().split(' ').first);
      m[name] = (m[name] ?? 0) + ns;
    } catch (_) {}
  }
  return m;
}

double rssMb() => ProcessInfo.currentRss / 1048576;

double pct(List<int> v, double p) {
  if (v.isEmpty) return 0;
  v.sort();
  return v[((v.length - 1) * p).round()] / 1000;
}

Future<void> window(String name, Duration d, {Future<void> Function()? during}) async {
  await Future<void>.delayed(const Duration(milliseconds: 300));
  frames.clear();
  final a = threads();
  final sw = Stopwatch()..start();
  final job = during?.call();
  await Future<void>.delayed(d);
  await job;
  final ms = sw.elapsedMilliseconds;
  final b = threads();
  // khung hình được báo theo lô
  await Future<void>.delayed(const Duration(milliseconds: 1200));
  final f = [...frames];
  final build = [for (final x in f) x.buildDuration.inMicroseconds], raster = [for (final x in f) x.rasterDuration.inMicroseconds];
  final cpu = <String, double>{};
  for (final e in b.entries) {
    final v = (e.value - (a[e.key] ?? 0)) / 1e4 / ms; // % của một nhân
    if (v >= 0.05) cpu[e.key] = double.parse(v.toStringAsFixed(2));
  }
  final double total = cpu.remove('TIENTRINH') ?? cpu.values.fold<double>(0, (x, y) => x + y);
  if (Platform.isWindows) cpu['khac'] = double.parse((total - (cpu['MAIN'] ?? 0)).toStringAsFixed(2));
  final r = {
    'ms': ms,
    'frames': f.length,
    'fps': double.parse((f.length * 1000 / ms).toStringAsFixed(2)),
    'build_sum_ms': double.parse((build.fold(0, (x, y) => x + y) / 1000).toStringAsFixed(2)),
    'build_p50': pct(build, .5), 'build_p90': pct(build, .9), 'build_max': pct(build, 1),
    'raster_p50': pct(raster, .5), 'raster_p90': pct(raster, .9), 'raster_max': pct(raster, 1),
    'cpu_total': double.parse(total.toStringAsFixed(1)),
    'cpu': cpu,
    'rss': rssMb().round(),
  };
  out[name] = r;
  say('BENCH ${jsonEncode({name: r})}');
}

/// Windows: màn hình thật có màu của phim thử ở giữa cửa sổ không (đen / xám = chưa có hình).
bool colourful() {
  if (!Platform.isWindows) return true;
  final user = DynamicLibrary.open('user32.dll'), gdi = DynamicLibrary.open('gdi32.dll');
  final dc = user.lookupFunction<IntPtr Function(IntPtr), int Function(int)>('GetDC')(0);
  final w = user.lookupFunction<Int32 Function(Int32), int Function(int)>('GetSystemMetrics');
  final px = gdi.lookupFunction<Uint32 Function(IntPtr, Int32, Int32), int Function(int, int, int)>('GetPixel');
  var n = 0;
  for (final f in [.3, .4, .5, .6, .7]) {
    for (final g in [.35, .5, .6]) {
      final v = px(dc, (w(0) * f).round(), (w(1) * g).round());
      final r = v & 255, gr = v >> 8 & 255, b = v >> 16 & 255;
      if ([r, gr, b].reduce((a, b) => a > b ? a : b) - [r, gr, b].reduce((a, b) => a < b ? a : b) > 90) n++;
    }
  }
  user.lookupFunction<Int32 Function(IntPtr, IntPtr), int Function(int, int)>('ReleaseDC')(0, dc);
  return n >= 5;
}

/// Mọi hình đang có trên màn.
List<Video> videos() {
  final r = <Video>[];
  void visit(Element e) {
    if (e.widget case final Video v) r.add(v);
    e.visitChildren(visit);
  }

  WidgetsBinding.instance.rootElement!.visitChildren(visit);
  return r;
}

/// Chỗ của widget đầu tiên khớp, trên màn hình.
Rect? rectOf(bool Function(Widget) match, {int index = 0}) {
  Rect? found;
  var n = 0;
  void visit(Element e) {
    if (found != null) return;
    if (match(e.widget) && n++ == index) {
      final box = e.findRenderObject() as RenderBox;
      found = box.localToGlobal(Offset.zero) & box.size;
      return;
    }
    e.visitChildren(visit);
  }

  WidgetsBinding.instance.rootElement!.visitChildren(visit);
  return found;
}

/// Kéo một ngón từ [a] tới [b] trong [steps] nhịp 16 ms rồi thả (hoặc huỷ).
Future<void> dragAlong(Offset a, Offset b, int steps, {bool cancel = false}) async {
  final g = GestureBinding.instance;
  g.handlePointerEvent(PointerDownEvent(pointer: 77, position: a, kind: PointerDeviceKind.touch));
  var at = a;
  for (var i = 1; i <= steps; i++) {
    final next = Offset.lerp(a, b, i / steps)!;
    g.handlePointerEvent(PointerMoveEvent(pointer: 77, position: next, delta: next - at, kind: PointerDeviceKind.touch));
    at = next;
    await pause(16);
  }
  g.handlePointerEvent(cancel ? PointerCancelEvent(pointer: 77, position: at, kind: PointerDeviceKind.touch) : PointerUpEvent(pointer: 77, position: at, kind: PointerDeviceKind.touch));
}

/// Cài đặt của một người dùng lâu: độ lệch phụ đề, màu theo bộ, rãnh tiếng theo bộ.
Future<void> fillPrefs() async {
  final p = await SharedPreferences.getInstance();
  await p.setString('subtitle_shifts', jsonEncode({for (var i = 0; i < 400; i++) '${'a1b2c3d4' * 4}$i\nin:vi|Tiếng Việt|$i': [1, i * 10]}));
  await p.setStringList('picture_order', [for (var i = 0; i < 300; i++) 'bo-phim-so-$i-dai-dai']);
  await p.setString('bench_fill', 'x' * 60000);
}

Future<void> diskBench() async {
  await fillPrefs();
  final t = <double>[];
  for (var i = 0; i < 21; i++) {
    PlayerSettings.autoNext = !PlayerSettings.autoNext;
    final sw = Stopwatch()..start();
    await PlayerSettings.save();
    t.add(sw.elapsedMicroseconds / 1000);
    await pause(30);
  }
  final first = t.first;
  t.sort();
  say('BENCH-DISK một công tắc: giữa ${t[10]} ms, lớn nhất ${t.last} ms, lần đầu $first ms');
}

void hover(Offset at) {
  GestureBinding.instance.handlePointerEvent(PointerHoverEvent(position: at, kind: PointerDeviceKind.mouse));
}

void leave() => GestureBinding.instance.handlePointerEvent(const PointerRemovedEvent(kind: PointerDeviceKind.mouse));

Future<void> pause(int ms) => Future<void>.delayed(Duration(milliseconds: ms));

class Home extends StatelessWidget {
  const Home({super.key});
  @override
  Widget build(BuildContext context) => const Scaffold(body: Center(child: Text('đo')));
}

PlayRequest film(String file, {int n = 1}) => PlayRequest(
  queue: [for (var i = 0; i < n; i++) QueueItem(key: 'bench-film-$i', url: Uri.file(file), title: 'Phim đo số $i')],
  index: 0,
  start: Duration.zero,
);

PageLink page(StreamController<Object> incoming) => PageLink(
  incoming: incoming.stream,
  send: (m) async {
    if (m['type'] == 'subs') {
      Timer.run(() => incoming.add(SubtitleList(
        key: m['key'] as String,
        languages: const ['vi', 'en'],
        translateTarget: 'vi',
        list: [
          for (var i = 0; i < 150; i++)
            ServerSubtitle(id: 's$i', label: 'Ban.Phat.Hanh.Rat.Dai.S01E0$i.1080p.WEB-DL.DDP5.1.H.264-NHOM', language: i.isEven ? 'vi' : 'en', source: ['addon', 'aiostreams', 'upload'][i % 3]),
        ],
      )));
    }
  },
);

Future<PlaybackController> open(String file) async {
  final remote = PlayerRemote();
  final incoming = StreamController<Object>.broadcast();
  unawaited(nav.currentState!.push(playerRoute(() => PlayerScreen(
    request: film(file),
    page: page(incoming),
    remote: remote,
    onProgress: (_, _, _) {},
    onClosed: (_) {},
  ))));
  for (var i = 0; i < 400; i++) {
    await pause(50);
    final c = remote.controller;
    if (c != null && c.initialized && !c.opening.value && c.player.state.position > const Duration(milliseconds: 300)) return c;
  }
  throw StateError('phim không chạy');
}

/// Đổi nội dung của trang đo; khung dựng nội dung mới là khung cần đo.
final micro = ValueNotifier<Widget?>(null);

Future<void> microBench() async {
  await (FontLoader('BeVN')..addFont(rootBundle.load('assets/fonts/BeVietnamPro-SemiBold.ttf'))).load();
  Widget list(int n, Widget Function(int) one) => Column(children: [for (var i = 0; i < n; i++) one(i)]);
  final cases = <String, Widget Function()>{
    'rong': () => const SizedBox(),
    'chu20': () => list(20, (i) => Text('Ban.Phat.Hanh.Rat.Dai.S01E0$i.1080p.WEB-DL.DDP5.1.H.264-NHOM', maxLines: 1, overflow: TextOverflow.ellipsis)),
    // Rubik thiếu 48 chữ tiếng Việt: chữ thiếu do hệ điều hành chọn phông khác
    'viet20': () => list(20, (i) => Text('Phụ đề đã chọn: Tiếng Việt, được tải về từ máy chủ $i', maxLines: 1, overflow: TextOverflow.ellipsis)),
    'viet20_khongthieu': () => list(20, (i) => Text('Phu đê đa chon: Tiêng Viêt, đuoc tai vê tu máy chu $i', maxLines: 1, overflow: TextOverflow.ellipsis)),
    'viet20_kephong': () => list(20, (i) => Text('Phụ đề đã chọn: Tiếng Việt, được tải về từ máy chủ $i', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontFamilyFallback: [Platform.isWindows ? 'Segoe UI' : 'DejaVu Sans']))),
    'viet20_phonghe': () => list(20, (i) => Text('Phụ đề đã chọn: Tiếng Việt, được tải về từ máy chủ $i', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontFamily: Platform.isWindows ? 'Segoe UI' : 'DejaVu Sans'))),
    'viet20_bevn': () => list(20, (i) => Text('Phụ đề đã chọn: Tiếng Việt, được tải về từ máy chủ $i', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontFamily: 'BeVN'))),
    'dam20': () => list(20, (i) => Text('Ban.Phat.Hanh $i', style: const TextStyle(fontWeight: FontWeight.w500))),
    'listtile20': () => list(20, (i) => ListTile(
      dense: true, visualDensity: VisualDensity.compact, minLeadingWidth: 20, contentPadding: const EdgeInsets.symmetric(horizontal: 12),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)), leading: const Icon(Icons.circle_outlined, size: 20),
      title: Text('Ban.Phat.Hanh.Rat.Dai.S01E0$i.1080p.WEB-DL.DDP5.1.H.264-NHOM', maxLines: 1, overflow: TextOverflow.ellipsis), onTap: () {})),
    'inkrow20': () => list(20, (i) => InkWell(
      borderRadius: BorderRadius.circular(10), onTap: () {},
      child: SizedBox(height: 40, child: Padding(padding: const EdgeInsets.symmetric(horizontal: 12), child: Row(children: [
        const Icon(Icons.circle_outlined, size: 20), const SizedBox(width: 12),
        Expanded(child: Text('Ban.Phat.Hanh.Rat.Dai.S01E0$i.1080p.WEB-DL.DDP5.1.H.264-NHOM', maxLines: 1, overflow: TextOverflow.ellipsis)),
      ]))))),
    'chip8': () => Wrap(children: [for (var i = 0; i < 8; i++) ChoiceChip(label: Text('Nhãn $i'), selected: i == 1, onSelected: (_) {})]),
    'iconbutton10': () => Row(children: [for (var i = 0; i < 10; i++) IconButton(tooltip: 'nút $i', onPressed: () {}, icon: const Icon(Icons.play_arrow))]),
    'iconbutton10_khongtip': () => Row(children: [for (var i = 0; i < 10; i++) IconButton(onPressed: () {}, icon: const Icon(Icons.play_arrow))]),
    'slider3': () => list(3, (i) => Slider(value: .5, onChanged: (_) {})),
    'switch10': () => list(10, (i) => SwitchListTile(title: Text('Công tắc $i'), subtitle: const Text('Mô tả dài một dòng cho công tắc này'), value: i.isEven, onChanged: (_) {})),
  };
  unawaited(nav.currentState!.push(MaterialPageRoute<void>(builder: (_) => Scaffold(body: SingleChildScrollView(child: ValueListenableBuilder<Widget?>(valueListenable: micro, builder: (_, w, _) => w ?? const SizedBox()))))));
  await pause(1500);
  final res = <String, List<double>>{};
  for (var round = 0; round < 6; round++) {
    for (final e in cases.entries) {
      micro.value = const SizedBox();
      await pause(250);
      await WidgetsBinding.instance.endOfFrame;
      await pause(1100);
      frames.clear();
      micro.value = e.value();
      await pause(1300);
      if (frames.isNotEmpty) (res[e.key] ??= []).add(frames.map((f) => f.buildDuration.inMicroseconds).reduce((a, b) => a > b ? a : b) / 1000);
    }
  }
  for (final e in res.entries) {
    final v = [...e.value]..sort();
    say('BENCH-MICRO ${e.key}: giữa ${v[v.length ~/ 2]} ms, lần đầu ${e.value.first} ms');
  }
  // phông do hệ điều hành chọn có đúng là phông kê sẵn không
  final key = GlobalKey();
  Future<List<int>> shot(String text, TextStyle st, [String? file]) async {
    micro.value = RepaintBoundary(key: key, child: ColoredBox(color: Colors.black, child: Text(text, style: st)));
    await pause(500);
    final img = await (key.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage(pixelRatio: 2);
    final to = Platform.environment['BENCH_OUT'];
    if (file != null && to != null) {
      File('$to.$file.png').writeAsBytesSync((await img.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List());
    }
    return (await img.toByteData())!.buffer.asUint8List();
  }

  for (final text in ['Phụ đề ơưƠƯ ạảẩẫậằẳẵắặ ẻẽẹềểễếệ ỉịỏọồổỗốộờởỡớợ ủụừửữứự ỷỹỵ ₫', 'a → b ✓ đúng bản', '▶ ◀', '▦ ⬇ ⋯ − ‹ › ☰', 'Hạng ★ ☆ ♥ ● ■', '花木兰 字幕', 'ゼロから 始める', '한국어 자막', 'ภาษาไทย', 'Русский Ελληνικά עברית العربية', '🎬 🔨', '× ÷ ≥ ≤ ½ ² °']) {
    for (final w in const [FontWeight.w400, FontWeight.w600]) {
      final auto = await shot(text, TextStyle(fontSize: 20, fontWeight: w));
      final f = Platform.isWindows ? 'Segoe UI' : 'DejaVu Sans';
      final b = await shot(text, TextStyle(fontSize: 20, fontWeight: w, fontFamilyFallback: [f]));
      var diff = b.length == auto.length ? 0 : -1;
      if (diff == 0) {
        for (var i = 0; i < b.length; i++) {
          if (b[i] != auto[i]) diff++;
        }
      }
      say('BENCH-PHONG kê $f, w${w.value}: "$text" ${diff == 0 ? 'giống hệt' : diff < 0 ? 'KHÁC CỠ' : 'KHÁC $diff byte'}');
    }
  }
  const sample = 'Kết thúc lúc 23:45 · Phụ đề: Tiếng Việt · Đổi bản / nguồn phát · Được tải về từ máy chủ';
  await shot(sample, const TextStyle(fontSize: 22), 'rubik');
  await shot(sample, const TextStyle(fontSize: 22, fontFamily: 'BeVN'), 'bevn');
  nav.currentState!.pop();
  await pause(600);
}

Future<void> run(List<String> scenes, String file) async {
  await pause(2500);
  if (scenes.contains('micro')) await microBench();
  if (scenes.contains('disk')) await diskBench();
  if (scenes.contains('idle')) await window('idle', const Duration(seconds: 10));
  final size = MediaQuery.sizeOf(nav.currentContext!);
  final mid = Offset(size.width / 2, size.height * .4);
  say('BENCH-SIZE $size ${MediaQuery.devicePixelRatioOf(nav.currentContext!)}');
  if (scenes.contains('open')) {
    await window('open', const Duration(milliseconds: 100), during: () async {
      for (var i = 0; i < 6; i++) {
        final t = Stopwatch()..start();
        await open(file);
        final ms = t.elapsedMilliseconds;
        t.reset();
        await PlayerScreen.closeOpen();
        say('BENCH-OPEN $ms ms, đóng ${t.elapsedMilliseconds} ms');
        await pause(900);
      }
    });
    // link nhận kết nối rồi im lặng: bấm thoát lúc phim chưa lên
    final dead = await ServerSocket.bind('127.0.0.1', 0);
    dead.listen((_) {});
    for (var i = 0; i < 3; i++) {
      unawaited(nav.currentState!.push(playerRoute(() => PlayerScreen(
        request: PlayRequest(queue: [QueueItem(key: 'bench-chet-$i', url: Uri.parse('http://127.0.0.1:${dead.port}/x$i.mkv'), title: 'Link im lặng')], index: 0, start: Duration.zero),
        onProgress: (_, _, _) {},
        onClosed: (_) {},
      ))));
      await pause(2500);
      final t = Stopwatch()..start();
      await PlayerScreen.closeOpen();
      say('BENCH-CLOSE-DEAD ${t.elapsedMilliseconds} ms');
      t.reset();
      await open(file);
      say('BENCH-OPEN-AFTER-DEAD ${t.elapsedMilliseconds} ms');
      await PlayerScreen.closeOpen();
      await pause(900);
    }
    await dead.close();
  }
  // lần đầu mở từng bảng trong một lần chạy app
  if (scenes.contains('lan1')) {
    final c = await open(file);
    await pause(6500);
    Future<void> first(String name, Future<Object?> Function() show) async {
      frames.clear();
      unawaited(show());
      await pause(1000);
      await pause(1100);
      final f = [...frames];
      nav.currentState!.pop();
      await pause(800);
      if (f.isEmpty) return;
      double most(Duration Function(FrameTiming) of) => f.map((x) => of(x).inMicroseconds).reduce((a, b) => a > b ? a : b) / 1000;
      say('BENCH-LAN $name: khung nặng nhất dựng ${most((x) => x.buildDuration)} ms, vẽ ${most((x) => x.rasterDuration)} ms, tổng dựng ${(f.fold(0, (a, x) => a + x.buildDuration.inMicroseconds) / 1000).toStringAsFixed(1)} ms');
    }

    final ctx = nav.currentContext!;
    await first('phụ đề', () => showSubtitleSheet(ctx, c));
    await first('âm thanh', () => showAudioSheet(ctx, c.player, c.active));
    await first('kiểu chữ', () => showSubtitleStyleSheet(ctx, c.player));
    await first('cài đặt', () => PlayerSettingsScreen.open(ctx, player: c.player));
    await first('phụ đề lần hai', () => showSubtitleSheet(ctx, c));
    await PlayerScreen.closeOpen();
    await pause(1000);
  }
  // vào / ra toàn màn hình lúc đang phát
  if (scenes.contains('full')) {
    final c = await open(file);
    await pause(5000);
    for (var i = 0; i < 16; i++) {
      hover(Offset(size.width * .4 + i, size.height * .4));
      await pause(400);
      IconButton? b;
      void find(Element e) {
        if (e.widget case final IconButton x when x.tooltip?.contains('oàn màn hình') ?? false) b = x;
        e.visitChildren(find);
      }

      WidgetsBinding.instance.rootElement!.visitChildren(find);
      if (b == null) {
        say('BENCH-FULL không thấy nút');
        break;
      }
      final t = Stopwatch()..start();
      b!.onPressed!();
      int? gone, back, seen;
      while (t.elapsedMilliseconds < 3000 && seen == null) {
        final there = videos().isNotEmpty;
        if (!there) gone ??= t.elapsedMilliseconds;
        if (there && gone != null) back ??= t.elapsedMilliseconds;
        if (back != null && colourful()) seen = t.elapsedMilliseconds;
        await pause(3);
      }
      say('BENCH-FULL ${i.isEven ? 'vào' : 'ra '}: hình rời $gone ms, về $back ms, thấy trên màn hình ${seen ?? 'KHÔNG'} ms, cỡ ${WidgetsBinding.instance.platformDispatcher.implicitView!.physicalSize}');
      await pause(900);
    }
    final at = c.player.state.position;
    await pause(2000);
    say('BENCH-FULL sau cùng: phim đi thêm ${(c.player.state.position - at).inMilliseconds} ms trong 2000, có hình ${colourful()}');
    leave();
    await PlayerScreen.closeOpen();
    await pause(1000);
  }
  // thu nhỏ cửa sổ lúc đang phát
  if (scenes.contains('mini')) {
    final c = await open(file);
    await pause(5500);
    say('BENCH-MINI lúc đầu: có hình ${colourful()} vid=${await c.prop('vid')} hwdec=${await c.prop('hwdec-current')}');
    await window('truoc_thu_nho', const Duration(seconds: 8));
    for (var i = 0; i < 4; i++) {
      await windowManager.minimize();
      await pause(6500);
      say('BENCH-MINI đã thu nhỏ: ${WidgetsBinding.instance.lifecycleState} vid=${await c.prop('vid')}');
      if (i < 2) await window('thu_nho', const Duration(seconds: 8));
      if (i == 3) await c.player.pause();
      await pause(300);
      final from = c.player.state.position, t = Stopwatch()..start();
      await windowManager.restore();
      int? back;
      while (t.elapsedMilliseconds < 4000) {
        if (colourful()) {
          back = t.elapsedMilliseconds;
          break;
        }
        await pause(10);
      }
      await pause(2000);
      final gone = (c.player.state.position - from).inMilliseconds, wall = t.elapsedMilliseconds;
      say('BENCH-MINI mở lại${i == 3 ? ' lúc đang dừng' : ''}: hình về sau ${back ?? 'KHÔNG VỀ'} ms, còn hình sau đó ${colourful()}, tiếng đi được $gone ms trong $wall ms, vid=${await c.prop('vid')} ${c.player.state.width}x${c.player.state.height}');
      if (i == 3) await c.player.play();
      await pause(1500);
    }
    await PlayerScreen.closeOpen();
    await pause(1000);
  }
  if (scenes.contains('mini4')) {
    unawaited(nav.currentState!.push(MaterialPageRoute<void>(builder: (_) => MultiViewScreen(
      items: [for (var i = 0; i < 4; i++) QueueItem(key: 'bench-m-$i', url: Uri.file(file), title: 'Ô $i')],
      onProgress: (_, _, _) {},
      onClosed: (_) {},
    ))));
    await pause(6000);
    say('BENCH-MINI 4 ô, lúc đầu: có hình ${colourful()}');
    await window('o4_truoc', const Duration(seconds: 8));
    for (var i = 0; i < 2; i++) {
      await windowManager.minimize();
      await pause(6500);
      await window('o4_thu_nho', const Duration(seconds: 8));
      final t = Stopwatch()..start();
      await windowManager.restore();
      while (t.elapsedMilliseconds < 4000 && !colourful()) {
        await pause(10);
      }
      say('BENCH-MINI 4 ô mở lại: hình ${colourful() ? 'về sau ${t.elapsedMilliseconds} ms' : 'KHÔNG VỀ'}');
      await pause(2500);
      say('BENCH-MINI 4 ô sau đó: có hình ${colourful()}');
    }
    nav.currentState!.pop();
    await pause(2500);
  }
  // tải một phim trong lúc app đang mở
  final url = Platform.environment['BENCH_DL'];
  if (scenes.contains('tai') && url != null) {
    final dl = Downloads.instance;
    for (var i = 0; i < 3; i++) {
      await dl.add(id: '$i' * 32, url: Uri.parse(url), title: 'Phim tải $i', fileName: 'a.mkv');
      final t = Stopwatch()..start();
      await pause(700);
      await window('tai', const Duration(seconds: 6));
      for (var k = 0; k < 600 && dl.items.first.state != DownloadState.done && dl.items.first.state != DownloadState.error; k++) {
        await pause(100);
      }
      final it = dl.items.first;
      say('BENCH-TAI ${it.state.name} ${(it.received / 1048576 / t.elapsedMilliseconds * 1000).toStringAsFixed(0)} MB/s ${it.error}');
      await dl.remove(it);
    }
  }
  if (scenes.any(const {'hidden', 'shown', 'paused', 'toggle', 'sheet', 'drag'}.contains)) {
    final c = await open(file);
    var ticks = 0;
    final sub = c.player.stream.position.listen((_) => ticks++);
    await pause(5500); // nút tự ẩn sau 4 giây
    if (scenes.contains('hidden')) {
      ticks = 0;
      await window('hidden', const Duration(seconds: 20));
      say('BENCH-TICKS ${ticks / 21.5}');
    }
    unawaited(sub.cancel());
    if (scenes.contains('shown')) {
      var n = 0;
      hover(mid);
      await pause(800);
      final t = Timer.periodic(const Duration(seconds: 1), (_) => hover(mid + Offset((++n).isEven ? 1 : 0, 0)));
      await window('shown', const Duration(seconds: 20));
      t.cancel();
      await pause(5000);
    }
    if (scenes.contains('toggle')) {
      await window('toggle', const Duration(milliseconds: 100), during: () async {
        for (var i = 0; i < 10; i++) {
          hover(mid);
          await pause(700);
          leave();
          await pause(700);
        }
      });
    }
    if (scenes.contains('drag')) {
      hover(mid);
      await pause(600);
      final bar = rectOf((w) => w is PlayerProgressBar)!;
      await window('drag', const Duration(milliseconds: 100), during: () => dragAlong(bar.centerLeft + const Offset(100, 0), bar.centerLeft + const Offset(700, 0), 120, cancel: true));
      await pause(500);
    }
    if (scenes.contains('sheet')) {
      hover(mid);
      await pause(600);
      await window('sheet', const Duration(milliseconds: 100), during: () async {
        for (var i = 0; i < 8; i++) {
          unawaited(showSubtitleSheet(nav.currentContext!, c));
          await pause(900);
          nav.currentState!.pop();
          await pause(600);
        }
      });
    }
    if (scenes.contains('more')) {
      hover(mid);
      await pause(600);
      await window('settings', const Duration(milliseconds: 100), during: () async {
        for (var i = 0; i < 6; i++) {
          unawaited(PlayerSettingsScreen.open(nav.currentContext!, player: c.player));
          await pause(900);
          nav.currentState!.pop();
          await pause(700);
        }
      });
      await fillPrefs();
      unawaited(showSubtitleStyleSheet(nav.currentContext!, c.player));
      await pause(1000);
      final slider = rectOf((w) => w is Slider, index: 1) ?? rectOf((w) => w is Slider)!;
      await window('style_drag', const Duration(milliseconds: 100), during: () => dragAlong(slider.centerLeft + const Offset(40, 0), slider.centerRight - const Offset(40, 0), 120));
      nav.currentState!.pop();
      await pause(700);
      await window('style', const Duration(milliseconds: 100), during: () async {
        for (var i = 0; i < 6; i++) {
          unawaited(showSubtitleStyleSheet(nav.currentContext!, c.player));
          await pause(900);
          nav.currentState!.pop();
          await pause(700);
        }
      });
    }
    if (scenes.contains('paused')) {
      hover(mid);
      await c.player.pause();
      await pause(2000);
      await window('paused', const Duration(seconds: 10));
      await c.player.play();
    }
    await PlayerScreen.closeOpen();
    await pause(1500);
  }
  if (scenes.contains('after')) await window('after', const Duration(seconds: 10));
  // xem 4 ô: cùng một tiến trình, đổi độ lệch pha giữa các phim
  if (scenes.contains('pha')) {
    final incoming = StreamController<Object>.broadcast();
    unawaited(nav.currentState!.push(MaterialPageRoute<void>(builder: (_) => MultiViewScreen(
      items: [for (var i = 0; i < 4; i++) QueueItem(key: 'bench-p-$i', url: Uri.file(file), title: 'Ô $i')],
      page: page(incoming),
      onProgress: (_, _, _) {},
      onClosed: (_) {},
    ))));
    await pause(5000);
    final rnd = math.Random(7);
    for (var k = 0; k < 9; k++) {
      if (k > 0) {
        for (final v in videos()) {
          await v.controller.player.pause();
        }
        await pause(400);
        for (final v in videos()) {
          await v.controller.player.play();
          await pause(k == 1 ? 0 : 5 + rnd.nextInt(45));
        }
        await pause(800);
      }
      await window('pha$k', const Duration(seconds: 6));
    }
    for (final v in videos()) {
      await v.controller.player.pause();
    }
    await pause(4000);
    await window('bon_o_dung', const Duration(seconds: 8));
    nav.currentState!.pop();
    await pause(3000);
  }
  // xem 4 ô, phim to hơn ô
  if (scenes.contains('o4')) {
    final big = Platform.environment['BENCH_BIG'] ?? file;
    final incoming = StreamController<Object>.broadcast();
    unawaited(nav.currentState!.push(MaterialPageRoute<void>(builder: (_) => MultiViewScreen(
      items: [for (var i = 0; i < 4; i++) QueueItem(key: 'bench-q-$i', url: Uri.file(big), title: 'Ô $i')],
      page: page(incoming),
      onProgress: (_, _, _) {},
      onClosed: (_) {},
    ))));
    await pause(6000);
    Future<String> tiles() async {
      final s = StringBuffer();
      for (final v in videos()) {
        final n = v.controller.player.platform! as NativePlayer;
        for (final p in ['estimated-frame-number', 'frame-drop-count', 'decoder-frame-drop-count', 'dwidth', 'dheight']) {
          s.write('${await n.getProperty(p)} ');
        }
        final r = v.controller.rect.value;
        s.write('vẽ ${r?.width.round()}x${r?.height.round()} | ');
      }
      return '$s';
    }

    say('BENCH-TILES đầu: có hình ${colourful()} ${await tiles()}');
    await window('o4', const Duration(seconds: 12));
    say('BENCH-TILES cuối: ${await tiles()}');
    final g = GestureBinding.instance;
    Future<void> doubleClick(Offset at) async {
      for (var i = 0; i < 2; i++) {
        g.handlePointerEvent(PointerDownEvent(pointer: 90 + i, position: at, kind: PointerDeviceKind.mouse, buttons: kPrimaryButton));
        await pause(30);
        g.handlePointerEvent(PointerUpEvent(pointer: 90 + i, position: at, kind: PointerDeviceKind.mouse));
        await pause(70);
      }
    }

    for (var i = 0; i < 3; i++) {
      await doubleClick(Offset(size.width * (i.isEven ? .25 : .5), size.height * .25));
      await pause(1500);
      say('BENCH-TILES phóng to / thu lại $i: có hình ${colourful()} ${await tiles()}');
    }
    if (videos().length == 1) await doubleClick(Offset(size.width * .5, size.height * .25));
    await pause(1500);
    say('BENCH-TILES sau cùng: có hình ${colourful()} ${await tiles()}');
    nav.currentState!.pop();
    await pause(3000);
  }
  if (scenes.contains('multi')) {
    final incoming = StreamController<Object>.broadcast();
    unawaited(nav.currentState!.push(MaterialPageRoute<void>(builder: (_) => MultiViewScreen(
      items: [for (var i = 0; i < 4; i++) QueueItem(key: 'bench-o-$i', url: Uri.file(file), title: 'Ô $i')],
      page: page(incoming),
      onProgress: (_, _, _) {},
      onClosed: (_) {},
    ))));
    await pause(5000);
    Future<String> tiles() async {
      final s = StringBuffer();
      for (final v in videos()) {
        final n = v.controller.player.platform! as NativePlayer;
        for (final p in ['time-pos', 'estimated-frame-number', 'frame-drop-count', 'decoder-frame-drop-count', 'vo-delayed-frame-count', 'osd-width', 'osd-height', 'pause', 'hwdec-current']) {
          s.write('${await n.getProperty(p)} ');
        }
        s.write('${v.controller.rect.value} | ');
      }
      return '$s';
    }

    say('BENCH-TILES đầu: ${await tiles()}');
    await window('multi_idle', const Duration(seconds: 15));
    say('BENCH-TILES cuối: ${await tiles()}');
    // như trên nhưng cả màn được dựng lại mỗi nửa giây, rồi mỗi khung
    Element? screen;
    void find(Element e) => e.widget is MultiViewScreen ? screen = e : e.visitChildren(find);
    WidgetsBinding.instance.rootElement!.visitChildren(find);
    final beat = Timer.periodic(const Duration(milliseconds: 500), (_) => screen!.markNeedsBuild());
    await window('multi_2', const Duration(seconds: 15));
    beat.cancel();
    final fast = Timer.periodic(const Duration(milliseconds: 15), (_) => screen!.markNeedsBuild());
    await window('multi_60', const Duration(seconds: 10));
    fast.cancel();
    for (final v in videos()) {
      await v.controller.player.pause();
    }
    await window('multi_dung', const Duration(seconds: 5));
    for (final v in videos()) {
      await v.controller.player.play();
    }
    await pause(1000);
    hover(Offset(size.width * .25, size.height * .25));
    await pause(500);
    final bar = rectOf((w) => w is Slider);
    say('BENCH-BAR thanh của ô đang trỏ: ${bar == null ? 'không có' : bar.left.round()}');
    await window('multi_hover', const Duration(seconds: 15));
    leave();
    nav.currentState!.pop();
    await pause(3000);
  }
  if (scenes.contains('loop')) {
    for (var i = 0; i < 20; i++) {
      await open(file);
      await pause(700);
      await PlayerScreen.closeOpen();
      await pause(700);
      if (i % 5 == 4) say('BENCH-RSS ${i + 1} ${rssMb().round()}');
    }
  }
  final f = Platform.environment['BENCH_OUT'];
  if (f != null) File(f).writeAsStringSync(jsonEncode(out));
  await PlayerHost.stopForQuit();
  exit(0);
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await windowManager.ensureInitialized();
  final w = double.parse(Platform.environment['BENCH_W'] ?? '1280'), h = double.parse(Platform.environment['BENCH_H'] ?? '720');
  unawaited(windowManager.waitUntilReadyToShow(WindowOptions(size: Size(w, h)), () async => windowManager.show()));
  await detectTv();
  await TvPlaybackPrefs.load();
  await SubtitleStyle.load();
  await PlayerSettings.load();
  MpvLibrary.ensureInitialized();
  SchedulerBinding.instance.addTimingsCallback(frames.addAll);
  final sw = Stopwatch()..start();
  ColorScheme.fromSeed(seedColor: const Color(0xFF6E56CF), brightness: Brightness.dark, surface: const Color(0xFF121016));
  final seed = sw.elapsedMicroseconds;
  sw.reset();
  final theme = buildTheme();
  say('BENCH-THEME fromSeed $seed µs, buildTheme ${sw.elapsedMicroseconds} µs');
  runApp(MaterialApp(navigatorKey: nav, debugShowCheckedModeBanner: false, theme: theme, home: const Home()));
  final scenes = (Platform.environment['BENCH'] ?? 'idle,hidden,shown,toggle,drag,sheet,paused').split(',');
  unawaited(run(scenes, Platform.environment['BENCH_FILE']!).catchError((Object e, StackTrace s) {
    say('BENCH-ERROR $e\n$s');
    exit(3);
  }));
}
