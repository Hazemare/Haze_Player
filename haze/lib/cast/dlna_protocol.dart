/// DLNA / UPnP AVTransport 协议纯函数：SSDP 发现报文、设备描述解析、
/// SOAP 控制报文与响应解析、DIDL-Lite 元数据。
///
/// 全部不碰网络，单测直接锁定报文形状；网络 IO 在 dlna_cast.dart。
/// 为什么手写而不是引 UPnP 库：需要的只有 MediaRenderer 的
/// AVTransport 一小块（发现 + SetAVTransportURI/Play/Pause/Stop/Seek/
/// 位置查询），手写可控且无新依赖；代价是兼容性靠真机验证，
/// 报文严格按 UPnP AVTransport:1 规范拼。
library;

/// SSDP 组播地址与端口（UPnP 规范固定值）。
const String ssdpMulticastAddress = '239.255.255.250';
const int ssdpPort = 1900;

/// 要发现的服务类型：只找能被推送播放的渲染器。
const String avTransportServiceType =
    'urn:schemas-upnp-org:service:AVTransport:1';
const String mediaRendererDeviceType =
    'urn:schemas-upnp-org:device:MediaRenderer:1';

/// SSDP M-SEARCH 报文。ST 用 MediaRenderer 设备类型，
/// 比 AVTransport 服务类型兼容性好（部分电视只应答设备类型）。
String buildSsdpSearch({int mxSeconds = 2}) {
  return 'M-SEARCH * HTTP/1.1\r\n'
      'HOST: $ssdpMulticastAddress:$ssdpPort\r\n'
      'MAN: "ssdp:discover"\r\n'
      'MX: $mxSeconds\r\n'
      'ST: $mediaRendererDeviceType\r\n'
      '\r\n';
}

/// 一次 SSDP 应答里我们关心的字段。
class SsdpResponse {
  const SsdpResponse({required this.location, this.usn = '', this.st = ''});

  /// 设备描述 XML 的 URL。
  final Uri location;
  final String usn;
  final String st;
}

/// 解析 SSDP 应答（HTTP 风格头）。没有 LOCATION 的应答直接丢弃。
SsdpResponse? parseSsdpResponse(String raw) {
  String? location;
  String usn = '';
  String st = '';
  for (final String line in raw.split(RegExp(r'\r?\n'))) {
    final int colon = line.indexOf(':');
    if (colon <= 0) continue;
    final String key = line.substring(0, colon).trim().toLowerCase();
    final String value = line.substring(colon + 1).trim();
    switch (key) {
      case 'location':
        location = value;
      case 'usn':
        usn = value;
      case 'st':
        st = value;
    }
  }
  if (location == null || location.isEmpty) return null;
  final Uri? uri = Uri.tryParse(location);
  if (uri == null || !uri.hasScheme) return null;
  return SsdpResponse(location: uri, usn: usn, st: st);
}

/// 从设备描述 XML 里解析出的渲染器信息。
class DlnaRenderer {
  const DlnaRenderer({
    required this.name,
    required this.descriptionUrl,
    required this.controlUrl,
    this.manufacturer = '',
    this.model = '',
    this.udn = '',
  });

  final String name;
  final Uri descriptionUrl;

  /// AVTransport 的 SOAP 控制端点（已解析为绝对 URL）。
  final Uri controlUrl;
  final String manufacturer;
  final String model;
  final String udn;

  String get subtitle => <String>[
        if (manufacturer.isNotEmpty) manufacturer,
        if (model.isNotEmpty) model,
      ].join(' · ');

  @override
  bool operator ==(Object other) =>
      other is DlnaRenderer && other.controlUrl == controlUrl;

  @override
  int get hashCode => controlUrl.hashCode;
}

String? _xmlTag(String xml, String tag) {
  final RegExp re = RegExp(
    '<(?:[\\w.-]+:)?$tag(?:\\s[^>]*)?>(.*?)</(?:[\\w.-]+:)?$tag>',
    dotAll: true,
    caseSensitive: false,
  );
  final RegExpMatch? m = re.firstMatch(xml);
  if (m == null) return null;
  return xmlUnescape(m.group(1)!.trim());
}

