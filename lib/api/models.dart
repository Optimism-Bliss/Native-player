/// Helper chuyển trường `poster` / `backdrop` của TorBox STRM thành URL tải ảnh.
Uri? resolveMediaImageUrl(Uri server, String? raw, {String width = 'w342'}) {
  if (raw == null || raw.trim().isEmpty) return null;
  var p = raw.trim();
  if (p.startsWith('local:')) {
    final name = Uri.encodeComponent(p.substring(6));
    return server.resolve('api/img/$name');
  }
  if (p.startsWith('mt:')) {
    return server.resolve('api/jav-img?p=${Uri.encodeComponent(p)}');
  }
  if (p.startsWith('http://') || p.startsWith('https://')) {
    return Uri.tryParse(p);
  }
  if (!p.startsWith('/')) p = '/$p';
  return Uri.tryParse('https://image.tmdb.org/t/p/$width$p');
}

class ResumePoint {
  const ResumePoint({
    required this.key,
    required this.pos,
    required this.dur,
    this.season,
    this.episode,
  });

  final String key;
  final double pos;
  final double dur;
  final int? season;
  final int? episode;

  double get fraction => dur > 0 ? (pos / dur).clamp(0.0, 1.0) : 0.0;

  static ResumePoint? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final m = raw.map((k, v) => MapEntry(k.toString(), v));
    final key = m['key'] as String?;
    if (key == null || key.isEmpty) return null;
    return ResumePoint(
      key: key,
      pos: (m['pos'] as num?)?.toDouble() ?? 0,
      dur: (m['dur'] as num?)?.toDouble() ?? 0,
      season: (m['season'] as num?)?.toInt(),
      episode: (m['episode'] as num?)?.toInt(),
    );
  }
}

class MediaSummary {
  const MediaSummary({
    required this.group,
    required this.title,
    required this.mediaType,
    this.year,
    this.count = 0,
    this.seasons = 0,
    this.poster,
    this.backdrop,
    this.rating,
    this.code,
    this.originalTitle,
    this.versionFlags,
    this.resume,
  });

  final String group;
  final String title;
  final String mediaType;
  final int? year;
  final int count;
  final int seasons;
  final String? poster;
  final String? backdrop;
  final double? rating;
  final String? code;
  final String? originalTitle;
  final String? versionFlags;
  final ResumePoint? resume;

  bool get isShow =>
      group.startsWith('tv|') || group.startsWith('tmdb|tv|') || mediaType == 'show';

  static MediaSummary fromMap(Map<String, Object?> m) => MediaSummary(
    group: (m['group'] as String?) ?? '',
    title: (m['title'] as String?)?.isNotEmpty == true
        ? (m['title'] as String)
        : ((m['code'] as String?) ?? (m['group'] as String?) ?? 'Không tên'),
    mediaType: (m['media_type'] as String?) ?? 'movie',
    year: (m['year'] as num?)?.toInt(),
    count: (m['count'] as num?)?.toInt() ?? 0,
    seasons: (m['seasons'] as num?)?.toInt() ?? 0,
    poster: m['poster'] as String?,
    backdrop: m['backdrop'] as String?,
    rating: (m['rating'] as num?)?.toDouble(),
    code: m['code'] as String?,
    originalTitle: (m['original_title'] as String?) ?? (m['orig_title'] as String?),
    versionFlags: m['version_flags'] as String?,
    resume: ResumePoint.fromJson(m['resume']),
  );
}

class HomeRow {
  const HomeRow({
    required this.id,
    required this.title,
    required this.mediaType,
    required this.sort,
    required this.items,
  });

  final String id;
  final String title;
  final String mediaType;
  final String sort;
  final List<MediaSummary> items;

  static HomeRow? fromMap(Map<String, Object?> m) {
    final rawItems = m['items'];
    if (rawItems is! List) return null;
    final items = rawItems
        .whereType<Map>()
        .map((e) => MediaSummary.fromMap(e.map((k, v) => MapEntry(k.toString(), v))))
        .where((e) => e.group.isNotEmpty)
        .toList();
    if (items.isEmpty) return null;
    return HomeRow(
      id: (m['id'] as String?) ?? '',
      title: (m['title'] as String?) ?? '',
      mediaType: (m['type'] as String?) ?? 'movie',
      sort: (m['sort'] as String?) ?? 'recent',
      items: items,
    );
  }
}

