/// Spreadsheet calculation engine: literals, formulas, formatting and the
/// reference rewriting needed by copy, fill, insert and delete.
library;

import 'dart:math' as math;

import 'models.dart';

class FormulaError implements Exception {
  const FormulaError(this.code);
  final String code;
  static const div0 = FormulaError('#DIV/0!');
  static const value = FormulaError('#VALUE!');
  static const ref = FormulaError('#REF!');
  static const name = FormulaError('#NAME?');
  static const na = FormulaError('#N/A');
  static const num = FormulaError('#NUM!');
  static const circular = FormulaError('#CIRC!');
  static const syntax = FormulaError('#ERROR!');
  @override
  String toString() => code;
}

/// Rectangular block of values. Row and column of the origin are kept so that
/// ROW() and COLUMN() work on references.
class Grid {
  Grid(this.rows, {this.top = 0, this.left = 0});
  final List<List<Object?>> rows;
  final int top;
  final int left;
  int get height => rows.length;
  int get width => rows.isEmpty ? 0 : rows.first.length;
  Iterable<Object?> get flat => rows.expand((r) => r);
}

// --------------------------------------------------------------------- dates

final _epoch = DateTime.utc(1899, 12, 30);
double dateToSerial(DateTime d) =>
    DateTime.utc(d.year, d.month, d.day, d.hour, d.minute, d.second).difference(_epoch).inSeconds / 86400;
DateTime serialToDate(double s) => _epoch.add(Duration(seconds: (s * 86400).round()));

DateTime? parseDate(String s) {
  final iso = RegExp(r'^(\d{4})-(\d{1,2})-(\d{1,2})$').firstMatch(s);
  final dmy = RegExp(r'^(\d{1,2})/(\d{1,2})/(\d{4})$').firstMatch(s);
  int y, m, d;
  if (iso != null) {
    y = int.parse(iso[1]!);
    m = int.parse(iso[2]!);
    d = int.parse(iso[3]!);
  } else if (dmy != null) {
    d = int.parse(dmy[1]!);
    m = int.parse(dmy[2]!);
    y = int.parse(dmy[3]!);
  } else {
    return null;
  }
  final date = DateTime.utc(y, m, d);
  return date.month == m && date.day == d ? date : null;
}

/// Interprets what a person typed: number, percentage, currency, date,
/// boolean or text. A leading apostrophe forces text.
Object? parseLiteral(String raw) {
  if (raw.isEmpty) return null;
  if (raw.startsWith("'")) return raw.substring(1);
  final s = raw.trim();
  final upper = s.toUpperCase();
  if (upper == 'TRUE') return true;
  if (upper == 'FALSE') return false;
  if (RegExp(r'^[+-]?(\d+\.?\d*|\.\d+)([eE][+-]?\d+)?$').hasMatch(s)) return double.parse(s);
  final m = RegExp(r'^(-)?\s*[₹$€£¥]?\s*(-)?(\d[\d,]*(?:\.\d+)?)\s*(%)?$').firstMatch(s);
  if (m != null) {
    var v = double.parse(m[3]!.replaceAll(',', ''));
    if (m[1] != null || m[2] != null) v = -v;
    return m[4] != null ? v / 100 : v;
  }
  final d = parseDate(s);
  if (d != null) return dateToSerial(d);
  return raw;
}

/// The style a typed value implies, e.g. "12%" becomes a percent cell.
Map<String, dynamic>? impliedFormat(String raw) {
  final s = raw.trim();
  if (parseLiteral(s) is! double) return null;
  if (s.endsWith('%')) return {'f': 'percent', 'd': s.contains('.') ? 2 : 0};
  final cur = RegExp(r'[₹$€£¥]').firstMatch(s);
  if (cur != null) return {'f': 'currency', 'y': cur[0], 'd': s.contains('.') ? 2 : 0};
  if (parseDate(s) != null) return {'f': 'date'};
  if (s.contains(',')) return {'f': 'number', 'd': s.contains('.') ? 2 : 0};
  return null;
}

// ---------------------------------------------------------------- formatting

const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
const _days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
String _p2(int n) => n.toString().padLeft(2, '0');

/// Groups digits; Indian grouping (12,34,567) for the rupee, thousands otherwise.
String groupDigits(double v, int decimals, {bool indian = false}) {
  final fixed = v.abs().toStringAsFixed(decimals);
  final dot = fixed.indexOf('.');
  final whole = dot < 0 ? fixed : fixed.substring(0, dot);
  final frac = dot < 0 ? '' : fixed.substring(dot);
  var out = '';
  var rest = whole;
  var size = 3;
  while (rest.length > size) {
    out = ',${rest.substring(rest.length - size)}$out';
    rest = rest.substring(0, rest.length - size);
    if (indian) size = 2;
  }
  final zero = double.parse(fixed) == 0;
  return '${v < 0 && !zero ? '-' : ''}$rest$out$frac';
}

String formatGeneral(double v) {
  if (v.isNaN || v.isInfinite) return '#NUM!';
  if (v == v.roundToDouble() && v.abs() < 1e15) return v.toStringAsFixed(0);
  if (v.abs() >= 1e15 || v.abs() < 1e-9) return v.toStringAsExponential(5);
  var s = v.toStringAsPrecision(12);
  if (s.contains('e')) return s;
  if (s.contains('.')) s = s.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
  return s;
}

String formatValue(Object? v, CellStyle style) {
  if (v == null) return '';
  if (v is FormulaError) return v.code;
  if (v is bool) return v ? 'TRUE' : 'FALSE';
  if (v is Grid) return formatValue(v.rows.isEmpty ? null : v.rows.first.first, style);
  if (v is! double) return '$v';
  final d = style.decimals;
  switch (style.format) {
    case 'number':
      return groupDigits(v, d ?? 2);
    case 'currency':
      final body = groupDigits(v.abs(), d ?? 2, indian: style.symbol == '₹');
      return '${v < 0 ? '-' : ''}${style.symbol}$body';
    case 'percent':
      return '${(v * 100).toStringAsFixed(d ?? 0)}%';
    case 'date':
      final t = serialToDate(v);
      return '${_p2(t.day)} ${_months[t.month - 1]} ${t.year}';
    case 'time':
      final t = serialToDate(v);
      return '${_p2(t.hour)}:${_p2(t.minute)}';
    case 'datetime':
      final t = serialToDate(v);
      return '${_p2(t.day)} ${_months[t.month - 1]} ${t.year} ${_p2(t.hour)}:${_p2(t.minute)}';
    case 'scientific':
      return v.toStringAsExponential(d ?? 2).toUpperCase();
    default:
      return d == null ? formatGeneral(v) : v.toStringAsFixed(d);
  }
}

