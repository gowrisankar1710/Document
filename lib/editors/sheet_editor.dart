import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show PathMetric;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';

import '../core/autofill.dart';
import '../core/formula.dart';
import '../core/models.dart';
import '../core/store.dart';
import '../core/text_formats.dart';
import '../ui/actions.dart';
import '../ui/history.dart';
import '../ui/kit.dart';
import '../ui/render.dart';

const _rowHeader = 44.0;
const _colHeader = 28.0;

/// What the pointer is dragging.
enum _Drag { none, cells, rows, cols, rowSize, colSize, move, fill, reference }


/// Running positions of rows and columns, and lookups from a position.
class _Axis {
  _Axis(int count, double Function(int) size) {
    var p = 0.0;
    starts.add(0);
    for (var i = 0; i < count; i++) {
      p += size(i);
      starts.add(p);
    }
  }
  final List<double> starts = [];
  int get count => starts.length - 1;
  double get total => starts.last;
  double size(int i) => starts[i + 1] - starts[i];

  /// Index of the row or column covering [pos].
  int at(double pos) {
    var lo = 0, hi = count - 1;
    while (lo < hi) {
      final mid = (lo + hi) ~/ 2;
      if (starts[mid + 1] > pos) {
        hi = mid;
      } else {
        lo = mid + 1;
      }
    }
    return lo;
  }
}

class SheetEditor extends StatefulWidget {
  const SheetEditor({super.key, required this.store, required this.file, required this.content});
  final WorkspaceStore store;
  final FileMeta file;
  final SheetContent content;
  @override
  State<SheetEditor> createState() => _SheetEditorState();
}

class _SheetEditorState extends State<SheetEditor> {
  late final session = EditorSession<SheetContent>(widget.store, widget.file, widget.content, SheetContent.fromJson, (c) => c.toJson());
  late final engine = SheetEngine(widget.content);
  final _h = ScrollController();
  final _v = ScrollController();
  final _input = TextEditingController();
  final _inputFocus = FocusNode(debugLabel: 'formula bar');
  final _cellFocus = FocusNode(debugLabel: 'cell editor');
  final _gridFocus = FocusNode(debugLabel: 'sheet grid');
  final _gridKey = GlobalKey();
  final _cursor = ValueNotifier<MouseCursor>(SystemMouseCursors.cell);

  /// The field that is being typed in, so it can get the focus back.
  late FocusNode _editor = _cellFocus;
  final _repaint = ValueNotifier(0);
  late _Axis _rows;
  late _Axis _cols;
  int _generation = 0;
  double _zoom = 1;
  Size _view = Size.zero;

  CellPos _anchor = const CellPos(0, 0);
  CellPos _extent = const CellPos(0, 0);
  bool _editing = false;

  /// Editing began by typing over the cell, so arrow keys leave the cell.
  bool _quick = false;

  /// Fixed selection while Tab and Enter walk through its cells.
  CellRange? _area;

  /// Column to return to when Enter follows a run of Tabs.
  int? _tabCol;

  /// Span of the reference last inserted by pointing at cells.
  TextRange? _refSpan;
  CellRange? _refRange;
  CellPos _refFrom = const CellPos(0, 0);
  CellPos _refTo = const CellPos(0, 0);
  String? _chartId;

  // Clipboard contents kept with formulas and styles.
  List<List<Cell?>>? _clip;
  List<int> _clipRows = const [];
  int _clipLeft = 0;
  List<CellRange> _clipMerges = const [];
  String _clipText = '';

  /// Source outlined until the next edit. A cut block moves when pasted.
  CellRange? _clipRange;
  SheetTab? _clipTab;
  bool _clipCut = false;

  // Pointer state.
  _Drag _drag = _Drag.none;
  Offset _dragAt = Offset.zero;
  CellPos _dragCell = const CellPos(0, 0);
  int _dragLine = 0;
  double _dragSize = 0;
  Timer? _scrollTimer;
  CellRange? _preview;
  Offset? _menuAt;
  DateTime _lastDown = DateTime(0);
  CellPos? _lastCell;

  SheetContent get book => session.content;
  SheetTab get tab => book.tab;
  CellRange get _sel {
    var g = _area ?? CellRange.between(_anchor, _extent);
    // Grow until every touched merge is fully inside.
    for (var grew = true; grew;) {
      grew = false;
      for (final m in tab.merges) {
        if (g.overlaps(m) && (m.top < g.top || m.left < g.left || m.bottom > g.bottom || m.right > g.right)) {
          g = CellRange(math.min(g.top, m.top), math.min(g.left, m.left), math.max(g.bottom, m.bottom), math.max(g.right, m.right));
          grew = true;
        }
      }
    }
    return g;
  }

  @override
  void initState() {
    super.initState();
    _measure();
    _input.text = tab.raw(0, 0);
    session.addListener(_onSession);
    _inputFocus.addListener(() {
      if (!_inputFocus.hasFocus) return;
      _editor = _inputFocus;
      if (!_editing) {
        setState(() {
          _editing = true;
          _quick = false;
        });
      }
    });
    _cellFocus.addListener(() {
      if (_cellFocus.hasFocus) _editor = _cellFocus;
    });
  }

  @override
  void dispose() {
    _scrollTimer?.cancel();
    if (_editing) _write();
    session.removeListener(_onSession);
    session.close();
    session.dispose();
    _h.dispose();
    _v.dispose();
    _input.dispose();
    _inputFocus.dispose();
    _cellFocus.dispose();
    _gridFocus.dispose();
    _cursor.dispose();
    _repaint.dispose();
    super.dispose();
  }

  void _measure() {
    _rows = _Axis(tab.rowCount, tab.heightOf);
    _cols = _Axis(tab.colCount, tab.widthOf);
  }

  void _onSession() {
    if (session.generation == _generation || !mounted) return;
    _generation = session.generation;
    engine.content = book;
    engine.invalidate();
    if (_typing) _gridFocus.requestFocus();
    setState(() {
      _measure();
      _editing = false;
      _clipRange = null;
      _refRange = null;
      _clampSelection();
      _input.text = tab.raw(_anchor.row, _anchor.col);
    });
  }

  void _clampSelection() {
    CellPos fix(CellPos p) => CellPos(math.min(p.row, tab.rowCount - 1), math.min(p.col, tab.colCount - 1));
    _anchor = fix(_anchor);
    _extent = fix(_extent);
    final a = _area;
    if (a != null && (a.bottom >= tab.rowCount || a.right >= tab.colCount)) _area = null;
  }

  bool get _typing => _cellFocus.hasFocus || _inputFocus.hasFocus;

  /// Finishes typing before another command runs. False when it was rejected.
  bool _settle() {
    if (_editing) _commit();
    return !_editing;
  }

  void _edit(void Function() change) {
    setState(() {
      _clipRange = null;
      change();
      engine.invalidate();
      _measure();
      _clampSelection();
      if (!_editing) _input.text = tab.raw(_anchor.row, _anchor.col);
    });
    _repaint.value++;
    session.touch();
  }

  // ------------------------------------------------------------- entering

  /// Stores the text in the input. Returns false when a list rule rejects it.
  bool _write() {
    var raw = _input.text;
    final r = _anchor.row, c = _anchor.col;
    if (raw == tab.raw(r, c)) return true;
    if (raw.startsWith('=')) {
      final bare = raw.replaceAll(RegExp('"[^"]*"'), '');
      final open = '('.allMatches(bare).length - ')'.allMatches(bare).length;
      if (open > 0) raw += ')' * open;
    }
    final rule = _listRule(r, c);
    if (rule != null && raw.isNotEmpty && !raw.startsWith('=') && !rule.options.contains(raw)) return false;
    final implied = tab.style(r, c).format == 'general' ? impliedFormat(raw) : null;
    tab.setRaw(r, c, raw);
    if (implied != null) tab.patchStyle(r, c, implied);
    if (raw.contains('\n') && !raw.startsWith('=')) {
      tab.patchStyle(r, c, {'w': true});
      final need = '\n'.allMatches(raw).length * 20.0 + SheetTab.defaultHeight;
      if ((tab.rowHeights[r] ?? SheetTab.defaultHeight) < need) tab.rowHeights[r] = math.min(need, 400);
    }
    session.touch();
    return true;
  }

  void _commit({int down = 0, int right = 0}) {
    final changed = _input.text != tab.raw(_anchor.row, _anchor.col);
    if (!_write()) {
      context.toast('Choose one of the listed values for this cell');
      _editor.requestFocus();
      return;
    }
    _refSpan = null;
    _refRange = null;
    _editing = false;
    if (changed) {
      _edit(() {});
      // Each entry is an undo step of its own.
      session.touch(now: true);
    } else {
      setState(() => _input.text = tab.raw(_anchor.row, _anchor.col));
      _repaint.value++;
    }
    _gridFocus.requestFocus();
    if (down != 0 || right != 0) _step(down, right);
  }

  void _cancel() {
    setState(() {
      _editing = false;
      _refSpan = null;
      _refRange = null;
      _input.text = tab.raw(_anchor.row, _anchor.col);
    });
    _repaint.value++;
    _gridFocus.requestFocus();
  }

  /// The closest shown line at or after [i] in the direction of [by].
  int _shown(int i, int by, {required bool rows}) {
    final count = rows ? tab.rowCount : tab.colCount;
    final hidden = rows ? tab.hiddenRows : tab.hiddenCols;
    var k = i;
    while (k >= 0 && k < count && hidden.contains(k)) {
      k += by < 0 ? -1 : 1;
    }
    return k;
  }

  void _move(int dr, int dc) {
    var r = _anchor.row + dr;
    var c = _anchor.col + dc;
    final m = tab.mergeAt(_anchor.row, _anchor.col);
    if (m != null) {
      if (dr > 0) r = m.bottom + 1;
      if (dc > 0) c = m.right + 1;
    }
    r = _shown(r, dr, rows: true);
    c = _shown(c, dc, rows: false);
    // The sheet grows when the selection walks off its end.
    if (r >= tab.rowCount || c >= tab.colCount) {
      if (r >= tab.rowCount) tab.rowCount = math.min(r + 20, 100000);
      if (c >= tab.colCount) tab.colCount = math.min(c + 5, 700);
      _measure();
    }
    if (r < 0) r = _anchor.row;
    if (c < 0) c = _anchor.col;
    _select(CellPos(math.min(r, tab.rowCount - 1), math.min(c, tab.colCount - 1)));
    _show(_anchor);
  }

  /// Moves on after Tab or Enter: through the selected block when there is
  /// one, otherwise to the next cell.
  void _step(int dr, int dc) {
    final g = _sel;
    final m = tab.mergeAt(_anchor.row, _anchor.col);
    final single = g.isSingle || (m != null && m.label == g.label);
    if (single) {
      if (dc != 0) {
        final from = _tabCol ?? _anchor.col;
        _move(0, dc);
        _tabCol = from;
      } else {
        final back = _tabCol;
        if (back != null && dr > 0) _select(CellPos(_anchor.row, back));
        _move(dr, 0);
      }
      return;
    }
    final n = g.rowCount * g.colCount;
    final across = dc != 0;
    final by = dr + dc;
    var i = across
        ? (_anchor.row - g.top) * g.colCount + _anchor.col - g.left
        : (_anchor.col - g.left) * g.rowCount + _anchor.row - g.top;
    for (var tries = 0; tries < n; tries++) {
      i = (i + by) % n;
      final p = across ? CellPos(g.top + i ~/ g.colCount, g.left + i % g.colCount) : CellPos(g.top + i % g.rowCount, g.left + i ~/ g.rowCount);
      if (tab.hiddenRows.contains(p.row) || tab.hiddenCols.contains(p.col)) continue;
      final cover = tab.mergeAt(p.row, p.col);
      if (cover != null && (cover.top != p.row || cover.left != p.col)) continue;
      setState(() {
        _area = g;
        _anchor = p;
        _extent = p;
        _input.text = tab.raw(p.row, p.col);
      });
      _repaint.value++;
      _show(p);
      return;
    }
  }

  /// Where Ctrl or Cmd with an arrow key lands: the edge of the data.
  CellPos _edge(CellPos p, int dr, int dc) {
    bool inside(CellPos q) => q.row >= 0 && q.col >= 0 && q.row < tab.rowCount && q.col < tab.colCount;
    bool filled(CellPos q) => tab.raw(q.row, q.col).isNotEmpty;
    CellPos next(CellPos q) => CellPos(_shown(q.row + dr, dr, rows: true), _shown(q.col + dc, dc, rows: false));
    var at = p;
    var n = next(at);
    if (!inside(n)) return p;
    final run = filled(at) && filled(n);
    while (inside(n)) {
      if (run && !filled(n)) break;
      at = n;
      if (!run && filled(n)) break;
      n = next(at);
    }
    return at;
  }

  void _arrow(int dr, int dc, {required bool extend, required bool jump}) {
    if (!extend && !jump) return _move(dr, dc);
    final from = extend ? _extent : _anchor;
    final CellPos to;
    if (jump) {
      to = _edge(from, dr, dc);
    } else {
      final r = _shown(from.row + dr, dr, rows: true), c = _shown(from.col + dc, dc, rows: false);
      to = CellPos(r < 0 || r >= tab.rowCount ? from.row : r, c < 0 || c >= tab.colCount ? from.col : c);
    }
    _go(to, extend: extend);
  }

  void _go(CellPos p, {bool extend = false}) {
    _select(p, extend: extend);
    _show(p);
  }

