/// Finds what changed between two versions of a file, in terms people use:
/// paragraphs, cells and slides instead of lines of JSON.
library;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'formula.dart';
import 'models.dart';
import 'rich_text.dart';

enum ChangeKind { added, removed, changed, moved }

enum PartKind { same, added, removed }

typedef TextPart = ({PartKind kind, String text});

class Change {
  Change(this.kind, this.place, {this.text = const [], this.details = const []});
  final ChangeKind kind;

  /// Where it is, such as "Heading 1" or "Budget, B4".
  final String place;
  final List<TextPart> text;

  /// Changes other than to the text, such as "Bold on".
  final List<String> details;
}

class VersionDiff {
  VersionDiff(this.changes);
  final List<Change> changes;

  String get summary {
    if (changes.isEmpty) return 'No visible changes';
    if (changes.length == 1) return '${changes.first.place} ${changes.first.kind.name}';
    return [
      for (final k in ChangeKind.values)
        if (changes.where((c) => c.kind == k).length case final n when n > 0) '$n ${k.name}'
    ].join(', ');
  }

  factory VersionDiff.between(FileKind kind, Map<String, dynamic> before, Map<String, dynamic> after, {String? oldTitle, String? newTitle}) => VersionDiff([
        if (oldTitle != null && newTitle != null && oldTitle != newTitle)
          Change(ChangeKind.changed, 'File name', text: _swap(oldTitle, newTitle)),
        ...switch (kind) {
          FileKind.document => _documents(DocContent.fromJson(before), DocContent.fromJson(after)),
          FileKind.spreadsheet => _sheets(SheetContent.fromJson(before), SheetContent.fromJson(after)),
          FileKind.presentation => _decks(DeckContent.fromJson(before), DeckContent.fromJson(after)),
        },
      ]);
}

// ----------------------------------------------------------------- sequences

/// Pairs of equal items, in order, that both lists have in common.
List<(int, int)> commonItems(List<String> a, List<String> b) {
  var start = 0;
  while (start < a.length && start < b.length && a[start] == b[start]) {
    start++;
  }
  var endA = a.length, endB = b.length;
  while (endA > start && endB > start && a[endA - 1] == b[endB - 1]) {
    endA--;
    endB--;
  }
  final n = endA - start, m = endB - start;
  final out = [for (var i = 0; i < start; i++) (i, i)];
  if (n * m > 4000000) {
    // Too much to compare item by item: first line up what occurs only once.
    final only = _once(a, start, endA), there = _once(b, start, endB);
    final ids = [for (var i = start; i < endA; i++) if (only.contains(a[i]) && there.contains(a[i])) a[i]];
    final other = [for (var j = start; j < endB; j++) if (only.contains(b[j]) && there.contains(b[j])) b[j]];
    final moved = _moved(ids, other);
    final to = {for (var j = start; j < endB; j++) if (there.contains(b[j])) b[j]: j};
    final anchors = [for (var i = start; i < endA; i++) if (only.contains(a[i]) && there.contains(a[i]) && !moved.contains(a[i])) (i, to[a[i]]!)];
    var i = start, j = start;
    // With nothing to hold on to, the text counts as replaced.
    for (final (x, y) in anchors.isEmpty ? const <(int, int)>[] : [...anchors, (endA, endB)]) {
      for (final (p, q) in commonItems(a.sublist(i, x), b.sublist(j, y))) {
        out.add((i + p, j + q));
      }
      if (x < endA) out.add((x, y));
      i = x + 1;
      j = y + 1;
    }
  } else if (n > 0 && m > 0) {
    final w = m + 1;
    final best = Int32List((n + 1) * w);
    for (var i = n - 1; i >= 0; i--) {
      for (var j = m - 1; j >= 0; j--) {
        best[i * w + j] = a[start + i] == b[start + j] ? best[(i + 1) * w + j + 1] + 1 : max(best[(i + 1) * w + j], best[i * w + j + 1]);
      }
    }
    var i = 0, j = 0;
    while (i < n && j < m) {
      if (a[start + i] == b[start + j]) {
        out.add((start + i++, start + j++));
      } else if (best[(i + 1) * w + j] >= best[i * w + j + 1]) {
        i++;
      } else {
        j++;
      }
    }
  }
  for (var i = 0; i < a.length - endA; i++) {
    out.add((endA + i, endB + i));
  }
  return out;
}

