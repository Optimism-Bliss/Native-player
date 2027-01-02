import 'dart:async';
import 'dart:io';
import 'dart:math';

import '../util/log.dart';

/// Where the server's stable links (`/s/<key>`) lead right now.
///
/// The server answers a stable link with a redirect to the cloud the file is on. A player follows it again for every
/// connection it opens, and it opens one for each jump: to the table of key frames at the end of the file, back to the
/// place the film is resumed at, to wherever the viewer seeks. That is three round trips to a server far away (connect,
/// encrypt, ask), each time for the same answer.
///
/// So the app asks once, as soon as it knows which film is wanted, and the player gets an address on this device
/// ([forPlayer]) that repeats the answer at once. The stable link stays what it was: an answer that got old, or that
/// turned out not to work ([forget]), is asked for again there.
class FilmLinks {
  FilmLinks({Future<FilmSource> Function(Uri stable)? ask, this.keep = const Duration(minutes: 40)}) : _askServer = ask;

  static FilmLinks instance = FilmLinks();

  final Future<FilmSource> Function(Uri stable)? _askServer;

  /// How long an answer is good for. Links of the clouds last for hours; the server itself keeps one for half an hour.
  final Duration keep;

  final _known = <Uri, _Answer>{};

  /// Links of the server, for files of the library (`/s/`) and sources of addons (`/x/`). Others are played as they are.
  static bool isStable(Uri url) =>
      (url.isScheme('http') || url.isScheme('https')) && (url.path.contains('/s/') || url.path.contains('/x/'));

  /// Told when a film is wanted, before anything is opened for it: the player can be made ready meanwhile.
  static void Function()? onWanted;

  /// Starts asking for a link that is going to be played, or likely to be.
  void look(Uri url) {
    onWanted?.call();
    if (isStable(url)) source(url).ignore();
  }

  /// Where the film is. Fails when the server cannot be reached; a refusal is an answer too ([FilmSource.status]).
  Future<FilmSource> source(Uri stable) {
    final have = _known[stable];
    if (have != null && have.leftOf(keep) > Duration.zero) return have.source;
    final asked = _Answer(_ask(stable));
    _known
      ..remove(stable)
      ..[stable] = asked;
    if (_known.length > 24) _known.remove(_known.keys.first);
    void drop() {
      if (identical(_known[stable], asked)) _known.remove(stable);
    }

    asked.source.then<void>((s) {
      if (s.status >= 400) drop();
    }, onError: (Object _) => drop());
    return asked.source;
  }

  /// The film did not come from there any more: the next one who wants it asks the server. A question still under way
  /// goes on, its answer will be new.
  void forget(Uri stable) {
    if (_known[stable]?.at != null) _known.remove(stable);
  }

  Future<FilmSource> _ask(Uri stable) async {
    final watch = Stopwatch()..start();
    try {
      final s = await (_askServer ?? _overHttp)(stable);
      appLog('link: ${s.status >= 400 ? 'HTTP ${s.status}' : s.direct ? 'máy chủ tự gửi file' : 'có'} sau ${watch.elapsedMilliseconds} ms');
      return s;
    } catch (e) {
      appLog('link: không hỏi được máy chủ sau ${watch.elapsedMilliseconds} ms (${e.runtimeType})');
      rethrow;
    }
  }

  /// Kept open between films: the next question costs one round trip instead of three.
  static final _http = HttpClient()
    ..connectionTimeout = const Duration(seconds: 15)
    ..idleTimeout = const Duration(seconds: 55)
    ..userAgent = 'libmpv'; // as the player itself, for the server's statistics

  static Future<FilmSource> _overHttp(Uri stable) async {
    final req = await _http.getUrl(stable);
    req.followRedirects = false;
    req.headers.set(HttpHeaders.rangeHeader, 'bytes=0-0');
    // the server may have to fetch a lost file again first
    final res = await req.close().timeout(const Duration(seconds: 60));
    final to = res.headers.value(HttpHeaders.locationHeader);
    final redirect = res.isRedirect || const {301, 302, 303, 307, 308}.contains(res.statusCode);
    if (redirect || res.contentLength >= 0 && res.contentLength < 4096) {
      await res.drain<void>().timeout(const Duration(seconds: 5), onTimeout: () {});
    } else {
      // a server that sends the whole film: one look at the headers was all
      unawaited(res.listen((_) {}).cancel());
    }
    if (redirect && to != null) {
      return FilmSource(Uri.parse(to).hasScheme ? to : stable.resolve(to).toString(), status: res.statusCode);
    }
    return FilmSource(stable.toString(), status: res.statusCode, direct: true);
  }