/// TEXT(value, pattern) for the common number and date patterns.
String formatPattern(double v, String pattern) {
  final lower = pattern.toLowerCase();
  if (RegExp(r'[ymdhs]').hasMatch(lower) && !RegExp(r'[#0]').hasMatch(pattern)) {
    final t = serialToDate(v);
    var afterHour = false;
    return lower.replaceAllMapped(RegExp(r'yyyy|yy|mmmm|mmm|mm|m|dddd|ddd|dd|d|hh|h|ss|s'), (x) {
      final k = x[0]!;
      if (k == 'mm' && afterHour) return _p2(t.minute);
      afterHour = k.startsWith('h');
      switch (k) {
        case 'yyyy':
          return '${t.year}';
        case 'yy':
          return _p2(t.year % 100);
        case 'mmmm' || 'mmm':
          return _months[t.month - 1];
        case 'mm':
          return _p2(t.month);
        case 'm':
          return '${t.month}';
        case 'dddd' || 'ddd':
          return _days[t.weekday - 1];
        case 'dd':
          return _p2(t.day);
        case 'd':
          return '${t.day}';
        case 'hh':
          return _p2(t.hour);
        case 'h':
          return '${t.hour}';
        default:
          return _p2(t.second);
      }
    });
  }
  final m = RegExp(r'[#0,]+(?:\.([#0]+))?').firstMatch(pattern);
  if (m == null) return pattern;
  final pct = pattern.contains('%');
  final decimals = m[1]?.length ?? 0;
  final x = pct ? v * 100 : v;
  final body = m[0]!.contains(',') ? groupDigits(x, decimals) : x.toStringAsFixed(decimals);
  return pattern.replaceRange(m.start, m.end, body);
}

// ------------------------------------------------------------------- parsing

sealed class _Node {}

class _Lit extends _Node {
  _Lit(this.value);
  final Object? value;
}

class _Ref extends _Node {
  _Ref(this.sheet, this.range);
  final String? sheet;
  final CellRange range;
}

class _Un extends _Node {
  _Un(this.op, this.a);
  final String op;
  final _Node a;
}

class _Bin extends _Node {
  _Bin(this.op, this.a, this.b);
  final String op;
  final _Node a;
  final _Node b;
}

class _Call extends _Node {
  _Call(this.name, this.args);
  final String name;
  final List<_Node> args;
}

class _Parser {
  _Parser(this.src);
  final String src;
  int pos = 0;

  static final _number = RegExp(r'\d+\.?\d*(?:[eE][+-]?\d+)?|\.\d+');
  static final _ref = RegExp(
      r"(?:(?:'((?:[^']|'')+)'|([A-Za-z_][\w.]*))!)?(\$?[A-Za-z]{1,3}\$?\d{1,7})(?::(\$?[A-Za-z]{1,3}\$?\d{1,7}))?(?![\w(])");
  static final _name = RegExp(r'[A-Za-z_][\w.]*');
  static final _errLit = RegExp(r'#(?:REF!|N/A|DIV/0!|VALUE!|NAME\?|NUM!)');

  void _ws() {
    while (pos < src.length && ' \t\n\r'.contains(src[pos])) {
      pos++;
    }
  }

  bool _eat(String s) {
    _ws();
    if (!src.startsWith(s, pos)) return false;
    pos += s.length;
    return true;
  }

  _Node parse() {
    final n = _compare();
    _ws();
    if (pos != src.length) throw FormulaError.syntax;
    return n;
  }

  _Node _compare() {
    var a = _concat();
    while (true) {
      String? op;
      for (final o in const ['<=', '>=', '<>', '=', '<', '>']) {
        if (_eat(o)) {
          op = o;
          break;
        }
      }
      if (op == null) return a;
      a = _Bin(op, a, _concat());
    }
  }

  _Node _concat() {
    var a = _add();
    while (_eat('&')) {
      a = _Bin('&', a, _add());
    }
    return a;
  }

  _Node _add() {
    var a = _mul();
    while (true) {
      if (_eat('+')) {
        a = _Bin('+', a, _mul());
      } else if (_eat('-')) {
        a = _Bin('-', a, _mul());
      } else {
        return a;
      }
    }
  }

  _Node _mul() {
    var a = _pow();
    while (true) {
      if (_eat('*')) {
        a = _Bin('*', a, _pow());
      } else if (_eat('/')) {
        a = _Bin('/', a, _pow());
      } else {
        return a;
      }
    }
  }

  _Node _pow() {
    var a = _unary();
    while (_eat('^')) {
      a = _Bin('^', a, _unary());
    }
    return a;
  }

  _Node _unary() {
    if (_eat('-')) return _Un('-', _unary());
    if (_eat('+')) return _unary();
    var a = _primary();
    while (_eat('%')) {
      a = _Un('%', a);
    }
    return a;
  }

  _Node _primary() {
    _ws();
    if (pos >= src.length) throw FormulaError.syntax;
    if (_eat('(')) {
      final n = _compare();
      if (!_eat(')')) throw FormulaError.syntax;
      return n;
    }
    if (src[pos] == '"') {
      final b = StringBuffer();
      pos++;
      while (true) {
        if (pos >= src.length) throw FormulaError.syntax;
        if (src[pos] == '"') {
          if (pos + 1 < src.length && src[pos + 1] == '"') {
            b.write('"');
            pos += 2;
            continue;
          }
          pos++;
          return _Lit(b.toString());
        }
        b.write(src[pos++]);
      }
    }
    final num = _number.matchAsPrefix(src, pos);
    if (num != null) {
      pos = num.end;
      return _Lit(double.parse(num[0]!));
    }
    final err = _errLit.matchAsPrefix(src, pos);
    if (err != null) {
      pos = err.end;
      return _Lit(FormulaError(err[0]!));
    }
    final ref = _ref.matchAsPrefix(src, pos);
    if (ref != null) {
      pos = ref.end;
      final range = CellRange.parse(ref[4] == null ? ref[3]! : '${ref[3]}:${ref[4]}');
      if (range == null) throw FormulaError.ref;
      return _Ref(ref[1]?.replaceAll("''", "'") ?? ref[2], range);
    }
    final name = _name.matchAsPrefix(src, pos);
    if (name != null) {
      pos = name.end;
      final id = name[0]!.toUpperCase();
      if (_eat('(')) {
        final args = <_Node>[];
        if (_eat(')')) return _Call(id, args);
        while (true) {
          _ws();
          if (pos < src.length && (src[pos] == ',' || src[pos] == ')')) {
            args.add(_Lit(null));
          } else {
            args.add(_compare());
          }
          if (_eat(',') || _eat(';')) continue;
          if (_eat(')')) return _Call(id, args);
          throw FormulaError.syntax;
        }
      }
      if (id == 'TRUE') return _Lit(true);
      if (id == 'FALSE') return _Lit(false);
      throw FormulaError.name;
    }
    throw FormulaError.syntax;
  }
}

// ---------------------------------------------------------------- evaluation

typedef _Fn = Object? Function(List<Object?> a);

class SheetEngine {
  SheetEngine(this.content);
  SheetContent content;

  final Map<String, Object?> _cache = {};
  final Set<String> _visiting = {};
  final Map<String, _Node> _asts = {};

  /// Call after any edit. Values are recomputed lazily.
  void invalidate() => _cache.clear();

