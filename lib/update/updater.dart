import 'dart:async';
import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../util/app_channel.dart';
import '../util/log.dart';

/// Public repository whose GitHub Releases carry the app builds.
const updateRepo = 'Optimism-Bliss/Native-player';

class AppRelease {
  const AppRelease({required this.version, required this.tag, required this.notes, required this.page, this.asset});
  final List<int> version;
  final String tag;
  final String notes;
  final Uri page;

  /// Download for this platform/CPU, if the release has one.
  final ReleaseAsset? asset;

  String get name => tag.startsWith('v') ? tag.substring(1) : tag;
}

class ReleaseAsset {
  const ReleaseAsset({required this.name, required this.url, required this.size});
  final String name;
  final Uri url;
  final int size;
}

/// `0.4.2`, `v0.4.2`, `0.4.2+6` → [0, 4, 2]. Pre-release suffixes are ignored.
List<int> parseVersion(String raw) {
  var s = raw.trim();
  if (s.startsWith('v')) s = s.substring(1);
  s = s.split('+').first.split('-').first;
  return [for (final p in s.split('.')) int.tryParse(p) ?? 0];
}

int compareVersions(List<int> a, List<int> b) {
  for (var i = 0; i < 3; i++) {
    final x = i < a.length ? a[i] : 0;
    final y = i < b.length ? b[i] : 0;
    if (x != y) return x.compareTo(y);
  }
  return 0;
}

/// Whether [tag] should be offered to an app at [current]. A test build (`2.6.0-dev`) is older than the release of the
/// same number; the release tag itself never carries a suffix (dev-* pre-releases are not looked at).
bool isUpdate(String tag, String current) {
  final c = compareVersions(parseVersion(tag), parseVersion(current));
  return c > 0 || (c == 0 && current.split('+').first.contains('-'));
}

/// Asset name suffix for this device (matches the names CI publishes).
String? assetSuffix() {
  if (Platform.isAndroid) {
    return switch (Abi.current()) {
      Abi.androidArm64 => 'android-arm64-v8a.apk',
      Abi.androidArm => 'android-armeabi-v7a.apk',
      Abi.androidX64 => 'android-x86_64.apk',
      _ => null,
    };
  }
  if (Platform.isWindows) return Updater.portable ? null : 'windows-x64-setup.exe';
  if (Platform.isLinux) {
    return switch (Abi.current()) {
      Abi.linuxArm64 => 'linux-arm64.tar.gz',
      Abi.linuxX64 => 'linux-x64.tar.gz',
      _ => null,
    };
  }
  return null;
}

class Updater {
  static const _skipKey = 'update_skip_version';
  static const _lastCheckKey = 'update_last_check';

  static Future<String> currentVersion() async => (await PackageInfo.fromPlatform()).version;

  /// Windows: the copy unzipped from the portable archive (only the installed one has its uninstaller beside it).
  /// The installer cannot update it: it would put a second copy elsewhere.
  static final bool portable =
      Platform.isWindows && !File('${File(Platform.resolvedExecutable).parent.path}\\unins000.exe').existsSync();

