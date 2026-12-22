import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:document/core/formula.dart';
import 'package:document/core/models.dart';
import 'package:document/core/ooxml.dart';
import 'package:document/core/rich_text.dart';
import 'package:document/core/store.dart';
import 'package:document/core/version_diff.dart';
import 'package:document/editors/doc_editor.dart';
import 'package:document/editors/sheet_editor.dart';
import 'package:document/ui/actions.dart';
import 'package:document/ui/history.dart';
import 'package:document/ui/kit.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'editor_harness.dart';

Map<String, dynamic> copy(Map<String, dynamic> j) => jsonDecode(jsonEncode(j)) as Map<String, dynamic>;

/// Each change as "kind place: -removed +added; details".
List<String> tell(VersionDiff d) => [
      for (final c in d.changes)
        [
          '${c.kind.name} ${c.place}',
          if (c.text.any((p) => p.kind != PartKind.same)) c.text.where((p) => p.kind != PartKind.same).map((p) => '${p.kind == PartKind.added ? '+' : '-'}${p.text}').join(' '),
          if (c.details.isNotEmpty) c.details.join(', '),
        ].join(': ')
    ];

List<String> docs(DocContent a, void Function(DocContent) change) {
  final b = DocContent.fromJson(copy(a.toJson()));
  change(b);
  return tell(VersionDiff.between(FileKind.document, copy(a.toJson()), copy(b.toJson())));
}

List<String> sheets(SheetContent a, void Function(SheetContent) change) {
  final b = SheetContent.fromJson(copy(a.toJson()));
  change(b);
  return tell(VersionDiff.between(FileKind.spreadsheet, copy(a.toJson()), copy(b.toJson())));
}

List<String> decks(DeckContent a, void Function(DeckContent) change) {
  final b = DeckContent.fromJson(copy(a.toJson()));
  change(b);
  return tell(VersionDiff.between(FileKind.presentation, copy(a.toJson()), copy(b.toJson())));
}

SheetContent table() {
  final t = SheetTab('Data');
  for (var r = 0; r < 6; r++) {
    t.setRaw(r, 0, 'Item $r');
    t.setRaw(r, 1, '${r * 10}');
    t.setRaw(r, 2, '=B${r + 1}*2');
  }
  t.setRaw(6, 1, '=SUM(B1:B6)');
  return SheetContent(tabs: [t]);
}

Future<WorkspaceStore> newStore() async {
  final dir = await Directory.systemTemp.createTemp('history');
  addTearDown(() => dir.deleteSync(recursive: true));
  return WorkspaceStore.open(dir);
}

Map<String, dynamic> text(String s, {String id = 'p1'}) => DocContent(blocks: [DocBlock(id: id, text: RichContent.plain(s))]).toJson();
Future<String> held(WorkspaceStore s, FileMeta f, FileVersion v) async => DocContent.fromJson(await s.versionContent(f, v)).plainText;

Future<void> work(WidgetTester t) async {
  for (var i = 0; i < 40; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
    await t.pump(const Duration(milliseconds: 20));
  }
}

Future<void> tapText(WidgetTester t, String s) async {
  await t.tap(find.text(s).last);
  await work(t);
}

Future<void> shot(WidgetTester t, String name) async {
  final dir = Platform.environment['SHOTS'];
  if (dir == null) return;
  final layer = t.binding.renderViews.first.debugLayer! as OffsetLayer;
  await t.runAsync(() async {
    final image = await layer.toImage(const Rect.fromLTWH(0, 0, 1200, 900));
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    await File('$dir/$name.png').writeAsBytes(png!.buffer.asUint8List());
  });
}

