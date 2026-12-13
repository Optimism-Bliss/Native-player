import 'package:iconsax_plus/iconsax_plus.dart';
import 'package:material_ui/material_ui.dart';

import '../../api/models.dart';
import '../../api/torbox_api.dart';
import '../media_detail_screen.dart';
import '../widgets/media_poster_card.dart';

/// Tab Trang chủ native: Xem tiếp, Danh sách của tôi, Mới thêm, Phổ biến, Thể loại (`/api/home`).
class HomeTab extends StatefulWidget {
  const HomeTab({super.key, required this.api, required this.onUnauthorized});

  final TorboxApiClient api;
  final Future<void> Function() onUnauthorized;

  @override
  State<HomeTab> createState() => _HomeTabState();
}

class _HomeTabState extends State<HomeTab> {
  HomeData? _home;
  String? _error;
  bool _loading = true;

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
      final data = await widget.api.fetchHome();
      if (!mounted) return;
      setState(() {
        _home = data;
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

  Future<void> _openGroup(MediaSummary item) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => MediaDetailScreen(
          api: widget.api,
          groupKey: item.group,
          initialSummary: item,
        ),
      ),
    );
    if (mounted) _load();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final home = _home;

    if (_loading && home == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null && home == null) {
      return Center(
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
      );
    }

    final isEmpty =
        home == null || (home.continueWatching.isEmpty && home.mylist.isEmpty && home.rows.isEmpty);
    if (isEmpty) {
      return RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          children: [
            const SizedBox(height: 120),
            Icon(IconsaxPlusLinear.video_play, size: 52, color: theme.colorScheme.onSurfaceVariant),
            const SizedBox(height: 12),
            Text('Thư viện đang trống hoặc hồ sơ chưa có dữ liệu.', textAlign: TextAlign.center),
          ],
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          if (home.continueWatching.isNotEmpty)
            _HomeSection(
              title: 'Xem tiếp',
              api: widget.api,
              items: home.continueWatching,
              onTap: _openGroup,
            ),
          if (home.mylist.isNotEmpty)
            _HomeSection(
              title: 'Danh sách của tôi',
              api: widget.api,
              items: home.mylist,
              onTap: _openGroup,
            ),
          for (final row in home.rows)
            _HomeSection(
              title: row.title,
              api: widget.api,
              items: row.items,
              onTap: _openGroup,
            ),
        ],
      ),
    );
  }
}

class _HomeSection extends StatelessWidget {
  const _HomeSection({
    required this.title,
    required this.api,
    required this.items,
    required this.onTap,
  });

  final String title;
  final TorboxApiClient api;
  final List<MediaSummary> items;
  final ValueChanged<MediaSummary> onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 18, 16, 10),
          child: Text(title, style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600)),
        ),
        SizedBox(
          height: 256,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            itemCount: items.length,
            separatorBuilder: (_, _) => const SizedBox(width: 12),
            itemBuilder: (context, index) => MediaPosterCard(
              api: api,
              item: items[index],
              width: 130,
              onTap: () => onTap(items[index]),
            ),
          ),
        ),
      ],
    );
  }
}