/// Items that occur exactly once in part of a list.
Set<String> _once(List<String> list, int from, int to) {
  final seen = <String>{}, twice = <String>{};
  for (var i = from; i < to; i++) {
    if (!seen.add(list[i])) twice.add(list[i]);
  }
  return seen.difference(twice);
}

final _words = RegExp(r'[\p{L}\p{N}_]+|\s+|.', unicode: true, dotAll: true);

/// Word by word difference of two texts.
List<TextPart> compareText(String before, String after) {
  if (before == after) return [if (after.isNotEmpty) (kind: PartKind.same, text: after)];
  List<String> split(String s) => [for (final m in _words.allMatches(s)) m[0]!];
  final a = split(before), b = split(after);
  final out = <TextPart>[];
  void add(PartKind k, String s) {
    if (s.isEmpty) return;
    if (out.isNotEmpty && out.last.kind == k) {
      out[out.length - 1] = (kind: k, text: out.last.text + s);
    } else {
      out.add((kind: k, text: s));
    }
  }

  var i = 0, j = 0;
  for (final (x, y) in [...commonItems(a, b), (a.length, b.length)]) {
    add(PartKind.removed, a.sublist(i, x).join());
    add(PartKind.added, b.sublist(j, y).join());
    if (x < a.length) add(PartKind.same, a[x]);
    i = x + 1;
    j = y + 1;
  }
  return out;
}

List<TextPart> _swap(String before, String after) => [
      if (before.isNotEmpty) (kind: PartKind.removed, text: before),
      if (after.isNotEmpty) (kind: PartKind.added, text: after),
    ];
List<TextPart> _all(PartKind k, String s) => [if (s.isNotEmpty) (kind: k, text: s)];

/// Ids that were moved: the ones outside the longest run still in order.
Set<String> _moved(List<String> before, List<String> after) {
  final was = {for (final (i, id) in before.indexed) id: i};
  final ids = [for (final id in after) if (was.containsKey(id)) id];
  final tails = <int>[]; // Index in [ids] of the smallest end of each length.
  final from = List.filled(ids.length, -1);
  for (var i = 0; i < ids.length; i++) {
    final v = was[ids[i]]!;
    var lo = 0, hi = tails.length;
    while (lo < hi) {
      final mid = (lo + hi) ~/ 2;
      was[ids[tails[mid]]]! < v ? lo = mid + 1 : hi = mid;
    }
    if (lo > 0) from[i] = tails[lo - 1];
    lo == tails.length ? tails.add(i) : tails[lo] = i;
  }
  final still = <String>{};
  for (var i = tails.isEmpty ? -1 : tails.last; i >= 0; i = from[i]) {
    still.add(ids[i]);
  }
  return ids.toSet().difference(still);
}

/// Walks the new list, with removed items where they used to be.
void _walk<T>(List<T> before, List<T> after, String Function(T) id, void Function(T? old, T? now, bool moved) visit) {
  final a = {for (final x in before) id(x): x};
  final b = {for (final x in after) id(x)};
  final moved = _moved([for (final x in before) id(x)], [for (final x in after) id(x)]);
  final gone = <String, List<T>>{};
  var anchor = '';
  for (final x in before) {
    b.contains(id(x)) ? anchor = id(x) : (gone[anchor] ??= []).add(x);
  }
  void flush(String key) {
    for (final x in gone[key] ?? <T>[]) {
      visit(x, null, false);
    }
  }

  flush('');
  for (final x in after) {
    visit(a[id(x)], x, moved.contains(id(x)));
    flush(id(x));
  }
}

// ---------------------------------------------------------------- properties

