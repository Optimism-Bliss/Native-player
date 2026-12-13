import 'package:iconsax_plus/iconsax_plus.dart';
import 'package:material_ui/material_ui.dart';

import '../api/models.dart';
import '../api/torbox_api.dart';
import 'media_detail_screen.dart';

/// Màn hình Lịch sử xem thuần Flutter (`/api/watch/history`).
class WatchHistoryScreen extends StatefulWidget {
  const WatchHistoryScreen({super.key, required this.api});

  final TorboxApiClient api;

  @override
  State<WatchHistoryScreen> createState() => _WatchHistoryScreenState();
}

class _WatchHistoryScreenState extends State<WatchHistoryScreen> {
  final _scrollCtl = ScrollController();
  final List<WatchHistoryEntry> _items = [];
  int _page = 0;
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
    _scrollCtl.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_hasMore || _loading || _loadingMore) return;
    if (_scrollCtl.position.pixels >= _scrollCtl.position.maxScrollExtent - 300) {
      _loadMore();
    }
  }

  Future<void> _loadFirst() async {
    setState(() {
      _loading = true;
      _error = null;
      _page = 0;
    });
    try {
      final res = await widget.api.fetchWatchHistory(page: 0);
      if (!mounted) return;
      setState(() {
        _items
          ..clear()
          ..addAll(res.items);
        _hasMore = res.hasMore;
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

  Future<void> _loadMore() async {
    setState(() => _loadingMore = true);
    try {
      final next = _page + 1;
      final res = await widget.api.fetchWatchHistory(page: next);
      if (!mounted) return;
      setState(() {
        _items.addAll(res.items);
        _page = next;
        _hasMore = res.hasMore;
        _loadingMore = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  Future<void> _deleteShow(String show) async {
    try {
      await widget.api.deleteWatchHistory(show: show);
      if (mounted) await _loadFirst();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  Future<void> _clearAll() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Xoá lịch sử xem'),
        content: const Text('Xoá toàn bộ nhật ký lịch sử xem của hồ sơ này? (Vị trí đang xem dở vẫn được giữ.)'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Huỷ')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Xoá tất cả')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await widget.api.deleteWatchHistory(all: true);
      if (mounted) await _loadFirst();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Lịch sử xem'),
        actions: [
          if (_items.isNotEmpty)
            IconButton(
              tooltip: 'Xoá tất cả',
              icon: const Icon(IconsaxPlusLinear.close_circle),
              onPressed: _clearAll,
            ),
        ],
      ),
      body: _loading && _items.isEmpty
          ? const Center(child: CircularProgressIndicator())
          : _error != null && _items.isEmpty
          ? Center(child: Text(_error!))
          : _items.isEmpty
          ? const Center(child: Text('Chưa có lịch sử xem nào.'))
          : RefreshIndicator(
              onRefresh: _loadFirst,
              child: ListView.builder(
                controller: _scrollCtl,
                padding: const EdgeInsets.all(12),
                itemCount: _items.length + (_loadingMore ? 1 : 0),
                itemBuilder: (context, index) {
                  if (index >= _items.length) {
                    return const Padding(
                      padding: EdgeInsets.all(16),
                      child: Center(child: CircularProgressIndicator()),
                    );
                  }
                  final item = _items[index];
                  final imgUri = widget.api.imageUrl(item.poster, width: 'w185');
                  final epLabel = (item.season != null && item.episode != null)
                      ? 'S${item.season!.toString().padLeft(2, '0')}E${item.episode!.toString().padLeft(2, '0')}'
                      : '';
                  return Card(
                    child: ListTile(
                      leading: imgUri != null
                          ? ClipRRect(
                              borderRadius: BorderRadius.circular(6),
                              child: Image.network(
                                imgUri.toString(),
                                width: 42,
                                height: 62,
                                headers: imgUri.host == widget.api.server.host ? widget.api.authHeaders : null,
                                fit: BoxFit.cover,
                                errorBuilder: (_, _, _) => const Icon(IconsaxPlusLinear.video_play),
                              ),
                            )
                          : const Icon(IconsaxPlusLinear.video_play),
                      title: Text(item.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: Text(
                        [
                          if (epLabel.isNotEmpty) epLabel,
                          item.completed
                              ? 'Đã xem'
                              : item.dur > 0
                              ? '${(item.fraction * 100).round()}%'
                              : '',
                          if ((item.device ?? '').isNotEmpty) item.device!,
                        ].where((s) => s.isNotEmpty).join(' · '),
                      ),
                      trailing: IconButton(
                        tooltip: 'Xoá mục này',
                        icon: const Icon(IconsaxPlusLinear.close_circle, size: 20),
                        onPressed: () => _deleteShow(item.show),
                      ),
                      onTap: item.show.isEmpty
                          ? null
                          : () => Navigator.of(context).push(
                              MaterialPageRoute<void>(
                                builder: (_) => MediaDetailScreen(api: widget.api, groupKey: item.show),
                              ),
                            ),
                    ),
                  );
                },
              ),
            ),
    );
  }
}
