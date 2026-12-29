/// Local HTTP relay for TVs that cannot open the server's link themselves: HTTPS (old TLS / certificate stores on
/// TVs), the 302 to the CDN (some renderers do not follow redirects), missing DLNA headers. The phone fetches the
/// file and serves it on the home network over plain HTTP, byte ranges passed through so the TV can seek. Subtitles
/// are served as SRT. Only registered paths answer (random ids), only to the renderer's address.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import '../../util/log.dart';
import 'avtransport.dart';
import '../../player/subtitle_cues.dart';

class DlnaRelay {
  DlnaRelay._(this._server, this.host);

  final HttpServer _server;

  /// This device's address on the TV's network.
  final String host;
  final _videos = <String, ({Uri upstream, String mime, String? subtitleId})>{};
  final _subs = <String, String>{};
  final _http = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  String? allowedPeer;
  static final _rand = Random.secure();

  static String _id() => List.generate(16, (_) => _rand.nextInt(16).toRadixString(16)).join();

  /// Starts on an address in the same network as [peer] (the TV).
  static Future<DlnaRelay> start(String peer) async {
    final host = await localAddressFor(peer);
    final server = await HttpServer.bind(InternetAddress.anyIPv4, 0);
    final r = DlnaRelay._(server, host)..allowedPeer = peer;
    server.listen(r._handle, onError: (Object e) => appLog('dlna relay: $e'));
    appLog('dlna: relay http://$host:${server.port}');
    return r;
  }

  Uri video(Uri upstream, {String? subtitleId}) {
    final id = _id();
    final mime = mimeFor(upstream);
    _videos[id] = (upstream: upstream, mime: mime, subtitleId: subtitleId);
    final ext = upstream.path.contains('.') ? upstream.path.substring(upstream.path.lastIndexOf('.')) : '.mkv';
    return Uri.parse('http://$host:${_server.port}/v/$id$ext');
  }

  /// Subtitle text (any format) served as SRT. Returns its id and URL.
  (String, Uri) subtitle(String text) {
    final id = _id();
    _subs[id] = toSrt(text);
    return (id, Uri.parse('http://$host:${_server.port}/t/$id.srt'));
  }

  Future<void> _handle(HttpRequest req) async {
    final res = req.response;
    try {
      final peer = req.connectionInfo?.remoteAddress.address;
      final seg = req.uri.pathSegments;
      if (peer != allowedPeer || seg.length != 2) {
        res.statusCode = HttpStatus.notFound;
        return;
      }
      final id = seg[1].split('.').first;
      if (seg[0] == 't' && _subs.containsKey(id)) {
        final b = utf8.encode(_subs[id]!);
        res.headers
          ..contentType = ContentType('text', 'srt', charset: 'utf-8')
          ..contentLength = b.length;
        if (req.method != 'HEAD') res.add(b);
        return;
      }
      final v = seg[0] == 'v' ? _videos[id] : null;
      if (v == null) {
        res.statusCode = HttpStatus.notFound;
        return;
      }
      // HEAD (TVs ask first): many CDNs refuse HEAD on signed links -> one byte with GET, size from Content-Range
      final head = req.method == 'HEAD';
      final up = await _http.openUrl('GET', v.upstream);
      final range = head ? 'bytes=0-0' : req.headers.value(HttpHeaders.rangeHeader);
      if (range != null) up.headers.set(HttpHeaders.rangeHeader, range);
      final ur = await up.close();
      if (head) {
        final total = RegExp(r'/(\d+)\s*$').firstMatch(ur.headers.value(HttpHeaders.contentRangeHeader) ?? '')?.group(1);
        res.statusCode = ur.statusCode == HttpStatus.partialContent || ur.statusCode == HttpStatus.ok ? HttpStatus.ok : ur.statusCode;
        final len = total ?? (ur.statusCode == HttpStatus.ok ? ur.headers.value(HttpHeaders.contentLengthHeader) : null);
        if (len != null) res.headers.set(HttpHeaders.contentLengthHeader, len);
      } else {
        res.statusCode = ur.statusCode;
        for (final h in [HttpHeaders.contentLengthHeader, HttpHeaders.contentRangeHeader]) {
          final value = ur.headers.value(h);
          if (value != null) res.headers.set(h, value);
        }
      }
      if (ur.statusCode >= 400) appLog('dlna relay: nguồn trả HTTP ${ur.statusCode}');
      res.headers
        ..set(HttpHeaders.contentTypeHeader, v.mime)
        ..set(HttpHeaders.acceptRangesHeader, 'bytes')
        ..set('transferMode.dlna.org', 'Streaming')
        ..set('contentFeatures.dlna.org', dlnaFeatures);
      // Samsung asks for the subtitle with "getcaptionInfo.sec: 1" and reads this header
      final sid = v.subtitleId;
      if (sid != null && req.headers.value('getcaptionInfo.sec') != null) {
        res.headers.set('CaptionInfo.sec', 'http://$host:${_server.port}/t/$sid.srt');
      }
      if (head) {
        // only the first byte was asked for; drop the connection instead of reading a 200 body to the end
        ur.listen(null).cancel().ignore();
        return;
      }
      await res.addStream(ur);
    } on Object catch (e) {
      // the TV closes the connection on every seek: normal
      if (e is! SocketException && e is! HttpException) appLog('dlna relay: $e');
      try {
        res.statusCode = HttpStatus.badGateway;
      } on Object {
        // headers already sent
      }
    } finally {
      try {
        await res.close();
      } on Object {
        // client gone
      }
    }
  }

  Future<void> close() async {
    _http.close(force: true);
    await _server.close(force: true);
  }
}

/// This device's IPv4 address on the same /24 as [peer] (or the first private one).
Future<String> localAddressFor(String peer) async {
  final ifs = await NetworkInterface.list(type: InternetAddressType.IPv4);
  final prefix = peer.split('.').take(3).join('.');
  String? any;
  for (final i in ifs) {
    for (final a in i.addresses) {
      if (a.isLoopback) continue;
      if (a.address.startsWith('$prefix.')) return a.address;
      any ??= a.address;
    }
  }
  return any ?? '127.0.0.1';
}