/// Says how the named properties differ. A label ending in "*" has a value
/// that means little to a reader, so only the fact that it changed is told.
List<String> _properties(Map<String, dynamic> a, Map<String, dynamic> b, Map<String, String> labels) {
  String show(dynamic v) => v == null || v == '' ? 'none' : v is double ? (v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(2)) : '$v';
  final out = <String>[];
  labels.forEach((k, label) {
    final x = a[k], y = b[k];
    if (x == y || jsonEncode(x) == jsonEncode(y) || (x is num && y is num && x == y)) return;
    if (label.endsWith('*')) {
      out.add('${label.substring(0, label.length - 1)} changed');
    } else if (x is bool || y is bool) {
      out.add('$label ${y == true ? 'on' : 'off'}');
    } else {
      out.add('$label: ${show(x)} \u2192 ${show(y)}');
    }
  });
  return out.toSet().toList();
}

// ----------------------------------------------------------------- documents

const _attrLabels = {
  'b': 'Bold', 'i': 'Italic', 'u': 'Underline', 's': 'Strikethrough', 'sc': 'Superscript or subscript*', //
  'c': 'Text colour*', 'h': 'Highlight*', 'z': 'Text size', 'f': 'Font', 'l': 'Link',
};

/// Formatting changes of the text that both versions share.
List<String> _formatting(RichContent a, RichContent b, List<TextPart> parts) {
  List<TextAttrs> spread(RichContent c) => [for (final r in c.runs) ...List.filled(r.text.length, r.attrs)];
  final x = spread(a), y = spread(b);
  final out = <String>{};
  var i = 0, j = 0;
  TextAttrs? lastA, lastB;
  for (final p in parts) {
    if (p.kind == PartKind.same) {
      for (var k = 0; k < p.text.length; k++) {
        final s = x[i + k], t = y[j + k];
        if (identical(s, lastA) && identical(t, lastB)) continue;
        lastA = s;
        lastB = t;
        if (s != t) out.addAll(_properties(s.toJson(), t.toJson(), _attrLabels));
      }
    }
    if (p.kind != PartKind.added) i += p.text.length;
    if (p.kind != PartKind.removed) j += p.text.length;
  }
  return out.toList();
}

List<Change> _documents(DocContent a, DocContent b) {
  final out = <Change>[];
  final setup = _properties(a.toJson(), b.toJson(), const {
    'paper': 'Paper', 'landscape': 'Landscape', 'margin': 'Margin', 'header': 'Header', 'footer': 'Footer', //
    'pageNumbers': 'Page numbers', 'lineSpacing': 'Line spacing', 'font': 'Font',
  });
  if (setup.isNotEmpty) out.add(Change(ChangeKind.changed, 'Page setup', details: setup));
  String place(DocBlock b) => switch (b.type) {
        BlockType.paragraph => b.text.isEmpty ? 'Empty line' : 'Paragraph',
        BlockType.bullet || BlockType.number => 'List item',
        BlockType.check => 'Checklist item',
        final t => t.label,
      };
  _walk(a.blocks, b.blocks, (x) => x.id, (old, now, moved) {
    if (old == null) return out.add(Change(ChangeKind.added, place(now!), text: _all(PartKind.added, now.plain)));
    if (now == null) return out.add(Change(ChangeKind.removed, place(old), text: _all(PartKind.removed, old.plain)));
    final details = [
      if (moved) 'Moved',
      if (old.type != now.type) 'Style: ${old.type.label} \u2192 ${now.type.label}',
      ..._properties(old.toJson(), now.toJson(), const {
        'align': 'Alignment', 'indent': 'Indent', 'checked': 'Ticked', 'asset': 'Picture*', 'width': 'Picture size*', 'link': 'Spreadsheet source*', //
      }),
    ];
    final open = old.comments.length, closed = old.comments.where((c) => c.resolved).length;
    if (now.comments.length != open) details.add(now.comments.length > open ? 'Comment added' : 'Comment deleted');
    if (now.comments.length == open && now.comments.where((c) => c.resolved).length != closed) details.add('Comment resolved or reopened');
    if (old.type == BlockType.table && now.type == BlockType.table) {
      final before = out.length;
      _docTable(old.rows ?? const [], now.rows ?? const [], out);
      if (details.isNotEmpty) out.insert(before, Change(moved ? ChangeKind.moved : ChangeKind.changed, 'Table', details: details));
      return;
    }
    final parts = compareText(old.plain, now.plain);
    details.addAll(_formatting(old.text, now.text, parts));
    final edited = old.plain != now.plain;
    if (!edited && details.isEmpty) return;
    out.add(Change(moved && !edited && details.length == 1 ? ChangeKind.moved : ChangeKind.changed, place(now.plain.isEmpty ? old : now), text: parts, details: details));
  });
  return out;
}

