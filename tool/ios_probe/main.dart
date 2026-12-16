// iOS player probe (test branch only): plays generated SDR / HDR clips in every decoding mode on the simulator and
// reports what libmpv does; the host takes a screenshot per case (tool/ios_probe/host.py).
// ignore_for_file: avoid_print
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

const base = String.fromEnvironment('BASE', defaultValue: 'http://127.0.0.1:8765');
const files = String.fromEnvironment('FILES', defaultValue: 'sdr8.mkv,sdr10.mkv,hdr10.mkv,hlg10.mkv');

/// name -> (hwdec, videotoolbox-format)
const modes = {
  'auto': ('auto', 'no'),
  'copy-p010': ('videotoolbox-copy', 'p010'),
  'copy': ('videotoolbox-copy', 'no'),
  'zero-p010': ('videotoolbox', 'p010'),
  'sw': ('no', 'no'),
};

final label = ValueNotifier<String>('starting');
final _http = HttpClient();

Future<void> host(String path, Map<String, String> q) async {
  try {
    final r = await _http.getUrl(Uri.parse('$base/$path').replace(queryParameters: q));
    await (await r.close()).drain<void>();
  } catch (e) {
    print('PROBE host error $e');
  }
}

Future<void> log(String m) async {
  print('PROBE $m');
  await host('log', {'m': m});
}

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  runApp(const ProbeApp());
}

class ProbeApp extends StatefulWidget {
  const ProbeApp({super.key});
  @override
  State<ProbeApp> createState() => _ProbeAppState();
}

class _ProbeAppState extends State<ProbeApp> {
  late final Player player = Player(
    configuration: const PlayerConfiguration(logLevel: MPVLogLevel.debug, bufferSize: 32 * 1024 * 1024),
  );
  late final VideoController video = VideoController(
    player,
    configuration: const VideoControllerConfiguration(enableHardwareAcceleration: true),
  );

  @override
  void initState() {
    super.initState();
    unawaited(run());
  }

  Future<String> prop(String name) async {
    try {
      return await (player.platform as NativePlayer).getProperty(name);
    } catch (_) {
      return '';
    }
  }

  Future<void> run() async {
    final n = player.platform as NativePlayer;
    var lines = 0;
    String? keep;
    player.stream.log.listen((l) {
      final t = l.text.trim();
      final interesting =
          l.level == 'error' ||
          l.level == 'warn' ||
          const ['vd', 'vo/libmpv', 'libmpv_render', 'ffmpeg/video', 'hwdec', 'vf'].any(l.prefix.startsWith) ||
          t.contains('videotoolbox') ||
          t.contains('hwdec');
      if (!interesting || lines > 1500 || t == keep) return;
      keep = t;
      lines++;
      unawaited(host('log', {'m': '  mpv[${l.level}] ${l.prefix}: $t'}));
    });
    await Future<void>.delayed(const Duration(seconds: 2));
    await log('mpv ${await prop('mpv-version')} ffmpeg ${await prop('ffmpeg-version')}');
    for (final f in files.split(',')) {
      for (final m in modes.entries) {
        final name = '${f.split('.').first}_${m.key}';
        label.value = '$name …';
        await player.stop();
        await n.setProperty('videotoolbox-format', m.value.$2);
        await n.setProperty('hwdec', m.value.$1);
        await log('--- $name: hwdec=${m.value.$1} videotoolbox-format=${m.value.$2}'
            ' (read back: ${await prop('hwdec')} / ${await prop('videotoolbox-format')})');
        await player.open(Media('$base/media/$f'));
        var ok = false;
        for (var i = 0; i < 150; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
          if ((player.state.width ?? 0) > 0 && player.state.position > const Duration(milliseconds: 1500)) {
            ok = true;
            break;
          }
        }
        await player.pause();
        await Future<void>.delayed(const Duration(milliseconds: 600));
        final info = [
          'ok=$ok',
          'hwdec-current=${await prop('hwdec-current')}',
          'fmt=${await prop('video-params/pixelformat')}',
          'hwfmt=${await prop('video-params/hw-pixelformat')}',
          'gamma=${await prop('video-params/gamma')}',
          'prim=${await prop('video-params/primaries')}',
          'matrix=${await prop('video-params/colormatrix')}',
          'levels=${await prop('video-params/colorlevels')}',
          'peak=${await prop('video-params/sig-peak')}',
          'dec=${await prop('video-dec-params/pixelformat')}/${await prop('video-dec-params/gamma')}',
          'tone=${await prop('tone-mapping')}',
          'drops=${await prop('frame-drop-count')}/${await prop('decoder-frame-drop-count')}',
          'pos=${player.state.position.inMilliseconds}',
        ].join(' ');
        label.value = '$name\n$info';
        await log('$name $info');
        await Future<void>.delayed(const Duration(milliseconds: 500));
        await host('shot', {'name': name});
      }
    }
    await log('DONE');
    await host('done', {});
    label.value = 'done';
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    home: Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Column(
          children: [
            AspectRatio(aspectRatio: 16 / 9, child: Video(controller: video, controls: NoVideoControls)),
            const SizedBox(height: 8),
            // reference patches drawn by Flutter: sRGB white, mid grey, pure red / green / blue
            SizedBox(
              height: 40,
              child: Row(
                children: [
                  for (final c in const [Colors.white, Color(0xFF808080), Color(0xFFFF0000), Color(0xFF00FF00), Color(0xFF0000FF)])
                    Expanded(child: ColoredBox(color: c, child: const SizedBox.expand())),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(8),
              child: ValueListenableBuilder(
                valueListenable: label,
                builder: (_, v, _) => Text(v, style: const TextStyle(color: Colors.white, fontSize: 11)),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
