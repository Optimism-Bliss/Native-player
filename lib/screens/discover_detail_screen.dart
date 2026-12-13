import 'dart:async';
import 'dart:math' as math;

import 'package:iconsax_plus/iconsax_plus.dart';
import 'package:material_ui/material_ui.dart';

import '../api/models.dart';
import '../api/torbox_api.dart';
import '../bridge.dart';
import '../player/direct_api_page_link.dart';
import '../player/player_screen.dart';
import 'media_detail_screen.dart';

/// Màn hình chi tiết Khám phá TMDB:
/// - Theo dõi / Bỏ theo dõi (`/api/follows`)
/// - Chuyển thẳng sang `MediaDetailScreen` nếu đã có trong thư viện
/// - Hoặc tìm nguồn addon (`/api/play/options` -> `/api/sources/select`) và phát ngay!
class DiscoverDetailScreen extends StatefulWidget {
  const DiscoverDetailScreen({
    super.key,
    required this.api,
    required this.kind,
    required this.tmdbId,
    this.initialItem,
  });

  final TorboxApiClient api;
  final String kind;
  final int tmdbId;
  final DiscoverItem? initialItem;

  @override
  State<DiscoverDetailScreen> createState() => _DiscoverDetailScreenState();
}

class _DiscoverDetailScreenState extends State<DiscoverDetailScreen> {
  DiscoverDetail? _detail;
  String? _error;
  bool _loading = true;
  bool _searchingStreams = false;
  PlayOptionsResult? _options;
  int _selectedSeason = 1;
  int _selectedEpisode = 1;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final d = await widget.api.fetchDiscoverItem(widget.kind, widget.tmdbId);
      if (!mounted) return;
      setState(() {
        _detail = d;
        final pickSeason = d.seasons.where((s) => s.seasonNumber > 0).firstOrNull ?? d.seasons.firstOrNull;
        if (pickSeason != null) _selectedSeason = pickSeason.seasonNumber;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '$e';
      });
    }
  }

  Future<void> _toggleFollow(String status) async {
    try {
      await widget.api.setFollow(kind: widget.kind, id: widget.tmdbId, status: status);
      if (mounted) await _load();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  Future<void> _findStreams() async {
    setState(() => _searchingStreams = true);
    try {
      final mq = MediaQuery.sizeOf(context);
      final dpr = MediaQuery.devicePixelRatioOf(context);
      final screenPx = (math.min(mq.width, mq.height) * dpr).round();
      final res = await widget.api.fetchPlayOptions(
        kind: widget.kind,
        id: widget.tmdbId,
        season: widget.kind == 'tv' ? _selectedSeason : null,
        episode: widget.kind == 'tv' ? _selectedEpisode : null,
        screen: screenPx,
      );
      if (!mounted) return;
      setState(() {
        _options = res;
        _searchingStreams = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _searchingStreams = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  Future<void> _playAddonStream(AddonStreamOption opt, {bool confirm = false}) async {
    final title = _detail?.title ?? widget.initialItem?.title ?? 'TorBox STRM';
    final fullTitle = widget.kind == 'tv'
        ? '$title · S${_selectedSeason.toString().padLeft(2, '0')}E${_selectedEpisode.toString().padLeft(2, '0')}'
        : title;
    try {
      final picked = await widget.api.selectSource(token: opt.token, action: 'play', confirm: confirm);
      if (!mounted) return;
      final url = widget.api.server.resolve(picked.url.startsWith('/') ? picked.url.substring(1) : picked.url);
      final request = PlayRequest(
        queue: [QueueItem(key: picked.key, url: url, title: fullTitle)],
        index: 0,
        start: Duration.zero,
      );
      final pageLink = DirectApiPageLink(widget.api);
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => PlayerScreen(
            request: request,
            page: pageLink.link,
            onProgress: (k, pos, dur) {
              unawaited(widget.api.postProgress(k, pos.inMilliseconds / 1000.0, dur.inMilliseconds / 1000.0));
            },
            onClosed: (_) => unawaited(pageLink.dispose()),
          ),
        ),
      );
    } on TorboxApiException catch (e) {
      if (!mounted) return;
      if (e.statusCode == 409 && !confirm) {
        final ok = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Nguồn chưa chắc chắn cache'),
            content: Text(e.message),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Huỷ')),
              FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Vẫn thử phát')),
            ],
          ),
        );
        if (ok == true) await _playAddonStream(opt, confirm: true);
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  String _formatSize(int? bytes) {
    if (bytes == null || bytes <= 0) return '';
    return bytes >= 1073741824
        ? '${(bytes / 1073741824).toStringAsFixed(1)} GB'
        : '${(bytes / 1048576).toStringAsFixed(0)} MB';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final d = _detail;
    final init = widget.initialItem;
    final title = d?.title ?? init?.title ?? 'Khám phá';
    final posterUri = widget.api.imageUrl(d?.poster ?? init?.poster, width: 'w342');
    final followed = d?.followStatus != null && d!.followStatus != 'none' && d.followStatus != 'ignored';

    return Scaffold(
      appBar: AppBar(title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis)),
      body: _loading && d == null
          ? const Center(child: CircularProgressIndicator())
          : _error != null && d == null
          ? Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(_error!),
                  const SizedBox(height: 12),
                  FilledButton(onPressed: _load, child: const Text('Thử lại')),
                ],
              ),
            )
          : d == null
          ? const SizedBox.shrink()
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (posterUri != null)
                      ClipRRect(
                        borderRadius: BorderRadius.circular(10),
                        child: Image.network(
                          posterUri.toString(),
                          width: 105,
                          height: 158,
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
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 6,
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
                        ],
                      ),
                    ),
                  ],
                ),
                if ((d.overview ?? '').isNotEmpty) ...[
                  const SizedBox(height: 14),
                  Text(d.overview!, style: theme.textTheme.bodyMedium),
                ],
                const SizedBox(height: 16),
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  children: [
                    if (d.inLibrary > 0)
                      FilledButton.icon(
                        onPressed: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => MediaDetailScreen(
                              api: widget.api,
                              groupKey: 'tmdb|${widget.kind}|${widget.tmdbId}',
                            ),
                          ),
                        ),
                        icon: const Icon(IconsaxPlusBold.play),
                        label: const Text('Mở trong kho'),
                      ),
                    FilledButton.tonalIcon(
                      onPressed: _searchingStreams ? null : _findStreams,
                      icon: _searchingStreams
                          ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                          : const Icon(IconsaxPlusLinear.flash_1),
                      label: const Text('Tìm nguồn & Phát'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => _toggleFollow(followed ? 'none' : 'watch_later'),
                      icon: Icon(followed ? IconsaxPlusBold.tick_circle : IconsaxPlusLinear.add),
                      label: Text(followed ? 'Đang theo dõi' : 'Theo dõi'),
                    ),
                  ],
                ),
                if (widget.kind == 'tv' && d.seasons.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(
                        child: DropdownButtonFormField<int>(
                          initialValue: d.seasons.any((s) => s.seasonNumber == _selectedSeason)
                              ? _selectedSeason
                              : null,
                          decoration: const InputDecoration(labelText: 'Mùa', border: OutlineInputBorder(), isDense: true),
                          items: [
                            for (final s in d.seasons)
                              DropdownMenuItem(value: s.seasonNumber, child: Text('${s.name} (${s.episodeCount} tập)')),
                          ],
                          onChanged: (v) {
                            if (v != null) setState(() => _selectedSeason = v);
                          },
                        ),
                      ),
                      const SizedBox(width: 10),
                      SizedBox(
                        width: 110,
                        child: TextFormField(
                          initialValue: '$_selectedEpisode',
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(labelText: 'Tập', border: OutlineInputBorder(), isDense: true),
                          onChanged: (v) {
                            final n = int.tryParse(v.trim());
                            if (n != null && n > 0) _selectedEpisode = n;
                          },
                        ),
                      ),
                    ],
                  ),
                ],
                if (_options != null) ...[
                  const SizedBox(height: 20),
                  Text('Nguồn tìm được (${_options!.streams.length})', style: theme.textTheme.titleSmall),
                  if (_options!.message.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(_options!.message, style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                    ),
                  const SizedBox(height: 8),
                  if (_options!.streams.isEmpty)
                    const Text('Không tìm thấy nguồn addon nào khả dụng.'),
                  for (final st in _options!.streams)
                    Card(
                      child: ListTile(
                        leading: Icon(st.cached ? IconsaxPlusBold.tick_circle : IconsaxPlusLinear.play_circle, color: st.cached ? scheme.primary : null),
                        title: Text(st.label, maxLines: 2, overflow: TextOverflow.ellipsis),
                        subtitle: Text(
                          [
                            st.resolution ?? '',
                            _formatSize(st.sizeBytes),
                            st.provider ?? '',
                            st.cached ? 'Đã cache' : 'Chưa cache',
                          ].where((s) => s.isNotEmpty).join(' · '),
                        ),
                        onTap: () => _playAddonStream(st),
                      ),
                    ),
                ],
              ],
            ),
    );
  }
}
