/// Reads the Dolby Vision configuration record out of the container header, so a DV file is
/// recognised from its own metadata (never from its name) before the decoder is chosen.
///
/// libmpv 0.3x reports no DV profile and Media3 reports only `dvhe.PP.LL` (no base-layer
/// compatibility id), but the id is what tells "HDR10-compatible base layer" (P7, P8.1) from "no
/// compatible layer" (P5): it sits in the `dvcC`/`dvvC` record of MP4 and in the
/// BlockAdditionMapping of Matroska. Plain files return null. Costs one ranged request of 64 KB, a second one
/// when an MP4 keeps its `moov` box at the end (never the whole box: the tables of a long film are megabytes).
library;

import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'dovi_config.dart';
import 'video_config.dart';

/// Where bytes come from (a ranged HTTP request, or memory in tests).
abstract class RangeSource {
  /// Up to [length] bytes at [offset]; empty when past the end; null on failure.
  Future<Uint8List?> read(int offset, int length);
}

class MemorySource implements RangeSource {
  MemorySource(this.bytes);
  final Uint8List bytes;
  @override
  Future<Uint8List?> read(int offset, int length) async {
    if (offset >= bytes.length) return Uint8List(0);
    return Uint8List.sublistView(
      bytes,
      offset,
      (offset + length).clamp(0, bytes.length),
    );
  }
}

class HttpRangeSource implements RangeSource {
  HttpRangeSource(
    this.url, {
    this.headers = const {},
    this.timeout = const Duration(seconds: 3),
  });
  final Uri url;
  final Map<String, String> headers;
  final Duration timeout;
  HttpClient? _client;

  @override
  Future<Uint8List?> read(int offset, int length) async {
    final client = _client ??= HttpClient()..connectionTimeout = timeout;
    try {
      final req = await client.getUrl(url).timeout(timeout);
      headers.forEach(req.headers.set);
      req.headers.set(
        HttpHeaders.rangeHeader,
        'bytes=$offset-${offset + length - 1}',
      );
      final res = await req.close().timeout(timeout);
      if (res.statusCode == 416) return Uint8List(0);
      if (res.statusCode != 206 && !(res.statusCode == 200 && offset == 0)) {
        await res.drain<void>();
        return null;
      }
      final out = BytesBuilder(copy: false);
      await for (final chunk in res.timeout(timeout)) {
        out.add(chunk);
        // a server that ignores Range sends the whole film: stop at what is needed. A piece asked for is read to its
        // end, which keeps the connection for the next one.
        if (out.length >= length && res.statusCode != 206) break;
      }
      final all = out.takeBytes();
      return all.length > length ? Uint8List.sublistView(all, 0, length) : all;
    } on Object {
      return null;
    }
  }

  void close() => _client?.close(force: true);
}

/// Enough for nearly every file, and there after two or three round trips: a new connection starts slowly.
const _firstBytes = 64 << 10;
const _headBytes = 1 << 20;

/// The file's Dolby Vision record, or null (not DV, not readable, container not understood). [onVideo] is given what the
/// same header says about the picture, for HEVC and H.264; [onRate] its pictures per second, for Matroska.
Future<DoviConfig?> probeDolbyVision(
  RangeSource src, {
  void Function(VideoConfig)? onVideo,
  void Function(double fps)? onRate,
}) async {
  var head = await src.read(0, _firstBytes);
  if (head == null || head.length < 12) return null;
  if (head[0] == 0x1A &&
      head[1] == 0x45 &&
      head[2] == 0xDF &&
      head[3] == 0xA3) {
    if (head.length >= _firstBytes && !_tracksWithin(head)) {
      final more = await src.read(_firstBytes, _headBytes - _firstBytes);
      if (more != null) head = (BytesBuilder(copy: false)..add(head)..add(more)).takeBytes();
    }
    return doviFromMatroska(head, onVideo: onVideo, onRate: onRate);
  }
  if (_fourcc(head, 4) == 'ftyp') return _Mp4(src, head, onVideo).probe();
  return null;
}

