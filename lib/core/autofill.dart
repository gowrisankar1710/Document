import 'dart:math' as math;

import 'formula.dart';
import 'models.dart';

/// Fills cells next to a block by continuing the pattern found in it.
class AutoFill {
  /// The block grown towards [p] along the axis it was dragged furthest.
  static CellRange target(CellRange source, CellPos p) {
    final down = p.row - source.bottom, up = source.top - p.row;
    final right = p.col - source.right, left = source.left - p.col;
    final far = [down, up, right, left].reduce(math.max);
    if (far <= 0) return source;
    if (far == down) return CellRange(source.top, source.left, p.row, source.right);
    if (far == up) return CellRange(p.row, source.left, source.bottom, source.right);
    if (far == right) return CellRange(source.top, source.left, source.bottom, p.col);
    return CellRange(source.top, p.col, source.bottom, source.right);
  }

  /// Fills every cell of [total] outside [source]. With [copy] the cells are
  /// repeated and never counted up. Hidden rows and columns are left alone.
  static void apply(SheetTab tab, CellRange source, CellRange total, {bool copy = false}) {
    final down = total.top != source.top || total.bottom != source.bottom;
    final first = down ? source.top : source.left;
    final last = down ? source.bottom : source.right;
    final n = last - first + 1;
    final hidden = down ? tab.hiddenRows : tab.hiddenCols;
    final after = [for (var i = last + 1; i <= (down ? total.bottom : total.right); i++) if (!hidden.contains(i)) i];
    final before = [for (var i = first - 1; i >= (down ? total.top : total.left); i--) if (!hidden.contains(i)) i];
    for (var lane = down ? source.left : source.top; lane <= (down ? source.right : source.bottom); lane++) {
      Cell at(int i) => (down ? tab.cell(i, lane) : tab.cell(lane, i)) ?? const Cell('');
      final cells = [for (var i = first; i <= last; i++) at(i)];
      final next = copy ? null : series(cells);
      void put(int line, int index) {
        final k = index % n;
        final src = cells[k];
        final by = line - (first + k);
        final raw = next?.call(index) ?? shiftFormula(src.raw, down ? by : 0, down ? 0 : by);
        tab.put(down ? line : lane, down ? lane : line, Cell(raw, src.style));
      }

      for (final (i, line) in after.indexed) {
        put(line, n + i);
      }
      for (final (i, line) in before.indexed) {
        put(line, -1 - i);
      }
    }
  }

  /// Text of the cell at an index relative to the first of [cells], or null
  /// when the cells hold no pattern and should simply repeat.
  static String Function(int)? series(List<Cell> cells) {
    if (cells.isEmpty || cells.any((c) => c.raw.trim().isEmpty || c.isFormula)) return null;
    final raws = [for (final c in cells) c.raw.trim()];
    return _dates(raws) ?? _numbers(cells, raws) ?? _names(raws) ?? _numbered(raws);
  }

  /// The constant difference between neighbours; 1 for a single value.
  static int? _step(List<int> v) {
    if (v.length == 1) return 1;
    final d = v[1] - v[0];
    for (var i = 2; i < v.length; i++) {
      if (v[i] - v[i - 1] != d) return null;
    }
    return d;
  }

  static String Function(int)? _dates(List<String> raws) {
    final dates = [for (final r in raws) ?parseDate(r)];
    if (dates.length != raws.length) return null;
    String p2(int v) => v.toString().padLeft(2, '0');
    String write(DateTime d) => raws.first.contains('/') ? '${p2(d.day)}/${p2(d.month)}/${d.year}' : '${d.year}-${p2(d.month)}-${p2(d.day)}';
    final start = dates.first;
    if (dates.length > 1 && dates.every((d) => d.day == start.day)) {
      final months = _step([for (final d in dates) d.year * 12 + d.month]);
      if (months != null && months != 0) {
        return (i) {
          final end = DateTime.utc(start.year, start.month + months * i + 1, 0).day;
          return write(DateTime.utc(start.year, start.month + months * i, math.min(start.day, end)));
        };
      }
    }
    final days = _step([for (final d in dates) d.difference(start).inDays]);
    return days == null ? null : (i) => write(start.add(Duration(days: days * i)));
  }

