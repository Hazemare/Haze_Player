import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';

import 'lyrics.dart';

/// 在线歌词查询所需的最小元数据。只把这些字段发给 LRCLIB，
/// 不上传音频文件、路径或设备信息。
class LyricsQuery {
  const LyricsQuery({
    required this.title,
    required this.artist,
    required this.album,
    required this.duration,
  });

  final String title;
  final String artist;
  final String album;
  final Duration duration;

  bool get isUsable => title.trim().isNotEmpty;
}

class OnlineLyricsCandidate {
  const OnlineLyricsCandidate({
    required this.id,
    required this.trackName,
    required this.artistName,
    required this.albumName,
    required this.durationSeconds,
    required this.instrumental,
    required this.plainLyrics,
    required this.syncedLyrics,
    this.score = 0,
  });

  final int id;
  final String trackName;
  final String artistName;
  final String albumName;
  final double durationSeconds;
  final bool instrumental;
  final String? plainLyrics;
  final String? syncedLyrics;
  final double score;

  bool get hasSynced => syncedLyrics?.trim().isNotEmpty ?? false;
  bool get hasPlain => plainLyrics?.trim().isNotEmpty ?? false;
  bool get hasLyrics => hasSynced || hasPlain;
  String get preferredText => hasSynced ? syncedLyrics! : (plainLyrics ?? '');

  OnlineLyricsCandidate withScore(double value) => OnlineLyricsCandidate(
    id: id,
    trackName: trackName,
    artistName: artistName,
    albumName: albumName,
    durationSeconds: durationSeconds,
    instrumental: instrumental,
    plainLyrics: plainLyrics,
    syncedLyrics: syncedLyrics,
    score: value,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'trackName': trackName,
    'artistName': artistName,
    'albumName': albumName,
    'duration': durationSeconds,
    'instrumental': instrumental,
    'plainLyrics': plainLyrics,
    'syncedLyrics': syncedLyrics,
    'score': score,
  };

  static OnlineLyricsCandidate? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final Map<dynamic, dynamic> map = raw;
    String text(String key) => map[key]?.toString() ?? '';
    String? nullableText(String key) {
      final String value = text(key).trim();
      return value.isEmpty ? null : map[key].toString();
    }

    final int id = (map['id'] as num?)?.toInt() ?? 0;
    final String track = text('trackName').trim();
    if (track.isEmpty) return null;
    return OnlineLyricsCandidate(
      id: id,
      trackName: track,
      artistName: text('artistName').trim(),
      albumName: text('albumName').trim(),
      durationSeconds: (map['duration'] as num?)?.toDouble() ?? 0,
      instrumental: map['instrumental'] == true,
      plainLyrics: nullableText('plainLyrics'),
      syncedLyrics: nullableText('syncedLyrics'),
      score: (map['score'] as num?)?.toDouble() ?? 0,
    );
  }
}

class LyricsHttpResponse {
  const LyricsHttpResponse(this.statusCode, this.body);
  final int statusCode;
  final String body;
}

typedef LyricsFetcher = Future<LyricsHttpResponse> Function(Uri uri);

/// LRCLIB 客户端。免费公开 API、无需密钥，支持同步歌词；
/// Genius/Musixmatch 等要么不给全文、要么需付费密钥，
/// 非官方抓取接口合规与稳定性都差，因此只用 LRCLIB。
class LrclibClient {
  LrclibClient({
    LyricsFetcher? fetcher,
    this.timeout = const Duration(seconds: 8),
    Uri? baseUri,
  }) : _fetcher = fetcher ?? _defaultFetch,
       baseUri = baseUri ?? Uri.parse('https://lrclib.net');

  final LyricsFetcher _fetcher;
  final Duration timeout;

  /// 歌词源地址（LRCLIB API 协议，可为镜像/自建服务）。
  final Uri baseUri;
  static DateTime _lastRequestAt = DateTime.fromMillisecondsSinceEpoch(0);
  static Future<void> _throttleChain = Future<void>.value();

  String get _basePath => baseUri.path.endsWith('/')
      ? baseUri.path.substring(0, baseUri.path.length - 1)
      : baseUri.path;

  /// 连通性测试：搜一个常见词，能返回 2xx 即通。
  Future<bool> ping() async {
    try {
      final Uri uri = baseUri.replace(
        path: '$_basePath/api/search',
        queryParameters: const <String, String>{'q': 'test'},
      );
      final LyricsHttpResponse response = await _get(uri);
      return response.statusCode >= 200 && response.statusCode < 300;
    } catch (_) {
      return false;
    }
  }