  // ---------------- the address on this device ----------------

  HttpServer? _server;
  Future<HttpServer?>? _starting;
  final _given = <String, Uri>{};
  static final _secret = _random();

  static String _random() {
    final r = Random.secure();
    return List.generate(32, (_) => r.nextInt(16).toRadixString(16)).join();
  }

  /// What to give the player for [url]. Starts asking for it; the player may open it right away, its request waits for
  /// the answer.
  ///
  /// iOS closes the sockets of an app that left the screen: there the player gets the film's own address.
  Future<String> forPlayer(Uri url) async {
    if (!isStable(url)) return url.toString();
    look(url);
    if (Platform.isIOS) return _address(url);
    // FFmpeg would send even this through a proxy set for the whole system
    if ((Platform.environment['http_proxy'] ?? '').isNotEmpty) return url.toString();
    final server = _server ?? await (_starting ??= _start());
    if (server == null) return url.toString();
    final name = url.pathSegments.last, dot = name.lastIndexOf('.');
    final path = '/$_secret/${url.toString().hashCode.toRadixString(16)}-${_given.length}${dot < 0 ? '' : name.substring(dot)}';
    _given.removeWhere((_, u) => u == url);
    _given[path] = url;
    if (_given.length > 24) _given.remove(_given.keys.first);
    return 'http://127.0.0.1:${server.port}$path';
  }

  Future<String> _address(Uri stable) async {
    try {
      final s = await source(stable);
      if (s.status < 400) return s.url;
    } catch (_) {}
    return stable.toString(); // the player sees for itself what is wrong, and says so
  }

  Future<HttpServer?> _start() async {
    try {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.idleTimeout = const Duration(seconds: 20);
      void gone() {
        if (identical(_server, server)) _server = null;
      }

      server.listen(_repeat, onError: (Object _) => gone(), onDone: gone);
      return _server = server;
    } on SocketException catch (e) {
      appLog('link: không mở được cổng tại máy (${e.osError?.message})');
      return null;
    } finally {
      _starting = null;
    }
  }

  Future<void> _repeat(HttpRequest req) async {
    final res = req.response;
    try {
      final stable = _given[req.uri.path];
      if (stable == null) {
        res.statusCode = HttpStatus.notFound;
        return;
      }
      var to = stable.toString();
      var goodFor = 0;
      try {
        final s = await source(stable);
        if (s.status >= 400) {
          res.statusCode = s.status; // the player reports it as if it had asked itself
          return;
        }
        to = s.url;
        goodFor = _known[stable]?.leftOf(keep).inSeconds ?? 0;
      } catch (_) {
        // not reachable: the player tries by itself and says what it found
      }
      res
        ..statusCode = HttpStatus.found
        ..headers.set(HttpHeaders.locationHeader, to)
        // FFmpeg remembers a redirect only when told for how long ("max-age" has to come first)
        ..headers.set(HttpHeaders.cacheControlHeader, goodFor > 0 ? 'max-age=$goodFor' : 'no-store');
    } finally {
      await res.close().catchError((Object _) {});
    }
  }

  /// For tests.
  Future<void> close() async {
    await _server?.close(force: true);
    _server = null;
    _known.clear();
    _given.clear();
  }
}

/// What the server answered to a stable link.
class FilmSource {
  const FilmSource(this.url, {this.status = HttpStatus.found, this.direct = false});

  /// Where the bytes are, word for word as the server wrote it: signatures are part of it.
  final String url;

  /// 400 and up: refused, with the reason a player would have got.
  final int status;

  /// The server sends the film itself, there is no other address.
  final bool direct;
}

class _Answer {
  _Answer(this.source) {
    source.then<void>((_) {
      at = DateTime.now();
    }, onError: (Object _) {});
  }

  final Future<FilmSource> source;

  /// When it came, by the clock on the wall: a [Stopwatch] stands still while the device sleeps.
  DateTime? at;

  Duration leftOf(Duration keep) => at == null ? keep : keep - DateTime.now().difference(at!);
}
