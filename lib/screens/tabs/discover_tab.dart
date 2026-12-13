import 'dart:async';

import 'package:iconsax_plus/iconsax_plus.dart';
import 'package:material_ui/material_ui.dart';

import '../../api/models.dart';
import '../../api/torbox_api.dart';
import '../discover_detail_screen.dart';

/// Tab Khám phá native: Thịnh hành, Mới ra rạp, Sắp chiếu, Tìm TMDB & Đang theo dõi.
class DiscoverTab extends StatefulWidget {
  const DiscoverTab({super.key, required this.api, required this.onUnauthorized});

  final TorboxApiClient api;
  final Future<void> Function() onUnauthorized;

  @override
  State<DiscoverTab> createState() => _DiscoverTabState();
}

class _DiscoverTabState extends State<DiscoverTab> {
  static const _sections = <(String, String)>[
    ('trending', 'Thịnh hành'),
    ('now_playing', 'Đang chiếu rạp'),
    ('upcoming', 'Sắp chiếu'),
    ('follows', 'Đang theo dõi'),
  ];

  final _searchCtl = TextEditingController();
  final _scrollCtl = ScrollController();
  Timer? _debounce;

  String _section = 'trending';
  String _kind = 'movie';
  final List<DiscoverItem> _items = [];
  int _page = 1;
  bool _hasMore = true;
  bool _loading = true;
  bool _loadingMore = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _scrollCtl.addListener(_onScroll);
    _loadFirst();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _scrollCtl.dispose();
    _searchCtl.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_section == 'follows' || !_hasMore || _loading || _loadingMore) return;
    if (_scrollCtl.position.pixels >= _scrollCtl.position.maxScrollExtent - 320) {
      _loadMore();
    }
  }

  Future<void> _loadFirst() async {
    setState(() {
      _loading = true;
      _error = null;
      _page = 1;
      _hasMore = true;
    });
    try {
      if (_section == 'follows' && _searchCtl.text.trim().isEmpty) {
        final follows = await widget.api.listFollows();
        if (!mounted) return;
        setState(() {
          _items
            ..clear()
            ..addAll(follows);
          _hasMore = false;
          _loading = false;
        });
        return;
      }
      final res = await widget.api.fetchDiscover(
        section: _section,
        kind: _kind,
        q: _searchCtl.text,
        page: 1,
      );
      if (!mounted) return;
      setState(() {
        _items
          ..clear()
          ..addAll(res.items);
        _page = res.page;
        _hasMore = res.hasMore;
        _loading = false;
      });
    } on TorboxApiException catch (e) {
      if (!mounted) return;
      if (e.isUnauthorized) {
        await widget.onUnauthorized();
        return;
      }
      setState(() {
        _loading = false;
        _error = e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '$e';
      });
    }
  }

  Future<void> _loadMore() async {
    setState(() => _loadingMore = true);
    try {
      final res = await widget.api.fetchDiscover(
        section: _section,
        kind: _kind,
        q: _searchCtl.text,
        page: _page + 1,
      );
      if (!mounted) return;
      setState(() {
        _items.addAll(res.items);
        _page = res.page;
        _hasMore = res.hasMore;
        _loadingMore = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  void _onSearchChanged(String _) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), _loadFirst);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final width = MediaQuery.sizeOf(context).width;
    final cols = width >= 1100
        ? 6
        : width >= 840
        ? 5
        : width >= 600
        ? 4
        : 3;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _searchCtl,
                  onChanged: _onSearchChanged,
                  onSubmitted: (_) => _loadFirst(),
                  decoration: InputDecoration(
                    hintText: 'Tìm phim / series trên TMDB…',
                    prefixIcon: const Icon(IconsaxPlusLinear.search_normal_1),
                    isDense: true,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                    suffixIcon: _searchCtl.text.isNotEmpty
                        ? IconButton(
                            icon: const Icon(IconsaxPlusLinear.close_circle),
                            onPressed: () {
                              _searchCtl.clear();
                              _loadFirst();
                            },
                          )
                        : null,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'movie', label: Text('Phim')),
                  ButtonSegment(value: 'tv', label: Text('Series')),
                ],
                selected: {_kind},
                onSelectionChanged: (v) {
                  setState(() => _kind = v.first);
                  _loadFirst();
                },
              ),
            ],
          ),
        ),
        SizedBox(
          height: 42,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            children: [
              for (final (k, label) in _sections)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    label: Text(label),
                    selected: _section == k,
                    onSelected: (_) {
                      if (_section == k) return;
                      setState(() => _section = k);
                      _loadFirst();
                    },
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 6),
        Expanded(
          child: _loading && _items.isEmpty
              ? const Center(child: CircularProgressIndicator())
              : _error != null && _items.isEmpty
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(_error!),
                      const SizedBox(height: 12),
                      FilledButton(onPressed: _loadFirst, child: const Text('Thử lại')),
                    ],
                  ),
                )
              : _items.isEmpty
              ? const Center(child: Text('Không có mục nào.'))
              : RefreshIndicator(
                  onRefresh: _loadFirst,
                  child: GridView.builder(
                    controller: _scrollCtl,
                    padding: const EdgeInsets.fromLTRB(16, 6, 16, 24),
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: cols,
                      crossAxisSpacing: 12,
                      mainAxisSpacing: 14,
                      childAspectRatio: 0.50,
                    ),
                    itemCount: _items.length + (_loadingMore ? 1 : 0),
                    itemBuilder: (context, index) {
                      if (index >= _items.length) {
                        return const Center(child: CircularProgressIndicator());
                      }
                      final item = _items[index];
                      final imgUri = widget.api.imageUrl(item.poster ?? item.backdrop, width: 'w342');
                      return InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: () async {
                          await Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) => DiscoverDetailScreen(
                                api: widget.api,
                                kind: item.kind,
                                tmdbId: item.id,
                                initialItem: item,
                              ),
                            ),
                          );
                          if (mounted && _section == 'follows') _loadFirst();
                        },
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            AspectRatio(
                              aspectRatio: 2 / 3,
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(12),
                                child: Container(
                                  color: scheme.surfaceContainerHighest,
                                  child: Stack(
                                    fit: StackFit.expand,
                                    children: [
                                      if (imgUri != null)
                                        Image.network(
                                          imgUri.toString(),
                                          headers: imgUri.host == widget.api.server.host ? widget.api.authHeaders : null,
                                          fit: BoxFit.cover,
                                          errorBuilder: (_, _, _) => const Center(
                                            child: Icon(IconsaxPlusLinear.video_play, size: 32),
                                          ),
                                        )
                                      else
                                        const Center(child: Icon(IconsaxPlusLinear.video_play, size: 32)),
                                      if (item.inLibrary > 0)
                                        Positioned(
                                          top: 6,
                                          left: 6,
                                          child: Container(
                                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                            decoration: BoxDecoration(
                                              color: scheme.primary,
                                              borderRadius: BorderRadius.circular(6),
                                            ),
                                            child: Text(
                                              'Trong kho',
                                              style: theme.textTheme.labelSmall?.copyWith(color: scheme.onPrimary),
                                            ),
                                          ),
                                        ),
                                      if (item.rating != null && item.rating! > 0)
                                        Positioned(
                                          top: 6,
                                          right: 6,
                                          child: Container(
                                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                            decoration: BoxDecoration(
                                              color: Colors.black.withValues(alpha: 0.72),
                                              borderRadius: BorderRadius.circular(6),
                                            ),
                                            child: Text(
                                              item.rating!.toStringAsFixed(1),
                                              style: theme.textTheme.labelSmall?.copyWith(color: Colors.white),
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              item.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w500),
                            ),
                            Text(
                              [
                                item.kind == 'tv' ? 'Series' : 'Phim',
                                if (item.year != null) '${item.year}',
                              ].join(' · '),
                              style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
        ),
      ],
    );
  }
}
