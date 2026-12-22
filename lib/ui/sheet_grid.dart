import 'dart:math' as math;

import 'package:flutter/gestures.dart';

import '../core/formula.dart';
import '../core/models.dart';
import 'kit.dart';
import 'render.dart';

/// Smallest range that holds every filled cell, or null for an empty sheet.
CellRange? filledRange(SheetTab tab) {
  CellRange? all;
  tab.cells.forEach((k, v) {
    if (v.raw.isEmpty) return;
    final p = CellPos.fromKey(k);
    final a = all;
    all = a == null
        ? CellRange(p.row, p.col, p.row, p.col)
        : CellRange(math.min(a.top, p.row), math.min(a.left, p.col), math.max(a.bottom, p.row), math.max(a.right, p.col));
  });
  return all;
}

/// A spreadsheet to look at, or to choose cells in when [onSelect] is given.
/// Give it a key for the sheet, so that another sheet starts at the top.
class SheetGrid extends StatefulWidget {
  const SheetGrid({super.key, required this.tab, required this.engine, this.selection, this.onSelect, this.charts = false});
  final SheetTab tab;
  final SheetEngine engine;
  final CellRange? selection;

  /// Receives the chosen cells, or null for the whole sheet.
  final void Function(CellRange? range)? onSelect;

  /// Shows the charts on top of the cells.
  final bool charts;
  @override
  State<SheetGrid> createState() => _SheetGridState();
}

class _SheetGridState extends State<SheetGrid> {
  static const _headW = 44.0, _headH = 26.0;
  final _h = ScrollController();
  final _v = ScrollController();
  CellPos? _anchor;

  /// The last tap set the first corner; the next one sets the other.
  bool _halfway = false;

  // Left and top edge of every column and row, and the far edge.
  final _xs = [_headW];
  final _ys = [_headH];

  @override
  void initState() {
    super.initState();
    final tab = widget.tab, filled = filledRange(tab);
    var right = 0.0, bottom = 0.0;
    if (widget.charts) {
      for (final c in tab.charts) {
        right = math.max(right, _headW + c.x + c.w);
        bottom = math.max(bottom, _headH + c.y + c.h);
      }
    }
    final rows = math.max(12, (filled?.bottom ?? 0) + 3), cols = math.max(8, (filled?.right ?? 0) + 2);
    for (var c = 0; c < cols || (_xs.last < right && c < 1000); c++) {
      _xs.add(_xs.last + tab.widthOf(c));
    }
    for (var r = 0; r < rows || (_ys.last < bottom && r < 10000); r++) {
      _ys.add(_ys.last + tab.heightOf(r));
    }
  }

  @override
  void dispose() {
    _h.dispose();
    _v.dispose();
    super.dispose();
  }

  void _select(CellRange? range) => widget.onSelect?.call(range);

  static int _slot(List<double> edges, double at) {
    var low = 0, high = edges.length - 2;
    while (low < high) {
      final mid = (low + high + 1) ~/ 2;
      edges[mid] <= at ? low = mid : high = mid - 1;
    }
    return low;
  }

  CellPos _cellAt(Offset p) => CellPos(_slot(_ys, p.dy), _slot(_xs, p.dx));

  /// Starts at a cell, or takes a whole row or column at its heading.
  void _press(Offset p) {
    final left = p.dx - _h.offset < _headW, top = p.dy - _v.offset < _headH;
    final at = _cellAt(p);
    _anchor = null;
    _halfway = false;
    if (left && top) return _select(null);
    final filled = filledRange(widget.tab);
    if (top) return _select(CellRange(filled?.top ?? 0, at.col, filled?.bottom ?? 0, at.col));
    if (left) return _select(CellRange(at.row, filled?.left ?? 0, at.row, filled?.right ?? 0));
    _anchor = at;
    _select(CellRange.between(at, at));
  }

  void _extend(Offset p) {
    final a = _anchor;
    if (a != null) _select(CellRange.between(a, _cellAt(p)));
  }

  void _tap(Offset p) {
    if (_halfway && _anchor != null) {
      _extend(p);
      _halfway = false;
    } else {
      _press(p);
      _halfway = _anchor != null;
    }
  }

