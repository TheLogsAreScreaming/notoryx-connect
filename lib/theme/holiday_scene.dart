import 'package:flutter/material.dart';

/// The picture the Holiday theme draws: Santa, an elf, a snowman, a reindeer
/// and a gingerbread man around the tree, with snow in the air.
///
/// Decoration only: it takes no taps, screen readers skip it, and nothing
/// moves, so it costs no battery and reduced motion has nothing to turn off.
class HolidayScene extends StatelessWidget {
  const HolidayScene({
    super.key,
    this.bottomInset = 0,
    this.flakes = 46,
    this.maxWidth = 760,
    this.opacity = behindText,
    this.characters = true,
    this.trim = true,
  });

  /// Space kept free under the characters, for a bottom bar.
  final double bottomInset;

  /// How many snowflakes to scatter.
  final int flakes;

  /// The picture stops growing here, so it stays a footer on wide windows.
  final double maxWidth;

  /// How strongly the characters show.
  final double opacity;

  /// Whether to draw the characters, or only the snow and trim.
  final bool characters;

  /// Whether to draw the candy-cane stripe and lights along the top.
  final bool trim;

  static const candyRed = Color(0xFFD0142F);

  /// The deeper red behind content. Dark enough that the SOS button stays
  /// readable where the backdrop's glow falls behind it.
  static const glowRed = Color(0xFFA3142A);

  /// Faint enough that a theme's text stays readable even where it crosses
  /// the white of the snowman or Santa's beard.
  static const behindText = 0.2;

  static const asset = 'assets/images/holiday_scene.webp';

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: ExcludeSemantics(
      child: RepaintBoundary(
        child: CustomPaint(
          painter: SnowPainter(flakes, redTop: trim),
          foregroundPainter: trim
              ? GarlandPainter(MediaQuery.viewPaddingOf(context).top)
              : null,
          child: !characters
              ? const SizedBox.expand()
              : Align(
                  alignment: Alignment.bottomCenter,
                  child: Padding(
                    padding: EdgeInsets.only(bottom: bottomInset),
                    child: ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: maxWidth),
                      child: AspectRatio(
                        aspectRatio: 1200 / 420,
                        child: Image(
                          image: const AssetImage(asset),
                          fit: BoxFit.contain,
                          filterQuality: FilterQuality.medium,
                          opacity: AlwaysStoppedAnimation(opacity),
                        ),
                      ),
                    ),
                  ),
                ),
        ),
      ),
    ),
  );
}

/// The characters at full brightness in a card of their own, for a spot in a
/// page where no text crosses them.
class HolidayBanner extends StatelessWidget {
  const HolidayBanner({super.key, this.margin = const EdgeInsets.all(16)});

  final EdgeInsetsGeometry margin;

  @override
  Widget build(BuildContext context) => Padding(
    padding: margin,
    child: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(16),
          child: const CustomPaint(
            foregroundPainter: CandyFramePainter(),
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Color(0xFF052616), Color(0xFF14593A)],
                ),
              ),
              child: AspectRatio(
                // The picture's own shape, plus a little sky above it.
                aspectRatio: 1200 / 450,
                child: Padding(
                  padding: EdgeInsets.fromLTRB(4, 8, 4, 4),
                  child: HolidayScene(opacity: 1, flakes: 30, trim: false),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

/// Red and white slanted stripes filling [area], clipped to it.
void _candyStripes(Canvas canvas, Rect area, double width) {
  canvas
    ..save()
    ..clipRect(area)
    ..drawRect(area, Paint()..color = Colors.white);
  final red = Paint()..color = HolidayScene.candyRed;
  final h = area.height;
  for (var x = area.left - h; x < area.right; x += width * 2) {
    canvas.drawPath(
      Path()
        ..moveTo(x, area.bottom)
        ..lineTo(x + h, area.top)
        ..lineTo(x + h + width, area.top)
        ..lineTo(x + width, area.bottom)
        ..close(),
      red,
    );
  }
  canvas.restore();
}

/// A candy-cane stripe with a string of red, white and green lights, hung
/// just under the status bar at [top].
class GarlandPainter extends CustomPainter {
  const GarlandPainter(this.top);

  final double top;

  static const _bulbs = [
    HolidayScene.candyRed,
    Colors.white,
    Color(0xFF2FBF62),
  ];

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    _candyStripes(canvas, Rect.fromLTWH(0, top, size.width, 5), 8);
    final wire = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2
      ..color = const Color(0xFF0E5A33);
    final swags = (size.width / 130).ceil().clamp(1, 40);
    final w = size.width / swags;
    var bulb = 0;
    for (var s = 0; s < swags; s++) {
      final x0 = s * w, y0 = top + 5;
      canvas.drawPath(
        Path()
          ..moveTo(x0, y0)
          ..quadraticBezierTo(x0 + w / 2, y0 + 5, x0 + w, y0),
        wire,
      );
      for (var i = 0; i < 5; i++) {
        final t = (i + 0.5) / 5;
        final centre = Offset(x0 + w * t, y0 + 10 * t * (1 - t) + 1);
        final colour = _bulbs[bulb++ % _bulbs.length];
        canvas
          ..drawCircle(
            centre,
            3.8,
            Paint()..color = colour.withValues(alpha: 0.28),
          )
          ..drawCircle(centre, 2.2, Paint()..color = colour);
      }
    }
  }

  @override
  bool shouldRepaint(GarlandPainter old) => old.top != top;
}

/// A candy-cane frame, 8 wide, around the edge.
class CandyFramePainter extends CustomPainter {
  const CandyFramePainter();

  @override
  void paint(Canvas canvas, Size size) {
    final all = Offset.zero & size;
    canvas
      ..save()
      ..clipPath(
        Path()
          ..fillType = PathFillType.evenOdd
          ..addRRect(RRect.fromRectAndRadius(all, const Radius.circular(16)))
          ..addRRect(
            RRect.fromRectAndRadius(all.deflate(8), const Radius.circular(9)),
          ),
      );
    _candyStripes(canvas, all, 12);
    canvas.restore();
  }

  @override
  bool shouldRepaint(CandyFramePainter old) => false;
}

/// A fixed scatter of snowflakes; the same picture every time.
class SnowPainter extends CustomPainter {
  const SnowPainter(this.flakes, {this.redTop = false});

  final int flakes;

  /// Whether to wash the top of the page, behind its title, in red.
  final bool redTop;

  @override
  void paint(Canvas canvas, Size size) {
    if (redTop) {
      final band = Rect.fromLTWH(0, 0, size.width, size.height * 0.3);
      canvas.drawRect(
        band,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              HolidayScene.glowRed,
              HolidayScene.glowRed.withValues(alpha: 0),
            ],
          ).createShader(band),
      );
    }
    final paint = Paint();
    // Steps of irrational fractions spread the flakes evenly with no
    // visible grid, and need no random numbers.
    for (var i = 1; i <= flakes; i++) {
      final x = (i * 0.754877666) % 1, y = (i * 0.569840291) % 1;
      paint.color = Colors.white.withValues(alpha: 0.16 + (i % 5) * 0.08);
      canvas.drawCircle(
        Offset(x * size.width, y * size.height),
        1.0 + (i % 4) * 0.7,
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(SnowPainter old) =>
      old.flakes != flakes || old.redTop != redTop;
}
