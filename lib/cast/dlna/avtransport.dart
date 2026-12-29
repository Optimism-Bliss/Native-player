/// UPnP AVTransport control (SOAP) and the DIDL-Lite metadata sent with the link.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:xml/xml.dart';

import 'device.dart';

class DlnaError implements Exception {
  DlnaError(this.message, {this.code});
  final String message;
  final int? code;
  @override
  String toString() => code == null ? message : '$message ($code)';
}

String xmlEscape(String s) =>
    s.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;').replaceAll('"', '&quot;').replaceAll("'", '&apos;');

/// "01:02:03" / "1:02:03.500" / "NOT_IMPLEMENTED" -> Duration (null when unknown).
Duration? parseUpnpTime(String? s) {
  if (s == null) return null;
  final m = RegExp(r'^(\d+):(\d{1,2}):(\d{1,2})(?:\.(\d+))?').firstMatch(s.trim());
  if (m == null) return null;
  final ms = m[4] == null ? 0 : (double.parse('0.${m[4]}') * 1000).round();
  return Duration(hours: int.parse(m[1]!), minutes: int.parse(m[2]!), seconds: int.parse(m[3]!), milliseconds: ms);
}

String formatUpnpTime(Duration d) {
  final s = d.inSeconds;
  String two(int n) => n.toString().padLeft(2, '0');
  return '${two(s ~/ 3600)}:${two(s ~/ 60 % 60)}:${two(s % 60)}';
}

/// MIME type for a video link from its extension (the server's /s/ links end with it).
String mimeFor(Uri url) {
  final p = url.path.toLowerCase();
  final ext = p.contains('.') ? p.substring(p.lastIndexOf('.') + 1) : '';
  return switch (ext) {
    'mp4' || 'm4v' => 'video/mp4',
    'mkv' => 'video/x-matroska',
    'webm' => 'video/webm',
    'avi' => 'video/x-msvideo',
    'ts' || 'm2ts' || 'mts' => 'video/mp2t',
    'mov' => 'video/quicktime',
    'wmv' => 'video/x-ms-wmv',
    'mpg' || 'mpeg' => 'video/mpeg',
    'flv' => 'video/x-flv',
    _ => 'video/x-matroska',
  };
}

/// DLNA flags: streaming transfer, byte seek (OP=01), not transcoded. Needed by Samsung / LG / Sony to accept a link.
const dlnaFeatures = 'DLNA.ORG_OP=01;DLNA.ORG_CI=0;DLNA.ORG_FLAGS=01700000000000000000000000000000';

/// DIDL-Lite item for SetAVTransportURI. Subtitles are announced the ways TVs look for them:
/// Samsung `sec:CaptionInfoEx`, a second `res` with text/srt (LG, Sony, many others), and `pv:subtitleFileUri`
/// (Panasonic / some Android renderers).
String buildDidl({
  required String title,
  required Uri url,
  required String mime,
  int? size,
  Duration? duration,
  Uri? subtitle,
}) {
  final t = xmlEscape(title);
  final u = xmlEscape(url.toString());
  final attrs = StringBuffer('protocolInfo="http-get:*:$mime:$dlnaFeatures"');
  if (size != null && size > 0) attrs.write(' size="$size"');
  if (duration != null && duration > Duration.zero) attrs.write(' duration="${formatUpnpTime(duration)}.000"');
  final sub = subtitle == null ? null : xmlEscape(subtitle.toString());
  return '<DIDL-Lite xmlns="urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/" '
      'xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:upnp="urn:schemas-upnp-org:metadata-1-0/upnp/" '
      'xmlns:dlna="urn:schemas-dlna-org:metadata-1-0/" xmlns:sec="http://www.sec.co.kr/" '
      'xmlns:pv="http://www.pv.com/pvns/">'
      '<item id="0" parentID="-1" restricted="1">'
      '<dc:title>$t</dc:title>'
      '<upnp:class>object.item.videoItem.movie</upnp:class>'
      '<res $attrs>$u</res>'
      '${sub == null ? '' : '<res protocolInfo="http-get:*:text/srt:*">$sub</res>'
          '<sec:CaptionInfoEx sec:type="srt">$sub</sec:CaptionInfoEx>'
          '<sec:CaptionInfo sec:type="srt">$sub</sec:CaptionInfo>'
          '<pv:subtitleFileUri>$sub</pv:subtitleFileUri><pv:subtitleFileType>SRT</pv:subtitleFileType>'}'
      '</item></DIDL-Lite>';
}

class PositionInfo {
  const PositionInfo(this.position, this.duration);
  final Duration? position;
  final Duration? duration;
}

/// One renderer's AVTransport (instance 0) and RenderingControl (volume).
class AvTransport {
  AvTransport(this.renderer, {HttpClient? http}) : _http = http ?? (HttpClient()..connectionTimeout = const Duration(seconds: 4));
  final DlnaRenderer renderer;
  final HttpClient _http;
  static const _ns = 'urn:schemas-upnp-org:service:AVTransport:1';
  static const _rcNs = 'urn:schemas-upnp-org:service:RenderingControl:1';

  Future<Map<String, String>> _call(String action, [Map<String, String> args = const {}, Duration wait = const Duration(seconds: 8)]) =>
      _soap(renderer.avTransport, _ns, action, args, wait);

