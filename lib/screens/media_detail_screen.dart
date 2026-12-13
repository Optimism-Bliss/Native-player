import 'dart:async';
import 'dart:math' as math;

import 'package:iconsax_plus/iconsax_plus.dart';
import 'package:material_ui/material_ui.dart';

import '../api/models.dart';
import '../api/torbox_api.dart';
import '../bridge.dart';
import '../player/direct_api_page_link.dart';
import '../player/player_screen.dart';
import '../player/version_scorer.dart';
import '../tv/protocol.dart';
import '../tv/remote_screen.dart';
import '../tv/sender.dart';

/// Màn hình chi tiết phim / series thuần Flutter:
/// - Nạp `/api/group`, gọi `/api/prewarm` trước cho bản tốt nhất / tập đang xem.
/// - Phim lẻ: chọn phiên bản qua [VersionScorer] (hỗ trợ đổi hồ sơ chất lượng).
/// - Series: chọn Mùa + Tập (gom nhiều bản cùng tập), nút ▶ Phát mở thẳng [PlayerScreen]
///   kèm [DirectApiPageLink] (không cần WebView).
class MediaDetailScreen extends StatefulWidget {
  const MediaDetailScreen({
    super.key,
    required this.api,
    required this.groupKey,
    this.initialSummary,
  });

  final TorboxApiClient api;
  final String groupKey;
  final MediaSummary? initialSummary;

  @override
  State<MediaDetailScreen> createState() => _MediaDetailScreenState();
}