  /// Value of a cell: null, double, String, bool or FormulaError.
  Object? value(SheetTab tab, int r, int c) {
    final cell = tab.cell(r, c);
    if (cell == null || cell.raw.isEmpty) return null;
    if (cell.style.format == 'text' && !cell.isFormula) return cell.raw;
    if (!cell.isFormula) return parseLiteral(cell.raw);
    final key = '${identityHashCode(tab)}:$r:$c';
    if (_cache.containsKey(key)) return _cache[key];
    if (!_visiting.add(key)) return FormulaError.circular;
    Object? result;
    try {
      result = evaluate(cell.raw.substring(1), tab, r, c);
    } finally {
      _visiting.remove(key);
    }
    return _cache[key] = result;
  }

  Object? evaluate(String formula, SheetTab tab, [int row = 0, int col = 0]) {
    try {
      final ast = _asts[formula] ??= _Parser(formula).parse();
      final v = _eval(ast, tab, row, col);
      if (v is Grid) {
        if (v.rows.isEmpty) return null;
        return v.rows.first.first ?? 0.0;
      }
      if (v is double && (v.isNaN || v.isInfinite)) return FormulaError.num;
      return v;
    } on FormulaError catch (e) {
      return e;
    } catch (_) {
      return FormulaError.value;
    }
  }

  String display(SheetTab tab, int r, int c) => formatValue(value(tab, r, c), tab.style(r, c));

  Object? _eval(_Node n, SheetTab tab, int row, int col) {
    switch (n) {
      case _Lit():
        if (n.value is FormulaError) throw n.value! as FormulaError;
        return n.value;
      case _Ref():
        var target = tab;
        if (n.sheet != null) {
          final i = content.tabs.indexWhere((t) => t.name.toLowerCase() == n.sheet!.toLowerCase());
          if (i < 0) throw FormulaError.ref;
          target = content.tabs[i];
        }
        final g = n.range;
        if (g.isSingle) {
          final v = value(target, g.top, g.left);
          return Grid([
            [v]
          ], top: g.top, left: g.left);
        }
        final bottom = math.min(g.bottom, target.rowCount - 1);
        return Grid([
          for (var r = g.top; r <= bottom; r++) [for (var c = g.left; c <= g.right; c++) value(target, r, c)],
        ], top: g.top, left: g.left);
      case _Un():
        final v = _num(_eval(n.a, tab, row, col));
        return n.op == '-' ? -v : v / 100;
      case _Bin():
        return _binary(n.op, _scalar(_eval(n.a, tab, row, col)), _scalar(_eval(n.b, tab, row, col)));
      case _Call():
        return _call(n, tab, row, col);
    }
  }

  static Object? _scalar(Object? v) {
    final x = v is Grid ? (v.rows.isEmpty ? null : v.rows.first.first) : v;
    if (x is FormulaError) throw x;
    return x;
  }

  static double _num(Object? v) {
    final x = _scalar(v);
    if (x == null) return 0;
    if (x is double) return x;
    if (x is bool) return x ? 1 : 0;
    final p = parseLiteral('$x');
    if (p is double) return p;
    throw FormulaError.value;
  }

  static String _str(Object? v) => formatValue(_scalar(v), CellStyle.plain);
  static bool _bool(Object? v) {
    final x = _scalar(v);
    if (x == null) return false;
    if (x is bool) return x;
    if (x is double) return x != 0;
    if ('$x'.toUpperCase() == 'TRUE') return true;
    if ('$x'.toUpperCase() == 'FALSE') return false;
    throw FormulaError.value;
  }

  static int compareValues(Object? a, Object? b) {
    int rank(Object? v) => v is double ? 0 : v is bool ? 2 : 1;
    final x = a ?? (b is String ? '' : b is bool ? false : 0.0);
    final y = b ?? (a is String ? '' : a is bool ? false : 0.0);
    if (rank(x) != rank(y)) return rank(x).compareTo(rank(y));
    if (x is double && y is double) return x.compareTo(y);
    if (x is bool && y is bool) return (x ? 1 : 0).compareTo(y ? 1 : 0);
    return '$x'.toLowerCase().compareTo('$y'.toLowerCase());
  }

  static Object? _binary(String op, Object? a, Object? b) {
    switch (op) {
      case '+':
        return _num(a) + _num(b);
      case '-':
        return _num(a) - _num(b);
      case '*':
        return _num(a) * _num(b);
      case '/':
        final d = _num(b);
        if (d == 0) throw FormulaError.div0;
        return _num(a) / d;
      case '^':
        return math.pow(_num(a), _num(b)).toDouble();
      case '&':
        return _str(a) + _str(b);
      case '=':
        return compareValues(a, b) == 0;
      case '<>':
        return compareValues(a, b) != 0;
      case '<':
        return compareValues(a, b) < 0;
      case '>':
        return compareValues(a, b) > 0;
      case '<=':
        return compareValues(a, b) <= 0;
      default:
        return compareValues(a, b) >= 0;
    }
  }

  /// Numbers in the arguments; text inside ranges is skipped as in Excel.
  static List<double> _nums(Iterable<Object?> args) {
    final out = <double>[];
    for (final a in args) {
      if (a is Grid) {
        for (final v in a.flat) {
          if (v is FormulaError) throw v;
          if (v is double) out.add(v);
        }
      } else if (a != null) {
        out.add(_num(a));
      }
    }
    return out;
  }

  static Iterable<Object?> _flat(Iterable<Object?> args) => args.expand((a) => a is Grid ? a.flat : [a]);
  static Grid _grid(Object? v) => v is Grid
      ? v
      : Grid([
          [v]
        ]);

  /// Criteria strings such as ">=10", "<>done" or "app*".
  static bool Function(Object?) criteria(Object? c) {
    final x = _scalar(c);
    if (x is! String) return (v) => v != null && compareValues(v, x) == 0;
    final m = RegExp(r'^(<=|>=|<>|=|<|>)?(.*)$', dotAll: true).firstMatch(x)!;
    final op = m[1] ?? '=';
    final operand = parseLiteral(m[2]!);
    if (operand is String && (op == '=' || op == '<>') && RegExp(r'[*?]').hasMatch(operand)) {
      final re = RegExp('^${RegExp.escape(operand).replaceAll(r'\*', '.*').replaceAll(r'\?', '.')}\$',
          caseSensitive: false, dotAll: true);
      return (v) => (v != null && re.hasMatch(formatValue(v, CellStyle.plain))) == (op == '=');
    }
    return (v) {
      if (v is FormulaError) return false;
      if (op == '=') return operand == null ? v == null || v == '' : v != null && compareValues(v, operand) == 0;
      if (op == '<>') return operand == null ? v != null && v != '' : v == null || compareValues(v, operand) != 0;
      if (v == null || (v is String) != (operand is String)) return false;
      return _binary(op, v, operand) == true;
    };
  }

  static List<bool> _match(List<Object?> pairs) {
    final first = _grid(pairs[0]).flat.length;
    final ok = List.filled(first, true);
    for (var i = 0; i + 1 < pairs.length; i += 2) {
      final vals = _grid(pairs[i]).flat.toList();
      final test = criteria(pairs[i + 1]);
      if (vals.length != first) throw FormulaError.value;
      for (var k = 0; k < first; k++) {
        if (ok[k] && !test(vals[k])) ok[k] = false;
      }
    }
    return ok;
  }

