import 'dart:io';
import 'dart:ui' as ui;

import 'package:document/core/models.dart';
import 'package:document/core/store.dart';
import 'package:document/editors/doc_editor.dart';
import 'package:document/editors/slide_editor.dart';
import 'package:document/ui/from_sheet.dart';
import 'package:document/ui/kit.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'editor_harness.dart';

final _desktop = TargetPlatformVariant.only(TargetPlatform.macOS);

SheetContent sales([String april = '40']) {
  final t = SheetTab('Data');
  final rows = [
    ['Month', 'Sales', 'Twice'],
    ['March', '30', '=B2*2'],
    ['April', april, '=B3*2'],
  ];
  for (final (r, row) in rows.indexed) {
    for (final (c, v) in row.indexed) {
      t.put(r, c, Cell(v, CellStyle(bold: r == 0)));
    }
  }
  t.charts.add(SheetChart(id: 'c1', type: ChartType.column, title: 'By month', range: const CellRange(0, 0, 2, 1)));
  return SheetContent(tabs: [SheetTab('Empty'), t], active: 1);
}

late WorkspaceStore store;
late FileMeta sheet;

/// Lets file reads and picture drawing, which use the real clock, finish.
Future<void> work(WidgetTester t) async {
  // Every step of a read or write needs a turn of its own.
  for (var i = 0; i < 40; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
    await t.pump(const Duration(milliseconds: 20));
  }
}

Future<void> start(WidgetTester t, FileKind kind, Widget Function(WorkspaceStore, FileMeta) build) async {
  await openEditor(t, kind, (s, f) {
    store = s;
    return build(s, f);
  });
  await t.runAsync(() async => sheet = await store.create(FileKind.spreadsheet, 'Sales', sales().toJson()));
  await t.pump();
}

Future<void> tapText(WidgetTester t, String s) async {
  await t.tap(find.text(s).last);
  await work(t);
}

Future<void> openPicker(WidgetTester t) async {
  await t.tap(find.byTooltip('Insert'));
  await t.pumpAndSettle();
  await tapText(t, 'From spreadsheet');
  await tapText(t, 'Sales');
  expect(find.byType(SheetPickPage), findsOneWidget);
}

/// Runs a store job. It may queue behind an autosave that needs pumping, so
/// waiting for it inside runAsync could block for ever.
Future<T> job<T>(WidgetTester t, Future<T> Function() f) async {
  T? out;
  f().then((v) => out = v);
  await work(t);
  return out as T;
}

Future<void> change(WidgetTester t, SheetContent c) => job(t, () => store.save(sheet, c.toJson()));

DocContent doc(WidgetTester t) => (t.state(find.byType(DocEditor)) as dynamic).doc as DocContent;
DeckContent deck(WidgetTester t) => (t.state(find.byType(SlideEditor)) as dynamic).deck as DeckContent;
Future<void> openDoc(WidgetTester t) =>
    start(t, FileKind.document, (s, f) => DocEditor(store: s, file: f, content: DocContent(blocks: [DocBlock.text('Report')])));