  void _select(CellPos p, {bool extend = false}) {
    setState(() {
      _chartId = null;
      _area = null;
      _tabCol = null;
      if (extend) {
        _extent = p;
      } else {
        final m = tab.mergeAt(p.row, p.col);
        _anchor = _extent = m == null ? p : CellPos(m.top, m.left);
      }
      _input.text = tab.raw(_anchor.row, _anchor.col);
    });
    _repaint.value++;
  }

  void _show(CellPos p) {
    if (!_h.hasClients || !_v.hasClients) return;
    void ensure(ScrollController s, double from, double to, double frozen, double view) {
      final at = s.offset / _zoom;
      final room = view / _zoom - frozen;
      double? next;
      if (from - frozen < at) next = from - frozen;
      if (to - frozen > at + room) next = to - frozen - room;
      if (next != null) s.jumpTo((next * _zoom).clamp(0, s.position.maxScrollExtent).toDouble());
    }

    if (p.row >= tab.freezeRows) {
      ensure(_v, _rows.starts[p.row], _rows.starts[p.row + 1], _rows.starts[tab.freezeRows], _view.height - _colHeader * _zoom);
    }
    if (p.col >= tab.freezeCols) {
      ensure(_h, _cols.starts[p.col], _cols.starts[p.col + 1], _cols.starts[tab.freezeCols], _view.width - _rowHeader * _zoom);
    }
  }

  void _startEditing() {
    _show(_anchor);
    setState(() {
      _editing = true;
      _quick = false;
    });
    _cellFocus.requestFocus();
    _input.selection = TextSelection.collapsed(offset: _input.text.length);
  }

  /// Replaces the cell with the first typed character and keeps typing.
  void _beginTyping(String text) {
    _show(_anchor);
    setState(() {
      _chartId = null;
      _editing = true;
      _quick = true;
      _input.value = TextEditingValue(text: text, selection: TextSelection.collapsed(offset: text.length));
    });
    _cellFocus.requestFocus();
    _repaint.value++;
  }

  void _insertText(String text) {
    final sel = _input.selection.isValid ? _input.selection : TextSelection.collapsed(offset: _input.text.length);
    _input.value = TextEditingValue(
        text: _input.text.replaceRange(sel.start, sel.end, text), selection: TextSelection.collapsed(offset: sel.start + text.length));
    _refSpan = null;
    setState(() {});
  }

  /// While a formula is typed, pointing at cells inserts their address.
  bool _insertReference(CellRange g) {
    if (!_editing || !_input.text.startsWith('=')) return false;
    final sel = _input.selection;
    final at = sel.isValid ? sel.end : _input.text.length;
    final span = _refSpan;
    int from;
    if (span != null && span.end == at) {
      from = span.start;
    } else if (RegExp(r'[=(,;+\-*/^&<>:]\s*$').hasMatch(_input.text.substring(0, at))) {
      from = at;
    } else {
      return false;
    }
    final label = g.label;
    final text = _input.text.replaceRange(from, at, label);
    _input.value = TextEditingValue(text: text, selection: TextSelection.collapsed(offset: from + label.length));
    _refSpan = TextRange(start: from, end: from + label.length);
    _refRange = g;
    _editor.requestFocus();
    _repaint.value++;
    return true;
  }

  /// Points at a neighbouring cell with the arrow keys in a formula.
  bool _pointWithKeys(int dr, int dc, bool extend) {
    final going = _refRange != null && _refSpan != null;
    final start = going ? _refTo : _anchor;
    final to = CellPos((start.row + dr).clamp(0, tab.rowCount - 1), (start.col + dc).clamp(0, tab.colCount - 1));
    final from = extend && going ? _refFrom : to;
    if (!_insertReference(CellRange.between(from, to))) return false;
    _refFrom = from;
    _refTo = to;
    _show(to);
    return true;
  }

  /// Cycles the reference at the cursor through A1, $A$1, A$1 and $A1.
  void _toggleAbsolute() {
    if (!_input.text.startsWith('=')) return;
    final at = _input.selection.isValid ? _input.selection.end : _input.text.length;
    for (final m in RegExp(r'(?<![\w.$])(\$?)([A-Za-z]{1,3})(\$?)(\d+)(?![\w(])').allMatches(_input.text)) {
      if (at < m.start || at > m.end) continue;
      final (c, r) = switch ((m[1]!.isNotEmpty, m[3]!.isNotEmpty)) { (false, false) => (r'$', r'$'), (true, true) => ('', r'$'), (false, true) => (r'$', ''), _ => ('', '') };
      final next = '$c${m[2]}$r${m[4]}';
      _input.value = TextEditingValue(
          text: _input.text.replaceRange(m.start, m.end, next), selection: TextSelection.collapsed(offset: m.start + next.length));
      _refSpan = null;
      setState(() {});
      return;
    }
  }

  // ------------------------------------------------------------ keyboard

  KeyEventResult _key(FocusNode node, KeyEvent e) {
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    if (!_typing && !_gridFocus.hasPrimaryFocus) return KeyEventResult.ignored;
    final hw = HardwareKeyboard.instance;
    final alt = hw.isAltPressed, shift = hw.isShiftPressed;
    // AltGr arrives as Ctrl with Alt on Windows and types characters.
    final cmd = hw.isMetaPressed || (hw.isControlPressed && !alt);
    final done = _editing ? _editKey(e, cmd, alt, shift) : _gridKeyDown(e, cmd, alt, shift);
    return done ? KeyEventResult.handled : KeyEventResult.ignored;
  }

  static (int, int)? _arrowOf(LogicalKeyboardKey k) => switch (k) {
        LogicalKeyboardKey.arrowUp => (-1, 0),
        LogicalKeyboardKey.arrowDown => (1, 0),
        LogicalKeyboardKey.arrowLeft => (0, -1),
        LogicalKeyboardKey.arrowRight => (0, 1),
        _ => null,
      };

  static bool _isEnter(LogicalKeyboardKey k) => k == LogicalKeyboardKey.enter || k == LogicalKeyboardKey.numpadEnter;

  bool _editKey(KeyEvent e, bool cmd, bool alt, bool shift) {
    final k = e.logicalKey;
    // An input method that is composing text gets its keys first.
    if (defaultTargetPlatform != TargetPlatform.android && _input.value.isComposingRangeValid && !_input.value.composing.isCollapsed) return false;
    if (k == LogicalKeyboardKey.escape) {
      _cancel();
      return true;
    }
    if (k == LogicalKeyboardKey.tab) {
      _commit(right: shift ? -1 : 1);
      return true;
    }
    if (_isEnter(k)) {
      alt || cmd ? _insertText('\n') : _commit(down: shift ? -1 : 1);
      return true;
    }
    if (k == LogicalKeyboardKey.f2) {
      _quick = !_quick;
      return true;
    }
    if (k == LogicalKeyboardKey.f4) {
      _toggleAbsolute();
      return true;
    }
    final arrow = _arrowOf(k);
    if (arrow != null && _quick && !cmd && !alt) {
      if (_pointWithKeys(arrow.$1, arrow.$2, shift)) return true;
      if (shift) return false;
      _commit();
      if (!_editing) _move(arrow.$1, arrow.$2);
      return true;
    }
    if (!_typing && !cmd) {
      // Keys pressed in the moment before the field has the focus.
      if (k == LogicalKeyboardKey.backspace) {
        final t = _input.text;
        if (t.isNotEmpty) _input.value = TextEditingValue(text: t.substring(0, t.length - 1), selection: TextSelection.collapsed(offset: t.length - 1));
        return true;
      }
      final c = typedCharacter(e);
      if (c != null) _insertText(c);
      return c != null;
    }
    return false;
  }

  bool _gridKeyDown(KeyEvent e, bool cmd, bool alt, bool shift) {
    final k = e.logicalKey;
    final arrow = _arrowOf(k);
    if (arrow != null) {
      if (alt) {
        if (k != LogicalKeyboardKey.arrowDown || _listRule(_anchor.row, _anchor.col) == null) return false;
        _dropDown();
        return true;
      }
      _arrow(arrow.$1, arrow.$2, extend: shift, jump: cmd);
      return true;
    }
    if (cmd) return _command(k, e, alt, shift);
    if (_isEnter(k)) {
      final m = tab.mergeAt(_anchor.row, _anchor.col);
      if (shift || !(_sel.isSingle || m?.label == _sel.label)) {
        _step(shift ? -1 : 1, 0);
      } else {
        _startEditing();
      }
      return true;
    }
    final page = math.max(1, ((_view.height / _zoom - _colHeader) / SheetTab.defaultHeight).floor() - 1);
    final from = shift ? _extent : _anchor;
    switch (k) {
      case LogicalKeyboardKey.tab:
        _step(0, shift ? -1 : 1);
      case LogicalKeyboardKey.f2:
        _startEditing();
      case LogicalKeyboardKey.delete || LogicalKeyboardKey.backspace:
        final chart = tab.charts.where((c) => c.id == _chartId).firstOrNull;
        chart == null ? _clear() : _edit(() => tab.charts.remove(chart));
      case LogicalKeyboardKey.escape:
        setState(() {
          _chartId = null;
          if (_clipRange != null) _clip = null;
          _clipRange = null;
        });
        _repaint.value++;
      case LogicalKeyboardKey.home:
        _go(CellPos(from.row, 0), extend: shift);
      case LogicalKeyboardKey.end:
        _go(CellPos(from.row, tab.usedRange.right), extend: shift);
      case LogicalKeyboardKey.pageUp:
        _go(CellPos(math.max(0, _shown(math.max(0, from.row - page), 1, rows: true)), from.col), extend: shift);
      case LogicalKeyboardKey.pageDown:
        _go(CellPos(math.min(tab.rowCount - 1, _shown(math.min(tab.rowCount - 1, from.row + page), -1, rows: true)), from.col), extend: shift);
      case LogicalKeyboardKey.contextMenu:
        _menuAtAnchor();
      case LogicalKeyboardKey.f10 when shift:
        _menuAtAnchor();
      case LogicalKeyboardKey.space when shift:
        _selectRange(CellRange(_sel.top, 0, _sel.bottom, tab.colCount - 1));
      default:
        final c = typedCharacter(e);
        if (c == null) return false;
        _beginTyping(c);
    }
    return true;
  }

  bool _command(LogicalKeyboardKey k, KeyEvent e, bool alt, bool shift) {
    void toggle(String key, bool on) => _patch({key: on ? null : true});
    final now = DateTime.now();
    String p2(int v) => v.toString().padLeft(2, '0');
    switch (k) {
      case LogicalKeyboardKey.keyC:
        _copy();
      case LogicalKeyboardKey.keyX:
        shift ? toggle('s', _style.strike) : _copy(cut: true);
      case LogicalKeyboardKey.keyV:
        _paste(valuesOnly: shift);
      case LogicalKeyboardKey.keyZ:
        shift ? session.redo() : session.undo();
      case LogicalKeyboardKey.keyY:
        session.redo();
      case LogicalKeyboardKey.keyA:
        _selectRange(CellRange(0, 0, tab.rowCount - 1, tab.colCount - 1));
      case LogicalKeyboardKey.keyB:
        toggle('b', _style.bold);
      case LogicalKeyboardKey.keyI:
        toggle('i', _style.italic);
      case LogicalKeyboardKey.keyU:
        toggle('u', _style.underline);
      case LogicalKeyboardKey.keyD:
        _fill(down: true, series: false);
      case LogicalKeyboardKey.keyR:
        _fill(down: false, series: false);
      case LogicalKeyboardKey.keyF || LogicalKeyboardKey.keyH:
        _findReplace();
      case LogicalKeyboardKey.keyG:
        _goTo();
      case LogicalKeyboardKey.keyS:
        session.commit();
      case LogicalKeyboardKey.home:
        _go(const CellPos(0, 0), extend: shift);
      case LogicalKeyboardKey.end:
        final u = tab.usedRange;
        _go(CellPos(u.bottom, u.right), extend: shift);
      case LogicalKeyboardKey.pageUp:
        if (book.active > 0) _openTab(book.active - 1);
      case LogicalKeyboardKey.pageDown:
        if (book.active < book.tabs.length - 1) _openTab(book.active + 1);
      case LogicalKeyboardKey.space:
        _selectRange(CellRange(0, _sel.left, tab.rowCount - 1, _sel.right));
      case LogicalKeyboardKey.semicolon || LogicalKeyboardKey.colon:
        _beginTyping(shift ? '${p2(now.hour)}:${p2(now.minute)}' : '${now.year}-${p2(now.month)}-${p2(now.day)}');
      case LogicalKeyboardKey.equal || LogicalKeyboardKey.add || LogicalKeyboardKey.numpadAdd:
        _wholeLines((rows) => _insertLines(rows: rows, after: false));
      case LogicalKeyboardKey.minus || LogicalKeyboardKey.numpadSubtract:
        _wholeLines((rows) => _deleteLines(rows: rows));
      default:
        return false;
    }
    return true;
  }

  void _wholeLines(void Function(bool rows) run) {
    final g = _sel;
    if (g.colCount == tab.colCount) return run(true);
    if (g.rowCount == tab.rowCount) return run(false);
    context.toast('Select whole rows or columns first');
  }

  Future<void> _goTo() async {
    if (!_settle()) return;
    final s = await askText(context, 'Go to', hint: 'A1 or A1:C10', action: 'Go');
    if (s == null || !mounted) return;
    final g = CellRange.parse(s);
    if (g == null || g.bottom >= tab.rowCount || g.right >= tab.colCount) return context.toast('There is no such cell on this sheet');
    _selectRange(g);
    _show(_anchor);
  }

  // ------------------------------------------------------------- pointer

