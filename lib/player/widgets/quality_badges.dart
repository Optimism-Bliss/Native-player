import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';

import '../../util/format.dart';
import '../hdr/hdr_pipeline.dart';
import '../player_host.dart' show ActiveTracks;

/// The colours of the quality badges on the web page's posters (`.ql` in the server's ui.html).
enum QualityGlow {
  dolbyVision([Color(0xFFA06BFF), Color(0xFF3D9BFF), Color(0xFF2BF0E0)], [0, .45, 1]),
  hdr10Plus([Color(0xFF35CCFF), Color(0xFF3BE893), Color(0xFFFFE433), Color(0xFFFF5348)], [0, .38, .68, 1]),
  hdr([Color(0xFFFF4F8F), Color(0xFFFF6A2F), Color(0xFFFFC933)], [0, .5, 1]),
  atmos([Color(0xFF1FE6FF), Color(0xFF5B86FF)], [0, 1]),
  dtsX([Color(0xFFFFC933), Color(0xFFFF7A3D)], [0, 1]);

  const QualityGlow(this.colors, this.stops);
  final List<Color> colors;
  final List<double> stops;
}

/// "4K DOLBY VISION": a word in white, then one in colour; either may be empty.
@immutable
class QualityBadge {
  const QualityBadge(this.plain, [this.word = '', this.glow = QualityGlow.hdr]);
  final String plain;
  final String word;
  final QualityGlow glow;

  @override
  bool operator ==(Object other) => other is QualityBadge && other.plain == plain && other.word == word && other.glow == glow;
  @override
  int get hashCode => Object.hash(plain, word, glow);
  @override
  String toString() => [plain, word].where((s) => s.isNotEmpty).join(' ');
}

/// What the name of a file says and its streams do not: mpv's tracks carry no mark for Atmos, DTS:X or HDR10+.
/// Same rules as `tech` / `audioOf` / `qFile` of the web page.
class _Name {
  _Name(String name) : _n = ' ${name.toLowerCase()} ';
  final String _n;

  bool _has(String pattern) => RegExp(pattern).hasMatch(_n);

  bool get dolbyVision => _has(r'dovi|dolby.?vision|[^a-z]dv[^a-z]');
  bool get hdr => _n.contains('hdr');
  bool get hdr10Plus => _has(r'hdr10(\+|plus|p[^a-z])');
  bool get atmos => _n.contains('atmos');
  bool get dtsX => _has(r'dts[-: ]?x[^a-z0-9]');
  bool get dtsHd => _has(r'dts-?hd');
  String get size => _has(r'2160p|[^a-z0-9](4k|uhd)[^a-z0-9]') ? '4K' : RegExp(r'(1440|1080|720|480)p').firstMatch(_n)?[0] ?? '';
  String get sound => _n.contains('truehd')
      ? 'TrueHD'
      : dtsHd
      ? 'DTS-HD'
      : _has(r'[^a-z]dts[^a-z]')
      ? 'DTS'
      : _has(r'ddp|dd\+|eac-?3|e-ac-?3')
      ? 'DD+'
      : _has(r'[^a-z](dd|ac-?3)[^a-z]')
      ? 'DD'
      : '';
}

/// The picture on screen. [name]: of the file, when the page sent it.
QualityBadge? pictureBadge({int? w, int? h, String? primaries, String? gamma, bool dolbyVision = false, String name = ''}) {
  final size = resolutionLabel(w, h), signal = hdrLabel(primaries, gamma);
  if (dolbyVision) return QualityBadge(size, 'DOLBY VISION', QualityGlow.dolbyVision);
  if (gamma == 'pq' && _Name(name).hdr10Plus) return QualityBadge(size, 'HDR10+', QualityGlow.hdr10Plus);
  if (gamma == 'pq' || gamma == 'hlg') return QualityBadge(size, signal);
  return size.isEmpty ? null : QualityBadge(size);
}

/// The sound being played. [name] speaks for the [main] track only, not for a commentary.
QualityBadge? soundBadge(AudioTrack? t, {String name = '', bool main = true}) {
  if (t == null) return null;
  final codec = (t.codec ?? '').toLowerCase(), said = _Name('${t.title ?? ''} ${main ? name : ''}');
  final label = switch (codec) {
    'eac3' => 'DD+',
    'ac3' => 'DD',
    'dts' => said.dtsHd ? 'DTS-HD' : 'DTS',
    _ => codecLabel(t.codec),
  };
  if (said.atmos && (codec == 'truehd' || codec == 'eac3')) return QualityBadge(label, 'ATMOS', QualityGlow.atmos);
  if (said.dtsX && codec == 'dts') return const QualityBadge('', 'DTS:X', QualityGlow.dtsX);
  final channels = switch (t.audiochannels ?? t.channelscount) {
    1 => '1.0',
    2 => '2.0',
    final n => channelLabel(n),
  };
  final text = [label, channels].where((s) => s.isNotEmpty).join(' ');
  return text.isEmpty ? null : QualityBadge(text);
}

/// Of a version that is not open: only its name is known.
List<QualityBadge> nameBadges(String name) {
  final n = _Name(name);
  return [
    if (n.dolbyVision)
      QualityBadge(n.size, 'DOLBY VISION', QualityGlow.dolbyVision)
    else if (n.hdr10Plus)
      QualityBadge(n.size, 'HDR10+', QualityGlow.hdr10Plus)
    else if (n.hdr)
      QualityBadge(n.size, 'HDR')
    else if (n.size.isNotEmpty)
      QualityBadge(n.size),
    if (n.atmos)
      QualityBadge(n.sound, 'ATMOS', QualityGlow.atmos)
    else if (n.dtsX)
      const QualityBadge('', 'DTS:X', QualityGlow.dtsX)
    else if (n.sound.isNotEmpty)
      QualityBadge(n.sound),
  ];
}