  static List<double> _pick(Object? range, List<bool> mask) {
    final vals = _grid(range).flat.toList();
    return [
      for (var i = 0; i < vals.length && i < mask.length; i++)
        if (mask[i] && vals[i] is double) vals[i]! as double
    ];
  }

  static double _sum(Iterable<double> v) => v.fold(0.0, (a, b) => a + b);
  static double _avg(List<double> v) => v.isEmpty ? throw FormulaError.div0 : _sum(v) / v.length;
  static double _var(List<double> v, bool sample) {
    if (v.length < (sample ? 2 : 1)) throw FormulaError.div0;
    final m = _avg(v);
    return _sum(v.map((x) => (x - m) * (x - m))) / (sample ? v.length - 1 : v.length);
  }

  static double _round(double v, int digits, double Function(double) f) {
    final p = math.pow(10, digits).toDouble();
    final scaled = v * p;
    // Absorbs binary noise such as 1.005 * 100 = 100.49999999999999.
    final snapped = double.parse(scaled.toStringAsPrecision(15));
    return f(snapped) / p;
  }

  static DateTime _date(Object? v) => serialToDate(_num(v));
  static DateTime _addMonths(DateTime d, int months) {
    final first = DateTime.utc(d.year, d.month + months);
    final last = DateTime.utc(first.year, first.month + 1, 0).day;
    return DateTime.utc(first.year, first.month, math.min(d.day, last));
  }

  static int _find(Object? needle, List<Object?> hay, int mode) {
    if (mode == 0) {
      final test = needle is String ? criteria('=$needle') : (Object? v) => v != null && compareValues(v, needle) == 0;
      return hay.indexWhere(test);
    }
    var best = -1;
    for (var i = 0; i < hay.length; i++) {
      final v = hay[i];
      if (v == null || (v is String) != (needle is String)) continue;
      final c = compareValues(v, needle);
      if (mode > 0 ? c <= 0 : c >= 0) {
        best = i;
      } else {
        break;
      }
    }
    return best;
  }

  Object? _call(_Call n, SheetTab tab, int row, int col) {
    Object? arg(int i) => i < n.args.length ? _eval(n.args[i], tab, row, col) : null;
    // Lazy functions evaluate only the branch they need.
    switch (n.name) {
      case 'IF':
        if (n.args.isEmpty) throw FormulaError.value;
        if (_bool(arg(0))) return n.args.length > 1 ? _scalar(arg(1)) ?? 0.0 : true;
        return n.args.length > 2 ? _scalar(arg(2)) ?? 0.0 : false;
      case 'IFS':
        for (var i = 0; i + 1 < n.args.length; i += 2) {
          if (_bool(arg(i))) return _scalar(arg(i + 1));
        }
        throw FormulaError.na;
      case 'IFERROR' || 'IFNA':
        try {
          return _scalar(arg(0));
        } on FormulaError catch (e) {
          if (n.name == 'IFNA' && e.code != FormulaError.na.code) rethrow;
          return _scalar(arg(1));
        }
      case 'ISERROR':
        try {
          _scalar(arg(0));
          return false;
        } on FormulaError {
          return true;
        }
      case 'CHOOSE':
        final i = _num(arg(0)).toInt();
        if (i < 1 || i >= n.args.length) throw FormulaError.value;
        return arg(i);
      case 'SWITCH':
        final v = _scalar(arg(0));
        var i = 1;
        for (; i + 1 < n.args.length; i += 2) {
          if (compareValues(v, _scalar(arg(i))) == 0) return _scalar(arg(i + 1));
        }
        if (i < n.args.length) return _scalar(arg(i));
        throw FormulaError.na;
      case 'ROW':
        final a = arg(0);
        return (a is Grid ? a.top + 1 : row + 1).toDouble();
      case 'COLUMN':
        final a = arg(0);
        return (a is Grid ? a.left + 1 : col + 1).toDouble();
    }
    final fn = _functions[n.name];
    if (fn == null) throw FormulaError.name;
    final args = [for (var i = 0; i < n.args.length; i++) arg(i)];
    try {
      return fn(args);
    } on RangeError {
      throw FormulaError.value; // Too few arguments.
    }
  }

  static double Function(double) _asDouble(double Function(double) f) => f;
  static _Fn _math(double Function(double) f) => (a) => _asDouble(f)(_num(a[0]));
  static double _opt(List<Object?> a, int i, double fallback) => i < a.length && a[i] != null ? _num(a[i]) : fallback;

  static double _pmt(double rate, double n, double pv, double fv, double type) {
    if (rate == 0) return -(pv + fv) / n;
    final f = math.pow(1 + rate, n).toDouble();
    return -(pv * f + fv) * rate / ((f - 1) * (1 + rate * type));
  }

