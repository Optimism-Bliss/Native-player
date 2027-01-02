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
  FilmLinks({this.keep = const Duration(minutes: 40)});

  static FilmLinks instance = FilmLinks();

  /// How long an answer is good for. Links of the clouds last for hours; the server itself keeps one for half an hour.
  final Duration keep;

  final _known = <Uri, _Answer>{};

  /// Links of the server, for files of the library (`/s/`) and sources of addons (`/x/`). Others are played as they are.
  static bool isStable(Uri url) =>
      (url.isScheme('http') || url.isScheme('https')) && (url.path.contains('/s/') || url.path.contains('/x/'));

  /// Told when a film is wanted, before anything is opened for it: the player can be made ready meanwhile.
  static void Function()? onWanted;

  /// Starts asking for a link that is going to be played. [guess]: it is only likely to be.
  void look(Uri url, {bool guess = false}) {
    onWanted?.call();
    if (isStable(url)) source(url, guess: guess).ignore();
  }

  /// Where the film is. Fails when the server cannot be reached; a refusal is an answer too ([FilmSource.status]).
  Future<FilmSource> source(Uri stable, {bool guess = false}) {
    final have = _known[stable];
    if (have != null && have.leftOf(keep) > Duration.zero) return have.source;
    final asked = _Answer(_ask(stable, guess), counted: guess);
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

  /// A film is played. The server counts those by the questions about them, one each: when the answer in hand was asked
  /// for on a guess, or for the time before, it gets another one, beside the player.
  void _played(Uri stable) {
    final have = _known[stable];
    if (have == null) return;
    if (!have.counted) {
      have.counted = true;
      return;
    }
    _ask(stable, false).then<void>((s) {
      if (s.status < 400 && identical(_known[stable], have)) _known[stable] = _Answer(Future.value(s), counted: true);
    }, onError: (Object _) {});
  }

  /// The film did not come from there any more: the next one who wants it asks the server. A question still under way
  /// goes on, its answer will be new.
  void forget(Uri stable) {
    if (_known[stable]?.at != null) _known.remove(stable);
  }

  Future<FilmSource> _ask(Uri stable, bool guess) async {
    final watch = Stopwatch()..start();
    try {
      final s = await _overHttp(stable, guess);
      appLog('link: ${s.status >= 400 ? 'HTTP ${s.status}' : s.direct ? 'máy chủ tự gửi file' : 'có'} sau ${watch.elapsedMilliseconds} ms');
      // the system remembers the address of the host for the player, which looks it up by itself
      if (!s.direct) InternetAddress.lookup(Uri.parse(s.url).host).ignore();
      return s;
    } catch (e) {
      appLog('link: không hỏi được máy chủ sau ${watch.elapsedMilliseconds} ms (${e.runtimeType})');
      rethrow;
    }
  }

  static HttpClient _client() => HttpClient()
    ..connectionTimeout = const Duration(seconds: 15)
    ..idleTimeout = const Duration(seconds: 55)
    ..userAgent = 'libmpv'; // as the player itself, for the server's statistics

  /// Kept open between films: the next question costs one round trip instead of three.
  static final _http = _client();

  static Future<FilmSource> _overHttp(Uri stable, bool guess) async {
    final first = _once(_http, stable, guess);
    try {
      return await first.timeout(const Duration(seconds: 4));
    } on Object {
      // The connection kept from before may be dead without anybody having said so (another network, a nap of the
      // device); or the server takes its time. A second question over a new one: whoever answers first.
      final fresh = _client();
      return _firstAnswer([first, _once(fresh, stable, guess).whenComplete(fresh.close)]);
    }
  }

  static Future<FilmSource> _firstAnswer(List<Future<FilmSource>> asked) {
    final answer = Completer<FilmSource>();
    var left = asked.length;
    for (final a in asked) {
      a.then<void>((s) {
        if (!answer.isCompleted) answer.complete(s);
      }, onError: (Object e, StackTrace st) {
        if (--left == 0) answer.completeError(e, st);
      });
    }
    return answer.future;
  }

  static Future<FilmSource> _once(HttpClient client, Uri stable, bool guess) async {
    final req = await client.getUrl(stable);
    req.followRedirects = false;
    req.headers.set(HttpHeaders.rangeHeader, 'bytes=0-0');
    if (guess) req.headers.set('sec-purpose', 'prefetch'); // for a server that counts films played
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
  final _paths = <Uri, String>{};
  int _count = 0;
  static final _secret = _random();

  static String _random() {
    final r = Random.secure();
    return List.generate(32, (_) => r.nextInt(16).toRadixString(16)).join();
  }

  /// What to give the player for [url], the same each time. Starts asking for it; the player may open it right away, its
  /// request waits for the answer. [ahead]: opened before the viewer gets to it, which is no play yet.
  ///
  /// iOS closes the sockets of an app that left the screen: there the player gets the film's own address.
  Future<String> forPlayer(Uri url, {bool ahead = false}) async {
    if (!isStable(url)) return url.toString();
    look(url, guess: ahead);
    if (!ahead) _played(url);
    if (Platform.isIOS || _proxied) return _address(url);
    final server = _server ?? await (_starting ??= _start());
    if (server == null) return url.toString();
    final name = url.pathSegments.last, dot = name.lastIndexOf('.');
    final path = _paths.remove(url) ?? '/$_secret/${++_count}${dot < 0 ? '' : name.substring(dot)}';
    _paths[url] = path;
    if (_paths.length > 24) _paths.remove(_paths.keys.first);
    return 'http://127.0.0.1:${server.port}$path';
  }

  /// FFmpeg and curl would send even the request to this device through a proxy set for the whole system.
  static final bool _proxied = const ['http_proxy', 'HTTP_PROXY', 'all_proxy', 'ALL_PROXY'].any(
    (name) => (Platform.environment[name] ?? '').isNotEmpty,
  );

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
      final stable = _paths.entries.where((e) => e.value == req.uri.path).firstOrNull?.key;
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
        // without it FFmpeg takes the film for a stream, and asks for all of it in one go (PlayerHost.connections)
        ..headers.set(HttpHeaders.acceptRangesHeader, 'bytes')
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
    _paths.clear();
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
  _Answer(this.source, {this.counted = false}) {
    source.then<void>((_) {
      at = DateTime.now();
    }, onError: (Object _) {});
  }

  final Future<FilmSource> source;

  /// Has stood for a film played, or never will (a guess).
  bool counted;

  /// When it came, by the clock on the wall: a [Stopwatch] stands still while the device sleeps.
  DateTime? at;

  Duration leftOf(Duration keep) => at == null ? keep : keep - DateTime.now().difference(at!);
}
