import 'package:iconsax_plus/iconsax_plus.dart';
import 'package:material_ui/material_ui.dart';

import '../skip_marks.dart';
import '../skip_session.dart';
import '../watch_guard.dart';

/// "Bỏ qua mở đầu" over the picture while there is something to skip.
class SkipButton extends StatelessWidget {
  const SkipButton({super.key, required this.session, required this.raised});
  final SkipSession session;

  /// The controls are shown: stay above them.
  final bool raised;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<SkipSegment?>(
    valueListenable: session.current,
    builder: (context, s, _) => s == null
        ? const SizedBox.shrink()
        : SafeArea(
            child: Align(
              alignment: Alignment.bottomRight,
              child: Padding(
                padding: EdgeInsets.fromLTRB(24, 24, 24, raised ? 190 : 32),
                child: FilledButton.tonalIcon(
                  onPressed: () => session.skip(s),
                  icon: const Icon(IconsaxPlusLinear.next),
                  label: Text(session.label(s)),
                ),
              ),
            ),
          ),
  );
}

/// "Tập kế sau 24 giây" while an episode runs out: start it now, or stay.
class NextCard extends StatelessWidget {
  const NextCard({super.key, required this.session, required this.raised});
  final SkipSession session;

  /// The controls are shown: stay above them.
  final bool raised;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<NextOffer?>(
    valueListenable: session.next,
    builder: (context, o, _) => AnimatedSwitcher(
      duration: const Duration(milliseconds: 250),
      child: o == null
          ? const SizedBox.shrink()
          : SafeArea(
              key: ValueKey(o.title),
              child: Align(
                alignment: Alignment.bottomRight,
                child: Padding(
                  padding: EdgeInsets.fromLTRB(16, 16, 24, raised ? 190 : 32),
                  child: _card(context, o),
                ),
              ),
            ),
    ),
  );

  Widget _card(BuildContext context, NextOffer o) {
    final text = Theme.of(context).textTheme;
    return Container(
      constraints: const BoxConstraints(maxWidth: 360),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: const Color(0xEB121016),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0x24FFFFFF)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              SizedBox.square(
                dimension: 44,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    CircularProgressIndicator(
                      value: o.left.inSeconds / SkipSession.offerAt.inSeconds,
                      strokeWidth: 3,
                      color: Colors.white,
                      backgroundColor: Colors.white24,
                    ),
                    Center(child: Text('${o.left.inSeconds}', style: text.titleSmall)),
                  ],
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Tập kế', style: text.labelMedium?.copyWith(color: Colors.white70)),
                    const SizedBox(height: 2),
                    Text(o.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: text.titleSmall),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(backgroundColor: Colors.white, foregroundColor: Colors.black),
                  onPressed: session.c.next,
                  icon: const Icon(IconsaxPlusBold.play, size: 18),
                  label: const Text('Xem ngay'),
                ),
              ),
              const SizedBox(width: 10),
              TextButton(onPressed: session.stay, child: const Text('Ở lại')),
            ],
          ),
        ],
      ),
    );
  }
}

/// The film was stopped by the sleep timer, or waits before the next episode.
class GuardPrompt extends StatelessWidget {
  const GuardPrompt({super.key, required this.stop, required this.onResume, required this.onLeave});
  final GuardStop stop;
  final VoidCallback onResume;
  final VoidCallback onLeave;

  @override
  Widget build(BuildContext context) {
    final (title, resume) = switch (stop) {
      GuardStop.sleepTimer => ('Đã đến giờ hẹn, phim đang dừng', 'Xem tiếp'),
      GuardStop.episodeEnd => ('Đã hết tập như bạn hẹn', 'Xem tập kế'),
      GuardStop.idle => ('Bạn vẫn đang xem chứ?', 'Xem tập kế'),
    };
    return ColoredBox(
      color: Colors.black.withValues(alpha: 0.7),
      child: Center(
        child: Card(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(IconsaxPlusLinear.moon, size: 36),
                const SizedBox(height: 12),
                Text(title, textAlign: TextAlign.center, style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 20),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton(autofocus: true, onPressed: onResume, child: Text(resume)),
                    OutlinedButton(onPressed: onLeave, child: const Text('Về thư viện')),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
