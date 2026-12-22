/// A text controller that keeps styled text in step with normal typing.
library;

import '../core/rich_text.dart';
import '../ui/kit.dart';
import '../ui/render.dart';

/// Invisible first character of a paragraph. Soft keyboards send nothing when
/// Backspace is pressed at the start of a field, so its removal is the signal.
const _guard = '\u200B';

class RichController extends TextEditingController {
  RichController(RichContent content, {this.guarded = false, required this.onChanged, this.onSplit, this.onMergeUp})
      : _content = content,
        super.fromValue(TextEditingValue(
          text: '${guarded ? _guard : ''}${content.text}',
          selection: TextSelection.collapsed(offset: content.length + (guarded ? 1 : 0)),
        ));

  RichContent _content;
  RichContent get content => _content;

  final bool guarded;
  final void Function() onChanged;

  /// Called with text that contains line breaks, and the caret within it.
  final void Function(RichContent text, int caret)? onSplit;
  final void Function()? onMergeUp;

  /// Style chosen with nothing selected; applies to the next typed text.
  TextAttrs? pending;

  /// Part selected together with other paragraphs, painted by the text itself.
  TextRange? mark;
  Color markColor = const Color(0x552F6BFF);

  int get _g => guarded ? 1 : 0;

  /// Moving and fixed end of the selection within [content].
  int get caret => selection.isValid ? (selection.extentOffset - _g).clamp(0, _content.length).toInt() : _content.length;
  int get base => selection.isValid ? (selection.baseOffset - _g).clamp(0, _content.length).toInt() : _content.length;

  /// Replaces the selection, as typing [s] would.
  void insert(String s) {
    final r = range;
    value = TextEditingValue(
        text: text.replaceRange(r.start + _g, r.end + _g, s), selection: TextSelection.collapsed(offset: r.start + _g + s.length));
  }

  TextRange get range => selection.isValid
      ? TextRange(start: (selection.start - _g).clamp(0, _content.length).toInt(), end: (selection.end - _g).clamp(0, _content.length).toInt())
      : TextRange.collapsed(_content.length);

  TextAttrs get attrs {
    final r = range;
    return pending ?? _content.attrsAt(r.isCollapsed ? r.start : r.start + 1);
  }

  void setContent(RichContent c, {int? caret}) {
    _content = c;
    pending = null;
    super.value = TextEditingValue(
        text: '${guarded ? _guard : ''}${c.text}',
        selection: TextSelection.collapsed(offset: (caret ?? c.length) + _g));
    notifyListeners();
  }

  void selectRange(int start, int end) {
    super.value = value.copyWith(
        selection: TextSelection(baseOffset: start + _g, extentOffset: end + _g), composing: TextRange.empty);
  }

  void applyPatch(Map<String, dynamic> patch, {bool all = false}) {
    final r = all ? TextRange(start: 0, end: _content.length) : range;
    if (r.isCollapsed) {
      pending = attrs.patched(patch);
    } else {
      _content = _content.apply(r.start, r.end, patch);
      onChanged();
    }
    notifyListeners();
  }

  @override
  set value(TextEditingValue next) {
    var text = next.text;
    var shift = 0;
    if (guarded && !text.startsWith(_guard)) {
      if (text == _content.text && value.text.length == text.length + 1) {
        onMergeUp?.call();
        return;
      }
      shift = 1;
      text = '$_guard${text.replaceAll(_guard, '')}';
    }
    int fix(int offset) => offset < 0 ? offset : (offset + shift).clamp(_g, text.length).toInt();
    final sel = next.selection.copyWith(baseOffset: fix(next.selection.baseOffset), extentOffset: fix(next.selection.extentOffset));
    final comp = next.composing.isValid ? TextRange(start: fix(next.composing.start), end: fix(next.composing.end)) : TextRange.empty;
    final body = text.substring(_g);
    if (body != _content.text) {
      final edited = _content.edited(body, caret: sel.isValid ? sel.extentOffset - _g : null, insertAttrs: pending);
      if (onSplit != null && body.contains('\n')) {
        onSplit!(edited, sel.isValid ? sel.extentOffset - _g : body.length);
        return;
      }
      _content = edited;
      super.value = TextEditingValue(text: text, selection: sel, composing: comp);
      onChanged();
    } else {
      if (sel != selection) pending = null;
      super.value = TextEditingValue(text: text, selection: sel, composing: comp);
    }
  }

  @override
  TextSpan buildTextSpan({required BuildContext context, TextStyle? style, required bool withComposing}) {
    final base = style ?? const TextStyle(fontSize: 16);
    return TextSpan(style: base, children: [
      if (guarded) const TextSpan(text: _guard),
      ..._spans(base),
    ]);
  }

  Iterable<TextSpan> _spans(TextStyle base) sync* {
    final m = mark;
    var pos = 0;
    for (final r in _content.runs) {
      final style = attrStyle(r.attrs, base);
      final end = pos + r.text.length;
      if (m == null || m.end <= pos || m.start >= end) {
        yield TextSpan(text: r.text, style: style);
      } else {
        final a = (m.start - pos).clamp(0, r.text.length).toInt(), b = (m.end - pos).clamp(0, r.text.length).toInt();
        if (a > 0) yield TextSpan(text: r.text.substring(0, a), style: style);
        yield TextSpan(text: r.text.substring(a, b), style: style.copyWith(backgroundColor: markColor));
        if (b < r.text.length) yield TextSpan(text: r.text.substring(b), style: style);
      }
      pos = end;
    }
  }
}