  CellPos _hit(Offset o) {
    final x = o.dx / _zoom - _rowHeader;
    final y = o.dy / _zoom - _colHeader;
    final cx = x < _cols.starts[tab.freezeCols] ? x : x + _h.offset / _zoom;
    final cy = y < _rows.starts[tab.freezeRows] ? y : y + _v.offset / _zoom;
    return CellPos(_rows.at(math.max(0, cy)), _cols.at(math.max(0, cx)));
  }

  /// Position in unscaled sheet coordinates, without the headers.
  Offset _content(Offset o) {
    final x = o.dx / _zoom - _rowHeader, y = o.dy / _zoom - _colHeader;
    return Offset(x < _cols.starts[tab.freezeCols] ? x : x + _h.offset / _zoom, y < _rows.starts[tab.freezeRows] ? y : y + _v.offset / _zoom);
  }

  bool _onRowHeader(Offset o) => o.dx < _rowHeader * _zoom;
  bool _onColHeader(Offset o) => o.dy < _colHeader * _zoom;

  /// The row or column whose edge is under the pointer in a header.
  int? _edgeAt(Offset o, {required bool rows}) {
    if (rows ? !_onRowHeader(o) || _onColHeader(o) : !_onColHeader(o) || _onRowHeader(o)) return null;
    final axis = rows ? _rows : _cols;
    final pos = rows ? _content(o).dy : _content(o).dx;
    final i = axis.at(math.max(0, pos));
    final reach = 5 / _zoom;
    if ((axis.starts[i + 1] - pos).abs() <= reach) return i;
    if (i > 0 && (pos - axis.starts[i]).abs() <= reach) {
      var k = i - 1;
      while (k > 0 && axis.size(k) == 0) {
        k--;
      }
      return k;
    }
    return null;
  }

  /// Whether the pointer is on the outline of the selection.
  bool _onBorder(Offset o) {
    final g = _sel;
    if (_editing || _onRowHeader(o) || _onColHeader(o) || g.rowCount == tab.rowCount || g.colCount == tab.colCount) return false;
    final r = _screenRect(g);
    return r.inflate(3).contains(o) && !r.deflate(3).contains(o);
  }

  void _hover(PointerHoverEvent e) {
    final o = e.localPosition;
    _cursor.value = _edgeAt(o, rows: false) != null
        ? SystemMouseCursors.resizeColumn
        : _edgeAt(o, rows: true) != null
            ? SystemMouseCursors.resizeRow
            : _onRowHeader(o) || _onColHeader(o)
                ? SystemMouseCursors.click
                : _onBorder(o)
                    ? SystemMouseCursors.grab
                    : SystemMouseCursors.cell;
  }

  void _selectLines(int a, int b, {required bool rows}) {
    final from = math.min(a, b), to = math.max(a, b);
    _selectRange(rows ? CellRange(from, 0, to, tab.colCount - 1) : CellRange(0, from, tab.rowCount - 1, to));
  }

  void _down(PointerDownEvent e) {
    if (e.kind != PointerDeviceKind.mouse) return;
    final o = e.localPosition;
    // Presses on the scroll bars are not for the cells.
    if (isDesktop &&
        (_v.position.maxScrollExtent > 0 && o.dx > _view.width - 12 || _h.position.maxScrollExtent > 0 && o.dy > _view.height - 12)) {
      return;
    }
    final control = defaultTargetPlatform == TargetPlatform.macOS && HardwareKeyboard.instance.isControlPressed;
    if (e.buttons & kSecondaryMouseButton != 0 || (control && e.buttons & kPrimaryMouseButton != 0)) {
      _menuAt = o;
      return;
    }
    if (e.buttons & kPrimaryMouseButton == 0) return;
    final shift = HardwareKeyboard.instance.isShiftPressed;
    final p = _hit(o);
    final onRow = _onRowHeader(o), onCol = _onColHeader(o);
    if (!onRow && !onCol && _insertReference(CellRange.between(p, p))) {
      _refFrom = _refTo = p;
      _drag = _Drag.reference;
      return;
    }
    if (!_settle()) return;
    _gridFocus.requestFocus();
    final twice = _lastCell == p && DateTime.now().difference(_lastDown) < kDoubleTapTimeout;
    _lastDown = twice ? DateTime(0) : DateTime.now();
    _lastCell = p;
    final col = _edgeAt(o, rows: false), row = _edgeAt(o, rows: true);
    if (col != null || row != null) {
      final rows = row != null;
      final line = row ?? col!;
      if (twice) return _fitLine(line, rows: rows);
      _drag = rows ? _Drag.rowSize : _Drag.colSize;
      _dragLine = line;
      _dragAt = o;
      _dragSize = rows ? _rows.size(line) : _cols.size(line);
      return;
    }
    if (onRow && onCol) return _selectRange(CellRange(0, 0, tab.rowCount - 1, tab.colCount - 1));
    if (onRow || onCol) {
      _drag = onRow ? _Drag.rows : _Drag.cols;
      _dragLine = shift ? (onRow ? _anchor.row : _anchor.col) : (onRow ? p.row : p.col);
      return _selectLines(_dragLine, onRow ? p.row : p.col, rows: onRow);
    }
    if (twice) return _startEditing();
    if (!shift && _onBorder(o)) {
      _drag = _Drag.move;
      _dragCell = p;
      _dragAt = o;
      return;
    }
    _select(p, extend: shift);
    _drag = _Drag.cells;
  }

  void _dragTo(Offset o) {
    if (_drag == _Drag.none) return;
    if (_drag == _Drag.rowSize || _drag == _Drag.colSize) {
      final rows = _drag == _Drag.rowSize;
      final size = _dragSize + (rows ? o.dy - _dragAt.dy : o.dx - _dragAt.dx) / _zoom;
      setState(() {
        rows ? tab.rowHeights[_dragLine] = size.clamp(16, 400).toDouble() : tab.colWidths[_dragLine] = size.clamp(24, 600).toDouble();
        _measure();
      });
      _repaint.value++;
      return;
    }
    _dragAt = o;
    _dragUpdate();
    if (_dragSpeed(o) != Offset.zero) {
      _scrollTimer ??= Timer.periodic(const Duration(milliseconds: 40), (_) => _dragScroll());
    }
  }

  /// How fast to scroll while dragging at or past an edge of the grid.
  Offset _dragSpeed(Offset o) {
    double speed(double at, double from, double to) => at < from ? (at - from).clamp(-40, -8).toDouble() : at > to ? (at - to).clamp(8, 40).toDouble() : 0;
    final x = speed(o.dx, (_rowHeader + _cols.starts[tab.freezeCols]) * _zoom, _view.width - 16);
    final y = speed(o.dy, (_colHeader + _rows.starts[tab.freezeRows]) * _zoom, _view.height - 16);
    return Offset(_drag == _Drag.rows || (x < 0 && _h.offset <= 0) ? 0 : x, _drag == _Drag.cols || (y < 0 && _v.offset <= 0) ? 0 : y);
  }

  void _dragScroll() {
    final by = _drag == _Drag.none ? Offset.zero : _dragSpeed(_dragAt);
    if (!mounted || by == Offset.zero) {
      _scrollTimer?.cancel();
      _scrollTimer = null;
      return;
    }
    _h.jumpTo((_h.offset + by.dx).clamp(0, _h.position.maxScrollExtent).toDouble());
    _v.jumpTo((_v.offset + by.dy).clamp(0, _v.position.maxScrollExtent).toDouble());
    _dragUpdate();
  }

  void _dragUpdate() {
    final p = _hit(_dragAt);
    switch (_drag) {
      case _Drag.cells:
        if (p != _extent) _select(p, extend: true);
      case _Drag.rows || _Drag.cols:
        final rows = _drag == _Drag.rows;
        _selectLines(_dragLine, rows ? p.row : p.col, rows: rows);
      case _Drag.reference:
        if (p != _refTo && _insertReference(CellRange.between(_refFrom, p))) _refTo = p;
      case _Drag.fill:
        _preview = AutoFill.target(_sel, p);
        _repaint.value++;
      case _Drag.move:
        final g = _sel;
        final dr = math.max(p.row - _dragCell.row, -g.top), dc = math.max(p.col - _dragCell.col, -g.left);
        final to = CellRange(g.top + dr, g.left + dc, g.bottom + dr, g.right + dc);
        _preview = to.bottom < tab.rowCount && to.right < tab.colCount ? to : _preview;
        _repaint.value++;
      case _Drag.none || _Drag.rowSize || _Drag.colSize:
        break;
    }
  }

  void _dragEnd({bool cancelled = false}) {
    final drag = _drag, to = _preview;
    _drag = _Drag.none;
    _preview = null;
    _scrollTimer?.cancel();
    _scrollTimer = null;
    final g = _sel;
    if (drag == _Drag.rowSize || drag == _Drag.colSize) {
      final rows = drag == _Drag.rowSize;
      // Resizing one of several selected lines resizes them all.
      final all = rows ? g.colCount == tab.colCount && g.contains(_dragLine, 0) : g.rowCount == tab.rowCount && g.contains(0, _dragLine);
      final sizes = rows ? tab.rowHeights : tab.colWidths;
      final size = sizes[_dragLine];
      _edit(() {
        if (!all || size == null) return;
        for (var i = rows ? g.top : g.left; i <= (rows ? g.bottom : g.right); i++) {
          sizes[i] = size;
        }
      });
    } else if (drag == _Drag.fill && to != null && !cancelled) {
      _autoFill(to);
    } else if (drag == _Drag.move && !cancelled) {
      if (to == null) {
        _select(_dragCell);
      } else if (to.label != g.label) {
        _edit(() {
          SheetOps.move(book, tab, g, to.top - g.top, to.left - g.left);
          _area = null;
          _anchor = CellPos(to.top, to.left);
          _extent = CellPos(to.bottom, to.right);
        });
        session.touch(now: true);
      }
    }
    _repaint.value++;
  }

  void _up(PointerUpEvent e) {
    final at = _menuAt;
    _menuAt = null;
    if (at != null) {
      _openContext(at, e.position);
      return;
    }
    _dragEnd();
  }

  /// Right click: selects what is under the pointer, then opens its menu.
  void _openContext(Offset o, Offset global) {
    if (!_settle()) return;
    _gridFocus.requestFocus();
    final p = _hit(o);
    final g = _sel;
    final wholeRows = g.colCount == tab.colCount, wholeCols = g.rowCount == tab.rowCount;
    if (_onRowHeader(o)) {
      if (!wholeRows || !g.contains(p.row, 0)) _selectLines(p.row, p.row, rows: true);
    } else if (_onColHeader(o)) {
      if (!wholeCols || !g.contains(0, p.col)) _selectLines(p.col, p.col, rows: false);
    } else if (!g.contains(p.row, p.col)) {
      _select(p);
    }
    _cellMenu(global);
  }

  void _menuAtAnchor() {
    final box = _gridKey.currentContext?.findRenderObject();
    if (box is RenderBox) _cellMenu(box.localToGlobal(_screenRect(CellRange.between(_anchor, _anchor)).bottomLeft));
  }

  void _fitLine(int line, {required bool rows}) {
    if (rows) return _edit(() => tab.rowHeights.remove(line));
    final g = _sel;
    if (g.rowCount != tab.rowCount || !g.contains(0, line)) _selectLines(line, line, rows: false);
    _autoFit();
  }

  /// Continues the selected cells into the rest of [total].
  void _autoFill(CellRange total) {
    final g = _sel;
    if (total.label == g.label) return;
    if (tab.merges.any(total.overlaps)) return context.toast('Unmerge the cells in this area before filling');
    final hw = HardwareKeyboard.instance;
    final copy = hw.isControlPressed || hw.isAltPressed || hw.isMetaPressed;
    _edit(() {
      AutoFill.apply(tab, g, total, copy: copy);
      _area = null;
      _anchor = CellPos(total.top, total.left);
      _extent = CellPos(total.bottom, total.right);
    });
    session.touch(now: true);
  }

  /// Double click on the fill handle: fills down beside existing data.
  void _fillBeside() {
    final g = _sel;
    for (final c in [g.left - 1, g.right + 1]) {
      if (c < 0 || c >= tab.colCount) continue;
      var r = g.bottom;
      while (r + 1 < tab.rowCount && tab.raw(r + 1, c).isNotEmpty) {
        r++;
      }
      if (r > g.bottom) return _autoFill(CellRange(g.top, g.left, r, g.right));
    }
  }

  /// Touch: a tap selects and a second tap on the same cell edits it.
  void _tap(TapUpDetails d) {
    final o = d.localPosition;
    final p = _hit(o);
    final onRow = _onRowHeader(o), onCol = _onColHeader(o);
    if (!onRow && !onCol && _insertReference(CellRange.between(p, p))) {
      _refFrom = _refTo = p;
      return;
    }
    if (!_settle()) return;
    _gridFocus.requestFocus();
    if (onRow && onCol) return _selectRange(CellRange(0, 0, tab.rowCount - 1, tab.colCount - 1));
    if (onRow || onCol) return _selectLines(onRow ? p.row : p.col, onRow ? p.row : p.col, rows: onRow);
    if (HardwareKeyboard.instance.isShiftPressed) return _select(p, extend: true);
    final m = tab.mergeAt(p.row, p.col);
    final target = m == null ? p : CellPos(m.top, m.left);
    final again = target == _anchor && _anchor == _extent && _area == null && _chartId == null;
    _select(p);
    if (again) _startEditing();
  }

  void _selectRange(CellRange g) {
    setState(() {
      _chartId = null;
      _area = null;
      _tabCol = null;
      _anchor = CellPos(g.top, g.left);
      _extent = CellPos(g.bottom, g.right);
      _input.text = tab.raw(_anchor.row, _anchor.col);
    });
    _repaint.value++;
  }