void _docTable(List<List<RichContent>> a, List<List<RichContent>> b, List<Change> out) {
  String line(List<RichContent> r) => r.map((c) => c.text).join(' | ');
  final wide = a.isEmpty || b.isEmpty || a.first.length == b.first.length;
  if (!wide) {
    out.add(Change(ChangeKind.changed, 'Table', text: compareText(a.map(line).join('\n'), b.map(line).join('\n')), details: ['Columns: ${a.first.length} \u2192 ${b.first.length}']));
    return;
  }
  final (pairs, gone, fresh) = _alignLines(a.map(line).toList(), b.map(line).toList());
  for (final (i, j) in pairs) {
    for (var c = 0; c < b[j].length; c++) {
      final x = a[i][c], y = b[j][c];
      final parts = compareText(x.text, y.text);
      final details = _formatting(x, y, parts);
      if (x.text != y.text || details.isNotEmpty) out.add(Change(ChangeKind.changed, 'Table, row ${j + 1}, column ${c + 1}', text: parts, details: details));
    }
  }
  for (final j in fresh) {
    out.add(Change(ChangeKind.added, 'Table, row ${j + 1}', text: _all(PartKind.added, line(b[j]))));
  }
  for (final i in gone) {
    out.add(Change(ChangeKind.removed, 'Table, row ${i + 1}', text: _all(PartKind.removed, line(a[i]))));
  }
}

/// Matches lines of a table: equal ones first, then what lies between them.
(List<(int, int)>, List<int>, List<int>) _alignLines(List<String> a, List<String> b) {
  final pairs = <(int, int)>[];
  final gone = <int>[], fresh = <int>[];
  var i = 0, j = 0;
  for (final (x, y) in [...commonItems(a, b), (a.length, b.length)]) {
    while (i < x && j < y) {
      pairs.add((i++, j++));
    }
    while (i < x) {
      gone.add(i++);
    }
    while (j < y) {
      fresh.add(j++);
    }
    if (x < a.length) pairs.add((x, y));
    i = x + 1;
    j = y + 1;
  }
  return (pairs, gone, fresh);
}

// -------------------------------------------------------------- spreadsheets

/// Where the rows and columns of an old sheet are in the new one.
class _Shift {
  _Shift(this.rows, this.map, this.fresh);
  static final none = _Shift(true, null, const {});

  /// Whether rows moved, or else columns.
  final bool rows;

  /// New index of each old line, null when deleted. Lines past the end move
  /// along with the last one.
  final List<int?>? map;
  final Set<int> fresh;

  int? line(int i) {
    final m = map;
    if (m == null) return i;
    if (i < m.length) return m[i];
    return i + (m.lastWhere((x) => x != null, orElse: () => null) ?? m.length - 1) - m.lastIndexWhere((x) => x != null).clamp(0, m.length);
  }

  CellPos? of(int r, int c) {
    final to = line(rows ? r : c);
    return to == null ? null : rows ? CellPos(to, c) : CellPos(r, to);
  }
}

final _anyRef = RegExp(r'\$?[A-Za-z]{1,3}\$?\d+');

