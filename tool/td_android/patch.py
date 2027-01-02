"""Chuẩn bị mã nguồn cho bản đo: tên gói riêng (cài nhiều bản cạnh nhau), tin chứng chỉ của máy chủ giả, và các mốc thời gian
phía Android ghi ra logcat (thẻ TD). Không đổi cách app chạy."""
import re, sys, os
name = sys.argv[1]
g = 'android/app/build.gradle.kts'; s = open(g).read()
s = s.replace('applicationId = "io.github.optimismbliss.torboxstrm"', f'applicationId = "io.github.optimismbliss.td.{name}"'); open(g, 'w').write(s)
if os.environ.get('TD_NEN'):  # thư viện .so nén trong gói, giải ra lúc cài
    s = open(g).read(); assert 'pickFirsts +=' in s; s = s.replace('            pickFirsts +=', '            useLegacyPackaging = true\n            pickFirsts +=', 1); open(g, 'w').write(s)
m = 'android/app/src/main/AndroidManifest.xml'; s = open(m).read()
s = s.replace('<application\n', '<application\n        android:networkSecurityConfig="@xml/td_net"\n', 1).replace('android:label="TorBox STRM"', f'android:label="{name}"', 1)
for kv in os.environ.get('TD_META', '').split(','):  # cờ của Flutter trong manifest
    if kv: a, b = kv.split('='); s = s.replace('        <meta-data\n            android:name="flutterEmbedding"', f'        <meta-data android:name="io.flutter.embedding.android.{a}" android:value="{b}" />\n        <meta-data\n            android:name="flutterEmbedding"', 1)
open(m, 'w').write(s)
os.makedirs('android/app/src/main/res/raw', exist_ok=True)
open('android/app/src/main/res/raw/td_ca.pem', 'w').write(open(sys.argv[2]).read())
open('android/app/src/main/res/xml/td_net.xml', 'w').write('<?xml version="1.0" encoding="utf-8"?><network-security-config><base-config cleartextTrafficPermitted="true"><trust-anchors><certificates src="system"/><certificates src="@raw/td_ca"/></trust-anchors></base-config></network-security-config>')
k = 'android/app/src/main/kotlin/io/github/optimismbliss/torbox_strm_player/MainActivity.kt'; s = open(k).read()
log = lambda n: f'android.util.Log.i("TD", "{n}")'
s = s.replace('        super.configureFlutterEngine(flutterEngine)\n', f'''        {log('dang-ky')}
        try {{ Class.forName("com.alexmercerind.media_kit_libs_android_video.MediaKitLibsAndroidVideoPlugin") }} catch (e: Throwable) {{}}
        {log('mpv-nap')}
        super.configureFlutterEngine(flutterEngine)
        {log('plugin-xong')}
''', 1) if 'mpv' not in os.environ.get('TD_SKIP', '') else s.replace('        super.configureFlutterEngine(flutterEngine)\n', f'''        {log('dang-ky')}
        super.configureFlutterEngine(flutterEngine)
        {log('plugin-xong')}
''', 1)
if 'override fun onCreate(' in s:
    s = s.replace('        super.onCreate(savedInstanceState)\n    }', '        super.onCreate(savedInstanceState)\n        ' + log('onCreate-xong') + '\n    }', 1)
    s = re.sub(r'(override fun onCreate\(savedInstanceState: android\.os\.Bundle\?\) \{\n)', r'\1        ' + log('onCreate') + '\n', s, count=1)
else:
    s = s.replace('    override fun onDestroy() {', f'''    override fun onCreate(savedInstanceState: android.os.Bundle?) {{
        {log('onCreate')}
        super.onCreate(savedInstanceState)
        {log('onCreate-xong')}
    }}

    override fun onDestroy() {{''', 1)
open(k, 'w').write(s)
a = os.path.join(os.path.dirname(k), 'App.kt')
if os.path.exists(a):
    t = open(a).read().replace('        super.onCreate()\n', '        super.onCreate()\n        ' + log('app') + '\n', 1); open(a, 'w').write(t)
# mốc Dart: bắt đầu main, runApp, khung đầu
d = 'lib/main.dart'; s = open(d).read()
s = s.replace('  WidgetsFlutterBinding.ensureInitialized();\n', "  debugPrint('TD main');\n  WidgetsFlutterBinding.ensureInitialized();\n  WidgetsBinding.instance.waitUntilFirstFrameRasterized.then((_) => debugPrint('TD khung-dau'));\n", 1)
s = s.replace('  runApp(', "  debugPrint('TD runApp');\n  runApp(", 1); open(d, 'w').write(s)
if os.environ.get('TD_HC'):  # trang vẽ thẳng vào cửa sổ Android thay vì qua một texture của Flutter
    d = 'lib/screens/browser_screen.dart'; s = open(d).read(); a = 'WebViewWidget(key: ObjectKey(_page), controller: _web)'; assert a in s
    s = s.replace(a, 'WebViewWidget.fromPlatformCreationParams(key: ObjectKey(_page), params: AndroidWebViewWidgetCreationParams(controller: _web.platform, displayWithHybridComposition: true))')
    open(d, 'w').write(s.replace("import 'package:webview_all/webview_all.dart';", "import 'package:webview_all/webview_all.dart';\nimport 'package:webview_all_android/webview_all_android.dart';", 1))
if os.environ.get('TD_LOG'):  # nhật ký không ép xuống đĩa từng dòng (nhánh perf/khoi-dong-win)
    d = 'lib/util/log.dart'; s = open(d).read(); assert ', flush: true' in s; open(d, 'w').write(s.replace(', flush: true', ''))
d = 'lib/util/start_marks.dart'
if os.path.exists(d):
    s = open(d).read()
    s = s.replace("  static void add(String name) {\n", "  static void add(String name) {\n    debugPrint('TD mark $name');\n", 1).replace("import 'dart:io';\n", "import 'dart:io';\n\nimport 'package:flutter/foundation.dart';\n", 1); open(d, 'w').write(s)
print('ok', name)
