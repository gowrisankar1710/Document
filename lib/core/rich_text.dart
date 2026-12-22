/// Styled text model shared by the document editor, tables and exporters.
/// Pure Dart: no Flutter imports, so it can be unit-tested on its own.
library;

class TextAttrs {
  const TextAttrs({
    this.bold = false,
    this.italic = false,
    this.underline = false,
    this.strike = false,
    this.script = 0,
    this.color,
    this.highlight,
    this.size,
    this.font,
    this.link,
  });

  static const plain = TextAttrs();

  final bool bold;
  final bool italic;
  final bool underline;
  final bool strike;

  /// -1 subscript, 0 normal, 1 superscript.
  final int script;
  final int? color;
  final int? highlight;
  final double? size;
  final String? font;
  final String? link;

  factory TextAttrs.fromJson(Map<String, dynamic> j) => TextAttrs(
        bold: j['b'] == true,
        italic: j['i'] == true,
        underline: j['u'] == true,
        strike: j['s'] == true,
        script: (j['sc'] as num?)?.toInt() ?? 0,
        color: (j['c'] as num?)?.toInt(),
        highlight: (j['h'] as num?)?.toInt(),
        size: (j['z'] as num?)?.toDouble(),
        font: j['f'] as String?,
        link: j['l'] as String?,
      );

  Map<String, dynamic> toJson() => {
        if (bold) 'b': true,
        if (italic) 'i': true,
        if (underline) 'u': true,
        if (strike) 's': true,
        if (script != 0) 'sc': script,
        if (color != null) 'c': color,
        if (highlight != null) 'h': highlight,
        if (size != null) 'z': size,
        if (font != null) 'f': font,
        if (link != null) 'l': link,
      };

  /// Returns a copy with [patch] applied; a null value clears that attribute.
  TextAttrs patched(Map<String, dynamic> patch) => TextAttrs.fromJson({...toJson(), ...patch});

  @override
  bool operator ==(Object other) =>
      other is TextAttrs &&
      other.bold == bold &&
      other.italic == italic &&
      other.underline == underline &&
      other.strike == strike &&
      other.script == script &&
      other.color == color &&
      other.highlight == highlight &&
      other.size == size &&
      other.font == font &&
      other.link == link;

  @override
  int get hashCode =>
      Object.hash(bold, italic, underline, strike, script, color, highlight, size, font, link);
}

class TextRun {
  const TextRun(this.text, [this.attrs = TextAttrs.plain]);
  final String text;
  final TextAttrs attrs;
}

/// Immutable run-length styled string.
class RichContent {
  RichContent(List<TextRun> runs) : runs = _normalise(runs);
  RichContent.plain(String text) : runs = text.isEmpty ? const [] : [TextRun(text)];

  static final empty = RichContent(const []);

  final List<TextRun> runs;

  static List<TextRun> _normalise(List<TextRun> input) {
    final out = <TextRun>[];
    for (final r in input) {
      if (r.text.isEmpty) continue;
      if (out.isNotEmpty && out.last.attrs == r.attrs) {
        out[out.length - 1] = TextRun(out.last.text + r.text, r.attrs);
      } else {
        out.add(r);
      }
    }
    return out;
  }

  late final String text = runs.map((r) => r.text).join();
  int get length => text.length;
  bool get isEmpty => runs.isEmpty;

  RichContent slice(int start, [int? end]) {
    final stop = (end ?? length).clamp(0, length).toInt();
    final from = start.clamp(0, stop).toInt();
    final out = <TextRun>[];
    var pos = 0;
    for (final r in runs) {
      final a = from > pos ? from - pos : 0;
      final b = stop - pos < r.text.length ? stop - pos : r.text.length;
      if (b > a) out.add(TextRun(r.text.substring(a, b), r.attrs));
      pos += r.text.length;
      if (pos >= stop) break;
    }
    return RichContent(out);
  }

  RichContent operator +(RichContent other) => RichContent([...runs, ...other.runs]);

  RichContent replace(int start, int end, RichContent insert) => slice(0, start) + insert + slice(end);

  RichContent apply(int start, int end, Map<String, dynamic> patch) {
    final mid = slice(start, end);
    return slice(0, start) +
        RichContent([for (final r in mid.runs) TextRun(r.text, r.attrs.patched(patch))]) +
        slice(end);
  }

  /// Attributes that newly typed text at [offset] should inherit.
  TextAttrs attrsAt(int offset) {
    if (runs.isEmpty) return TextAttrs.plain;
    if (offset <= 0) return runs.first.attrs;
    var pos = 0;
    for (final r in runs) {
      pos += r.text.length;
      if (offset <= pos) return r.attrs;
    }
    return runs.last.attrs;
  }

  /// Turns an edit of the plain text into an edit of the styled text by
  /// keeping the common prefix and suffix. [caret] disambiguates repeats.
  RichContent edited(String next, {int? caret, TextAttrs? insertAttrs}) {
    final old = text;
    if (old == next) return this;
    var maxPrefix = old.length < next.length ? old.length : next.length;
    if (caret != null && next.length > old.length) {
      final insertStart = caret - (next.length - old.length);
      if (insertStart >= 0 && insertStart < maxPrefix) maxPrefix = insertStart;
    } else if (caret != null && caret >= 0 && caret < maxPrefix) {
      maxPrefix = caret;
    }
    var p = 0;
    while (p < maxPrefix && old.codeUnitAt(p) == next.codeUnitAt(p)) {
      p++;
    }
    var s = 0;
    while (s < old.length - p &&
        s < next.length - p &&
        old.codeUnitAt(old.length - 1 - s) == next.codeUnitAt(next.length - 1 - s)) {
      s++;
    }
    final attrs = insertAttrs ?? attrsAt(p);
    return replace(p, old.length - s, RichContent([TextRun(next.substring(p, next.length - s), attrs)]));
  }

  List<RichContent> splitLines() {
    final out = <RichContent>[];
    var start = 0;
    for (var i = 0; i < text.length; i++) {
      if (text[i] == '\n') {
        out.add(slice(start, i));
        start = i + 1;
      }
    }
    out.add(slice(start));
    return out;
  }

  RichContent replaceAll(String find, String replacement, {bool caseSensitive = false}) {
    if (find.isEmpty) return this;
    var result = this;
    final needle = caseSensitive ? find : find.toLowerCase();
    var from = 0;
    while (true) {
      final hay = caseSensitive ? result.text : result.text.toLowerCase();
      final at = hay.indexOf(needle, from);
      if (at < 0) return result;
      final attrs = result.attrsAt(at + 1);
      result = result.replace(at, at + find.length, RichContent([TextRun(replacement, attrs)]));
      from = at + replacement.length;
    }
  }

  List<dynamic> toJson() => [
        for (final r in runs) r.attrs == TextAttrs.plain ? r.text : {'t': r.text, ...r.attrs.toJson()},
      ];

  factory RichContent.fromJson(dynamic j) {
    if (j is String) return RichContent.plain(j);
    if (j is! List) return RichContent.empty;
    return RichContent([
      for (final e in j)
        if (e is String)
          TextRun(e)
        else if (e is Map)
          TextRun('${e['t'] ?? ''}', TextAttrs.fromJson(Map<String, dynamic>.from(e))),
    ]);
  }
}