_Shift _shiftOf(SheetTab a, SheetTab b) {
  int differing() {
    var n = 0;
    for (final k in {...a.cells.keys, ...b.cells.keys}) {
      if ((a.cells[k]?.raw ?? '') != (b.cells[k]?.raw ?? '')) n++;
    }
    return n;
  }

  final plain = differing();
  // A line of cells has to be off before it is worth looking for a shift.
  if (plain < 2) return _Shift.none;
  var best = _Shift.none, cost = plain;
  for (final rows in const [true, false]) {
    List<String> lines(SheetTab t) {
      final used = t.usedRange;
      final by = List.generate((rows ? used.bottom : used.right) + 1, (_) => <(int, String)>[]);
      t.cells.forEach((k, v) {
        if (v.raw.isEmpty) return;
        final p = CellPos.fromKey(k);
        by[rows ? p.row : p.col].add((rows ? p.col : p.row, v.isFormula ? v.raw.replaceAll(_anyRef, '@') : v.raw));
      });
      return [for (final l in by) (l..sort((x, y) => x.$1.compareTo(y.$1))).map((x) => '${x.$1}\u0001${x.$2}').join('\u0002')];
    }

    final x = lines(a), y = lines(b);
    final (pairs, gone, fresh) = _alignLines(x, y);
    if (gone.isEmpty && fresh.isEmpty) continue;
    final map = List<int?>.filled(x.length, null);
    for (final (i, j) in pairs) {
      map[i] = j;
    }
    final s = _Shift(rows, map, fresh.toSet());
    var n = gone.length + fresh.length;
    final seen = <int>{};
    a.cells.forEach((k, v) {
      final p = CellPos.fromKey(k);
      final to = s.of(p.row, p.col);
      if (to == null) return;
      seen.add(to.key);
      if (_follow(v.raw, a.name, {a.name.toLowerCase(): s}) != (b.cells[to.key]?.raw ?? '')) n++;
    });
    b.cells.forEach((k, v) {
      final p = CellPos.fromKey(k);
      if (v.raw.isNotEmpty && !seen.contains(k) && !s.fresh.contains(rows ? p.row : p.col)) n++;
    });
    if (n < cost) {
      cost = n;
      best = s;
    }
  }
  return best;
}

/// An old formula as it reads after rows or columns moved.
String _follow(String raw, String sheet, Map<String, _Shift> shifts) {
  if (!raw.startsWith('=') || shifts.values.every((s) => s.map == null)) return raw;
  return mapReferences(raw, sheet, (r, c, _, __, s) {
    final shift = shifts[s.toLowerCase()];
    return shift == null ? CellPos(r, c) : shift.of(r, c);
  });
}

const _styleLabels = {
  'b': 'Bold', 'i': 'Italic', 'u': 'Underline', 's': 'Strikethrough', 'w': 'Wrap text', 'c': 'Text colour*', 'bg': 'Fill colour*', //
  'a': 'Alignment', 'z': 'Text size', 'f': 'Number format', 'y': 'Currency', 'd': 'Decimals', 'o': 'Borders*',
};

List<Change> _sheets(SheetContent a, SheetContent b) {
  // Sheets have no ids: match them by name, then by what they hold.
  final match = <SheetTab, SheetTab>{};
  for (final t in b.tabs) {
    final old = a.tabs.where((x) => x.name == t.name && !match.containsValue(x)).firstOrNull;
    if (old != null) match[t] = old;
  }
  for (final t in b.tabs.where((t) => !match.containsKey(t))) {
    for (final old in a.tabs.where((x) => !match.containsValue(x))) {
      final same = t.cells.entries.where((e) => old.cells[e.key]?.raw == e.value.raw).length;
      if (same * 2 >= max(t.cells.length, old.cells.length)) {
        match[t] = old;
        break;
      }
    }
  }
  final shifts = {for (final e in match.entries) e.value.name.toLowerCase(): _shiftOf(e.value, e.key)};
  final out = <Change>[];
  String cells(SheetTab t) => '${t.cells.values.where((c) => c.raw.isNotEmpty).length} filled cells';
  for (final old in a.tabs.where((x) => !match.containsValue(x))) {
    out.add(Change(ChangeKind.removed, 'Sheet ${old.name}', details: [cells(old)]));
  }
  final order = [for (final t in b.tabs) if (match[t] != null) a.tabs.indexOf(match[t]!)];
  if ([for (var i = 1; i < order.length; i++) order[i] < order[i - 1]].contains(true)) out.add(Change(ChangeKind.moved, 'Order of sheets'));
  for (final now in b.tabs) {
    final old = match[now];
    if (old == null) {
      out.add(Change(ChangeKind.added, 'Sheet ${now.name}', details: [cells(now)]));
    } else {
      _tab(old, now, shifts, out);
    }
  }
  return out;
}