// ---- MP4 ---------------------------------------------------------------------------------------

/// Goes from box to box, reading only what it steps on.
class _Mp4 {
  _Mp4(this._src, this._buf, this._onVideo);

  final RangeSource _src;
  final void Function(VideoConfig)? _onVideo;
  Uint8List _buf;
  int _bufAt = 0;
  int _reads = 0;

  Future<DoviConfig?> probe() async {
    var at = 0;
    for (var hops = 0; hops < 12; hops++) {
      final h = await _header(at);
      if (h == null) return null;
      final (type, headerLen, size) = h;
      if (type == 'moov') return (await _walk(at + headerLen, size == 0 ? null : at + size))?.dovi;
      if (size == 0) return null; // 0: to the end of the file
      at += size;
    }
    return null;
  }

  /// trak → mdia → minf → stbl → stsd of the first track with a picture, null when there is none up to [end].
  Future<({DoviConfig? dovi})?> _walk(int start, int? end) async {
    var at = start;
    while (end == null || at + 8 <= end) {
      final h = await _header(at);
      if (h == null) return null;
      final (type, headerLen, size) = h;
      if (size == 0) return null;
      switch (type) {
        case 'trak' || 'mdia' || 'minf' || 'stbl':
          final found = await _walk(at + headerLen, at + size);
          if (found != null) return found;
        case 'stsd':
          // version/flags (4) + entry count (4), then the sample entries as boxes
          final entries = await _bytes(at + headerLen + 8, size - headerLen - 8);
          if (entries == null) return null;
          final (video, dovi) = _sampleEntries(entries, 0, entries.length, _onVideo);
          if (video) return (dovi: dovi);
      }
      at += size;
    }
    return null;
  }

  Future<(String, int, int)?> _header(int at) async {
    final b = await _bytes(at, 16) ?? await _bytes(at, 8);
    return b == null ? null : _boxHeader(b, 0);
  }

  Future<Uint8List?> _bytes(int at, int length) async {
    if (length <= 0 || length > _headBytes) return null;
    final have = at - _bufAt;
    if (have >= 0 && have + length <= _buf.length) return Uint8List.sublistView(_buf, have, have + length);
    if (++_reads > 8) return null;
    final got = await _src.read(at, max(length, _firstBytes));
    if (got == null || got.isEmpty) return null;
    _buf = got;
    _bufAt = at;
    return got.length < length ? null : Uint8List.sublistView(got, 0, length);
  }
}

/// (type, header length, total size) of the box at [at].
(String, int, int)? _boxHeader(Uint8List b, int at) {
  if (at + 8 > b.length) return null;
  var size = _u32(b, at);
  final type = _fourcc(b, at + 4);
  var headerLen = 8;
  if (size == 1) {
    if (at + 16 > b.length) return null;
    final hi = _u32(b, at + 8), lo = _u32(b, at + 12);
    if (hi > 0x1FFFFF) return null;
    size = hi * 0x100000000 + lo;
    headerLen = 16;
  }
  if (size != 0 && size < headerLen) return null;
  return (type, headerLen, size);
}