  /// Newest published release, null when there is none. Pre-releases (`dev-*` test builds) are never offered.
  /// Throws when it cannot be read.
  static Future<AppRelease?> latest() async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final req = await client.getUrl(Uri.parse('https://api.github.com/repos/$updateRepo/releases?per_page=10'));
      req.headers
        ..set(HttpHeaders.acceptHeader, 'application/vnd.github+json')
        ..set(HttpHeaders.userAgentHeader, 'TorBoxSTRM-app');
      final res = await req.close().timeout(const Duration(seconds: 15));
      if (res.statusCode != 200) {
        // 403/429: GitHub allows 60 API calls an hour per IP, and phones on
        // mobile data share their IP with many others. The release page
        // itself is not rate limited.
        appLog('update check: HTTP ${res.statusCode}, reading the release page');
        await res.drain<void>();
        return await _latestFromPage(client);
      }
      final body = jsonDecode(await res.transform(utf8.decoder).join().timeout(const Duration(seconds: 15))) as List;
      final suffix = assetSuffix();
      AppRelease? best;
      for (final r in body.whereType<Map>()) {
        if (r['draft'] == true || r['prerelease'] == true) continue;
        final tag = r['tag_name'];
        if (tag is! String) continue;
        ReleaseAsset? asset;
        for (final a in (r['assets'] as List? ?? const []).whereType<Map>()) {
          final name = a['name'];
          final url = a['browser_download_url'];
          if (suffix != null && name is String && name.endsWith(suffix) && url is String) {
            asset = ReleaseAsset(name: name, url: Uri.parse(url), size: (a['size'] as num?)?.toInt() ?? 0);
          }
        }
        final release = AppRelease(
          version: parseVersion(tag),
          tag: tag,
          notes: (r['body'] as String? ?? '').trim(),
          page: Uri.parse(r['html_url'] as String? ?? 'https://github.com/$updateRepo/releases'),
          asset: asset,
        );
        if (best == null || compareVersions(release.version, best.version) > 0) best = release;
      }
      return best;
    } finally {
      client.close(force: true);
    }
  }

  /// `github.com/<repo>/releases/latest` redirects to the newest full
  /// release's tag; asset names are fixed, so the download link follows.
  static Future<AppRelease?> _latestFromPage(HttpClient client) async {
    final req = await client.getUrl(Uri.parse('https://github.com/$updateRepo/releases/latest'));
    req
      ..followRedirects = false
      ..headers.set(HttpHeaders.userAgentHeader, 'TorBoxSTRM-app');
    final res = await req.close().timeout(const Duration(seconds: 15));
    await res.drain<void>();
    final location = res.headers.value(HttpHeaders.locationHeader);
    final tag = location == null ? null : RegExp(r'/releases/tag/([^/?#]+)').firstMatch(location)?.group(1);
    if (tag == null) throw HttpException('no release in the page redirect (HTTP ${res.statusCode})');
    final suffix = assetSuffix();
    return AppRelease(
      version: parseVersion(tag),
      tag: tag,
      notes: '',
      page: Uri.parse('https://github.com/$updateRepo/releases/tag/$tag'),
      asset: suffix == null
          ? null
          : ReleaseAsset(
              name: 'TorBox-STRM-$suffix',
              url: Uri.parse('https://github.com/$updateRepo/releases/download/$tag/TorBox-STRM-$suffix'),
              size: 0,
            ),
    );
  }

  /// Release newer than this build, or null. With [automatic], respects
  /// "skip this version" and checks at most every 30 minutes.
  static Future<AppRelease?> available({bool automatic = false}) async {
    final prefs = await SharedPreferences.getInstance();
    if (automatic) {
      final last = prefs.getInt(_lastCheckKey) ?? 0;
      if (DateTime.now().millisecondsSinceEpoch - last < const Duration(minutes: 30).inMilliseconds) return null;
    }
    final release = await latest();
    await prefs.setInt(_lastCheckKey, DateTime.now().millisecondsSinceEpoch);
    if (release == null) return null;
    if (!isUpdate(release.tag, await currentVersion())) return null;
    if (automatic && prefs.getString(_skipKey) == release.tag) return null;
    return release;
  }

  static Future<void> skip(AppRelease release) async =>
      (await SharedPreferences.getInstance()).setString(_skipKey, release.tag);

  /// A connection that says nothing for this long is given up.
  static const _silence = Duration(seconds: 30);

  /// Downloads the asset, reporting progress in 0..1. Throws when [cancel] completes first.
  static Future<File> download(
    ReleaseAsset asset,
    void Function(double) onProgress, {
    Future<void>? cancel,
    Directory? into,
  }) async {
    final dir = into ?? await getTemporaryDirectory();
    final file = File('${dir.path}${Platform.pathSeparator}${asset.name}');
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    unawaited(cancel?.then((_) => client.close(force: true)));
    try {
      final req = await client.getUrl(asset.url).timeout(_silence);
      req.headers.set(HttpHeaders.userAgentHeader, 'TorBoxSTRM-app');
      final res = await req.close().timeout(_silence);
      if (res.statusCode == 404) {
        await res.drain<void>();
        throw const HttpException('Bản mới đang được đưa lên GitHub. Thử lại sau 1–2 phút.');
      }
      if (res.statusCode != 200) throw HttpException('HTTP ${res.statusCode}', uri: asset.url);
      final total = res.contentLength > 0 ? res.contentLength : asset.size;
      final out = await file.open(mode: FileMode.write);
      var received = 0;
      try {
        await for (final chunk in res.timeout(_silence)) {
          await out.writeFrom(chunk);
          received += chunk.length;
          if (total > 0) onProgress(received / total);
        }
      } finally {
        await out.close();
      }
      if (asset.size > 0 && await file.length() != asset.size) {
        throw const FileSystemException('Tải về không đủ dung lượng');
      }
      return file;
    } finally {
      client.close(force: true);
    }
  }

  /// Hands the downloaded build to the platform installer.
  /// Returns false when the user has to finish by hand (release page opened).
  static Future<bool> install(AppRelease release, File file) async {
    if (Platform.isAndroid) {
      return await appChannel.invokeMethod<bool>('installApk', {'path': file.path}) ?? false;
    }
    if (Platform.isWindows) {
      // Silent per-user install; the installer closes this app and starts the new one.
      await Process.start(file.path, ['/SILENT', '/SUPPRESSMSGBOXES', '/NORESTART'], mode: ProcessStartMode.detached);
      exit(0);
    }
    if (Platform.isLinux) {
      final bundle = File(Platform.resolvedExecutable).parent;
      try {
        final probe = File('${bundle.path}/.update-probe')..writeAsStringSync('');
        probe.deleteSync();
      } catch (_) {
        await launchUrl(release.page, mode: LaunchMode.externalApplication);
        return false;
      }
      // The archive holds one top-level folder (TorBox-STRM-linux-<arch>/...).
      final r = await Process.run('tar', ['-xzf', file.path, '-C', bundle.path, '--strip-components=1']);
      if (r.exitCode != 0) throw ProcessException('tar', const [], '${r.stderr}', r.exitCode);
      return true;
    }
    await launchUrl(release.page, mode: LaunchMode.externalApplication);
    return false;
  }
}
