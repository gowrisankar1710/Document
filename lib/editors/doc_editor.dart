import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show defaultTargetPlatform, listEquals;
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart' show RenderEditable;
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/models.dart';
import '../core/rich_text.dart';
import '../core/store.dart';
import '../core/text_formats.dart';
import '../ui/actions.dart';
import '../ui/from_sheet.dart';
import '../ui/history.dart';
import '../ui/kit.dart';
import '../ui/open_file.dart';
import '../ui/render.dart';
import 'rich_field.dart';

/// A text position in a block.
typedef _Spot = ({String id, int at});

/// What was copied last, with formatting. Shared by all open documents.
({List<DocBlock> blocks, String text, String file})? _clip;

class DocEditor extends StatefulWidget {
  const DocEditor({super.key, required this.store, required this.file, required this.content});
  final WorkspaceStore store;
  final FileMeta file;
  final DocContent content;
  @override
  State<DocEditor> createState() => _DocEditorState();
}

class _DocEditorState extends State<DocEditor> {
  late final session = EditorSession<DocContent>(widget.store, widget.file, widget.content, DocContent.fromJson, (c) => c.toJson());
  late final images = ImageCache2(widget.store, widget.file.id);
  final _fields = <String, RichController>{};
  final _focus = <String, FocusNode>{};
  final _keys = <String, GlobalKey>{};
  final _scroll = ScrollController();
  final _find = TextEditingController();
  final _findFocus = FocusNode(debugLabel: 'find');
  final _replace = TextEditingController();
  int _generation = 0;

  /// Field being edited: a block id, or "id/row/col" for a table cell.
  String? _active;

  /// Holds the focus while no text field has it.
  final _docFocus = FocusNode(debugLabel: 'document');
  final _pageKey = GlobalKey();

  // Fixed and moving end of a selection that spans several blocks.
  _Spot? _crossFrom;
  _Spot? _crossTo;

  // Mouse state.
  _Spot? _dragFrom;
  Offset _dragAt = Offset.zero;
  Timer? _dragTimer;
  Offset? _menuAt;
  bool _searching = false;
  bool _matchCase = false;
  int _hit = -1;

  DocContent get doc => session.content;

  @override
  void initState() {
    super.initState();
    session.addListener(_onSession);
    // With a real keyboard the document is ready to type in.
    final first = doc.blocks.first;
    if (isDesktop && first.type.isText) _focusBlock(first.id, caret: 0);
  }

  @override
  void dispose() {
    session.removeListener(_onSession);
    session.close();
    session.dispose();
    images.dispose();
    _clearFields();
    _dragTimer?.cancel();
    _docFocus.dispose();
    _scroll.dispose();
    _find.dispose();
    _findFocus.dispose();
    _replace.dispose();
    super.dispose();
  }

  void _clearFields() {
    for (final c in _fields.values) {
      c.dispose();
    }
    for (final f in _focus.values) {
      f.dispose();
    }
    _fields.clear();
    _focus.clear();
  }