  static final Map<String, _Fn> _functions = {
    // Statistics
    'SUM': (a) => _sum(_nums(a)),
    'AVERAGE': (a) => _avg(_nums(a)),
    'MIN': (a) => _nums(a).fold<double?>(null, (m, v) => m == null || v < m ? v : m) ?? 0.0,
    'MAX': (a) => _nums(a).fold<double?>(null, (m, v) => m == null || v > m ? v : m) ?? 0.0,
    'COUNT': (a) => _flat(a).whereType<double>().length.toDouble(),
    'COUNTA': (a) => _flat(a).where((v) => v != null).length.toDouble(),
    'COUNTBLANK': (a) => _flat(a).where((v) => v == null || v == '').length.toDouble(),
    'PRODUCT': (a) => _nums(a).fold<double>(1, (x, y) => x * y),
    'MEDIAN': (a) {
      final v = _nums(a)..sort();
      if (v.isEmpty) throw FormulaError.num;
      final m = v.length ~/ 2;
      return v.length.isOdd ? v[m] : (v[m - 1] + v[m]) / 2;
    },
    'MODE': (a) {
      final count = <double, int>{};
      for (final v in _nums(a)) {
        count[v] = (count[v] ?? 0) + 1;
      }
      double? best;
      var top = 1;
      count.forEach((v, c) {
        if (c > top) {
          top = c;
          best = v;
        }
      });
      return best ?? (throw FormulaError.na);
    },
    'STDEV': (a) => math.sqrt(_var(_nums(a), true)),
    'STDEV.S': (a) => math.sqrt(_var(_nums(a), true)),
    'STDEV.P': (a) => math.sqrt(_var(_nums(a), false)),
    'VAR': (a) => _var(_nums(a), true),
    'VAR.P': (a) => _var(_nums(a), false),
    'LARGE': (a) {
      final v = _nums([a[0]])..sort((x, y) => y.compareTo(x));
      final k = _num(a[1]).toInt();
      return k < 1 || k > v.length ? throw FormulaError.num : v[k - 1];
    },
    'SMALL': (a) {
      final v = _nums([a[0]])..sort();
      final k = _num(a[1]).toInt();
      return k < 1 || k > v.length ? throw FormulaError.num : v[k - 1];
    },
    'RANK': (a) {
      final x = _num(a[0]);
      final v = _nums([a[1]]);
      if (!v.contains(x)) throw FormulaError.na;
      final asc = _opt(a, 2, 0) != 0;
      return v.where((y) => asc ? y < x : y > x).length + 1.0;
    },
    // Conditional aggregates
    'COUNTIF': (a) => _match([a[0], a[1]]).where((b) => b).length.toDouble(),
    'COUNTIFS': (a) => _match(a).where((b) => b).length.toDouble(),
    'SUMIF': (a) => _sum(_pick(a.length > 2 ? a[2] : a[0], _match([a[0], a[1]]))),
    'SUMIFS': (a) => _sum(_pick(a[0], _match(a.sublist(1)))),
    'AVERAGEIF': (a) => _avg(_pick(a.length > 2 ? a[2] : a[0], _match([a[0], a[1]]))),
    'AVERAGEIFS': (a) => _avg(_pick(a[0], _match(a.sublist(1)))),
    'MAXIFS': (a) => _pick(a[0], _match(a.sublist(1))).fold<double?>(null, (m, v) => m == null || v > m ? v : m) ?? 0.0,
    'MINIFS': (a) => _pick(a[0], _match(a.sublist(1))).fold<double?>(null, (m, v) => m == null || v < m ? v : m) ?? 0.0,
    'SUMPRODUCT': (a) {
      final lists = [for (final g in a) _grid(g).flat.toList()];
      if (lists.any((l) => l.length != lists.first.length)) throw FormulaError.value;
      var total = 0.0;
      for (var i = 0; i < lists.first.length; i++) {
        var p = 1.0;
        for (final l in lists) {
          final v = l[i];
          p *= v is double ? v : 0;
        }
        total += p;
      }
      return total;
    },
    // Maths
    'ABS': _math((x) => x.abs()),
    'SIGN': _math((x) => x == 0 ? 0 : (x > 0 ? 1 : -1)),
    'SQRT': _math((x) => x < 0 ? throw FormulaError.num : math.sqrt(x)),
    'EXP': _math(math.exp),
    'LN': _math((x) => x <= 0 ? throw FormulaError.num : math.log(x)),
    'LOG10': _math((x) => x <= 0 ? throw FormulaError.num : math.log(x) / math.ln10),
    'LOG': (a) {
      final x = _num(a[0]);
      if (x <= 0) throw FormulaError.num;
      return math.log(x) / math.log(_opt(a, 1, 10));
    },
    'PI': (a) => math.pi,
    'SIN': _math(math.sin),
    'COS': _math(math.cos),
    'TAN': _math(math.tan),
    'ASIN': _math(math.asin),
    'ACOS': _math(math.acos),
    'ATAN': _math(math.atan),
    'ATAN2': (a) => math.atan2(_num(a[1]), _num(a[0])),
    'DEGREES': _math((x) => x * 180 / math.pi),
    'RADIANS': _math((x) => x * math.pi / 180),
    'POWER': (a) => math.pow(_num(a[0]), _num(a[1])).toDouble(),
    'INT': _math((x) => x.floorToDouble()),
    'TRUNC': (a) => _round(_num(a[0]), _opt(a, 1, 0).toInt(), (x) => x.truncateToDouble()),
    'ROUND': (a) => _round(_num(a[0]), _opt(a, 1, 0).toInt(), (x) => x.roundToDouble()),
    'ROUNDUP': (a) =>
        _round(_num(a[0]), _opt(a, 1, 0).toInt(), (x) => x < 0 ? x.floorToDouble() : x.ceilToDouble()),
    'ROUNDDOWN': (a) => _round(_num(a[0]), _opt(a, 1, 0).toInt(), (x) => x.truncateToDouble()),
    'MOD': (a) {
      final d = _num(a[1]);
      if (d == 0) throw FormulaError.div0;
      final x = _num(a[0]);
      return x - d * (x / d).floorToDouble();
    },
    'CEILING': (a) {
      final s = _opt(a, 1, 1);
      return s == 0 ? 0.0 : (_num(a[0]) / s).ceilToDouble() * s;
    },
    'FLOOR': (a) {
      final s = _opt(a, 1, 1);
      return s == 0 ? throw FormulaError.div0 : (_num(a[0]) / s).floorToDouble() * s;
    },
    'EVEN': _math((x) => x.sign * (x.abs() / 2).ceilToDouble() * 2),
    'ODD': _math((x) => x == 0 ? 1 : x.sign * (((x.abs() - 1) / 2).ceilToDouble() * 2 + 1)),
    'FACT': _math((x) {
      if (x < 0 || x > 170) throw FormulaError.num;
      var f = 1.0;
      for (var i = 2; i <= x; i++) {
        f *= i;
      }
      return f;
    }),
    'GCD': (a) => _nums(a).map((x) => x.toInt()).reduce((x, y) => x.gcd(y)).toDouble(),
    'LCM': (a) => _nums(a)
        .map((x) => x.toInt())
        .reduce((x, y) => x == 0 || y == 0 ? 0 : (x * y).abs() ~/ x.gcd(y))
        .toDouble(),
    'RAND': (a) => math.Random().nextDouble(),
    'RANDBETWEEN': (a) {
      final lo = _num(a[0]).ceil();
      final hi = _num(a[1]).floor();
      return hi < lo ? throw FormulaError.num : (lo + math.Random().nextInt(hi - lo + 1)).toDouble();
    },
    // Logic
    'AND': (a) => _flat(a).where((v) => v != null).every(_bool),
    'OR': (a) => _flat(a).where((v) => v != null).any(_bool),
    'XOR': (a) => _flat(a).where((v) => v != null).where(_bool).length.isOdd,
    'NOT': (a) => !_bool(a[0]),
    'TRUE': (a) => true,
    'FALSE': (a) => false,
    'NA': (a) => throw FormulaError.na,
    'ISBLANK': (a) => _scalar(a[0]) == null,
    'ISNUMBER': (a) => _scalar(a[0]) is double,
    'ISTEXT': (a) => _scalar(a[0]) is String,
    'ISEVEN': (a) => _num(a[0]).truncate().isEven,
    'ISODD': (a) => _num(a[0]).truncate().isOdd,
    // Lookup
    'VLOOKUP': (a) {
      final g = _grid(a[1]);
      final c = _num(a[2]).toInt();
      if (c < 1 || c > g.width) throw FormulaError.ref;
      final approx = a.length < 4 || a[3] == null || _bool(a[3]);
      final i = _find(_scalar(a[0]), [for (final r in g.rows) r.first], approx ? 1 : 0);
      return i < 0 ? throw FormulaError.na : _scalar(g.rows[i][c - 1]);
    },
    'HLOOKUP': (a) {
      final g = _grid(a[1]);
      final r = _num(a[2]).toInt();
      if (r < 1 || r > g.height) throw FormulaError.ref;
      final approx = a.length < 4 || a[3] == null || _bool(a[3]);
      final i = _find(_scalar(a[0]), g.rows.first, approx ? 1 : 0);
      return i < 0 ? throw FormulaError.na : _scalar(g.rows[r - 1][i]);
    },
    'XLOOKUP': (a) {
      final i = _find(_scalar(a[0]), _grid(a[1]).flat.toList(), 0);
      if (i < 0) return a.length > 3 ? _scalar(a[3]) : throw FormulaError.na;
      return _scalar(_grid(a[2]).flat.elementAt(i));
    },
    'MATCH': (a) {
      final i = _find(_scalar(a[0]), _grid(a[1]).flat.toList(), _opt(a, 2, 1).toInt());
      return i < 0 ? throw FormulaError.na : i + 1.0;
    },
    'INDEX': (a) {
      final g = _grid(a[0]);
      var r = _num(a[1]).toInt();
      var c = _opt(a, 2, 1).toInt();
      if (a.length < 3 && g.height == 1) {
        c = r;
        r = 1;
      }
      if (r < 1 || c < 1 || r > g.height || c > g.width) throw FormulaError.ref;
      return _scalar(g.rows[r - 1][c - 1]);
    },
    'ROWS': (a) => _grid(a[0]).height.toDouble(),
    'COLUMNS': (a) => _grid(a[0]).width.toDouble(),
    // Text
    'CONCAT': (a) => _flat(a).map(_str).join(),
    'CONCATENATE': (a) => _flat(a).map(_str).join(),
    'TEXTJOIN': (a) {
      final skip = _bool(a[1]);
      return _flat(a.skip(2)).map(_str).where((s) => !skip || s.isNotEmpty).join(_str(a[0]));
    },
    'LEFT': (a) {
      final s = _str(a[0]);
      return s.substring(0, _opt(a, 1, 1).toInt().clamp(0, s.length).toInt());
    },
    'RIGHT': (a) {
      final s = _str(a[0]);
      return s.substring(s.length - _opt(a, 1, 1).toInt().clamp(0, s.length).toInt());
    },
    'MID': (a) {
      final s = _str(a[0]);
      final from = (_num(a[1]).toInt() - 1).clamp(0, s.length).toInt();
      return s.substring(from, (from + _num(a[2]).toInt()).clamp(from, s.length).toInt());
    },
    'LEN': (a) => _str(a[0]).length.toDouble(),
    'TRIM': (a) => _str(a[0]).trim().replaceAll(RegExp(r' +'), ' '),
    'UPPER': (a) => _str(a[0]).toUpperCase(),
    'LOWER': (a) => _str(a[0]).toLowerCase(),
    'PROPER': (a) => _str(a[0])
        .toLowerCase()
        .replaceAllMapped(RegExp(r'(^|[^a-z])([a-z])'), (m) => '${m[1]}${m[2]!.toUpperCase()}'),
    'FIND': (a) {
      final i = _str(a[1]).indexOf(_str(a[0]), _opt(a, 2, 1).toInt() - 1);
      return i < 0 ? throw FormulaError.value : i + 1.0;
    },
    'SEARCH': (a) {
      final i = _str(a[1]).toLowerCase().indexOf(_str(a[0]).toLowerCase(), _opt(a, 2, 1).toInt() - 1);
      return i < 0 ? throw FormulaError.value : i + 1.0;
    },
    'SUBSTITUTE': (a) {
      final from = _str(a[1]);
      if (from.isEmpty) return _str(a[0]);
      if (a.length < 4) return _str(a[0]).replaceAll(from, _str(a[2]));
      var left = _num(a[3]).toInt();
      return _str(a[0]).replaceAllMapped(from, (m) => --left == 0 ? _str(a[2]) : m[0]!);
    },
    'REPLACE': (a) {
      final s = _str(a[0]);
      final from = (_num(a[1]).toInt() - 1).clamp(0, s.length).toInt();
      return s.replaceRange(from, (from + _num(a[2]).toInt()).clamp(from, s.length).toInt(), _str(a[3]));
    },
    'REPT': (a) => _str(a[0]) * math.max(0, _num(a[1]).toInt()),
    'EXACT': (a) => _str(a[0]) == _str(a[1]),
    'CHAR': (a) => String.fromCharCode(_num(a[0]).toInt()),
    'CODE': (a) => _str(a[0]).codeUnitAt(0).toDouble(),
    'VALUE': (a) => _num(a[0]),
    'TEXT': (a) => formatPattern(_num(a[0]), _str(a[1])),
    // Dates
    'TODAY': (a) => dateToSerial(DateTime.now()).floorToDouble(),
    'NOW': (a) => dateToSerial(DateTime.now()),
    'DATE': (a) => dateToSerial(DateTime.utc(_num(a[0]).toInt(), _num(a[1]).toInt(), _num(a[2]).toInt())),
    'TIME': (a) => (_num(a[0]) * 3600 + _num(a[1]) * 60 + _num(a[2])) / 86400,
    'YEAR': (a) => _date(a[0]).year.toDouble(),
    'MONTH': (a) => _date(a[0]).month.toDouble(),
    'DAY': (a) => _date(a[0]).day.toDouble(),
    'HOUR': (a) => _date(a[0]).hour.toDouble(),
    'MINUTE': (a) => _date(a[0]).minute.toDouble(),
    'SECOND': (a) => _date(a[0]).second.toDouble(),
    'WEEKDAY': (a) {
      final w = _date(a[0]).weekday; // Monday is 1.
      return (_opt(a, 1, 1).toInt() == 2 ? w : w % 7 + 1).toDouble();
    },
    'DAYS': (a) => _num(a[0]).floorToDouble() - _num(a[1]).floorToDouble(),
    'EDATE': (a) => dateToSerial(_addMonths(_date(a[0]), _num(a[1]).toInt())),
    'EOMONTH': (a) {
      final d = _date(a[0]);
      return dateToSerial(DateTime.utc(d.year, d.month + _num(a[1]).toInt() + 1, 0));
    },
    'DATEDIF': (a) {
      final s = _date(a[0]);
      final e = _date(a[1]);
      if (e.isBefore(s)) throw FormulaError.num;
      final months = (e.year - s.year) * 12 + e.month - s.month - (e.day < s.day ? 1 : 0);
      switch (_str(a[2]).toUpperCase()) {
        case 'Y':
          return (months ~/ 12).toDouble();
        case 'M':
          return months.toDouble();
        case 'D':
          return e.difference(s).inDays.toDouble();
        default:
          throw FormulaError.num;
      }
    },
    'NETWORKDAYS': (a) {
      var d = _date(a[0]);
      final e = _date(a[1]);
      final off = a.length > 2 ? _nums([a[2]]).map((x) => x.floor()).toSet() : <int>{};
      var count = 0;
      while (!d.isAfter(e)) {
        if (d.weekday < 6 && !off.contains(dateToSerial(d).floor())) count++;
        d = d.add(const Duration(days: 1));
      }
      return count.toDouble();
    },
    // Finance
    'PMT': (a) => _pmt(_num(a[0]), _num(a[1]), _num(a[2]), _opt(a, 3, 0), _opt(a, 4, 0)),
    'FV': (a) {
      final r = _num(a[0]), n = _num(a[1]), p = _num(a[2]), pv = _opt(a, 3, 0), t = _opt(a, 4, 0);
      if (r == 0) return -(pv + p * n);
      final f = math.pow(1 + r, n).toDouble();
      return -(pv * f + p * (1 + r * t) * (f - 1) / r);
    },
    'PV': (a) {
      final r = _num(a[0]), n = _num(a[1]), p = _num(a[2]), fv = _opt(a, 3, 0), t = _opt(a, 4, 0);
      if (r == 0) return -(fv + p * n);
      final f = math.pow(1 + r, n).toDouble();
      return -(fv + p * (1 + r * t) * (f - 1) / r) / f;
    },
    'NPER': (a) {
      final r = _num(a[0]), p = _num(a[1]), pv = _num(a[2]), fv = _opt(a, 3, 0);
      if (r == 0) return -(pv + fv) / p;
      return math.log((p - fv * r) / (p + pv * r)) / math.log(1 + r);
    },
    'NPV': (a) {
      final r = _num(a[0]);
      final v = _nums(a.skip(1));
      var total = 0.0;
      for (var i = 0; i < v.length; i++) {
        total += v[i] / math.pow(1 + r, i + 1);
      }
      return total;
    },
    'IRR': (a) {
      final v = _nums([a[0]]);
      double npv(double r) {
        var t = 0.0;
        for (var i = 0; i < v.length; i++) {
          t += v[i] / math.pow(1 + r, i);
        }
        return t;
      }

      var lo = -0.99, hi = 10.0;
      if (npv(lo) * npv(hi) > 0) throw FormulaError.num;
      for (var i = 0; i < 200; i++) {
        final mid = (lo + hi) / 2;
        if (npv(lo) * npv(mid) <= 0) {
          hi = mid;
        } else {
          lo = mid;
        }
      }
      return (lo + hi) / 2;
    },
  };

