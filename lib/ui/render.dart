/// Canvas rendering shared by the editors, thumbnails, presentation mode and
/// PDF export, so what is exported is what was on screen.
library;

import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

import '../core/formula.dart';
import '../core/models.dart';
import '../core/pdf.dart';
import '../core/rich_text.dart';
import '../core/store.dart';
import 'kit.dart';

const fontChoices = ['Default', 'Arial', 'Georgia', 'Times New Roman', 'Courier New'];

TextStyle withFont(TextStyle s, String? font) {
  if (font == null || font == 'Default') return s;
  final fallback = font == 'Courier New' ? 'monospace' : font == 'Arial' ? 'sans-serif' : 'serif';
  return s.copyWith(fontFamily: font, fontFamilyFallback: [fallback]);
}

/// Sizes are stored in printed points; [pt] converts them to the target.
TextStyle attrStyle(TextAttrs a, TextStyle base, {double pt = 1.4}) {
  final lines = [
    if (a.underline || a.link != null) TextDecoration.underline,
    if (a.strike) TextDecoration.lineThrough,
  ];
  final size = (a.size == null ? base.fontSize ?? 16 : a.size! * pt) * (a.script == 0 ? 1 : 0.68);
  return withFont(base, a.font).copyWith(
    fontWeight: a.bold ? FontWeight.w700 : null,
    fontStyle: a.italic ? FontStyle.italic : null,
    decoration: lines.isEmpty ? null : TextDecoration.combine(lines),
    color: a.color != null ? Color(a.color!) : (a.link != null ? Brand.blue : null),
    backgroundColor: a.highlight == null ? null : Color(a.highlight!),
    fontSize: size,
    fontFeatures: a.script == 0
        ? null
        : [a.script > 0 ? const ui.FontFeature.superscripts() : const ui.FontFeature.subscripts()],
  );
}

TextStyle blockStyle(BlockType t, Color ink, double lineSpacing, String font) {
  final base = withFont(TextStyle(fontSize: 16, height: lineSpacing, color: ink), font);
  return switch (t) {
    BlockType.title => base.copyWith(fontSize: 32, height: 1.2, fontWeight: FontWeight.w700),
    BlockType.h1 => base.copyWith(fontSize: 25, height: 1.25, fontWeight: FontWeight.w700),
    BlockType.h2 => base.copyWith(fontSize: 20, height: 1.3, fontWeight: FontWeight.w700),
    BlockType.h3 => base.copyWith(fontSize: 17.5, height: 1.3, fontWeight: FontWeight.w600),
    BlockType.quote => base.copyWith(fontStyle: FontStyle.italic),
    BlockType.code => withFont(base, 'Courier New').copyWith(fontSize: 14),
    _ => base,
  };
}

TextAlign alignOf(String a) => switch (a) {
      'center' => TextAlign.center,
      'right' => TextAlign.right,
      'justify' => TextAlign.justify,
      _ => TextAlign.left,
    };

double spaceBefore(BlockType t) => switch (t) {
      BlockType.h1 => 18,
      BlockType.h2 => 14,
      BlockType.h3 => 10,
      _ => 0,
    };

/// Decodes and keeps pictures for one open file.
class ImageCache2 extends ChangeNotifier {
  ImageCache2(this.store, this.fileId);
  final WorkspaceStore store;
  final String fileId;
  final Map<String, ui.Image> _images = {};
  final Set<String> _busy = {};
  bool _disposed = false;

  ui.Image? get(String? name) {
    if (name == null) return null;
    final hit = _images[name];
    if (hit == null) load(name);
    return hit;
  }

  Future<void> load(String name) async {
    if (_images.containsKey(name) || !_busy.add(name)) return;
    final bytes = store.asset(fileId, name);
    if (bytes == null) return;
    try {
      final image = await decodeImageFromList(bytes);
      if (_disposed) return;
      _images[name] = image;
      notifyListeners();
    } catch (_) {
      // Unreadable picture: the placeholder stays.
    }
  }