class _MediaDetailScreenState extends State<MediaDetailScreen> {
  MediaGroupDetail? _detail;
  String? _error;
  bool _loading = true;
  QualityProfile _qprof = QualityProfile.auto;
  int _selectedFileIndex = 0;
  int? _selectedSeason;
  PairedTv? _pairedTv;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    _qprof = await QualityProfileStore.load();
    _pairedTv = await PairedTv.load();
    await _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final d = await widget.api.fetchGroup(widget.groupKey);
      if (!mounted) return;
      final screenPx = _screenShortPx(context);
      final seasons = _seasonNumbers(d);
      final bestIdx = d.files.isEmpty
          ? 0
          : VersionScorer.best(d.files, profile: _qprof, screenShortPx: screenPx).index;
      setState(() {
        _detail = d;
        _selectedFileIndex = bestIdx;
        _selectedSeason = seasons.isNotEmpty
            ? (_selectedSeason != null && seasons.contains(_selectedSeason)
                  ? _selectedSeason
                  : seasons.where((s) => s > 0).firstOrNull ?? seasons.first)
            : null;
        _loading = false;
      });
      // Hâm nóng CDN link ngay khi mở trang chi tiết
      if (d.files.isNotEmpty) {
        final warmKey = widget.initialSummary?.resume?.key ?? d.files[bestIdx].key;
        unawaited(widget.api.prewarm(warmKey));
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '$e';
      });
    }
  }

  int _screenShortPx(BuildContext context) {
    final mq = MediaQuery.sizeOf(context);
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return (math.min(mq.width, mq.height) * dpr).round();
  }

  List<int> _seasonNumbers(MediaGroupDetail d) {
    if (!d.isShow) return const [];
    final s = <int>{for (final f in d.files) f.season ?? 0}.toList();
    // Đưa Mùa 0 (Đặc biệt / OVA) xuống cuối giống Web UI
    s.sort((a, b) => (a == 0 ? 1000000 : a).compareTo(b == 0 ? 1000000 : b));
    return s;
  }

  List<List<MediaFile>> _episodesInSeason(MediaGroupDetail d, int season) {
    final grouped = <String, List<MediaFile>>{};
    for (final f in d.files) {
      if ((f.season ?? 0) != season) continue;
      final id = f.episode != null ? '$season:${f.episode}-${f.episodeEnd ?? ''}' : '$season:k:${f.key}';
      grouped.putIfAbsent(id, () => []).add(f);
    }
    final list = grouped.values.toList();
    list.sort((a, b) => (a.first.episode ?? 1000000).compareTo(b.first.episode ?? 1000000));
    return list;
  }

  QueueItem _toQueueItem(MediaGroupDetail d, MediaFile f) {
    final uri = widget.api.server.resolve(f.url.startsWith('/') ? f.url.substring(1) : f.url);
    final epText = d.isShow && f.episode != null
        ? (f.alias?.isNotEmpty == true
              ? f.alias!
              : 'S${(f.season ?? 0).toString().padLeft(2, '0')}E${f.episode!.toString().padLeft(2, '0')}')
        : '';
    final title = epText.isEmpty ? d.title : '${d.title} · $epText';

    SubtitleRef? sub;
    if (f.subUrl != null && f.subUrl!.isNotEmpty) {
      final subUri = widget.api.server.resolve(f.subUrl!.startsWith('/') ? f.subUrl!.substring(1) : f.subUrl!);
      sub = SubtitleRef(url: subUri, label: f.subLabel ?? 'Phụ đề', language: f.subLang);
    }
    return QueueItem(key: f.key, url: uri, title: title, subtitle: sub);
  }

  Future<void> _playFiles(MediaGroupDetail d, List<MediaFile> queueFiles, int index) async {
    if (queueFiles.isEmpty) return;
    final target = queueFiles[index];
    final prog = d.progress[target.key];
    final resumePos = (prog != null && prog.pos >= 60 && (prog.dur <= 0 || prog.fraction < 0.92))
        ? Duration(milliseconds: (prog.pos * 1000).round())
        : Duration.zero;

    final tv = _pairedTv;
    if (tv != null) {
      final pick = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Chọn thiết bị phát'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(IconsaxPlusLinear.mobile),
                title: const Text('Phát trên thiết bị này'),
                onTap: () => Navigator.pop(ctx, 'local'),
              ),
              ListTile(
                leading: const Icon(IconsaxPlusLinear.monitor),
                title: Text('Phát trên TV (${tv.name})'),
                onTap: () => Navigator.pop(ctx, 'tv'),
              ),
            ],
          ),
        ),
      );
      if (pick == null || !mounted) return;
      if (pick == 'tv') {
        await _castToTv(tv, d, queueFiles, index, resumePos);
        return;
      }
    }

    final request = PlayRequest(
      queue: [for (final f in queueFiles) _toQueueItem(d, f)],
      index: index,
      start: resumePos,
    );
    final pageLink = DirectApiPageLink(widget.api);
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PlayerScreen(
          request: request,
          page: pageLink.link,
          onProgress: (key, pos, dur) {
            unawaited(widget.api.postProgress(key, pos.inMilliseconds / 1000.0, dur.inMilliseconds / 1000.0));
          },
          onClosed: (_) => unawaited(pageLink.dispose()),
        ),
      ),
    );
    if (mounted) _load();
  }

  Future<void> _castToTv(
    PairedTv tv,
    MediaGroupDetail d,
    List<MediaFile> queueFiles,
    int index,
    Duration resumePos,
  ) async {
    final queue = [for (final f in queueFiles) _toQueueItem(d, f)];
    final rawPlay = {
      'type': 'play',
      'v': bridgeVersion,
      'index': index,
      'start': resumePos.inMilliseconds / 1000.0,
      'queue': [
        for (final item in queue)
          {
            'key': item.key,
            'url': item.url.toString(),
            'title': item.title,
            'subtitle': item.subtitle == null
                ? null
                : {
                    'url': item.subtitle!.url.toString(),
                    'label': item.subtitle!.label,
                    'lang': item.subtitle!.language,
                  },
          },
      ],
    };
    final tvClient = TvClient(tv);
    final directBridge = DirectApiPageLink(widget.api);
    final session = TvSession(
      client: tvClient,
      toPage: (event) async {
        final answer = await directBridge.resolveRawEvent(event);
        if (answer != null) {
          await tvClient.page(answer);
        }
      },
    );
    try {
      await tvClient.play(widget.api.server, rawPlay);
    } on TvError catch (e) {
      await directBridge.dispose();
      tvClient.close();
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
      return;
    }
    if (!mounted) {
      await directBridge.dispose();
      tvClient.close();
      return;
    }
    unawaited(session.start());
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => TvRemoteScreen(session: session, tvName: tv.name),
      ),
    );
    session.stop();
    await directBridge.dispose();
    tvClient.close();
    if (mounted) _load();
  }

  Future<void> _toggleMyList(MediaGroupDetail d) async {
    try {
      await widget.api.setMyList(d.key, on: !d.inList);
      if (mounted) await _load();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  Future<void> _toggleWatched(MediaGroupDetail d, MediaFile f) async {
    final isW = d.watchedKeys.contains(f.key);
    try {
      await widget.api.markWatched(key: f.key, mid: f.mid, watched: !isW);
      if (mounted) await _load();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  String _formatDurationMin(double? secs) {
    if (secs == null || secs <= 0) return '';
    final m = (secs / 60).round();
    return '$m phút';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final d = _detail;
    final summary = widget.initialSummary;

    final title = d?.title ?? summary?.title ?? 'Chi tiết';
    final backdropRaw = d?.backdrop ?? summary?.backdrop ?? d?.poster ?? summary?.poster;
    final backdropUri = widget.api.imageUrl(backdropRaw, width: 'w780');
    final posterUri = widget.api.imageUrl(d?.poster ?? summary?.poster, width: 'w342');

    return Scaffold(
      appBar: AppBar(title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis)),
      body: _loading && d == null
          ? const Center(child: CircularProgressIndicator())
          : _error != null && d == null
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(_error!, textAlign: TextAlign.center),
                    const SizedBox(height: 12),
                    FilledButton(onPressed: _load, child: const Text('Thử lại')),
                  ],
                ),
              ),
            )
          : d == null
          ? const SizedBox.shrink()
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView(
                padding: const EdgeInsets.only(bottom: 32),
                children: [
                  if (backdropUri != null)
                    SizedBox(
                      height: 210,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          Image.network(
                            backdropUri.toString(),
                            headers: backdropUri.host == widget.api.server.host ? widget.api.authHeaders : null,
                            fit: BoxFit.cover,
                            errorBuilder: (_, _, _) => Container(color: scheme.surfaceContainerHighest),
                          ),
                          DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: [Colors.transparent, theme.scaffoldBackgroundColor],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (posterUri != null)
                          ClipRRect(
                            borderRadius: BorderRadius.circular(10),
                            child: Image.network(
                              posterUri.toString(),
                              width: 100,
                              height: 150,
                              headers: posterUri.host == widget.api.server.host ? widget.api.authHeaders : null,
                              fit: BoxFit.cover,
                              errorBuilder: (_, _, _) => const SizedBox.shrink(),
                            ),
                          ),
                        if (posterUri != null) const SizedBox(width: 16),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(d.title, style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w600)),
                              if ((d.originalTitle ?? '').isNotEmpty && d.originalTitle != d.title)
                                Text(d.originalTitle!, style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant)),
                              const SizedBox(height: 6),
                              Wrap(
                                spacing: 8,
                                runSpacing: 4,
                                children: [
                                  if (d.year != null) Chip(label: Text('${d.year}'), visualDensity: VisualDensity.compact),
                                  if (d.rating != null && d.rating! > 0)
                                    Chip(label: Text('★ ${d.rating!.toStringAsFixed(1)}'), visualDensity: VisualDensity.compact),
                                  if (d.runtimeMinutes != null && d.runtimeMinutes! > 0)
                                    Chip(label: Text('${d.runtimeMinutes} phút'), visualDensity: VisualDensity.compact),
                                ],
                              ),
                              if (d.genres.isNotEmpty) ...[
                                const SizedBox(height: 6),
                                Text(d.genres.join(' · '), style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                              ],
                              const SizedBox(height: 8),
                              OutlinedButton.icon(
                                onPressed: () => _toggleMyList(d),
                                icon: Icon(d.inList ? IconsaxPlusBold.tick_circle : IconsaxPlusLinear.add, size: 16),
                                label: Text(d.inList ? 'Trong danh sách' : 'Thêm danh sách'),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  if ((d.overview ?? '').isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 6, 16, 12),
                      child: Text(d.overview!, style: theme.textTheme.bodyMedium),
                    ),
                  if (d.files.isEmpty)
                    const Padding(
                      padding: EdgeInsets.all(24),
                      child: Text('Chưa có file phát khả dụng trong kho.'),
                    )
                  else if (!d.isShow)
                    _buildMovieSection(d, theme, scheme)
                  else
                    _buildShowSection(d, theme, scheme),
                ],
              ),
            ),
    );
  }

  Widget _buildMovieSection(MediaGroupDetail d, ThemeData theme, ColorScheme scheme) {
    final idx = _selectedFileIndex.clamp(0, d.files.length - 1);
    final selected = d.files[idx];
    final scored = VersionScorer.score(
      idx,
      selected,
      profile: _qprof,
      screenShortPx: _screenShortPx(context),
    );
    final prog = d.progress[selected.key];
    final hasResume = prog != null && prog.pos >= 60 && (prog.dur <= 0 || prog.fraction < 0.92);
    final watched = d.watchedKeys.contains(selected.key);

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: () => _playFiles(d, [selected], 0),
                  icon: const Icon(IconsaxPlusBold.play),
                  label: Text(
                    hasResume
                        ? 'Tiếp tục (${(prog.pos / 60).floor()}:${(prog.pos.round() % 60).toString().padLeft(2, '0')})'
                        : 'Phát phim',
                  ),
                ),
              ),
              const SizedBox(width: 10),
              IconButton.filledTonal(
                tooltip: watched ? 'Bỏ đánh dấu đã xem' : 'Đánh dấu đã xem',
                onPressed: () => _toggleWatched(d, selected),
                icon: Icon(watched ? IconsaxPlusBold.tick_circle : IconsaxPlusLinear.record),
              ),
            ],
          ),
          if (scored.reasons.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              '★ Chọn sẵn (${_qprof.label}): ${scored.reasons.take(3).join(' · ')}',
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.primary),
            ),
          ],
          if (d.files.length > 1) ...[
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(child: Text('Chọn phiên bản (${d.files.length})', style: theme.textTheme.titleSmall)),
                DropdownButton<QualityProfile>(
                  value: _qprof,
                  onChanged: (v) async {
                    if (v == null) return;
                    await QualityProfileStore.save(v);
                    if (!mounted) return;
                    final best = VersionScorer.best(d.files, profile: v, screenShortPx: _screenShortPx(context)).index;
                    setState(() {
                      _qprof = v;
                      _selectedFileIndex = best;
                    });
                  },
                  items: [
                    for (final p in QualityProfile.values) DropdownMenuItem(value: p, child: Text(p.label)),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 8),
            for (var i = 0; i < d.files.length; i++)
              Card(
                color: i == idx ? scheme.primaryContainer.withValues(alpha: 0.45) : null,
                child: ListTile(
                  leading: Icon(i == idx ? IconsaxPlusBold.tick_circle : IconsaxPlusLinear.record),
                  title: Text(VersionScorer.formatLabel(d.files[i], fallbackNumber: i + 1)),
                  subtitle: Text(d.files[i].displayName, maxLines: 1, overflow: TextOverflow.ellipsis),
                  onTap: () => setState(() => _selectedFileIndex = i),
                ),
              ),
          ] else ...[
            const SizedBox(height: 10),
            Text(
              '${VersionScorer.formatLabel(selected)} · ${selected.displayName}',
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildShowSection(MediaGroupDetail d, ThemeData theme, ColorScheme scheme) {
    final seasons = _seasonNumbers(d);
    final activeSeason = _selectedSeason ?? seasons.first;
    final epGroups = _episodesInSeason(d, activeSeason);
    final screenPx = _screenShortPx(context);

    // Hàng đợi phát tất cả tập đã chọn bản tối ưu trong mùa hiện tại
    final seasonBestFiles = [
      for (final vers in epGroups)
        vers[VersionScorer.best(vers, profile: _qprof, screenShortPx: screenPx).index],
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (seasons.length > 1)
          SizedBox(
            height: 44,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              children: [
                for (final s in seasons)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text(s == 0 ? 'Đặc biệt' : 'Mùa $s'),
                      selected: s == activeSeason,
                      onSelected: (_) => setState(() => _selectedSeason = s),
                    ),
                  ),
              ],
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
          child: Row(
            children: [
              Text('${epGroups.length} tập trong kho', style: theme.textTheme.titleSmall),
              const Spacer(),
              if (seasonBestFiles.isNotEmpty)
                FilledButton.tonalIcon(
                  onPressed: () => _playFiles(d, seasonBestFiles, 0),
                  icon: const Icon(IconsaxPlusBold.play, size: 16),
                  label: const Text('Phát từ đầu mùa'),
                ),
            ],
          ),
        ),
        for (var i = 0; i < epGroups.length; i++)
          Builder(
            builder: (context) {
              final f = seasonBestFiles[i];
              final prog = d.progress[f.key];
              final frac = prog?.fraction ?? 0.0;
              final watched = d.watchedKeys.contains(f.key) || frac >= 0.9;
              final epTitle = f.alias?.isNotEmpty == true
                  ? f.alias!
                  : 'Tập ${f.episode ?? (i + 1)}${f.episodeEnd != null ? '-${f.episodeEnd}' : ''}';
              return Card(
                margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                child: Column(
                  children: [
                    ListTile(
                      leading: Icon(
                        watched
                            ? IconsaxPlusBold.tick_circle
                            : frac > 0.02
                            ? IconsaxPlusBold.play
                            : IconsaxPlusLinear.play_circle,
                        color: watched || frac > 0.02 ? scheme.primary : null,
                      ),
                      title: Text(epTitle),
                      subtitle: Text(
                        [
                          VersionScorer.formatLabel(f),
                          _formatDurationMin(f.duration),
                          if (epGroups[i].length > 1) '${epGroups[i].length} bản',
                        ].where((s) => s.isNotEmpty).join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: IconButton(
                        tooltip: watched ? 'Bỏ đánh dấu đã xem' : 'Đánh dấu đã xem',
                        icon: Icon(watched ? IconsaxPlusBold.tick_circle : IconsaxPlusLinear.record, size: 20),
                        onPressed: () => _toggleWatched(d, f),
                      ),
                      onTap: () => _playFiles(d, seasonBestFiles, i),
                    ),
                    if (frac > 0.02 && !watched)
                      LinearProgressIndicator(value: frac, minHeight: 3),
                  ],
                ),
              );
            },
          ),
      ],
    );
  }
}
