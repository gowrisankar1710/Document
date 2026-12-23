/// The illustrated background of the main screens, and small motion helpers
/// that keep running (floating, breathing) rather than playing once.
library;

import 'dart:io' show Platform;
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'kit.dart';

/// Whether decorative movement that loops forever may run. It is off under
/// `flutter test`, where it would keep the frame clock busy and stop
/// `pumpAndSettle` from ever settling.
final bool ambientMotion = !Platform.environment.containsKey('FLUTTER_TEST');

/// True when nothing should move by itself: in tests, or when the person
/// asked their device for less motion.
bool calm(BuildContext context) => !ambientMotion || motion(context, 1) == Duration.zero;

/// Soft background behind the main screens: a tinted gradient, glows, and a
/// field of drawings of pages, sheets, slides and charts that drift slowly.
class AppBackground extends StatelessWidget {
  const AppBackground({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final bg = Theme.of(context).scaffoldBackgroundColor;
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: dark ? [const Color(0xFF0C2530), bg, const Color(0xFF0A1A20)] : [const Color(0xFFE6F6FA), bg, const Color(0xFFF3F8FF)],
          stops: const [0, 0.5, 1],
        ),
      ),
      child: Stack(children: [
        const Positioned.fill(child: Scenery()),
        Positioned.fill(child: child),
      ]),
    );
  }
}

/// The drifting drawings on their own, for any area. [onColor] draws them in
/// white, for coloured panels such as the one beside the sign-in form.
class Scenery extends StatefulWidget {
  const Scenery({super.key, this.onColor = false, this.cell});
  final bool onColor;

  /// Space given to each drawing; by default it depends on the screen width.
  final double? cell;

  @override
  State<Scenery> createState() => _SceneryState();
}

class _SceneryState extends State<Scenery> with SingleTickerProviderStateMixin {
  late final _clock = AnimationController(vsync: this, duration: const Duration(seconds: 36));
  final _cache = _SceneCache();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (calm(context)) {
      _clock.stop();
    } else if (!_clock.isAnimating) {
      _clock.repeat();
    }
  }

  @override
  void dispose() {
    _clock.dispose();
    _cache.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tone = widget.onColor ? _Tone.onColor : (Theme.of(context).brightness == Brightness.dark ? _Tone.dark : _Tone.light);
    return IgnorePointer(
      child: ExcludeSemantics(
        child: RepaintBoundary(
          child: CustomPaint(
            size: Size.infinite,
            isComplex: true,
            willChange: _clock.isAnimating,
            painter: _ScenePainter(_clock, _cache, tone, widget.cell),
          ),
        ),
      ),
    );
  }
}

enum _Tone { light, dark, onColor }

enum _Art { page, sheet, slide, chart, donut, folder, formula, type }

enum _Deco { plus, ring, dot, spark }

/// One drawing in the field, placed once per size.
class _Piece {
  _Piece(this.art, this.color, this.at, this.scale, this.turn, this.phase, this.speed, this.reach);
  final _Art art;
  final int color;
  final Offset at;
  final double scale, turn, phase, reach;
  final int speed;
}

class _Spot {
  _Spot(this.deco, this.at, this.size, this.phase);
  final _Deco deco;
  final Offset at;
  final double size, phase;
}

/// Pictures of each drawing, recorded once and replayed every frame, and the
/// layout for the last size painted.
class _SceneCache {
  final _pictures = <(_Art, int, _Tone), ui.Picture>{};
  Size? _size;
  double? _cell;
  var pieces = <_Piece>[];
  var spots = <_Spot>[];

  ui.Picture picture(_Art art, int color, _Tone tone) => _pictures.putIfAbsent((art, color, tone), () {
        final rec = ui.PictureRecorder();
        _drawArt(Canvas(rec), art, _palette(tone)[color], tone);
        return rec.endRecording();
      });