  void _paint(Canvas canvas, Size size) {
    if (!_h.hasClients || !_v.hasClients) return;
    final colors = context.colors;
    final x0 = _h.offset, y0 = _v.offset;
    final view = Rect.fromLTWH(x0, y0, _h.position.viewportDimension, _v.position.viewportDimension);
    final c0 = _slot(_xs, x0), c1 = _slot(_xs, view.right), r0 = _slot(_ys, y0), r1 = _slot(_ys, view.bottom);
    final line = Paint()
      ..color = colors.outlineVariant
      ..style = PaintingStyle.stroke;
    canvas
      ..save()
      ..clipRect(view);
    for (var r = r0; r <= r1; r++) {
      for (var c = c0; c <= c1; c++) {
        final rect = Rect.fromLTRB(_xs[c], _ys[r], _xs[c + 1], _ys[r + 1]);
        if (rect.isEmpty) continue;
        canvas.drawRect(rect, line);
        paintCell(canvas, rect, widget.engine, widget.tab, r, c, ink: colors.onSurface);
      }
    }
    if (widget.charts) {
      canvas
        ..save()
        ..translate(_headW, _headH);
      for (final c in widget.tab.charts) {
        final rect = Rect.fromLTWH(c.x, c.y, c.w, c.h);
        canvas.drawRect(rect, Paint()..color = Colors.white);
        paintChart(canvas, rect, sheetChartData(widget.engine, widget.tab, c));
      }
      canvas.restore();
    }
    final g = widget.selection;
    if (g != null && g.top < _ys.length - 1 && g.left < _xs.length - 1) {
      final box = Rect.fromLTRB(_xs[g.left], _ys[g.top], _xs[math.min(g.right + 1, _xs.length - 1)], _ys[math.min(g.bottom + 1, _ys.length - 1)]);
      canvas
        ..drawRect(box, Paint()..color = colors.primary.withValues(alpha: 0.12))
        ..drawRect(
            box,
            Paint()
              ..color = colors.primary
              ..style = PaintingStyle.stroke
              ..strokeWidth = 2);
    }
    // Headings stay in place while the cells scroll.
    void head(Rect rect, String label) {
      if (rect.isEmpty) return;
      canvas
        ..drawRect(rect, Paint()..color = colors.surfaceContainerHighest)
        ..drawRect(rect, line);
      final t = TextPainter(
          text: TextSpan(text: label, style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant)), textDirection: TextDirection.ltr)
        ..layout();
      t.paint(canvas, rect.center - Offset(t.width / 2, t.height / 2));
    }

    for (var c = c0; c <= c1; c++) {
      head(Rect.fromLTRB(_xs[c], y0, _xs[c + 1], y0 + _headH), columnName(c));
    }
    for (var r = r0; r <= r1; r++) {
      head(Rect.fromLTRB(x0, _ys[r], x0 + _headW, _ys[r + 1]), '${r + 1}');
    }
    head(Rect.fromLTWH(x0, y0, _headW, _headH), '');
    canvas.restore();
  }

  @override
  Widget build(BuildContext context) {
    // The bars sit on the edges of the view, not at the far end of the
    // sheet. Where cells cannot be picked, a mouse drag moves the sheet.
    final base = ScrollConfiguration.of(context);
    return ScrollConfiguration(
      behavior: base.copyWith(
        scrollbars: false,
        dragDevices: {...base.dragDevices, if (widget.onSelect == null) PointerDeviceKind.mouse},
      ),
      child: Scrollbar(
        controller: _v,
        thumbVisibility: true,
        child: Scrollbar(
          controller: _h,
          thumbVisibility: true,
          notificationPredicate: (n) => n.depth == 1,
          child: _cells(),
        ),
      ),
    );
  }

  Widget _cells() => SingleChildScrollView(
          controller: _v,
          child: SingleChildScrollView(
            controller: _h,
            scrollDirection: Axis.horizontal,
            child: Listener(
              onPointerDown: (e) {
                if (widget.onSelect != null && e.kind == PointerDeviceKind.mouse && e.buttons & kPrimaryMouseButton != 0) _press(e.localPosition);
              },
              onPointerMove: (e) {
                if (e.kind == PointerDeviceKind.mouse) _extend(e.localPosition);
              },
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                supportedDevices: const {PointerDeviceKind.touch, PointerDeviceKind.stylus, PointerDeviceKind.invertedStylus},
                onTapUp: widget.onSelect == null ? null : (d) => _tap(d.localPosition),
                child: CustomPaint(
                  key: const ValueKey('cells'),
                  size: Size(_xs.last + 1, _ys.last + 1),
                  painter: CallbackPainter(_paint, repaint: Listenable.merge([_h, _v])),
                ),
              ),
            ),
          ),
        );
}
