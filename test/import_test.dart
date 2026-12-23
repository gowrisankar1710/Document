import 'dart:convert';
import 'dart:typed_data';

import 'package:document/core/docx.dart';
import 'package:document/core/formula.dart';
import 'package:document/core/models.dart';
import 'package:document/core/pptx.dart';
import 'package:document/core/store.dart';
import 'package:document/core/xlsx.dart';
import 'package:document/editors/doc_editor.dart';
import 'package:document/editors/sheet_editor.dart';
import 'package:document/editors/slide_editor.dart';
import 'package:document/ui/actions.dart';
import 'package:document/ui/kit.dart';
import 'package:document/ui/shell.dart';
import 'package:flutter_test/flutter_test.dart';

import 'editor_harness.dart';

final _desktop = TargetPlatformVariant.only(TargetPlatform.macOS);
final _png = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==');

Uint8List? _picture(String _) => _png;

late WorkspaceStore store;
late FileMeta file;
List<String> asked = const [];

void choose(String name, Uint8List bytes) {
  final before = chooseImportFile;
  addTearDown(() => chooseImportFile = before);
  chooseImportFile = (e) async {
    asked = e;
    return (name: name, bytes: bytes);
  };
}

Future<void> work(WidgetTester t) async {
  for (var i = 0; i < 50; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
    await t.pump(const Duration(milliseconds: 20));
  }
}

Future<void> open(WidgetTester t, FileKind kind, Widget Function(WorkspaceStore, FileMeta) build) => openEditor(t, kind, (s, f) {
      store = s;
      file = f;
      return build(s, f);
    });

Future<void> more(WidgetTester t, String item) async {
  await t.tap(find.byTooltip('More'));
  await t.pumpAndSettle();
  await t.tap(find.text(item));
  await work(t);
}

