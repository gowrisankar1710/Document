import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';

import '../core/models.dart';
import '../core/store.dart';
import '../ui/actions.dart';
import '../ui/from_sheet.dart';
import '../ui/history.dart';
import '../ui/kit.dart';
import '../ui/open_file.dart';
import '../ui/render.dart';
import 'present.dart';

class SlideEditor extends StatefulWidget {
  const SlideEditor({super.key, required this.store, required this.file, required this.content});
  final WorkspaceStore store;
  final FileMeta file;
  final DeckContent content;
  @override
  State<SlideEditor> createState() => _SlideEditorState();
}

class _SlideEditorState extends State<SlideEditor> {
  late final session = EditorSession<DeckContent>(widget.store, widget.file, widget.content, DeckContent.fromJson, (c) => c.toJson());
  late final images = ImageCache2(widget.store, widget.file.id);
  final _text = TextEditingController();
  final _textFocus = FocusNode();
  final _notes = TextEditingController();
  final _strip = ScrollController();
  int _generation = 0;
  int _tick = 0;
  int _at = 0;
  final _picked = <String>{};
  final _canvasFocus = FocusNode(debugLabel: 'slide canvas');
  final _cursor = ValueNotifier<MouseCursor>(SystemMouseCursors.basic);

  /// The slide list was used last, so commands act on slides.
  bool _onStrip = false;

  // Mouse state.
  bool _pressed = false;
  bool _dragged = false;
  Offset _downAt = Offset.zero;
  Offset? _menuAt;
  Rect? _band;
  Set<String> _bandKeep = const {};
  DateTime _lastDown = DateTime(0);
  bool _typing = false;
  bool _showNotes = false;

  // Items or slides copied last, kept while the editor is open.
  List<SlideElement> _clip = const [];
  List<Slide> _clipSlides = const [];
  String _clipText = '';
  int _pastes = 0;

  // Alignment guides shown while dragging.
  double? _guideX;
  double? _guideY;
  Offset _moved = Offset.zero;
  Rect _startBox = Rect.zero;
  Map<String, Offset> _starts = const {};

  DeckContent get deck => session.content;
  Slide get slide => deck.slides[_at];

  /// The selected element when there is exactly one.
  String? get _selected => _picked.length == 1 ? _picked.first : null;
  set _selected(String? id) {
    _picked.clear();
    if (id != null) _picked.add(id);
  }

  SlideElement? get _el => slide.elements.where((e) => e.id == _selected).firstOrNull;
  List<SlideElement> get _chosen => slide.elements.where((e) => _picked.contains(e.id)).toList();

  @override
  void initState() {
    super.initState();
    _notes.text = slide.notes;
    session.addListener(_onSession);
  }

  @override
  void dispose() {
    session.removeListener(_onSession);
    session.close();
    session.dispose();
    images.dispose();
    _text.dispose();
    _textFocus.dispose();
    _canvasFocus.dispose();
    _cursor.dispose();
    _notes.dispose();
    _strip.dispose();
    super.dispose();
  }

  void _onSession() {
    if (session.generation == _generation || !mounted) return;
    _generation = session.generation;
    if (_textFocus.hasFocus) _canvasFocus.requestFocus();
    setState(() {
      _tick++;
      _typing = false;
      _at = math.min(_at, deck.slides.length - 1);
      _picked.retainAll({for (final e in slide.elements) e.id});
      _notes.text = slide.notes;
    });
  }

  void _edit(void Function() change) {
    setState(() {
      change();
      _tick++;
    });
    session.touch();
  }

  void _go(int i) {
    _stopTyping();
    setState(() {
      _at = i.clamp(0, deck.slides.length - 1).toInt();
      _selected = null;
      _notes.text = slide.notes;
    });
  }

  // ------------------------------------------------------------- typing

  static bool _texty(SlideElement e) => e.type == ElementType.text || e.type == ElementType.shape && e.shape != ShapeKind.line;