class HomeData {
  const HomeData({
    required this.continueWatching,
    required this.mylist,
    required this.rows,
  });

  final List<MediaSummary> continueWatching;
  final List<MediaSummary> mylist;
  final List<HomeRow> rows;

  static List<MediaSummary> _parseList(Object? raw) {
    if (raw is! List) return const [];
    return raw
        .whereType<Map>()
        .map((e) => MediaSummary.fromMap(e.map((k, v) => MapEntry(k.toString(), v))))
        .where((e) => e.group.isNotEmpty)
        .toList();
  }

  static HomeData fromMap(Map<String, Object?> m) {
    final rowsRaw = m['rows'];
    final rows = <HomeRow>[];
    if (rowsRaw is List) {
      for (final item in rowsRaw) {
        if (item is Map) {
          final parsed = HomeRow.fromMap(item.map((k, v) => MapEntry(k.toString(), v)));
          if (parsed != null) rows.add(parsed);
        }
      }
    }
    return HomeData(
      continueWatching: _parseList(m['continue']),
      mylist: _parseList(m['mylist']),
      rows: rows,
    );
  }
}

class LibraryPage {
  const LibraryPage({required this.items, required this.page, required this.hasMore});

  final List<MediaSummary> items;
  final int page;
  final bool hasMore;

  static LibraryPage fromMap(Map<String, Object?> m) {
    final raw = m['items'];
    final items = <MediaSummary>[];
    if (raw is List) {
      for (final item in raw) {
        if (item is Map) {
          final s = MediaSummary.fromMap(item.map((k, v) => MapEntry(k.toString(), v)));
          if (s.group.isNotEmpty) items.add(s);
        }
      }
    }
    return LibraryPage(
      items: items,
      page: (m['page'] as num?)?.toInt() ?? 0,
      hasMore: m['has_more'] == true,
    );
  }
}

class MediaFile {
  const MediaFile({
    required this.key,
    required this.url,
    required this.fileName,
    required this.mediaType,
    this.size,
    this.resolution,
    this.status,
    this.season,
    this.episode,
    this.episodeEnd,
    this.part,
    this.alias,
    this.versionFlags,
    this.duration,
    this.mid,
    this.subUrl,
    this.subLabel,
    this.subLang,
  });

  final String key;
  final String url;
  final String fileName;
  final String mediaType;
  final int? size;
  final String? resolution;
  final String? status;
  final int? season;
  final int? episode;
  final int? episodeEnd;
  final int? part;
  final String? alias;
  final String? versionFlags;
  final double? duration;
  final String? mid;
  final String? subUrl;
  final String? subLabel;
  final String? subLang;

  String get displayName {
    final slash = fileName.lastIndexOf('/');
    return slash >= 0 ? fileName.substring(slash + 1) : fileName;
  }

  static MediaFile fromMap(Map<String, Object?> m) {
    final subRaw = m['sub'];
    final sub = subRaw is Map ? subRaw.map((k, v) => MapEntry(k.toString(), v)) : null;
    return MediaFile(
      key: (m['key'] as String?) ?? '',
      url: (m['url'] as String?) ?? '',
      fileName: (m['file_name'] as String?) ?? '',
      mediaType: (m['media_type'] as String?) ?? 'movie',
      size: (m['size'] as num?)?.toInt(),
      resolution: m['resolution'] as String?,
      status: m['status'] as String?,
      season: (m['season'] as num?)?.toInt(),
      episode: (m['episode'] as num?)?.toInt(),
      episodeEnd: (m['episode_end'] as num?)?.toInt(),
      part: (m['part'] as num?)?.toInt(),
      alias: m['alias'] as String?,
      versionFlags: m['version_flags'] as String?,
      duration: (m['duration'] as num?)?.toDouble(),
      mid: m['mid'] as String?,
      subUrl: sub?['url'] as String?,
      subLabel: sub?['label'] as String?,
      subLang: sub?['lang'] as String?,
    );
  }
}

class FileProgress {
  const FileProgress({required this.pos, required this.dur, required this.updatedAt});

  final double pos;
  final double dur;
  final int updatedAt;

  double get fraction => dur > 0 ? (pos / dur).clamp(0.0, 1.0) : 0.0;
}

