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

class DiscoverItem {
  const DiscoverItem({
    required this.id,
    required this.kind,
    required this.title,
    this.originalTitle,
    this.year,
    this.poster,
    this.backdrop,
    this.overview,
    this.rating,
    this.inLibrary = 0,
    this.followStatus,
  });

  final int id;
  final String kind; // 'movie' | 'tv'
  final String title;
  final String? originalTitle;
  final int? year;
  final String? poster;
  final String? backdrop;
  final String? overview;
  final double? rating;
  final int inLibrary;
  final String? followStatus;

  String get libraryGroupKey => 'tmdb|$kind|$id';

  static DiscoverItem? fromMap(Map<String, Object?> m) {
    final id = (m['id'] as num?)?.toInt();
    final kind = (m['kind'] as String?) ?? 'movie';
    final title = (m['title'] as String?) ?? '';
    if (id == null || id <= 0 || title.isEmpty) return null;
    final fol = m['follow'];
    final fStatus = fol is Map ? fol['status'] as String? : null;
    return DiscoverItem(
      id: id,
      kind: kind,
      title: title,
      originalTitle: m['original_title'] as String?,
      year: (m['year'] as num?)?.toInt(),
      poster: m['poster'] as String?,
      backdrop: m['backdrop'] as String?,
      overview: m['overview'] as String?,
      rating: (m['rating'] as num?)?.toDouble(),
      inLibrary: (m['in_library'] as num?)?.toInt() ?? 0,
      followStatus: fStatus,
    );
  }
}

class DiscoverPage {
  const DiscoverPage({required this.items, required this.page, required this.totalPages});

  final List<DiscoverItem> items;
  final int page;
  final int totalPages;

  bool get hasMore => page < totalPages;

  static DiscoverPage fromMap(Map<String, Object?> m) {
    final out = <DiscoverItem>[];
    if (m['items'] is List) {
      for (final raw in (m['items'] as List)) {
        if (raw is Map) {
          final parsed = DiscoverItem.fromMap(raw.map((k, v) => MapEntry(k.toString(), v)));
          if (parsed != null) out.add(parsed);
        }
      }
    }
    return DiscoverPage(
      items: out,
      page: (m['page'] as num?)?.toInt() ?? 1,
      totalPages: (m['total_pages'] as num?)?.toInt() ?? 1,
    );
  }
}

class DiscoverSeasonInfo {
  const DiscoverSeasonInfo({
    required this.seasonNumber,
    required this.name,
    required this.episodeCount,
    this.haveCount = 0,
  });

  final int seasonNumber;
  final String name;
  final int episodeCount;
  final int haveCount;

  static DiscoverSeasonInfo fromMap(Map<String, Object?> m) => DiscoverSeasonInfo(
    seasonNumber: (m['season_number'] as num?)?.toInt() ?? 0,
    name: (m['name'] as String?) ?? 'Mùa ${(m['season_number'] as num?)?.toInt() ?? 0}',
    episodeCount: (m['episode_count'] as num?)?.toInt() ?? (m['aired'] as num?)?.toInt() ?? 0,
    haveCount: (m['have'] as num?)?.toInt() ?? (m['have_count'] as num?)?.toInt() ?? 0,
  );
}

class DiscoverDetail {
  const DiscoverDetail({
    required this.id,
    required this.kind,
    required this.title,
    this.originalTitle,
    this.overview,
    this.year,
    this.rating,
    this.runtimeMinutes,
    this.genres = const [],
    this.poster,
    this.backdrop,
    this.inLibrary = 0,
    this.followStatus,
    this.seasons = const [],
  });

  final int id;
  final String kind;
  final String title;
  final String? originalTitle;
  final String? overview;
  final int? year;
  final double? rating;
  final int? runtimeMinutes;
  final List<String> genres;
  final String? poster;
  final String? backdrop;
  final int inLibrary;
  final String? followStatus;
  final List<DiscoverSeasonInfo> seasons;