  Future<void> loadAll(Iterable<String?> names) async {
    for (final n in names.whereType<String>().toSet()) {
      if (_images.containsKey(n)) continue;
      _busy.remove(n);
      await load(n);
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

void _drawImage(Canvas canvas, ui.Image? image, Rect rect, {double opacity = 1}) {
  if (image == null) {
    canvas.drawRect(rect, Paint()..color = const Color(0x1A5A6684));
    return;
  }
  canvas.drawImageRect(
      image,
      Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
      rect,
      Paint()
        ..filterQuality = FilterQuality.medium
        ..color = Color.fromRGBO(255, 255, 255, opacity));
}

TextPainter _label(String s, TextStyle style, {double maxWidth = double.infinity, TextAlign align = TextAlign.left, int? maxLines}) =>
    TextPainter(
        text: TextSpan(text: s, style: style),
        textAlign: align,
        textDirection: TextDirection.ltr,
        maxLines: maxLines,
        ellipsis: maxLines == null ? null : '\u2026')
      ..layout(maxWidth: math.max(0, maxWidth));

// -------------------------------------------------------------------- charts

const chartColors = [0xFF2F6BFF, 0xFF12C784, 0xFFFF8A2B, 0xFF7A5AF8, 0xFFE5484D, 0xFF16A3C7, 0xFFF5B700, 0xFFD6409F];

double _niceStep(double range) {
  if (range <= 0) return 1;
  final raw = range / 4;
  final p = math.pow(10, (math.log(raw) / math.ln10).floor()).toDouble();
  for (final m in const <double>[1, 2, 2.5, 5, 10]) {
    if (m * p >= raw) return m * p;
  }
  return 10 * p;
}

String _short(double v) {
  final a = v.abs();
  if (a >= 1e9) return '${formatGeneral((v / 1e8).roundToDouble() / 10)}B';
  if (a >= 1e6) return '${formatGeneral((v / 1e5).roundToDouble() / 10)}M';
  if (a >= 1e4) return '${formatGeneral((v / 1e2).roundToDouble() / 10)}K';
  return formatGeneral(double.parse(v.toStringAsPrecision(6)));
}

void paintChart(Canvas canvas, Rect rect, ChartData d, {Color ink = Brand.navy, double fontSize = 11}) {
  final muted = ink.withValues(alpha: 0.7);
  final style = TextStyle(fontSize: fontSize, color: muted);
  var area = rect.deflate(10);
  if (d.title.isNotEmpty) {
    final t = _label(d.title, TextStyle(fontSize: fontSize * 1.3, color: ink, fontWeight: FontWeight.w600),
        maxWidth: area.width, maxLines: 1);
    t.paint(canvas, area.topLeft);
    area = Rect.fromLTRB(area.left, area.top + t.height + 8, area.right, area.bottom);
  }
  if (d.labels.isEmpty || d.series.isEmpty) {
    final t = _label('No data to show', style);
    t.paint(canvas, area.center - Offset(t.width / 2, t.height / 2));
    return;
  }
  final round = d.type == ChartType.pie || d.type == ChartType.donut;
  final names = round ? d.labels : [for (final s in d.series) s.name];
  Color color(int i) => Color(chartColors[i % chartColors.length]);

  if (round || names.length > 1) {
    // Legend wraps along the bottom.
    final items = [for (final n in names.take(12)) _label(n, style, maxWidth: area.width * 0.4, maxLines: 1)];
    final rowH = fontSize * 1.7;
    var x = 0.0;
    var row = 0;
    final spots = <Offset>[];
    for (final t in items) {
      final w = t.width + fontSize * 2.4;
      if (x > 0 && x + w > area.width) {
        x = 0;
        row++;
      }
      spots.add(Offset(x, row * rowH));
      x += w;
    }
    final top = area.bottom - (row + 1) * rowH;
    for (var i = 0; i < items.length; i++) {
      final o = Offset(area.left, top) + spots[i];
      canvas.drawRRect(
          RRect.fromRectAndRadius(Rect.fromLTWH(o.dx, o.dy + fontSize * 0.35, fontSize * 0.8, fontSize * 0.8), const Radius.circular(2)),
          Paint()..color = color(i));
      items[i].paint(canvas, o + Offset(fontSize * 1.2, 0));
    }
    area = Rect.fromLTRB(area.left, area.top, area.right, top - 6);
  }
  if (area.height < 20 || area.width < 20) return;

  if (round) {
    final v = [for (final x in d.series.first.values) math.max(0.0, x)];
    final total = v.fold(0.0, (a, b) => a + b);
    if (total <= 0) return;
    final radius = math.min(area.width, area.height) / 2;
    final hole = d.type == ChartType.donut;
    var start = -math.pi / 2;
    for (var i = 0; i < v.length; i++) {
      final sweep = v[i] / total * math.pi * 2;
      if (hole) {
        canvas.drawArc(Rect.fromCircle(center: area.center, radius: radius * 0.78), start, sweep, false,
            Paint()
              ..color = color(i)
              ..style = PaintingStyle.stroke
              ..strokeWidth = radius * 0.42);
      } else {
        canvas.drawArc(Rect.fromCircle(center: area.center, radius: radius), start, sweep, true, Paint()..color = color(i));
      }
      final share = v[i] / total;
      if (share >= 0.06) {
        final mid = start + sweep / 2;
        final t = _label('${(share * 100).round()}%', TextStyle(fontSize: fontSize, color: Colors.white, fontWeight: FontWeight.w600));
        t.paint(canvas,
            area.center + Offset(math.cos(mid), math.sin(mid)) * radius * (hole ? 0.78 : 0.66) - Offset(t.width / 2, t.height / 2));
      }
      start += sweep;
    }
    return;
  }

  final all = d.series.expand((s) => s.values);
  final hi = all.fold(0.0, math.max);
  final lo = all.fold(0.0, math.min);
  final step = _niceStep(hi - lo);
  final top = hi == 0 && lo == 0 ? step : (hi / step).ceil() * step;
  final bottom = (lo / step).floor() * step;
  final ticks = [for (var t = bottom; t <= top + step / 2; t += step) t];
  final grid = Paint()
    ..color = ink.withValues(alpha: 0.12)
    ..strokeWidth = 1;
  final horizontal = d.type == ChartType.bar;
  final n = d.labels.length;

  if (horizontal) {
    final labels = [for (final l in d.labels) _label(l, style, maxWidth: area.width * 0.3, maxLines: 1)];
    final left = area.left + labels.fold(0.0, (m, t) => math.max(m, t.width)) + 8;
    final plot = Rect.fromLTRB(left, area.top, area.right - 8, area.bottom - fontSize * 1.8);
    double px(double v) => plot.left + (v - bottom) / (top - bottom) * plot.width;
    for (final t in ticks) {
      canvas.drawLine(Offset(px(t), plot.top), Offset(px(t), plot.bottom), grid);
      final l = _label(_short(t), style);
      l.paint(canvas, Offset(px(t) - l.width / 2, plot.bottom + 4));
    }
    final slot = plot.height / n;
    final bar = slot * 0.72 / d.series.length;
    for (var i = 0; i < n; i++) {
      labels[i].paint(canvas, Offset(left - 8 - labels[i].width, plot.top + slot * (i + 0.5) - labels[i].height / 2));
      for (var s = 0; s < d.series.length; s++) {
        final v = i < d.series[s].values.length ? d.series[s].values[i] : 0.0;
        final y = plot.top + slot * i + slot * 0.14 + bar * s;
        canvas.drawRect(Rect.fromPoints(Offset(px(0), y), Offset(px(v), y + bar * 0.92)), Paint()..color = color(s));
      }
    }
    return;
  }

  final tickLabels = [for (final t in ticks) _label(_short(t), style)];
  final left = area.left + tickLabels.fold(0.0, (m, t) => math.max(m, t.width)) + 8;
  final plot = Rect.fromLTRB(left, area.top + 4, area.right, area.bottom - fontSize * 1.8);
  double py(double v) => plot.bottom - (v - bottom) / (top - bottom) * plot.height;
  for (var i = 0; i < ticks.length; i++) {
    canvas.drawLine(Offset(plot.left, py(ticks[i])), Offset(plot.right, py(ticks[i])), grid);
    tickLabels[i].paint(canvas, Offset(left - 8 - tickLabels[i].width, py(ticks[i]) - tickLabels[i].height / 2));
  }
  final slot = plot.width / n;
  final every = math.max(1, (n * fontSize * 4.5 / plot.width).ceil());
  for (var i = 0; i < n; i += every) {
    final l = _label(d.labels[i], style, maxWidth: slot * every - 4, maxLines: 1);
    l.paint(canvas, Offset(plot.left + slot * (i + 0.5) - l.width / 2, plot.bottom + 5));
  }
  if (d.type == ChartType.column) {
    final bar = slot * 0.72 / d.series.length;
    for (var s = 0; s < d.series.length; s++) {
      for (var i = 0; i < n && i < d.series[s].values.length; i++) {
        final x = plot.left + slot * i + slot * 0.14 + bar * s;
        canvas.drawRect(Rect.fromPoints(Offset(x, py(0)), Offset(x + bar * 0.92, py(d.series[s].values[i]))), Paint()..color = color(s));
      }
    }
    return;
  }
  for (var s = 0; s < d.series.length; s++) {
    final pts = [
      for (var i = 0; i < n && i < d.series[s].values.length; i++)
        Offset(plot.left + slot * (i + 0.5), py(d.series[s].values[i]))
    ];
    if (pts.isEmpty) continue;
    final path = Path()..moveTo(pts.first.dx, pts.first.dy);
    for (final p in pts.skip(1)) {
      path.lineTo(p.dx, p.dy);
    }
    if (d.type == ChartType.area) {
      final fill = Path.from(path)
        ..lineTo(pts.last.dx, py(0))
        ..lineTo(pts.first.dx, py(0))
        ..close();
      canvas.drawPath(fill, Paint()..color = color(s).withValues(alpha: 0.22));
    }
    canvas.drawPath(
        path,
        Paint()
          ..color = color(s)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.5
          ..strokeJoin = StrokeJoin.round);
    if (n <= 30) {
      for (final p in pts) {
        canvas.drawCircle(p, 3, Paint()..color = color(s));
      }
    }
  }
}

// ------------------------------------------------------------------- slides

Path shapePath(ShapeKind k, Rect r) {
  switch (k) {
    case ShapeKind.rectangle:
      return Path()..addRect(r);
    case ShapeKind.rounded:
      return Path()..addRRect(RRect.fromRectAndRadius(r, Radius.circular(math.min(r.width, r.height) * 0.1667)));
    case ShapeKind.ellipse:
      return Path()..addOval(r);
    case ShapeKind.triangle:
      return Path()..addPolygon([r.topCenter, r.bottomRight, r.bottomLeft], true);
    case ShapeKind.diamond:
      return Path()..addPolygon([r.topCenter, r.centerRight, r.bottomCenter, r.centerLeft], true);
    case ShapeKind.arrow:
      final head = math.min(r.height / 2, r.width);
      final q = r.height / 4;
      return Path()
        ..addPolygon([
          Offset(r.left, r.top + q),
          Offset(r.right - head, r.top + q),
          Offset(r.right - head, r.top),
          r.centerRight,
          Offset(r.right - head, r.bottom),
          Offset(r.right - head, r.bottom - q),
          Offset(r.left, r.bottom - q),
        ], true);
    case ShapeKind.star:
      return Path()
        ..addPolygon([
          for (var i = 0; i < 10; i++)
            r.center +
                Offset(math.cos(-math.pi / 2 + i * math.pi / 5) * r.width / 2 * (i.isEven ? 1 : 0.42),
                    math.sin(-math.pi / 2 + i * math.pi / 5) * r.height / 2 * (i.isEven ? 1 : 0.42))
        ], true);
    case ShapeKind.line:
      return Path()
        ..moveTo(r.left, r.center.dy)
        ..lineTo(r.right, r.center.dy);
  }
}

TextStyle slideTextStyle(SlideElement e) => TextStyle(
      fontSize: e.size,
      height: 1.2,
      color: Color(e.color),
      fontWeight: e.bold ? FontWeight.w700 : FontWeight.w400,
      fontStyle: e.italic ? FontStyle.italic : FontStyle.normal,
      decoration: e.underline ? TextDecoration.underline : TextDecoration.none,
    );

void _paintSlideText(Canvas canvas, SlideElement e, Rect r, {required bool placeholders}) {
  final hint = e.text.isEmpty;
  if (hint && (!placeholders || e.placeholder.isEmpty)) return;
  final base = slideTextStyle(e);
  final style = hint ? base.copyWith(color: Color(e.color).withValues(alpha: 0.4)) : base;
  final inner = Rect.fromLTRB(r.left + 6, r.top + 4, r.right - 6, r.bottom - 4);
  if (inner.width <= 0) return;
  final lines = (hint ? e.placeholder : e.text).split('\n');
  final gutter = e.bullets ? e.size * 1.1 : 0.0;
  final painters = [
    for (final l in lines)
      TextPainter(
          text: TextSpan(text: l.isEmpty ? ' ' : l, style: style),
          textAlign: alignOf(e.align),
          textDirection: TextDirection.ltr)
        ..layout(minWidth: math.max(0, inner.width - gutter), maxWidth: math.max(1, inner.width - gutter))
  ];
  final gap = e.bullets ? e.size * 0.35 : 0.0;
  final total = painters.fold(0.0, (h, p) => h + p.height) + gap * (painters.length - 1);
  var y = switch (e.vAlign) {
    'middle' => inner.center.dy - total / 2,
    'bottom' => inner.bottom - total,
    _ => inner.top,
  };
  for (var i = 0; i < painters.length; i++) {
    if (e.bullets && lines[i].isNotEmpty) {
      _label('\u2022', style).paint(canvas, Offset(inner.left + e.size * 0.2, y));
    }
    painters[i].paint(canvas, Offset(inner.left + gutter, y));
    y += painters[i].height + gap;
  }
}

/// Paints a slide at 960 x 540. [hideText] leaves out the text of the element
/// being edited, because a text field is shown in its place.
void paintSlide(Canvas canvas, Slide slide, DeckTheme theme, ImageCache2 images, {bool placeholders = false, String? hideText}) {
  const full = Rect.fromLTWH(0, 0, DeckContent.width, DeckContent.height);
  final a = Color(slide.background ?? theme.background);
  final b = Color(slide.background2 ?? (slide.background == null ? theme.background2 : slide.background!));
  canvas
    ..save()
    ..clipRect(full)
    ..drawRect(
        full,
        Paint()
          ..shader = LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [a, b]).createShader(full));
  for (final e in slide.elements) {
    final r = Rect.fromLTWH(e.x, e.y, e.w, e.h);
    canvas.save();
    if (e.rotation != 0) {
      canvas
        ..translate(r.center.dx, r.center.dy)
        ..rotate(e.rotation * math.pi / 180)
        ..translate(-r.center.dx, -r.center.dy);
    }
    switch (e.type) {
      case ElementType.image:
        _drawImage(canvas, images.get(e.asset), r, opacity: e.opacity);
      case ElementType.chart:
        if (e.chart != null) paintChart(canvas, r, e.chart!, ink: Color(theme.title), fontSize: 15);
      case ElementType.table:
        _paintSlideTable(canvas, e, r, Color(e.fill ?? theme.accent));
      case ElementType.text || ElementType.shape:
        final path = shapePath(e.type == ElementType.text ? ShapeKind.rectangle : e.shape, r);
        final line = e.type == ElementType.shape && e.shape == ShapeKind.line;
        if (!line && e.fill != null) {
          canvas.drawPath(path, Paint()..color = Color(e.fill!).withValues(alpha: e.opacity));
        }
        if (line || (e.stroke != null && e.strokeWidth > 0)) {
          canvas.drawPath(
              path,
              Paint()
                ..color = Color(e.stroke ?? e.fill ?? theme.accent)
                ..style = PaintingStyle.stroke
                ..strokeWidth = e.strokeWidth == 0 ? 3 : e.strokeWidth);
        }
        if (e.id != hideText) _paintSlideText(canvas, e, r, placeholders: placeholders);
    }
    canvas.restore();
  }
  canvas.restore();
}

void _paintSlideTable(Canvas canvas, SlideElement e, Rect r, Color accent) {
  final rows = e.rows ?? const [];
  if (rows.isEmpty || rows.first.isEmpty) return;
  final cw = r.width / rows.first.length;
  final rh = r.height / rows.length;
  for (var i = 0; i < rows.length; i++) {
    for (var c = 0; c < rows[i].length; c++) {
      final cell = Rect.fromLTWH(r.left + cw * c, r.top + rh * i, cw, rh);
      if (i == 0) {
        canvas.drawRect(cell, Paint()..color = accent);
      } else if (i.isEven) {
        canvas.drawRect(cell, Paint()..color = accent.withValues(alpha: 0.1));
      }
      final t = _label(
          rows[i][c],
          TextStyle(fontSize: e.size, color: i == 0 ? Colors.white : Color(e.color), fontWeight: i == 0 ? FontWeight.w600 : FontWeight.w400),
          maxWidth: cw - 14,
          maxLines: math.max(1, rh ~/ (e.size * 1.3)));
      t.paint(canvas, Offset(cell.left + 7, cell.center.dy - t.height / 2));
    }
  }
}

class SlideView extends StatelessWidget {
  const SlideView({super.key, required this.slide, required this.theme, required this.images, this.placeholders = false, this.hideText, this.tick = 0});
  final Slide slide;
  final DeckTheme theme;
  final ImageCache2 images;
  final bool placeholders;
  final String? hideText;

  /// Changes whenever the slide was edited in place.
  final int tick;
  @override
  Widget build(BuildContext context) => AspectRatio(
        aspectRatio: DeckContent.width / DeckContent.height,
        child: RepaintBoundary(child: CustomPaint(painter: _SlidePainter(this), size: Size.infinite)),
      );
}

class _SlidePainter extends CustomPainter {
  _SlidePainter(this.v) : super(repaint: v.images);
  final SlideView v;
  @override
  void paint(Canvas canvas, Size size) {
    canvas
      ..save()
      ..scale(size.width / DeckContent.width);
    paintSlide(canvas, v.slide, v.theme, v.images, placeholders: v.placeholders, hideText: v.hideText);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_SlidePainter old) =>
      old.v.slide != v.slide || old.v.tick != v.tick || old.v.theme != v.theme || old.v.hideText != v.hideText;
}

// ------------------------------------------------------------------- sheets

ChartData sheetChartData(SheetEngine engine, SheetTab tab, SheetChart c) {
  final g = c.range;
  final grid = [
    for (var r = g.top; r <= g.bottom; r++)
      if (!tab.hiddenRows.contains(r))
        [
          for (var col = g.left; col <= g.right; col++)
            r > g.top && col > g.left
                ? switch (engine.value(tab, r, col)) { final double v => '$v', _ => '0' }
                : engine.display(tab, r, col)
        ]
  ];
  return ChartData.fromGrid(c.type, c.title, grid);
}

CondRule? _condFor(SheetEngine engine, SheetTab tab, int r, int c, Object? value) {
  for (final rule in tab.condRules) {
    if (!rule.range.contains(r, c)) continue;
    final operand = parseLiteral(rule.value);
    final hit = switch (rule.op) {
      'empty' => value == null || value == '',
      'notEmpty' => value != null && value != '',
      'contains' => value != null && formatValue(value, tab.style(r, c)).toLowerCase().contains(rule.value.toLowerCase()),
      'eq' => value != null && value is! FormulaError && SheetEngine.compareValues(value, operand) == 0,
      'gt' => value is double && operand is double && value > operand,
      'lt' => value is double && operand is double && value < operand,
      _ => false,
    };
    if (hit) return rule;
  }
  return null;
}

/// Paints one cell. [spill] is extra width to the right that text may use.
void paintCell(Canvas canvas, Rect rect, SheetEngine engine, SheetTab tab, int r, int c, {required Color ink, double spill = 0, String? override}) {
  final cell = tab.cell(r, c);
  if (cell == null && override == null || rect.width <= 0 || rect.height <= 0) return;
  final style = cell?.style ?? CellStyle.plain;
  final value = engine.value(tab, r, c);
  final cond = tab.condRules.isEmpty ? null : _condFor(engine, tab, r, c, value);
  final fill = cond?.fill ?? style.fill;
  if (fill != null) canvas.drawRect(rect, Paint()..color = Color(fill));
  final text = override ?? formatValue(value, style);
  if (text.isNotEmpty) {
    // A light fill keeps dark text even in dark mode.
    final onFill = fill != null && Color(fill).computeLuminance() > 0.4 ? Brand.navy : ink;
    final color = value is FormulaError ? Brand.danger : Color(cond?.color ?? style.color ?? onFill.toARGB32());
    final ts = TextStyle(
      fontSize: (style.size ?? 11) * 1.25,
      color: color,
      fontWeight: style.bold ? FontWeight.w700 : FontWeight.w400,
      fontStyle: style.italic ? FontStyle.italic : FontStyle.normal,
      decoration: TextDecoration.combine([if (style.underline) TextDecoration.underline, if (style.strike) TextDecoration.lineThrough]),
    );
    final align = override != null
        ? 'left'
        : style.align ?? (value is double ? 'right' : value is bool || value is FormulaError ? 'center' : 'left');
    final room = rect.width - 10;
    final p = TextPainter(
        text: TextSpan(text: text, style: ts), textAlign: alignOf(align), textDirection: TextDirection.ltr, maxLines: style.wrap ? null : 1)
      ..layout(maxWidth: style.wrap ? math.max(1, room) : double.infinity);
    if (value is double && p.width > room && !style.wrap && override == null) {
      // Numbers are never cut off silently.
      final hashes = _label('#' * math.max(1, room ~/ 9), ts);
      hashes.paint(canvas, Offset(rect.left + 5, rect.center.dy - hashes.height / 2));
    } else {
      final dx = switch (align) {
        'right' => rect.right - 5 - p.width,
        'center' => rect.center.dx - p.width / 2,
        _ => rect.left + 5,
      };
      canvas
        ..save()
        ..clipRect(Rect.fromLTRB(rect.left, rect.top, rect.right + (align == 'left' && !style.wrap ? spill : 0), rect.bottom));
      p.paint(canvas, Offset(dx, math.max(rect.top + 2, rect.center.dy - p.height / 2)));
      canvas.restore();
    }
  }
  if (style.borders != 0) {
    final pen = Paint()
      ..color = ink.withValues(alpha: 0.75)
      ..strokeWidth = 1.2;
    if (style.borders & 1 != 0) canvas.drawLine(rect.topLeft, rect.topRight, pen);
    if (style.borders & 2 != 0) canvas.drawLine(rect.topRight, rect.bottomRight, pen);
    if (style.borders & 4 != 0) canvas.drawLine(rect.bottomLeft, rect.bottomRight, pen);
    if (style.borders & 8 != 0) canvas.drawLine(rect.topLeft, rect.bottomLeft, pen);
  }
}

// ----------------------------------------------------------- document pages

typedef DrawOp = void Function(Canvas canvas);

/// Breaks a document into printed pages.
class DocPages {
  DocPages(this.doc, this.images) {
    _layout();
  }
  final DocContent doc;
  final ImageCache2 images;
  final List<List<DrawOp>> pages = [[]];

  /// One-based page on which each block starts.
  final Map<String, int> pageOf = {};
  static const _ink = Color(0xFF0B1B4A);
  static const _scale = 0.72; // Screen text sizes to printed points.

  late double _y = doc.margin;
  double get _bottom => doc.pageHeight - doc.margin;
  double get _width => doc.pageWidth - doc.margin * 2;

  void _newPage() {
    pages.add([]);
    _y = doc.margin;
  }

  TextSpan _span(RichContent c, TextStyle base) => TextSpan(style: base, children: [
        for (final r in c.runs)
          TextSpan(
              text: r.text,
              style: attrStyle(r.attrs, base, pt: 1)),
        if (c.isEmpty) const TextSpan(text: ' '),
      ]);

  void _text(String id, InlineSpan span, double x, double width, TextAlign align, {String mark = '', TextStyle? markStyle, Color? band, bool rule = false}) {
    final p = TextPainter(text: span, textAlign: align, textDirection: TextDirection.ltr)
      ..layout(minWidth: math.max(1, width), maxWidth: math.max(1, width));
    final lines = p.computeLineMetrics();
    double topOf(int i) => lines[i].baseline - lines[i].ascent;
    double bottomOf(int i) => lines[i].baseline + lines[i].descent;
    var start = 0;
    while (start < lines.length) {
      final from = topOf(start);
      var end = start;
      while (end < lines.length && bottomOf(end) - from <= _bottom - _y) {
        end++;
      }
      if (end == start) {
        if (_y > doc.margin) {
          _newPage();
          continue;
        }
        end = start + 1; // A line taller than the page still has to go somewhere.
      }
      final h = bottomOf(end - 1) - from;
      final y = _y;
      final first = start == 0;
      if (first) pageOf[id] = pages.length;
      pages.last.add((canvas) {
        if (band != null) canvas.drawRect(Rect.fromLTWH(x - 6, y - 2, width + 12, h + 4), Paint()..color = band);
        if (rule) canvas.drawRect(Rect.fromLTWH(x - 12, y, 2.5, h), Paint()..color = Brand.blue);
        if (first && mark.isNotEmpty) {
          final m = _label(mark, markStyle!);
          m.paint(canvas, Offset(x - 6 - m.width, y));
        }
        canvas
          ..save()
          ..clipRect(Rect.fromLTWH(x - 40, y - 1, width + 80, h + 2));
        p.paint(canvas, Offset(x, y - from));
        canvas.restore();
      });
      _y += h;
      start = end;
      if (start < lines.length) _newPage();
    }
  }

  void _layout() {
    for (var i = 0; i < doc.blocks.length; i++) {
      final b = doc.blocks[i];
      if (_y > doc.margin) _y += spaceBefore(b.type) * _scale;
      switch (b.type) {
        case BlockType.pageBreak:
          _newPage();
        case BlockType.divider:
          final y = _y + 6;
          pages.last.add((c) => c.drawLine(Offset(doc.margin, y), Offset(doc.margin + _width, y), Paint()..color = const Color(0xFFC9D3E6)));
          _y += 14;
        case BlockType.image:
          var w = _width * b.width;
          var h = w / b.aspect;
          final max = _bottom - doc.margin;
          if (h > max) {
            w *= max / h;
            h = max;
          }
          if (_y + h > _bottom) _newPage();
          final x = switch (b.align) {
            'center' => doc.margin + (_width - w) / 2,
            'right' => doc.margin + _width - w,
            _ => doc.margin,
          };
          final rect = Rect.fromLTWH(x, _y, w, h);
          pages.last.add((c) => _drawImage(c, images.get(b.asset), rect));
          _y += h + 8;
        case BlockType.table:
          _table(b);
        default:
          final base = blockStyle(b.type, _ink, doc.lineSpacing, doc.font);
          final style = base.copyWith(fontSize: base.fontSize! * _scale);
          final inset = b.indent * 18.0 + (b.type.isList ? 18 : b.type == BlockType.quote ? 14 : 0);
          final mark = switch (b.type) {
            BlockType.bullet => const ['\u2022', '\u25E6', '\u25AA'][b.indent % 3],
            BlockType.number => '${doc.numberFor(i)}.',
            BlockType.check => b.checked ? '\u2611' : '\u2610',
            _ => '',
          };
          _text(b.id, _span(b.text, style), doc.margin + inset, _width - inset, alignOf(b.align),
              mark: mark, markStyle: style, band: b.type == BlockType.code ? const Color(0xFFF1F4FA) : null, rule: b.type == BlockType.quote);
          _y += b.type.isList ? 3 : 7;
      }
      pageOf.putIfAbsent(b.id, () => pages.length);
    }
  }

  void _table(DocBlock b) {
    final rows = b.rows ?? const [];
    if (rows.isEmpty || rows.first.isEmpty) return;
    final cw = _width / rows.first.length;
    final style = blockStyle(BlockType.paragraph, _ink, 1.3, doc.font).copyWith(fontSize: 11);
    for (final row in rows) {
      final cells = [
        for (final c in row)
          TextPainter(text: _span(c, style), textDirection: TextDirection.ltr)..layout(maxWidth: math.max(1, cw - 12))
      ];
      final h = cells.fold(0.0, (m, p) => math.max(m, p.height)) + 10;
      if (_y + h > _bottom && _y > doc.margin) _newPage();
      final y = _y;
      pages.last.add((canvas) {
        for (var c = 0; c < cells.length; c++) {
          final r = Rect.fromLTWH(doc.margin + cw * c, y, cw, h);
          canvas.drawRect(
              r,
              Paint()
                ..style = PaintingStyle.stroke
                ..strokeWidth = 0.8
                ..color = const Color(0xFFC9D3E6));
          cells[c].paint(canvas, r.topLeft + const Offset(6, 5));
        }
      });
      _y += h;
    }
    _y += 10;
  }

  void paint(Canvas canvas, int index) {
    canvas.drawRect(Rect.fromLTWH(0, 0, doc.pageWidth, doc.pageHeight), Paint()..color = Colors.white);
    for (final op in pages[index]) {
      op(canvas);
    }
    const small = TextStyle(fontSize: 9, color: Color(0xFF5A6684));
    if (doc.header.isNotEmpty) {
      _label(doc.header, small, maxWidth: _width, maxLines: 1).paint(canvas, Offset(doc.margin, doc.margin / 2 - 5));
    }
    final foot = [if (doc.footer.isNotEmpty) doc.footer, if (doc.pageNumbers) '${index + 1}'].join('  |  ');
    if (foot.isNotEmpty) {
      final t = _label(foot, small, maxWidth: _width, maxLines: 1);
      t.paint(canvas, Offset((doc.pageWidth - t.width) / 2, doc.pageHeight - doc.margin / 2 - 5));
    }
  }
}

class CallbackPainter extends CustomPainter {
  CallbackPainter(this.onPaint, {super.repaint});
  final void Function(Canvas canvas, Size size) onPaint;
  @override
  void paint(Canvas canvas, Size size) => onPaint(canvas, size);
  @override
  bool shouldRepaint(CallbackPainter old) => true;
}

// ----------------------------------------------------------------- raster

Future<ui.Image> _raster(double width, double height, double scale, DrawOp paint) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder)..scale(scale);
  paint(canvas);
  final picture = recorder.endRecording();
  final image = await picture.toImage((width * scale).round(), (height * scale).round());
  picture.dispose();
  return image;
}