  Rect _screenRect(CellRange g) {
    double x(int c, double edge) => c < tab.freezeCols ? edge : edge - _h.offset / _zoom;
    double y(int r, double edge) => r < tab.freezeRows ? edge : edge - _v.offset / _zoom;
    return Rect.fromLTRB(
      (_rowHeader + x(g.left, _cols.starts[g.left])) * _zoom,
      (_colHeader + y(g.top, _rows.starts[g.top])) * _zoom,
      (_rowHeader + x(g.right, _cols.starts[g.right + 1])) * _zoom,
      (_colHeader + y(g.bottom, _rows.starts[g.bottom + 1])) * _zoom,
    );
  }

  // ------------------------------------------------------------ formatting

  /// Selected cells. Whole rows and columns stop at the used area.
  Iterable<CellPos> _cells([CellRange? range]) sync* {
    final g = range ?? _sel;
    final used = tab.usedRange;
    final bottom = g.rowCount == tab.rowCount ? math.max(used.bottom, 50) : g.bottom;
    final right = g.colCount == tab.colCount ? math.max(used.right, 10) : g.right;
    for (var r = g.top; r <= math.min(bottom, g.bottom); r++) {
      for (var c = g.left; c <= math.min(right, g.right); c++) {
        yield CellPos(r, c);
      }
    }
  }

  CellStyle get _style => tab.style(_anchor.row, _anchor.col);

  void _patch(Map<String, dynamic> p) => _edit(() {
        for (final c in _cells().toList()) {
          tab.patchStyle(c.row, c.col, p);
        }
      });

  Future<void> _pickFormat() async {
    final v = await pickFrom<String>(context, 'Number format', const [
      MenuEntry('general', 'Automatic', Icons.auto_fix_high_rounded),
      MenuEntry('number', '1,234.50', Icons.numbers_rounded),
      MenuEntry('currency', 'Currency', Icons.payments_outlined),
      MenuEntry('percent', 'Percent', Icons.percent_rounded),
      MenuEntry('date', 'Date', Icons.today_rounded),
      MenuEntry('time', 'Time', Icons.schedule_rounded),
      MenuEntry('datetime', 'Date and time', Icons.event_rounded),
      MenuEntry('scientific', 'Scientific', Icons.science_outlined),
      MenuEntry('text', 'Plain text', Icons.text_fields_rounded),
    ]);
    if (v == null || !mounted) return;
    if (v == 'currency') {
      final s = await pickFrom<String>(context, 'Currency', const [
        MenuEntry('₹', 'Indian rupee ₹', null),
        MenuEntry(r'$', r'US dollar $', null),
        MenuEntry('€', 'Euro €', null),
        MenuEntry('£', 'Pound £', null),
        MenuEntry('¥', 'Yen ¥', null),
      ]);
      if (s != null) _patch({'f': v, 'y': s, 'd': null});
      return;
    }
    _patch({'f': v, 'd': null});
  }

  void _decimals(int by) {
    const defaults = {'number': 2, 'currency': 2, 'scientific': 2};
    final now = _style.decimals ?? defaults[_style.format] ?? 0;
    _patch({'d': (now + by).clamp(0, 10).toInt()});
  }

  Future<void> _borders() async {
    final v = await pickFrom<String>(context, 'Borders', const [
      MenuEntry('all', 'All borders', Icons.border_all_rounded),
      MenuEntry('outer', 'Outside border', Icons.border_outer_rounded),
      MenuEntry('bottom', 'Bottom border', Icons.border_bottom_rounded),
      MenuEntry('top', 'Top border', Icons.border_top_rounded),
      MenuEntry('none', 'No border', Icons.border_clear_rounded),
    ]);
    if (v == null) return;
    final g = _sel;
    _edit(() {
      for (final p in _cells().toList()) {
        var o = tab.style(p.row, p.col).borders;
        if (v == 'all') o = 15;
        if (v == 'none') o = 0;
        if ((v == 'top' || v == 'outer') && p.row == g.top) o |= 1;
        if (v == 'outer' && p.col == g.right) o |= 2;
        if ((v == 'bottom' || v == 'outer') && p.row == g.bottom) o |= 4;
        if (v == 'outer' && p.col == g.left) o |= 8;
        tab.patchStyle(p.row, p.col, {'o': o});
      }
    });
  }

  void _merge() {
    if (!_settle()) return;
    final g = _sel;
    if (tab.merges.any(g.overlaps)) {
      _edit(() => tab.merges.removeWhere(g.overlaps));
      return;
    }
    if (g.isSingle) return context.toast('Select two or more cells to merge');
    if (g.rowCount == tab.rowCount || g.colCount == tab.colCount) return context.toast('Select a smaller area to merge');
    void apply() => _edit(() {
          for (final p in _cells(g).toList()) {
            if (p.row != g.top || p.col != g.left) tab.setRaw(p.row, p.col, '');
          }
          tab.merges.add(g);
          _area = null;
          _anchor = _extent = CellPos(g.top, g.left);
        });
    final lost = _cells(g).where((p) => (p.row != g.top || p.col != g.left) && tab.raw(p.row, p.col).isNotEmpty).length;
    if (lost == 0) return apply();
    confirm(context, 'Merge cells?', 'Only the first cell keeps its content. $lost ${lost == 1 ? 'cell' : 'cells'} will be cleared.', 'Merge')
        .then((ok) {
      if (ok && mounted) apply();
    });
  }

  // ------------------------------------------------------------- clipboard

  Future<void> _copy({bool cut = false}) async {
    if (!_settle()) return;
    final g = _sel;
    final used = tab.usedRange;
    // Whole rows and columns stop at the used area.
    final bottom = g.rowCount == tab.rowCount ? math.max(used.bottom, g.top) : g.bottom;
    final right = g.colCount == tab.colCount ? math.max(used.right, g.left) : g.right;
    // Filtered rows are not copied, but a cut moves everything.
    final rows = [for (var r = g.top; r <= bottom; r++) if (cut || !tab.hiddenRows.contains(r)) r];
    if (rows.isEmpty) return;
    _clip = [
      for (final r in rows) [for (var c = g.left; c <= right; c++) tab.cell(r, c)]
    ];
    _clipRows = rows;
    _clipLeft = g.left;
    _clipMerges = rows.length == bottom - g.top + 1 ? [for (final m in tab.merges) if (g.overlaps(m) && m.bottom <= bottom && m.right <= right) m] : const [];
    _clipText = [
      for (final r in rows) [for (var c = g.left; c <= right; c++) engine.display(tab, r, c).replaceAll(RegExp(r'[\t\r\n]+'), ' ')].join('\t')
    ].join('\n');
    _clipCut = cut;
    _clipTab = tab;
    setState(() => _clipRange = CellRange(g.top, g.left, bottom, right));
    _repaint.value++;
    await Clipboard.setData(ClipboardData(text: _clipText));
  }

  /// Moves the cut block to the selected cell.
  void _pasteCut(CellRange from, SheetTab source) {
    final top = _sel.top, left = _sel.left;
    _edit(() {
      if (identical(source, tab)) {
        SheetOps.move(book, tab, from, top - from.top, left - from.left);
      } else {
        final to = CellRange(top, left, top + from.rowCount - 1, left + from.colCount - 1);
        final cells = _clip!;
        for (var i = 0; i < from.rowCount; i++) {
          for (var j = 0; j < from.colCount; j++) {
            tab.put(top + i, left + j, cells[i][j] ?? const Cell(''));
            source.put(from.top + i, from.left + j, const Cell(''));
          }
        }
        tab.merges.removeWhere(to.overlaps);
        for (final m in _clipMerges) {
          source.merges.removeWhere((x) => x.label == m.label);
          tab.merges.add(CellRange(m.top - from.top + top, m.left - from.left + left, m.bottom - from.top + top, m.right - from.left + left));
        }
      }
      _area = null;
      _anchor = CellPos(top, left);
      _extent = CellPos(top + from.rowCount - 1, left + from.colCount - 1);
      _clip = null;
      _clipCut = false;
    });
    session.touch(now: true);
  }

  Future<void> _paste({bool valuesOnly = false}) async {
    if (!_settle()) return;
    final text = ((await Clipboard.getData(Clipboard.kTextPlain))?.text ?? '').replaceAll('\r\n', '\n');
    if (!mounted) return;
    final own = text == _clipText ? _clip : null;
    if (text.isEmpty && own == null) return;
    final g = _sel;
    final top = g.top, left = g.left;
    final cutFrom = _clipRange, cutTab = _clipTab;
    if (own != null && !valuesOnly && _clipCut && cutFrom != null && cutTab != null) return _pasteCut(cutFrom, cutTab);
    if (own != null && !valuesOnly) {
      // Repeat the copied block when the selection is a multiple of it.
      final h = own.length, w = own.first.length;
      final merged = tab.mergeAt(_anchor.row, _anchor.col)?.label == g.label;
      final reps = !merged && g.rowCount % h == 0 && g.rowCount < tab.rowCount ? g.rowCount ~/ h : 1;
      final repsC = !merged && g.colCount % w == 0 && g.colCount < tab.colCount ? g.colCount ~/ w : 1;
      final to = CellRange(top, left, top + h * reps - 1, left + w * repsC - 1);
      final outline = _clipRange;
      _edit(() {
        if (!merged || h > 1 || w > 1) tab.merges.removeWhere(to.overlaps);
        for (var i = 0; i < h * reps; i++) {
          for (var j = 0; j < w * repsC; j++) {
            final src = own[i % h][j % w];
            final dr = top + i - _clipRows[i % h];
            final dc = left + j - (_clipLeft + j % w);
            tab.put(top + i, left + j, src == null ? const Cell('') : Cell(shiftFormula(src.raw, dr, dc), src.style));
          }
        }
        for (var i = 0; i < reps; i++) {
          for (var j = 0; j < repsC; j++) {
            final dr = top + i * h - _clipRows.first, dc = left + j * w - _clipLeft;
            for (final m in _clipMerges) {
              tab.merges.add(CellRange(m.top + dr, m.left + dc, m.bottom + dr, m.right + dc));
            }
          }
        }
        _area = null;
        _anchor = CellPos(to.top, to.left);
        _extent = CellPos(to.bottom, to.right);
        // A copied block can be pasted again.
        _clipRange = outline;
      });
      session.touch(now: true);
      return;
    }
    final rows = parseCsv(text, separator: '\t');
    if (rows.isEmpty) return;
    _edit(() {
      for (var i = 0; i < rows.length; i++) {
        for (var j = 0; j < rows[i].length; j++) {
          final raw = rows[i][j];
          tab.setRaw(top + i, left + j, raw);
          final f = tab.style(top + i, left + j).format == 'general' ? impliedFormat(raw) : null;
          if (f != null) tab.patchStyle(top + i, left + j, f);
        }
      }
      _area = null;
      _anchor = CellPos(top, left);
      _extent = CellPos(top + rows.length - 1, left + rows.map((r) => r.length).reduce(math.max) - 1);
    });
    session.touch(now: true);
  }

  void _clear({bool formats = false}) {
    if (!_settle()) return;
    _edit(() {
        for (final p in _cells().toList()) {
          tab.put(p.row, p.col, formats ? const Cell('') : Cell('', tab.style(p.row, p.col)));
        }
      });
    session.touch(now: true);
  }

  /// Copies the first row or column across the selection. Two starting
  /// numbers continue as a series.
  void _fill({required bool down, bool series = true}) {
    if (!_settle()) return;
    var g = _sel;
    if ((down ? g.rowCount : g.colCount) < 2) {
      // A single line is filled from its neighbour.
      if ((down ? g.top : g.left) == 0) return context.toast('Select the source cell and the cells to fill');
      g = down ? CellRange(g.top - 1, g.left, g.bottom, g.right) : CellRange(g.top, g.left - 1, g.bottom, g.right);
    }
    final countUp = series;
    _edit(() {
      final lanes = down ? [for (var c = g.left; c <= g.right; c++) c] : [for (var r = g.top; r <= g.bottom; r++) r];
      final from = down ? g.top : g.left;
      final to = down ? math.min(g.bottom, math.max(tab.usedRange.bottom, g.rowCount == tab.rowCount ? 0 : g.bottom)) : g.right;
      for (final lane in lanes) {
        CellPos at(int i) => down ? CellPos(i, lane) : CellPos(lane, i);
        final a = at(from), b = at(from + 1);
        final x = engine.value(tab, a.row, a.col);
        final y = engine.value(tab, b.row, b.col);
        final src = tab.cell(a.row, a.col) ?? const Cell('');
        final series = countUp && x is double && y is double && !src.isFormula && to > from + 1;
        final date = src.style.format == 'date';
        for (var i = from + (series ? 2 : 1); i <= to; i++) {
          final p = at(i);
          if (series) {
            final v = x + (y - x) * (i - from);
            final d = date ? serialToDate(v) : null;
            final raw = d == null ? formatGeneral(v) : '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
            tab.put(p.row, p.col, Cell(raw, src.style));
          } else {
            tab.put(p.row, p.col, Cell(shiftFormula(src.raw, p.row - a.row, p.col - a.col), src.style));
          }
        }
      }
    });
  }

  // ------------------------------------------------------------ structure

  void _insertLines({required bool rows, required bool after}) {
    if (!_settle()) return;
    final g = _sel;
    final n = rows ? g.rowCount : g.colCount;
    if (n >= (rows ? tab.rowCount : tab.colCount)) return;
    final at = rows ? (after ? g.bottom + 1 : g.top) : (after ? g.right + 1 : g.left);
    _edit(() => SheetOps.shift(book, tab, rows: rows, at: at, count: n));
  }