  void _onSession() {
    if (session.generation == _generation || !mounted) return;
    _generation = session.generation;
    final fields = _fields.values.toList();
    final nodes = _focus.values.toList();
    final focused = _docFocus.hasPrimaryFocus || nodes.any((n) => n.hasFocus);
    final caret = _field?.caret;
    _fields.clear();
    _focus.clear();
    if (focused) _docFocus.requestFocus();
    setState(() {
      _crossFrom = _crossTo = null;
      if (_block == null) _active = null;
    });
    // Undo keeps the caret where it was.
    final b = _block, key = _active;
    if (focused && b != null && key != null) {
      final cell = key.split('/');
      if (b.type.isText) {
        _focusBlock(b.id, caret: math.min(caret ?? 0, b.text.length));
      } else if (cell.length == 3 && b.rows != null && int.parse(cell[1]) < b.rows!.length && int.parse(cell[2]) < b.rows!.first.length) {
        _focusCell(b, int.parse(cell[1]), int.parse(cell[2]));
      }
    }
    // Old fields are still mounted until the next frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final c in fields) {
        c.dispose();
      }
      for (final f in nodes) {
        f.dispose();
      }
    });
  }

  void _edit(void Function() change) {
    setState(change);
    session.touch();
  }

  // -------------------------------------------------------------- fields

  String get _activeBlockId => (_active ?? '').split('/').first;
  int get _index => doc.blocks.indexWhere((b) => b.id == _activeBlockId);
  DocBlock? get _block => _index < 0 ? null : doc.blocks[_index];
  RichController? get _field => _active == null ? null : _fields[_active];

  FocusNode _node(String key) => _focus.putIfAbsent(key, () {
        final n = FocusNode();
        n.addListener(() {
          if (n.hasFocus && _active != key && mounted) setState(() => _active = key);
        });
        return n;
      });

  RichController _blockField(DocBlock b) => _fields.putIfAbsent(b.id, () {
        late final RichController c;
        var before = b.text.length;
        c = RichController(b.text, guarded: true, onChanged: () {
          final now = _current(b.id);
          now?.text = c.content;
          session.touch();
          final was = before;
          before = c.content.length;
          if (now != null) _autoFormat(now, c, was);
          before = c.content.length;
        }, onSplit: (text, caret) => _split(b.id, text, caret), onMergeUp: () => _mergeUp(b.id));
        c.addListener(_refreshToolbar);
        return c;
      });

  RichController _cellField(DocBlock b, int r, int col) => _fields.putIfAbsent('${b.id}/$r/$col', () {
        late final RichController c;
        c = RichController(b.rows![r][col], onChanged: () {
          final rows = _current(b.id)?.rows;
          if (rows != null && r < rows.length && col < rows[r].length) rows[r][col] = c.content;
          session.touch();
        });
        c.addListener(_refreshToolbar);
        return c;
      });

  final _toolbarTick = ValueNotifier(0);
  void _refreshToolbar() => WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _toolbarTick.value++;
      });

  DocBlock? _current(String id) => doc.blocks.where((b) => b.id == id).firstOrNull;

  void _focusBlock(String id, {int? caret}) {
    _active = id;
    _crossFrom = _crossTo = null;
    WidgetsBinding.instance.ensureVisualUpdate();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final c = _fields[id];
      if (caret != null && c != null) c.selectRange(caret, caret);
      _node(id).requestFocus();
    });
  }

  void _split(String id, RichContent text, int caret) {
    final i = doc.blocks.indexWhere((b) => b.id == id);
    if (i < 0) return;
    final b = doc.blocks[i];
    // Enter on an empty list item leaves the list.
    if (b.type.isList && b.text.isEmpty && text.text == '\n') {
      _edit(() {
        if (b.indent > 0) {
          b.indent--;
        } else {
          b.type = BlockType.paragraph;
        }
      });
      _fields[id]?.setContent(RichContent.empty);
      return;
    }
    final parts = text.splitLines();
    final next = b.type.isHeading ? BlockType.paragraph : b.type;
    final added = [
      for (final p in parts.skip(1)) DocBlock(type: next, text: p, align: b.align, indent: b.indent),
    ];
    _edit(() {
      b.text = parts.first;
      doc.blocks.insertAll(i + 1, added);
    });
    _fields[id]?.setContent(parts.first);
    // Place the caret in the paragraph it fell into.
    var left = caret;
    var k = 0;
    while (k < parts.length - 1 && left > parts[k].length) {
      left -= parts[k].length + 1;
      k++;
    }
    _focusBlock(k == 0 ? id : added[k - 1].id, caret: left);
  }

  void _mergeUp(String id) {
    final i = doc.blocks.indexWhere((b) => b.id == id);
    if (i < 0) return;
    final b = doc.blocks[i];
    if (b.type != BlockType.paragraph) {
      _edit(() {
        b.type = BlockType.paragraph;
        b.indent = 0;
      });
      return;
    }
    if (b.indent > 0) return _edit(() => b.indent--);
    if (i == 0) return;
    final up = doc.blocks[i - 1];
    if (!up.type.isText) {
      if (b.text.isEmpty) {
        _edit(() => doc.blocks.removeAt(i));
        setState(() => _active = up.id);
      } else if (up.type == BlockType.divider || up.type == BlockType.pageBreak) {
        _edit(() => doc.blocks.removeAt(i - 1));
      }
      return;
    }
    final caret = up.text.length;
    _edit(() {
      up.text = up.text + b.text;
      up.comments.addAll(b.comments);
      doc.blocks.removeAt(i);
    });
    _blockField(up).setContent(up.text, caret: caret);
    _focusBlock(up.id, caret: caret);
  }

  // ------------------------------------------------- selection over blocks

  /// First and last selected block with the offsets where the selection
  /// starts and ends, when it covers more than one block.
  ({int a, int from, int b, int to})? get _span {
    final x = _crossFrom, y = _crossTo;
    if (x == null || y == null) return null;
    final i = doc.blocks.indexWhere((b) => b.id == x.id), j = doc.blocks.indexWhere((b) => b.id == y.id);
    if (i < 0 || j < 0) return null;
    return i <= j ? (a: i, from: x.at, b: j, to: y.at) : (a: j, from: y.at, b: i, to: x.at);
  }

  /// Selected part of a block's text.
  TextRange? _markOf(int i) {
    final s = _span;
    if (s == null || i < s.a || i > s.b || !doc.blocks[i].type.isText) return null;
    final n = doc.blocks[i].text.length;
    return TextRange(start: i == s.a ? s.from.clamp(0, n) : 0, end: i == s.b ? s.to.clamp(0, n) : n);
  }

  bool _marked(int i) {
    final s = _span;
    return s != null && i >= s.a && i <= s.b;
  }

  /// Blocks that formatting applies to.
  List<DocBlock> get _targets {
    final s = _span;
    if (s != null) return doc.blocks.sublist(s.a, s.b + 1);
    return [?_block];
  }

  void _clearCross() {
    if (_crossFrom == null) return;
    setState(() => _crossFrom = _crossTo = null);
  }

  void _selectAcross(_Spot from, _Spot to) {
    if (from.id == to.id) {
      final b = _current(from.id);
      _clearCross();
      if (b != null && b.type.isText) {
        _node(b.id).requestFocus();
        _fields[b.id]?.selectRange(from.at, to.at);
      }
      return;
    }
    setState(() {
      _crossFrom = from;
      _crossTo = to;
      _active = from.id;
    });
    if (!_docFocus.hasPrimaryFocus) _docFocus.requestFocus();
  }

  void _selectAll() {
    final last = doc.blocks.last;
    if (doc.blocks.length == 1) return _selectAcross((id: last.id, at: 0), (id: last.id, at: last.text.length));
    _selectAcross((id: doc.blocks.first.id, at: 0), (id: last.id, at: last.text.length));
  }

  /// Copies of the selected blocks, cut to the selection.
  List<DocBlock> _selectedBlocks() {
    final s = _span;
    if (s == null) return const [];
    return [
      for (var i = s.a; i <= s.b; i++)
        () {
          final b = _copyOf(doc.blocks[i]);
          final m = _markOf(i);
          if (m != null) b.text = b.text.slice(m.start, m.end);
          return b;
        }()
    ];
  }

  static DocBlock _copyOf(DocBlock b) => DocBlock.fromJson({...b.toJson(), 'id': newId(), 'comments': const []});

  /// Removes the selected blocks, joining what is left at both ends, and puts
  /// the caret there.
  _Spot _removeCross([RichContent? put]) {
    final insert = put ?? RichContent.empty;
    final s = _span!;
    final first = doc.blocks[s.a], last = doc.blocks[s.b];
    final head = first.type.isText ? first.text.slice(0, s.from.clamp(0, first.text.length)) : RichContent.empty;
    final tail = last.type.isText ? last.text.slice(s.to.clamp(0, last.text.length)) : RichContent.empty;
    final keep = first.type.isText ? first : last.type.isText ? last : DocBlock();
    final caret = head.length + insert.length;
    _edit(() {
      _crossFrom = _crossTo = null;
      keep.text = head + insert + tail;
      doc.blocks.replaceRange(s.a, s.b + 1, [keep]);
    });
    _fields[keep.id]?.setContent(keep.text, caret: caret);
    _focusBlock(keep.id, caret: caret);
    session.touch(now: true);
    return (id: keep.id, at: caret);
  }

  // ----------------------------------------------------------- positions

  RenderEditable? _editable(String key) {
    RenderEditable? found;
    void visit(RenderObject o) {
      if (found != null) return;
      if (o is RenderEditable) {
        found = o;
      } else {
        o.visitChildren(visit);
      }
    }

    final o = _focus[key]?.context?.findRenderObject();
    if (o != null && o.attached) visit(o);
    return found;
  }

  Rect? _rectOf(String key, {bool field = false}) {
    final o = (field ? _focus[key]?.context : _keys[key]?.currentContext)?.findRenderObject();
    return o is RenderBox && o.attached && o.hasSize ? o.localToGlobal(Offset.zero) & o.size : null;
  }

  int _offsetAt(String id, Offset global) {
    final n = _current(id)?.text.length ?? 0;
    final re = _editable(id);
    // The first character of a field is an invisible guard.
    return re == null ? 0 : (re.getPositionForPoint(global).offset - 1).clamp(0, n);
  }

  /// The block and text position nearest to a point on the screen.
  _Spot? _spotAt(Offset global) {
    DocBlock? best;
    var least = double.infinity;
    for (final b in doc.blocks) {
      final r = _rectOf(b.id);
      if (r == null) continue;
      final d = global.dy < r.top ? r.top - global.dy : global.dy > r.bottom ? global.dy - r.bottom : 0.0;
      if (d < least) {
        least = d;
        best = b;
      }
    }
    return best == null ? null : (id: best.id, at: best.type.isText ? _offsetAt(best.id, global) : 0);
  }

  _Spot _endOf(DocBlock b, {required bool start}) => (id: b.id, at: start ? 0 : b.text.length);

  /// Position one line above or below [p], in the neighbour when [p] is on
  /// the outer line of its block.
  _Spot? _vertical(_Spot p, int dir) {
    final i = doc.blocks.indexWhere((b) => b.id == p.id);
    if (i < 0) return null;
    final re = doc.blocks[i].type.isText ? _editable(p.id) : null;
    double? x;
    if (re != null) {
      final caret = re.getLocalRectForCaret(TextPosition(offset: p.at + 1));
      final to = Offset(caret.left, caret.center.dy + dir * re.preferredLineHeight);
      if (to.dy > 0 && to.dy < re.size.height) return (id: p.id, at: _offsetAt(p.id, re.localToGlobal(to)));
      x = re.localToGlobal(Offset(caret.left, 0)).dx;
    }
    if (i + dir < 0 || i + dir >= doc.blocks.length) return null;
    final next = doc.blocks[i + dir];
    final there = next.type.isText ? _editable(next.id) : null;
    if (there == null || x == null) return _endOf(next, start: dir > 0);
    final y = there.localToGlobal(Offset(0, dir > 0 ? 3 : there.size.height - 3)).dy;
    return (id: next.id, at: _offsetAt(next.id, Offset(x, y)));
  }

  _Spot? _horizontal(_Spot p, int dir) {
    final i = doc.blocks.indexWhere((b) => b.id == p.id);
    if (i < 0) return null;
    final b = doc.blocks[i];
    final to = p.at + dir;
    if (b.type.isText && to >= 0 && to <= b.text.length) return (id: p.id, at: to);
    if (i + dir < 0 || i + dir >= doc.blocks.length) return null;
    return _endOf(doc.blocks[i + dir], start: dir > 0);
  }

  /// Puts the caret in text or a table, or selects a picture or divider.
  void _goSpot(_Spot p, {bool fromBelow = false}) {
    final b = _current(p.id);
    if (b == null) return;
    _clearCross();
    if (b.type.isText) {
      _focusBlock(b.id, caret: p.at);
    } else if (b.type == BlockType.table && (b.rows?.isNotEmpty ?? false)) {
      _focusCell(b, fromBelow ? b.rows!.length - 1 : 0, 0);
    } else {
      setState(() => _active = b.id);
      _docFocus.requestFocus();
    }
    final ctx = _keys[b.id]?.currentContext;
    if (ctx == null) {
      _reveal(doc.blocks.indexOf(b));
    } else if (!b.type.isText) {
      Scrollable.ensureVisible(ctx, alignmentPolicy: fromBelow ? ScrollPositionAlignmentPolicy.keepVisibleAtStart : ScrollPositionAlignmentPolicy.keepVisibleAtEnd);
    }
  }

  void _focusCell(DocBlock b, int r, int c) {
    final key = '${b.id}/$r/$c';
    setState(() => _active = key);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _node(key).requestFocus();
      final f = _fields[key];
      f?.selectRange(f.content.length, f.content.length);
    });
  }

  // ------------------------------------------------------------ keyboard

  KeyEventResult _key(FocusNode node, KeyEvent e) {
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    final hw = HardwareKeyboard.instance;
    final alt = hw.isAltPressed, shift = hw.isShiftPressed;
    final cmd = hw.isMetaPressed || (hw.isControlPressed && !alt) || (hw.isControlPressed && hw.isMetaPressed);
    final k = e.logicalKey;
    bool run() {
      if (cmd && (k == LogicalKeyboardKey.keyF || k == LogicalKeyboardKey.keyH)) {
        _openSearch();
        return true;
      }
      if (_searching && k == LogicalKeyboardKey.escape) {
        _closeSearch();
        return true;
      }
      final inField = _active != null && (_focus[_active]?.hasFocus ?? false);
      if (!inField && !_docFocus.hasPrimaryFocus) return false;
      final f = inField ? _field : null;
      if (f != null && defaultTargetPlatform != TargetPlatform.android && f.value.isComposingRangeValid && !f.value.composing.isCollapsed) return false;
      // AltGr arrives as Ctrl with Alt, so a typed character is not a command.
      if ((cmd || hw.isControlPressed && alt && typedCharacter(e) == null) && _command(e, f, alt: alt, shift: shift)) return true;
      if (k == LogicalKeyboardKey.contextMenu || k == LogicalKeyboardKey.f10 && shift) {
        _blockMenu();
        return true;
      }
      if (alt && shift && (k == LogicalKeyboardKey.arrowUp || k == LogicalKeyboardKey.arrowDown)) {
        _moveBlock(k == LogicalKeyboardKey.arrowUp ? -1 : 1);
        return true;
      }
      if (cmd || alt && typedCharacter(e) == null) return false;
      if (_span != null) return _crossKey(e, shift);
      return f == null ? _blockKey(e) : _fieldKey(e, f, shift);
    }

    return run() ? KeyEventResult.handled : KeyEventResult.ignored;
  }

  bool _command(KeyEvent e, RichController? f, {required bool alt, required bool shift}) {
    final k = e.logicalKey;
    // Option and Shift change the character, so digits go by position.
    final digit = const [
      PhysicalKeyboardKey.digit0, PhysicalKeyboardKey.digit1, PhysicalKeyboardKey.digit2, PhysicalKeyboardKey.digit3, PhysicalKeyboardKey.digit4, //
      PhysicalKeyboardKey.digit5, PhysicalKeyboardKey.digit6, PhysicalKeyboardKey.digit7, PhysicalKeyboardKey.digit8, PhysicalKeyboardKey.digit9,
    ].indexOf(e.physicalKey);
    if (alt && digit >= 0 && digit <= 3) {
      _applyType(const [BlockType.paragraph, BlockType.h1, BlockType.h2, BlockType.h3][digit]);
      return true;
    }
    if (alt) return false;
    if (shift && digit >= 7) {
      _setType(const [BlockType.number, BlockType.bullet, BlockType.check][digit - 7]);
      return true;
    }
    final a = _attrs;
    switch (k) {
      case LogicalKeyboardKey.keyC:
        _copy();
      case LogicalKeyboardKey.keyX:
        shift ? _toggle('s', a?.strike) : _copy(cut: true);
      case LogicalKeyboardKey.keyV:
        _paste(plain: shift);
      case LogicalKeyboardKey.keyA:
        // In a table the first press selects the cell, the next the document.
        if (f != null && (_active ?? '').contains('/') && f.content.length > 0 && (f.range.start != 0 || f.range.end != f.content.length)) {
          f.selectRange(0, f.content.length);
        } else {
          _selectAll();
        }
      case LogicalKeyboardKey.keyZ:
        shift ? session.redo() : session.undo();
      case LogicalKeyboardKey.keyY:
        session.redo();
      case LogicalKeyboardKey.keyS:
        session.commit();
      case LogicalKeyboardKey.keyB:
        _toggle('b', a?.bold);
      case LogicalKeyboardKey.keyI:
        _toggle('i', a?.italic);
      case LogicalKeyboardKey.keyU:
        _toggle('u', a?.underline);
      case LogicalKeyboardKey.keyK:
        _link();
      case LogicalKeyboardKey.backslash:
        _patch(_plain);
      case LogicalKeyboardKey.keyL when shift:
        _align('left');
      case LogicalKeyboardKey.keyE when shift:
        _align('center');
      case LogicalKeyboardKey.keyR when shift:
        _align('right');
      case LogicalKeyboardKey.keyJ when shift:
        _align('justify');
      case LogicalKeyboardKey.period || LogicalKeyboardKey.greater when shift:
        _patch({'z': ((a?.size ?? 12) + 1).clamp(6, 96).toDouble()});
      case LogicalKeyboardKey.comma || LogicalKeyboardKey.less when shift:
        _patch({'z': ((a?.size ?? 12) - 1).clamp(6, 96).toDouble()});
      case LogicalKeyboardKey.enter || LogicalKeyboardKey.numpadEnter:
        _insert([DocBlock(type: BlockType.pageBreak), DocBlock()], focusLast: true);
      case LogicalKeyboardKey.home || LogicalKeyboardKey.end:
        _toEdge(start: k == LogicalKeyboardKey.home, extend: shift);
      case LogicalKeyboardKey.arrowUp || LogicalKeyboardKey.arrowDown when isApple:
        _toEdge(start: k == LogicalKeyboardKey.arrowUp, extend: shift);
      default:
        return false;
    }
    return true;
  }

  void _toEdge({required bool start, required bool extend}) {
    final to = _endOf(start ? doc.blocks.first : doc.blocks.last, start: start);
    if (extend) {
      final from = _crossFrom ?? _caretSpot(base: true);
      if (from != null) return _selectAcross(from, to);
    }
    _goSpot(to, fromBelow: !start);
  }

  /// Caret of the focused paragraph, or the fixed end of its selection.
  _Spot? _caretSpot({bool base = false}) {
    final f = _field, b = _block;
    if (b == null) return null;
    if (f == null || !b.type.isText) return (id: b.id, at: 0);
    return (id: b.id, at: base ? f.base : f.caret);
  }

  static int? _step(LogicalKeyboardKey k) => k == LogicalKeyboardKey.arrowLeft || k == LogicalKeyboardKey.arrowUp
      ? -1
      : k == LogicalKeyboardKey.arrowRight || k == LogicalKeyboardKey.arrowDown
          ? 1
          : null;
  static bool _upright(LogicalKeyboardKey k) => k == LogicalKeyboardKey.arrowUp || k == LogicalKeyboardKey.arrowDown;

  bool _fieldKey(KeyEvent e, RichController f, bool shift) {
    final k = e.logicalKey;
    final parts = _active!.split('/');
    final b = _block;
    if (b == null) return false;
    if (parts.length == 3) return _cellKey(k, f, b, int.parse(parts[1]), int.parse(parts[2]), shift);
    if (k == LogicalKeyboardKey.tab) {
      if (shift) {
        _indent(-1);
      } else if (b.type.isList || b.type != BlockType.code && f.range.isCollapsed && f.caret == 0) {
        _indent(1);
      } else {
        f.insert('    ');
      }
      return true;
    }
    if (k == LogicalKeyboardKey.delete && f.range.isCollapsed && f.caret == f.content.length) {
      _mergeDown(b);
      return true;
    }
    if (k == LogicalKeyboardKey.enter && b.text.text == '---' && b.type == BlockType.paragraph) {
      final i = doc.blocks.indexOf(b);
      final next = DocBlock();
      _edit(() => doc.blocks.replaceRange(i, i + 1, [DocBlock(type: BlockType.divider), next]));
      _focusBlock(next.id);
      return true;
    }
    final dir = _step(k);
    if (dir == null) return false;
    final caret = (id: b.id, at: f.caret);
    final _Spot? to;
    if (_upright(k)) {
      to = _vertical(caret, dir);
    } else {
      if (!shift && !f.range.isCollapsed) return false;
      to = _horizontal(caret, dir);
    }
    // Inside a paragraph the text field moves its own caret.
    if (to == null || to.id == b.id) return false;
    shift ? _selectAcross((id: b.id, at: f.base), to) : _goSpot(to, fromBelow: dir < 0);
    return true;
  }

  bool _cellKey(LogicalKeyboardKey k, RichController f, DocBlock b, int r, int c, bool shift) {
    final rows = b.rows!;
    final cols = rows.first.length;
    void leave(int dir) {
      final i = doc.blocks.indexOf(b) + dir;
      if (i >= 0 && i < doc.blocks.length) _goSpot(_endOf(doc.blocks[i], start: dir > 0), fromBelow: dir < 0);
    }

    if (k == LogicalKeyboardKey.tab) {
      final n = r * cols + c + (shift ? -1 : 1);
      if (n < 0) return true;
      // Tab in the last cell adds a row, as in Word.
      if (n >= rows.length * cols) _edit(() => rows.add(List.filled(cols, RichContent.empty, growable: true)));
      _focusCell(b, n ~/ cols, n % cols);
      return true;
    }
    final dir = _step(k);
    if (dir == null || shift || !f.range.isCollapsed) return false;
    if (_upright(k)) {
      final re = _editable(_active!);
      if (re == null) return false;
      final y = re.getLocalRectForCaret(TextPosition(offset: f.caret)).center.dy + dir * re.preferredLineHeight;
      if (y > 0 && y < re.size.height) return false;
      r + dir >= 0 && r + dir < rows.length ? _focusCell(b, r + dir, c) : leave(dir);
      return true;
    }
    final to = f.caret + dir;
    if (to >= 0 && to <= f.content.length) return false;
    final n = r * cols + c + dir;
    n >= 0 && n < rows.length * cols ? _focusCell(b, n ~/ cols, n % cols) : leave(dir);
    return true;
  }

  /// Keys while a picture, divider or page break is selected.
  bool _blockKey(KeyEvent e) {
    final b = _block;
    if (b == null) return false;
    final k = e.logicalKey;
    final i = doc.blocks.indexOf(b);
    if (b.type.isText) {
      // Keys pressed in the moment before the paragraph has the focus.
      final c = typedCharacter(e);
      final f = _fields[b.id];
      if (c == null || f == null) return false;
      f.insert(c);
      return true;
    }
    if (k == LogicalKeyboardKey.delete || k == LogicalKeyboardKey.backspace) {
      _removeBlock(i);
      return true;
    }
    if (k == LogicalKeyboardKey.enter || k == LogicalKeyboardKey.numpadEnter) {
      _insert([DocBlock()], focusLast: true);
      return true;
    }
    final dir = k == LogicalKeyboardKey.tab ? 1 : _step(k);
    if (dir == null) return false;
    if (i + dir >= 0 && i + dir < doc.blocks.length) _goSpot(_endOf(doc.blocks[i + dir], start: dir > 0), fromBelow: dir < 0);
    return true;
  }

  bool _crossKey(KeyEvent e, bool shift) {
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.backspace || k == LogicalKeyboardKey.delete) {
      _removeCross();
      return true;
    }
    if (k == LogicalKeyboardKey.enter || k == LogicalKeyboardKey.numpadEnter) {
      final p = _removeCross();
      final text = _current(p.id)!.text;
      _split(p.id, text.replace(p.at, p.at, RichContent.plain('\n')), p.at + 1);
      return true;
    }
    if (k == LogicalKeyboardKey.tab) {
      _indent(shift ? -1 : 1);
      return true;
    }
    final dir = _step(k);
    if (dir != null && shift) {
      final to = _upright(k) ? _vertical(_crossTo!, dir) : _horizontal(_crossTo!, dir);
      if (to != null) _selectAcross(_crossFrom!, to);
      return true;
    }
    if (dir != null || k == LogicalKeyboardKey.escape) {
      final s = _span!;
      _goSpot((dir ?? 1) < 0 ? (id: doc.blocks[s.a].id, at: s.from) : (id: doc.blocks[s.b].id, at: s.to), fromBelow: (dir ?? 1) > 0);
      return true;
    }
    final c = typedCharacter(e);
    if (c == null) return false;
    final s = _span!;
    final first = doc.blocks[s.a];
    _removeCross(RichContent([TextRun(c, first.type.isText ? first.text.attrsAt(s.from + 1) : TextAttrs.plain)]));
    return true;
  }

  /// Joins the next paragraph to the end of this one.
  void _mergeDown(DocBlock b) {
    final i = doc.blocks.indexOf(b);
    if (i < 0 || i + 1 >= doc.blocks.length) return;
    final next = doc.blocks[i + 1];
    final caret = b.text.length;
    _edit(() {
      if (next.type.isText) {
        b.text = b.text + next.text;
        b.comments.addAll(next.comments);
      }
      doc.blocks.removeAt(i + 1);
    });
    _fields[b.id]?.setContent(b.text, caret: caret);
  }

  void _moveBlock(int by) {
    final b = _block;
    final i = _index;
    if (b == null || i + by < 0 || i + by >= doc.blocks.length) return;
    final caret = _field?.caret;
    final cell = (_active ?? '').contains('/');
    _edit(() {
      doc.blocks
        ..removeAt(i)
        ..insert(i + by, b);
    });
    if (b.type.isText) _focusBlock(b.id, caret: caret);
    if (!cell) _reveal(i + by);
  }

  void _removeBlock(int i) {
    _edit(() {
      doc.blocks.removeAt(i);
      if (doc.blocks.isEmpty) doc.blocks.add(DocBlock());
      _active = null;
    });
    final to = math.min(i, doc.blocks.length - 1);
    _goSpot(_endOf(doc.blocks[to], start: to == i), fromBelow: to != i);
  }

  /// Turns "- ", "1. ", "# " and similar at the start of a line into styles.
  void _autoFormat(DocBlock b, RichController c, int before) {
    if (b.type != BlockType.paragraph || c.content.length != before + 1) return;
    final at = c.caret;
    if (at < 2 || at > 4) return;
    final type = switch (c.content.text.substring(0, at)) {
      '- ' || '* ' => BlockType.bullet,
      '1. ' || '1) ' => BlockType.number,
      '[] ' || '[ ] ' => BlockType.check,
      '# ' => BlockType.h1,
      '## ' => BlockType.h2,
      '### ' => BlockType.h3,
      '> ' => BlockType.quote,
      _ => null,
    };
    if (type == null) return;
    _edit(() {
      b.type = type;
      b.text = b.text.slice(at);
    });
    c.setContent(b.text, caret: 0);
  }

  // ----------------------------------------------------------- clipboard

  Future<void> _copy({bool cut = false}) async {
    final f = _field;
    final List<DocBlock> blocks;
    if (_span != null) {
      blocks = _selectedBlocks();
    } else if (f != null) {
      final r = f.range;
      if (r.isCollapsed) return;
      blocks = [DocBlock(text: f.content.slice(r.start, r.end))];
    } else {
      final b = _block;
      if (b == null) return;
      blocks = [_copyOf(b)];
    }
    var text = blocks.map((b) => b.plain).where((t) => t.isNotEmpty).join('\n');
    // The clipboard has to change even when there is no text to put on it.
    if (text.isEmpty) text = ' ';
    _clip = (blocks: blocks, text: text, file: widget.file.id);
    if (cut) {
      if (_span != null) {
        _removeCross();
      } else if (f != null) {
        f.insert('');
      } else {
        _removeBlock(_index);
      }
    }
    await Clipboard.setData(ClipboardData(text: text));
  }

  Future<void> _paste({bool plain = false}) async {
    final text = ((await Clipboard.getData(Clipboard.kTextPlain))?.text ?? '').replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    if (!mounted || text.isEmpty) return;
    final own = _clip;
    if (_span != null) _removeCross();
    final inCell = (_active ?? '').contains('/');
    if (!plain && !inCell) {
      if (own != null && own.text == text) {
        // Pictures belong to the file they were copied from.
        final blocks = [for (final b in own.blocks) if (b.type != BlockType.image || own.file == widget.file.id) _copyOf(b)];
        if (blocks.length < own.blocks.length) context.toast('Pictures cannot be pasted into another file');
        return _pasteBlocks(blocks);
      }
      final lines = text.split('\n')..removeWhere((l) => l.isEmpty);
      if (lines.length > 1 && lines.every((l) => l.contains('\t'))) {
        // Cells copied from a spreadsheet become a table.
        final rows = parseCsv(text, separator: '\t');
        final width = rows.map((r) => r.length).reduce(math.max);
        return _pasteBlocks([
          DocBlock(type: BlockType.table, rows: [for (final r in rows) [for (var c = 0; c < width; c++) RichContent.plain(c < r.length ? r[c] : '')]])
        ]);
      }
    }
    final f = _field;
    if (f == null) return _pasteBlocks([for (final l in text.split('\n')) DocBlock.text(l)]);
    f.insert(text);
  }

  void _pasteBlocks(List<DocBlock> blocks) {
    if (blocks.isEmpty) return;
    final b = _block;
    if (b == null || !b.type.isText) return _insert(blocks, focusLast: blocks.last.type.isText);
    final f = _blockField(b);
    final r = f.range;
    final head = b.text.slice(0, r.start), tail = b.text.slice(r.end);
    if (blocks.length == 1 && blocks.first.type == BlockType.paragraph) {
      final caret = r.start + blocks.first.text.length;
      _edit(() => b.text = head + blocks.first.text + tail);
      f.setContent(b.text, caret: caret);
    } else {
      final out = <DocBlock>[];
      final first = blocks.first;
      if (first.type.isText) {
        if (head.isEmpty) {
          b
            ..type = first.type
            ..indent = first.indent
            ..align = first.align
            ..checked = first.checked;
        }
        b.text = head + first.text;
        out.addAll([b, ...blocks.skip(1)]);
      } else {
        b.text = head;
        out.addAll([if (!head.isEmpty) b, ...blocks]);
      }
      if (!out.last.type.isText) out.add(DocBlock());
      final last = out.last;
      final caret = last.text.length;
      last.text = last.text + tail;
      final i = doc.blocks.indexOf(b);
      _edit(() => doc.blocks.replaceRange(i, i + 1, out));
      f.setContent(b.text);
      _focusBlock(last.id, caret: caret);
    }
    session.touch(now: true);
  }

  // --------------------------------------------------------------- mouse

  void _down(PointerDownEvent e) {
    if (e.kind != PointerDeviceKind.mouse) return;
    final control = defaultTargetPlatform == TargetPlatform.macOS && HardwareKeyboard.instance.isControlPressed;
    if (e.buttons & kSecondaryMouseButton != 0 || (control && e.buttons & kPrimaryMouseButton != 0)) {
      _menuAt = e.position;
      return;
    }
    if (e.buttons & kPrimaryMouseButton == 0) return;
    final p = _spotAt(e.position);
    if (p == null) return;
    if (HardwareKeyboard.instance.isShiftPressed) {
      final from = _crossFrom ?? _caretSpot(base: true);
      if (from != null && from.id != p.id) {
        _dragFrom = from;
        // The text field under the pointer reacts to the click first.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _selectAcross(from, p);
        });
        return;
      }
    }
    _clearCross();
    _dragFrom = p;
  }

  void _pointerMove(PointerMoveEvent e) {
    if (_dragFrom == null || e.kind != PointerDeviceKind.mouse) return;
    _dragAt = e.position;
    _dragUpdate();
    _dragTimer ??= Timer.periodic(const Duration(milliseconds: 40), (_) {
      final box = _pageKey.currentContext?.findRenderObject();
      if (_dragFrom == null || _span == null || box is! RenderBox || !_scroll.hasClients) return;
      final y = box.globalToLocal(_dragAt).dy;
      final by = y < 20 ? (y - 20).clamp(-40.0, -6.0) : y > box.size.height - 20 ? (y - box.size.height + 20).clamp(6.0, 40.0) : 0.0;
      if (by == 0) return;
      _scroll.jumpTo((_scroll.offset + by).clamp(0, _scroll.position.maxScrollExtent).toDouble());
      _dragUpdate();
    });
  }

  void _dragUpdate() {
    final from = _dragFrom, to = _spotAt(_dragAt);
    if (from == null || to == null) return;
    // Within one paragraph the text field handles the drag itself.
    if (to.id == from.id && _crossFrom == null) return;
    if (to != _crossTo) _selectAcross(from, to);
  }

  void _pointerUp(PointerEvent e) {
    _dragTimer?.cancel();
    _dragTimer = null;
    final at = _menuAt;
    _menuAt = null;
    if (at != null) {
      _contextMenu(at);
      return;
    }
    if (_dragFrom == null) return;
    _dragFrom = null;
    // The field where the drag began may have taken the focus back.
    if (_span != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _span != null) _docFocus.requestFocus();
      });
    }
  }

  void _contextMenu(Offset at) {
    final p = _spotAt(at);
    if (p == null) return;
    if (!_marked(doc.blocks.indexWhere((b) => b.id == p.id))) {
      _clearCross();
      final cell = _focus.keys.where((k) => k.startsWith('${p.id}/') && (_rectOf(k, field: true)?.inflate(10).contains(at) ?? false)).firstOrNull;
      final b = _current(p.id)!;
      if (cell != null || b.type.isText) {
        final key = cell ?? b.id;
        setState(() => _active = key);
        _node(key).requestFocus();
        final f = _fields[key];
        final n = f == null ? 0 : ((_editable(key)?.getPositionForPoint(at).offset ?? 0) - (cell == null ? 1 : 0)).clamp(0, f.content.length);
        // A selection under the pointer is kept.
        if (f != null && (f.range.isCollapsed || n < f.range.start || n > f.range.end)) f.selectRange(n, n);
      } else {
        setState(() => _active = b.id);
        _docFocus.requestFocus();
      }
    }
    _blockMenu(at);
  }

  // ---------------------------------------------------------- formatting

  TextAttrs? get _attrs {
    final s = _span;
    if (s == null) return _field?.attrs;
    final first = doc.blocks[s.a];
    return first.type.isText ? first.text.attrsAt(s.from + 1) : null;
  }

  void _align(String v) {
    final all = _targets;
    if (all.isEmpty) return context.toast('Tap a paragraph first');
    _edit(() {
      for (final b in all) {
        b.align = v;
      }
    });
  }

  void _patch(Map<String, dynamic> p) {
    final s = _span;
    if (s != null) {
      _edit(() {
        for (var i = s.a; i <= s.b; i++) {
          final m = _markOf(i);
          if (m == null) continue;
          final b = doc.blocks[i];
          b.text = b.text.apply(m.start, m.end, p);
          _fields[b.id]?.setContent(b.text);
        }
      });
      return;
    }
    final f = _field;
    if (f == null) return context.toast('Tap the text you want to format first');
    f.applyPatch(p);
    _node(_active!).requestFocus();
  }

  void _patchAll(Map<String, dynamic> p) => _edit(() {
        for (final b in doc.blocks) {
          if (b.type.isText) {
            b.text = b.text.apply(0, b.text.length, p);
            _fields[b.id]?.setContent(b.text);
          }
        }
      });

  void _setType(BlockType t) {
    final all = _targets.where((b) => b.type.isText);
    if (all.isEmpty) return context.toast('Tap a paragraph first');
    _applyType(all.every((b) => b.type == t) ? BlockType.paragraph : t);
  }

  void _applyType(BlockType t) {
    final all = _targets.where((b) => b.type.isText).toList();
    if (all.isEmpty) return context.toast('Tap a paragraph first');
    _edit(() {
      for (final b in all) {
        b.type = t;
      }
    });
  }

  void _indent(int by) => _edit(() {
        for (final b in _targets.where((b) => b.type.isText)) {
          b.indent = (b.indent + by).clamp(0, 8).toInt();
        }
      });

  Future<void> _pickStyle() async {
    final b = _targets.where((b) => b.type.isText).firstOrNull;
    if (b == null) return context.toast('Tap a paragraph first');
    final t = await pickFrom<BlockType>(context, 'Paragraph style', [
      for (final t in BlockType.values.where((t) => t.isText)) MenuEntry(t, t.label, null, selected: b.type == t),
    ]);
    if (t != null && mounted) _applyType(t);
  }

  Future<void> _pickSize() async {
    final now = _attrs?.size;
    final v = await pickFrom<double>(context, 'Text size', [
      const MenuEntry(0, 'Default', null),
      for (final s in const [8.0, 9.0, 10.0, 11.0, 12.0, 14.0, 16.0, 18.0, 20.0, 24.0, 28.0, 36.0, 48.0, 72.0])
        MenuEntry(s, s.toStringAsFixed(0), null, selected: now == s),
    ]);
    if (v != null && mounted) _patch({'z': v == 0 ? null : v});
  }

  Future<void> _pickFont() async {
    final now = _attrs?.font ?? 'Default';
    final v = await pickFrom<String>(context, 'Font', [for (final f in fontChoices) MenuEntry(f, f, null, selected: f == now)]);
    if (v != null && mounted) _patch({'f': v == 'Default' ? null : v});
  }

  Future<void> _color(String key, String title) async {
    final a = _attrs;
    final (picked, c) = await pickColor(context, title, current: key == 'c' ? a?.color : a?.highlight);
    if (picked && mounted) _patch({key: c});
  }

  Future<void> _link() async {
    if (_span != null) return context.toast('Select text in one paragraph to add a link');
    final f = _field;
    if (f == null) return context.toast('Select the text to link first');
    final range = f.range;
    final current = f.attrs.link;
    if (current != null) {
      final a = await pickFrom<String>(context, current, const [
        MenuEntry('open', 'Open link', Icons.open_in_new_rounded),
        MenuEntry('copy', 'Copy link', Icons.copy_rounded),
        MenuEntry('edit', 'Edit link', Icons.edit_outlined),
        MenuEntry('remove', 'Remove link', Icons.link_off_rounded),
      ]);
      if (!mounted || a == null) return;
      if (a == 'copy') {
        await Clipboard.setData(ClipboardData(text: current));
        return;
      }
      if (a == 'open') {
        final uri = Uri.tryParse(current);
        final ok = uri != null && const {'http', 'https', 'mailto', 'tel'}.contains(uri.scheme) && await launchUrl(uri, mode: LaunchMode.externalApplication);
        if (!ok && mounted) context.toast('This link could not be opened');
        return;
      }
      // Work on the whole linked passage around the caret.
      var pos = 0;
      for (final r in f.content.runs) {
        final end = pos + r.text.length;
        if (r.attrs.link == current && range.start >= pos && range.start <= end) {
          f.selectRange(pos, end);
          break;
        }
        pos = end;
      }
      if (a == 'remove') return _patch({'l': null});
    } else if (range.isCollapsed) {
      return context.toast('Select the text to link first');
    }
    final keep = f.range;
    var url = await askText(context, 'Link address', initial: current ?? 'https://', action: 'Apply');
    if (url == null || !mounted) return;
    url = url.trim();
    if (url.isNotEmpty && !url.contains(':')) url = 'https://$url';
    f.selectRange(keep.start, keep.end);
    _patch({'l': url.isEmpty ? null : url});
  }

  // ------------------------------------------------------------- inserting

  void _insert(List<DocBlock> blocks, {bool focusLast = false}) {
    final i = _index;
    final at = i < 0 ? doc.blocks.length : i + 1;
    _edit(() {
      doc.blocks.insertAll(at, blocks);
      if (at + blocks.length == doc.blocks.length && !doc.blocks.last.type.isText) doc.blocks.add(DocBlock());
    });
    if (focusLast) _focusBlock(blocks.last.id);
    _reveal(at);
  }

  Future<void> _insertMenu([Offset? at]) async {
    _clearCross();
    final v = await chooseFrom<String>(context, 'Insert', const [
      MenuEntry('image', 'Picture', Icons.image_outlined),
      MenuEntry('table', 'Table', Icons.table_chart_outlined),
      MenuEntry('sheet', 'From spreadsheet', Icons.bar_chart_rounded),
      MenuEntry('check', 'Checklist', Icons.check_box_outlined),
      MenuEntry('divider', 'Divider', Icons.horizontal_rule_rounded),
      MenuEntry('page', 'Page break', Icons.insert_page_break_outlined),
      MenuEntry('toc', 'Table of contents', Icons.toc_rounded),
      MenuEntry('date', "Today's date", Icons.today_rounded),
    ], at);
    if (v == null || !mounted) return;
    switch (v) {
      case 'image':
        final img = await pickImage(context, widget.store, widget.file);
        if (img != null && mounted) _insert([DocBlock(type: BlockType.image, asset: img.name, aspect: img.aspect)]);
      case 'table':
        final size = await _askTableSize();
        if (size == null || !mounted) return;
        final t = DocBlock(type: BlockType.table, rows: [for (var r = 0; r < size.$1; r++) List.filled(size.$2, RichContent.empty, growable: true)]);
        _insert([t]);
        _focusCell(t, 0, 0);
      case 'sheet':
        await _insertFromSheet();
      case 'check':
        _insert([DocBlock(type: BlockType.check)], focusLast: true);
      case 'divider':
        _insert([DocBlock(type: BlockType.divider), DocBlock()], focusLast: true);
      case 'page':
        _insert([DocBlock(type: BlockType.pageBreak), DocBlock()], focusLast: true);
      case 'toc':
        final heads = doc.blocks.where((b) => const {BlockType.h1, BlockType.h2, BlockType.h3}.contains(b.type) && !b.text.isEmpty).toList();
        if (heads.isEmpty) return context.toast('Add headings first, then insert the contents');
        final pages = DocPages(doc, images).pageOf;
        _insert([
          DocBlock.text('Contents', BlockType.h2),
          for (final h in heads)
            DocBlock(text: RichContent.plain('${h.text.text}, page ${pages[h.id] ?? 1}'), indent: h.type.index - BlockType.h1.index),
        ]);
      case 'date':
        final f = _field;
        const months = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];
        final d = DateTime.now();
        final s = '${d.day} ${months[d.month - 1]} ${d.year}';
        if (f == null) return _insert([DocBlock.text(s)]);
        final r = f.range;
        f.setContent(f.content.replace(r.start, r.end, RichContent([TextRun(s, f.attrs)])), caret: r.start + s.length);
        f.onChanged();
    }
  }

  /// Puts the contents of a file from the device after the current block.
  Future<void> _import() async {
    final r = await importInto(context, widget.store, widget.file);
    if (r == null || !mounted) return;
    final blocks = [
      for (final b in DocContent.fromJson(r.content).blocks) _copyOf(b)..asset = r.rename[b.asset] ?? b.asset,
    ];
    final blank = doc.blocks.length == 1 && doc.blocks.single.type.isText && doc.blocks.single.text.isEmpty ? doc.blocks.single : null;
    session.commit();
    _insert(blocks);
    if (blank != null) _edit(() => doc.blocks.remove(blank));
    session.touch(now: true);
    if (blocks.first.type.isText) _focusBlock(blocks.first.id, caret: 0);
    context.toast('Imported. Undo takes it out again.');
  }

  // ----------------------------------------------------- from a spreadsheet

  Future<void> _insertFromSheet() async {
    final link = await pickSheetLink(context, widget.store, docTableLimit);
    if (link == null || !mounted) return;
    try {
      final b = await _blockFor(link, SheetReader(widget.store));
      if (mounted) _insert([b]);
    } on FormatException catch (e) {
      if (mounted) context.toast(e.message);
    }
  }

  /// Builds the table, or the picture of the chart, that [link] points to.
  /// [old] is the asset shown now, kept when the chart looks the same.
  Future<DocBlock> _blockFor(SheetLink link, SheetReader reader, {String? old}) async {
    final part = await reader.read(link, docTableLimit);
    final chart = part.chart;
    if (chart == null) {
      return DocBlock(type: BlockType.table, link: link, rows: [
        for (final row in part.cells!)
          [
            for (final c in row)
              c.text.isEmpty
                  ? RichContent.empty
                  : RichContent([
                      TextRun(
                          c.text,
                          TextAttrs(
                              bold: c.style.bold,
                              italic: c.style.italic,
                              underline: c.style.underline,
                              strike: c.style.strike,
                              // Light text on a filled cell would vanish here.
                              color: c.style.fill == null ? c.style.color : null))
                    ])
          ],
      ]);
    }
    const width = 640.0;
    final height = width / part.aspect.clamp(0.5, 4);
    final png = await rasterPng(width, height, 2, (c) {
      final r = Offset.zero & Size(width, height);
      c.drawRect(r, Paint()..color = Colors.white);
      paintChart(c, r, chart, fontSize: 14);
    });
    final same = old != null && listEquals(widget.store.asset(widget.file.id, old), png);
    return DocBlock(type: BlockType.image, link: link, asset: same ? old : await widget.store.addAsset(widget.file.id, png), aspect: width / height);
  }

  static String _dataOf(DocBlock b) => jsonEncode([b.asset, b.rows?.map((r) => r.map((c) => c.toJson()).toList()).toList()]);

  /// Brings linked blocks up to date. [to] gives them another source.
  Future<void> _refreshLinked(List<DocBlock> blocks, {SheetLink? to}) async {
    final reader = SheetReader(widget.store);
    final fresh = <String, DocBlock>{};
    String? problem;
    for (final b in blocks) {
      final link = to ?? b.link;
      if (link == null) continue;
      try {
        final n = await _blockFor(link, reader, old: b.asset);
        if (to != null || _dataOf(n) != _dataOf(b)) fresh[b.id] = n;
      } on FormatException catch (e) {
        problem = e.message;
      }
    }
    if (!mounted) return;
    if (fresh.isNotEmpty) {
      final cell = (_active ?? '').split('/');
      // One undo step of its own.
      session.commit();
      setState(() {
        for (final b in doc.blocks) {
          final n = fresh[b.id];
          if (n == null) continue;
          b
            ..type = n.type
            ..rows = n.rows
            ..asset = n.asset
            ..aspect = n.aspect
            ..link = n.link;
          _dropCells(b.id);
        }
      });
      session.touch(now: true);
      final b = _block;
      if (cell.length == 3 && b != null && fresh.containsKey(b.id)) {
        if (b.type == BlockType.table) {
          _focusCell(b, int.parse(cell[1]).clamp(0, b.rows!.length - 1), int.parse(cell[2]).clamp(0, b.rows!.first.length - 1));
        } else {
          setState(() => _active = b.id);
          _docFocus.requestFocus();
        }
      }
    }
    if (problem != null) {
      final one = blocks.length == 1 ? blocks.first : null;
      return context.toast(problem, action: one == null ? null : 'Choose again', onAction: one == null ? null : () => _relink(one));
    }
    context.toast(fresh.isEmpty ? 'Already up to date' : 'Updated from the spreadsheet');
  }

  Future<void> _relink(DocBlock b) async {
    if (!mounted) return;
    final link = await pickSheetLink(context, widget.store, docTableLimit, now: b.link);
    if (link != null && mounted) await _refreshLinked([b], to: link);
  }

  Future<void> _openSource(DocBlock b) async {
    final file = widget.store.byId(b.link?.file);
    if (file == null) return context.toast('The spreadsheet this came from was deleted.');
    await openFile(context, file);
  }

  /// Line under a linked block. Seen only while editing.
  Widget _linkLine(DocBlock b) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Row(children: [
          Icon(Icons.link_rounded, size: 16, color: context.colors.onSurfaceVariant),
          const SizedBox(width: 6),
          Flexible(
              child: Text('From ${linkLabel(widget.store, b.link!)}',
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: context.colors.onSurfaceVariant))),
          TextButton(
              style: TextButton.styleFrom(visualDensity: VisualDensity.compact, textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
              onPressed: () => _refreshLinked([b]),
              child: const Text('Update')),
        ]),
      );

  Future<(int, int)?> _askTableSize() {
    var rows = 3, cols = 3;
    return showDialog<(int, int)>(
      context: context,
      builder: (c) => StatefulBuilder(builder: (c, set) {
        Widget stepper(String label, int v, int max, void Function(int) on) => Row(children: [
              Expanded(child: Text(label)),
              IconButton(tooltip: 'Fewer ${label.toLowerCase()}', icon: const Icon(Icons.remove_rounded), onPressed: v > 1 ? () => set(() => on(v - 1)) : null),
              SizedBox(width: 28, child: Text('$v', textAlign: TextAlign.center)),
              IconButton(tooltip: 'More ${label.toLowerCase()}', icon: const Icon(Icons.add_rounded), onPressed: v < max ? () => set(() => on(v + 1)) : null),
            ]);
        return AlertDialog(
          title: const Text('Insert table'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            stepper('Rows', rows, 50, (v) => rows = v),
            stepper('Columns', cols, 8, (v) => cols = v),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(c, (rows, cols)), child: const Text('Insert')),
          ],
        );
      }),
    );
  }

  // ----------------------------------------------------------- block menu

  Future<void> _blockMenu([Offset? at]) async {
    final i = _index;
    if (i < 0) return context.toast('Tap a paragraph, picture or table first');
    final b = doc.blocks[i];
    final across = _span != null;
    final f = across ? null : _field;
    final cellKey = (_active ?? '').split('/');
    final table = !across && b.type == BlockType.table;
    final image = !across && b.type == BlockType.image;
    final some = across || f == null || !f.range.isCollapsed;
    final v = await chooseFrom<String>(context, across ? 'Selection' : b.type.label, [
      if (some) ...[
        MenuEntry('cut', 'Cut', Icons.content_cut_rounded, hint: shortcut('X')),
        MenuEntry('clip', 'Copy', Icons.copy_rounded, hint: shortcut('C')),
      ],
      MenuEntry('paste', 'Paste', Icons.content_paste_rounded, hint: shortcut('V')),
      MenuEntry('plain', 'Paste without formatting', Icons.content_paste_go_rounded, hint: shortcut('V', shift: true)),
      MenuEntry('all', 'Select all', Icons.select_all_rounded, hint: shortcut('A')),
      null,
      if (table) ...const [
        MenuEntry('rowUp', 'Add row above', Icons.add_rounded),
        MenuEntry('rowAdd', 'Add row below', Icons.add_rounded),
        MenuEntry('colLeft', 'Add column to the left', Icons.add_rounded),
        MenuEntry('colAdd', 'Add column to the right', Icons.add_rounded),
        MenuEntry('rowDel', 'Delete row', Icons.remove_rounded),
        MenuEntry('colDel', 'Delete column', Icons.remove_rounded),
        null,
      ],
      if (image) ...const [
        MenuEntry('w25', 'Small', Icons.photo_size_select_small_rounded),
        MenuEntry('w50', 'Medium', Icons.photo_size_select_large_rounded),
        MenuEntry('w100', 'Full width', Icons.photo_size_select_actual_outlined),
        null,
      ],
      if (!across && b.link != null) ...const [
        MenuEntry('refresh', 'Update from spreadsheet', Icons.sync_rounded),
        MenuEntry('source', 'Open spreadsheet', Icons.open_in_new_rounded),
        MenuEntry('relink', 'Change cells or chart', Icons.grid_on_rounded),
        MenuEntry('unlink', 'Disconnect from spreadsheet', Icons.link_off_rounded),
        null,
      ],
      if (across || b.type.isText) const MenuEntry('style', 'Paragraph style', Icons.text_format_rounded),
      if (!across) ...[
        if (f != null) MenuEntry('link', 'Link', Icons.link_rounded, hint: shortcut('K')),
        const MenuEntry('insert', 'Insert', Icons.add_circle_outline_rounded),
        const MenuEntry('comment', 'Comment', Icons.mode_comment_outlined),
        null,
        const MenuEntry('up', 'Move up', Icons.arrow_upward_rounded),
        const MenuEntry('down', 'Move down', Icons.arrow_downward_rounded),
        const MenuEntry('copy', 'Duplicate', Icons.copy_all_rounded),
      ],
      MenuEntry('delete', across ? 'Delete selection' : 'Delete ${b.type.isText ? 'paragraph' : b.type.label.toLowerCase()}', Icons.delete_outline_rounded, danger: true),
    ], at);
    if (v == null || !mounted) return;
    final r = cellKey.length == 3 ? int.parse(cellKey[1]) : (b.rows?.length ?? 1) - 1;
    final c = cellKey.length == 3 ? int.parse(cellKey[2]) : (b.rows?.firstOrNull?.length ?? 1) - 1;
    void tableEdit(void Function(List<List<RichContent>>) change, {int row = 0, int col = 0}) {
      _edit(() {
        change(b.rows!);
        _dropCells(b.id);
      });
      _focusCell(b, (r + row).clamp(0, b.rows!.length - 1), (c + col).clamp(0, b.rows!.first.length - 1));
    }

    void addRow(int to) => tableEdit((t) => t.insert(to, List.filled(t.first.length, RichContent.empty, growable: true)), row: to - r);
    void addColumn(int to) => tableEdit((t) {
          for (final row in t) {
            row.insert(to, RichContent.empty);
          }
        }, col: to - c);

    switch (v) {
      case 'cut':
        await _copy(cut: true);
      case 'clip':
        await _copy();
      case 'paste':
        await _paste();
      case 'plain':
        await _paste(plain: true);
      case 'all':
        _selectAll();
      case 'style':
        await _pickStyle();
      case 'link':
        await _link();
      case 'insert':
        await _insertMenu(at);
      case 'rowUp':
        addRow(r);
      case 'rowAdd':
        addRow(r + 1);
      case 'colLeft':
        addColumn(c);
      case 'colAdd':
        addColumn(c + 1);
      case 'rowDel':
        if (b.rows!.length == 1) return _removeBlock(i);
        tableEdit((t) => t.removeAt(r));
      case 'colDel':
        if (b.rows!.first.length == 1) return _removeBlock(i);
        tableEdit((t) {
          for (final row in t) {
            row.removeAt(c);
          }
        });
      case 'refresh':
        await _refreshLinked([b]);
      case 'source':
        await _openSource(b);
      case 'relink':
        await _relink(b);
      case 'unlink':
        _edit(() => b.link = null);
      case 'w25':
        _edit(() => b.width = 0.3);
      case 'w50':
        _edit(() => b.width = 0.6);
      case 'w100':
        _edit(() => b.width = 1);
      case 'up':
        _moveBlock(-1);
      case 'down':
        _moveBlock(1);
      case 'copy':
        _edit(() => doc.blocks.insert(i + 1, _copyOf(b)));
      case 'comment':
        await _comments(b);
      case 'delete':
        across ? _removeCross() : _removeBlock(i);
    }
  }

  void _dropCells(String id) {
    final gone = _fields.keys.where((k) => k.startsWith('$id/')).toList();
    final old = [for (final k in gone) _fields.remove(k)!];
    final nodes = [for (final k in gone) _focus.remove(k)].whereType<FocusNode>().toList();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final c in old) {
        c.dispose();
      }
      for (final n in nodes) {
        n.dispose();
      }
    });
  }

  Future<void> _comments(DocBlock b) async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      constraints: const BoxConstraints(maxWidth: 640),
      builder: (c) => StatefulBuilder(
        builder: (c, set) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              const Text('Comments', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
              if (b.comments.isEmpty) const Padding(padding: EdgeInsets.symmetric(vertical: 12), child: Text('No comments on this part yet.')),
              Flexible(
                child: ListView(shrinkWrap: true, children: [
                  for (final m in b.comments.toList())
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(m.text, style: TextStyle(decoration: m.resolved ? TextDecoration.lineThrough : null)),
                      subtitle: Text(timeAgo(m.at)),
                      leading: IconButton(
                          tooltip: m.resolved ? 'Reopen' : 'Resolve',
                          icon: Icon(m.resolved ? Icons.check_circle_rounded : Icons.check_circle_outline_rounded),
                          onPressed: () {
                            set(() => m.resolved = !m.resolved);
                            _edit(() {});
                          }),
                      trailing: IconButton(
                          tooltip: 'Delete comment',
                          icon: const Icon(Icons.delete_outline_rounded),
                          onPressed: () {
                            set(() => b.comments.remove(m));
                            _edit(() {});
                          }),
                    ),
                ]),
              ),
              const SizedBox(height: 8),
              FilledButton(
                  onPressed: () async {
                    final t = await askText(c, 'Add comment', action: 'Add', lines: 3);
                    if (t == null || t.trim().isEmpty) return;
                    b.comments.add(DocComment(t.trim(), DateTime.now()));
                    if (c.mounted) set(() {});
                    if (mounted) _edit(() {});
                  },
                  child: const Text('Add comment')),
            ]),
          ),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------- search

  /// Matches as (block index, start offset).
  List<(int, int)> get _hits {
    final q = _matchCase ? _find.text : _find.text.toLowerCase();
    if (q.isEmpty) return const [];
    final out = <(int, int)>[];
    for (var i = 0; i < doc.blocks.length; i++) {
      if (!doc.blocks[i].type.isText) continue;
      final t = _matchCase ? doc.blocks[i].text.text : doc.blocks[i].text.text.toLowerCase();
      for (var at = t.indexOf(q); at >= 0; at = t.indexOf(q, at + q.length)) {
        out.add((i, at));
      }
    }
    return out;
  }

  Future<void> _goTo(int n) async {
    final hits = _hits;
    if (hits.isEmpty) return setState(() => _hit = -1);
    setState(() => _hit = (n + hits.length) % hits.length);
    final (i, at) = hits[_hit];
    await _reveal(i);
    if (!mounted) return;
    final id = doc.blocks[i].id;
    _node(id).requestFocus();
    WidgetsBinding.instance.addPostFrameCallback((_) => _fields[id]?.selectRange(at, at + _find.text.length));
  }

  void _openSearch() {
    _clearCross();
    setState(() => _searching = true);
    _findFocus.requestFocus();
    _find.selection = TextSelection(baseOffset: 0, extentOffset: _find.text.length);
  }

  void _closeSearch() {
    setState(() => _searching = false);
    final b = _block;
    b != null && b.type.isText ? _focusBlock(b.id, caret: _fields[b.id]?.caret) : _docFocus.requestFocus();
  }

  void _replaceOne() {
    final hits = _hits;
    if (_hit < 0 || _hit >= hits.length) {
      _goTo(0);
      return;
    }
    final (i, at) = hits[_hit];
    final b = doc.blocks[i];
    _edit(() => b.text = b.text.replace(at, at + _find.text.length, RichContent([TextRun(_replace.text, b.text.attrsAt(at + 1))])));
    _fields[b.id]?.setContent(b.text);
    if (_hits.isNotEmpty) _goTo(_hit);
  }

  void _replaceAll() {
    final n = _hits.length;
    if (n == 0) return;
    _edit(() {
      for (final b in doc.blocks.where((b) => b.type.isText)) {
        final next = b.text.replaceAll(_find.text, _replace.text, caseSensitive: _matchCase);
        if (next.text == b.text.text) continue;
        b.text = next;
        _fields[b.id]?.setContent(next);
      }
      _hit = -1;
    });
    context.toast('$n ${n == 1 ? 'match' : 'matches'} replaced');
  }

  /// Scrolls to a block even when the list has not built it yet.
  Future<void> _reveal(int index) async {
    for (var tries = 0; tries < 40; tries++) {
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted || !_scroll.hasClients || index >= doc.blocks.length) return;
      final ctx = _keys[doc.blocks[index].id]?.currentContext;
      if (ctx != null && ctx.mounted) {
        await Scrollable.ensureVisible(ctx, alignment: 0.3, duration: const Duration(milliseconds: 200));
        return;
      }
      var first = -1;
      for (var i = 0; i < doc.blocks.length; i++) {
        if (_keys[doc.blocks[i].id]?.currentContext != null) {
          first = i;
          break;
        }
      }
      final p = _scroll.position;
      final to = p.pixels + p.viewportDimension * (index < first ? -0.9 : 0.9);
      final clamped = to.clamp(p.minScrollExtent, p.maxScrollExtent).toDouble();
      if (clamped == p.pixels) return;
      _scroll.jumpTo(clamped);
    }
  }

  // ------------------------------------------------------------- overflow

  Future<void> _more() async {
    final linked = [for (final b in doc.blocks) if (b.link != null) b];
    final v = await pickFrom<String>(context, widget.file.name, [
      const MenuEntry('share', 'Share or export', Icons.ios_share_rounded),
      const MenuEntry('import', 'Import a Word document here', Icons.file_download_outlined),
      if (linked.isNotEmpty) const MenuEntry('refresh', 'Update everything from spreadsheets', Icons.sync_rounded),
      const MenuEntry('history', 'Version history', Icons.history_rounded),
      const MenuEntry('version', 'Save a named version', Icons.bookmark_add_outlined),
      const MenuEntry('pages', 'Page preview', Icons.auto_stories_outlined),
      const MenuEntry('setup', 'Page setup', Icons.crop_portrait_rounded),
      const MenuEntry('outline', 'Outline', Icons.segment_rounded),
      const MenuEntry('comments', 'All comments', Icons.mode_comment_outlined),
      const MenuEntry('count', 'Word count', Icons.numbers_rounded),
      const MenuEntry('format', 'Format whole document', Icons.format_paint_outlined),
    ]);
    if (v == null || !mounted) return;
    switch (v) {
      case 'share':
        await shareFlow(context, widget.file, beforeExport: session.commit);
      case 'import':
        await _import();
      case 'refresh':
        await _refreshLinked(linked);
      case 'history':
        await openHistory(context, widget.store, widget.file, session: session);
      case 'version':
        await nameVersion(context, session);
      case 'pages':
        await images.loadAll(doc.blocks.map((b) => b.asset));
        if (mounted) await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => PagePreview(doc: doc, images: images)));
      case 'setup':
        await showModalBottomSheet<void>(
            context: context,
            showDragHandle: true,
            isScrollControlled: true,
            constraints: const BoxConstraints(maxWidth: 640),
            builder: (_) => _PageSetup(doc: doc, onChanged: () => _edit(() {})));
      case 'outline':
        final heads = [for (final (i, b) in doc.blocks.indexed) if (b.type.isHeading && !b.text.isEmpty) i];
        if (heads.isEmpty) return context.toast('Headings you add will appear here');
        final to = await pickFrom<int>(context, 'Outline', [
          for (final i in heads) MenuEntry(i, '${'    ' * (doc.blocks[i].type.index - 1)}${doc.blocks[i].text.text}', null),
        ]);
        if (to != null) await _reveal(to);
      case 'comments':
        final marked = [for (final (i, b) in doc.blocks.indexed) if (b.comments.any((c) => !c.resolved)) i];
        if (marked.isEmpty) return context.toast('No open comments');
        final to = await pickFrom<int>(context, 'Open comments', [
          for (final i in marked) MenuEntry(i, doc.blocks[i].comments.firstWhere((c) => !c.resolved).text, Icons.mode_comment_outlined),
        ]);
        if (to == null || !mounted) return;
        await _reveal(to);
        if (mounted) await _comments(doc.blocks[to]);
      case 'count':
        final text = doc.plainText;
        final words = doc.wordCount;
        await showDialog<void>(
          context: context,
          builder: (c) => AlertDialog(
            title: const Text('Word count'),
            content: Text('Pages: ${DocPages(doc, images).pages.length}\nWords: $words\n'
                'Characters: ${text.replaceAll('\n', '').length}\n'
                'Without spaces: ${text.replaceAll(RegExp(r'\s'), '').length}\n'
                'Paragraphs: ${doc.blocks.where((b) => b.type.isText && !b.text.isEmpty).length}\n'
                'Reading time: about ${(words / 200).ceil()} min'),
            actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('Close'))],
          ),
        );
      case 'format':
        final a = await pickFrom<String>(context, 'Format whole document', const [
          MenuEntry('font', 'Font', Icons.font_download_outlined),
          MenuEntry('spacing', 'Line spacing', Icons.format_line_spacing_rounded),
          MenuEntry('clear', 'Clear text formatting', Icons.format_clear_rounded),
        ]);
        if (a == null || !mounted) return;
        if (a == 'clear') return _patchAll(_plain);
        if (a == 'font') {
          final f = await pickFrom<String>(context, 'Document font', [for (final f in fontChoices) MenuEntry(f, f, null, selected: f == doc.font)]);
          if (f != null) _edit(() => doc.font = f);
        } else {
          final s = await pickFrom<double>(context, 'Line spacing', [
            for (final s in const [1.15, 1.4, 1.6, 1.8, 2.2]) MenuEntry(s, s == 1.4 ? '$s (default)' : '$s', null, selected: s == doc.lineSpacing),
          ]);
          if (s != null) _edit(() => doc.lineSpacing = s);
        }
    }
  }

  static const _plain = {'b': null, 'i': null, 'u': null, 's': null, 'sc': null, 'c': null, 'h': null, 'z': null, 'f': null, 'l': null};

  // ----------------------------------------------------------------- view

  @override
  Widget build(BuildContext context) => Focus(
        focusNode: _docFocus,
        // On a computer the first paragraph takes the focus instead.
        autofocus: !(isDesktop && doc.blocks.first.type.isText),
        onKeyEvent: _key,
        child: Scaffold(
          appBar: EditorBar(session: session, actions: [
            IconButton(tooltip: 'Find and replace', icon: const Icon(Icons.search_rounded), onPressed: () => _searching ? _closeSearch() : _openSearch()),
            IconButton(tooltip: 'More', icon: const Icon(Icons.more_vert_rounded), onPressed: _more),
          ]),
          body: Column(children: [
            if (_searching) _searchBar(),
            Expanded(child: _page()),
            SafeArea(top: false, child: ValueListenableBuilder(valueListenable: _toolbarTick, builder: (_, __, ___) => _toolbar())),
          ]),
        ),
      );

  void _toggle(String key, bool? on) => _patch({key: on == true ? null : true});

  Widget _page() => LayoutBuilder(builder: (context, box) {
        final wide = box.maxWidth > 860;
        final side = wide ? (box.maxWidth - 820) / 2 : 0.0;
        return Container(
          margin: EdgeInsets.symmetric(horizontal: side),
          color: context.colors.surface,
          child: Listener(
            key: _pageKey,
            onPointerDown: _down,
            onPointerMove: _pointerMove,
            onPointerUp: _pointerUp,
            onPointerCancel: _pointerUp,
            child: ListenableBuilder(
            listenable: images,
            builder: (context, _) => ListView.builder(
              controller: _scroll,
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              padding: EdgeInsets.fromLTRB(wide ? 72 : 20, wide ? 56 : 20, wide ? 72 : 20, 160),
              itemCount: doc.blocks.length + 1,
              itemBuilder: (context, i) {
                if (i == doc.blocks.length) {
                  // Tapping the empty area continues the document.
                  return GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () {
                      final last = doc.blocks.last;
                      if (!last.type.isText) {
                        final b = DocBlock();
                        _edit(() => doc.blocks.add(b));
                        _focusBlock(b.id);
                      } else {
                        _focusBlock(last.id, caret: last.text.length);
                      }
                    },
                    child: const SizedBox(height: 200),
                  );
                }
                final b = doc.blocks[i];
                return KeyedSubtree(key: _keys.putIfAbsent(b.id, GlobalKey.new), child: _buildBlock(b, i));
              },
            ),
          ),
          ),
        );
      });

  Widget _buildBlock(DocBlock b, int i) {
    final open = b.comments.where((c) => !c.resolved).length;
    final block = switch (b.type) {
      BlockType.image => _imageBlock(b),
      BlockType.table => _tableBlock(b),
      BlockType.divider => _selectable(b, Padding(padding: const EdgeInsets.symmetric(vertical: 10), child: Divider(height: 2, color: context.colors.outlineVariant))),
      BlockType.pageBreak => _selectable(
          b,
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Row(children: [
              const Expanded(child: Divider()),
              Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: Text('Page break', style: TextStyle(fontSize: 12, color: context.colors.onSurfaceVariant))),
              const Expanded(child: Divider()),
            ]),
          )),
      _ => _textBlock(b, i),
    };
    final body = b.link == null ? block : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [block, _linkLine(b)]);
    if (open == 0) return body;
    return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Expanded(child: Container(decoration: BoxDecoration(color: const Color(0x33F5B700), borderRadius: BorderRadius.circular(6)), child: body)),
      IconButton(tooltip: '$open open ${open == 1 ? 'comment' : 'comments'}', icon: const Icon(Icons.mode_comment_rounded, size: 18), color: Brand.orange, onPressed: () => _comments(b)),
    ]);
  }

  Widget _textBlock(DocBlock b, int i) {
    final ink = context.colors.onSurface;
    final style = blockStyle(b.type, ink, doc.lineSpacing, doc.font);
    final controller = _blockField(b)..mark = _markOf(i);
    final field = TextField(
      // Keeps the field, and the keyboard, when a list mark is put beside it.
      key: GlobalObjectKey(controller),
      controller: controller,
      onTapOutside: (_) {},
      contextMenuBuilder: _touchMenu,
      focusNode: _node(b.id),
      maxLines: null,
      keyboardType: TextInputType.multiline,
      textCapitalization: b.type == BlockType.code ? TextCapitalization.none : TextCapitalization.sentences,
      textAlign: alignOf(b.align),
      style: b.type == BlockType.check && b.checked
          ? style.copyWith(decoration: TextDecoration.lineThrough, color: context.colors.onSurfaceVariant)
          : style,
      decoration: InputDecoration(
        isDense: true,
        filled: false,
        border: InputBorder.none,
        enabledBorder: InputBorder.none,
        focusedBorder: InputBorder.none,
        contentPadding: const EdgeInsets.symmetric(vertical: 4),
        hintText: doc.blocks.length == 1 ? 'Start writing' : null,
      ),
    );
    final Widget? mark = switch (b.type) {
      BlockType.bullet => Text(const ['\u2022', '\u25E6', '\u25AA'][b.indent % 3], style: style),
      BlockType.number => Text('${doc.numberFor(i)}.', style: style),
      BlockType.check => SizedBox(
          width: 28,
          height: 28,
          child: Checkbox(value: b.checked, onChanged: (v) => _edit(() => b.checked = v ?? false), materialTapTargetSize: MaterialTapTargetSize.padded)),
      _ => null,
    };
    Widget w = mark == null
        ? field
        : Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Container(width: 34, padding: EdgeInsets.only(top: b.type == BlockType.check ? 0 : 4), alignment: Alignment.topLeft, child: mark),
            Expanded(child: field),
          ]);
    if (b.type == BlockType.quote) {
      w = Container(
          padding: const EdgeInsets.only(left: 14), decoration: const BoxDecoration(border: Border(left: BorderSide(color: Brand.blue, width: 3))), child: w);
    }
    if (b.type == BlockType.code) {
      w = Container(padding: const EdgeInsets.symmetric(horizontal: 12), color: context.colors.surfaceContainerHighest, child: w);
    }
    return Padding(padding: EdgeInsets.only(left: b.indent * 24.0, top: i == 0 ? 0 : spaceBefore(b.type)), child: w);
  }

  /// The menu over selected text on touch screens. With a mouse, the right
  /// click menu is used instead.
  Widget _touchMenu(BuildContext context, EditableTextState state) {
    if (isDesktop) return const SizedBox.shrink();
    return AdaptiveTextSelectionToolbar.buttonItems(
      anchors: state.contextMenuAnchors,
      buttonItems: [
        for (final item in state.contextMenuButtonItems)
          switch (item.type) {
            ContextMenuButtonType.cut => _touchItem(item, state, () => _copy(cut: true)),
            ContextMenuButtonType.copy => _touchItem(item, state, _copy),
            ContextMenuButtonType.paste => _touchItem(item, state, _paste),
            ContextMenuButtonType.selectAll => _touchItem(item, state, _selectAll),
            _ => item,
          }
      ],
    );
  }

  ContextMenuButtonItem _touchItem(ContextMenuButtonItem item, EditableTextState state, void Function() run) => item.copyWith(onPressed: () {
        state.hideToolbar();
        run();
      });

  Widget _selectable(DocBlock b, Widget child) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          _clearCross();
          _docFocus.requestFocus();
          setState(() => _active = b.id);
        },
        onLongPress: () {
          setState(() => _active = b.id);
          _blockMenu();
        },
        child: Container(
            decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: _active == b.id || _marked(doc.blocks.indexOf(b)) ? context.colors.primary : Colors.transparent, width: 2)),
            child: child),
      );

  Widget _imageBlock(DocBlock b) {
    final image = images.get(b.asset);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Align(
        alignment: switch (b.align) { 'center' => Alignment.center, 'right' => Alignment.centerRight, _ => Alignment.centerLeft },
        child: LayoutBuilder(builder: (context, box) {
          final right = b.align == 'right';
          return SizedBox(
            width: box.maxWidth * b.width.clamp(0.1, 1).toDouble(),
            child: Stack(children: [
              _selectable(
                  b,
                  AspectRatio(
                      aspectRatio: b.aspect <= 0 ? 1.5 : b.aspect,
                      child: image == null
                          ? Container(color: context.colors.surfaceContainerHighest, child: const Icon(Icons.image_outlined))
                          : RawImage(image: image, fit: BoxFit.fill))),
              if (_active == b.id && _span == null)
                Positioned(
                  right: right ? null : 0,
                  left: right ? 0 : null,
                  bottom: 0,
                  width: 32,
                  height: 32,
                  child: MouseRegion(
                    cursor: right ? SystemMouseCursors.resizeUpRightDownLeft : SystemMouseCursors.resizeUpLeftDownRight,
                    child: GestureDetector(
                      key: const ValueKey('picture size'),
                      behavior: HitTestBehavior.opaque,
                      dragStartBehavior: DragStartBehavior.down,
                      onPanUpdate: (d) {
                        // A centred picture grows on both sides.
                        final by = d.delta.dx * (right ? -1 : b.align == 'center' ? 2 : 1) / box.maxWidth;
                        setState(() => b.width = (b.width + by).clamp(0.1, 1).toDouble());
                      },
                      onPanEnd: (_) => session.touch(now: true),
                      child: Align(
                        alignment: right ? Alignment.bottomLeft : Alignment.bottomRight,
                        child: Container(width: 14, height: 14, decoration: BoxDecoration(color: Brand.blue, border: Border.all(color: Colors.white, width: 2))),
                      ),
                    ),
                  ),
                ),
            ]),
          );
        }),
      ),
    );
  }

  Widget _tableBlock(DocBlock b) {
    final rows = b.rows ?? const <List<RichContent>>[];
    if (rows.isEmpty || rows.first.isEmpty) return const SizedBox.shrink();
    final style = blockStyle(BlockType.paragraph, context.colors.onSurface, 1.3, doc.font).copyWith(fontSize: 15);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: LayoutBuilder(builder: (context, box) {
        final cols = rows.first.length;
        final width = (box.maxWidth / cols) < 96 ? 96.0 * cols : box.maxWidth;
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: SizedBox(
            width: width,
            child: Table(
              border: TableBorder.all(color: _activeBlockId == b.id || _marked(doc.blocks.indexOf(b)) ? context.colors.primary : context.colors.outlineVariant),
              defaultVerticalAlignment: TableCellVerticalAlignment.middle,
              children: [
                for (var r = 0; r < rows.length; r++)
                  TableRow(children: [
                    for (var c = 0; c < cols; c++)
                      TextField(
                        controller: _cellField(b, r, c),
                        focusNode: _node('${b.id}/$r/$c'),
                        onTapOutside: (_) {},
                        contextMenuBuilder: _touchMenu,
                        maxLines: null,
                        style: style,
                        textCapitalization: TextCapitalization.sentences,
                        decoration: const InputDecoration(
                            isDense: true,
                            filled: false,
                            border: InputBorder.none,
                            enabledBorder: InputBorder.none,
                            focusedBorder: InputBorder.none,
                            contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 10)),
                      ),
                  ]),
              ],
            ),
          ),
        );
      }),
    );
  }

  Widget _searchBar() {
    final n = _hits.length;
    return Material(
      color: context.colors.surface,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
        child: Column(children: [
          Row(children: [
            Expanded(
                child: TextField(
                    controller: _find,
                    focusNode: _findFocus,
                    decoration: InputDecoration(hintText: 'Find', suffixText: _find.text.isEmpty ? null : n == 0 ? 'No matches' : _hit < 0 ? '$n' : '${_hit + 1} of $n'),
                    onChanged: (_) => setState(() => _hit = -1),
                    onSubmitted: (_) => _goTo(_hit + 1))),
            IconButton(tooltip: 'Match case', isSelected: _matchCase, icon: const Icon(Icons.text_fields_rounded), onPressed: () => setState(() => _matchCase = !_matchCase)),
            IconButton(tooltip: 'Previous', icon: const Icon(Icons.keyboard_arrow_up_rounded), onPressed: n == 0 ? null : () => _goTo(_hit < 0 ? n - 1 : _hit - 1)),
            IconButton(tooltip: 'Next', icon: const Icon(Icons.keyboard_arrow_down_rounded), onPressed: n == 0 ? null : () => _goTo(_hit + 1)),
            IconButton(tooltip: 'Close', icon: const Icon(Icons.close_rounded), onPressed: _closeSearch),
          ]),
          const SizedBox(height: 8),
          Row(children: [
            Expanded(child: TextField(controller: _replace, decoration: const InputDecoration(hintText: 'Replace with'))),
            TextButton(onPressed: n == 0 ? null : _replaceOne, child: const Text('Replace')),
            TextButton(onPressed: n == 0 ? null : _replaceAll, child: const Text('All')),
          ]),
        ]),
      ),
    );
  }

  Widget _toolbar() {
    final a = _attrs ?? TextAttrs.plain;
    final b = _block;
    final type = b?.type ?? BlockType.paragraph;
    return ToolStrip(children: [
      ToolButton(Icons.add_circle_outline_rounded, 'Insert', _insertMenu, color: context.colors.primary),
      TextButton(onPressed: _pickStyle, child: Text(type.isText ? type.label : 'Normal text')),
      const ToolDivider(),
      ToolButton(Icons.format_bold_rounded, 'Bold', () => _toggle('b', a.bold), active: a.bold),
      ToolButton(Icons.format_italic_rounded, 'Italic', () => _toggle('i', a.italic), active: a.italic),
      ToolButton(Icons.format_underlined_rounded, 'Underline', () => _toggle('u', a.underline), active: a.underline),
      ToolButton(Icons.strikethrough_s_rounded, 'Strikethrough', () => _toggle('s', a.strike), active: a.strike),
      ToolButton(Icons.format_color_text_rounded, 'Text colour', () => _color('c', 'Text colour'), color: a.color == null ? null : Color(a.color!)),
      ToolButton(Icons.border_color_rounded, 'Highlight', () => _color('h', 'Highlight'), active: a.highlight != null),
      ToolButton(Icons.format_size_rounded, 'Text size', _pickSize, active: a.size != null),
      ToolButton(Icons.font_download_outlined, 'Font', _pickFont, active: a.font != null),
      ToolButton(Icons.link_rounded, 'Link', _link, active: a.link != null),
      const ToolDivider(),
      ToolButton(Icons.format_list_bulleted_rounded, 'Bulleted list', () => _setType(BlockType.bullet), active: type == BlockType.bullet),
      ToolButton(Icons.format_list_numbered_rounded, 'Numbered list', () => _setType(BlockType.number), active: type == BlockType.number),
      ToolButton(Icons.checklist_rounded, 'Checklist', () => _setType(BlockType.check), active: type == BlockType.check),
      ToolButton(Icons.format_indent_decrease_rounded, 'Decrease indent', () => _indent(-1)),
      ToolButton(Icons.format_indent_increase_rounded, 'Increase indent', () => _indent(1)),
      const ToolDivider(),
      ToolButton(Icons.format_align_left_rounded, 'Align left', () => _align('left'), active: b?.align == 'left'),
      ToolButton(Icons.format_align_center_rounded, 'Align centre', () => _align('center'), active: b?.align == 'center'),
      ToolButton(Icons.format_align_right_rounded, 'Align right', () => _align('right'), active: b?.align == 'right'),
      ToolButton(Icons.format_align_justify_rounded, 'Justify', () => _align('justify'), active: b?.align == 'justify'),
      const ToolDivider(),
      ToolButton(Icons.superscript_rounded, 'Superscript', () => _patch({'sc': a.script == 1 ? null : 1}), active: a.script == 1),
      ToolButton(Icons.subscript_rounded, 'Subscript', () => _patch({'sc': a.script == -1 ? null : -1}), active: a.script == -1),
      ToolButton(Icons.format_clear_rounded, 'Clear formatting', () => _patch(_plain)),
      ToolButton(Icons.mode_comment_outlined, 'Comment', b == null ? null : () => _comments(b)),
      ToolButton(Icons.more_horiz_rounded, 'Paragraph options', _blockMenu),
      ToolButton(Icons.keyboard_hide_rounded, 'Hide keyboard', hideKeyboard),
    ]);
  }
}

