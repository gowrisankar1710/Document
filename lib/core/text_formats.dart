/// Plain-text formats: CSV, Markdown, HTML and TXT.
library;

import 'formula.dart';
import 'models.dart';
import 'rich_text.dart';

// ----------------------------------------------------------------------- CSV

List<List<String>> parseCsv(String src, {String? separator}) {
  final text = src.startsWith('\uFEFF') ? src.substring(1) : src;
  final firstLine = text.split('\n').first;
  final sep = separator ??
      (firstLine.contains('\t') ? '\t' : ';'.allMatches(firstLine).length > ','.allMatches(firstLine).length ? ';' : ',');
  final rows = <List<String>>[];
  var row = <String>[];
  final cell = StringBuffer();
  var quoted = false;
  for (var i = 0; i < text.length; i++) {
    final c = text[i];
    if (quoted) {
      if (c == '"') {
        if (i + 1 < text.length && text[i + 1] == '"') {
          cell.write('"');
          i++;
        } else {
          quoted = false;
        }
      } else {
        cell.write(c);
      }
    } else if (c == '"' && cell.isEmpty) {
      quoted = true;
    } else if (c == sep) {
      row.add(cell.toString());
      cell.clear();
    } else if (c == '\n') {
      row.add(cell.toString());
      cell.clear();
      rows.add(row);
      row = [];
    } else if (c != '\r') {
      cell.write(c);
    }
  }
  if (cell.isNotEmpty || row.isNotEmpty) rows.add([...row, cell.toString()]);
  return rows;
}

SheetContent sheetFromCsv(String src, {String name = 'Sheet1'}) {
  final tab = SheetTab(name);
  final rows = parseCsv(src);
  for (var r = 0; r < rows.length; r++) {
    for (var c = 0; c < rows[r].length; c++) {
      // Data files are not trusted to carry formulas.
      final v = rows[r][c];
      if (v.isNotEmpty) tab.put(r, c, Cell(v.startsWith('=') ? "'$v" : v));
    }
  }
  return SheetContent(tabs: [tab]);
}

String sheetToCsv(SheetContent content, SheetTab tab) {
  final engine = SheetEngine(content);
  final used = tab.usedRange;
  String quote(String s) => RegExp('[",\n\r]').hasMatch(s) ? '"${s.replaceAll('"', '""')}"' : s;
  return [
    for (var r = 0; r <= used.bottom; r++)
      [for (var c = 0; c <= used.right; c++) quote(engine.display(tab, r, c))].join(',')
  ].join('\r\n');
}

// ------------------------------------------------------------------ Markdown

final _inline = RegExp(r'\*\*(.+?)\*\*|__(.+?)__|~~(.+?)~~|`([^`]+)`|\[([^\]]+)\]\(([^)\s]+)\)|\*([^*\s][^*]*)\*|(?<!\w)_([^_]+)_(?!\w)');

RichContent parseInline(String s, [TextAttrs base = TextAttrs.plain]) {
  final runs = <TextRun>[];
  var pos = 0;
  for (final m in _inline.allMatches(s)) {
    runs.add(TextRun(s.substring(pos, m.start), base));
    pos = m.end;
    if (m[1] != null || m[2] != null) {
      runs.addAll(parseInline(m[1] ?? m[2]!, base.patched({'b': true})).runs);
    } else if (m[3] != null) {
      runs.addAll(parseInline(m[3]!, base.patched({'s': true})).runs);
    } else if (m[4] != null) {
      runs.add(TextRun(m[4]!, base.patched({'f': 'Courier New'})));
    } else if (m[5] != null) {
      runs.add(TextRun(m[5]!, base.patched({'l': m[6]})));
    } else {
      runs.addAll(parseInline(m[7] ?? m[8]!, base.patched({'i': true})).runs);
    }
  }
  runs.add(TextRun(s.substring(pos), base));
  return RichContent(runs);
}