  static List<String> get functionNames => ({
        ..._functions.keys,
        'IF', 'IFS', 'IFERROR', 'IFNA', 'ISERROR', 'CHOOSE', 'SWITCH', 'ROW', 'COLUMN'
      }.toList()
        ..sort());
}

// ------------------------------------------------------- reference rewriting

final _refToken = RegExp(
    r"""("(?:[^"]|"")*")|((?:'(?:[^']|'')+'|[A-Za-z_][\w.]*)!)?(?<![\w.$])(\$?)([A-Za-z]{1,3})(\$?)(\d{1,7})(?![\w(!])""");

/// Rewrites every cell reference in [formula]. [map] receives the zero-based
/// row and column plus the sheet it points to and returns the new position,
/// or null when the target no longer exists.
String mapReferences(String formula, String ownSheet,
    CellPos? Function(int row, int col, bool absRow, bool absCol, String sheet) map) {
  if (!formula.startsWith('=')) return formula;
  var lastSheet = ownSheet;
  var lastEnd = -1;
  return formula.replaceAllMapped(_refToken, (m) {
    if (m[1] != null) return m[0]!;
    final prefix = m[2];
    final continues = lastEnd >= 0 && m.start == lastEnd + 1 && formula[lastEnd] == ':';
    if (prefix != null) {
      var s = prefix.substring(0, prefix.length - 1);
      if (s.startsWith("'")) s = s.substring(1, s.length - 1).replaceAll("''", "'");
      lastSheet = s;
    } else if (!continues) {
      lastSheet = ownSheet;
    }
    lastEnd = m.end;
    final to = map(int.parse(m[6]!) - 1, columnIndex(m[4]!), m[5] == r'$', m[3] == r'$', lastSheet);
    if (to == null || to.row < 0 || to.col < 0) return '${prefix ?? ''}#REF!';
    return '${prefix ?? ''}${m[3]}${columnName(to.col)}${m[5]}${to.row + 1}';
  });
}