/// Printed pages, exactly as they are exported to PDF.
class PagePreview extends StatelessWidget {
  const PagePreview({super.key, required this.doc, required this.images, this.bare = false});

  /// Leaves out the bar at the top.
  final bool bare;
  final DocContent doc;
  final ImageCache2 images;
  @override
  Widget build(BuildContext context) {
    final layout = DocPages(doc, images);
    final n = layout.pages.length;
    final pages = InteractiveViewer(
        maxScale: 4,
        child: ListView.separated(
          padding: const EdgeInsets.all(16),
          itemCount: n,
          separatorBuilder: (_, __) => const SizedBox(height: 16),
          itemBuilder: (_, i) => Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: AspectRatio(
                aspectRatio: doc.pageWidth / doc.pageHeight,
                child: DecoratedBox(
                  decoration: const BoxDecoration(color: Colors.white, boxShadow: [BoxShadow(color: Color(0x22000000), blurRadius: 10)]),
                  child: CustomPaint(
                    painter: CallbackPainter((canvas, size) {
                      canvas
                        ..save()
                        ..scale(size.width / doc.pageWidth);
                      layout.paint(canvas, i);
                      canvas.restore();
                    }),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    return bare ? pages : Scaffold(appBar: AppBar(title: Text('$n ${n == 1 ? 'page' : 'pages'}')), body: pages);
  }
}

class _PageSetup extends StatefulWidget {
  const _PageSetup({required this.doc, required this.onChanged});
  final DocContent doc;
  final VoidCallback onChanged;
  @override
  State<_PageSetup> createState() => _PageSetupState();
}

class _PageSetupState extends State<_PageSetup> {
  late final _header = TextEditingController(text: widget.doc.header);
  late final _footer = TextEditingController(text: widget.doc.footer);
  @override
  void dispose() {
    _header.dispose();
    _footer.dispose();
    super.dispose();
  }

  void _set(void Function() f) {
    setState(f);
    widget.onChanged();
  }

  @override
  Widget build(BuildContext context) {
    final d = widget.doc;
    return SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(20, 0, 20, 20 + MediaQuery.viewInsetsOf(context).bottom),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
          const Text('Page setup', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
          const SizedBox(height: 14),
          Wrap(spacing: 8, children: [
            for (final p in DocContent.papers.keys) ChoiceChip(label: Text(p), selected: d.paper == p, onSelected: (_) => _set(() => d.paper = p)),
          ]),
          const SizedBox(height: 10),
          Wrap(spacing: 8, children: [
            ChoiceChip(label: const Text('Portrait'), selected: !d.landscape, onSelected: (_) => _set(() => d.landscape = false)),
            ChoiceChip(label: const Text('Landscape'), selected: d.landscape, onSelected: (_) => _set(() => d.landscape = true)),
          ]),
          const SizedBox(height: 10),
          Text('Margins: ${(d.margin / 72 * 2.54).toStringAsFixed(1)} cm'),
          Slider(value: d.margin.clamp(18, 144).toDouble(), min: 18, max: 144, divisions: 14, onChanged: (v) => _set(() => d.margin = v)),
          TextField(controller: _header, decoration: const InputDecoration(labelText: 'Header'), onChanged: (v) => _set(() => d.header = v)),
          const SizedBox(height: 10),
          TextField(controller: _footer, decoration: const InputDecoration(labelText: 'Footer'), onChanged: (v) => _set(() => d.footer = v)),
          SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Page numbers'), value: d.pageNumbers, onChanged: (v) => _set(() => d.pageNumbers = v)),
        ]),
      ),
    );
  }
}