void main() {
  testWidgets('Word goes into the open document, with its pictures', (t) async {
    choose('Report.docx', DocxExporter(DocContent(blocks: [DocBlock.text('Report', BlockType.h1), DocBlock(type: BlockType.image, asset: 'a1.png'), DocBlock.text('End')]), _picture).build());
    await open(t, FileKind.document, (s, f) => DocEditor(store: s, file: f, content: DocContent(blocks: [DocBlock.text('First'), DocBlock.text('Last')])));
    DocContent doc() => (t.state(find.byType(DocEditor)) as dynamic).doc as DocContent;
    await more(t, 'Import a Word document here');
    expect(asked, contains('docx'));
    expect(asked, isNot(contains('xlsx')));
    final all = doc().blocks;
    expect(all.first.plain, 'First');
    expect(all.last.plain, 'Last');
    expect(all.map((b) => b.plain), containsAllInOrder(['Report', 'End']));
    final pic = all.firstWhere((b) => b.type == BlockType.image);
    expect(store.asset(file.id, pic.asset!), _png);
    await t.tap(find.byTooltip('Undo'));
    await work(t);
    expect(doc().blocks.map((b) => b.plain), ['First', 'Last']);
    await finish(t);
  }, variant: _desktop);

  testWidgets('Word replaces a document that is still empty', (t) async {
    choose('Notes.txt', utf8.encode('One\nTwo'));
    await open(t, FileKind.document, (s, f) => DocEditor(store: s, file: f, content: DocContent()));
    await more(t, 'Import a Word document here');
    expect(((t.state(find.byType(DocEditor)) as dynamic).doc as DocContent).blocks.map((b) => b.plain), ['One', 'Two']);
    await finish(t);
  }, variant: _desktop);

  testWidgets('Excel sheets are added; clashing names and formulas follow', (t) async {
    final a = SheetTab('Data')..setRaw(0, 0, '21');
    final b = SheetTab('Sum')..setRaw(0, 0, '=Data!A1*2');
    choose('Book.xlsx', exportXlsx(SheetContent(tabs: [a, b])));
    await open(t, FileKind.spreadsheet, (s, f) => SheetEditor(store: s, file: f, content: SheetContent(tabs: [SheetTab('Data')..setRaw(0, 0, '1')])));
    SheetContent book() => (t.state(find.byType(SheetEditor)) as dynamic).book as SheetContent;
    await more(t, 'Import sheets from Excel');
    expect(book().tabs.map((x) => x.name), ['Data', 'Data 2', 'Sum']);
    expect(book().active, 1);
    expect(SheetEngine(book()).display(book().tabs[2], 0, 0), '42');
    await t.tap(find.byTooltip('Undo'));
    await work(t);
    expect(book().tabs.length, 1);
    await finish(t);
  }, variant: _desktop);

  testWidgets('PowerPoint slides go after the current one', (t) async {
    final deck = DeckContent()..slides.clear();
    deck.slides.addAll([SlideLayout.content.build(deck.theme, title: 'New A'), Slide(elements: [SlideElement(type: ElementType.image, x: 0, y: 0, w: 50, h: 50, asset: 'b1.png')])]);
    choose('Deck.pptx', exportPptx(deck, _picture, {}));
    await open(t, FileKind.presentation, (s, f) => SlideEditor(store: s, file: f, content: DeckContent(slides: [Slide(), Slide()])));
    DeckContent now() => (t.state(find.byType(SlideEditor)) as dynamic).deck as DeckContent;
    await more(t, 'Import slides from PowerPoint');
    expect(now().slides.length, 4);
    expect(now().slides[1].elements.first.text, 'New A');
    expect(store.asset(file.id, now().slides[2].elements.single.asset!), _png);
    await t.tap(find.byTooltip('Undo'));
    await work(t);
    expect(now().slides.length, 2);
    await finish(t);
  }, variant: _desktop);

  testWidgets('a wrong or damaged file is explained and changes nothing', (t) async {
    await open(t, FileKind.document, (s, f) => DocEditor(store: s, file: f, content: DocContent(blocks: [DocBlock.text('Mine')])));
    choose('Bad.docx', utf8.encode('not a zip'));
    await more(t, 'Import a Word document here');
    expect(find.byType(SnackBar), findsOneWidget);
    chooseImportFile = (_) async => throw Exception('no permission');
    await more(t, 'Import a Word document here');
    expect(find.text('The file could not be opened. Try again.'), findsOneWidget);
    expect(((t.state(find.byType(DocEditor)) as dynamic).doc as DocContent).plainText, 'Mine');
    await finish(t);
  }, variant: _desktop);

  test('a file is read by what it holds, not by its name', () {
    String? problem(String name, List<int> bytes) {
      try {
        WorkspaceStore.readImport(name, Uint8List.fromList(bytes));
        return null;
      } on FormatException catch (e) {
        return e.message;
      }
    }

    // A PDF that was saved with a Word name.
    expect(problem('Savedoc.docx', utf8.encode('%PDF-1.4\n%\u00e2\u00e3')), startsWith('This is a PDF file named .docx.'));
    expect(problem('Old.xlsx', [0xD0, 0xCF, 0x11, 0xE0, 0, 0]), contains('older Office file'));
    expect(problem('Half.pptx', [0x00, 0x01, 0x02]), contains('is named .pptx but is not a PowerPoint file'));
    // A file whose download did not finish is explained, not a crash.
    final whole = exportXlsx(SheetContent());
    final cut = [...whole.sublist(0, whole.length ~/ 2), ...whole.sublist(whole.length - 22)];
    expect(problem('Sales.xlsx', cut), contains('not downloaded completely'));
    // An Office file with the wrong name still opens as what it is.
    final word = DocxExporter(DocContent(blocks: [DocBlock.text('Hi')]), _picture).build();
    final r = WorkspaceStore.readImport('Renamed.xlsx', word);
    expect(r.kind, FileKind.document);
    expect(DocContent.fromJson(r.content).plainText, 'Hi');
    expect(WorkspaceStore.readImport('Deck.docx', exportPptx(DeckContent(), _picture, {})).kind, FileKind.presentation);
  });

  testWidgets('home imports each format as a new file', (t) async {
    await open(t, FileKind.document, (s, f) => const Shell());
    for (final (label, name, bytes, page) in [
      ('Import Word', 'W.docx', DocxExporter(DocContent(blocks: [DocBlock.text('Hi')]), _picture).build(), DocEditor),
      ('Import Excel', 'X.xlsx', exportXlsx(SheetContent()), SheetEditor),
      ('Import PowerPoint', 'P.pptx', exportPptx(DeckContent(), _picture, {}), SlideEditor),
    ]) {
      choose(name, bytes);
      await t.tap(find.text(label));
      // Reading the file takes real time, more on slower machines such as CI.
      for (var i = 0; i < 20 && find.byType(page).evaluate().isEmpty; i++) {
        await work(t);
      }
      expect(find.byType(page), findsOneWidget);
      expect(store.files.last.name, name.split('.').first);
      await t.pageBack();
      await work(t);
    }
    await t.tap(find.text('Import'));
    await t.pumpAndSettle();
    expect(find.textContaining('Excel spreadsheet (.xlsx'), findsOneWidget);
  }, variant: _desktop);
}