  void layout(Size size, double cell) {
    if (size == _size && cell == _cell) return;
    _size = size;
    _cell = cell;
    pieces = [];
    spots = [];
    final cols = (size.width / cell).ceil() + 1, rows = (size.height / (cell * 0.86)).ceil() + 1;
    for (var r = 0; r < rows; r++) {
      for (var c = 0; c < cols; c++) {
        final rnd = math.Random(r * 7919 + c * 104729 + 17);
        // Rows are offset by half a cell, so the drawings do not line up.
        final x = (c + (r.isOdd ? 0.5 : 0) - 0.25 + rnd.nextDouble() * 0.5) * cell;
        final y = (r - 0.2 + rnd.nextDouble() * 0.4) * cell * 0.86;
        final art = _Art.values[(r * 3 + c * 5 + rnd.nextInt(3)) % _Art.values.length];
        final color = switch (art) {
          _Art.page => 0,
          _Art.sheet => 1,
          _Art.slide => 2,
          _ => rnd.nextInt(4),
        };
        pieces.add(_Piece(art, color, Offset(x, y), (0.62 + rnd.nextDouble() * 0.42) * cell / 230, (rnd.nextDouble() - 0.5) * 0.5,
            rnd.nextDouble(), 1 + rnd.nextInt(2), 6 + rnd.nextDouble() * 10));
        // A small mark in the gap beside each drawing.
        spots.add(_Spot(_Deco.values[rnd.nextInt(_Deco.values.length)], Offset(x + cell * (0.38 + rnd.nextDouble() * 0.2), y + cell * (0.3 + rnd.nextDouble() * 0.25)),
            4 + rnd.nextDouble() * 5, rnd.nextDouble()));
      }
    }
  }

  void dispose() {
    for (final p in _pictures.values) {
      p.dispose();
    }
    _pictures.clear();
  }
}

List<Color> _palette(_Tone tone) => tone == _Tone.onColor
    ? const [Colors.white, Colors.white, Colors.white, Colors.white]
    : const [Brand.blue, Color(0xFF0E9F6E), Brand.orange, Brand.teal];

class _ScenePainter extends CustomPainter {
  _ScenePainter(this.clock, this.cache, this.tone, this.cell) : super(repaint: clock);
  final Animation<double> clock;
  final _SceneCache cache;
  final _Tone tone;
  final double? cell;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final t = clock.value, tau = math.pi * 2;
    final dark = tone == _Tone.dark, onColor = tone == _Tone.onColor;
    canvas.clipRect(Offset.zero & size);

    // Glows that wander a little.
    void glow(Offset c, double r, Color color) => canvas.drawCircle(
        c, r, Paint()..shader = ui.Gradient.radial(c, r, [color, color.withValues(alpha: 0)]));
    if (!onColor) {
      glow(Offset(size.width - 60 + math.sin(t * tau) * 40, 60 + math.cos(t * tau) * 30), 520, Brand.aqua.withValues(alpha: 0.16));
      glow(Offset(40 + math.cos(t * tau) * 50, 380 + math.sin(t * tau) * 40), 480, Brand.teal.withValues(alpha: dark ? 0.14 : 0.07));
      glow(Offset(size.width * 0.6 + math.sin(t * tau * 2) * 30, size.height + 40), 460, Brand.blue.withValues(alpha: dark ? 0.08 : 0.05));
    }

    cache.layout(size, cell ?? (size.width < 600 ? 170 : 230));
    for (final p in cache.pieces) {
      final wave = tau * (t * p.speed + p.phase);
      canvas
        ..save()
        ..translate(p.at.dx + math.cos(wave) * p.reach * 0.4, p.at.dy + math.sin(wave) * p.reach)
        ..rotate(p.turn + math.sin(wave) * 0.035)
        ..scale(p.scale)
        ..translate(-60, -48)
        ..drawPicture(cache.picture(p.art, p.color, tone))
        ..restore();
    }
    final mark = (onColor ? Colors.white : Brand.teal).withValues(alpha: onColor ? 0.22 : (dark ? 0.22 : 0.18));
    for (final s in cache.spots) {
      final wave = tau * (t + s.phase);
      // Marks twinkle: they grow and fade together.
      final k = 0.75 + 0.25 * math.sin(wave * 2);
      final at = s.at + Offset(0, math.sin(wave) * 5);
      _drawDeco(canvas, s.deco, at, s.size * k, mark.withValues(alpha: mark.a * (0.6 + 0.4 * k)));
    }
  }

  @override
  bool shouldRepaint(_ScenePainter old) => old.tone != tone || old.cell != cell || old.cache != cache;
}

void _drawDeco(Canvas canvas, _Deco deco, Offset c, double r, Color color) {
  final line = Paint()
    ..color = color
    ..strokeWidth = 1.6
    ..strokeCap = StrokeCap.round
    ..style = PaintingStyle.stroke;
  switch (deco) {
    case _Deco.plus:
      canvas
        ..drawLine(c - Offset(r, 0), c + Offset(r, 0), line)
        ..drawLine(c - Offset(0, r), c + Offset(0, r), line);
    case _Deco.ring:
      canvas.drawCircle(c, r * 0.8, line);
    case _Deco.dot:
      canvas.drawCircle(c, r * 0.45, Paint()..color = color);
    case _Deco.spark:
      final path = Path()
        ..moveTo(c.dx, c.dy - r * 1.2)
        ..quadraticBezierTo(c.dx, c.dy, c.dx + r * 1.2, c.dy)
        ..quadraticBezierTo(c.dx, c.dy, c.dx, c.dy + r * 1.2)
        ..quadraticBezierTo(c.dx, c.dy, c.dx - r * 1.2, c.dy)
        ..quadraticBezierTo(c.dx, c.dy, c.dx, c.dy - r * 1.2);
      canvas.drawPath(path, Paint()..color = color);
  }
}