/// One badge. Painted as text with a gradient, without a layer of its own: it lies over the running film.
class QualityChip extends StatefulWidget {
  const QualityChip(this.badge, {super.key, this.size = 13});
  final QualityBadge badge;

  /// Of the letters; the rest follows, like `em` on the page.
  final double size;

  @override
  State<QualityChip> createState() => _QualityChipState();
}

class _QualityChipState extends State<QualityChip> {
  TextPainter? _plain, _word;

  TextPainter _text(String s, {Paint? paint}) => TextPainter(
    text: TextSpan(
      text: s,
      style: TextStyle(
        fontFamily: 'Be Vietnam Pro',
        fontWeight: FontWeight.w700,
        fontSize: widget.size,
        height: 1.15,
        color: paint == null ? Colors.white : null,
        foreground: paint,
      ),
    ),
    textDirection: TextDirection.ltr,
    maxLines: 1,
  )..layout();

  void _layout() {
    _plain?.dispose();
    _word?.dispose();
    final b = widget.badge;
    _plain = b.plain.isEmpty ? null : _text(b.plain);
    if (b.word.isEmpty) {
      _word = null;
    } else {
      final measured = _text(b.word);
      final paint = Paint()
        ..shader = ui.Gradient.linear(Offset.zero, Offset(measured.width, 0), b.glow.colors, b.glow.stops);
      measured.dispose();
      _word = _text(b.word, paint: paint);
    }
  }

  @override
  void initState() {
    super.initState();
    _layout();
  }

  @override
  void didUpdateWidget(QualityChip old) {
    super.didUpdateWidget(old);
    if (old.badge != widget.badge || old.size != widget.size) _layout();
  }

  @override
  void dispose() {
    _plain?.dispose();
    _word?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final em = widget.size;
    final gap = _plain != null && _word != null ? em * .32 : 0.0;
    return Semantics(
      label: '${widget.badge}',
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: const Color(0xDB0D0D10),
          borderRadius: BorderRadius.circular(em * .5),
          border: Border.all(color: const Color(0x24FFFFFF)),
        ),
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: em * .7, vertical: em * .36),
          child: CustomPaint(
            size: Size((_plain?.width ?? 0) + gap + (_word?.width ?? 0), (_plain ?? _word)?.height ?? 0),
            painter: _BadgePainter(_plain, _word, gap),
          ),
        ),
      ),
    );
  }
}

class _BadgePainter extends CustomPainter {
  const _BadgePainter(this.plain, this.word, this.gap);
  final TextPainter? plain, word;
  final double gap;

  @override
  void paint(Canvas canvas, Size size) {
    plain?.paint(canvas, Offset.zero);
    if (word == null) return;
    canvas.save();
    canvas.translate((plain?.width ?? 0) + gap, 0); // the gradient starts with the word
    word!.paint(canvas, Offset.zero);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_BadgePainter old) => old.plain != plain || old.word != word || old.gap != gap;
}

/// Several badges in a line, on to the next one where there is no room.
class QualityChips extends StatelessWidget {
  const QualityChips(this.badges, {super.key, this.size = 13});
  final List<QualityBadge> badges;
  final double size;

  @override
  Widget build(BuildContext context) =>
      Wrap(spacing: size * .5, runSpacing: size * .4, children: [for (final b in badges) QualityChip(b, size: size)]);
}

/// The player's own: what the film on screen really is (picture, codec, sound), from the decoder and the tracks.
class PlayingQuality extends StatefulWidget {
  const PlayingQuality({super.key, required this.player, required this.active, required this.hdr, required this.name, required this.onTap});
  final Player player;
  final ValueListenable<ActiveTracks> active;

  /// What the HDR pipeline decided: knows Dolby Vision, which mpv's params do not name.
  final ValueListenable<HdrPlan?> hdr;

  /// Of the file now open, '' when unknown.
  final String Function() name;
  final VoidCallback onTap;

  @override
  State<PlayingQuality> createState() => _PlayingQualityState();
}

class _PlayingQualityState extends State<PlayingQuality> {
  /// Media3 repeats the same params twice a second.
  late final Stream<VideoParams> _params = widget.player.stream.videoParams.distinct();
  late final Listenable _changes = Listenable.merge([widget.active, widget.hdr]);

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final player = widget.player;
    return StreamBuilder<VideoParams>(
      stream: _params,
      initialData: player.state.videoParams,
      builder: (context, snap) {
        final v = snap.data ?? player.state.videoParams;
        return ListenableBuilder(
          listenable: _changes,
          builder: (context, _) {
            final tracks = player.state.tracks, playing = widget.active.value, file = widget.name();
            final sound = playing.audioOf(tracks);
            final codec = codecLabel(playing.videoOf(tracks)?.codec);
            final badges = [
              ?pictureBadge(
                w: v.w,
                h: v.h,
                primaries: v.primaries,
                gamma: v.gamma,
                dolbyVision: widget.hdr.value?.isDolbyVision ?? false,
                name: file,
              ),
              // a phone held upright has room for the picture only
              if (width >= 700 && codec.isNotEmpty) QualityBadge(codec),
              if (width >= 500) ?soundBadge(sound, name: file, main: _isMain(sound, tracks)),
            ];
            if (badges.isEmpty) return const SizedBox.shrink();
            return InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: widget.onTap,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: QualityChips(badges, size: width >= 1600 ? 15 : width >= 700 ? 14 : 12),
              ),
            );
          },
        );
      },
    );
  }

  static bool _isMain(AudioTrack? t, Tracks tracks) =>
      t != null && (t.isDefault == true || tracks.audio.where((x) => x.id != 'auto' && x.id != 'no').firstOrNull?.id == t.id);
}