  /// SOAP action on a service. [wait]: some TVs (LG) fetch the media before answering SetAVTransportURI —
  /// through the phone's relay and a slow first byte that takes well over the usual few seconds.
  Future<Map<String, String>> _soap(Uri url, String ns, String action, Map<String, String> args, Duration wait) async {
    final body = StringBuffer()
      ..write('<?xml version="1.0" encoding="utf-8"?>'
          '<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">'
          '<s:Body><u:$action xmlns:u="$ns"><InstanceID>0</InstanceID>');
    args.forEach((k, v) => body.write('<$k>${xmlEscape(v)}</$k>'));
    body.write('</u:$action></s:Body></s:Envelope>');
    final bytes = utf8.encode(body.toString());
    final req = await _http.postUrl(url).timeout(const Duration(seconds: 5));
    // many renderers (libupnp, most TVs) close the connection after each request: never reuse one
    req.persistentConnection = false;
    req.headers
      ..set(HttpHeaders.contentTypeHeader, 'text/xml; charset="utf-8"')
      ..set('SOAPACTION', '"$ns#$action"')
      ..contentLength = bytes.length;
    req.add(bytes);
    final res = await req.close().timeout(wait);
    final text = await res.transform(const Utf8Decoder(allowMalformed: true)).join().timeout(wait);
    final out = <String, String>{};
    try {
      final doc = XmlDocument.parse(text);
      if (res.statusCode != 200) {
        final code = doc.descendants.whereType<XmlElement>().where((e) => e.name.local == 'errorCode').firstOrNull?.innerText;
        final desc = doc.descendants.whereType<XmlElement>().where((e) => e.name.local == 'errorDescription').firstOrNull?.innerText;
        throw DlnaError('${renderer.name}: $action bị từ chối${desc == null ? '' : ' — $desc'}', code: int.tryParse(code ?? ''));
      }
      final resp = doc.descendants.whereType<XmlElement>().where((e) => e.name.local == '${action}Response').firstOrNull;
      for (final c in resp?.childElements ?? const <XmlElement>[]) {
        out[c.name.local] = c.innerText;
      }
    } on XmlException {
      if (res.statusCode != 200) throw DlnaError('${renderer.name}: $action lỗi HTTP ${res.statusCode}');
    }
    return out;
  }

  Future<void> setUri(Uri url, String didl) =>
      _call('SetAVTransportURI', {'CurrentURI': url.toString(), 'CurrentURIMetaData': didl}, const Duration(seconds: 30));
  Future<void> play() => _call('Play', {'Speed': '1'}, const Duration(seconds: 20));
  Future<void> pause() => _call('Pause');
  Future<void> stop() => _call('Stop');
  /// Seek form the TV accepted (renderers differ: REL_TIME / ABS_TIME, "00:01:05" / "0:01:05").
  String? _seekMode;

  Future<void> seek(Duration to) async {
    String target(String m) => m.endsWith('2') ? formatUpnpTime(to) : formatUpnpTime(to).replaceFirst(RegExp(r'^0(?=\d:)'), '');
    final modes = _seekMode != null ? [_seekMode!] : const ['rel2', 'rel1', 'abs2', 'abs1'];
    Object? last;
    for (final m in modes) {
      try {
        await _call('Seek', {'Unit': m.startsWith('rel') ? 'REL_TIME' : 'ABS_TIME', 'Target': target(m)}, const Duration(seconds: 15));
        _seekMode = m;
        return;
      } on DlnaError catch (e) {
        last = e;
      }
    }
    throw last ?? DlnaError('${renderer.name}: không tua được');
  }

  /// PLAYING | PAUSED_PLAYBACK | STOPPED | TRANSITIONING | NO_MEDIA_PRESENT
  Future<String> state() async => (await _call('GetTransportInfo'))['CurrentTransportState'] ?? '';

  Future<PositionInfo> position() async {
    final r = await _call('GetPositionInfo');
    return PositionInfo(parseUpnpTime(r['RelTime']), parseUpnpTime(r['TrackDuration']));
  }

  bool get hasVolume => renderer.renderingControl != null;

  /// 0–100 (null when the TV has no RenderingControl or does not answer).
  Future<int?> volume() async {
    final rc = renderer.renderingControl;
    if (rc == null) return null;
    final r = await _soap(rc, _rcNs, 'GetVolume', {'Channel': 'Master'}, const Duration(seconds: 6));
    return int.tryParse(r['CurrentVolume'] ?? '');
  }

  Future<void> setVolume(int v) async {
    final rc = renderer.renderingControl;
    if (rc == null) return;
    await _soap(rc, _rcNs, 'SetVolume', {'Channel': 'Master', 'DesiredVolume': '${v.clamp(0, 100)}'}, const Duration(seconds: 6));
  }

  Future<bool?> muted() async {
    final rc = renderer.renderingControl;
    if (rc == null) return null;
    final r = await _soap(rc, _rcNs, 'GetMute', {'Channel': 'Master'}, const Duration(seconds: 6));
    final v = r['CurrentMute'];
    return v == null ? null : (v == '1' || v.toLowerCase() == 'true');
  }

  Future<void> setMute(bool on) async {
    final rc = renderer.renderingControl;
    if (rc == null) return;
    await _soap(rc, _rcNs, 'SetMute', {'Channel': 'Master', 'DesiredMute': on ? '1' : '0'}, const Duration(seconds: 6));
  }

  void close() => _http.close(force: true);
}
