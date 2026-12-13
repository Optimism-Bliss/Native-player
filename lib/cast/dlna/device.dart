/// A DLNA / UPnP Media Renderer (TV, box, receiver) found on the local network, parsed from its device description.
library;

import 'package:xml/xml.dart';

class DlnaRenderer {
  const DlnaRenderer({
    required this.udn,
    required this.name,
    required this.location,
    required this.avTransport,
    this.renderingControl,
    this.connectionManager,
    this.manufacturer = '',
    this.model = '',
  });

  /// Unique device name (uuid:…), stable across restarts: used to remember the last TV.
  final String udn;
  final String name;
  final Uri location;

  /// controlURL of the AVTransport service (SetAVTransportURI, Play, Pause, Seek, GetPositionInfo…).
  final Uri avTransport;
  final Uri? renderingControl;
  final Uri? connectionManager;
  final String manufacturer;
  final String model;

  String get host => location.host;

  /// "Samsung", "LG", … for per-brand quirks (subtitles).
  String get brand {
    final m = '$manufacturer $model $name'.toLowerCase();
    if (m.contains('samsung')) return 'samsung';
    if (m.contains('lg ') || m.startsWith('lg') || m.contains('webos') || m.contains('lg electronics')) return 'lg';
    if (m.contains('sony')) return 'sony';
    return 'other';
  }

  @override
  String toString() => '$name ($manufacturer $model, ${location.host})';
}

String? _text(XmlElement e, String local) {
  final c = e.childElements.where((x) => x.name.local == local).firstOrNull;
  final t = c?.innerText.trim();
  return t == null || t.isEmpty ? null : t;
}

/// Parses a UPnP device description. Returns null when no device in it has an AVTransport service (not a renderer).
/// Handles embedded devices and relative / absolute controlURLs, with or without URLBase.
DlnaRenderer? parseDeviceDescription(String body, Uri location) {
  final XmlDocument doc;
  try {
    doc = XmlDocument.parse(body);
  } on Object {
    return null;
  }
  final root = doc.rootElement;
  final baseText = _text(root, 'URLBase');
  final base = baseText != null ? (Uri.tryParse(baseText) ?? location) : location;
  for (final dev in root.descendants.whereType<XmlElement>().where((e) => e.name.local == 'device')) {
    Uri? av, rc, cm;
    final list = dev.childElements.where((e) => e.name.local == 'serviceList').firstOrNull;
    if (list == null) continue;
    for (final s in list.childElements.where((e) => e.name.local == 'service')) {
      final type = _text(s, 'serviceType') ?? '';
      final ctl = _text(s, 'controlURL');
      if (ctl == null) continue;
      final url = base.resolve(ctl);
      if (type.contains(':AVTransport:')) av = url;
      if (type.contains(':RenderingControl:')) rc = url;
      if (type.contains(':ConnectionManager:')) cm = url;
    }
    if (av == null) continue;
    return DlnaRenderer(
      udn: _text(dev, 'UDN') ?? location.toString(),
      name: _text(dev, 'friendlyName') ?? location.host,
      location: location,
      avTransport: av,
      renderingControl: rc,
      connectionManager: cm,
      manufacturer: _text(dev, 'manufacturer') ?? '',
      model: _text(dev, 'modelName') ?? '',
    );
  }
  return null;
}
