import 'dart:async';

import 'package:iconsax_plus/iconsax_plus.dart';
import 'package:material_ui/material_ui.dart';

import '../../api/models.dart';
import '../../api/torbox_api.dart';
import '../media_detail_screen.dart';
import '../widgets/media_poster_card.dart';

/// Tab Thư viện native (`/api/library` + `/api/facets`): tìm kiếm, lọc loại & thể loại, cuộn phân trang.
class LibraryTab extends StatefulWidget {
  const LibraryTab({super.key, required this.api, required this.onUnauthorized});

  final TorboxApiClient api;
  final Future<void> Function() onUnauthorized;

  @override
  State<LibraryTab> createState() => _LibraryTabState();
}

class _LibraryTabState extends State<LibraryTab> {
  static const _types = <(String, String)>[
    ('movie', 'Phim lẻ'),
    ('show', 'Series'),
    ('anime', 'Anime'),
    ('donghua', 'HHTQ'),
    ('jav', 'JAV'),
  ];

  static const _sorts = <(String, String)>[
    ('recent', 'Mới thêm'),
    ('popular', 'Phổ biến'),
    ('rating', 'Điểm cao'),
    ('year', 'Năm phát hành'),
  ];

  final _searchCtl = TextEditingController();
  final _scrollCtl = ScrollController();
  Timer? _debounce;

  String _type = 'movie';
  String _sort = 'recent';
  String _genre = '';
  List<String> _genres = const [];
  final List<MediaSummary> _items = [];
  int _page = 0;
  bool _hasMore = true;
  bool _loading = true;
  bool _loadingMore = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _scrollCtl.addListener(_onScroll);
    _reloadAll();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _scrollCtl.dispose();
    _searchCtl.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_hasMore || _loading || _loadingMore) return;
    if (_scrollCtl.position.pixels >= _scrollCtl.position.maxScrollExtent - 320) {
      _loadNextPage();
    }
  }

  Future<void> _reloadAll() async {
    _loadFacets();
    await _loadFirstPage();
  }

  Future<void> _loadFacets() async {
    try {
      final list = await widget.api.fetchGenres(_type);
      if (mounted) setState(() => _genres = list.take(24).toList());
    } catch (_) {}
  }

  Future<void> _loadFirstPage() async {
    setState(() {
      _loading = true;
      _error = null;
      _page = 0;
      _hasMore = true;
    });
    try {
      final page = await widget.api.fetchLibrary(
        mediaType: _type,
        q: _searchCtl.text,
        genre: _genre,
        sort: _sort,
        page: 0,
      );
      if (!mounted) return;
      setState(() {
        _items
          ..clear()
          ..addAll(page.items);
        _page = 0;
        _hasMore = page.hasMore;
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

  Future<void> _loadNextPage() async {
    setState(() => _loadingMore = true);
    try {
      final next = _page + 1;
      final page = await widget.api.fetchLibrary(
        mediaType: _type,
        q: _searchCtl.text,
        genre: _genre,
        sort: _sort,
        page: next,
      );
      if (!mounted) return;
      setState(() {
        _items.addAll(page.items);
        _page = next;
        _hasMore = page.hasMore;
        _loadingMore = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  void _onSearchChanged(String _) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), _loadFirstPage);
  }

  @override
  Widget build(BuildContext context) {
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
                  onSubmitted: (_) => _loadFirstPage(),
                  decoration: InputDecoration(
                    hintText: 'Tìm tên phim, diễn viên, mã…',
                    prefixIcon: const Icon(IconsaxPlusLinear.search_normal_1),
                    isDense: true,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                    suffixIcon: _searchCtl.text.isNotEmpty
                        ? IconButton(
                            icon: const Icon(IconsaxPlusLinear.close_circle),
                            onPressed: () {
                              _searchCtl.clear();
                              _loadFirstPage();
                            },
                          )
                        : null,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              PopupMenuButton<String>(
                tooltip: 'Sắp xếp',
                initialValue: _sort,
                icon: const Icon(IconsaxPlusLinear.more),
                onSelected: (v) {
                  setState(() => _sort = v);
                  _loadFirstPage();
                },
                itemBuilder: (_) => [
                  for (final (k, label) in _sorts) CheckedPopupMenuItem(value: k, checked: _sort == k, child: Text(label)),
                ],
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
              for (final (k, label) in _types)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    label: Text(label),
                    selected: _type == k,
                    onSelected: (_) {
                      if (_type == k) return;
                      setState(() {
                        _type = k;
                        _genre = '';
                        _genres = const [];
                      });
                      _reloadAll();
                    },
                  ),
                ),
            ],
          ),
        ),
        if (_genres.isNotEmpty)
          SizedBox(
            height: 40,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              children: [
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: FilterChip(
                    label: const Text('Mọi thể loại'),
                    selected: _genre.isEmpty,
                    onSelected: (_) {
                      if (_genre.isEmpty) return;
                      setState(() => _genre = '');
                      _loadFirstPage();
                    },
                  ),
                ),
                for (final g in _genres)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: FilterChip(
                      label: Text(g),
                      selected: _genre == g,
                      onSelected: (_) {
                        setState(() => _genre = _genre == g ? '' : g);
                        _loadFirstPage();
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
                      FilledButton(onPressed: _loadFirstPage, child: const Text('Thử lại')),
                    ],
                  ),
                )
              : _items.isEmpty
              ? const Center(child: Text('Không tìm thấy phim nào.'))
              : RefreshIndicator(
                  onRefresh: _loadFirstPage,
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
                      return MediaPosterCard(
                        api: widget.api,
                        item: item,
                        onTap: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => MediaDetailScreen(
                              api: widget.api,
                              groupKey: item.group,
                              initialSummary: item,
                            ),
                          ),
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