  Future<OnlineLyricsCandidate?> getExact(LyricsQuery query) async {
    if (query.artist.isEmpty ||
        query.album.isEmpty ||
        query.duration <= Duration.zero) {
      return null;
    }
    final Uri uri = baseUri.replace(
      path: '$_basePath/api/get',
      queryParameters: <String, String>{
        'track_name': query.title,
        'artist_name': query.artist,
        'album_name': query.album,
        'duration': query.duration.inSeconds.toString(),
      },
    );
    final LyricsHttpResponse response = await _get(uri);
    if (response.statusCode == 404) return null;
    _ensureOk(response);
    final Object? decoded = jsonDecode(response.body);
    final OnlineLyricsCandidate? candidate = OnlineLyricsCandidate.fromJson(
      decoded,
    );
    return candidate?.withScore(scoreCandidate(query, candidate));
  }

  Future<List<OnlineLyricsCandidate>> search(LyricsQuery query) async {
    final Map<String, String> params = <String, String>{
      'track_name': query.title,
      if (query.artist.isNotEmpty) 'artist_name': query.artist,
      if (query.album.isNotEmpty) 'album_name': query.album,
    };
    List<OnlineLyricsCandidate> results = await _search(params);
    if (results.isEmpty && query.artist.isNotEmpty) {
      results = await _search(<String, String>{
        'q': '${query.title} ${query.artist}',
      });
    }
    final List<OnlineLyricsCandidate> scored =
        results
            .where((OnlineLyricsCandidate c) => c.hasLyrics && !c.instrumental)
            .map(
              (OnlineLyricsCandidate c) =>
                  c.withScore(scoreCandidate(query, c)),
            )
            .toList()
          ..sort(
            (OnlineLyricsCandidate a, OnlineLyricsCandidate b) =>
                b.score.compareTo(a.score),
          );
    return scored;
  }

  Future<List<OnlineLyricsCandidate>> _search(
    Map<String, String> params,
  ) async {
    final Uri uri = baseUri.replace(
      path: '$_basePath/api/search',
      queryParameters: params,
    );
    final LyricsHttpResponse response = await _get(uri);
    if (response.statusCode == 404) return const <OnlineLyricsCandidate>[];
    _ensureOk(response);
    final Object? decoded = jsonDecode(response.body);
    if (decoded is! List) return const <OnlineLyricsCandidate>[];
    return decoded
        .map(OnlineLyricsCandidate.fromJson)
        .whereType<OnlineLyricsCandidate>()
        .toList();
  }

  Future<LyricsHttpResponse> _get(Uri uri) async {
    // 全局节流：相邻请求至少间隔 800ms，避免切歌/重搜打爆免费服务。
    final Future<void> previous = _throttleChain;
    final Completer<void> gate = Completer<void>();
    _throttleChain = gate.future;
    await previous;
    try {
      final Duration wait =
          const Duration(milliseconds: 800) -
          DateTime.now().difference(_lastRequestAt);
      if (wait > Duration.zero) await Future<void>.delayed(wait);
      _lastRequestAt = DateTime.now();
      return await _fetcher(uri).timeout(timeout);
    } finally {
      gate.complete();
    }
  }

  void _ensureOk(LyricsHttpResponse response) {
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw HttpException('LRCLIB 请求失败（${response.statusCode}）');
    }
  }

  static Future<LyricsHttpResponse> _defaultFetch(Uri uri) async {
    final HttpClient client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 8)
      ..userAgent = 'Haze_Player/0.1.0 (local media player)';
    try {
      final HttpClientRequest request = await client.getUrl(uri);
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      request.headers.set('Lrclib-Client', 'Haze_Player/0.1.0');
      final HttpClientResponse response = await request.close();
      final List<int> bytes = <int>[];
      await for (final List<int> chunk in response) {
        bytes.addAll(chunk);
        if (bytes.length > 2 * 1024 * 1024) {
          throw const HttpException('歌词响应过大');
        }
      }
      return LyricsHttpResponse(
        response.statusCode,
        utf8.decode(bytes, allowMalformed: true),
      );
    } finally {
      client.close(force: true);
    }
  }
}

class CachedOnlineLyrics {
  const CachedOnlineLyrics({
    this.candidate,
    this.manual = false,
    this.suppressed = false,
    this.negativeUntil,
  });

  final OnlineLyricsCandidate? candidate;
  final bool manual;
  final bool suppressed;
  final DateTime? negativeUntil;