List<DocBlock> blocksFromMarkdown(String src) {
  final lines = src.replaceAll('\r\n', '\n').split('\n');
  final out = <DocBlock>[];
  final para = <String>[];
  void flush() {
    if (para.isEmpty) return;
    out.add(DocBlock(text: parseInline(para.join(' '))));
    para.clear();
  }

  bool isRow(String l) => l.trim().startsWith('|') && l.trim().endsWith('|') && l.trim().length > 2;
  List<String> cells(String l) {
    final t = l.trim();
    return t.substring(1, t.length - 1).split('|').map((c) => c.trim()).toList();
  }

  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    final t = line.trim();
    final indent = (line.length - line.trimLeft().length) ~/ 2;
    if (t.isEmpty) {
      flush();
      continue;
    }
    if (t.startsWith('```')) {
      flush();
      for (i++; i < lines.length && !lines[i].trim().startsWith('```'); i++) {
        out.add(DocBlock.text(lines[i], BlockType.code));
      }
      continue;
    }
    if (isRow(line) && i + 1 < lines.length && RegExp(r'^\|[\s:|\-]+\|$').hasMatch(lines[i + 1].trim())) {
      flush();
      final head = cells(line);
      final rows = [
        [for (final c in head) parseInline(c, const TextAttrs(bold: true))]
      ];
      for (i += 2; i < lines.length && isRow(lines[i]); i++) {
        final r = cells(lines[i]);
        rows.add([for (var c = 0; c < head.length; c++) parseInline(c < r.length ? r[c] : '')]);
      }
      i--;
      out.add(DocBlock(type: BlockType.table, rows: rows));
      continue;
    }
    final h = RegExp(r'^(#{1,6})\s+(.*)$').firstMatch(t);
    if (h != null) {
      flush();
      final level = h[1]!.length;
      out.add(DocBlock(
          type: level == 1 ? BlockType.h1 : level == 2 ? BlockType.h2 : BlockType.h3, text: parseInline(h[2]!)));
      continue;
    }
    if (RegExp(r'^(-{3,}|\*{3,}|_{3,})$').hasMatch(t)) {
      flush();
      out.add(DocBlock(type: BlockType.divider));
      continue;
    }
    final item = RegExp(r'^(?:([-*+])|\d+[.)])\s+(?:\[([ xX])\]\s+)?(.*)$').firstMatch(t);
    if (item != null) {
      flush();
      final type = item[2] != null ? BlockType.check : item[1] != null ? BlockType.bullet : BlockType.number;
      out.add(DocBlock(type: type, text: parseInline(item[3]!), indent: indent.clamp(0, 8).toInt(), checked: item[2]?.toLowerCase() == 'x'));
      continue;
    }
    if (t.startsWith('>')) {
      flush();
      out.add(DocBlock(type: BlockType.quote, text: parseInline(t.substring(1).trim())));
      continue;
    }
    para.add(t);
  }
  flush();
  return out;
}

String blocksToMarkdown(DocContent doc) {
  String inline(RichContent c) => c.runs.map((r) {
        final a = r.attrs;
        final core = r.text.trim();
        if (core.isEmpty) return r.text;
        var s = core;
        if (a.strike) s = '~~$s~~';
        if (a.italic) s = '*$s*';
        if (a.bold) s = '**$s**';
        if (a.link != null) s = '[$s](${a.link})';
        final lead = r.text.length - r.text.trimLeft().length;
        return r.text.substring(0, lead) + s + r.text.substring(lead + core.length);
      }).join();
  final out = StringBuffer();
  for (var i = 0; i < doc.blocks.length; i++) {
    final b = doc.blocks[i];
    final pad = '  ' * b.indent;
    final t = inline(b.text);
    final list = b.type.isList && i + 1 < doc.blocks.length && doc.blocks[i + 1].type.isList;
    switch (b.type) {
      case BlockType.title || BlockType.h1:
        out.write('# $t');
      case BlockType.h2:
        out.write('## $t');
      case BlockType.h3:
        out.write('### $t');
      case BlockType.quote:
        out.write('> $t');
      case BlockType.code:
        out.write('```\n${b.text.text}\n```');
      case BlockType.bullet:
        out.write('$pad- $t');
      case BlockType.number:
        out.write('$pad${doc.numberFor(i)}. $t');
      case BlockType.check:
        out.write('$pad- [${b.checked ? 'x' : ' '}] $t');
      case BlockType.divider || BlockType.pageBreak:
        out.write('---');
      case BlockType.image:
        out.write('*[Image]*');
      case BlockType.table:
        final rows = b.rows ?? const [];
        for (var r = 0; r < rows.length; r++) {
          out.writeln('| ${rows[r].map((c) => inline(c).replaceAll('|', r'\|')).join(' | ')} |');
          if (r == 0) out.writeln('|${' --- |' * rows[r].length}');
        }
      case BlockType.paragraph:
        out.write(t);
    }
    out.write(list ? '\n' : '\n\n');
  }
  return '${out.toString().trimRight()}\n';
}

List<DocBlock> blocksFromPlainText(String src) =>
    [for (final l in src.replaceAll('\r\n', '\n').split('\n')) DocBlock.text(l)];

String docToPlainText(DocContent doc) {
  final out = StringBuffer();
  for (var i = 0; i < doc.blocks.length; i++) {
    final b = doc.blocks[i];
    final pad = '    ' * b.indent;
    final mark = switch (b.type) {
      BlockType.bullet => '\u2022 ',
      BlockType.number => '${doc.numberFor(i)}. ',
      BlockType.check => b.checked ? '[x] ' : '[ ] ',
      BlockType.divider || BlockType.pageBreak => '----------',
      _ => '',
    };
    out.writeln('$pad$mark${b.plain}');
  }
  return out.toString();
}