  void _deleteLines({required bool rows}) {
    if (!_settle()) return;
    final g = _sel;
    final n = rows ? g.rowCount : g.colCount;
    if (n >= (rows ? tab.rowCount : tab.colCount)) return context.toast('At least one ${rows ? 'row' : 'column'} has to stay');
    _edit(() {
      SheetOps.shift(book, tab, rows: rows, at: rows ? g.top : g.left, count: -n);
      if (rows) tab.freezeRows = math.min(tab.freezeRows, tab.rowCount - 1);
      if (!rows) tab.freezeCols = math.min(tab.freezeCols, tab.colCount - 1);
      _area = null;
      _anchor = _extent = CellPos(g.top, g.left);
    });
  }

  void _hideLines({required bool rows}) {
    final g = _sel;
    final hidden = rows ? tab.hiddenRows : tab.hiddenCols;
    final from = rows ? g.top : g.left, to = rows ? g.bottom : g.right;
    final left = [for (var i = 0; i < (rows ? tab.rowCount : tab.colCount); i++) if (!hidden.contains(i) && (i < from || i > to)) i];
    if (left.isEmpty) return context.toast('At least one ${rows ? 'row' : 'column'} has to stay visible');
    _edit(() => hidden.addAll([for (var i = from; i <= to; i++) i]));
  }

  /// Shows hidden lines inside the selection and right next to it.
  void _unhideLines({required bool rows}) => _edit(() {
        final g = _sel;
        final hidden = rows ? tab.hiddenRows : tab.hiddenCols;
        var from = rows ? g.top : g.left, to = rows ? g.bottom : g.right;
        while (hidden.contains(from - 1)) {
          from--;
        }
        while (hidden.contains(to + 1)) {
          to++;
        }
        hidden.removeWhere((i) => i >= from && i <= to);
      });

  bool _hasHidden({required bool rows}) {
    final g = _sel;
    final hidden = rows ? tab.hiddenRows : tab.hiddenCols;
    return hidden.any((i) => i >= (rows ? g.top : g.left) - 1 && i <= (rows ? g.bottom : g.right) + 1);
  }

  Future<void> _resize({required bool rows}) async {
    final g = _sel;
    final now = rows ? tab.rowHeights[g.top] ?? SheetTab.defaultHeight : tab.colWidths[g.left] ?? SheetTab.defaultWidth;
    final s = await askText(context, rows ? 'Row height' : 'Column width', initial: now.toStringAsFixed(0), hint: 'Size in points', action: 'Apply');
    final v = double.tryParse(s ?? '');
    if (v == null) return;
    _edit(() {
      if (rows) {
        for (var r = g.top; r <= g.bottom; r++) {
          tab.rowHeights[r] = v.clamp(16, 400).toDouble();
        }
      } else {
        for (var c = g.left; c <= g.right; c++) {
          tab.colWidths[c] = v.clamp(24, 600).toDouble();
        }
      }
    });
  }

  void _autoFit() => _edit(() {
        final g = _sel;
        for (var c = g.left; c <= g.right; c++) {
          var w = 40.0;
          for (var r = 0; r <= tab.usedRange.bottom; r++) {
            final s = engine.display(tab, r, c);
            if (s.isEmpty || tab.mergeAt(r, c) != null) continue;
            final st = tab.style(r, c);
            final p = TextPainter(
                text: TextSpan(text: s, style: TextStyle(fontSize: (st.size ?? 11) * 1.25, fontWeight: st.bold ? FontWeight.w700 : null)),
                textDirection: TextDirection.ltr)
              ..layout();
            w = math.max(w, p.width + 16);
          }
          tab.colWidths[c] = math.min(w, 400);
        }
      });

  /// The table around the selection: a real range, or the used area.
  CellRange get _dataRange {
    final g = _sel;
    if (g.rowCount > 1 && g.rowCount < tab.rowCount) return g;
    return tab.usedRange;
  }

  Future<void> _sort() async {
    if (!_settle()) return;
    final g = _dataRange;
    if (g.rowCount < 2) return context.toast('There is nothing to sort yet');
    if (tab.merges.any(g.overlaps)) return context.toast('Unmerge the cells in this area before sorting');
    final col = _anchor.col.clamp(g.left, g.right).toInt();
    final v = await pickFrom<String>(context, 'Sort ${g.label} by column ${columnName(col)}', const [
      MenuEntry('ah', 'A to Z, first row is a heading', Icons.arrow_upward_rounded),
      MenuEntry('dh', 'Z to A, first row is a heading', Icons.arrow_downward_rounded),
      MenuEntry('a', 'A to Z, no heading', Icons.arrow_upward_rounded),
      MenuEntry('d', 'Z to A, no heading', Icons.arrow_downward_rounded),
    ]);
    if (v == null) return;
    _edit(() => SheetOps.sort(tab, engine, g, col, ascending: v.startsWith('a'), header: v.endsWith('h')));
  }