  bool get negativeFresh =>
      negativeUntil != null && DateTime.now().isBefore(negativeUntil!);
}

/// 在线歌词文件缓存：命中、手动选择、清除抑制、无结果负缓存都在这里，
/// 下次打开同一首歌不重复请求。
class OnlineLyricsCache {
  // ignore: prefer_initializing_formals
  OnlineLyricsCache({Directory? directory}) : _directory = directory;

  final Directory? _directory;

  Future<File> _fileFor(String entryId) async {
    final Directory base =
        _directory ??
        Directory(
          '${(await getApplicationDocumentsDirectory()).path}/lyrics_cache',
        );
    await base.create(recursive: true);
    final String name = sha256.convert(utf8.encode(entryId)).toString();
    return File('${base.path}/$name.json');
  }

  Future<CachedOnlineLyrics?> read(String entryId) async {
    try {
      final File file = await _fileFor(entryId);
      if (!await file.exists()) return null;
      final Object? decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) return null;
      return CachedOnlineLyrics(
        candidate: OnlineLyricsCandidate.fromJson(decoded['candidate']),
        manual: decoded['manual'] == true,
        suppressed: decoded['suppressed'] == true,
        negativeUntil: DateTime.tryParse(
          decoded['negativeUntil']?.toString() ?? '',
        ),
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> write(String entryId, CachedOnlineLyrics value) async {
    final File file = await _fileFor(entryId);
    await file.writeAsString(
      jsonEncode(<String, Object?>{
        'candidate': value.candidate?.toJson(),
        'manual': value.manual,
        'suppressed': value.suppressed,
        'negativeUntil': value.negativeUntil?.toIso8601String(),
      }),
    );
  }

  Future<void> saveCandidate(
    String entryId,
    OnlineLyricsCandidate candidate, {
    required bool manual,
  }) =>
      write(entryId, CachedOnlineLyrics(candidate: candidate, manual: manual));

  Future<void> saveNegative(String entryId) => write(
    entryId,
    CachedOnlineLyrics(
      negativeUntil: DateTime.now().add(const Duration(days: 7)),
    ),
  );

  Future<void> suppress(String entryId) =>
      write(entryId, const CachedOnlineLyrics(suppressed: true));

  Future<void> clear(String entryId) async {
    try {
      final File file = await _fileFor(entryId);
      if (await file.exists()) await file.delete();
    } catch (_) {}
  }
}

class OnlineLyricsService {
  OnlineLyricsService({
    LrclibClient? client,
    OnlineLyricsCache? cache,
    Uri? baseUri,
  }) : client = client ?? LrclibClient(baseUri: baseUri),
       cache = cache ?? OnlineLyricsCache();

  final LrclibClient client;
  final OnlineLyricsCache cache;

  /// 自动匹配：精确接口优先，失败/无结果再搜索打分。
  /// 置信度不足返回 null，避免把错歌词塞给用户。
  Future<OnlineLyricsCandidate?> match(LyricsQuery query) async {
    final OnlineLyricsCandidate? exact = await client.getExact(query);
    if (exact != null &&
        exact.hasLyrics &&
        !exact.instrumental &&
        exact.score >= 55) {
      return exact;
    }
    final List<OnlineLyricsCandidate> candidates = await client.search(query);
    if (candidates.isEmpty) return null;
    final OnlineLyricsCandidate best = candidates.first;
    return best.score >= 55 ? best : null;
  }

  Future<List<OnlineLyricsCandidate>> candidates(LyricsQuery query) async {
    final List<OnlineLyricsCandidate> results = await client.search(query);
    return results.take(10).toList();
  }
}

/// 清洗标题/艺人：去扩展名、音轨号、站点尾巴、feat. 段，
/// 标题尾部与艺人重复的「- 艺人」也剥掉（如 Let Her Go-Passenger）。
LyricsQuery cleanLyricsQuery({
  required String title,
  required String artist,
  required String album,
  required Duration duration,
}) {
  String cleanArtist = _cleanMetadata(artist)
      .split(RegExp(r'\s*(?:,|，|/|&|、)\s*'))
      .first
      .trim();
  if (cleanArtist == '未知艺人' || cleanArtist.toLowerCase() == 'unknown artist') {
    cleanArtist = '';
  }
  String cleanTitle = title.trim();
  cleanTitle = cleanTitle.replaceAll(
    RegExp(r'\.(mp3|flac|m4a|aac|ogg|opus|wav|ape|wma)$', caseSensitive: false),
    '',
  );
  cleanTitle = cleanTitle.replaceFirst(RegExp(r'^\s*\d{1,3}\s*[-._、]\s*'), '');
  cleanTitle = cleanTitle.replaceAll(
    RegExp(
      r'\[[^\]]*(?:music|www\.|http|\.com|\.cn)[^\]]*\]',
      caseSensitive: false,
    ),
    '',
  );
  if (cleanArtist.isNotEmpty) {
    final RegExp suffix = RegExp(
      r'\s*[-–—]\s*' + RegExp.escape(cleanArtist) + r'\s*$',
      caseSensitive: false,
    );
    cleanTitle = cleanTitle.replaceAll(suffix, '');
    final RegExp prefix = RegExp(
      r'^' + RegExp.escape(cleanArtist) + r'\s*[-–—]\s*',
      caseSensitive: false,
    );
    cleanTitle = cleanTitle.replaceAll(prefix, '');
  }
  cleanTitle = _cleanMetadata(cleanTitle);
  String cleanAlbum = _cleanMetadata(album);
  if (cleanAlbum == '未知专辑' || cleanAlbum.toLowerCase() == 'unknown album') {
    cleanAlbum = '';
  }
  return LyricsQuery(
    title: cleanTitle,
    artist: cleanArtist,
    album: cleanAlbum,
    duration: duration,
  );
}

String _cleanMetadata(String value) {
  String result = value.trim();
  result = result.replaceAll(
    RegExp(
      r'\s*[\(\[（]*(?:feat\.?|ft\.?|remaster(?:ed)?|official|audio|video|lyrics?)[^\)\]）】]*[\)\]）】]\s*',
      caseSensitive: false,
    ),
    ' ',
  );
  result = result.replaceAll(RegExp(r'\s+'), ' ').trim();
  return result;
}

String _normalize(String value) => value
    .toLowerCase()
    .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), '')
    .trim();