  static String Function(int)? _numbers(List<Cell> cells, List<String> raws) {
    if (cells.any((c) => c.style.format == 'text') || raws.any((r) => RegExp(r'^0\d').hasMatch(r))) return null;
    final v = [for (final r in raws) if (parseLiteral(r) case final double d) d];
    if (v.length != raws.length) return null;
    // A lone whole number counts up. Prices, percentages and decimals repeat.
    if (v.length == 1) {
      final whole = RegExp(r'^[+-]?\d{1,15}$').hasMatch(raws.first) && const {'general', 'number'}.contains(cells.first.style.format);
      return whole ? (i) => formatGeneral(v.first + i) : (_) => cells.first.raw;
    }
    // Straight line of best fit, which is exact for evenly spaced numbers.
    final n = v.length;
    final mx = (n - 1) / 2;
    final my = v.reduce((a, b) => a + b) / n;
    var top = 0.0, bottom = 0.0;
    for (var i = 0; i < n; i++) {
      top += (i - mx) * (v[i] - my);
      bottom += (i - mx) * (i - mx);
    }
    final slope = top / bottom;
    return (i) {
      final x = my + slope * (i - mx);
      return formatGeneral(x.abs() < 1e15 ? double.parse(x.toStringAsFixed(10)) + 0.0 : x);
    };
  }

  static const _lists = [
    ['mon', 'tue', 'wed', 'thu', 'fri', 'sat', 'sun'],
    ['monday', 'tuesday', 'wednesday', 'thursday', 'friday', 'saturday', 'sunday'],
    ['jan', 'feb', 'mar', 'apr', 'may', 'jun', 'jul', 'aug', 'sep', 'oct', 'nov', 'dec'],
    ['january', 'february', 'march', 'april', 'may', 'june', 'july', 'august', 'september', 'october', 'november', 'december'],
  ];

  static String Function(int)? _names(List<String> raws) {
    for (final list in _lists) {
      final at = [for (final r in raws) list.indexOf(r.toLowerCase())];
      if (at.contains(-1)) continue;
      final n = list.length;
      final step = at.length == 1 ? 1 : (at[1] - at[0]) % n;
      for (var i = 1; i < at.length; i++) {
        if ((at[i] - at[i - 1]) % n != step) return null;
      }
      final like = raws.first;
      return (i) {
        final s = list[(at.first + step * i) % n];
        if (like == like.toUpperCase()) return s.toUpperCase();
        if (like == like.toLowerCase()) return s;
        return s[0].toUpperCase() + s.substring(1);
      };
    }
    return null;
  }

  /// Text ending in a number, such as "Item 1", "Q1" or "007".
  static String Function(int)? _numbered(List<String> raws) {
    final m = [for (final r in raws) ?RegExp(r'^(.*?)(\d{1,15})$', dotAll: true).firstMatch(r)];
    if (m.length != raws.length || m.any((x) => x[1] != m.first[1])) return null;
    final v = [for (final x in m) int.parse(x[2]!)];
    final step = _step(v);
    if (step == null) return null;
    final prefix = m.first[1]!;
    final width = m.any((x) => x[2]!.length > 1 && x[2]!.startsWith('0')) ? m.first[2]!.length : 0;
    final quarter = const {'q', 'qtr', 'quarter'}.contains(prefix.trim().toLowerCase()) && v.every((x) => x >= 1 && x <= 4);
    return (i) {
      final x = v.first + step * i;
      return '$prefix${(quarter ? (x - 1) % 4 + 1 : x.abs()).toString().padLeft(width, '0')}';
    };
  }
}