/// Whether a picture is described there, and its Dolby Vision record.
(bool, DoviConfig?) _sampleEntries(Uint8List b, int start, int end, void Function(VideoConfig)? onVideo) {
  var at = start;
  var video = false;
  while (at + 8 <= end) {
    final h = _boxHeader(b, at);
    if (h == null) break;
    final (type, hl, size) = h;
    final entryEnd = size == 0 ? end : at + size;
    if (entryEnd > end || entryEnd <= at) break;
    // visual sample entry: 78 bytes of fixed fields, then child boxes
    final childStart = at + hl + 78;
    if (const {
          'hvc1',
          'hev1',
          'dvh1',
          'dvhe',
          'avc1',
          'avc3',
          'dva1',
          'dvav',
          'av01',
          'dav1',
        }.contains(type) &&
        childStart < entryEnd) {
      video = true;
      DoviConfig? dovi;
      var c = childStart;
      while (c + 8 <= entryEnd) {
        final ch = _boxHeader(b, c);
        if (ch == null) break;
        final (ct, chl, csize) = ch;
        if (csize < chl || c + csize > entryEnd) break;
        final data = Uint8List.sublistView(b, c + chl, c + csize);
        if (ct == 'dvcC' || ct == 'dvvC' || ct == 'dvwC') dovi ??= DoviConfig.fromRecord(data);
        if (ct == 'hvcC' || ct == 'avcC') {
          final video = ct == 'hvcC' ? VideoConfig.fromHvcC(data) : VideoConfig.fromAvcC(data);
          if (video != null) onVideo?.call(video);
        }
        c += csize;
      }
      if (dovi != null) return (true, dovi);
    }
    at = entryEnd;
  }
  return (video, null);
}

// ---- Matroska ----------------------------------------------------------------------------------

const _idSegment = 0x18538067;
const _idTracks = 0x1654AE6B;
const _idTrackEntry = 0xAE;
const _idCodecId = 0x86;
const _idTrackType = 0x83; // 1: picture
const _idDefaultDuration = 0x23E383; // of one picture, in nanoseconds
const _idCodecPrivate = 0x63A2;
const _idBlockAdditionMapping = 0x41E4;
const _idBlockAddIdType = 0x41E7;
const _idBlockAddIdExtra = 0x41ED;
const _typeDvcC = 0x64766343; // 'dvcC'
const _typeDvvC = 0x64767643; // 'dvvC'

/// BlockAdditionMapping (type dvcC / dvvC) of a video track, read from the first bytes of a file.
DoviConfig? doviFromMatroska(Uint8List b, {void Function(VideoConfig)? onVideo, void Function(double fps)? onRate}) {
  // EBML header, then the Segment; its children up to Tracks.
  var at = 0;
  final hdr = _ebmlElement(b, at, b.length);
  if (hdr == null) return null;
  at = hdr.end;
  final seg = _ebmlElement(b, at, b.length);
  if (seg == null || seg.id != _idSegment) return null;
  at = seg.dataStart;
  final segEnd = seg.end.clamp(0, b.length);
  while (at < segEnd) {
    final e = _ebmlElement(b, at, segEnd);
    if (e == null) return null;
    if (e.id == _idTracks) {
      return _scanTracks(b, e.dataStart, e.end.clamp(0, b.length), onVideo, onRate);
    }
    at = e.end;
  }
  return null;
}

/// Whether the whole track list is in [b].
bool _tracksWithin(Uint8List b) {
  final hdr = _ebmlElement(b, 0, b.length);
  final seg = hdr == null ? null : _ebmlElement(b, hdr.end, b.length);
  var at = seg == null || seg.id != _idSegment ? b.length : seg.dataStart;
  while (at < b.length) {
    final e = _ebmlElement(b, at, b.length);
    if (e == null) return false;
    if (e.id == _idTracks) return e.end <= b.length;
    at = e.end;
  }
  return false;
}

DoviConfig? _scanTracks(
  Uint8List b,
  int start,
  int end,
  void Function(VideoConfig)? onVideo,
  void Function(double fps)? onRate,
) {
  var at = start;
  while (at < end) {
    final e = _ebmlElement(b, at, end);
    if (e == null) return null;
    if (e.id == _idTrackEntry) {
      final r = _scanTrackEntry(b, e.dataStart, e.end.clamp(0, end), onVideo, onRate);
      if (r != null) return r;
    }
    at = e.end;
  }
  return null;
}