/// Moves relative references, as when a formula is copied or filled.
String shiftFormula(String raw, int dr, int dc) => mapReferences(raw, '',
    (r, c, absR, absC, _) => CellPos(absR ? r : r + dr, absC ? c : c + dc));

/// Structural edits. A positive [count] inserts before [at]; negative deletes.
class SheetOps {
  static void shift(SheetContent content, SheetTab tab, {required bool rows, required int at, required int count}) {
    final removed = count < 0 ? -count : 0;
    int? move(int i) {
      if (i < at) return i;
      if (removed > 0 && i < at + removed) return null;
      return i + count;
    }

    CellRange? moveRange(CellRange g) {
      var a = rows ? g.top : g.left;
      var b = rows ? g.bottom : g.right;
      if (count > 0) {
        if (a >= at) a += count;
        if (b >= at) b += count;
      } else {
        if (a >= at && b < at + removed) return null;
        if (a >= at) a = math.max(at, a - removed);
        if (b >= at) b = math.max(at - 1, b - removed);
      }
      if (b < a) return null;
      return rows ? CellRange(a, g.left, b, g.right) : CellRange(g.top, a, g.bottom, b);
    }

    final old = Map<int, Cell>.from(tab.cells);
    tab.cells.clear();
    old.forEach((k, v) {
      final p = CellPos.fromKey(k);
      final to = move(rows ? p.row : p.col);
      if (to == null) return;
      tab.cells[(rows ? CellPos(to, p.col) : CellPos(p.row, to)).key] = v;
    });
    // Ranges must shrink rather than break, so rewrite them before single refs.
    for (final t in content.tabs) {
      for (final k in t.cells.keys.toList()) {
        final cell = t.cells[k]!;
        if (!cell.isFormula) continue;
        t.cells[k] = Cell(_rewrite(cell.raw, t.name, tab.name, move, moveRange, rows), cell.style);
      }
    }
    final sizes = rows ? tab.rowHeights : tab.colWidths;
    final oldSizes = Map<int, double>.from(sizes);
    sizes.clear();
    oldSizes.forEach((i, v) {
      final to = move(i);
      if (to != null) sizes[to] = v;
    });
    if (rows) {
      final hidden = tab.hiddenRows.toList();
      tab.hiddenRows.clear();
      tab.hiddenRows.addAll(hidden.map(move).whereType<int>());
      tab.rowCount = math.max(1, tab.rowCount + count);
    } else {
      final hidden = tab.hiddenCols.toList();
      tab.hiddenCols.clear();
      tab.hiddenCols.addAll(hidden.map(move).whereType<int>());
      tab.colCount = math.max(1, tab.colCount + count);
    }
    final merges = tab.merges.map(moveRange).whereType<CellRange>().where((m) => !m.isSingle).toList();
    tab.merges
      ..clear()
      ..addAll(merges);
    void moveAll<T>(List<T> list, CellRange Function(T) get, void Function(T, CellRange) set) {
      list.removeWhere((x) {
        final r = moveRange(get(x));
        if (r == null) return true;
        set(x, r);
        return false;
      });
    }

    moveAll(tab.charts, (x) => x.range, (x, r) => x.range = r);
    moveAll(tab.condRules, (x) => x.range, (x, r) => x.range = r);
    moveAll(tab.listRules, (x) => x.range, (x, r) => x.range = r);
  }