/// 解析设备描述 XML，找 AVTransport 服务的 controlURL。
/// 找不到 AVTransport（不是渲染器/只是媒体服务器）返回 null。
DlnaRenderer? parseDeviceDescription(String xml, Uri descriptionUrl) {
  // controlURL 必须在 AVTransport 那个 <service> 块里取，
  // 全文第一个 controlURL 可能是 RenderingControl/ConnectionManager 的。
  final RegExp serviceRe = RegExp(
    r'<(?:[\w.-]+:)?service(?:\s[^>]*)?>(.*?)</(?:[\w.-]+:)?service>',
    dotAll: true,
    caseSensitive: false,
  );
  String? controlPath;
  for (final RegExpMatch m in serviceRe.allMatches(xml)) {
    final String block = m.group(1)!;
    final String? type = _xmlTag(block, 'serviceType');
    if (type != null && type.contains('AVTransport')) {
      controlPath = _xmlTag(block, 'controlURL');
      break;
    }
  }
  if (controlPath == null || controlPath.isEmpty) return null;

  // URLBase 优先（部分设备 controlURL 相对 URLBase 而非描述 URL）。
  final String? urlBase = _xmlTag(xml, 'URLBase');
  final Uri base = (urlBase != null && urlBase.isNotEmpty)
      ? (Uri.tryParse(urlBase) ?? descriptionUrl)
      : descriptionUrl;
  final Uri controlUrl = base.resolve(controlPath);

  return DlnaRenderer(
    name: _xmlTag(xml, 'friendlyName') ?? 'DLNA 设备',
    descriptionUrl: descriptionUrl,
    controlUrl: controlUrl,
    manufacturer: _xmlTag(xml, 'manufacturer') ?? '',
    model: _xmlTag(xml, 'modelName') ?? '',
    udn: _xmlTag(xml, 'UDN') ?? '',
  );
}

/// XML 转义（DIDL 与 SOAP 参数里的标题/URL 都要过这一道）。
String xmlEscape(String value) => value
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&apos;');

String xmlUnescape(String value) => value
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&apos;', "'")
    .replaceAll('&amp;', '&');

/// DIDL-Lite 元数据：渲染器靠它知道标题与媒体类型，
/// protocolInfo 的 DLNA 标志让电视愿意走 Range 拉流。
String buildDidlLite({
  required String title,
  required String url,
  required String mime,
  required bool isVideo,
  String artist = '',
  String album = '',
}) {
  final String upnpClass =
      isVideo ? 'object.item.videoItem' : 'object.item.audioItem.musicTrack';
  final StringBuffer b = StringBuffer()
    ..write(
      '<DIDL-Lite xmlns="urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/" '
      'xmlns:dc="http://purl.org/dc/elements/1.1/" '
      'xmlns:upnp="urn:schemas-upnp-org:metadata-1-0/upnp/">'
      '<item id="0" parentID="-1" restricted="1">'
      '<dc:title>${xmlEscape(title)}</dc:title>',
    );
  if (artist.isNotEmpty) {
    b.write('<upnp:artist>${xmlEscape(artist)}</upnp:artist>');
  }
  if (album.isNotEmpty) {
    b.write('<upnp:album>${xmlEscape(album)}</upnp:album>');
  }
  b.write(
    '<upnp:class>$upnpClass</upnp:class>'
    '<res protocolInfo="http-get:*:${xmlEscape(mime)}:'
    'DLNA.ORG_OP=01;DLNA.ORG_CI=0;DLNA.ORG_FLAGS=01700000000000000000000000000000">'
    '${xmlEscape(url)}</res>'
    '</item></DIDL-Lite>',
  );
  return b.toString();
}

/// AVTransport SOAP 动作。
enum AvTransportAction {
  setUri('SetAVTransportURI'),
  play('Play'),
  pause('Pause'),
  stop('Stop'),
  seek('Seek'),
  getPositionInfo('GetPositionInfo'),
  getTransportInfo('GetTransportInfo');

  const AvTransportAction(this.soapName);
  final String soapName;

  String get soapAction => '"$avTransportServiceType#$soapName"';
}

/// 拼 SOAP 信封。[args] 按顺序写入，值已转义由调用方保证？
/// 这里统一转义，调用方传原文。
String buildSoapEnvelope(
  AvTransportAction action,
  Map<String, String> args,
) {
  final StringBuffer b = StringBuffer()
    ..write(
      '<?xml version="1.0" encoding="utf-8"?>'
      '<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" '
      's:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">'
      '<s:Body>'
      '<u:${action.soapName} xmlns:u="$avTransportServiceType">'
      '<InstanceID>0</InstanceID>',
    );
  args.forEach((String k, String v) {
    b.write('<$k>${xmlEscape(v)}</$k>');
  });
  b.write('</u:${action.soapName}></s:Body></s:Envelope>');
  return b.toString();
}