  Future<void> _filter() async {
    if (!_settle()) return;
    final g = _dataRange;
    if (g.rowCount < 2) return context.toast('There is nothing to filter yet');
    final col = _anchor.col;
    final values = <String>{for (var r = g.top + 1; r <= g.bottom; r++) engine.display(tab, r, col)}.toList()..sort();
    final on = <String>{for (var r = g.top + 1; r <= g.bottom; r++) if (!tab.hiddenRows.contains(r)) engine.display(tab, r, col)};
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          title: Text('Filter by ${tab.raw(g.top, col).isEmpty ? 'column ${columnName(col)}' : engine.display(tab, g.top, col)}'),
          contentPadding: const EdgeInsets.symmetric(vertical: 12),
          content: SizedBox(
            width: 360,
            height: 360,
            child: ListView(children: [
              CheckboxListTile(
                  title: const Text('Select all'),
                  value: on.length == values.length,
                  onChanged: (v) => set(() {
                        on.clear();
                        if (v == true) on.addAll(values);
                      })),
              for (final x in values)
                CheckboxListTile(
                    title: Text(x.isEmpty ? '(Blank)' : x), value: on.contains(x), onChanged: (v) => set(() => v == true ? on.add(x) : on.remove(x))),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
            FilledButton(onPressed: on.isEmpty ? null : () => Navigator.pop(c, true), child: const Text('Apply')),
          ],
        ),
      ),
    );
    if (ok != true) return;
    _edit(() {
      for (var r = g.top + 1; r <= g.bottom; r++) {
        on.contains(engine.display(tab, r, col)) ? tab.hiddenRows.remove(r) : tab.hiddenRows.add(r);
      }
    });
  }

  // -------------------------------------------------------- rules and charts

  ListRule? _listRule(int r, int c) => tab.listRules.where((l) => l.range.contains(r, c)).firstOrNull;

  Future<void> _dropDown() async {
    final rule = _listRule(_anchor.row, _anchor.col);
    if (rule == null) return;
    final v = await pickFrom<String>(context, 'Choose a value', [
      for (final o in rule.options) MenuEntry(o, o, null, selected: o == tab.raw(_anchor.row, _anchor.col)),
      const MenuEntry('', 'Clear', Icons.backspace_outlined),
    ]);
    if (v == null) return;
    _editing = false;
    _edit(() => tab.setRaw(_anchor.row, _anchor.col, v));
  }

  Future<void> _addListRule() async {
    final g = _sel;
    final s = await askText(context, 'Drop-down list for ${g.label}', hint: 'Options, one per line', lines: 4, action: 'Apply');
    if (s == null) return;
    final options = s.split('\n').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
    _edit(() {
      tab.listRules.removeWhere((l) => l.range.overlaps(g));
      if (options.isNotEmpty) tab.listRules.add(ListRule(g, options));
    });
  }

  Future<void> _addCondRule() async {
    final g = _sel;
    final op = await pickFrom<String>(context, 'Highlight ${g.label} when', [
      const MenuEntry('gt', 'Greater than', Icons.keyboard_arrow_right_rounded),
      const MenuEntry('lt', 'Less than', Icons.keyboard_arrow_left_rounded),
      const MenuEntry('eq', 'Equal to', Icons.drag_handle_rounded),
      const MenuEntry('contains', 'Text contains', Icons.search_rounded),
      const MenuEntry('empty', 'Is empty', Icons.check_box_outline_blank_rounded),
      const MenuEntry('notEmpty', 'Is not empty', Icons.check_box_outlined),
      if (tab.condRules.any((c) => c.range.overlaps(g))) const MenuEntry('clear', 'Remove highlighting here', Icons.delete_outline_rounded, danger: true),
    ]);
    if (op == null || !mounted) return;
    if (op == 'clear') return _edit(() => tab.condRules.removeWhere((c) => c.range.overlaps(g)));
    var value = '';
    if (!const {'empty', 'notEmpty'}.contains(op)) {
      final v = await askText(context, 'Compare with', action: 'Next');
      if (v == null || !mounted) return;
      value = v;
    }
    final look = await pickFrom<int>(context, 'Look', const [
      MenuEntry(0, 'Green', Icons.circle),
      MenuEntry(1, 'Yellow', Icons.circle),
      MenuEntry(2, 'Red', Icons.circle),
      MenuEntry(3, 'Blue', Icons.circle),
    ]);
    if (look == null) return;
    const fills = [0xFFD7F3E5, 0xFFFFF2CC, 0xFFFFDAD6, 0xFFDCE8FF];
    const inks = [0xFF07734B, 0xFF7F6000, 0xFFB3261E, 0xFF1746B8];
    _edit(() => tab.condRules.add(CondRule(g, op, value, fills[look], inks[look])));
  }

  Future<void> _addChart() async {
    if (!_settle()) return;
    final g = _dataRange;
    if (g.rowCount < 2 || g.colCount < 2) return context.toast('Select a table with headings in its first row and column');
    final type = await _pickChartType(null);
    if (type == null || !mounted) return;
    final title = await askText(context, 'Chart title', hint: 'Optional', action: 'Add');
    if (title == null) return;
    _edit(() {
      final c = SheetChart(type: type, title: title.trim(), range: g, x: _h.offset / _zoom + 24, y: _v.offset / _zoom + 24);
      tab.charts.add(c);
      _chartId = c.id;
    });
  }

  Future<ChartType?> _pickChartType(ChartType? now) => pickFrom<ChartType>(context, 'Chart type', [
        for (final t in ChartType.values)
          MenuEntry(
              t,
              t.label,
              switch (t) {
                ChartType.column => Icons.bar_chart_rounded,
                ChartType.bar => Icons.align_horizontal_left_rounded,
                ChartType.line => Icons.show_chart_rounded,
                ChartType.area => Icons.area_chart_rounded,
                ChartType.pie => Icons.pie_chart_rounded,
                ChartType.donut => Icons.donut_large_rounded,
              },
              selected: t == now),
      ]);

  Future<void> _chartMenu(SheetChart c, [Offset? at]) async {
    const entries = [
      MenuEntry('type', 'Change type', Icons.insert_chart_outlined_rounded),
      MenuEntry('title', 'Edit title', Icons.edit_outlined),
      MenuEntry('range', 'Data range', Icons.grid_on_rounded),
      MenuEntry('delete', 'Delete', Icons.delete_outline_rounded, danger: true),
    ];
    final v = await chooseFrom<String>(context, c.title.isEmpty ? 'Chart' : c.title, entries, at);
    if (v == null || !mounted) return;
    switch (v) {
      case 'type':
        final t = await _pickChartType(c.type);
        if (t != null) _edit(() => c.type = t);
      case 'title':
        final s = await askText(context, 'Chart title', initial: c.title);
        if (s != null) _edit(() => c.title = s.trim());
      case 'range':
        final s = await askText(context, 'Data range', initial: c.range.label, hint: 'A1:D10');
        if (s == null || !mounted) return;
        final g = CellRange.parse(s);
        if (g == null || g.rowCount < 2 || g.colCount < 2 || g.right >= tab.colCount) return context.toast('Enter a range such as A1:D10');
        _edit(() => c.range = g);
      case 'delete':
        _edit(() => tab.charts.remove(c));
    }
  }

  // ----------------------------------------------------------------- menus

  Future<void> _cellMenu([Offset? at]) async {
    if (!_settle()) return;
    final g = _sel;
    final wholeRows = g.colCount == tab.colCount;
    final wholeCols = g.rowCount == tab.rowCount;
    String key(String k) => isApple ? '⌘$k' : 'Ctrl+$k';
    String many(int n, String one) => n == 1 ? one : '$n ${one}s';
    final rows = many(g.rowCount, 'row'), cols = many(g.colCount, 'column');
    final v = await chooseFrom<String>(context, g.label, [
      MenuEntry('cut', 'Cut', Icons.content_cut_rounded, hint: key('X')),
      MenuEntry('copy', 'Copy', Icons.copy_rounded, hint: key('C')),
      MenuEntry('paste', 'Paste', Icons.content_paste_rounded, hint: key('V')),
      MenuEntry('values', 'Paste values only', Icons.content_paste_go_rounded, hint: isApple ? '⇧⌘V' : 'Ctrl+Shift+V'),
      null,
      if (!wholeCols) ...[
        MenuEntry('ra', 'Insert $rows above', Icons.add_rounded),
        MenuEntry('rb', 'Insert $rows below', Icons.add_rounded),
      ],
      if (!wholeRows) ...[
        MenuEntry('ca', 'Insert $cols before', Icons.add_rounded),
        MenuEntry('cb', 'Insert $cols after', Icons.add_rounded),
      ],
      null,
      if (!wholeCols) MenuEntry('rd', 'Delete $rows', Icons.delete_outline_rounded, danger: true),
      if (!wholeRows) MenuEntry('cd', 'Delete $cols', Icons.delete_outline_rounded, danger: true),
      const MenuEntry('clear', 'Clear contents', Icons.backspace_outlined, hint: 'Del'),
      const MenuEntry('format', 'Clear contents and format', Icons.format_clear_rounded),
      null,
      if (!wholeRows && !wholeCols) ...[
        MenuEntry('down', 'Fill down', Icons.south_rounded, hint: key('D')),
        MenuEntry('right', 'Fill right', Icons.east_rounded, hint: key('R')),
        const MenuEntry('sort', 'Sort', Icons.sort_rounded),
        const MenuEntry('filter', 'Filter', Icons.filter_alt_outlined),
        const MenuEntry('merge', 'Merge or unmerge', Icons.call_merge_rounded),
        const MenuEntry('number', 'Number format', Icons.pin_outlined),
      ],
      if (wholeRows || at == null && !wholeCols) ...[
        const MenuEntry('rh', 'Row height', Icons.height_rounded),
        const MenuEntry('hr', 'Hide rows', Icons.visibility_off_outlined),
      ],
      if (_hasHidden(rows: true)) const MenuEntry('ur', 'Unhide rows', Icons.visibility_outlined),
      if (wholeCols) const MenuEntry('sort', 'Sort', Icons.sort_rounded),
      if (wholeCols || at == null && !wholeRows) ...[
        const MenuEntry('cw', 'Column width', Icons.width_normal_rounded),
        const MenuEntry('fit', 'Fit column to content', Icons.fit_screen_rounded),
        const MenuEntry('hc', 'Hide columns', Icons.visibility_off_outlined),
      ],
      if (_hasHidden(rows: false)) const MenuEntry('uc', 'Unhide columns', Icons.visibility_outlined),
    ], at);
    if (v == null || !mounted) return;
    switch (v) {
      case 'cut':
        await _copy(cut: true);
      case 'copy':
        await _copy();
      case 'paste':
        await _paste();
      case 'values':
        await _paste(valuesOnly: true);
      case 'clear':
        _clear();
      case 'format':
        _clear(formats: true);
      case 'down':
        _fill(down: true);
      case 'right':
        _fill(down: false);
      case 'ra' || 'rb':
        _insertLines(rows: true, after: v == 'rb');
      case 'ca' || 'cb':
        _insertLines(rows: false, after: v == 'cb');
      case 'rd' || 'cd':
        _deleteLines(rows: v == 'rd');
      case 'rh' || 'cw':
        await _resize(rows: v == 'rh');
      case 'hr' || 'hc':
        _hideLines(rows: v == 'hr');
      case 'ur' || 'uc':
        _unhideLines(rows: v == 'ur');
      case 'fit':
        _autoFit();
      case 'sort':
        await _sort();
      case 'filter':
        await _filter();
      case 'merge':
        _merge();
      case 'number':
        await _pickFormat();
    }
  }

  Future<void> _more() async {
    if (!_settle()) return;
    final filtered = tab.hiddenRows.isNotEmpty;
    final v = await pickFrom<String>(context, widget.file.name, [
      const MenuEntry('share', 'Share or export', Icons.ios_share_rounded),
      const MenuEntry('import', 'Import sheets from Excel', Icons.file_download_outlined),
      const MenuEntry('history', 'Version history', Icons.history_rounded),
      const MenuEntry('version', 'Save a named version', Icons.bookmark_add_outlined),
      const MenuEntry('find', 'Find and replace', Icons.search_rounded),
      const MenuEntry('sort', 'Sort', Icons.sort_rounded),
      const MenuEntry('filter', 'Filter', Icons.filter_alt_outlined),
      if (filtered) const MenuEntry('unfilter', 'Show all rows', Icons.filter_alt_off_outlined),
      const MenuEntry('chart', 'Add chart', Icons.insert_chart_outlined_rounded),
      const MenuEntry('cond', 'Highlight cells by rule', Icons.format_color_fill_rounded),
      const MenuEntry('list', 'Drop-down list', Icons.arrow_drop_down_circle_outlined),
      const MenuEntry('freeze', 'Freeze rows and columns', Icons.ac_unit_rounded),
      const MenuEntry('zoom', 'Zoom', Icons.zoom_in_rounded),
    ]);
    if (v == null || !mounted) return;
    switch (v) {
      case 'share':
        await shareFlow(context, widget.file, beforeExport: session.commit);
      case 'import':
        await _import();
      case 'history':
        await openHistory(context, widget.store, widget.file, session: session);
      case 'version':
        await nameVersion(context, session);
      case 'find':
        await _findReplace();
      case 'sort':
        await _sort();
      case 'filter':
        await _filter();
      case 'unfilter':
        _edit(tab.hiddenRows.clear);
      case 'chart':
        await _addChart();
      case 'cond':
        await _addCondRule();
      case 'list':
        await _addListRule();
      case 'freeze':
        final p = _anchor;
        final f = await pickFrom<String>(context, 'Freeze', [
          const MenuEntry('row', 'First row', null),
          const MenuEntry('col', 'First column', null),
          if (p.row > 0 || p.col > 0) MenuEntry('here', 'Everything above and left of ${CellRange.between(p, p).label}', null),
          const MenuEntry('none', 'Nothing', null),
        ]);
        if (f == null) return;
        _edit(() {
          tab.freezeRows = f == 'row' ? 1 : f == 'here' ? math.min(p.row, 10) : 0;
          tab.freezeCols = f == 'col' ? 1 : f == 'here' ? math.min(p.col, 4) : 0;
        });
      case 'zoom':
        final z = await pickFrom<double>(context, 'Zoom', [
          for (final z in const [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]) MenuEntry(z, '${(z * 100).round()}%', null, selected: z == _zoom),
        ]);
        if (z != null) setState(() => _zoom = z);
    }
  }

  Future<void> _findReplace() async {
    final find = TextEditingController();
    final replace = TextEditingController();
    final action = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Find and replace'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: find, autofocus: true, decoration: const InputDecoration(labelText: 'Find')),
          const SizedBox(height: 10),
          TextField(controller: replace, decoration: const InputDecoration(labelText: 'Replace with')),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, 'all'), child: const Text('Replace all')),
          FilledButton(onPressed: () => Navigator.pop(c, 'find'), child: const Text('Find next')),
        ],
      ),
    );
    final q = find.text, w = replace.text;
    // The dialog is still animating out, so release the fields afterwards.
    Future.delayed(const Duration(seconds: 1), () {
      find.dispose();
      replace.dispose();
    });
    if (action == null || q.isEmpty || !mounted) return;
    bool has(int k) {
      final p = CellPos.fromKey(k);
      return tab.cells[k]!.raw.toLowerCase().contains(q.toLowerCase()) ||
          engine.display(tab, p.row, p.col).toLowerCase().contains(q.toLowerCase());
    }

    if (action == 'find') {
      final keys = tab.cells.keys.where((k) => tab.cells[k]!.raw.isNotEmpty && has(k)).toList()..sort();
      if (keys.isEmpty) return context.toast('No matches in this sheet');
      final next = CellPos.fromKey(keys.firstWhere((k) => k > _anchor.key, orElse: () => keys.first));
      _select(next);
      _show(next);
      return;
    }
    final re = RegExp(RegExp.escape(q), caseSensitive: false);
    var n = 0;
    _edit(() {
      for (final k in tab.cells.keys.toList()) {
        final cell = tab.cells[k]!;
        if (cell.isFormula || !re.hasMatch(cell.raw)) continue;
        final p = CellPos.fromKey(k);
        tab.setRaw(p.row, p.col, cell.raw.replaceAll(re, w));
        n++;
      }
    });
    context.toast('$n ${n == 1 ? 'cell' : 'cells'} changed');
  }

  // ----------------------------------------------------------------- tabs

  /// Adds the sheets of a file from the device after the ones here.
  Future<void> _import() async {
    final r = await importInto(context, widget.store, widget.file);
    if (r == null || !mounted) return;
    final from = SheetContent.fromJson(r.content);
    // Names must differ from those here, and formulas have to follow.
    final taken = {for (final t in [...book.tabs, ...from.tabs]) t.name.toLowerCase()};
    for (final t in from.tabs) {
      if (!book.tabs.any((x) => x.name.toLowerCase() == t.name.toLowerCase())) continue;
      var i = 2;
      while (taken.contains('${t.name} $i'.toLowerCase())) {
        i++;
      }
      final name = '${t.name} $i';
      taken.add(name.toLowerCase());
      SheetOps.renameTab(from, t, name);
    }
    session.commit();
    _edit(() {
      final at = book.tabs.length;
      book.tabs.addAll(from.tabs);
      book.active = at;
      _area = null;
      _anchor = _extent = const CellPos(0, 0);
    });
    session.touch(now: true);
    context.toast('${from.tabs.length} ${from.tabs.length == 1 ? 'sheet' : 'sheets'} imported. Undo takes them out again.');
  }

  String _freeName(String base) {
    final names = book.tabs.map((t) => t.name.toLowerCase()).toSet();
    if (!names.contains(base.toLowerCase())) return base;
    var i = 2;
    while (names.contains('$base $i'.toLowerCase())) {
      i++;
    }
    return '$base $i';
  }

  void _openTab(int i) {
    if (_editing) _commit();
    if (_editing) return;
    _gridFocus.requestFocus();
    setState(() {
      book.active = i;
      _area = null;
      _anchor = _extent = const CellPos(0, 0);
      _chartId = null;
      _measure();
      _input.text = tab.raw(0, 0);
    });
    if (_h.hasClients) _h.jumpTo(0);
    if (_v.hasClients) _v.jumpTo(0);
    _repaint.value++;
    session.touch();
  }

  Future<void> _tabMenu(int i, [Offset? at]) async {
    if (!_settle()) return;
    final t = book.tabs[i];
    final v = await chooseFrom<String>(context, t.name, [
      const MenuEntry('rename', 'Rename', Icons.edit_outlined),
      const MenuEntry('copy', 'Duplicate', Icons.copy_all_rounded),
      if (i > 0) const MenuEntry('left', 'Move left', Icons.arrow_back_rounded),
      if (i < book.tabs.length - 1) const MenuEntry('right', 'Move right', Icons.arrow_forward_rounded),
      if (book.tabs.length > 1) const MenuEntry('delete', 'Delete', Icons.delete_outline_rounded, danger: true),
    ], at);
    if (v == null || !mounted) return;
    switch (v) {
      case 'rename':
        final s = (await askText(context, 'Rename sheet', initial: t.name))?.trim();
        if (s == null || s.isEmpty || s == t.name || !mounted) return;
        if (book.tabs.any((o) => o != t && o.name.toLowerCase() == s.toLowerCase())) return context.toast('Another sheet already has this name');
        _edit(() => SheetOps.renameTab(book, t, s));
      case 'copy':
        _edit(() {
          book.tabs.insert(i + 1, SheetTab.fromJson(t.toJson())..name = _freeName('${t.name} copy'));
          book.active = i + 1;
        });
      case 'left' || 'right':
        final to = v == 'left' ? i - 1 : i + 1;
        _edit(() {
          book.tabs
            ..removeAt(i)
            ..insert(to, t);
          book.active = to;
        });
      case 'delete':
        if (!await confirm(context, 'Delete ${t.name}?', 'Everything on this sheet will be removed. You can undo this while the file is open.', 'Delete')) return;
        _edit(() {
          book.tabs.removeAt(i);
          book.active = math.min(book.active, book.tabs.length - 1);
          _area = null;
      _anchor = _extent = const CellPos(0, 0);
        });
    }
  }

  // ----------------------------------------------------------------- view

  @override
  Widget build(BuildContext context) => Focus(
          focusNode: _gridFocus,
          autofocus: true,
          onKeyEvent: _key,
          child: Scaffold(
            appBar: EditorBar(session: session, actions: [
              IconButton(tooltip: 'More', icon: const Icon(Icons.more_vert_rounded), onPressed: _more),
            ]),
            body: Column(children: [
              _formulaBar(),
              Expanded(child: _grid()),
              SafeArea(top: false, child: Column(mainAxisSize: MainAxisSize.min, children: [_toolbar(), _tabs()])),
            ]),
          ),
        );

  Widget _formulaBar() {
    final token = _editing && _input.text.startsWith('=')
        ? RegExp(r'(?:^|[^A-Za-z0-9_.$"])([A-Za-z][A-Za-z.]*)$').firstMatch(_input.text.substring(0, _input.selection.isValid ? _input.selection.end : _input.text.length))?.group(1)
        : null;
    final hints = token == null ? const <String>[] : SheetEngine.functionNames.where((f) => f.startsWith(token.toUpperCase())).take(12).toList();
    final list = _listRule(_anchor.row, _anchor.col);
    return Material(
      color: context.colors.surface,
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
          Tooltip(
            message: 'Go to cell',
            child: InkWell(
              canRequestFocus: false,
              onTap: _goTo,
              child: SizedBox(
                width: 72,
                height: 40,
                child: Center(
                    child: Text(_sel.label, textAlign: TextAlign.center, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13))),
              ),
            ),
          ),
          ToolButton(Icons.functions_rounded, 'Functions', _functions),
          Expanded(
            child: TextField(
              controller: _input,
              focusNode: _inputFocus,
              minLines: 1,
              maxLines: 4,
              textInputAction: TextInputAction.done,
              autocorrect: false,
              enableSuggestions: false,
              selectAllOnFocus: false,
              onTapOutside: (_) {},
              style: const TextStyle(fontSize: 15),
              decoration: const InputDecoration(
                  hintText: 'Value or =formula',
                  isDense: true,
                  filled: false,
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                  contentPadding: EdgeInsets.symmetric(vertical: 12, horizontal: 4)),
              onChanged: _typed,
              onEditingComplete: _nextFromKeyboard,
            ),
          ),
          if (list != null && !_editing) ToolButton(Icons.arrow_drop_down_circle_outlined, 'Choose a value', _dropDown),
          if (_editing) ...[
            ToolButton(Icons.close_rounded, 'Cancel', _cancel),
            ToolButton(Icons.check_rounded, 'Done', _commit, color: Brand.of(FileKind.spreadsheet)),
          ],
        ]),
        if (hints.isNotEmpty)
          SizedBox(
            height: 44,
            child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 12), children: [
              for (final h in hints) Padding(padding: const EdgeInsets.only(right: 8), child: ActionChip(label: Text(h), onPressed: () => _useFunction(h, token!))),
            ]),
          ),
        Divider(height: 1, color: context.colors.outlineVariant),
      ]),
    );
  }

  void _typed(String _) {
    _refSpan = null;
    _refRange = null;
    setState(() => _editing = true);
    _repaint.value++;
  }

  /// The on-screen keyboard's action key. Keeps the keyboard open so a column
  /// can be filled quickly.
  void _nextFromKeyboard() {
    final field = _editor;
    _commit(down: 1);
    if (_editing) return;
    field.requestFocus();
    _input.selection = TextSelection(baseOffset: 0, extentOffset: _input.text.length);
    setState(() {
      _editing = true;
      _quick = true;
    });
  }

  void _useFunction(String name, String token) {
    final end = _input.selection.isValid ? _input.selection.end : _input.text.length;
    final text = _input.text.replaceRange(end - token.length, end, '$name(');
    _input.value = TextEditingValue(text: text, selection: TextSelection.collapsed(offset: end - token.length + name.length + 1));
    _refSpan = null;
    _editor.requestFocus();
    setState(() {});
  }

  Future<void> _functions() async {
    final f = await pickFrom<String>(context, 'Functions', [for (final n in SheetEngine.functionNames) MenuEntry(n, n, null)]);
    if (f == null) return;
    if (!_input.text.startsWith('=')) _input.text = '=';
    final end = _editing && _input.selection.isValid ? _input.selection.end : _input.text.length;
    final text = _input.text.replaceRange(end, end, '$f(');
    _input.value = TextEditingValue(text: text, selection: TextSelection.collapsed(offset: end + f.length + 1));
    setState(() {
      _editing = true;
      _quick = false;
    });
    _refSpan = null;
    _inputFocus.requestFocus();
  }

  Widget _grid() => LayoutBuilder(builder: (context, box) {
        _view = box.biggest;
        final colors = context.colors;
        Widget scroller = SingleChildScrollView(
          controller: _v,
          child: SingleChildScrollView(
            controller: _h,
            scrollDirection: Axis.horizontal,
            child: ColoredBox(
              color: Colors.transparent,
              child: SizedBox(
                  width: math.max(box.maxWidth, (_cols.total + _rowHeader + 60) * _zoom),
                  height: math.max(box.maxHeight, (_rows.total + _colHeader + 60) * _zoom)),
            ),
          ),
        );
        if (isDesktop) {
          scroller = Scrollbar(
            controller: _h,
            thumbVisibility: true,
            notificationPredicate: (n) => n.depth == 1,
            child: Scrollbar(controller: _v, thumbVisibility: true, child: scroller),
          );
        }
        return ClipRect(
          child: Stack(key: _gridKey, fit: StackFit.expand, children: [
            Positioned.fill(child: CustomPaint(painter: _GridPainter(this, colors, Listenable.merge([_h, _v, _repaint, _input])))),
            Positioned.fill(
              child: ValueListenableBuilder(
                valueListenable: _cursor,
                builder: (context, cursor, child) => MouseRegion(cursor: cursor, onHover: _hover, child: child),
                child: Listener(
                  onPointerDown: _down,
                  onPointerMove: (e) {
                    if (e.kind == PointerDeviceKind.mouse) _dragTo(e.localPosition);
                  },
                  onPointerUp: _up,
                  onPointerCancel: (_) => _dragEnd(cancelled: true),
                  child: GestureDetector(
                    // The mouse is handled above, from the moment it is pressed.
                    supportedDevices: const {PointerDeviceKind.touch, PointerDeviceKind.stylus, PointerDeviceKind.invertedStylus, PointerDeviceKind.unknown},
                    onTapUp: _tap,
                    onLongPressStart: (d) {
                      final p = _hit(d.localPosition);
                      if (_editing) return;
                      HapticFeedback.selectionClick();
                      if (_onRowHeader(d.localPosition)) {
                        _selectLines(p.row, p.row, rows: true);
                      } else if (_onColHeader(d.localPosition)) {
                        _selectLines(p.col, p.col, rows: false);
                      } else if (!_sel.contains(p.row, p.col)) {
                        _select(p);
                      }
                    },
                    onLongPressMoveUpdate: (d) {
                      if (!_editing && _sel.rowCount < tab.rowCount && _sel.colCount < tab.colCount) _select(_hit(d.localPosition), extend: true);
                    },
                    onLongPressEnd: (_) {
                      if (!_editing) _cellMenu();
                    },
                    child: ScrollConfiguration(behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false), child: scroller),
                  ),
                ),
              ),
            ),
            for (final c in tab.charts) _chart(c),
            if (!_editing) _fillHandle(),
            if (_editing) _cellEditor(),
          ]),
        );
      });

  Widget _fillHandle() => AnimatedBuilder(
        animation: Listenable.merge([_h, _v, _repaint]),
        builder: (context, _) {
          if (!_h.hasClients || !_v.hasClients) return const SizedBox.shrink();
          final g = _sel;
          final r = _screenRect(g);
          final hidden = g.rowCount == tab.rowCount || g.colCount == tab.colCount || r.bottom < _colHeader * _zoom || r.right < _rowHeader * _zoom;
          // The handle stays while it is dragged, even when scrolled away.
          if (hidden && _drag != _Drag.fill) return const SizedBox.shrink();
          final reach = isDesktop ? 12.0 : 40.0;
          return Positioned(
            left: r.right - reach / 2,
            top: r.bottom - reach / 2,
            width: reach,
            height: reach,
            child: MouseRegion(
              cursor: SystemMouseCursors.precise,
              child: GestureDetector(
                key: const ValueKey('fill handle'),
                behavior: HitTestBehavior.opaque,
                dragStartBehavior: DragStartBehavior.down,
                onDoubleTap: _fillBeside,
                onPanStart: (_) => _drag = _Drag.fill,
                onPanUpdate: (d) {
                  final grid = _gridKey.currentContext?.findRenderObject();
                  if (grid is RenderBox) _dragTo(grid.globalToLocal(d.globalPosition));
                },
                onPanEnd: (_) => _dragEnd(),
                onPanCancel: () {
                  if (_drag == _Drag.fill) _dragEnd(cancelled: true);
                },
                child: Center(
                  child: Container(
                      width: isDesktop ? 9 : 14,
                      height: isDesktop ? 9 : 14,
                      decoration: BoxDecoration(
                          color: Brand.of(FileKind.spreadsheet),
                          shape: isDesktop ? BoxShape.rectangle : BoxShape.circle,
                          border: Border.all(color: Colors.white, width: isDesktop ? 1 : 2))),
                ),
              ),
            ),
          );
        },
      );

  /// The text field laid over the cell that is being edited.
  Widget _cellEditor() => Positioned(
        left: _rowHeader * _zoom,
        top: _colHeader * _zoom,
        right: 0,
        bottom: 0,
        child: ClipRect(
          child: AnimatedBuilder(
            animation: Listenable.merge([_h, _v]),
            builder: (context, field) {
              final m = tab.mergeAt(_anchor.row, _anchor.col);
              final r = _screenRect(m ?? CellRange.between(_anchor, _anchor)).translate(-_rowHeader * _zoom, -_colHeader * _zoom);
              return Stack(children: [
                Positioned(
                  left: r.left,
                  top: r.top,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                        minWidth: r.width, minHeight: r.height, maxWidth: math.max(r.width, _view.width - _rowHeader * _zoom - math.max(0, r.left) - 4)),
                    child: field,
                  ),
                ),
              ]);
            },
            child: _cellField(),
          ),
        ),
      );

  Widget _cellField() {
    final st = _style;
    final size = (st.size ?? 11) * 1.25 * _zoom;
    final fill = st.fill == null ? context.colors.surface : Color(st.fill!);
    final ink = fill.computeLuminance() > 0.4 ? Brand.navy : context.colors.onSurface;
    final height = _rows.size(_anchor.row) * _zoom;
    return DecoratedBox(
      decoration: BoxDecoration(color: fill, border: Border.all(color: Brand.of(FileKind.spreadsheet), width: 2)),
      child: IntrinsicWidth(
        child: TextField(
          key: const ValueKey('cell editor'),
          controller: _input,
          focusNode: _cellFocus,
          maxLines: null,
          textAlignVertical: TextAlignVertical.center,
          textInputAction: TextInputAction.done,
          autocorrect: false,
          enableSuggestions: false,
          selectAllOnFocus: false,
          onTapOutside: (_) {},
          style: TextStyle(
              fontSize: size,
              height: 1.2,
              color: st.color == null ? ink : Color(st.color!),
              fontWeight: st.bold ? FontWeight.w700 : FontWeight.w400,
              fontStyle: st.italic ? FontStyle.italic : FontStyle.normal),
          decoration: InputDecoration(
              isDense: true,
              filled: false,
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
              contentPadding: EdgeInsets.symmetric(horizontal: 5, vertical: math.max(0, (height - size * 1.2) / 2))),
          onChanged: _typed,
          onEditingComplete: _nextFromKeyboard,
        ),
      ),
    );
  }

  Widget _chart(SheetChart c) => AnimatedBuilder(
        key: ValueKey(c.id),
        animation: Listenable.merge([_h, _v, _repaint]),
        builder: (context, _) {
          final dx = _h.hasClients ? _h.offset : 0.0;
          final dy = _v.hasClients ? _v.offset : 0.0;
          final on = _chartId == c.id;
          return Positioned(
            left: (_rowHeader + c.x) * _zoom - dx,
            top: (_colHeader + c.y) * _zoom - dy,
            width: c.w * _zoom,
            height: c.h * _zoom,
            child: GestureDetector(
              onTap: () {
                if (!_settle()) return;
                _gridFocus.requestFocus();
                on && !isDesktop ? _chartMenu(c) : setState(() => _chartId = c.id);
              },
              onDoubleTap: isDesktop ? () => _chartMenu(c) : null,
              onSecondaryTapUp: (d) {
                setState(() => _chartId = c.id);
                _chartMenu(c, d.globalPosition);
              },
              onPanUpdate: !on
                  ? null
                  : (d) {
                      c.x = math.max(0, c.x + d.delta.dx / _zoom);
                      c.y = math.max(0, c.y + d.delta.dy / _zoom);
                      _repaint.value++;
                    },
              onPanEnd: !on ? null : (_) => session.touch(),
              child: Stack(children: [
                Positioned.fill(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: on ? Brand.blue : const Color(0xFFD5DCEB), width: on ? 2 : 1)),
                    child: CustomPaint(painter: CallbackPainter((canvas, size) {
                      canvas
                        ..save()
                        ..scale(_zoom);
                      paintChart(canvas, Offset.zero & (size / _zoom), sheetChartData(engine, tab, c));
                      canvas.restore();
                    })),
                  ),
                ),
                if (on) ...[
                  Positioned(
                    right: 0,
                    bottom: 0,
                    width: 44,
                    height: 44,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onPanUpdate: (d) {
                        c.w = math.max(160, c.w + d.delta.dx / _zoom);
                        c.h = math.max(120, c.h + d.delta.dy / _zoom);
                        _repaint.value++;
                      },
                      onPanEnd: (_) => session.touch(),
                      child: const Align(alignment: Alignment.bottomRight, child: Icon(Icons.open_in_full_rounded, size: 20, color: Brand.blue)),
                    ),
                  ),
                  Positioned(
                      right: 0,
                      top: 0,
                      child: IconButton(tooltip: 'Chart options', color: Brand.blue, icon: const Icon(Icons.more_horiz_rounded), onPressed: () => _chartMenu(c))),
                ],
              ]),
            ),
          );
        },
      );

  Widget _toolbar() {
    final s = _style;
    void toggle(String k, bool on) => _patch({k: on ? null : true});
    return ToolStrip(children: [
      ToolButton(Icons.format_bold_rounded, 'Bold', () => toggle('b', s.bold), active: s.bold),
      ToolButton(Icons.format_italic_rounded, 'Italic', () => toggle('i', s.italic), active: s.italic),
      ToolButton(Icons.format_underlined_rounded, 'Underline', () => toggle('u', s.underline), active: s.underline),
      ToolButton(Icons.strikethrough_s_rounded, 'Strikethrough', () => toggle('s', s.strike), active: s.strike),
      ToolButton(Icons.format_color_text_rounded, 'Text colour', () async {
        final (ok, c) = await pickColor(context, 'Text colour', current: s.color);
        if (ok) _patch({'c': c});
      }),
      ToolButton(Icons.format_color_fill_rounded, 'Fill colour', () async {
        final (ok, c) = await pickColor(context, 'Fill colour', current: s.fill);
        if (ok) _patch({'bg': c});
      }),
      ToolButton(Icons.border_all_rounded, 'Borders', _borders, active: s.borders != 0),
      ToolButton(Icons.format_size_rounded, 'Text size', () async {
        final v = await pickFrom<double>(context, 'Text size', [
          for (final z in const [8.0, 9.0, 10.0, 11.0, 12.0, 14.0, 16.0, 18.0, 22.0, 28.0]) MenuEntry(z, z.toStringAsFixed(0), null, selected: z == (s.size ?? 11)),
        ]);
        if (v != null) _patch({'z': v == 11 ? null : v});
      }),
      const ToolDivider(),
      ToolButton(Icons.format_align_left_rounded, 'Align left', () => _patch({'a': s.align == 'left' ? null : 'left'}), active: s.align == 'left'),
      ToolButton(Icons.format_align_center_rounded, 'Align centre', () => _patch({'a': s.align == 'center' ? null : 'center'}), active: s.align == 'center'),
      ToolButton(Icons.format_align_right_rounded, 'Align right', () => _patch({'a': s.align == 'right' ? null : 'right'}), active: s.align == 'right'),
      ToolButton(Icons.wrap_text_rounded, 'Wrap text', () => toggle('w', s.wrap), active: s.wrap),
      ToolButton(Icons.call_merge_rounded, 'Merge or unmerge', _merge, active: tab.mergeAt(_anchor.row, _anchor.col) != null),
      const ToolDivider(),
      ToolButton(Icons.pin_outlined, 'Number format', _pickFormat, active: s.format != 'general'),
      ToolButton(Icons.keyboard_double_arrow_left_rounded, 'Fewer decimals', () => _decimals(-1)),
      ToolButton(Icons.keyboard_double_arrow_right_rounded, 'More decimals', () => _decimals(1)),
      const ToolDivider(),
      ToolButton(Icons.sort_rounded, 'Sort', _sort),
      ToolButton(Icons.filter_alt_outlined, 'Filter', _filter, active: tab.hiddenRows.isNotEmpty),
      ToolButton(Icons.insert_chart_outlined_rounded, 'Add chart', _addChart),
      ToolButton(Icons.more_horiz_rounded, 'Cell options', _cellMenu),
    ]);
  }

  Widget _tabs() {
    final g = _sel;
    String summary = '';
    if (!g.isSingle) {
      var n = 0, count = 0;
      var sum = 0.0;
      for (final p in _cells(g).take(20000)) {
        final v = engine.value(tab, p.row, p.col);
        if (v != null) count++;
        if (v is double) {
          n++;
          sum += v;
        }
      }
      summary = n > 0 ? 'Sum ${formatGeneral(sum)}   Average ${formatGeneral(sum / n)}   Count $count' : 'Count $count';
    }
    return Material(
      color: context.colors.surface,
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        if (summary.isNotEmpty)
          Padding(
              padding: const EdgeInsets.fromLTRB(14, 6, 14, 0),
              child: Align(alignment: Alignment.centerRight, child: Text(summary, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: context.colors.onSurfaceVariant)))),
        SizedBox(
          height: 48,
          child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 6), children: [
            IconButton(
                tooltip: 'Add sheet',
                icon: const Icon(Icons.add_rounded),
                onPressed: () => _edit(() {
                      var i = book.tabs.length + 1;
                      while (book.tabs.any((t) => t.name == 'Sheet$i')) {
                        i++;
                      }
                      book.tabs.add(SheetTab('Sheet$i'));
                      book.active = book.tabs.length - 1;
                      _area = null;
      _anchor = _extent = const CellPos(0, 0);
                    })),
            for (final (i, t) in book.tabs.indexed)
              GestureDetector(
                onLongPress: () => _tabMenu(i),
                onSecondaryTapUp: (d) => _tabMenu(i, d.globalPosition),
                child: TextButton.icon(
                  onPressed: () => i == book.active ? _tabMenu(i) : _openTab(i),
                  style: TextButton.styleFrom(
                      foregroundColor: i == book.active ? Brand.of(FileKind.spreadsheet) : context.colors.onSurfaceVariant,
                      backgroundColor: i == book.active ? context.colors.surfaceContainerHighest : null),
                  iconAlignment: IconAlignment.end,
                  icon: i == book.active ? const Icon(Icons.arrow_drop_down_rounded, size: 18) : const SizedBox.shrink(),
                  label: Text(t.name),
                ),
              ),
          ]),
        ),
      ]),
    );
  }
}