void _tab(SheetTab a, SheetTab b, Map<String, _Shift> shifts, List<Change> out) {
  final shift = shifts[a.name.toLowerCase()]!;
  final at = b.name;
  if (a.name != b.name) out.add(Change(ChangeKind.changed, 'Sheet name', text: _swap(a.name, b.name)));
  String name(int i) => shift.rows ? 'row ${i + 1}' : 'column ${columnName(i)}';
  Map<int, String> contents(SheetTab t) {
    final out = <int, List<String>>{};
    for (final k in t.cells.keys.toList()..sort()) {
      final p = CellPos.fromKey(k);
      if (t.cells[k]!.raw.isNotEmpty) (out[shift.rows ? p.row : p.col] ??= []).add(t.cells[k]!.raw);
    }
    return out.map((i, cells) => MapEntry(i, cells.join(' | ')));
  }

  final map = shift.map;
  if (map != null) {
    final oldLines = contents(a), newLines = contents(b);
    for (final j in shift.fresh.toList()..sort()) {
      out.add(Change(ChangeKind.added, '$at, ${name(j)}', text: _all(PartKind.added, newLines[j] ?? '')));
    }
    for (var i = 0; i < map.length; i++) {
      if (map[i] == null) out.add(Change(ChangeKind.removed, '$at, ${name(i)}', text: _all(PartKind.removed, oldLines[i] ?? '')));
    }
  }
  final before = <int, Cell>{};
  a.cells.forEach((k, v) {
    final p = CellPos.fromKey(k);
    final to = shift.of(p.row, p.col);
    if (to != null) before[to.key] = Cell(_follow(v.raw, a.name, shifts), v.style);
  });
  final styled = <String, List<CellPos>>{};
  for (final k in {...before.keys, ...b.cells.keys}.toList()..sort()) {
    final p = CellPos.fromKey(k);
    if (shift.fresh.contains(shift.rows ? p.row : p.col)) continue;
    final x = before[k], y = b.cells[k];
    final was = x?.raw ?? '', now = y?.raw ?? '';
    if (was != now) {
      final kind = was.isEmpty ? ChangeKind.added : now.isEmpty ? ChangeKind.removed : ChangeKind.changed;
      out.add(Change(kind, '$at, ${CellRange.between(p, p).label}', text: _swap(was, now)));
    }
    final look = _properties((x?.style ?? CellStyle.plain).toJson(), (y?.style ?? CellStyle.plain).toJson(), _styleLabels);
    if (look.isNotEmpty) (styled[look.join('\n')] ??= []).add(p);
  }
  styled.forEach((look, cells) {
    final box = cells.map((p) => CellRange.between(p, p)).reduce((m, r) => CellRange(min(m.top, r.top), min(m.left, r.left), max(m.bottom, r.bottom), max(m.right, r.right)));
    final full = box.rowCount * box.colCount == cells.length;
    out.add(Change(ChangeKind.changed, full ? '$at, ${box.label}' : '$at, ${cells.length} cells in ${box.label}', details: look.split('\n')));
  });
  _walk(a.charts, b.charts, (c) => c.id, (old, now, _) {
    final c = now ?? old!;
    final place = c.title.isEmpty ? '$at, chart' : '$at, chart ${c.title}';
    if (old == null) return out.add(Change(ChangeKind.added, place));
    if (now == null) return out.add(Change(ChangeKind.removed, place));
    final x = old.toJson()..['range'] = old.range.label, y = now.toJson()..['range'] = now.range.label;
    final d = [
      ..._properties(x, y, {'type': 'Type', 'title': 'Title', if (map == null) 'range': 'Cells'}),
      if (old.x != now.x || old.y != now.y || old.w != now.w || old.h != now.h) 'Moved or resized',
    ];
    if (d.isNotEmpty) out.add(Change(ChangeKind.changed, place, details: d));
  });
  // Sizes and ranges shift by themselves when lines are added.
  final layout = _properties(a.toJson(), b.toJson(), {
    if (map == null) ...const {
      'widths': 'Column widths*', 'heights': 'Row heights*', 'hidden': 'Hidden rows*', 'hiddenCols': 'Hidden columns*', //
      'merges': 'Merged cells*', 'cond': 'Highlight rules*', 'lists': 'Drop-down lists*',
    },
    'freezeRows': 'Frozen rows',
    'freezeCols': 'Frozen columns',
  });
  if (layout.isNotEmpty) out.add(Change(ChangeKind.changed, 'Sheet $at', details: layout));
}

