import 'package:flutter_test/flutter_test.dart';
import 'package:torbox_strm_player/cast/dlna/avtransport.dart';
import 'package:torbox_strm_player/cast/dlna/device.dart';
import 'package:torbox_strm_player/cast/dlna/ssdp.dart';
import 'package:torbox_strm_player/cast/dlna/subtitle_srt.dart';
import 'package:xml/xml.dart';

// trimmed from a Samsung Tizen TV description (embedded-device layout, relative URLs, no URLBase)
const samsung = '''<?xml version="1.0"?>
<root xmlns="urn:schemas-upnp-org:device-1-0" xmlns:sec="http://www.sec.co.kr/dlna">
 <specVersion><major>1</major><minor>0</minor></specVersion>
 <device>
  <deviceType>urn:schemas-upnp-org:device:MediaRenderer:1</deviceType>
  <friendlyName>[TV] Samsung Q60 Series (55)</friendlyName>
  <manufacturer>Samsung Electronics</manufacturer>
  <modelName>QA55Q60BAKXXV</modelName>
  <UDN>uuid:0a1b2c3d-0000-1000-8000-aabbccddeeff</UDN>
  <serviceList>
   <service><serviceType>urn:schemas-upnp-org:service:RenderingControl:1</serviceType>
    <controlURL>/upnp/control/RenderingControl1</controlURL></service>
   <service><serviceType>urn:schemas-upnp-org:service:ConnectionManager:1</serviceType>
    <controlURL>/upnp/control/ConnectionManager1</controlURL></service>
   <service><serviceType>urn:schemas-upnp-org:service:AVTransport:1</serviceType>
    <controlURL>/upnp/control/AVTransport1</controlURL></service>
  </serviceList>
 </device>
</root>''';

// LG webOS style: URLBase + controlURL without leading slash, renderer as embedded device
const lg = '''<root xmlns="urn:schemas-upnp-org:device-1-0">
 <URLBase>http://192.168.1.30:1541/</URLBase>
 <device>
  <deviceType>urn:schemas-upnp-org:device:Basic:1</deviceType>
  <friendlyName>LG root</friendlyName>
  <deviceList><device>
   <deviceType>urn:schemas-upnp-org:device:MediaRenderer:1</deviceType>
   <friendlyName>[LG] webOS TV OLED55C1PVB</friendlyName>
   <manufacturer>LG Electronics</manufacturer>
   <UDN>uuid:lg-renderer</UDN>
   <serviceList><service>
    <serviceType>urn:schemas-upnp-org:service:AVTransport:1</serviceType>
    <controlURL>AVTransport/control</controlURL>
   </service></serviceList>
  </device></deviceList>
 </device>
</root>''';