class _GridPainter extends CustomPainter {
  _GridPainter(this.s, this.colors, Listenable repaint) : super(repaint: repaint);
  final _SheetEditorState s;
  final ColorScheme colors;

  @override
  void paint(Canvas canvas, Size size) {
    final tab = s.tab;
    final z = s._zoom;
    final sx = s._h.hasClients ? s._h.offset / z : 0.0;
    final sy = s._v.hasClients ? s._v.offset / z : 0.0;
    final w = size.width / z, h = size.height / z;
    final fr = tab.freezeRows, fc = tab.freezeCols;
    final fw = s._cols.starts[fc], fh = s._rows.starts[fr];
    canvas
      ..save()
      ..scale(z)
      ..drawRect(Rect.fromLTWH(0, 0, w, h), Paint()..color = colors.surface);

    final left = _rowHeader + fw, top = _colHeader + fh;
    // First and last visible scrolled row and column.
    final r0 = math.max(fr, s._rows.at(sy + fh));
    final r1 = s._rows.at(sy + h - _colHeader);
    final c0 = math.max(fc, s._cols.at(sx + fw));
    final c1 = s._cols.at(sx + w - _rowHeader);

    void region(Rect clip, int ra, int rb, int ca, int cb, double dx, double dy) {
      if (clip.width <= 0 || clip.height <= 0 || rb < ra || cb < ca) return;
      canvas
        ..save()
        ..clipRect(clip);
      _cells(canvas, ra, rb, ca, cb, dx, dy);
      _selection(canvas, dx, dy);
      canvas.restore();
    }

    region(Rect.fromLTRB(left, top, w, h), r0, r1, c0, c1, _rowHeader - sx, _colHeader - sy);
    region(Rect.fromLTRB(left, _colHeader, w, top), 0, fr - 1, c0, c1, _rowHeader - sx, _colHeader);
    region(Rect.fromLTRB(_rowHeader, top, left, h), r0, r1, 0, fc - 1, _rowHeader, _colHeader - sy);
    region(Rect.fromLTRB(_rowHeader, _colHeader, left, top), 0, fr - 1, 0, fc - 1, _rowHeader, _colHeader);

    final edge = Paint()
      ..color = colors.onSurfaceVariant.withValues(alpha: 0.6)
      ..strokeWidth = 1.5;
    if (fr > 0) canvas.drawLine(Offset(0, top), Offset(w, top), edge);
    if (fc > 0) canvas.drawLine(Offset(left, 0), Offset(left, h), edge);

    _headers(canvas, w, h, sx, sy, r0, r1, c0, c1, left, top);
    canvas.restore();
  }