  void _startTyping([String add = '']) {
    final e = _el;
    if (e == null || !_texty(e)) return;
    if (add.isNotEmpty) {
      e.text += add;
      session.touch();
    }
    _text.value = TextEditingValue(text: e.text, selection: TextSelection.collapsed(offset: e.text.length));
    setState(() => _typing = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _textFocus.requestFocus();
    });
  }

  void _stopTyping() {
    if (!_typing) return;
    _canvasFocus.requestFocus();
    setState(() {
      _typing = false;
      _tick++;
    });
  }

  // ------------------------------------------------------------- pointer

  /// Converts a canvas point into the element's unrotated coordinates.
  Offset _local(SlideElement e, Offset p) {
    final c = Offset(e.x + e.w / 2, e.y + e.h / 2);
    final a = -e.rotation * math.pi / 180;
    final d = p - c;
    return c + Offset(d.dx * math.cos(a) - d.dy * math.sin(a), d.dx * math.sin(a) + d.dy * math.cos(a));
  }

  SlideElement? _hit(Offset p) {
    for (final e in slide.elements.reversed) {
      if (Rect.fromLTWH(e.x, e.y, e.w, e.h).inflate(6).contains(_local(e, p))) return e;
    }
    return null;
  }

  void _tap(Offset p) {
    final e = _hit(p);
    if (_typing) _stopTyping();
    if (e != null && e.id == _selected) return _openElement();
    setState(() => _selected = e?.id);
  }

  void _openElement() {
    final e = _el;
    if (e == null) return;
    switch (e.type) {
      case ElementType.chart:
        _editChart();
      case ElementType.table:
        _editTable();
      case ElementType.image:
        _elementMenu();
      default:
        _startTyping();
    }
  }

  static Rect _boxOf(SlideElement e) => Rect.fromLTWH(e.x, e.y, e.w, e.h);
  static Rect _boxAround(Iterable<SlideElement> all) => all.map(_boxOf).reduce((a, b) => a.expandToInclude(b));

  void _dragStart(Offset p) {
    if (_typing) return;
    final e = _hit(p);
    if (e == null || !_picked.contains(e.id)) setState(() => _selected = e?.id);
    _beginMove();
  }

  void _beginMove() {
    final all = _chosen;
    if (all.isEmpty) return;
    _moved = Offset.zero;
    _startBox = _boxAround(all);
    _starts = {for (final e in all) e.id: Offset(e.x, e.y)};
  }

  void _drag(Offset d) {
    final all = _chosen;
    if (all.isEmpty || _typing || _starts.isEmpty) return;
    _moved += d;
    var by = _moved;
    // Shift keeps the move level or upright.
    if (HardwareKeyboard.instance.isShiftPressed) by = by.dx.abs() > by.dy.abs() ? Offset(by.dx, 0) : Offset(0, by.dy);
    double snap(double pos, double size, double full, void Function(double?) guide, Iterable<double> others) {
      for (final target in [0.0, full / 2, full, ...others]) {
        for (final edge in [0.0, size / 2, size]) {
          if ((pos + edge - target).abs() < 6) {
            guide(target);
            return target - edge;
          }
        }
      }
      guide(null);
      return pos;
    }

    final rest = slide.elements.where((o) => !_picked.contains(o.id));
    final box = _startBox;
    setState(() {
      final x = snap(box.left + by.dx, box.width, DeckContent.width, (v) => _guideX = v, rest.expand((o) => [o.x, o.x + o.w / 2, o.x + o.w]));
      final y = snap(box.top + by.dy, box.height, DeckContent.height, (v) => _guideY = v, rest.expand((o) => [o.y, o.y + o.h / 2, o.y + o.h]));
      for (final e in all) {
        final start = _starts[e.id];
        if (start == null) continue;
        e.x = start.dx + x - box.left;
        e.y = start.dy + y - box.top;
      }
      _tick++;
    });
  }

  void _dragEnd() {
    _starts = const {};
    if (_picked.isEmpty) return;
    setState(() => _guideX = _guideY = null);
    session.touch(now: true);
  }

  // The mouse selects when it is pressed, like other desktop editors.

  void _down(PointerDownEvent e, double k) {
    if (e.kind != PointerDeviceKind.mouse) return;
    final p = e.localPosition / k;
    final control = defaultTargetPlatform == TargetPlatform.macOS && HardwareKeyboard.instance.isControlPressed;
    if (_typing) _stopTyping();
    _canvasFocus.requestFocus();
    _onStrip = false;
    final hit = _hit(p);
    if (e.buttons & kSecondaryMouseButton != 0 || (control && e.buttons & kPrimaryMouseButton != 0)) {
      if (hit == null || !_picked.contains(hit.id)) setState(() => _selected = hit?.id);
      _menuAt = e.position;
      return;
    }
    if (e.buttons & kPrimaryMouseButton == 0) return;
    final twice = hit != null && hit.id == _selected && DateTime.now().difference(_lastDown) < kDoubleTapTimeout;
    _lastDown = twice ? DateTime(0) : DateTime.now();
    if (twice) return _openElement();
    _pressed = true;
    _dragged = false;
    _downAt = p;
    final hw = HardwareKeyboard.instance;
    final more = hw.isShiftPressed || hw.isMetaPressed || (hw.isControlPressed && !control);
    if (hit == null) {
      _bandKeep = more ? {..._picked} : const {};
      setState(() {
        if (!more) _picked.clear();
        _band = p & Size.zero;
      });
      return;
    }
    setState(() {
      if (more) {
        if (!_picked.remove(hit.id)) _picked.add(hit.id);
      } else if (!_picked.contains(hit.id)) {
        _selected = hit.id;
      }
    });
    _beginMove();
  }

  void _pointerMove(PointerMoveEvent e, double k) {
    if (!_pressed || e.kind != PointerDeviceKind.mouse) return;
    final p = e.localPosition / k;
    if (!_dragged) {
      // A small wobble while clicking is not a drag.
      if ((p - _downAt).distance * k < 4) return;
      _dragged = true;
    }
    if (_band != null) {
      final band = Rect.fromPoints(_downAt, p);
      setState(() {
        _band = band;
        _picked
          ..clear()
          ..addAll(_bandKeep)
          ..addAll([for (final x in slide.elements) if (band.overlaps(_boxOf(x))) x.id]);
      });
      return;
    }
    _drag(p - _downAt - _moved);
  }

  void _pointerUp(PointerUpEvent e, double k) {
    final at = _menuAt;
    if (at != null) {
      _menuAt = null;
      _picked.isEmpty ? _slideMenu(_at, at) : _elementMenu(at);
      return;
    }
    if (!_pressed) return;
    _pressed = false;
    final band = _band != null;
    if (band) setState(() => _band = null);
    if (_dragged) {
      if (!band) _dragEnd();
      return;
    }
    if (band) return;
    final hw = HardwareKeyboard.instance;
    if (hw.isShiftPressed || hw.isMetaPressed || hw.isControlPressed) return;
    final hit = _hit(e.localPosition / k);
    if (hit == null) return;
    setState(() => _selected = hit.id);
    // An empty placeholder is ready to type in after one click.
    if (_texty(hit) && hit.text.isEmpty && hit.placeholder.isNotEmpty) _startTyping();
  }

  void _hover(PointerHoverEvent e, double k) =>
      _cursor.value = _hit(e.localPosition / k) == null ? SystemMouseCursors.basic : SystemMouseCursors.move;

  // ------------------------------------------------------------ keyboard

  KeyEventResult _key(FocusNode node, KeyEvent e) {
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    final typing = _textFocus.hasFocus;
    if (!typing && !_canvasFocus.hasPrimaryFocus) return KeyEventResult.ignored;
    final hw = HardwareKeyboard.instance;
    final cmd = hw.isMetaPressed || (hw.isControlPressed && !hw.isAltPressed);
    final done = typing ? _typingKey(e, cmd, hw.isShiftPressed) : cmd ? _command(e, hw.isShiftPressed) : _canvasKey(e, hw.isShiftPressed);
    return done ? KeyEventResult.handled : KeyEventResult.ignored;
  }

  bool _typingKey(KeyEvent e, bool cmd, bool shift) {
    final k = e.logicalKey;
    if (_text.value.isComposingRangeValid && !_text.value.composing.isCollapsed) return false;
    if (k == LogicalKeyboardKey.escape) {
      _stopTyping();
      return true;
    }
    if (k == LogicalKeyboardKey.tab) {
      final sel = _text.selection;
      if (!sel.isValid) return true;
      _text.value = TextEditingValue(text: _text.text.replaceRange(sel.start, sel.end, '    '), selection: TextSelection.collapsed(offset: sel.start + 4));
      _el?.text = _text.text;
      session.touch();
      return true;
    }
    return cmd && _styleKey(k, shift);
  }

  /// Text style shortcuts, which work while typing too.
  bool _styleKey(LogicalKeyboardKey k, bool shift) {
    final all = _chosen.where(_texty).toList();
    if (all.isEmpty) return false;
    void align(String v) => _edit(() {
          for (final e in all) {
            e.align = v;
          }
        });
    switch (k) {
      case LogicalKeyboardKey.keyB:
        final on = !all.every((e) => e.bold);
        _edit(() {
          for (final e in all) {
            e.bold = on;
          }
        });
      case LogicalKeyboardKey.keyI:
        final on = !all.every((e) => e.italic);
        _edit(() {
          for (final e in all) {
            e.italic = on;
          }
        });
      case LogicalKeyboardKey.keyU:
        final on = !all.every((e) => e.underline);
        _edit(() {
          for (final e in all) {
            e.underline = on;
          }
        });
      case LogicalKeyboardKey.keyL when shift:
        align('left');
      case LogicalKeyboardKey.keyE when shift:
        align('center');
      case LogicalKeyboardKey.keyR when shift:
        align('right');
      case LogicalKeyboardKey.period || LogicalKeyboardKey.greater when shift:
        _edit(() {
          for (final e in all) {
            e.size = math.min(200, e.size + 2);
          }
        });
      case LogicalKeyboardKey.comma || LogicalKeyboardKey.less when shift:
        _edit(() {
          for (final e in all) {
            e.size = math.max(6, e.size - 2);
          }
        });
      default:
        return false;
    }
    return true;
  }

  bool _command(KeyEvent e, bool shift) {
    final k = e.logicalKey;
    if (_styleKey(k, shift)) return true;
    switch (k) {
      case LogicalKeyboardKey.keyC:
        _copy();
      case LogicalKeyboardKey.keyX:
        _copy(cut: true);
      case LogicalKeyboardKey.keyV:
        _paste();
      case LogicalKeyboardKey.keyD:
        _duplicate();
      case LogicalKeyboardKey.keyA:
        setState(() {
          _onStrip = false;
          _picked.addAll([for (final x in slide.elements) x.id]);
        });
      case LogicalKeyboardKey.keyZ:
        shift ? session.redo() : session.undo();
      case LogicalKeyboardKey.keyY:
        session.redo();
      case LogicalKeyboardKey.keyM:
        _addSlide();
      case LogicalKeyboardKey.keyS:
        session.commit();
      case LogicalKeyboardKey.keyF || LogicalKeyboardKey.keyH:
        _findReplace();
      case LogicalKeyboardKey.enter:
        _present(from: _at);
      case LogicalKeyboardKey.bracketRight:
        _reorder(shift ? 'front' : 'forward');
      case LogicalKeyboardKey.bracketLeft:
        _reorder(shift ? 'back' : 'backward');
      case LogicalKeyboardKey.arrowUp || LogicalKeyboardKey.arrowDown when _onStrip || _picked.isEmpty:
        _moveSlide(_at, k == LogicalKeyboardKey.arrowUp ? _at - 1 : _at + 1);
      default:
        return false;
    }
    return true;
  }

  bool _canvasKey(KeyEvent e, bool shift) {
    final k = e.logicalKey;
    // The text field is about to take the focus, so only text counts.
    if (_typing && typedCharacter(e) == null) return true;
    final slides = _onStrip || _picked.isEmpty;
    final arrow = switch (k) {
      LogicalKeyboardKey.arrowUp => const Offset(0, -1),
      LogicalKeyboardKey.arrowDown => const Offset(0, 1),
      LogicalKeyboardKey.arrowLeft => const Offset(-1, 0),
      LogicalKeyboardKey.arrowRight => const Offset(1, 0),
      _ => null,
    };
    if (arrow != null) {
      if (slides) {
        _go(_at + (arrow.dx + arrow.dy).toInt());
      } else {
        final by = arrow * (shift ? 1 : 5);
        _edit(() {
          for (final x in _chosen) {
            x.x += by.dx;
            x.y += by.dy;
          }
        });
      }
      return true;
    }
    switch (k) {
      case LogicalKeyboardKey.pageUp:
        _go(_at - 1);
      case LogicalKeyboardKey.pageDown:
        _go(_at + 1);
      case LogicalKeyboardKey.home:
        _go(0);
      case LogicalKeyboardKey.end:
        _go(deck.slides.length - 1);
      case LogicalKeyboardKey.escape:
        setState(_picked.clear);
      case LogicalKeyboardKey.delete || LogicalKeyboardKey.backspace:
        slides ? (_onStrip ? _deleteSlide(_at) : null) : _delete();
      case LogicalKeyboardKey.tab:
        final all = slide.elements;
        if (all.isEmpty) return true;
        final now = all.indexWhere((x) => _picked.contains(x.id));
        final next = now < 0 ? (shift ? all.length - 1 : 0) : (now + (shift ? -1 : 1)) % all.length;
        setState(() {
          _onStrip = false;
          _selected = all[next].id;
        });
      case LogicalKeyboardKey.enter || LogicalKeyboardKey.numpadEnter || LogicalKeyboardKey.f2:
        if (_onStrip) {
          _addSlide();
        } else {
          _openElement();
        }
      case LogicalKeyboardKey.f5:
        _present(from: shift ? _at : 0);
      case LogicalKeyboardKey.contextMenu:
        _picked.isEmpty ? _slideMenu(_at) : _elementMenu();
      case LogicalKeyboardKey.f10 when shift:
        _picked.isEmpty ? _slideMenu(_at) : _elementMenu();
      default:
        final c = typedCharacter(e);
        final x = _el;
        if (c == null || x == null || !_texty(x) || _onStrip) return false;
        // Keys pressed before the text field has the focus are kept as well.
        _startTyping(c);
    }
    return true;
  }

  // ----------------------------------------------------------- clipboard

  Future<void> _copy({bool cut = false}) async {
    if (_onStrip) {
      _clipSlides = [slide.duplicate()];
      _clip = const [];
      _clipText = slide.elements.map((e) => e.text).where((t) => t.isNotEmpty).join('\n');
    } else {
      final all = _chosen;
      if (all.isEmpty) return;
      _clip = [for (final e in all) SlideElement.fromJson(e.toJson())];
      _clipSlides = const [];
      _clipText = all.map((e) => e.text).where((t) => t.isNotEmpty).join('\n');
    }
    // The clipboard has to change even when there is no text to put on it.
    if (_clipText.isEmpty) _clipText = ' ';
    _pastes = 0;
    final slides = _onStrip;
    if (cut) slides ? _deleteSlide(_at) : _delete();
    await Clipboard.setData(ClipboardData(text: _clipText));
  }

  Future<void> _paste() async {
    final text = ((await Clipboard.getData(Clipboard.kTextPlain))?.text ?? '').replaceAll('\r\n', '\n');
    if (!mounted) return;
    if (text == _clipText || text.isEmpty) {
      if (_clipSlides.isNotEmpty) {
        _edit(() => deck.slides.insertAll(_at + 1, [for (final s in _clipSlides) s.duplicate()]));
        return _go(_at + 1);
      }
      if (_clip.isEmpty) return context.toast('Copy an item on a slide first');
      _pastes++;
      return _addAll([for (final e in _clip) SlideElement.fromJson({...e.toJson(), 'id': newId(), 'x': e.x + 20 * _pastes, 'y': e.y + 20 * _pastes})]);
    }
    if (text.trim().isEmpty) return;
    // Text from elsewhere becomes a text box.
    final lines = '\n'.allMatches(text).length + 1;
    _add(SlideElement(type: ElementType.text, x: 180, y: 160, w: 600, h: math.min(360, lines * 30.0 + 12), size: 24, color: deck.theme.body, text: text));
  }

  void _addAll(List<SlideElement> all) => _edit(() {
        slide.elements.addAll(all);
        _onStrip = false;
        _picked
          ..clear()
          ..addAll([for (final e in all) e.id]);
      });

  void _duplicate() {
    if (_onStrip || _picked.isEmpty) {
      _edit(() => deck.slides.insert(_at + 1, slide.duplicate()));
      return _go(_at + 1);
    }
    _addAll([for (final e in _chosen) e.duplicate()]);
  }

  /// Moves a corner or side while the opposite one stays where it is.
  void _resize(SlideElement e, int sx, int sy, Offset delta) {
    final a = e.rotation * math.pi / 180;
    final dx = delta.dx * math.cos(-a) - delta.dy * math.sin(-a);
    final dy = delta.dx * math.sin(-a) + delta.dy * math.cos(-a);
    var w = math.max(20.0, e.w + dx * sx);
    var h = math.max(12.0, e.h + dy * sy);
    final corner = sx != 0 && sy != 0;
    if (corner && (e.type == ElementType.image || HardwareKeyboard.instance.isShiftPressed)) h = w * e.h / e.w;
    final c = Offset(e.x + e.w / 2, e.y + e.h / 2);
    final shift = Offset((w - e.w) / 2 * sx, (h - e.h) / 2 * sy);
    final c2 = c + Offset(shift.dx * math.cos(a) - shift.dy * math.sin(a), shift.dx * math.sin(a) + shift.dy * math.cos(a));
    setState(() {
      e
        ..w = w
        ..h = h
        ..x = c2.dx - w / 2
        ..y = c2.dy - h / 2;
      _tick++;
    });
  }

  void _rotate(SlideElement e, Offset p) {
    final c = Offset(e.x + e.w / 2, e.y + e.h / 2);
    var deg = math.atan2(p.dy - c.dy, p.dx - c.dx) * 180 / math.pi + 90;
    deg = (deg + 360) % 360;
    final near = (deg / 45).round() * 45.0;
    if (HardwareKeyboard.instance.isShiftPressed) {
      deg = (deg / 15).round() * 15.0 % 360;
    } else if ((deg - near).abs() < 4) {
      deg = near % 360;
    }
    setState(() {
      e.rotation = deg.roundToDouble();
      _tick++;
    });
  }

  // ------------------------------------------------------------ inserting

  void _add(SlideElement e) {
    _edit(() {
      slide.elements.add(e);
      _selected = e.id;
    });
  }

  Future<void> _insert() async {
    final v = await pickFrom<String>(context, 'Insert', const [
      MenuEntry('text', 'Text box', Icons.text_fields_rounded),
      MenuEntry('image', 'Picture', Icons.image_outlined),
      MenuEntry('shape', 'Shape', Icons.category_outlined),
      MenuEntry('chart', 'Chart', Icons.insert_chart_outlined_rounded),
      MenuEntry('table', 'Table', Icons.table_chart_outlined),
      MenuEntry('sheet', 'From spreadsheet', Icons.bar_chart_rounded),
      MenuEntry('paste', 'Paste copied item', Icons.content_paste_rounded),
    ]);
    if (v == null || !mounted) return;
    final t = deck.theme;
    switch (v) {
      case 'text':
        _add(SlideElement(type: ElementType.text, x: 280, y: 220, w: 400, h: 80, size: 24, color: t.body, placeholder: 'Type here'));
        _startTyping();
      case 'image':
        final img = await pickImage(context, widget.store, widget.file);
        if (img == null || !mounted) return;
        var w = 480.0;
        var h = w / img.aspect;
        if (h > 400) {
          h = 400;
          w = h * img.aspect;
        }
        _add(SlideElement(type: ElementType.image, x: (960 - w) / 2, y: (540 - h) / 2, w: w, h: h, asset: img.name));
      case 'shape':
        final s = await pickFrom<ShapeKind>(context, 'Shape', [for (final k in ShapeKind.values) MenuEntry(k, k.label, _shapeIcon(k))]);
        if (s == null) return;
        final line = s == ShapeKind.line;
        _add(SlideElement(
            type: ElementType.shape, shape: s, x: 380, y: line ? 264 : 190, w: line ? 260 : 200, h: line ? 12 : 160,
            fill: line ? null : t.accent, stroke: line ? t.accent : null, strokeWidth: line ? 3 : 0,
            color: 0xFFFFFFFF, align: 'center', vAlign: 'middle', size: 20));
      case 'chart':
        _add(SlideElement(
            type: ElementType.chart, x: 200, y: 120, w: 560, h: 340,
            chart: ChartData.fromGrid(ChartType.column, '', [
              ['', 'Series 1', 'Series 2'],
              ['Q1', '40', '24'],
              ['Q2', '55', '31'],
              ['Q3', '62', '45'],
              ['Q4', '78', '52'],
            ])));
        await _editChart();
      case 'table':
        _add(SlideElement(
            type: ElementType.table, x: 130, y: 160, w: 700, h: 220, size: 18, color: t.body, fill: t.accent,
            rows: [for (var r = 0; r < 4; r++) List.filled(3, '', growable: true)]));
        await _editTable();
      case 'sheet':
        await _insertFromSheet();
      case 'paste':
        await _paste();
    }
  }

  /// Puts the slides of a file from the device after this one.
  Future<void> _import() async {
    final r = await importInto(context, widget.store, widget.file);
    if (r == null || !mounted) return;
    final from = DeckContent.fromJson(r.content);
    final slides = [for (final s in from.slides) s.duplicate()];
    for (final s in slides) {
      if (from.themeId != deck.themeId) {
        // Keeps the look it had in its own file.
        s
          ..background ??= from.theme.background
          ..background2 ??= from.theme.background2;
      }
      for (final e in s.elements) {
        e.asset = r.rename[e.asset] ?? e.asset;
      }
    }
    session.commit();
    _edit(() => deck.slides.insertAll(_at + 1, slides));
    session.touch(now: true);
    _go(_at + 1);
    context.toast('${slides.length} ${slides.length == 1 ? 'slide' : 'slides'} imported. Undo takes them out again.');
  }

  // ----------------------------------------------------- from a spreadsheet

  Future<void> _insertFromSheet() async {
    final link = await pickSheetLink(context, widget.store, slideTableLimit);
    if (link == null || !mounted) return;
    try {
      final e = await _elementFor(link, SheetReader(widget.store));
      if (mounted) _add(e);
    } on FormatException catch (e) {
      if (mounted) context.toast(e.message);
    }
  }

  /// Builds the table or chart that [link] points to, placed under the title.
  Future<SlideElement> _elementFor(SheetLink link, SheetReader reader) async {
    final part = await reader.read(link, slideTableLimit);
    double top(double h) => math.max(110, (DeckContent.height - h) / 2);
    if (part.chart != null) {
      var w = 640.0;
      var h = w / part.aspect.clamp(0.5, 4);
      if (h > 390) {
        w *= 390 / h;
        h = 390;
      }
      return SlideElement(type: ElementType.chart, x: (DeckContent.width - w) / 2, y: top(h), w: w, h: h, chart: part.chart, link: link);
    }
    final rows = [for (final r in part.cells!) [for (final c in r) c.text.replaceAll('\n', ' ')]];
    final each = math.min(40.0, 390 / rows.length);
    final w = math.min(848.0, rows.first.length * 180.0), h = each * rows.length;
    return SlideElement(
        type: ElementType.table, x: (DeckContent.width - w) / 2, y: top(h), w: w, h: h, link: link, rows: rows,
        size: math.min(18, each * 0.6).floorToDouble(), color: deck.theme.body, fill: deck.theme.accent);
  }

  static String _dataOf(SlideElement e) => jsonEncode([e.rows, e.chart?.labels, e.chart?.toJson()['series']]);

  /// Brings linked items up to date. [to] gives them another source.
  Future<void> _refreshLinked(List<SlideElement> all, {SheetLink? to}) async {
    final reader = SheetReader(widget.store);
    final fresh = <String, SlideElement>{};
    String? problem;
    for (final e in all) {
      final link = to ?? e.link;
      if (link == null) continue;
      try {
        final n = await _elementFor(link, reader);
        if (to != null || _dataOf(n) != _dataOf(e)) fresh[e.id] = n;
      } on FormatException catch (x) {
        problem = x.message;
      }
    }
    if (!mounted) return;
    if (fresh.isNotEmpty) {
      // One undo step of its own.
      session.commit();
      setState(() {
        for (final s in deck.slides) {
          for (final (i, e) in s.elements.indexed) {
            final n = fresh[e.id];
            if (n != null) s.elements[i] = _updated(e, n, relinked: to != null);
          }
        }
        _tick++;
      });
      session.touch(now: true);
    }
    if (problem != null) {
      final one = all.length == 1 ? all.first : null;
      return context.toast(problem, action: one == null ? null : 'Choose again', onAction: one == null ? null : () => _relink(one));
    }
    context.toast(fresh.isEmpty ? 'Already up to date' : 'Updated from the spreadsheet');
  }

  /// The item [e] with the data of [n], keeping its place and look.
  static SlideElement _updated(SlideElement e, SlideElement n, {required bool relinked}) {
    if (e.type != n.type) return SlideElement.fromJson({...n.toJson(), 'id': e.id, 'x': e.x, 'y': e.y});
    final next = SlideElement.fromJson(e.toJson())..link = n.link;
    if (n.chart != null) {
      final was = e.chart;
      next.chart = n.chart;
      if (!relinked && was != null) {
        next.chart!
          ..type = was.type
          ..title = was.title;
      }
    } else {
      final before = e.rows?.length ?? 0, now = n.rows!.length;
      next.rows = n.rows;
      // Rows keep their height as long as they fit on the slide.
      if (before > 0 && now != before) next.h = math.min(e.h * now / before, math.max(e.h, DeckContent.height - e.y));
    }
    return next;
  }

  Future<void> _relink(SlideElement e) async {
    if (!mounted) return;
    final link = await pickSheetLink(context, widget.store, slideTableLimit, now: e.link);
    if (link != null && mounted) await _refreshLinked([e], to: link);
  }

  Future<void> _openSource(SlideElement e) async {
    final file = widget.store.byId(e.link?.file);
    if (file == null) return context.toast('The spreadsheet this came from was deleted.');
    await openFile(context, file);
  }

  static IconData _shapeIcon(ShapeKind k) => switch (k) {
        ShapeKind.rectangle => Icons.rectangle_outlined,
        ShapeKind.rounded => Icons.crop_16_9_rounded,
        ShapeKind.ellipse => Icons.circle_outlined,
        ShapeKind.triangle => Icons.change_history_rounded,
        ShapeKind.diamond => Icons.diamond_outlined,
        ShapeKind.arrow => Icons.arrow_forward_rounded,
        ShapeKind.star => Icons.star_border_rounded,
        ShapeKind.line => Icons.horizontal_rule_rounded,
      };

  Future<void> _editChart() async {
    final e = _el;
    if (e?.chart == null) return;
    final next = await Navigator.push(context, MaterialPageRoute<ChartData>(fullscreenDialog: true, builder: (_) => ChartDataPage(data: e!.chart!)));
    if (next != null && mounted) _edit(() => e!.chart = next);
  }

  Future<void> _editTable() async {
    final e = _el;
    if (e?.rows == null) return;
    final next = await Navigator.push(
        context, MaterialPageRoute<List<List<String>>>(fullscreenDialog: true, builder: (_) => GridEditPage(title: 'Edit table', rows: e!.rows!)));
    if (next != null && mounted) _edit(() => e!.rows = next);
  }

  // ----------------------------------------------------------- element menu

  Future<void> _elementMenu([Offset? at]) async {
    final all = _chosen;
    if (all.isEmpty) return;
    final e = _el;
    final v = await chooseFrom<String>(context, all.length == 1 ? 'Arrange' : '${all.length} items', [
      if (e != null && e.type != ElementType.image && (e.type != ElementType.shape || _texty(e)))
        MenuEntry('edit', _texty(e) ? 'Edit text' : 'Edit data', Icons.edit_outlined),
      if (e?.link != null) ...const [
        MenuEntry('refresh', 'Update from spreadsheet', Icons.sync_rounded),
        MenuEntry('source', 'Open spreadsheet', Icons.open_in_new_rounded),
        MenuEntry('relink', 'Change cells or chart', Icons.grid_on_rounded),
        MenuEntry('unlink', 'Disconnect from spreadsheet', Icons.link_off_rounded),
        null,
      ],
      MenuEntry('cut', 'Cut', Icons.content_cut_rounded, hint: shortcut('X')),
      MenuEntry('copy', 'Copy', Icons.copy_rounded, hint: shortcut('C')),
      MenuEntry('paste', 'Paste', Icons.content_paste_rounded, hint: shortcut('V')),
      MenuEntry('dup', 'Duplicate', Icons.copy_all_rounded, hint: shortcut('D')),
      null,
      MenuEntry('front', 'Bring to front', Icons.flip_to_front_rounded, hint: shortcut(']', shift: true)),
      MenuEntry('forward', 'Bring forward', Icons.arrow_upward_rounded, hint: shortcut(']')),
      MenuEntry('backward', 'Send backward', Icons.arrow_downward_rounded, hint: shortcut('[')),
      MenuEntry('back', 'Send to back', Icons.flip_to_back_rounded, hint: shortcut('[', shift: true)),
      null,
      MenuEntry('align', e == null ? 'Align and distribute' : 'Align on slide', Icons.align_horizontal_center_rounded),
      if (e != null) const MenuEntry('fill', 'Fill the slide', Icons.fullscreen_rounded),
      const MenuEntry('opacity', 'Transparency', Icons.opacity_rounded),
      if (e != null && e.rotation != 0) const MenuEntry('straight', 'Reset rotation', Icons.screen_rotation_alt_rounded),
      null,
      const MenuEntry('delete', 'Delete', Icons.delete_outline_rounded, danger: true, hint: 'Del'),
    ], at);
    if (v == null || !mounted) return;
    switch (v) {
      case 'edit':
        _openElement();
      case 'refresh':
        await _refreshLinked([e!]);
      case 'source':
        await _openSource(e!);
      case 'relink':
        await _relink(e!);
      case 'unlink':
        _edit(() => e!.link = null);
      case 'cut':
        await _copy(cut: true);
      case 'copy':
        await _copy();
      case 'paste':
        await _paste();
      case 'dup':
        _duplicate();
      case 'front' || 'forward' || 'backward' || 'back':
        _reorder(v);
      case 'align':
        await _alignMenu(at);
      case 'fill':
        if (e == null) return;
        _edit(() {
          final k = e.type == ElementType.image ? math.max(DeckContent.width / e.w, DeckContent.height / e.h) : 0.0;
          e.w = k == 0 ? DeckContent.width : e.w * k;
          e.h = k == 0 ? DeckContent.height : e.h * k;
          e.x = (DeckContent.width - e.w) / 2;
          e.y = (DeckContent.height - e.h) / 2;
          e.rotation = 0;
        });
      case 'opacity':
        final o = await pickFrom<double>(context, 'Transparency', [
          for (final o in const [1.0, 0.8, 0.6, 0.4, 0.2]) MenuEntry(o, '${((1 - o) * 100).round()}%', null, selected: all.every((x) => x.opacity == o)),
        ]);
        if (o != null) {
          _edit(() {
            for (final x in all) {
              x.opacity = o;
            }
          });
        }
      case 'straight':
        _edit(() => e?.rotation = 0);
      case 'delete':
        _delete();
    }
  }

  void _reorder(String how) {
    final all = _chosen;
    if (all.isEmpty) return;
    final list = slide.elements;
    _edit(() {
      switch (how) {
        case 'front':
          list
            ..removeWhere(all.contains)
            ..addAll(all);
        case 'back':
          list
            ..removeWhere(all.contains)
            ..insertAll(0, all);
        case 'forward':
          for (final e in all.reversed) {
            final i = list.indexOf(e);
            if (i + 1 >= list.length || all.contains(list[i + 1])) continue;
            list
              ..removeAt(i)
              ..insert(i + 1, e);
          }
        case 'backward':
          for (final e in all) {
            final i = list.indexOf(e);
            if (i == 0 || all.contains(list[i - 1])) continue;
            list
              ..removeAt(i)
              ..insert(i - 1, e);
          }
      }
    });
  }

  /// One item lines up with the slide, several with each other.
  Future<void> _alignMenu([Offset? at]) async {
    final v = await chooseFrom<String>(context, 'Align', [
      const MenuEntry('left', 'Left', Icons.align_horizontal_left_rounded),
      const MenuEntry('centre', 'Centre across', Icons.align_horizontal_center_rounded),
      const MenuEntry('right', 'Right', Icons.align_horizontal_right_rounded),
      const MenuEntry('top', 'Top', Icons.align_vertical_top_rounded),
      const MenuEntry('middle', 'Centre down', Icons.align_vertical_center_rounded),
      const MenuEntry('bottom', 'Bottom', Icons.align_vertical_bottom_rounded),
      if (_picked.length > 2) ...const [
        null,
        MenuEntry('across', 'Distribute across', Icons.horizontal_distribute_rounded),
        MenuEntry('down', 'Distribute down', Icons.vertical_distribute_rounded),
      ],
    ], at);
    if (v != null && mounted) _align(v);
  }

  void _align(String how) {
    final all = _chosen;
    if (all.isEmpty) return;
    final box = all.length == 1 ? const Rect.fromLTWH(0, 0, DeckContent.width, DeckContent.height) : _boxAround(all);
    _edit(() {
      if (how == 'across' || how == 'down') {
        final across = how == 'across';
        double at(SlideElement e) => across ? e.x : e.y;
        double size(SlideElement e) => across ? e.w : e.h;
        all.sort((a, b) => (at(a) + size(a) / 2).compareTo(at(b) + size(b) / 2));
        final room = (across ? box.width : box.height) - all.fold(0.0, (s, e) => s + size(e));
        final gap = room / (all.length - 1);
        var pos = across ? box.left : box.top;
        for (final e in all) {
          across ? e.x = pos : e.y = pos;
          pos += size(e) + gap;
        }
        return;
      }
      for (final e in all) {
        switch (how) {
          case 'left':
            e.x = box.left;
          case 'centre':
            e.x = box.center.dx - e.w / 2;
          case 'right':
            e.x = box.right - e.w;
          case 'top':
            e.y = box.top;
          case 'middle':
            e.y = box.center.dy - e.h / 2;
          case 'bottom':
            e.y = box.bottom - e.h;
        }
      }
    });
  }

  void _delete() {
    _typing = false;
    _edit(() {
      slide.elements.removeWhere((e) => _picked.contains(e.id));
      _picked.clear();
    });
    _canvasFocus.requestFocus();
  }

  // --------------------------------------------------------------- slides

  Future<void> _addSlide() async {
    final l = await pickFrom<SlideLayout>(context, 'New slide', [for (final l in SlideLayout.values) MenuEntry(l, l.label, Icons.crop_16_9_rounded)]);
    if (l == null) return;
    _edit(() => deck.slides.insert(_at + 1, l.build(deck.theme)));
    _go(_at + 1);
  }

  void _moveSlide(int from, int to) {
    if (from == to || to < 0 || to >= deck.slides.length) return;
    final s = deck.slides[from];
    _edit(() {
      deck.slides
        ..removeAt(from)
        ..insert(to, s);
    });
    _go(to);
  }

  void _deleteSlide(int i) {
    if (deck.slides.length < 2) return context.toast('A presentation needs at least one slide');
    _edit(() {
      deck.slides.removeAt(i);
      _at = math.min(i, deck.slides.length - 1);
    });
    _go(_at);
  }

  Future<void> _slideMenu(int i, [Offset? at]) async {
    _go(i);
    final s = slide;
    final v = await chooseFrom<String>(context, 'Slide ${i + 1}', [
      const MenuEntry('new', 'New slide', Icons.add_rounded),
      if (_clip.isNotEmpty || _clipSlides.isNotEmpty) MenuEntry('paste', 'Paste', Icons.content_paste_rounded, hint: shortcut('V')),
      const MenuEntry('copySlide', 'Copy slide', Icons.copy_rounded),
      const MenuEntry('copy', 'Duplicate', Icons.copy_all_rounded),
      if (i > 0) const MenuEntry('left', 'Move earlier', Icons.arrow_back_rounded),
      if (i < deck.slides.length - 1) const MenuEntry('right', 'Move later', Icons.arrow_forward_rounded),
      const MenuEntry('bg', 'Background', Icons.format_color_fill_rounded),
      const MenuEntry('trans', 'Transition', Icons.animation_rounded),
      MenuEntry('hide', s.hidden ? 'Show when presenting' : 'Skip when presenting', s.hidden ? Icons.visibility_outlined : Icons.visibility_off_outlined),
      if (deck.slides.length > 1) const MenuEntry('delete', 'Delete slide', Icons.delete_outline_rounded, danger: true),
    ], at);
    if (v == null || !mounted) return;
    switch (v) {
      case 'new':
        await _addSlide();
      case 'paste':
        await _paste();
      case 'copySlide':
        _onStrip = true;
        await _copy();
      case 'copy':
        _edit(() => deck.slides.insert(i + 1, s.duplicate()));
        _go(i + 1);
      case 'left':
        _moveSlide(i, i - 1);
      case 'right':
        _moveSlide(i, i + 1);
      case 'bg':
        final (ok, c) = await pickColor(context, 'Background', current: s.background);
        if (ok) {
          _edit(() {
            s.background = c;
            s.background2 = c;
          });
        }
      case 'trans':
        await _transition(s);
      case 'hide':
        _edit(() => s.hidden = !s.hidden);
      case 'delete':
        _deleteSlide(i);
    }
  }

  Future<void> _transition(Slide s) async {
    final v = await pickFrom<String>(context, 'Transition', [
      for (final (id, label) in const [('none', 'None'), ('fade', 'Fade'), ('slide', 'Push'), ('zoom', 'Zoom')]) MenuEntry(id, label, null, selected: s.transition == id),
    ]);
    if (v == null || !mounted) return;
    final all = await pickFrom<bool>(context, 'Apply to', const [
      MenuEntry(false, 'This slide', Icons.crop_16_9_rounded),
      MenuEntry(true, 'Every slide', Icons.burst_mode_outlined),
    ]);
    if (all == null) return;
    _edit(() {
      for (final x in all ? deck.slides : [s]) {
        x.transition = v;
      }
    });
  }

  Future<void> _themes() async {
    final v = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      constraints: const BoxConstraints(maxWidth: 640),
      builder: (c) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Theme', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
            const SizedBox(height: 14),
            Wrap(spacing: 14, runSpacing: 14, children: [
              for (final t in DeckTheme.all)
                InkWell(
                  onTap: () => Navigator.pop(c, t.id),
                  child: Column(children: [
                    Container(
                      width: 150,
                      height: 84,
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                          gradient: LinearGradient(colors: [Color(t.background), Color(t.background2)]),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: t.id == deck.themeId ? Brand.blue : c.colors.outlineVariant, width: t.id == deck.themeId ? 3 : 1)),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text('Title', style: TextStyle(color: Color(t.title), fontWeight: FontWeight.w700, fontSize: 16)),
                        Text('Body text', style: TextStyle(color: Color(t.body), fontSize: 11)),
                        const Spacer(),
                        Row(children: [for (final x in [t.accent, t.accent2]) Container(width: 28, height: 8, margin: const EdgeInsets.only(right: 6), color: Color(x))]),
                      ]),
                    ),
                    const SizedBox(height: 6),
                    Text(t.label),
                  ]),
                ),
            ]),
          ]),
        ),
      ),
    );
    if (v != null) _edit(() => deck.applyTheme(v));
  }

  Future<void> _present({int from = 0}) async {
    _stopTyping();
    await images.loadAll(deck.slides.expand((s) => s.elements.map((e) => e.asset)));
    if (!mounted) return;
    if (deck.slides.every((s) => s.hidden)) return context.toast('Every slide is set to be skipped');
    await Navigator.push(context, MaterialPageRoute<void>(fullscreenDialog: true, builder: (_) => PresentPage(deck: deck, images: images, start: from)));
  }

  Future<void> _more() async {
    final linked = [for (final s in deck.slides) for (final e in s.elements) if (e.link != null) e];
    final v = await pickFrom<String>(context, widget.file.name, [
      const MenuEntry('share', 'Share or export', Icons.ios_share_rounded),
      const MenuEntry('import', 'Import slides from PowerPoint', Icons.file_download_outlined),
      if (linked.isNotEmpty) const MenuEntry('refresh', 'Update everything from spreadsheets', Icons.sync_rounded),
      const MenuEntry('history', 'Version history', Icons.history_rounded),
      const MenuEntry('version', 'Save a named version', Icons.bookmark_add_outlined),
      const MenuEntry('here', 'Present from this slide', Icons.play_circle_outline_rounded),
      const MenuEntry('theme', 'Theme', Icons.palette_outlined),
      const MenuEntry('trans', 'Transition', Icons.animation_rounded),
      MenuEntry('notes', _showNotes ? 'Hide speaker notes' : 'Speaker notes', Icons.speaker_notes_outlined),
      const MenuEntry('find', 'Find and replace', Icons.search_rounded),
    ]);
    if (v == null || !mounted) return;
    switch (v) {
      case 'share':
        _stopTyping();
        await shareFlow(context, widget.file, beforeExport: session.commit);
      case 'import':
        _stopTyping();
        await _import();
      case 'refresh':
        await _refreshLinked(linked);
      case 'history':
        _stopTyping();
        await openHistory(context, widget.store, widget.file, session: session);
      case 'version':
        _stopTyping();
        await nameVersion(context, session);
      case 'here':
        await _present(from: _at);
      case 'theme':
        await _themes();
      case 'trans':
        await _transition(slide);
      case 'notes':
        setState(() => _showNotes = !_showNotes);
      case 'find':
        await _findReplace();
    }
  }

  Future<void> _findReplace() async {
    final q = await askText(context, 'Find', action: 'Next');
    if (q == null || q.isEmpty || !mounted) return;
    final re = RegExp(RegExp.escape(q), caseSensitive: false);
    final hits = [for (final (i, s) in deck.slides.indexed) if (s.elements.any((e) => re.hasMatch(e.text))) i];
    if (hits.isEmpty) return context.toast('No matches');
    _go(hits.firstWhere((i) => i >= _at, orElse: () => hits.first));
    final w = await askText(context, 'Found on ${hits.length} ${hits.length == 1 ? 'slide' : 'slides'}. Replace with', action: 'Replace all');
    if (w == null) return;
    _edit(() {
      for (final s in deck.slides) {
        for (final e in s.elements) {
          e.text = e.text.replaceAll(re, w);
        }
      }
    });
  }

  // ----------------------------------------------------------------- view

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width > 860;
    final canvas = Expanded(
      child: Stack(fit: StackFit.expand, children: [
        // The space around the slide clears the selection.
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () {
            _stopTyping();
            _canvasFocus.requestFocus();
            setState(() {
              _onStrip = false;
              _picked.clear();
            });
          },
        ),
        Padding(padding: const EdgeInsets.all(16), child: Center(child: AspectRatio(aspectRatio: 16 / 9, child: _canvas()))),
      ]),
    );
    return Focus(
      focusNode: _canvasFocus,
      autofocus: true,
      onKeyEvent: _key,
      child: Scaffold(
      appBar: EditorBar(session: session, actions: [
        IconButton(tooltip: 'Present', icon: const Icon(Icons.play_arrow_rounded), color: Brand.orange, onPressed: _present),
        IconButton(tooltip: 'More', icon: const Icon(Icons.more_vert_rounded), onPressed: _more),
      ]),
      body: Column(children: [
        Expanded(
          child: wide
              ? Row(children: [SizedBox(width: 200, child: _thumbnails(Axis.vertical)), canvas])
              : Column(children: [canvas, SizedBox(height: 92, child: _thumbnails(Axis.horizontal))]),
        ),
        if (_showNotes)
          Material(
            color: context.colors.surface,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: TextField(
                controller: _notes,
                minLines: 2,
                maxLines: 4,
                decoration: const InputDecoration(hintText: 'Speaker notes'),
                onChanged: (v) {
                  slide.notes = v;
                  session.touch();
                },
              ),
            ),
          ),
        SafeArea(top: false, child: _toolbar()),
      ]),
    ),
    );
  }

  Widget _canvas() => LayoutBuilder(builder: (context, box) {
        final k = box.maxWidth / DeckContent.width;
        final e = _el;
        return Stack(clipBehavior: Clip.none, children: [
          Positioned.fill(
            child: ValueListenableBuilder(
              valueListenable: _cursor,
              builder: (context, cursor, child) => MouseRegion(cursor: cursor, onHover: (e) => _hover(e, k), child: child),
              child: Listener(
              onPointerDown: (e) => _down(e, k),
              onPointerMove: (e) => _pointerMove(e, k),
              onPointerUp: (e) => _pointerUp(e, k),
              onPointerCancel: (_) {
                _pressed = false;
                setState(() {
                  _band = null;
                  _guideX = _guideY = null;
                });
              },
              child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              supportedDevices: const {PointerDeviceKind.touch, PointerDeviceKind.stylus, PointerDeviceKind.invertedStylus, PointerDeviceKind.unknown},
              onTapUp: (d) {
                _canvasFocus.requestFocus();
                _onStrip = false;
                _tap(d.localPosition / k);
              },
              onLongPressStart: (d) {
                setState(() => _selected = _hit(d.localPosition / k)?.id);
                _selected == null ? _slideMenu(_at) : _elementMenu();
              },
              onPanStart: (d) => _dragStart(d.localPosition / k),
              onPanUpdate: (d) => _drag(d.delta / k),
              onPanEnd: (_) => _dragEnd(),
              child: DecoratedBox(
                decoration: const BoxDecoration(boxShadow: [BoxShadow(color: Color(0x26000000), blurRadius: 14, offset: Offset(0, 4))]),
                child: SlideView(slide: slide, theme: deck.theme, images: images, placeholders: true, hideText: _typing ? _selected : null, tick: _tick),
              ),
            ),
            ),
            ),
          ),
          if (_guideX != null) Positioned(left: _guideX! * k, top: 0, bottom: 0, width: 1, child: const ColoredBox(color: Color(0xFFD6409F))),
          if (_guideY != null) Positioned(top: _guideY! * k, left: 0, right: 0, height: 1, child: const ColoredBox(color: Color(0xFFD6409F))),
          if (e != null && _typing) _inlineEditor(e, k),
          if (e != null && !_typing) ..._handles(context, e, k),
          if (_picked.length > 1)
            for (final x in _chosen)
              Positioned(
                left: x.x * k,
                top: x.y * k,
                width: x.w * k,
                height: x.h * k,
                child: IgnorePointer(
                  child: Transform.rotate(
                      angle: x.rotation * math.pi / 180, child: DecoratedBox(decoration: BoxDecoration(border: Border.all(color: Brand.blue, width: 1.5)))),
                ),
              ),
          if (_band case final band?)
            Positioned.fromRect(
              rect: Rect.fromLTRB(band.left * k, band.top * k, band.right * k, band.bottom * k),
              child: IgnorePointer(
                child: DecoratedBox(decoration: BoxDecoration(color: Brand.blue.withValues(alpha: 0.1), border: Border.all(color: Brand.blue))),
              ),
            ),
        ]);
      });

  Widget _inlineEditor(SlideElement e, double k) {
    final style = slideTextStyle(e);
    return Positioned(
      left: e.x * k,
      top: e.y * k,
      width: e.w * k,
      child: Transform.rotate(
        angle: e.rotation * math.pi / 180,
        child: Container(
          constraints: BoxConstraints(minHeight: e.h * k),
          decoration: BoxDecoration(border: Border.all(color: Brand.blue, width: 1.5)),
          alignment: switch (e.vAlign) { 'middle' => Alignment.center, 'bottom' => Alignment.bottomCenter, _ => Alignment.topCenter },
          child: TextField(
            controller: _text,
            focusNode: _textFocus,
            maxLines: null,
            keyboardType: TextInputType.multiline,
            textCapitalization: TextCapitalization.sentences,
            onTapOutside: (_) {},
            textAlign: alignOf(e.align),
            style: style.copyWith(fontSize: e.size * k),
            cursorColor: Color(e.color),
            decoration: InputDecoration(
              isDense: true,
              filled: false,
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
              hintText: e.placeholder,
              hintStyle: style.copyWith(fontSize: e.size * k, color: Color(e.color).withValues(alpha: 0.4)),
              contentPadding: EdgeInsets.fromLTRB((e.bullets ? e.size * 1.1 + 6 : 6) * k, 4 * k, 6 * k, 4 * k),
            ),
            onChanged: (v) {
              e.text = v;
              session.touch();
            },
          ),
        ),
      ),
    );
  }

  List<Widget> _handles(BuildContext context, SlideElement e, double k) {
    final a = e.rotation * math.pi / 180;
    final c = Offset(e.x + e.w / 2, e.y + e.h / 2);
    Offset spot(double dx, double dy) => (c + Offset(dx * math.cos(a) - dy * math.sin(a), dx * math.sin(a) + dy * math.cos(a))) * k;
    Offset toCanvas(Offset global) {
      final box = this.context.findRenderObject() as RenderBox?;
      final stack = _stackKey.currentContext?.findRenderObject() as RenderBox? ?? box;
      return stack == null ? Offset.zero : stack.globalToLocal(global) / k;
    }

    final reach = isDesktop ? 18.0 : 40.0;
    Widget grip(Offset at, Widget dot, String name, MouseCursor cursor, {required void Function(DragUpdateDetails) onDrag}) => Positioned(
          left: at.dx - reach / 2,
          top: at.dy - reach / 2,
          width: reach,
          height: reach,
          child: MouseRegion(
            cursor: cursor,
            child: GestureDetector(
                key: ValueKey(name),
                behavior: HitTestBehavior.opaque,
                dragStartBehavior: DragStartBehavior.down,
                onPanUpdate: onDrag,
                onPanEnd: (_) => session.touch(now: true),
                child: Center(child: OverflowBox(maxWidth: 40, maxHeight: 40, child: dot))),
          ),
        );
    // Small items get only the handles that fit beside each other.
    final sides = [
      if (e.h * k > reach * 2.2) ...const [(-1, 0), (1, 0)],
      if (e.w * k > reach * 2.2) ...const [(0, -1), (0, 1)],
    ];
    MouseCursor cursorFor(int sx, int sy) => sx == 0
        ? SystemMouseCursors.resizeUpDown
        : sy == 0
            ? SystemMouseCursors.resizeLeftRight
            : sx == sy
                ? SystemMouseCursors.resizeUpLeftDownRight
                : SystemMouseCursors.resizeUpRightDownLeft;
    final dot = Container(
        width: isDesktop ? 10 : 14, height: isDesktop ? 10 : 14, decoration: BoxDecoration(color: Colors.white, shape: BoxShape.circle, border: Border.all(color: Brand.blue, width: 2)));
    return [
      Positioned(
        key: _stackKey,
        left: 0,
        top: 0,
        right: 0,
        bottom: 0,
        child: IgnorePointer(
          child: CustomPaint(painter: CallbackPainter((canvas, size) {
            final path = Path()
              ..addPolygon([spot(-e.w / 2, -e.h / 2), spot(e.w / 2, -e.h / 2), spot(e.w / 2, e.h / 2), spot(-e.w / 2, e.h / 2)], true);
            canvas.drawPath(
                path,
                Paint()
                  ..color = Brand.blue
                  ..style = PaintingStyle.stroke
                  ..strokeWidth = 1.5);
          })),
        ),
      ),
      for (final (sx, sy) in [...sides, (-1, -1), (1, -1), (1, 1), (-1, 1)])
        grip(spot(sx * e.w / 2, sy * e.h / 2), dot, 'grip $sx $sy', cursorFor(sx, sy), onDrag: (d) => _resize(e, sx, sy, d.delta / k)),
      grip(spot(0, e.y < 40 && e.rotation == 0 ? e.h / 2 + 28 / k : -e.h / 2 - 28 / k),
          const CircleAvatar(radius: 11, backgroundColor: Brand.blue, child: Icon(Icons.refresh_rounded, size: 15, color: Colors.white)),
          'rotate',
          SystemMouseCursors.grab,
          onDrag: (d) => _rotate(e, toCanvas(d.globalPosition))),
    ];
  }

  final _stackKey = GlobalKey();

  Widget _thumbnails(Axis axis) => ListView.builder(
        controller: _strip,
        scrollDirection: axis,
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
        itemCount: deck.slides.length + 1,
        itemBuilder: (context, i) {
          if (i == deck.slides.length) {
            return Padding(
              padding: const EdgeInsets.all(6),
              child: AspectRatio(
                aspectRatio: 16 / 9,
                child: OutlinedButton(
                    onPressed: _addSlide,
                    style: OutlinedButton.styleFrom(shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)), padding: EdgeInsets.zero),
                    child: const Icon(Icons.add_rounded, semanticLabel: 'Add slide')),
              ),
            );
          }
          final s = deck.slides[i];
          final view = Stack(children: [
            Opacity(opacity: s.hidden ? 0.4 : 1, child: SlideView(slide: s, theme: deck.theme, images: images, tick: _tick)),
            Positioned(
              left: 4,
              bottom: 4,
              child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                  decoration: BoxDecoration(color: const Color(0xAA0B1B4A), borderRadius: BorderRadius.circular(6)),
                  child: Text('${i + 1}', style: const TextStyle(color: Colors.white, fontSize: 11))),
            ),
          ]);
          return DragTarget<int>(
            onAcceptWithDetails: (d) => _moveSlide(d.data, i),
            builder: (context, over, _) {
              final feedback = Material(elevation: 6, child: SizedBox(width: 130, height: 73, child: view));
              final child = GestureDetector(
                onTap: () {
                  // A second tap opens the menu on touch screens only.
                  final again = i == _at && !isDesktop;
                  _go(i);
                  _canvasFocus.requestFocus();
                  setState(() => _onStrip = true);
                  if (again) _slideMenu(i);
                },
                onSecondaryTapUp: (d) {
                  _canvasFocus.requestFocus();
                  _slideMenu(i, d.globalPosition);
                  _onStrip = true;
                },
                child: Container(
                  margin: const EdgeInsets.all(4),
                  padding: const EdgeInsets.all(2),
                  decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                          color: over.isNotEmpty ? Brand.green : i == _at ? Brand.orange : context.colors.outlineVariant, width: i == _at || over.isNotEmpty ? 2.5 : 1)),
                  child: AspectRatio(aspectRatio: 16 / 9, child: ClipRRect(borderRadius: BorderRadius.circular(5), child: view)),
                ),
              );
              return isDesktop
                  ? Draggable<int>(data: i, feedback: feedback, child: child)
                  : LongPressDraggable<int>(data: i, feedback: feedback, child: child);
            },
          );
        },
      );

  Widget _toolbar() {
    final e = _el;
    if (_picked.length > 1) {
      return ToolStrip(children: [
        Padding(padding: const EdgeInsets.symmetric(horizontal: 10), child: Text('${_picked.length} items', style: const TextStyle(fontWeight: FontWeight.w600))),
        ToolButton(Icons.delete_outline_rounded, 'Delete', _delete),
        ToolButton(Icons.copy_all_rounded, 'Duplicate', _duplicate),
        const ToolDivider(),
        ToolButton(Icons.align_horizontal_left_rounded, 'Align left', () => _align('left')),
        ToolButton(Icons.align_horizontal_center_rounded, 'Centre across', () => _align('centre')),
        ToolButton(Icons.align_horizontal_right_rounded, 'Align right', () => _align('right')),
        ToolButton(Icons.align_vertical_top_rounded, 'Align top', () => _align('top')),
        ToolButton(Icons.align_vertical_center_rounded, 'Centre down', () => _align('middle')),
        ToolButton(Icons.align_vertical_bottom_rounded, 'Align bottom', () => _align('bottom')),
        if (_picked.length > 2) ...[
          ToolButton(Icons.horizontal_distribute_rounded, 'Distribute across', () => _align('across')),
          ToolButton(Icons.vertical_distribute_rounded, 'Distribute down', () => _align('down')),
        ],
        ToolButton(Icons.more_horiz_rounded, 'Arrange', _elementMenu),
      ]);
    }
    if (e == null) {
      return ToolStrip(children: [
        ToolButton(Icons.add_circle_outline_rounded, 'Insert', _insert, color: Brand.orange),
        TextButton.icon(onPressed: _addSlide, icon: const Icon(Icons.add_to_photos_outlined), label: const Text('Slide')),
        TextButton.icon(onPressed: _themes, icon: const Icon(Icons.palette_outlined), label: const Text('Theme')),
        TextButton.icon(onPressed: () => _transition(slide), icon: const Icon(Icons.animation_rounded), label: const Text('Transition')),
        TextButton.icon(onPressed: () => setState(() => _showNotes = !_showNotes), icon: const Icon(Icons.speaker_notes_outlined), label: const Text('Notes')),
        ToolButton(Icons.more_horiz_rounded, 'Slide options', () => _slideMenu(_at)),
      ]);
    }
    final texty = _texty(e);
    return ToolStrip(children: [
      ToolButton(Icons.edit_rounded, 'Edit', _openElement, color: Brand.orange),
      if (e.link != null)
        TextButton.icon(onPressed: () => _refreshLinked([e]), icon: const Icon(Icons.sync_rounded), label: const Text('Update from spreadsheet')),
      ToolButton(Icons.delete_outline_rounded, 'Delete', _delete),
      if (texty || e.type == ElementType.table) ...[
        const ToolDivider(),
        ToolButton(Icons.text_decrease_rounded, 'Smaller text', () => _edit(() => e.size = math.max(6, e.size - 2))),
        Text(e.size.toStringAsFixed(0), style: const TextStyle(fontWeight: FontWeight.w600)),
        ToolButton(Icons.text_increase_rounded, 'Larger text', () => _edit(() => e.size = math.min(200, e.size + 2))),
        ToolButton(Icons.format_color_text_rounded, 'Text colour', () async {
          final (ok, c) = await pickColor(context, 'Text colour', current: e.color, allowNone: false);
          if (ok && c != null) _edit(() => e.color = c);
        }),
      ],
      if (texty) ...[
        ToolButton(Icons.format_bold_rounded, 'Bold', () => _edit(() => e.bold = !e.bold), active: e.bold),
        ToolButton(Icons.format_italic_rounded, 'Italic', () => _edit(() => e.italic = !e.italic), active: e.italic),
        ToolButton(Icons.format_underlined_rounded, 'Underline', () => _edit(() => e.underline = !e.underline), active: e.underline),
        ToolButton(Icons.format_list_bulleted_rounded, 'Bullets', () => _edit(() => e.bullets = !e.bullets), active: e.bullets),
        ToolButton(Icons.format_align_left_rounded, 'Align left', () => _edit(() => e.align = 'left'), active: e.align == 'left'),
        ToolButton(Icons.format_align_center_rounded, 'Align centre', () => _edit(() => e.align = 'center'), active: e.align == 'center'),
        ToolButton(Icons.format_align_right_rounded, 'Align right', () => _edit(() => e.align = 'right'), active: e.align == 'right'),
        ToolButton(Icons.vertical_align_center_rounded, 'Text position',
            () => _edit(() => e.vAlign = const {'top': 'middle', 'middle': 'bottom', 'bottom': 'top'}[e.vAlign] ?? 'top')),
      ],
      if (e.type != ElementType.image && e.type != ElementType.chart) ...[
        const ToolDivider(),
        ToolButton(Icons.format_color_fill_rounded, 'Fill colour', () async {
          final (ok, c) = await pickColor(context, 'Fill colour', current: e.fill);
          if (ok) _edit(() => e.fill = c);
        }),
        ToolButton(Icons.border_color_rounded, 'Outline', () async {
          final (ok, c) = await pickColor(context, 'Outline', current: e.stroke);
          if (ok) {
            _edit(() {
              e.stroke = c;
              e.strokeWidth = c == null ? 0 : math.max(2, e.strokeWidth);
            });
          }
        }),
        ToolButton(Icons.line_weight_rounded, 'Outline width', () async {
          final w = await pickFrom<double>(context, 'Outline width', [for (final w in const [1.0, 2.0, 3.0, 5.0, 8.0, 12.0]) MenuEntry(w, w.toStringAsFixed(0), null, selected: w == e.strokeWidth)]);
          if (w == null) return;
          _edit(() {
            e.strokeWidth = w;
            e.stroke ??= deck.theme.accent;
          });
        }),
      ],
      ToolButton(Icons.more_horiz_rounded, 'Arrange', _elementMenu),
    ]);
  }
}

