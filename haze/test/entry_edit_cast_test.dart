import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:haze/cast/dlna_protocol.dart';
import 'package:haze/data/db/database.dart';
import 'package:haze/data/models/media_entry.dart';
import 'package:haze/data/repo/media_repo.dart';
import 'package:haze/domain/entry_edit.dart';
import 'package:haze/domain/enums.dart';

void main() {
  group('元数据草稿校验', () {
    test('正常草稿通过且归一化去空白', () {
      const MetadataDraft d = MetadataDraft(
        title: '  歌名 ',
        artist: ' 艺人',
        year: 2020,
        trackNo: 3,
      );
      expect(d.validate(), isNull);
      expect(d.normalized().title, '歌名');
      expect(d.normalized().artist, '艺人');
    });

    test('空标题/年份越界/音轨越界被拒', () {
      expect(const MetadataDraft(title: ' ').validate(), isNotNull);
      expect(
        const MetadataDraft(title: 'x', year: 999).validate(),
        isNotNull,
      );
      expect(
        const MetadataDraft(title: 'x', year: 2101).validate(),
        isNotNull,
      );
      expect(
        const MetadataDraft(title: 'x', trackNo: 0).validate(),
        isNotNull,
      );
      expect(
        const MetadataDraft(title: 'x', discNo: 1000).validate(),
        isNotNull,
      );
    });

    test('数字字段解析：空=清空，非数字交给校验报错', () {
      expect(MetadataDraft.parseOptionalInt(''), isNull);
      expect(MetadataDraft.parseOptionalInt(' 12 '), 12);
      expect(
        MetadataDraft(
          title: 'x',
          year: MetadataDraft.parseOptionalInt('abc'),
        ).validate(),
        isNotNull,
      );
    });

    test('标签写回容器范围如实', () {
      expect(tagWriteSupported('mp3'), isTrue);
      expect(tagWriteSupported('FLAC'), isTrue);
      expect(tagWriteSupported('m4a'), isTrue);
      expect(tagWriteSupported('ogg'), isFalse);
      expect(tagWriteSupported('mkv'), isFalse);
    });
  });

  group('重命名校验与标题跟随', () {
    test('合法改名通过', () {
      expect(
        validateRename(oldName: 'a.mp3', newName: 'b c.mp3'),
        isNull,
      );
    });

    test('改扩展名/路径分隔符/同名/非法字符被拒', () {
      expect(validateRename(oldName: 'a.mp3', newName: 'a.flac'), isNotNull);
      expect(validateRename(oldName: 'a.mp3', newName: 'x/a.mp3'), isNotNull);
      expect(validateRename(oldName: 'a.mp3', newName: 'a.mp3'), isNotNull);
      expect(validateRename(oldName: 'a.mp3', newName: 'a:b.mp3'), isNotNull);
      expect(validateRename(oldName: 'a.mp3', newName: '.mp3'), isNotNull);
      expect(validateRename(oldName: 'a.mp3', newName: '  '), isNotNull);
    });

    test('标题原本来自文件名才跟随，标签标题不动', () {
      expect(
        titleAfterRename(
          currentTitle: 'old',
          oldName: 'old.mp3',
          newName: 'new.mp3',
        ),
        'new',
      );
      expect(
        titleAfterRename(
          currentTitle: '标签里的歌名',
          oldName: 'old.mp3',
          newName: 'new.mp3',
        ),
        '标签里的歌名',
      );
    });

    test('相对路径只换末段；文件名推导兜底', () {
      expect(renamedRelativePath('专辑/old.mp3', 'new.mp3'), '专辑/new.mp3');
      expect(renamedRelativePath('old.mp3', 'new.mp3'), 'new.mp3');
      expect(
        entryFileName(path: '/storage/Music/a.mp3', title: 't', ext: 'mp3'),
        'a.mp3',
      );
      expect(entryFileName(path: '', title: 't', ext: 'mp3'), 't.mp3');
    });
  });

  group('DLNA 协议', () {
    test('SSDP M-SEARCH 报文形状', () {
      final String msg = buildSsdpSearch();
      expect(msg, contains('M-SEARCH * HTTP/1.1'));
      expect(msg, contains('HOST: 239.255.255.250:1900'));
      expect(msg, contains('ST: urn:schemas-upnp-org:device:MediaRenderer:1'));
      expect(msg, endsWith('\r\n\r\n'));
    });

    test('SSDP 应答解析 LOCATION/USN，无 LOCATION 丢弃', () {
      final SsdpResponse? r = parseSsdpResponse(
        'HTTP/1.1 200 OK\r\n'
        'LOCATION: http://192.168.1.5:8080/desc.xml\r\n'
        'USN: uuid:abc::urn:schemas-upnp-org:device:MediaRenderer:1\r\n'
        'ST: urn:schemas-upnp-org:device:MediaRenderer:1\r\n\r\n',
      );
      expect(r, isNotNull);
      expect(r!.location.host, '192.168.1.5');
      expect(parseSsdpResponse('HTTP/1.1 200 OK\r\nST: x\r\n'), isNull);
    });

    test('设备描述取 AVTransport 的 controlURL 而非第一个服务', () {
      const String xml = '''
<root><device>
<friendlyName>客厅电视</friendlyName>
<manufacturer>Acme</manufacturer><modelName>TV-1</modelName>
<UDN>uuid:xyz</UDN>
<serviceList>
<service><serviceType>urn:schemas-upnp-org:service:RenderingControl:1</serviceType>
<controlURL>/rc</controlURL></service>
<service><serviceType>urn:schemas-upnp-org:service:AVTransport:1</serviceType>
<controlURL>/avt/control</controlURL></service>
</serviceList></device></root>''';
      final DlnaRenderer? r = parseDeviceDescription(
        xml,
        Uri.parse('http://192.168.1.5:8080/desc.xml'),
      );
      expect(r, isNotNull);
      expect(r!.name, '客厅电视');
      expect(r.controlUrl.toString(), 'http://192.168.1.5:8080/avt/control');
      expect(r.subtitle, 'Acme · TV-1');
    });

    test('无 AVTransport 的描述返回 null（媒体服务器不是渲染器）', () {
      const String xml = '<root><device><friendlyName>NAS</friendlyName>'
          '<serviceList><service>'
          '<serviceType>urn:schemas-upnp-org:service:ContentDirectory:1</serviceType>'
          '<controlURL>/cd</controlURL></service></serviceList>'
          '</device></root>';
      expect(
        parseDeviceDescription(xml, Uri.parse('http://192.168.1.6/d.xml')),
        isNull,
      );
    });

    test('URLBase 优先于描述 URL 解析相对 controlURL', () {
      const String xml = '<root><URLBase>http://192.168.1.7:9000/upnp/</URLBase>'
          '<device><friendlyName>盒子</friendlyName><serviceList><service>'
          '<serviceType>urn:schemas-upnp-org:service:AVTransport:1</serviceType>'
          '<controlURL>avt</controlURL></service></serviceList></device></root>';
      final DlnaRenderer? r = parseDeviceDescription(
        xml,
        Uri.parse('http://192.168.1.7:8080/desc.xml'),
      );
      expect(r!.controlUrl.toString(), 'http://192.168.1.7:9000/upnp/avt');
    });

    test('SetAVTransportURI 报文含转义后的 DIDL 与 URL', () {
      final String env = buildSetUriEnvelope(
        url: 'http://192.168.1.2:1234/s/tok/id/a%20b.mp4',
        title: '猫 & 狗 <特别版>',
        mime: 'video/mp4',
        isVideo: true,
      );
      expect(env, contains('<u:SetAVTransportURI'));
      expect(env, contains('<InstanceID>0</InstanceID>'));
      // DIDL 作为 SOAP 参数，内部标签必须转义。
      expect(env, contains('&lt;DIDL-Lite'));
      // 标题在 DIDL 里先转义一次、DIDL 进 SOAP 再转义一次（嵌套 XML 规范）。
      expect(env, contains('猫 &amp;amp; 狗 &amp;lt;特别版&amp;gt;'));
      expect(env, contains('object.item.videoItem'));
      expect(env, contains('DLNA.ORG_OP=01'));
      expect(
        AvTransportAction.setUri.soapAction,
        '"urn:schemas-upnp-org:service:AVTransport:1#SetAVTransportURI"',
      );
    });

    test('Play/Pause/Stop/Seek 报文', () {
      expect(buildPlayEnvelope(), contains('<Speed>1</Speed>'));
      expect(buildPauseEnvelope(), contains('<u:Pause'));
      expect(buildStopEnvelope(), contains('<u:Stop'));
      final String seek = buildSeekEnvelope(
        const Duration(hours: 1, minutes: 2, seconds: 3),
      );
      expect(seek, contains('<Unit>REL_TIME</Unit>'));
      expect(seek, contains('<Target>1:02:03</Target>'));
    });

    test('位置/状态/Fault 响应解析', () {
      const String pos = '<s:Envelope><s:Body>'
          '<u:GetPositionInfoResponse>'
          '<TrackDuration>0:03:30</TrackDuration>'
          '<RelTime>0:01:05</RelTime>'
          '<TrackURI>http://x/y.mp3</TrackURI>'
          '</u:GetPositionInfoResponse></s:Body></s:Envelope>';
      final DlnaPosition p = parsePositionInfo(pos);
      expect(p.position, const Duration(minutes: 1, seconds: 5));
      expect(p.duration, const Duration(minutes: 3, seconds: 30));

      expect(
        parseTransportState(
          '<CurrentTransportState>PLAYING</CurrentTransportState>',
        ),
        'PLAYING',
      );
      expect(
        parseSoapFault(
          '<s:Fault><detail><UPnPError>'
          '<errorDescription>Transition not available</errorDescription>'
          '</UPnPError></detail></s:Fault>',
        ),
        'Transition not available',
      );
      expect(parseSoapFault('<ok/>'), isNull);
      expect(parseDlnaTime('NOT_IMPLEMENTED'), isNull);
      expect(formatDlnaTime(const Duration(seconds: 65)), '0:01:05');
    });

    test('局域网 IP 挑选：私有网段优先，跳过回环/公网', () {
      expect(
        pickLanIpv4(<String>['127.0.0.1', '10.0.0.5', '192.168.1.2']),
        '192.168.1.2',
      );
      expect(pickLanIpv4(<String>['172.20.0.3']), '172.20.0.3');
      expect(pickLanIpv4(<String>['8.8.8.8', '127.0.0.1']), isNull);
      expect(pickLanIpv4(const <String>[]), isNull);
    });
  });

  group('仓库：元数据/重命名迁移/删除清理', () {
    late HazeDatabase db;
    late MediaRepository repo;

    Future<MediaEntry> seed() async {
      await db.into(db.sources).insert(SourcesCompanion.insert(
            id: 'src',
            kind: SourceKind.localFolder,
            name: '本地',
            endpoint: const Value<String>('content://tree'),
            createdAt: DateTime(2026),
          ));
      await db.into(db.libraries).insert(LibrariesCompanion.insert(
            id: 'lib',
            sourceId: 'src',
            rootPath: 'content://tree',
            displayName: '本地',
          ));
      const String id = 'lib::专辑/old.mp3';
      await db.into(db.mediaItems).insert(MediaItemsCompanion.insert(
            id: id,
            libraryId: 'lib',
            path: '专辑/old.mp3',
            docId: const Value<String>('doc-old'),
            title: 'old',
            kind: MediaKind.audio,
            ext: 'mp3',
            size: 100,
            mtimeMs: 1,
            fingerprint: 'f',
            addedAt: DateTime(2026),
          ));
      await db.into(db.progressEntries).insert(
            ProgressEntriesCompanion.insert(
              mediaId: id,
              positionMs: 5000,
              durationMs: 60000,
              updatedAt: DateTime(2026),
            ),
          );
      await db.into(db.favorites).insert(FavoritesCompanion.insert(
            mediaId: id,
            addedAt: DateTime(2026),
          ));
      final MediaEntry? entry = await repo.byId(id);
      return entry!;
    }

    setUp(() {
      db = HazeDatabase(NativeDatabase.memory());
      repo = MediaRepository(db);
    });
    tearDown(() => db.close());

    test('编辑元数据写库，空字段清空', () async {
      final MediaEntry entry = await seed();
      await repo.updateMetadata(
        entry.id,
        const MetadataDraft(
          title: '新歌名',
          artist: '艺人',
          album: '',
          year: 2024,
          trackNo: 2,
        ),
      );
      final MediaEntry? updated = await repo.byId(entry.id);
      expect(updated!.title, '新歌名');
      expect(updated.artistName, '艺人');
      expect(updated.item.album, isNull);
      expect(updated.item.year, 2024);
      expect(updated.item.trackNo, 2);
    });

    test('SAF 重命名迁移 id，进度/收藏跟随', () async {
      final MediaEntry entry = await seed();
      final String newId = await repo.applySafRename(
        entry: entry,
        newPath: '专辑/new.mp3',
        newDocId: 'doc-new',
        newTitle: 'new',
      );
      expect(newId, 'lib::专辑/new.mp3');
      expect(await repo.byId(entry.id), isNull);
      final MediaEntry? moved = await repo.byId(newId);
      expect(moved!.title, 'new');
      expect(moved.item.docId, 'doc-new');
      expect(moved.progress?.positionMs, 5000);
      final List<Favorite> favs = await db.select(db.favorites).get();
      expect(favs.single.mediaId, newId);
    });

    test('删除条目整行清理，子表级联', () async {
      final MediaEntry entry = await seed();
      await repo.deleteEntryRow(entry.id);
      expect(await repo.byId(entry.id), isNull);
      expect(await db.select(db.progressEntries).get(), isEmpty);
      expect(await db.select(db.favorites).get(), isEmpty);
    });
  });
}