  static DiscoverDetail fromMap(Map<String, Object?> m) {
    final genres = <String>[];
    if (m['genres'] is List) {
      for (final g in (m['genres'] as List)) {
        if (g is String && g.isNotEmpty) genres.add(g);
      }
    }
    final seasons = <DiscoverSeasonInfo>[];
    if (m['seasons'] is List) {
      for (final s in (m['seasons'] as List)) {
        if (s is Map) seasons.add(DiscoverSeasonInfo.fromMap(s.map((k, v) => MapEntry(k.toString(), v))));
      }
    }
    final fol = m['follow'];
    return DiscoverDetail(
      id: (m['id'] as num?)?.toInt() ?? 0,
      kind: (m['kind'] as String?) ?? 'movie',
      title: (m['title'] as String?) ?? '',
      originalTitle: m['original_title'] as String?,
      overview: m['overview'] as String?,
      year: (m['year'] as num?)?.toInt(),
      rating: (m['rating'] as num?)?.toDouble(),
      runtimeMinutes: (m['runtime'] as num?)?.toInt(),
      genres: genres,
      poster: m['poster'] as String?,
      backdrop: m['backdrop'] as String?,
      inLibrary: (m['in_library'] as num?)?.toInt() ?? 0,
      followStatus: fol is Map ? fol['status'] as String? : null,
      seasons: seasons,
    );
  }
}

class AddonStreamOption {
  const AddonStreamOption({
    required this.token,
    required this.label,
    this.resolution,
    this.sizeBytes,
    this.provider,
    this.cached = false,
  });

  final String token;
  final String label;
  final String? resolution;
  final int? sizeBytes;
  final String? provider;
  final bool cached;

  static AddonStreamOption? fromMap(Map<String, Object?> m) {
    final token = m['token'] as String?;
    if (token == null || token.isEmpty) return null;
    final name = (m['filename'] as String?) ?? (m['title'] as String?) ?? (m['name'] as String?) ?? 'Stream';
    return AddonStreamOption(
      token: token,
      label: name,
      resolution: m['resolution'] as String?,
      sizeBytes: (m['size'] as num?)?.toInt(),
      provider: m['provider'] as String?,
      cached: m['cache'] == 'cached',
    );
  }
}

class PlayOptionsResult {
  const PlayOptionsResult({
    this.library = const [],
    this.streams = const [],
    this.message = '',
  });

  final List<MediaFile> library;
  final List<AddonStreamOption> streams;
  final String message;

  static PlayOptionsResult fromMap(Map<String, Object?> m) {
    final lib = <MediaFile>[];
    if (m['library'] is List) {
      for (final item in (m['library'] as List)) {
        if (item is Map) {
          final mf = MediaFile.fromMap(item.map((k, v) => MapEntry(k.toString(), v)));
          if (mf.key.isNotEmpty && mf.url.isNotEmpty) lib.add(mf);
        }
      }
    }
    final streams = <AddonStreamOption>[];
    if (m['streams'] is List) {
      for (final item in (m['streams'] as List)) {
        if (item is Map) {
          final opt = AddonStreamOption.fromMap(item.map((k, v) => MapEntry(k.toString(), v)));
          if (opt != null) streams.add(opt);
        }
      }
    }
    return PlayOptionsResult(
      library: lib,
      streams: streams,
      message: (m['message'] as String?) ?? '',
    );
  }
}

class WatchHistoryEntry {
  const WatchHistoryEntry({
    required this.show,
    required this.mid,
    required this.kind,
    required this.title,
    this.poster,
    this.at = 0,
    this.pos = 0,
    this.dur = 0,
    this.completed = false,
    this.device,
    this.season,
    this.episode,
  });

  final String show;
  final String mid;
  final String kind;
  final String title;
  final String? poster;
  final int at;
  final double pos;
  final double dur;
  final bool completed;
  final String? device;
  final int? season;
  final int? episode;

  double get fraction => dur > 0 ? (pos / dur).clamp(0.0, 1.0) : 0.0;

  static WatchHistoryEntry fromMap(Map<String, Object?> m) => WatchHistoryEntry(
    show: (m['show'] as String?) ?? '',
    mid: (m['mid'] as String?) ?? '',
    kind: (m['kind'] as String?) ?? 'movie',
    title: (m['title'] as String?)?.isNotEmpty == true ? (m['title'] as String) : ((m['show'] as String?) ?? ''),
    poster: m['poster'] as String?,
    at: (m['at'] as num?)?.toInt() ?? 0,
    pos: (m['pos'] as num?)?.toDouble() ?? 0,
    dur: (m['dur'] as num?)?.toDouble() ?? 0,
    completed: m['completed'] == true,
    device: m['device'] as String?,
    season: (m['season'] as num?)?.toInt(),
    episode: (m['episode'] as num?)?.toInt(),
  );
}