Future<PdfPage> _pdfPage(double w, double h, double scale, DrawOp paint) async {
  final image = await _raster(w, h, scale, paint);
  final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  final page = PdfPage(w, h, image.width, image.height, data!.buffer.asUint8List());
  image.dispose();
  return page;
}

Future<Uint8List> rasterPng(double w, double h, double scale, DrawOp paint) async {
  final image = await _raster(w, h, scale, paint);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return data!.buffer.asUint8List();
}

Future<Uint8List> documentPdf(DocContent doc, ImageCache2 images) async {
  await images.loadAll(doc.blocks.map((b) => b.asset));
  final layout = DocPages(doc, images);
  return buildPdf([
    for (var i = 0; i < layout.pages.length; i++)
      await _pdfPage(doc.pageWidth, doc.pageHeight, 2.5, (c) => layout.paint(c, i))
  ]);
}

Future<Uint8List> deckPdf(DeckContent deck, ImageCache2 images) async {
  await images.loadAll(deck.slides.expand((s) => s.elements.map((e) => e.asset)));
  return buildPdf([
    for (final s in deck.slides.where((s) => !s.hidden))
      await _pdfPage(DeckContent.width, DeckContent.height, 2, (c) => paintSlide(c, s, deck.theme, images))
  ]);
}