  static final _rangeToken = RegExp(
      r"""("(?:[^"]|"")*")|((?:'(?:[^']|'')+'|[A-Za-z_][\w.]*)!)?(?<![\w.$])(\$?)([A-Za-z]{1,3})(\$?)(\d{1,7})(?::(\$?)([A-Za-z]{1,3})(\$?)(\d{1,7}))?(?![\w(!])""");

  static String _rewrite(String raw, String own, String edited, int? Function(int) move,
      CellRange? Function(CellRange) moveRange, bool rows) {
    return raw.replaceAllMapped(_rangeToken, (m) {
      if (m[1] != null) return m[0]!;
      var sheet = own;
      final prefix = m[2] ?? '';
      if (prefix.isNotEmpty) {
        sheet = prefix.substring(0, prefix.length - 1);
        if (sheet.startsWith("'")) sheet = sheet.substring(1, sheet.length - 1).replaceAll("''", "'");
      }
      if (sheet.toLowerCase() != edited.toLowerCase()) return m[0]!;
      final r1 = int.parse(m[6]!) - 1;
      final c1 = columnIndex(m[4]!);
      if (m[8] == null) {
        final to = move(rows ? r1 : c1);
        if (to == null) return '$prefix#REF!';
        return '$prefix${m[3]}${columnName(rows ? c1 : to)}${m[5]}${(rows ? to : r1) + 1}';
      }
      final g = moveRange(CellRange.between(CellPos(r1, c1), CellPos(int.parse(m[10]!) - 1, columnIndex(m[8]!))));
      if (g == null) return '$prefix#REF!';
      return '$prefix${m[3]}${columnName(g.left)}${m[5]}${g.top + 1}'
          ':${m[7]}${columnName(g.right)}${m[9]}${g.bottom + 1}';
    });
  }

  /// Moves a block of cells, as cut and paste does. Formulas anywhere that
  /// point into the block keep pointing at the moved cells.
  static void move(SheetContent content, SheetTab tab, CellRange from, int dr, int dc) {
    if (dr == 0 && dc == 0) return;
    bool inside(CellRange g) => g.top >= from.top && g.left >= from.left && g.bottom <= from.bottom && g.right <= from.right;
    CellRange by(CellRange g) => CellRange(g.top + dr, g.left + dc, g.bottom + dr, g.right + dc);
    final to = by(from);
    final block = <CellPos, Cell>{};
    for (final k in tab.cells.keys.toList()) {
      final p = CellPos.fromKey(k);
      if (from.contains(p.row, p.col)) {
        block[p] = tab.cells.remove(k)!;
      } else if (to.contains(p.row, p.col)) {
        tab.cells.remove(k);
      }
    }
    block.forEach((p, cell) => tab.put(p.row + dr, p.col + dc, cell));
    final merges = [for (final m in tab.merges) if (inside(m)) by(m) else if (!m.overlaps(to)) m];
    tab.merges
      ..clear()
      ..addAll(merges);
    for (final r in tab.condRules) {
      if (inside(r.range)) r.range = by(r.range);
    }
    for (final r in tab.listRules) {
      if (inside(r.range)) r.range = by(r.range);
    }
    for (final t in content.tabs) {
      for (final k in t.cells.keys.toList()) {
        final cell = t.cells[k]!;
        if (!cell.isFormula) continue;
        final next = cell.raw.replaceAllMapped(_rangeToken, (m) {
          if (m[1] != null) return m[0]!;
          var sheet = t.name;
          final prefix = m[2] ?? '';
          if (prefix.isNotEmpty) {
            sheet = prefix.substring(0, prefix.length - 1);
            if (sheet.startsWith("'")) sheet = sheet.substring(1, sheet.length - 1).replaceAll("''", "'");
          }
          if (sheet.toLowerCase() != tab.name.toLowerCase()) return m[0]!;
          final a = CellPos(int.parse(m[6]!) - 1, columnIndex(m[4]!));
          final b = m[8] == null ? a : CellPos(int.parse(m[10]!) - 1, columnIndex(m[8]!));
          if (!inside(CellRange.between(a, b))) return m[0]!;
          final start = '$prefix${m[3]}${columnName(a.col + dc)}${m[5]}${a.row + dr + 1}';
          return m[8] == null ? start : '$start:${m[7]}${columnName(b.col + dc)}${m[9]}${b.row + dr + 1}';
        });
        if (next != cell.raw) t.cells[k] = Cell(next, cell.style);
      }
    }
  }

  /// Updates formulas in every tab after a sheet is renamed.
  static void renameTab(SheetContent content, SheetTab tab, String name) {
    final old = tab.name;
    tab.name = name;
    final quoted = RegExp(r'^[A-Za-z_]\w*$').hasMatch(name) ? '$name!' : "'${name.replaceAll("'", "''")}'!";
    for (final t in content.tabs) {
      for (final k in t.cells.keys.toList()) {
        final cell = t.cells[k]!;
        if (!cell.isFormula || !cell.raw.contains('!')) continue;
        final next = cell.raw.replaceAllMapped(_rangeToken, (m) {
          if (m[1] != null || m[2] == null) return m[0]!;
          var s = m[2]!.substring(0, m[2]!.length - 1);
          if (s.startsWith("'")) s = s.substring(1, s.length - 1).replaceAll("''", "'");
          if (s.toLowerCase() != old.toLowerCase()) return m[0]!;
          return quoted + m[0]!.substring(m[2]!.length);
        });
        t.cells[k] = Cell(next, cell.style);
      }
    }
  }

  /// Sorts whole rows of [range] by one column, moving relative references.
  static void sort(SheetTab tab, SheetEngine engine, CellRange range, int column, {required bool ascending, required bool header}) {
    final first = range.top + (header ? 1 : 0);
    final order = [for (var r = first; r <= range.bottom; r++) r];
    final keys = {for (final r in order) r: engine.value(tab, r, column)};
    order.sort((a, b) {
      final x = keys[a];
      final y = keys[b];
      if (x == null || y == null) return x == y ? a.compareTo(b) : (x == null ? 1 : -1); // Blanks last.
      final sx = x is FormulaError ? x.code : x;
      final sy = y is FormulaError ? y.code : y;
      final c = SheetEngine.compareValues(sx, sy);
      return c == 0 ? a.compareTo(b) : (ascending ? c : -c);
    });
    final moved = <(int, int, Cell?)>[];
    for (var i = 0; i < order.length; i++) {
      for (var c = range.left; c <= range.right; c++) {
        final cell = tab.cell(order[i], c);
        moved.add((first + i, c, cell == null ? null : Cell(shiftFormula(cell.raw, first + i - order[i], 0), cell.style)));
      }
    }
    for (final (r, c, cell) in moved) {
      tab.put(r, c, cell ?? const Cell(''));
    }
  }
}