/// Small grid for table contents and chart data.
class GridEditPage extends StatefulWidget {
  const GridEditPage({super.key, required this.title, required this.rows});
  final String title;
  final List<List<String>> rows;
  @override
  State<GridEditPage> createState() => _GridEditPageState();
}

class _GridEditPageState extends State<GridEditPage> {
  late final _cells = [
    for (final r in widget.rows) [for (final c in r) TextEditingController(text: c)]
  ];
  @override
  void dispose() {
    for (final c in _cells.expand((r) => r)) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(widget.title), actions: [
          TextButton(onPressed: () => Navigator.pop(context, [for (final r in _cells) [for (final c in r) c.text]]), child: const Text('Done')),
        ]),
        body: DataGrid(cells: _cells, onChanged: () => setState(() {})),
      );
}

class DataGrid extends StatelessWidget {
  const DataGrid({super.key, required this.cells, required this.onChanged, this.numbers = false});
  final List<List<TextEditingController>> cells;
  final VoidCallback onChanged;
  final bool numbers;

  void _drop(Iterable<TextEditingController> gone) {
    final list = gone.toList();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final c in list) {
        c.dispose();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final cols = cells.first.length;
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Column(children: [
            for (final (r, row) in cells.indexed)
              Row(children: [
                for (final (c, cell) in row.indexed)
                  Container(
                    width: 130,
                    margin: const EdgeInsets.all(3),
                    child: TextField(
                      key: ObjectKey(cell),
                      controller: cell,
                      onChanged: (_) => onChanged(),
                      keyboardType: numbers && r > 0 && c > 0 ? const TextInputType.numberWithOptions(decimal: true, signed: true) : null,
                      style: TextStyle(fontWeight: r == 0 ? FontWeight.w600 : null),
                      decoration: InputDecoration(isDense: true, hintText: r == 0 ? 'Heading' : null),
                    ),
                  ),
              ]),
          ]),
        ),
        const SizedBox(height: 12),
        Wrap(spacing: 8, runSpacing: 8, children: [
          OutlinedButton(
              onPressed: cells.length >= 40
                  ? null
                  : () {
                      cells.add([for (var i = 0; i < cols; i++) TextEditingController()]);
                      onChanged();
                    },
              child: const Text('Add row')),
          OutlinedButton(
              onPressed: cols >= 10
                  ? null
                  : () {
                      for (final r in cells) {
                        r.add(TextEditingController());
                      }
                      onChanged();
                    },
              child: const Text('Add column')),
          OutlinedButton(
              onPressed: cells.length <= 2
                  ? null
                  : () {
                      _drop(cells.removeLast());
                      onChanged();
                    },
              child: const Text('Remove last row')),
          OutlinedButton(
              onPressed: cols <= 2
                  ? null
                  : () {
                      _drop([for (final r in cells) r.removeLast()]);
                      onChanged();
                    },
              child: const Text('Remove last column')),
        ]),
      ]),
    );
  }
}