class MediaGroupDetail {
  const MediaGroupDetail({
    required this.key,
    required this.title,
    required this.isShow,
    required this.isJav,
    required this.files,
    required this.progress,
    required this.watchedKeys,
    this.originalTitle,
    this.overview,
    this.year,
    this.rating,
    this.runtimeMinutes,
    this.genres = const [],
    this.poster,
    this.backdrop,
    this.tmdbId,
    this.inList = false,
  });

  final String key;
  final String title;
  final String? originalTitle;
  final String? overview;
  final int? year;
  final double? rating;
  final int? runtimeMinutes;
  final List<String> genres;
  final String? poster;
  final String? backdrop;
  final int? tmdbId;
  final bool isShow;
  final bool isJav;
  final bool inList;
  final List<MediaFile> files;
  final Map<String, FileProgress> progress;
  final Set<String> watchedKeys;

  static MediaGroupDetail fromMap(Map<String, Object?> d) {
    final key = (d['key'] as String?) ?? '';
    final isShow = key.startsWith('tv|') || key.startsWith('tmdb|tv|');
    final isJav = key.startsWith('jav|');

    final metaRaw = d['meta'];
    final meta = metaRaw is Map ? metaRaw.map((k, v) => MapEntry(k.toString(), v)) : const <String, Object?>{};
    final extraRaw = meta['extra'];
    final extra = extraRaw is Map ? extraRaw.map((k, v) => MapEntry(k.toString(), v)) : const <String, Object?>{};

    final javRaw = d['jav'];
    final jav = javRaw is Map ? javRaw.map((k, v) => MapEntry(k.toString(), v)) : const <String, Object?>{};

    final fallback = isJav ? key.substring(4) : (key.split('|').elementAtOrNull(1) ?? key);
    final title = (meta['title'] as String?)?.isNotEmpty == true
        ? (meta['title'] as String)
        : (jav['title'] as String?)?.isNotEmpty == true
        ? (jav['title'] as String)
        : fallback;

    final genres = <String>[];
    if (extra['genres'] is List) {
      for (final g in (extra['genres'] as List)) {
        if (g is String && g.isNotEmpty) {
          genres.add(g);
        } else if (g is Map && g['name'] is String) {
          genres.add(g['name'] as String);
        }
      }
    }

    final files = <MediaFile>[];
    if (d['files'] is List) {
      for (final item in (d['files'] as List)) {
        if (item is Map) {
          final mf = MediaFile.fromMap(item.map((k, v) => MapEntry(k.toString(), v)));
          if (mf.key.isNotEmpty && mf.url.isNotEmpty) files.add(mf);
        }
      }
    }

    final progress = <String, FileProgress>{};
    if (d['progress'] is Map) {
      (d['progress'] as Map).forEach((k, v) {
        if (k is String && v is Map) {
          progress[k] = FileProgress(
            pos: (v['pos'] as num?)?.toDouble() ?? 0,
            dur: (v['dur'] as num?)?.toDouble() ?? 0,
            updatedAt: (v['t'] as num?)?.toInt() ?? 0,
          );
        }
      });
    }

    final watched = <String>{};
    final wRaw = d['watched'];
    if (wRaw is Map) {
      wRaw.forEach((k, v) {
        if (k is String && v == true) watched.add(k);
      });
    } else if (wRaw is List) {
      for (final k in wRaw) {
        if (k is String) watched.add(k);
      }
    }

    return MediaGroupDetail(
      key: key,
      title: title,
      originalTitle: (meta['original_title'] as String?) ?? (jav['title_orig'] as String?),
      overview: (meta['overview'] as String?) ?? (jav['summary'] as String?),
      year: (meta['year'] as num?)?.toInt(),
      rating: (meta['rating'] as num?)?.toDouble() ?? (extra['vote_average'] as num?)?.toDouble(),
      runtimeMinutes: (extra['runtime'] as num?)?.toInt() ?? (jav['runtime'] as num?)?.toInt(),
      genres: genres,
      poster: (meta['poster_path'] as String?) ?? (jav['cover'] as String?),
      backdrop: meta['backdrop_path'] as String?,
      tmdbId: (meta['tmdb_id'] as num?)?.toInt(),
      isShow: isShow,
      isJav: isJav,
      inList: d['in_list'] == true,
      files: files,
      progress: progress,
      watchedKeys: watched,
    );
  }
}
