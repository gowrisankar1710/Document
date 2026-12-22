import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:document/core/docx.dart';
import 'package:document/core/formula.dart';
import 'package:document/core/models.dart';
import 'package:document/core/ooxml.dart';
import 'package:document/core/pdf.dart';
import 'package:document/core/pptx.dart';
import 'package:document/core/rich_text.dart';
import 'package:document/core/store.dart';
import 'package:document/core/templates.dart';
import 'package:document/core/text_formats.dart';
import 'package:document/core/xlsx.dart';
import 'package:flutter_test/flutter_test.dart';

(SheetContent, SheetEngine) sheet(Map<String, String> cells) {
  final book = SheetContent();
  cells.forEach((k, v) {
    final p = CellRange.parse(k)!;
    book.tab.setRaw(p.top, p.left, v);
  });
  return (book, SheetEngine(book));
}

String calc(String formula, [Map<String, String> cells = const {}]) {
  final (book, engine) = sheet({...cells, 'Z99': formula});
  return engine.display(book.tab, 98, 25);
}

void main() {
  group('rich text', () {
    final text = RichContent([const TextRun('Hello '), const TextRun('bold', TextAttrs(bold: true))]);
    test('typing keeps styles', () {
      final next = text.edited('Hello bolder', caret: 12);
      expect(next.text, 'Hello bolder');
      expect(next.runs.last.text, 'bolder');
      expect(next.runs.last.attrs.bold, isTrue);
    });
    test('styles apply, split and round-trip', () {
      final next = text.apply(0, 5, {'i': true});
      expect(next.runs.first.attrs.italic, isTrue);
      expect(RichContent.fromJson(jsonDecode(jsonEncode(next.toJson()))).toJson(), next.toJson());
      expect(RichContent.plain('a\nb').splitLines().map((l) => l.text), ['a', 'b']);
    });
  });

  group('formulas', () {
    const data = {'A1': '10', 'A2': '20', 'A3': '30', 'B1': 'x', 'B2': 'y', 'B3': 'x'};
    final cases = <String, String>{
      '=1+2*3': '7',
      '=(1+2)*3': '9',
      '=2^3^1': '8',
      '=-2^2': '4', // Excel applies the minus sign first.
      '=10%': '0.1',
      '="a"&"b"': 'ab',
      '=SUM(A1:A3)': '60',
      '=AVERAGE(A1:A3)': '20',
      '=SUMIF(B1:B3,"x",A1:A3)': '40',
      '=COUNTIF(A1:A3,">15")': '2',
      '=IF(A1>5,"big","small")': 'big',
      '=IFERROR(1/0,"none")': 'none',
      '=1/0': '#DIV/0!',
      '=NOPE(1)': '#NAME?',
      '=VLOOKUP(20,A1:B3,2,FALSE)': 'y',
      '=INDEX(A1:A3,MATCH("y",B1:B3,0))': '20',
      '=ROUND(1.005,2)': '1.01',
      '=MOD(-1,3)': '2',
      '=TEXT(1234.5,"#,##0.00")': '1,234.50',
      '=DATEDIF(DATE(2020,1,15),DATE(2026,1,14),"Y")': '5',
      '=ROUND(PMT(0.01,12,-1000),2)': '88.85',
      '=LEFT("Document",3)': 'Doc',
    };
    cases.forEach((f, want) => test(f, () => expect(calc(f, data), want)));

    test('circular references are reported', () {
      final (book, engine) = sheet({'A1': '=B1', 'B1': '=A1'});
      expect(engine.display(book.tab, 0, 0), '#CIRC!');
    });
    test('references shift when copied', () {
      expect(shiftFormula(r'=A1+$B$2+LOG10(C3)&"A1"', 1, 1), r'=B2+$B$2+LOG10(D4)&"A1"');
    });
    test('inserting and deleting rows updates formulas', () {
      final (book, engine) = sheet({'A1': '1', 'A2': '2', 'A3': '3', 'C1': '=SUM(A1:A3)', 'C2': '=A2'});
      SheetOps.shift(book, book.tab, rows: true, at: 1, count: 2);
      expect(book.tab.raw(0, 2), '=SUM(A1:A5)');
      SheetOps.shift(book, book.tab, rows: true, at: 1, count: -3);
      engine.invalidate();
      expect(book.tab.raw(0, 2), '=SUM(A1:A2)');
      expect(engine.display(book.tab, 0, 2), '4');
    });
    test('sorting keeps rows together and blanks last', () {
      final (book, engine) = sheet({'A1': 'n', 'A2': '3', 'B2': 'c', 'A3': '1', 'B3': 'a', 'B4': 'z'});
      SheetOps.sort(book.tab, engine, const CellRange(0, 0, 3, 1), 0, ascending: true, header: true);
      expect([for (var r = 1; r < 4; r++) book.tab.raw(r, 1)], ['a', 'c', 'z']);
    });
    test('rupees use Indian grouping', () {
      expect(formatValue(12345678.5, const CellStyle(format: 'currency')), '₹1,23,45,678.50');
      expect(parseLiteral('₹1,23,456'), 123456.0);
    });
  });

  group('files', () {
    final png = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==');
    test('zip round-trip', () {
      final zip = ZipWriter()..addText('a/b.txt', 'hello' * 100);
      expect(utf8.decode(ZipReader(zip.build()).read('a/b.txt')!), 'hello' * 100);
    });
    test('Word round-trip', () {
      final doc = DocContent(blocks: [
        DocBlock.text('Report & <plan>', BlockType.h1),
        DocBlock(text: RichContent([const TextRun('Bold', TextAttrs(bold: true, size: 14)), const TextRun(' link', TextAttrs(link: 'https://example.com'))])),
        DocBlock.text('One', BlockType.bullet),
        DocBlock.text('First', BlockType.number),
        DocBlock(type: BlockType.check, checked: true, text: RichContent.plain('Done')),
        DocBlock.table([['A', 'B'], ['1', '2']]),
        DocBlock(type: BlockType.image, asset: 'p.png', width: 0.5, aspect: 1),
      ]);
      final back = importDocx(DocxExporter(doc, (_) => png).build());
      final types = back.content.blocks.map((b) => b.type).toList();
      expect(types, containsAllInOrder([BlockType.h1, BlockType.paragraph, BlockType.bullet, BlockType.number, BlockType.check, BlockType.table, BlockType.image]));
      expect(back.content.blocks.first.text.text, 'Report & <plan>');
      expect(back.content.blocks[1].text.runs.first.attrs.bold, isTrue);
      expect(back.content.blocks[1].text.runs.last.attrs.link, 'https://example.com');
      expect(back.assets.length, 1);
    });
    test('Excel round-trip', () {
      final (book, _) = sheet({'A1': 'Name', 'B1': '12.5', 'B2': '=B1*2', 'A2': "'007"});
      book.tab.patchStyle(0, 1, {'f': 'percent', 'd': 1, 'b': true});
      book.tab.merges.add(const CellRange(4, 0, 5, 1));
      final back = importXlsx(exportXlsx(book)).content;
      expect(SheetEngine(back).display(back.tab, 1, 1), '25');
      expect(SheetEngine(back).value(back.tab, 1, 0), '007');
      expect(back.tab.style(0, 1).format, 'percent');
      expect(back.tab.style(0, 1).bold, isTrue);
      expect(back.tab.merges.single.label, 'A5:B6');
    });
    test('PowerPoint round-trip', () {
      final deck = DeckContent(themeId: 'midnight');
      deck.slides.add(SlideLayout.content.build(deck.theme, title: 'Plan', body: 'One\nTwo')..notes = 'Say hello');
      final back = importPptx(exportPptx(deck, (_) => null, {})).content;
      expect(back.slides.length, 2);
      expect(back.slides[1].notes, 'Say hello');
      final body = back.slides[1].elements.last;
      expect(body.text, 'One\nTwo');
      expect(body.bullets, isTrue);
      expect(body.x, closeTo(56, 0.1));
    });
    test('CSV handles quotes and does not run formulas', () {
      expect(parseCsv('a,"b, ""c""",d\r\n1,2,3'), [['a', 'b, "c"', 'd'], ['1', '2', '3']]);
      expect(sheetFromCsv('=1+1').tab.cell(0, 0)!.isFormula, isFalse);
    });
    test('Markdown to blocks and back', () {
      final blocks = blocksFromMarkdown('# T\n\nHi **you**\n\n- [x] done\n- item\n\n| A | B |\n| --- | --- |\n| 1 | 2 |');
      expect(blocks.map((b) => b.type), [BlockType.h1, BlockType.paragraph, BlockType.check, BlockType.bullet, BlockType.table]);
      expect(blocksToMarkdown(DocContent(blocks: blocks)), contains('Hi **you**'));
    });
    test('PDF has one page per picture', () {
      final page = PdfPage(100, 100, 1, 1, Uint8List.fromList([1, 2, 3, 255]));
      expect(latin1.decode(buildPdf([page, page])), contains('/Count 2'));
    });
  });

  test('templates open and calculate without errors', () {
    for (final t in templates) {
      final json = jsonDecode(jsonEncode(t.build())) as Map<String, dynamic>;
      switch (t.kind) {
        case FileKind.document:
          expect(DocContent.fromJson(json).blocks, isNotEmpty);
        case FileKind.presentation:
          expect(DeckContent.fromJson(json).slides, isNotEmpty);
        case FileKind.spreadsheet:
          final book = SheetContent.fromJson(json);
          final engine = SheetEngine(book);
          for (final tab in book.tabs) {
            for (final k in tab.cells.keys) {
              final p = CellPos.fromKey(k);
              expect(engine.value(tab, p.row, p.col), isNot(isA<FormulaError>()), reason: '${t.name} ${CellRange.between(p, p).label}');
            }
          }
      }
    }
  });

  test('store saves, reopens, trashes and restores a backup', () async {
    final dir = await Directory.systemTemp.createTemp('store');
    addTearDown(() => dir.delete(recursive: true));
    final store = await WorkspaceStore.open(Directory('${dir.path}/a'));
    final f = await store.createBlank(FileKind.document);
    await store.save(f, DocContent(blocks: [DocBlock.text('Quarterly plan')]).toJson());
    await store.saveIndex();
    final again = await WorkspaceStore.open(Directory('${dir.path}/a'));
    expect(again.search('quarterly').single.id, f.id);
    final other = await WorkspaceStore.open(Directory('${dir.path}/b'));
    expect(await other.restoreBackup(await again.backup()), (restored: 1, apart: 0));
    expect(DocContent.fromJson(await other.load(other.files.single)).plainText, 'Quarterly plan');
    await again.trash(again.files.single);
    expect(again.recent, isEmpty);
    expect(again.trashed.length, 1);
  });
}