Future<Map<String, Uint8List>> deckChartPictures(DeckContent deck) async => {
      for (final s in deck.slides)
        for (final e in s.elements)
          if (e.type == ElementType.chart && e.chart != null)
            e.id: await rasterPng(e.w, e.h, 2,
                (c) => paintChart(c, Rect.fromLTWH(0, 0, e.w, e.h), e.chart!, ink: Color(deck.theme.title), fontSize: 15)),
    };

/// Prints the used area of every sheet, scaled to the page width when needed.
Future<Uint8List> sheetPdf(SheetContent content, String title) async {
  final engine = SheetEngine(content);
  const pw = 842.0, ph = 595.0, margin = 36.0;
  final pages = <PdfPage>[];
  for (final tab in content.tabs) {
    final used = tab.usedRange;
    var width = 0.0;
    for (var c = 0; c <= used.right; c++) {
      width += tab.widthOf(c);
    }
    final k = math.min(0.75, math.max(0.3, (pw - margin * 2) / width));
    final perPage = (pw - margin * 2) / k;
    // Columns that still do not fit continue on further pages.
    final colGroups = <List<int>>[[]];
    var x = 0.0;
    for (var c = 0; c <= used.right; c++) {
      if (x + tab.widthOf(c) > perPage + 0.5 && colGroups.last.isNotEmpty) {
        colGroups.add([]);
        x = 0;
      }
      colGroups.last.add(c);
      x += tab.widthOf(c);
    }
    final rowGroups = <List<int>>[[]];
    var y = 0.0;
    for (var r = 0; r <= used.bottom; r++) {
      final h = tab.heightOf(r);
      if (h == 0) continue;
      if (y + h > (ph - margin * 2 - 20) / k && rowGroups.last.isNotEmpty) {
        rowGroups.add([]);
        y = 0;
      }
      rowGroups.last.add(r);
      y += h;
    }
    for (final cols in colGroups) {
      for (final rows in rowGroups) {
        pages.add(await _pdfPage(pw, ph, 2, (canvas) {
          canvas.drawRect(const Rect.fromLTWH(0, 0, pw, ph), Paint()..color = Colors.white);
          _label('$title  |  ${tab.name}', const TextStyle(fontSize: 10, color: Color(0xFF5A6684))).paint(canvas, const Offset(margin, margin - 14));
          canvas
            ..save()
            ..translate(margin, margin + 6)
            ..scale(k);
          final grid = Paint()
            ..color = const Color(0xFFD5DCEB)
            ..style = PaintingStyle.stroke;
          var cy = 0.0;
          for (final r in rows) {
            var cx = 0.0;
            for (final c in cols) {
              final m = tab.mergeAt(r, c);
              if (m != null && (m.top != r || m.left != c)) {
                cx += tab.widthOf(c);
                continue;
              }
              var w = tab.widthOf(c);
              var h = tab.heightOf(r);
              if (m != null) {
                for (var i = m.left + 1; i <= m.right; i++) {
                  w += tab.widthOf(i);
                }
                for (var i = m.top + 1; i <= m.bottom; i++) {
                  h += tab.heightOf(i);
                }
              }
              final rect = Rect.fromLTWH(cx, cy, w, h);
              canvas.drawRect(rect, grid);
              paintCell(canvas, rect, engine, tab, r, c, ink: Brand.navy);
              cx += tab.widthOf(c);
            }
            cy += tab.heightOf(r);
          }
          canvas.restore();
        }));
      }
    }
    for (final chart in tab.charts) {
      final data = sheetChartData(engine, tab, chart);
      pages.add(await _pdfPage(pw, ph, 2, (canvas) {
        canvas.drawRect(const Rect.fromLTWH(0, 0, pw, ph), Paint()..color = Colors.white);
        paintChart(canvas, const Rect.fromLTWH(margin, margin, pw - margin * 2, ph - margin * 2), data, fontSize: 14);
      }));
    }
  }
  return buildPdf(pages);
}