void main() {
  group('differences', () {
    test('words', () {
      final p = compareText('The quick brown fox', 'The slow brown fox jumps');
      expect(p.map((x) => '${x.kind.name}:${x.text}'), ['same:The ', 'removed:quick', 'added:slow', 'same: brown fox', 'added: jumps']);
      expect(compareText('a', 'a').single.kind, PartKind.same);
      expect(compareText('', 'x').single.kind, PartKind.added);
    });

    test('documents', () {
      final a = DocContent(blocks: [DocBlock.text('Plan', BlockType.h1), DocBlock.text('First point'), DocBlock.text('Second'), DocBlock.table([['A', 'B'], ['1', '2']])]);
      expect(docs(a, (_) {}), isEmpty);
      expect(docs(a, (d) => d.blocks[1].text = RichContent.plain('First good point')), ['changed Paragraph: +good ']);
      expect(docs(a, (d) => d.blocks.removeAt(2)), ['removed Paragraph: -Second']);
      expect(docs(a, (d) => d.blocks.insert(1, DocBlock.text('New'))), ['added Paragraph: +New']);
      expect(docs(a, (d) => d.blocks.insert(1, d.blocks.removeAt(2))), ['moved Paragraph: Moved']);
      expect(docs(a, (d) => d.blocks[2].text = RichContent([const TextRun('Second', TextAttrs(bold: true))])), ['changed Paragraph: Bold on']);
      expect(docs(a, (d) => d.blocks[2].type = BlockType.quote), ['changed Quote: Style: Normal text \u2192 Quote']);
      expect(docs(a, (d) => d.blocks[3].rows![1][1] = RichContent.plain('5')), ['changed Table, row 2, column 2: -2 +5']);
      expect(docs(a, (d) => d.blocks[3].rows!.add([RichContent.plain('3'), RichContent.plain('4')])), ['added Table, row 3: +3 | 4']);
      expect(docs(a, (d) => d.paper = 'A5'), ['changed Page setup: Paper: A4 \u2192 A5']);
    });

    test('spreadsheets', () {
      final a = table();
      expect(sheets(a, (_) {}), isEmpty);
      expect(sheets(a, (b) => b.tab.setRaw(1, 1, '99')), ['changed Data, B2: -10 +99']);
      expect(sheets(a, (b) => b.tab.setRaw(9, 4, 'x')), ['added Data, E10: +x']);
      expect(sheets(a, (b) {
        for (var c = 0; c < 3; c++) {
          b.tab.patchStyle(0, c, {'b': true});
        }
      }), ['changed Data, A1:C1: Bold on']);
      expect(sheets(a, (b) => b.tabs.add(SheetTab('More'))), ['added Sheet More: 0 filled cells']);
      expect(sheets(a, (b) => SheetOps.renameTab(b, b.tab, 'Sales')), ['changed Sheet name: -Data +Sales']);
    });

    test('an inserted or deleted row does not mark every cell below it', () {
      final a = table();
      expect(
          sheets(a, (b) {
            SheetOps.shift(b, b.tab, rows: true, at: 2, count: 1);
            b.tab.setRaw(2, 0, 'New');
          }),
          ['added Data, row 3: +New']);
      expect(sheets(a, (b) => SheetOps.shift(b, b.tab, rows: true, at: 3, count: -1)), ['removed Data, row 4: -Item 3 | 30 | =B4*2']);
      // A change beside the insertion is still found.
      final both = sheets(a, (b) {
        SheetOps.shift(b, b.tab, rows: true, at: 1, count: 1);
        b.tab.setRaw(1, 0, 'New');
        b.tab.setRaw(5, 1, '77');
      });
      expect(both, ['added Data, row 2: +New', 'changed Data, B6: -40 +77']);
      expect(
          sheets(a, (b) {
            SheetOps.shift(b, b.tab, rows: false, at: 1, count: 1);
            b.tab.setRaw(0, 1, 'Note');
          }),
          ['added Data, column B: +Note']);
    });

    test('presentations', () {
      final a = DeckContent();
      a.slides
        ..clear()
        ..addAll([SlideLayout.content.build(a.theme, title: 'Plan', body: 'One'), SlideLayout.blank.build(a.theme), SlideLayout.content.build(a.theme, title: 'End')]);
      expect(decks(a, (_) {}), isEmpty);
      expect(decks(a, (d) => d.slides[0].elements[1].text = 'One\nTwo'), ['changed Slide 1, add your points: +\nTwo']);
      expect(decks(a, (d) => d.slides[0].elements[0].x += 5), ['changed Slide 1, slide title: Moved']);
      expect(decks(a, (d) => d.slides.removeAt(2)), ['removed Slide 3: -End']);
      expect(decks(a, (d) => d.slides.insert(0, d.slides.removeAt(2))), ['moved Slide 1: Was slide 3']);
      expect(decks(a, (d) => d.applyTheme('midnight')), ['changed Theme: -Clean +Midnight']);
      expect(decks(a, (d) => d.slides[1].notes = 'Hi'), ['changed Slide 2, notes: +Hi']);
    });

    test('a large sheet is compared quickly', () {
      final t = SheetTab('Big');
      for (var r = 0; r < 5000; r++) {
        for (var c = 0; c < 8; c++) {
          t.setRaw(r, c, c == 7 ? '=A${r + 1}+1' : '${r * c}');
        }
      }
      final a = SheetContent(tabs: [t]);
      final w = Stopwatch()..start();
      final d = sheets(a, (b) {
        SheetOps.shift(b, b.tab, rows: true, at: 100, count: 1);
        b.tab.setRaw(4000, 1, 'x');
      });
      expect(d.length, 2);
      expect(w.elapsed.inSeconds, lessThan(8));
    });
  });

  group('store', () {
    test('records who changed what and when, and restores', () async {
      final s = await newStore();
      s.userName = 'Asha';
      final f = await s.create(FileKind.document, 'Notes', text('One'));
      await s.save(f, text('One two'));
      await s.save(f, text('One two three'));
      var h = await s.history(f);
      // Quick edits by one person are one version, apart from the creation.
      expect(h.map((v) => '${v.kind} ${v.by}'), ['edited Asha', 'created Asha']);
      expect(h.first.at.difference(DateTime.now()).inMinutes, 0);
      s.userName = 'Ravi';
      await s.save(f, text('Ravi was here'));
      // Saving without a change adds nothing.
      s.sealVersion(f);
      await s.save(f, text('Ravi was here'));
      h = await s.history(f);
      expect(h.map((v) => v.by), ['Ravi', 'Asha', 'Asha']);
      expect([for (final v in h) await held(s, f, v)], ['Ravi was here', 'One two three', 'One']);

      await s.labelVersion(f, 'Final');
      await s.save(f, text('After final'));
      await s.restoreVersion(f, h.last);
      h = await s.history(f);
      expect(h.map((v) => v.kind), ['restored', 'edited', 'edited', 'edited', 'created']);
      expect(h[2].label, 'Final');
      expect(await held(s, f, h[2]), 'Ravi was here');
      expect(DocContent.fromJson(await s.load(f)).plainText, 'One');

      await s.rename(f, 'Diary');
      // It is all still there after a restart.
      final again = await WorkspaceStore.open(s.root);
      final g = again.files.single;
      h = await again.history(g);
      expect(h.length, 6);
      expect([h[0].title, h[1].title], ['Diary', 'Notes']);
      expect(await held(again, g, h[4]), 'One two three');
    });

    test('a pause or a long stretch starts a new version', () async {
      final s = await newStore();
      final f = await s.create(FileKind.document, 'Notes', text('a'));
      await s.save(f, text('b'));
      final v = (await s.history(f)).first;
      v.at = v.at.subtract(const Duration(minutes: 3));
      await s.save(f, text('c'));
      expect((await s.history(f)).length, 3);
    });

    test('files made before there was a history keep their old content', () async {
      final s = await newStore();
      final f = await s.create(FileKind.document, 'Old', text('Before'));
      await s.saveIndex();
      Directory('${s.root.path}/files/${f.id}/history').deleteSync(recursive: true);
      final again = await WorkspaceStore.open(s.root);
      final g = again.files.single;
      final was = g.modified;
      await again.save(g, text('After'));
      final h = await again.history(g);
      expect(h.map((v) => v.kind), ['edited', 'start']);
      expect(h.last.at, was);
      expect(await held(again, g, h.last), 'Before');
    });

    test('switching sheets is not a change', () async {
      final s = await newStore();
      final book = SheetContent(tabs: [SheetTab('A'), SheetTab('B')]);
      final f = await s.create(FileKind.spreadsheet, 'Book', book.toJson());
      await s.save(f, (book..active = 1).toJson());
      expect((await s.history(f)).length, 1);
      expect((await s.load(f))['active'], 1);
    });

    test('backups carry the history and keep what is here', () async {
      final a = await newStore(), b = await newStore();
      a.userName = 'Asha';
      b.userName = 'Ravi';
      final f = await a.create(FileKind.document, 'Notes', text('One'));
      await a.save(f, text('Two'));
      expect(await b.restoreBackup(await a.backup()), (restored: 1, apart: 0));
      var g = b.files.single;
      expect([for (final v in await b.history(g)) await held(b, g, v)], ['Two', 'One']);
      // Nothing new: the same backup again changes nothing.
      expect(await b.restoreBackup(await a.backup()), (restored: 0, apart: 0));

      // Only one went on: the other takes it over, like a fast-forward.
      await a.save(f, text('Three'));
      expect(await b.restoreBackup(await a.backup()), (restored: 1, apart: 0));
      g = b.files.single;
      expect(DocContent.fromJson(await b.load(g)).plainText, 'Three');
      expect([for (final v in await b.history(g)) await held(b, g, v)], ['Three', 'Two', 'One']);

      // An older copy never replaces newer work.
      final old = await a.backup();
      await b.save(g, text('Ravi went on'));
      expect(await b.restoreBackup(old), (restored: 0, apart: 0));
      expect(DocContent.fromJson(await b.load(g)).plainText, 'Ravi went on');

      // Both went on: what is here stays, theirs is kept as a version.
      await a.save(f, text('Asha went on'));
      expect(await b.restoreBackup(await a.backup()), (restored: 0, apart: 1));
      g = b.files.single;
      expect(DocContent.fromJson(await b.load(g)).plainText, 'Ravi went on');
      var h = await b.history(g);
      expect([for (final v in h) await held(b, g, v)], ['Ravi went on', 'Asha went on', 'Three', 'Two', 'One']);
      expect(h.map((v) => v.apart), [false, true, false, false, false]);
      expect(h[1].by, 'Asha');
      expect(b.activity.first.text, contains('Asha also changed Notes'));
      // The same backup again does not add it twice.
      expect(await b.restoreBackup(await a.backup()), (restored: 0, apart: 0));
      expect((await b.history(g)).length, 5);

      // Ravi can take Asha's copy, and his own stays in the history.
      await b.restoreVersion(g, h[1]);
      h = await b.history(g);
      expect(DocContent.fromJson(await b.load(g)).plainText, 'Asha went on');
      expect(await held(b, g, h[1]), 'Ravi went on');

      // It is all still there after a restart.
      await b.saveIndex();
      final again = await WorkspaceStore.open(b.root);
      expect((await again.history(again.files.single)).where((v) => v.apart).length, 1);
    });

    test('a shared Word file keeps one history for everyone who edits it', () async {
      final a = await newStore(), b = await newStore();
      a
        ..userName = 'Asha'
        ..accountId = 'asha';
      b
        ..userName = 'Ravi'
        ..accountId = 'ravi';
      Future<Uint8List> word(WorkspaceStore s, FileMeta f) => exportFile(s, f, 'docx');
      final f = await a.create(FileKind.document, 'Plan', text('One'));
      a.sealVersion(f);
      await a.save(f, text('Two'));

      // Ravi imports it: the same file, with Asha's history.
      var g = await b.importFile('Plan.docx', await word(a, f));
      expect(g.id, f.id);
      expect((await b.history(g)).map((v) => v.by), ['Asha', 'Asha']);
      expect(b.lastImport, isNull);

      // Ravi edits and sends it back: Asha's file gets Ravi's version.
      await b.save(g, text('Two, by Ravi'));
      final back = await a.importFile('Plan.docx', await word(b, g));
      expect(back, same(a.byId(f.id)));
      expect(a.files.length, 1);
      expect(a.lastImport, 'Plan now has the changes by Ravi.');
      expect(DocContent.fromJson(await a.load(back)).plainText, 'Two, by Ravi');
      var h = await a.history(back);
      expect(h.map((v) => v.by), ['Ravi', 'Asha', 'Asha']);
      expect(h.first.account, 'ravi');

      // The same file again changes nothing.
      await a.importFile('Plan.docx', await word(b, b.byId(f.id)!));
      expect(a.lastImport, 'You already have every change in Plan.');
      expect((await a.history(back)).length, 3);

      // Both edit at once: neither overwrites the other.
      await a.save(back, text('Asha again'));
      g = b.byId(f.id)!;
      await b.save(g, text('Ravi again'));
      await a.importFile('Plan.docx', await word(b, g));
      expect(a.lastImport, 'Ravi also changed Plan. You kept yours; theirs is in version history.');
      expect(DocContent.fromJson(await a.load(back)).plainText, 'Asha again');
      h = await a.history(back);
      expect([for (final v in h) await held(a, back, v)], ['Asha again', 'Ravi again', 'Two, by Ravi', 'Two', 'One']);
      expect(h[1].apart, isTrue);
      expect(h[1].by, 'Ravi');
    });

    test('a shared Office file that was changed elsewhere is imported on its own', () async {
      final a = await newStore(), b = await newStore();
      final f = await a.create(FileKind.document, 'Plan', text('One'));
      final bytes = await exportFile(a, f, 'docx');
      // The Word file itself opens like any other.
      expect(DocContent.fromJson(WorkspaceStore.readImport('Plan.docx', bytes).content).plainText, 'One');
      // As if Word had saved it: the content no longer matches the history.
      final zip = ZipReader(bytes), out = ZipWriter();
      for (final n in zip.names) {
        final data = zip.read(n)!;
        out.addBytes(n, n == 'word/document.xml' ? utf8.encode(utf8.decode(data).replaceFirst('One', 'Uno')) : data);
      }
      final g = await b.importFile('Plan.docx', out.build());
      expect(g.id, isNot(f.id));
      expect(DocContent.fromJson(await b.load(g)).plainText, 'Uno');
      expect((await b.history(g)).length, 1);
    });

    test('an old version can be saved as a separate file', () async {
      final s = await newStore();
      s.userName = 'Asha';
      final f = await s.create(FileKind.document, 'Notes', text('One'));
      s.sealVersion(f);
      await s.save(f, text('Two'));
      final h = await s.history(f);
      final copy = await s.copyVersion(f, h.last);
      expect(copy.name, 'Notes (version by Asha)');
      expect(DocContent.fromJson(await s.load(copy)).plainText, 'One');
      expect(DocContent.fromJson(await s.load(f)).plainText, 'Two');
      expect((await s.history(f)).length, 2);
    });

    test('a damaged history does not stop saving', () async {
      final s = await newStore();
      final f = await s.create(FileKind.document, 'Notes', text('One'));
      await s.saveIndex();
      File('${s.root.path}/files/${f.id}/history/index.json').writeAsStringSync('{oops');
      final again = await WorkspaceStore.open(s.root);
      await again.save(again.files.single, text('Two'));
      expect(DocContent.fromJson(await again.load(again.files.single)).plainText, 'Two');
      expect((await again.history(again.files.single)).length, 2);
    });
  });

  testWidgets('history of an open document: list, differences, restore, undo', (t) async {
    late WorkspaceStore store;
    late FileMeta file;
    await openEditor(t, FileKind.document, (s, f) {
      store = s..userName = 'Asha';
      file = f;
      return DocEditor(store: s, file: f, content: DocContent(blocks: [DocBlock(id: 'p1', text: RichContent.plain('Hello world'))]));
    });
    await t.enterText(find.byType(TextField).first, 'Hello brave world');
    await finish(t);
    await work(t);
    await t.tap(find.byTooltip('More'));
    await t.pumpAndSettle();
    await tapText(t, 'Save a named version');
    await t.enterText(find.byType(TextField).last, 'Draft');
    await tapText(t, 'Save');
    await t.enterText(find.byType(TextField).first, 'Hello new world');
    await finish(t);
    await t.tap(find.byTooltip('More'));
    await t.pumpAndSettle();
    await tapText(t, 'Version history');
    expect(find.byType(HistoryPage), findsOneWidget);
    expect(find.text('Current'), findsOneWidget);
    expect(find.text('3 versions'), findsOneWidget);
    expect(find.textContaining('Asha, '), findsNWidgets(2));
    await work(t); // The summaries load after the list.
    expect(find.text('Paragraph changed'), findsOneWidget);
    await shot(t, 'history');
    await t.tap(find.text('Paragraph changed'));
    await work(t);
    expect(find.textContaining('brave', findRichText: true), findsOneWidget);
    await shot(t, 'version');
    await tapText(t, 'Full version');
    await shot(t, 'version-full');
    await t.pageBack();
    await work(t);
    await tapText(t, 'Draft');
    await tapText(t, 'Restore');
    await tapText(t, 'Restore');
    expect(find.byType(HistoryPage), findsNothing);
    DocContent doc() => (t.state(find.byType(DocEditor)) as dynamic).doc as DocContent;
    expect(doc().plainText, 'Hello brave world');
    await t.tap(find.byTooltip('Undo'));
    await work(t);
    expect(doc().plainText, 'Hello new world');
    List<FileVersion>? h;
    store.history(file).then((v) => h = v);
    await work(t);
    expect(h!.map((v) => v.kind), ['edited', 'restored', 'edited', 'edited', 'created']);
    await finish(t);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('history of an open spreadsheet restores cells', (t) async {
    await openEditor(t, FileKind.spreadsheet, (s, f) => SheetEditor(store: s, file: f, content: table()));
    SheetContent book() => (t.state(find.byType(SheetEditor)) as dynamic).book as SheetContent;
    await t.sendKeyEvent(LogicalKeyboardKey.digit7, character: '7');
    await t.pump();
    await press(t, LogicalKeyboardKey.enter);
    await finish(t);
    await work(t);
    expect(book().tab.raw(0, 0), '7');
    await t.tap(find.byTooltip('More'));
    await t.pumpAndSettle();
    await tapText(t, 'Version history');
    expect(find.text('Add name'), findsOneWidget);
    await tapText(t, 'Created');
    await tapText(t, 'Full version');
    await shot(t, 'sheet-full');
    await tapText(t, 'Changes');
    await tapText(t, 'Compare with the current version');
    expect(find.text('Data, A1', skipOffstage: false), findsNothing); // The blank file had no Data sheet.
    expect(find.text('Sheet Data'), findsOneWidget);
    await tapText(t, 'Restore');
    await tapText(t, 'Restore');
    expect(book().tab.name, isNot('Data'));
    await t.tap(find.byTooltip('Undo'));
    await work(t);
    expect(book().tab.raw(0, 0), '7');
    await finish(t);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
}