DoviConfig? _scanTrackEntry(
  Uint8List b,
  int start,
  int end,
  void Function(VideoConfig)? onVideo,
  void Function(double fps)? onRate,
) {
  var at = start;
  var kind = 0, nanoseconds = 0;
  DoviConfig? dovi;
  String? codec;
  Uint8List? private;
  while (at < end) {
    final e = _ebmlElement(b, at, end);
    if (e == null) break;
    if (e.id == _idBlockAdditionMapping) {
      int? type;
      Uint8List? extra;
      var c = e.dataStart;
      final cEnd = e.end.clamp(0, end);
      while (c < cEnd) {
        final ce = _ebmlElement(b, c, cEnd);
        if (ce == null) break;
        if (ce.id == _idBlockAddIdType) {
          type = _number(b, ce.dataStart, ce.end.clamp(0, cEnd));
        } else if (ce.id == _idBlockAddIdExtra) {
          extra = Uint8List.sublistView(b, ce.dataStart, ce.end.clamp(0, cEnd));
        }
        c = ce.end;
      }
      if ((type == _typeDvcC || type == _typeDvvC) && extra != null) {
        dovi ??= DoviConfig.fromRecord(extra);
      }
    } else if (e.id == _idTrackType) {
      kind = _number(b, e.dataStart, e.end.clamp(0, end));
    } else if (e.id == _idDefaultDuration) {
      nanoseconds = _number(b, e.dataStart, e.end.clamp(0, end));
    } else if (e.id == _idCodecId) {
      codec = String.fromCharCodes(b, e.dataStart, e.end.clamp(0, end));
    } else if (e.id == _idCodecPrivate) {
      private = Uint8List.sublistView(b, e.dataStart, e.end.clamp(0, end));
    }
    at = e.end;
  }
  if (kind == 1 && nanoseconds > 0) onRate?.call(1e9 / nanoseconds);
  if (private != null) {
    final video = switch (codec?.replaceAll('\x00', '')) {
      'V_MPEGH/ISO/HEVC' => VideoConfig.fromHvcC(private),
      'V_MPEG4/ISO/AVC' => VideoConfig.fromAvcC(private),
      _ => null,
    };
    if (video != null) onVideo?.call(video);
  }
  return dovi;
}

int _number(Uint8List b, int start, int end) {
  var v = 0;
  for (var i = start; i < end; i++) {
    v = (v << 8) | b[i];
  }
  return v;
}

class _Ebml {
  const _Ebml(this.id, this.dataStart, this.end);
  final int id;
  final int dataStart;
  final int end;
}

/// Element header at [at]; [end] is exclusive. Unknown sizes run to [limit].
_Ebml? _ebmlElement(Uint8List b, int at, int limit) {
  if (at >= limit || at >= b.length) return null;
  final first = b[at];
  if (first == 0) return null;
  final idLen = _vintLength(first);
  if (idLen > 4 || at + idLen >= b.length) return null;
  var id = 0;
  for (var i = 0; i < idLen; i++) {
    id = (id << 8) | b[at + i];
  }
  final sAt = at + idLen;
  final sFirst = b[sAt];
  if (sFirst == 0) return null;
  final sLen = _vintLength(sFirst);
  if (sAt + sLen > b.length) return null;
  var size = sFirst & ((1 << (8 - sLen)) - 1);
  var allOnes = size == (1 << (8 - sLen)) - 1;
  for (var i = 1; i < sLen; i++) {
    size = (size << 8) | b[sAt + i];
    if (b[sAt + i] != 0xFF) allOnes = false;
  }
  final dataStart = sAt + sLen;
  final end = allOnes ? limit : dataStart + size;
  return _Ebml(id, dataStart, end);
}

int _vintLength(int first) {
  var n = 1;
  var mask = 0x80;
  while (n <= 8 && first & mask == 0) {
    n++;
    mask >>= 1;
  }
  return n;
}

int _u32(Uint8List b, int at) =>
    (b[at] << 24) | (b[at + 1] << 16) | (b[at + 2] << 8) | b[at + 3];
String _fourcc(Uint8List b, int at) =>
    String.fromCharCodes(b.sublist(at, at + 4));