void main() {
  test('Samsung description: relative controlURL against the location', () {
    final r = parseDeviceDescription(samsung, Uri.parse('http://192.168.1.20:9197/dmr'))!;
    expect(r.name, '[TV] Samsung Q60 Series (55)');
    expect(r.avTransport.toString(), 'http://192.168.1.20:9197/upnp/control/AVTransport1');
    expect(r.renderingControl.toString(), 'http://192.168.1.20:9197/upnp/control/RenderingControl1');
    expect(r.brand, 'samsung');
    expect(r.udn, 'uuid:0a1b2c3d-0000-1000-8000-aabbccddeeff');
  });

  test('LG description: URLBase, embedded renderer device', () {
    final r = parseDeviceDescription(lg, Uri.parse('http://192.168.1.30:1541/description.xml'))!;
    expect(r.name, '[LG] webOS TV OLED55C1PVB');
    expect(r.avTransport.toString(), 'http://192.168.1.30:1541/AVTransport/control');
    expect(r.brand, 'lg');
  });

  test('not a renderer / garbage', () {
    expect(parseDeviceDescription('<root><device><friendlyName>NAS</friendlyName></device></root>', Uri.parse('http://x/')), isNull);
    expect(parseDeviceDescription('not xml', Uri.parse('http://x/')), isNull);
  });

  test('SSDP answer LOCATION', () {
    const pkt = 'HTTP/1.1 200 OK\r\nCACHE-CONTROL: max-age=1800\r\nlocation: http://192.168.1.20:9197/dmr\r\nST: urn:schemas-upnp-org:device:MediaRenderer:1\r\n\r\n';
    expect(ssdpLocation(pkt).toString(), 'http://192.168.1.20:9197/dmr');
    expect(ssdpLocation('NOTIFY * HTTP/1.1\r\nNT: x\r\n\r\n'), isNull);
    expect(mSearch('urn:x'), contains('MAN: "ssdp:discover"'));
  });

  test('UPnP time', () {
    expect(parseUpnpTime('01:02:03'), const Duration(hours: 1, minutes: 2, seconds: 3));
    expect(parseUpnpTime('0:00:05.500'), const Duration(seconds: 5, milliseconds: 500));
    expect(parseUpnpTime('NOT_IMPLEMENTED'), isNull);
    expect(formatUpnpTime(const Duration(hours: 2, seconds: 7)), '02:00:07');
  });

  test('mime from the link extension', () {
    expect(mimeFor(Uri.parse('https://s/s/abc.mkv?sig=1')), 'video/x-matroska');
    expect(mimeFor(Uri.parse('https://s/s/abc.mp4')), 'video/mp4');
    expect(mimeFor(Uri.parse('https://s/s/abc.m2ts')), 'video/mp2t');
  });

  test('DIDL is valid XML, escapes, announces subtitles every way', () {
    final d = buildDidl(
      title: 'Tom & Jerry <2>',
      url: Uri.parse('http://10.0.0.2:8000/v/ab.mkv?a=1&b=2'),
      mime: 'video/x-matroska',
      size: 123,
      duration: const Duration(minutes: 90),
      subtitle: Uri.parse('http://10.0.0.2:8000/t/cd.srt'),
    );
    final doc = XmlDocument.parse(d);
    expect(doc.findAllElements('dc:title').single.innerText, 'Tom & Jerry <2>');
    final res = doc.findAllElements('res').toList();
    expect(res.first.innerText, 'http://10.0.0.2:8000/v/ab.mkv?a=1&b=2');
    expect(res.first.getAttribute('protocolInfo'), startsWith('http-get:*:video/x-matroska:DLNA.ORG_OP=01'));
    expect(res.first.getAttribute('duration'), '01:30:00.000');
    expect(res[1].getAttribute('protocolInfo'), 'http-get:*:text/srt:*');
    expect(doc.findAllElements('sec:CaptionInfoEx').single.innerText, 'http://10.0.0.2:8000/t/cd.srt');
    expect(doc.findAllElements('pv:subtitleFileUri').single.innerText, 'http://10.0.0.2:8000/t/cd.srt');
  });

  test('subtitles to SRT: WebVTT, ASS, SRT unchanged', () {
    const vtt = 'WEBVTT\n\n00:00:01.000 --> 00:00:02.500 align:start\n<i>Xin chào</i>\n\n00:01.000 --> 00:03.000\nHai\n';
    expect(toSrt(vtt), '1\r\n00:00:01,000 --> 00:00:02,500\r\nXin chào\r\n\r\n2\r\n00:00:01,000 --> 00:00:03,000\r\nHai\r\n\r\n');
    const ass = '[Script Info]\nTitle: x\n\n[Events]\nFormat: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\n'
        'Dialogue: 0,0:00:05.20,0:00:07.00,Default,,0,0,0,,{\\an8}Dòng một\\NDòng, hai\n'
        'Dialogue: 0,0:00:01.00,0:00:02.00,Sign,,0,0,0,,{\\p1}m 0 0 l 10 10{\\p0}\n';
    expect(toSrt(ass), '1\r\n00:00:05,200 --> 00:00:07,000\r\nDòng một\nDòng, hai\r\n\r\n');
    const srt = '1\n00:00:01,000 --> 00:00:02,000\nA\n';
    expect(toSrt(srt), srt);
  });
}
