/// Reads the Dolby Vision configuration record out of the container header, so a DV file is
/// recognised from its own metadata (never from its name) before the decoder is chosen.
///
/// libmpv 0.3x reports no DV profile and Media3 reports only `dvhe.PP.LL` (no base-layer
/// compatibility id), but the id is what tells "HDR10-compatible base layer" (P7, P8.1) from "no
/// compatible layer" (P5): it sits in the `dvcC`/`dvvC` record of MP4 and in the
/// BlockAdditionMapping of Matroska. Plain files return null. Costs one ranged request of at most
/// 1 MB (+ the `moov` box when an MP4 keeps it at the end).
library;

import 'dart:async';
import 'dart:io';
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
        if (out.length >= length) break; // a server that ignores Range sends 200: stop at what is needed
      }
      final all = out.takeBytes();
      return all.length > length ? Uint8List.sublistView(all, 0, length) : all;
    } on Object {
      return null;
    }
  }

  void close() => _client?.close(force: true);
}

const _headBytes = 1 << 20;
const _maxMoov = 16 << 20;

/// The file's Dolby Vision record, or null (not DV, not readable, container not understood). [onVideo] is given what the
/// same header says about the picture, for HEVC and H.264.
Future<DoviConfig?> probeDolbyVision(RangeSource src, {void Function(VideoConfig)? onVideo}) async {
  final head = await src.read(0, _headBytes);
  if (head == null || head.length < 12) return null;
  if (head[0] == 0x1A &&
      head[1] == 0x45 &&
      head[2] == 0xDF &&
      head[3] == 0xA3) {
    return doviFromMatroska(head, onVideo: onVideo);
  }
  if (_fourcc(head, 4) == 'ftyp') return _probeMp4(src, head, onVideo);
  return null;
}

// ---- MP4 ---------------------------------------------------------------------------------------

Future<DoviConfig?> _probeMp4(RangeSource src, Uint8List head, void Function(VideoConfig)? onVideo) async {
  var offset = 0;
  var buf = head;
  var bufStart = 0;
  for (var hops = 0; hops < 12; hops++) {
    final rel = offset - bufStart;
    if (rel < 0 || rel + 8 > buf.length) {
      final next = await src.read(offset, 16);
      if (next == null || next.length < 8) return null;
      buf = next;
      bufStart = offset;
      continue;
    }
    final h = _boxHeader(buf, rel);
    if (h == null) return null;
    final (type, headerLen, size) = h;
    final total = size == 0 ? null : size; // 0: to the end of the file
    if (type == 'moov') {
      if (total == null || total > _maxMoov) return null;
      final end = rel + total;
      final Uint8List moov;
      if (end <= buf.length) {
        moov = Uint8List.sublistView(buf, rel, end);
      } else {
        final got = await src.read(offset, total);
        if (got == null || got.length < total) return null;
        moov = got;
      }
      return doviFromMoov(moov, onVideo: onVideo);
    }
    if (total == null) return null;
    offset += total;
  }
  return null;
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

/// Walks moov → trak → mdia → minf → stbl → stsd → sample entries → dvcC/dvvC.
DoviConfig? doviFromMoov(Uint8List moov, {void Function(VideoConfig)? onVideo}) {
  DoviConfig? walk(int start, int end, int depth) {
    var at = start;
    while (at + 8 <= end) {
      final h = _boxHeader(moov, at);
      if (h == null) return null;
      final (type, hl, size) = h;
      final boxEnd = size == 0 ? end : at + size;
      if (boxEnd > end || boxEnd <= at) return null;
      switch (type) {
        case 'moov' || 'trak' || 'mdia' || 'minf' || 'stbl':
          if (depth < 8) {
            final r = walk(at + hl, boxEnd, depth + 1);
            if (r != null) return r;
          }
        case 'stsd':
          // version/flags (4) + entry count (4), then the sample entries as boxes
          final r = _sampleEntries(moov, at + hl + 8, boxEnd, onVideo);
          if (r != null) return r;
      }
      at = boxEnd;
    }
    return null;
  }

  return walk(0, moov.length, 0);
}

DoviConfig? _sampleEntries(Uint8List b, int start, int end, void Function(VideoConfig)? onVideo) {
  var at = start;
  while (at + 8 <= end) {
    final h = _boxHeader(b, at);
    if (h == null) return null;
    final (type, hl, size) = h;
    final entryEnd = size == 0 ? end : at + size;
    if (entryEnd > end || entryEnd <= at) return null;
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
      if (dovi != null) return dovi;
    }
    at = entryEnd;
  }
  return null;
}

// ---- Matroska ----------------------------------------------------------------------------------

const _idSegment = 0x18538067;
const _idTracks = 0x1654AE6B;
const _idTrackEntry = 0xAE;
const _idCodecId = 0x86;
const _idCodecPrivate = 0x63A2;
const _idBlockAdditionMapping = 0x41E4;
const _idBlockAddIdType = 0x41E7;
const _idBlockAddIdExtra = 0x41ED;
const _typeDvcC = 0x64766343; // 'dvcC'
const _typeDvvC = 0x64767643; // 'dvvC'

/// BlockAdditionMapping (type dvcC / dvvC) of a video track, read from the first bytes of a file.
DoviConfig? doviFromMatroska(Uint8List b, {void Function(VideoConfig)? onVideo}) {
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
      return _scanTracks(b, e.dataStart, e.end.clamp(0, b.length), onVideo);
    }
    at = e.end;
  }
  return null;
}

DoviConfig? _scanTracks(Uint8List b, int start, int end, void Function(VideoConfig)? onVideo) {
  var at = start;
  while (at < end) {
    final e = _ebmlElement(b, at, end);
    if (e == null) return null;
    if (e.id == _idTrackEntry) {
      final r = _scanTrackEntry(b, e.dataStart, e.end.clamp(0, end), onVideo);
      if (r != null) return r;
    }
    at = e.end;
  }
  return null;
}

DoviConfig? _scanTrackEntry(Uint8List b, int start, int end, void Function(VideoConfig)? onVideo) {
  var at = start;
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
          var v = 0;
          for (var i = ce.dataStart; i < ce.end.clamp(0, cEnd); i++) {
            v = (v << 8) | b[i];
          }
          type = v;
        } else if (ce.id == _idBlockAddIdExtra) {
          extra = Uint8List.sublistView(b, ce.dataStart, ce.end.clamp(0, cEnd));
        }
        c = ce.end;
      }
      if ((type == _typeDvcC || type == _typeDvvC) && extra != null) {
        dovi ??= DoviConfig.fromRecord(extra);
      }
    } else if (e.id == _idCodecId) {
      codec = String.fromCharCodes(b, e.dataStart, e.end.clamp(0, end));
    } else if (e.id == _idCodecPrivate) {
      private = Uint8List.sublistView(b, e.dataStart, e.end.clamp(0, end));
    }
    at = e.end;
  }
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