// ------------------------------------------------------------- presentations

String _elementName(SlideElement e) => switch (e.type) {
      ElementType.text => e.placeholder.isEmpty || e.placeholder == 'Type here' ? 'text box' : e.placeholder.toLowerCase(),
      ElementType.shape => '${e.shape.label.toLowerCase()} shape',
      ElementType.image => 'picture',
      ElementType.chart => 'chart',
      ElementType.table => 'table',
    };

String _elementText(SlideElement e) => switch (e.type) {
      ElementType.table => (e.rows ?? const []).map((r) => r.join(' | ')).join('\n'),
      ElementType.chart => [if (e.chart!.title.isNotEmpty) e.chart!.title, ...e.chart!.toGrid().map((r) => r.join(' | '))].join('\n'),
      _ => e.text,
    };

List<Change> _decks(DeckContent a, DeckContent b) {
  final out = <Change>[];
  if (a.themeId != b.themeId) {
    out.add(Change(ChangeKind.changed, 'Theme', text: _swap(a.theme.label, b.theme.label)));
    // Colours that only follow the theme are not changes of their own.
    a.applyTheme(b.themeId);
  }
  String words(Slide s) => s.elements.map(_elementText).where((t) => t.isNotEmpty).join('\n');
  _walk(a.slides, b.slides, (s) => s.id, (old, now, moved) {
    final place = 'Slide ${(now == null ? a.slides.indexOf(old!) : b.slides.indexOf(now)) + 1}';
    if (old == null) return out.add(Change(ChangeKind.added, place, text: _all(PartKind.added, words(now!))));
    if (now == null) return out.add(Change(ChangeKind.removed, place, text: _all(PartKind.removed, words(old))));
    if (moved) out.add(Change(ChangeKind.moved, place, details: ['Was slide ${a.slides.indexOf(old) + 1}']));
    final d = _properties(old.toJson(), now.toJson(), const {
      'background': 'Background*', 'background2': 'Background*', 'transition': 'Transition', 'hidden': 'Skipped when presenting', //
    });
    if (_moved([for (final e in old.elements) e.id], [for (final e in now.elements) e.id]).isNotEmpty) d.add('Order of items changed');
    if (d.isNotEmpty) out.add(Change(ChangeKind.changed, place, details: d));
    if (old.notes != now.notes) out.add(Change(ChangeKind.changed, '$place, notes', text: compareText(old.notes, now.notes)));
    _walk(old.elements, now.elements, (e) => e.id, (x, y, _) {
      final at = '$place, ${_elementName(y ?? x!)}';
      if (x == null) return out.add(Change(ChangeKind.added, at, text: _all(PartKind.added, _elementText(y!))));
      if (y == null) return out.add(Change(ChangeKind.removed, at, text: _all(PartKind.removed, _elementText(x))));
      final was = _elementText(x), text = _elementText(y);
      final details = [
        if (x.x != y.x || x.y != y.y) 'Moved',
        if (x.w != y.w || x.h != y.h) 'Resized',
        ..._properties(x.toJson(), y.toJson(), const {
          'rotation': 'Rotation', 'size': 'Text size', 'color': 'Text colour*', 'bold': 'Bold', 'italic': 'Italic', 'underline': 'Underline', //
          'align': 'Alignment', 'vAlign': 'Text position', 'bullets': 'Bullets', 'shape': 'Shape', 'fill': 'Fill colour*', 'stroke': 'Outline*',
          'strokeWidth': 'Outline width', 'opacity': 'Transparency*', 'asset': 'Picture*', 'link': 'Spreadsheet source*',
        }),
        if (x.chart != null && y.chart != null && x.chart!.type != y.chart!.type) 'Type: ${x.chart!.type.label} \u2192 ${y.chart!.type.label}',
      ];
      if (was != text || details.isNotEmpty) out.add(Change(ChangeKind.changed, at, text: compareText(was, text), details: details));
    });
  });
  return out;
}