Future<void> openDeck(WidgetTester t) => start(t, FileKind.presentation, (s, f) => SlideEditor(store: s, file: f, content: DeckContent(slides: [Slide()])));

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
  testWidgets('document: whole sheet goes in as a table and updates', (t) async {
    await openDoc(t);
    await openPicker(t);
    await shot(t, 'picker');
    await tapText(t, 'Insert');
    DocBlock table() => doc(t).blocks.firstWhere((b) => b.type == BlockType.table);
    expect(table().plain, 'Month\tSales\tTwice\nMarch\t30\t60\nApril\t40\t80');
    expect(table().rows!.first.first.runs.single.attrs.bold, isTrue);
    expect(find.text('From Sales, Data'), findsOneWidget);
    await shot(t, 'document');
    await finish(t);

    await tapText(t, 'Update');
    expect(find.text('Already up to date'), findsOneWidget);
    // A changed value and a new row both come through.
    await change(t, sales('50')..tab.put(3, 0, const Cell('May')));
    await tapText(t, 'Update');
    expect(table().plain, 'Month\tSales\tTwice\nMarch\t30\t60\nApril\t50\t100\nMay\t\t');
    expect(find.text('100'), findsOneWidget);
    await t.tap(find.byTooltip('Undo'));
    await work(t);
    expect(table().plain, contains('April\t40\t80'));
    expect(table().link!.file, sheet.id);
    await finish(t);
    // The link is stored with the file.
    final saved = await job(t, () => store.load(store.files.firstWhere((f) => f.kind == FileKind.document)));
    expect(DocContent.fromJson(saved).blocks.firstWhere((b) => b.type == BlockType.table).link!.tab, 'Data');
  }, variant: _desktop);

  testWidgets('document: dragged cells, and the menu of a linked table', (t) async {
    await openDoc(t);
    await openPicker(t);
    final o = t.getTopLeft(find.byKey(const ValueKey('cells')));
    // Past the headings, B1 starts at 144 and rows are 28 high.
    await dragMouse(t, o + const Offset(60, 40), o + const Offset(180, 65));
    expect(find.text('A1:B2'), findsOneWidget);
    await tapText(t, 'Insert');
    DocBlock table() => doc(t).blocks.firstWhere((b) => b.link != null || b.type == BlockType.table);
    expect(table().plain, 'Month\tSales\nMarch\t30');
    await pickMenu(t, t.getCenter(find.text('March')), 'Disconnect from spreadsheet');
    expect(table().link, isNull);
    expect(find.textContaining('From Sales'), findsNothing);
    await finish(t);
  }, variant: _desktop);

  testWidgets('document: a chart goes in as a picture and is redrawn', (t) async {
    await openDoc(t);
    await openPicker(t);
    await t.tap(find.byKey(const ValueKey('chart c1')));
    await t.pump();
    await shot(t, 'picker-chart');
    await tapText(t, 'Insert');
    DocBlock pic() => doc(t).blocks.firstWhere((b) => b.type == BlockType.image);
    final first = pic().asset!;
    expect(store.asset(store.files.firstWhere((f) => f.kind == FileKind.document).id, first), isNotNull);
    await shot(t, 'document-chart');
    await tapText(t, 'Update');
    expect(pic().asset, first);
    await change(t, sales('90'));
    await tapText(t, 'Update');
    expect(pic().asset, isNot(first));
    await finish(t);
  }, variant: _desktop);

  testWidgets('problems are explained and leave the table alone', (t) async {
    await openDoc(t);
    await openPicker(t);
    await tapText(t, 'Empty');
    expect(find.text('There is nothing in these cells yet.'), findsOneWidget);
    expect(t.widget<FilledButton>(find.byType(FilledButton)).onPressed, isNull);
    await tapText(t, 'Data');
    await t.enterText(find.byType(TextField), 'nope');
    await t.pump();
    expect(t.widget<FilledButton>(find.byType(FilledButton)).onPressed, isNull);
    await tapText(t, 'Whole sheet');
    await tapText(t, 'Insert');
    final before = doc(t).blocks.firstWhere((b) => b.type == BlockType.table).plain;
    await change(t, sales()..tab.name = 'Renamed');
    await tapText(t, 'Update');
    expect(find.text('Sales no longer has a sheet named Data.'), findsOneWidget);
    expect(doc(t).blocks.firstWhere((b) => b.type == BlockType.table).plain, before);
    // The offered action picks the cells again in the same spreadsheet.
    await tapText(t, 'Choose again');
    await tapText(t, 'Use this');
    expect(doc(t).blocks.firstWhere((b) => b.type == BlockType.table).link!.tab, 'Renamed');
    await finish(t);
  }, variant: _desktop);

  testWidgets('slide: table goes in, updates and keeps its place', (t) async {
    await openDeck(t);
    await openPicker(t);
    await tapText(t, 'Insert');
    SlideElement e() => deck(t).slides.single.elements.single;
    expect(e().rows, [['Month', 'Sales', 'Twice'], ['March', '30', '60'], ['April', '40', '80']]);
    await shot(t, 'slide');
    final h = e().h;
    e().x = 50;
    await change(t, sales('50')..tab.put(3, 0, const Cell('May')));
    await tapText(t, 'Update from spreadsheet');
    expect(e().rows![2], ['April', '50', '100']);
    expect([e().x, e().h], [50, h * 4 / 3]);
    await finish(t);
  }, variant: _desktop);

  testWidgets('slide: chart stays a chart, with the look chosen on the slide', (t) async {
    await openDeck(t);
    await openPicker(t);
    await t.tap(find.byKey(const ValueKey('chart c1')));
    await t.pump();
    await tapText(t, 'Insert');
    SlideElement e() => deck(t).slides.single.elements.single;
    expect(e().chart!.series.single.values, [30, 40]);
    await shot(t, 'slide-chart');
    e().chart!.type = ChartType.line;
    await change(t, sales('90'));
    await t.tap(find.byTooltip('More'));
    await t.pumpAndSettle();
    await tapText(t, 'Update everything from spreadsheets');
    expect(e().chart!.series.single.values, [30, 90]);
    expect(e().chart!.type, ChartType.line);
    await finish(t);
  }, variant: _desktop);

  testWidgets('touch: two taps choose a range', (t) async {
    await openDoc(t);
    await openPicker(t);
    final o = t.getTopLeft(find.byKey(const ValueKey('cells')));
    await t.tapAt(o + const Offset(180, 65));
    await t.pump();
    await t.tapAt(o + const Offset(260, 95));
    await t.pump();
    expect(find.text('B2:C3'), findsOneWidget);
    await tapText(t, 'Insert');
    expect(doc(t).blocks.firstWhere((b) => b.type == BlockType.table).plain, '30\t60\n40\t80');
    await finish(t);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  test('limits count only visible cells with data', () async {
    final dir = await Directory.systemTemp.createTemp('link');
    addTearDown(() => dir.deleteSync(recursive: true));
    final s = await WorkspaceStore.open(dir);
    final c = sales();
    for (var r = 3; r < 60; r++) {
      c.tab.put(r, 0, Cell('$r'));
    }
    c.tab.hiddenCols.add(1);
    final f = await s.create(FileKind.spreadsheet, 'Long', c.toJson());
    final all = SheetLink(f.id, tab: 'Data');
    expect((await SheetReader(s).read(all, docTableLimit)).cells!.first.map((x) => x.text), ['Month', 'Twice']);
    await expectLater(SheetReader(s).read(all, slideTableLimit), throwsFormatException);
    final far = SheetLink(f.id, tab: 'Data', range: const CellRange(58, 0, 9999999, 0));
    expect((await SheetReader(s).read(far, slideTableLimit)).cells!.length, 2);
    await s.deleteForever(f);
    await expectLater(SheetReader(s).read(all, docTableLimit), throwsFormatException);
  });
}