/// Draws one drawing in a 120 × 96 box.
void _drawArt(Canvas canvas, _Art art, Color color, _Tone tone) {
  // Backgrounds stay faint, so text over them is always easy to read.
  final k = switch (tone) { _Tone.light => 0.62, _Tone.dark => 0.55, _Tone.onColor => 0.42 };
  Paint fill(double a) => Paint()..color = color.withValues(alpha: a * k);
  final line = Paint()
    ..color = color.withValues(alpha: 0.42 * k)
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.5
    ..strokeJoin = StrokeJoin.round
    ..strokeCap = StrokeCap.round;
  final paper = Paint()
    ..color = Colors.white.withValues(alpha: switch (tone) { _Tone.light => 0.7, _Tone.dark => 0.04, _Tone.onColor => 0.05 });
  RRect round(Rect r, [double radius = 8]) => RRect.fromRectAndRadius(r, Radius.circular(radius));
  void card(Rect r, [double radius = 8]) {
    canvas
      ..drawRRect(round(r, radius), paper)
      ..drawRRect(round(r, radius), line);
  }

  void bar(double x, double y, double w, double h, double a) => canvas.drawRRect(round(Rect.fromLTWH(x, y, w, h), h / 2), fill(a));
  void text(String s, Offset at, double size, double a, {FontWeight weight = FontWeight.w700}) {
    final tp = TextPainter(
      text: TextSpan(text: s, style: TextStyle(fontFamily: Brand.font, fontSize: size, fontWeight: weight, color: color.withValues(alpha: a * k))),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, at);
    tp.dispose();
  }

  switch (art) {
    case _Art.page:
      card(const Rect.fromLTWH(34, 0, 68, 88));
      const page = Rect.fromLTWH(18, 8, 68, 88);
      card(page);
      bar(page.left + 10, page.top + 12, 34, 7, 0.5);
      for (var i = 0; i < 6; i++) {
        bar(page.left + 10, page.top + 28 + i * 9, i % 3 == 2 ? 28 : 48, 3.5, 0.24);
      }
      canvas.drawRRect(round(Rect.fromLTWH(page.left + 10, page.bottom - 18, 22, 10), 3), fill(0.18));
    case _Art.sheet:
      const grid = Rect.fromLTWH(4, 8, 100, 80);
      card(grid);
      final thin = Paint()
        ..color = color.withValues(alpha: 0.2 * k)
        ..strokeWidth = 1;
      for (var i = 1; i < 4; i++) {
        final x = grid.left + grid.width * i / 4;
        canvas.drawLine(Offset(x, grid.top), Offset(x, grid.bottom), thin);
      }
      for (var i = 1; i < 6; i++) {
        final y = grid.top + grid.height * i / 6;
        canvas.drawLine(Offset(grid.left, y), Offset(grid.right, y), thin);
      }
      canvas.drawRRect(RRect.fromRectAndCorners(Rect.fromLTWH(grid.left, grid.top, grid.width, grid.height / 6), topLeft: const Radius.circular(8), topRight: const Radius.circular(8)), fill(0.16));
      const heights = [0.3, 0.5, 0.42, 0.68, 0.86];
      for (final (i, f) in heights.indexed) {
        final h = 62 * f;
        canvas.drawRRect(
            RRect.fromRectAndCorners(Rect.fromLTWH(52 + i * 12.0, 94 - h, 9, h), topLeft: const Radius.circular(3), topRight: const Radius.circular(3)),
            fill(0.22 + i * 0.09));
      }
    case _Art.slide:
      card(const Rect.fromLTWH(38, 0, 78, 48), 6);
      card(const Rect.fromLTWH(24, 16, 78, 48), 6);
      const slide = Rect.fromLTWH(6, 36, 84, 56);
      card(slide, 6);
      bar(slide.left + 9, slide.top + 9, 40, 6, 0.5);
      final c = Offset(slide.left + 24, slide.top + 36);
      canvas
        ..drawCircle(c, 13, fill(0.18))
        ..drawArc(Rect.fromCircle(center: c, radius: 13), -math.pi / 2, 2.2, true, fill(0.48));
      for (var i = 0; i < 3; i++) {
        bar(slide.left + 46, slide.top + 26 + i * 8, 28, 3.5, 0.26);
      }
    case _Art.chart:
      const box = Rect.fromLTWH(0, 12, 120, 74);
      card(box, 10);
      const pts = [Offset(12, 70), Offset(32, 58), Offset(50, 63), Offset(70, 42), Offset(88, 48), Offset(108, 26)];
      final curve = Path()..moveTo(pts.first.dx, pts.first.dy);
      for (final p in pts.skip(1)) {
        curve.lineTo(p.dx, p.dy);
      }
      final area = Path.from(curve)
        ..lineTo(pts.last.dx, 78)
        ..lineTo(pts.first.dx, 78)
        ..close();
      canvas
        ..drawPath(area, fill(0.12))
        ..drawPath(curve, line..strokeWidth = 2.2..color = color.withValues(alpha: 0.6 * k));
      for (final p in pts) {
        canvas.drawCircle(p, 2.6, fill(0.7));
      }
      bar(12, 20, 30, 5, 0.42);
    case _Art.donut:
      const c = Offset(60, 48);
      final ring = Rect.fromCircle(center: c, radius: 32);
      final arc = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 13
        ..strokeCap = StrokeCap.butt;
      canvas.drawCircle(c, 32, Paint()..color = paper.color..style = PaintingStyle.stroke..strokeWidth = 13);
      var start = -math.pi / 2;
      for (final (share, a) in const [(0.45, 0.55), (0.3, 0.32), (0.25, 0.18)]) {
        canvas.drawArc(ring, start, share * math.pi * 2 - 0.06, false, arc..color = color.withValues(alpha: a * k));
        start += share * math.pi * 2;
      }
    case _Art.folder:
      final shape = Path()
        ..moveTo(10, 30)
        ..lineTo(10, 22)
        ..quadraticBezierTo(10, 16, 16, 16)
        ..lineTo(42, 16)
        ..lineTo(50, 26)
        ..lineTo(104, 26)
        ..quadraticBezierTo(110, 26, 110, 32)
        ..lineTo(110, 82)
        ..quadraticBezierTo(110, 88, 104, 88)
        ..lineTo(16, 88)
        ..quadraticBezierTo(10, 88, 10, 82)
        ..close();
      card(const Rect.fromLTWH(30, 6, 56, 50), 5);
      bar(38, 16, 26, 4, 0.3);
      bar(38, 25, 36, 3, 0.2);
      canvas
        ..drawPath(shape, paper)
        ..drawPath(shape, fill(0.12))
        ..drawPath(shape, line);
    case _Art.formula:
      card(const Rect.fromLTWH(0, 28, 120, 40), 20);
      canvas.drawCircle(const Offset(22, 48), 13, fill(0.2));
      text('fx', const Offset(14, 39), 14, 0.75, weight: FontWeight.w800);
      text('=SUM(B2:B9)', const Offset(42, 41), 11.5, 0.55, weight: FontWeight.w600);
    case _Art.type:
      card(const Rect.fromLTWH(24, 12, 72, 72), 16);
      text('Aa', const Offset(36, 26), 32, 0.62, weight: FontWeight.w800);
      bar(36, 70, 48, 3, 0.25);
  }
}

// ---------------------------------------------------------- looping motion

/// Moves its child gently up and down for as long as it is shown.
class Floating extends StatefulWidget {
  const Floating({super.key, required this.child, this.distance = 4, this.period = const Duration(milliseconds: 3200), this.breathe = 0});
  final Widget child;
  final double distance;
  final Duration period;

  /// How much it grows at the top of each movement, such as 0.04.
  final double breathe;

  @override
  State<Floating> createState() => _FloatingState();
}

class _FloatingState extends State<Floating> with SingleTickerProviderStateMixin {
  late final _clock = AnimationController(vsync: this, duration: widget.period);
  late final _wave = CurvedAnimation(parent: _clock, curve: Curves.easeInOutSine);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (calm(context)) {
      _clock.stop();
    } else if (!_clock.isAnimating) {
      _clock.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _wave.dispose();
    _clock.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: _wave,
        child: widget.child,
        builder: (context, child) {
          final v = _wave.value;
          return Transform.translate(
            offset: Offset(0, (0.5 - v) * 2 * widget.distance),
            child: widget.breathe == 0 ? child : Transform.scale(scale: 1 + widget.breathe * v, child: child),
          );
        },
      );
}