class ChartDataPage extends StatefulWidget {
  const ChartDataPage({super.key, required this.data});
  final ChartData data;
  @override
  State<ChartDataPage> createState() => _ChartDataPageState();
}

class _ChartDataPageState extends State<ChartDataPage> {
  late ChartType _type = widget.data.type;
  late final _title = TextEditingController(text: widget.data.title);
  late final _cells = [
    for (final r in widget.data.toGrid()) [for (final c in r) TextEditingController(text: c)]
  ];
  ChartData get _now => ChartData.fromGrid(_type, _title.text, [for (final r in _cells) [for (final c in r) c.text]]);

  @override
  void dispose() {
    _title.dispose();
    for (final c in _cells.expand((r) => r)) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Edit chart'), actions: [TextButton(onPressed: () => Navigator.pop(context, _now), child: const Text('Done'))]),
        body: Column(children: [
          Container(
              height: 210,
              width: double.infinity,
              color: Colors.white,
              child: CustomPaint(painter: CallbackPainter((canvas, size) => paintChart(canvas, Offset.zero & size, _now)))),
          SizedBox(
            height: 56,
            child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8), children: [
              for (final t in ChartType.values)
                Padding(padding: const EdgeInsets.only(right: 8), child: ChoiceChip(label: Text(t.label), selected: t == _type, onSelected: (_) => setState(() => _type = t))),
            ]),
          ),
          Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: TextField(controller: _title, decoration: const InputDecoration(labelText: 'Title'), onChanged: (_) => setState(() {}))),
          Expanded(child: DataGrid(cells: _cells, numbers: true, onChanged: () => setState(() {}))),
        ]),
      );
}