  void _headers(Canvas canvas, double w, double h, double sx, double sy, int r0, int r1, int c0, int c1, double left, double top) {
    final tab = s.tab;
    final bg = Paint()..color = colors.surfaceContainerHighest;
    final hot = Paint()..color = Brand.of(FileKind.spreadsheet).withValues(alpha: 0.25);
    final line = Paint()..color = colors.outlineVariant;
    final g = s._sel;
    void label(String t, Rect r, bool on) {
      canvas.drawRect(r, on ? hot : bg);
      canvas.drawRect(
          r,
          Paint()
            ..color = line.color
            ..style = PaintingStyle.stroke
            ..strokeWidth = 0.7);
      final p = TextPainter(
          text: TextSpan(text: t, style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant, fontWeight: on ? FontWeight.w700 : FontWeight.w500)),
          textDirection: TextDirection.ltr)
        ..layout();
      p.paint(canvas, r.center - Offset(p.width / 2, p.height / 2));
    }

    canvas.drawRect(Rect.fromLTWH(0, 0, w, _colHeader), bg);
    canvas.drawRect(Rect.fromLTWH(0, 0, _rowHeader, h), bg);
    void column(int c, double dx) {
      if (s._cols.size(c) == 0) return;
      label(columnName(c), Rect.fromLTWH(_rowHeader + s._cols.starts[c] - dx, 0, s._cols.size(c), _colHeader), c >= g.left && c <= g.right);
    }

    void row(int r, double dy) {
      if (s._rows.size(r) == 0) return;
      label('${r + 1}', Rect.fromLTWH(0, _colHeader + s._rows.starts[r] - dy, _rowHeader, s._rows.size(r)), r >= g.top && r <= g.bottom);
    }

    canvas
      ..save()
      ..clipRect(Rect.fromLTRB(left, 0, w, _colHeader));
    for (var c = c0; c <= c1; c++) {
      column(c, sx);
    }
    canvas.restore();
    for (var c = 0; c < tab.freezeCols; c++) {
      column(c, 0);
    }
    canvas
      ..save()
      ..clipRect(Rect.fromLTRB(0, top, _rowHeader, h));
    for (var r = r0; r <= r1; r++) {
      row(r, sy);
    }
    canvas.restore();
    for (var r = 0; r < tab.freezeRows; r++) {
      row(r, 0);
    }
    canvas.drawRect(const Rect.fromLTWH(0, 0, _rowHeader, _colHeader), bg);
  }

  Rect _rect(CellRange g, double dx, double dy) =>
      Rect.fromLTRB(s._cols.starts[g.left] + dx, s._rows.starts[g.top] + dy, s._cols.starts[g.right + 1] + dx, s._rows.starts[g.bottom + 1] + dy);

  void _cells(Canvas canvas, int ra, int rb, int ca, int cb, double dx, double dy) {
    final tab = s.tab;
    final line = Paint()
      ..color = colors.outlineVariant
      ..strokeWidth = 0.8;
    final x0 = s._cols.starts[ca] + dx, x1 = s._cols.starts[cb + 1] + dx;
    final y0 = s._rows.starts[ra] + dy, y1 = s._rows.starts[rb + 1] + dy;
    for (var r = ra; r <= rb; r++) {
      final y = s._rows.starts[r + 1] + dy;
      canvas.drawLine(Offset(x0, y), Offset(x1, y), line);
    }
    for (var c = ca; c <= cb; c++) {
      final x = s._cols.starts[c + 1] + dx;
      canvas.drawLine(Offset(x, y0), Offset(x, y1), line);
    }
    String? draft(int r, int c) => s._editing && s._anchor.row == r && s._anchor.col == c ? s._input.text : null;
    final area = CellRange(ra, ca, rb, cb);
    for (var r = ra; r <= rb; r++) {
      if (s._rows.size(r) == 0) continue;
      // Text can spill in from a cell just left of the visible area.
      for (var c = math.max(0, ca - 4); c <= cb; c++) {
        if (s._cols.size(c) == 0 || tab.merges.isNotEmpty && tab.mergeAt(r, c) != null) continue;
        final cell = tab.cell(r, c);
        final d = draft(r, c);
        if (cell == null && d == null) continue;
        var spill = 0.0;
        if (cell != null && cell.raw.isNotEmpty && !cell.style.wrap) {
          for (var n = c + 1; n < tab.colCount && n <= c + 6 && tab.raw(r, n).isEmpty && tab.mergeAt(r, n) == null; n++) {
            spill += s._cols.size(n);
          }
        }
        paintCell(canvas, _rect(CellRange(r, c, r, c), dx, dy), s.engine, tab, r, c, ink: colors.onSurface, spill: spill, override: d);
      }
    }
    for (final m in tab.merges) {
      if (!m.overlaps(area) || m.right >= tab.colCount || m.bottom >= tab.rowCount) continue;
      final r = _rect(m, dx, dy);
      canvas.drawRect(r.deflate(0.5), Paint()..color = colors.surface);
      paintCell(canvas, r, s.engine, tab, m.top, m.left, ink: colors.onSurface, override: draft(m.top, m.left));
    }
  }

  void _selection(Canvas canvas, double dx, double dy) {
    final accent = Brand.of(FileKind.spreadsheet);
    final g = s._sel;
    final r = _rect(g, dx, dy);
    final m = s.tab.mergeAt(s._anchor.row, s._anchor.col);
    final active = _rect(m ?? CellRange.between(s._anchor, s._anchor), dx, dy);
    if (active != r) {
      // The active cell stays clear inside a larger selection.
      canvas.drawPath(Path.combine(PathOperation.difference, Path()..addRect(r), Path()..addRect(active)), Paint()..color = accent.withValues(alpha: 0.12));
      canvas.drawRect(
          active.deflate(0.5),
          Paint()
            ..color = accent
            ..style = PaintingStyle.stroke);
    }
    canvas.drawRect(
        r,
        Paint()
          ..color = accent
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2);
    final clip = s._clipRange;
    if (clip != null && identical(s._clipTab, s.tab)) _dashed(canvas, _rect(clip, dx, dy), accent);
    final point = s._refRange;
    if (point != null) _dashed(canvas, _rect(point, dx, dy), Brand.blue);
    final to = s._preview;
    if (to != null) _dashed(canvas, _rect(to, dx, dy), colors.onSurfaceVariant);
  }

  void _dashed(Canvas canvas, Rect r, Color color) {
    final pen = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    // Only the part near the screen is worth dashing.
    final seen = r.intersect(canvas.getLocalClipBounds().inflate(20));
    if (seen.width <= 0 || seen.height <= 0) return;
    for (final PathMetric line in (Path()..addRect(seen)).computeMetrics()) {
      for (var at = 0.0; at < line.length; at += 9) {
        canvas.drawPath(line.extractPath(at, at + 5), pen);
      }
    }
  }

  @override
  bool shouldRepaint(_GridPainter old) => true;
}
