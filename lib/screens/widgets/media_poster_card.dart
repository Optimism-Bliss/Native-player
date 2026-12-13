import 'package:iconsax_plus/iconsax_plus.dart';
import 'package:material_ui/material_ui.dart';

import '../../api/models.dart';
import '../../api/torbox_api.dart';

/// Thẻ poster dùng chung cho hàng ngang trang chủ và lưới thư viện.
class MediaPosterCard extends StatelessWidget {
  const MediaPosterCard({
    super.key,
    required this.api,
    required this.item,
    required this.onTap,
    this.width,
  });

  final TorboxApiClient api;
  final MediaSummary item;
  final VoidCallback onTap;
  final double? width;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final imgUri = api.imageUrl(item.poster ?? item.backdrop, width: 'w342');
    final progress = item.resume?.fraction ?? 0;

    final card = InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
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
                        headers: imgUri.host == api.server.host ? api.authHeaders : null,
                        fit: BoxFit.cover,
                        errorBuilder: (_, _, _) => const Center(
                          child: Icon(IconsaxPlusLinear.video_play, size: 32),
                        ),
                      )
                    else
                      const Center(child: Icon(IconsaxPlusLinear.video_play, size: 32)),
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
                    if (item.isShow && item.count > 0)
                      Positioned(
                        top: 6,
                        left: 6,
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.72),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            '${item.count} tập',
                            style: theme.textTheme.labelSmall?.copyWith(color: Colors.white),
                          ),
                        ),
                      ),
                    if (progress > 0.02)
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: LinearProgressIndicator(
                          value: progress,
                          minHeight: 4,
                          backgroundColor: Colors.black54,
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
          if (item.year != null || item.resume != null)
            Text(
              [
                if (item.resume?.season != null && item.resume?.episode != null)
                  'S${item.resume!.season!.toString().padLeft(2, '0')}E${item.resume!.episode!.toString().padLeft(2, '0')}',
                if (item.year != null) '${item.year}',
              ].join(' · '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
        ],
      ),
    );

    if (width == null) return card;
    return SizedBox(width: width, child: card);
  }
}