/// SetAVTransportURI 的完整报文（含 DIDL 元数据二次转义——
/// DIDL 作为 SOAP 参数值，里面的 < 必须转成 &lt;，这是规范要求，
/// 不是双重转义 bug）。
String buildSetUriEnvelope({
  required String url,
  required String title,
  required String mime,
  required bool isVideo,
  String artist = '',
  String album = '',
}) {
  return buildSoapEnvelope(AvTransportAction.setUri, <String, String>{
    'CurrentURI': url,
    'CurrentURIMetaData': buildDidlLite(
      title: title,
      url: url,
      mime: mime,
      isVideo: isVideo,
      artist: artist,
      album: album,
    ),
  });
}

String buildPlayEnvelope() =>
    buildSoapEnvelope(AvTransportAction.play, <String, String>{'Speed': '1'});

String buildPauseEnvelope() =>
    buildSoapEnvelope(AvTransportAction.pause, const <String, String>{});

String buildStopEnvelope() =>
    buildSoapEnvelope(AvTransportAction.stop, const <String, String>{});

String buildSeekEnvelope(Duration target) => buildSoapEnvelope(
      AvTransportAction.seek,
      <String, String>{'Unit': 'REL_TIME', 'Target': formatDlnaTime(target)},
    );

String buildGetPositionEnvelope() => buildSoapEnvelope(
      AvTransportAction.getPositionInfo,
      const <String, String>{},
    );

String buildGetTransportEnvelope() => buildSoapEnvelope(
      AvTransportAction.getTransportInfo,
      const <String, String>{},
    );

/// DLNA 时间格式 H:MM:SS。
String formatDlnaTime(Duration d) {
  final int total = d.inSeconds < 0 ? 0 : d.inSeconds;
  final int h = total ~/ 3600;
  final int m = (total % 3600) ~/ 60;
  final int s = total % 60;
  return '$h:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
}

/// 解析 H:MM:SS / HH:MM:SS(.mmm)。NOT_IMPLEMENTED 等返回 null。
Duration? parseDlnaTime(String? raw) {
  if (raw == null) return null;
  final List<String> parts = raw.trim().split(':');
  if (parts.length != 3) return null;
  final int? h = int.tryParse(parts[0]);
  final int? m = int.tryParse(parts[1]);
  final double? s = double.tryParse(parts[2]);
  if (h == null || m == null || s == null) return null;
  return Duration(hours: h, minutes: m, milliseconds: (s * 1000).round());
}

/// GetPositionInfo 响应。
class DlnaPosition {
  const DlnaPosition({this.position, this.duration, this.trackUri = ''});

  final Duration? position;
  final Duration? duration;
  final String trackUri;
}

DlnaPosition parsePositionInfo(String xml) {
  return DlnaPosition(
    position: parseDlnaTime(_xmlTag(xml, 'RelTime')),
    duration: parseDlnaTime(_xmlTag(xml, 'TrackDuration')),
    trackUri: _xmlTag(xml, 'TrackURI') ?? '',
  );
}

/// GetTransportInfo 的 CurrentTransportState（PLAYING/PAUSED_PLAYBACK/
/// STOPPED/TRANSITIONING/NO_MEDIA_PRESENT…），取不到返回空串。
String parseTransportState(String xml) =>
    _xmlTag(xml, 'CurrentTransportState') ?? '';

/// SOAP Fault 里的 errorDescription，没有 Fault 返回 null。
String? parseSoapFault(String xml) {
  if (!xml.contains('Fault')) return null;
  return _xmlTag(xml, 'errorDescription') ??
      _xmlTag(xml, 'faultstring') ??
      '设备返回错误';
}

/// 从本机网卡地址里挑局域网 IPv4：优先私有网段，跳过回环/链路本地。
/// 电视要能回连这个地址拉流，挑错（比如挑到 VPN/移动数据地址）就投不出去。
String? pickLanIpv4(List<String> addresses) {
  final List<String> candidates = <String>[
    for (final String a in addresses)
      if (_isPrivateIpv4(a)) a,
  ];
  if (candidates.isEmpty) return null;
  // 192.168.* 最常见于家庭 Wi-Fi，优先；其次 10.*、172.16-31.*。
  candidates.sort((String a, String b) => _lanRank(a).compareTo(_lanRank(b)));
  return candidates.first;
}

bool _isPrivateIpv4(String a) {
  final List<int?> parts =
      a.split('.').map((String p) => int.tryParse(p)).toList();
  if (parts.length != 4 || parts.any((int? p) => p == null)) return false;
  final int first = parts[0]!;
  final int second = parts[1]!;
  if (first == 192 && second == 168) return true;
  if (first == 10) return true;
  if (first == 172 && second >= 16 && second <= 31) return true;
  return false;
}

int _lanRank(String a) {
  if (a.startsWith('192.168.')) return 0;
  if (a.startsWith('10.')) return 1;
  return 2;
}