double _similarity(String a, String b) {
  final String x = _normalize(a);
  final String y = _normalize(b);
  if (x.isEmpty || y.isEmpty) return 0;
  if (x == y) return 1;
  if (x.contains(y) || y.contains(x)) {
    return math.min(x.length, y.length) / math.max(x.length, y.length);
  }
  // 字符集重叠率，够区分同名不同歌，又不引入编辑距离复杂度。
  final Set<String> xs = x.split('').toSet();
  final Set<String> ys = y.split('').toSet();
  return xs.intersection(ys).length / math.max(xs.length, ys.length);
}

/// 候选打分（满分约 125）：标题 50 + 艺人 30 + 专辑 10 +
/// 时长 20 + 同步歌词 15。自动采用阈值 55。
double scoreCandidate(LyricsQuery query, OnlineLyricsCandidate candidate) {
  double score = _similarity(query.title, candidate.trackName) * 50;
  if (query.artist.isNotEmpty) {
    score += _similarity(query.artist, candidate.artistName) * 30;
  }
  if (query.album.isNotEmpty && candidate.albumName.isNotEmpty) {
    score += _similarity(query.album, candidate.albumName) * 10;
  }
  if (query.duration > Duration.zero && candidate.durationSeconds > 0) {
    final double diff = (query.duration.inSeconds - candidate.durationSeconds)
        .abs();
    if (diff <= 2) {
      score += 20;
    } else if (diff <= 5) {
      score += 12;
    } else if (diff <= 10) {
      score += 4;
    } else {
      score -= math.min(20, diff);
    }
  }
  if (candidate.hasSynced) {
    score += 15;
  } else if (candidate.hasPlain) {
    score += 5;
  }
  if (candidate.instrumental) score -= 40;
  return score;
}

LyricsDocument? documentFromCandidate(OnlineLyricsCandidate candidate) {
  return parseLyricsText(
    candidate.preferredText,
    source: LyricsSource.online,
    onlineTitle: candidate.trackName,
    onlineArtist: candidate.artistName,
  );
}

/// 校验歌词源地址：必须是 http/https 且有主机名，返回规范化地址或 null。
String? normalizeLyricsSourceUrl(String raw) {
  final String value = raw.trim();
  if (value.isEmpty) return null;
  final Uri? uri = Uri.tryParse(value);
  if (uri == null) return null;
  if (uri.scheme != 'http' && uri.scheme != 'https') return null;
  if (uri.host.isEmpty) return null;
  String path = uri.path;
  if (path.endsWith('/')) path = path.substring(0, path.length - 1);
  return uri.replace(path: path, query: null, fragment: null).toString();
}
