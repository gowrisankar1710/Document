import 'dart:io';

import 'package:document/core/autofill.dart';
import 'package:document/core/formula.dart';
import 'package:document/core/models.dart';
import 'package:document/core/store.dart';
import 'package:document/core/xlsx.dart';
import 'package:document/editors/sheet_editor.dart';
import 'package:document/ui/kit.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

final _desktop = TargetPlatformVariant.only(TargetPlatform.macOS);

/// Centre of a cell at the default sizes.
Offset cellAt(WidgetTester t, String a1) {
  final p = CellRange.parse(a1)!;
  return grid(t) + Offset(44 + p.left * 100 + 50, 28 + p.top * 28 + 14);
}

Offset grid(WidgetTester t) => t.getTopLeft(find.byWidgetPredicate((w) => w is CustomPaint && '${w.painter.runtimeType}' == '_GridPainter'));

Future<SheetContent> open(WidgetTester t, [Map<String, String> cells = const {}]) async {
  t.view.physicalSize = const Size(1200, 900);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  var clip = '';
  t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'Clipboard.setData') clip = (call.arguments as Map)['text'] as String;
    if (call.method == 'Clipboard.getData') return {'text': clip};
    return null;
  });
  final book = SheetContent();
  cells.forEach((k, v) {
    final p = CellRange.parse(k)!;
    book.tab.setRaw(p.top, p.left, v);
  });
  late WorkspaceStore store;
  late FileMeta file;
  await t.runAsync(() async {
    final dir = await Directory.systemTemp.createTemp('sheet');
    addTearDown(() => dir.deleteSync(recursive: true));
    store = await WorkspaceStore.open(dir);
    file = await store.createBlank(FileKind.spreadsheet);
  });
  await t.pumpWidget(StoreScope(
    store: store,
    child: MaterialApp(theme: Brand.theme(Brightness.light), home: SheetEditor(store: store, file: file, content: book)),
  ));
  await t.pumpAndSettle();
  return book;
}

/// Lets delayed saves finish.
Future<void> finish(WidgetTester t) async {
  await t.pump(const Duration(seconds: 1));
  await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
  await t.pump();
}

Future<void> click(WidgetTester t, Offset at, {int buttons = kPrimaryMouseButton}) async {
  final g = await t.startGesture(at, kind: PointerDeviceKind.mouse, buttons: buttons);
  await g.up();
  await t.pump(const Duration(milliseconds: 500));
}

Future<void> drag(WidgetTester t, Offset from, Offset to) async {
  final g = await t.startGesture(from, kind: PointerDeviceKind.mouse);
  await t.pump();
  for (var i = 1; i <= 5; i++) {
    await g.moveTo(Offset.lerp(from, to, i / 5)!);
    await t.pump();
  }
  await g.up();
  await t.pump(const Duration(milliseconds: 500));
}

/// Presses the keys of [text] one by one. The rest of a value goes through the
/// text field once it has the focus, as it does on a real keyboard.
Future<void> type(WidgetTester t, String text) async {
  await t.sendKeyEvent(LogicalKeyboardKey.keyA, character: text[0]);
  await t.pump();
  await t.pump();
  final field = find.byKey(const ValueKey('cell editor'));
  expect(field, findsOneWidget);
  expect(t.widget<TextField>(field).focusNode!.hasFocus, isTrue);
  if (text.length > 1) await t.enterText(field, text);
  await t.pump();
}

Future<void> key(WidgetTester t, LogicalKeyboardKey k, {bool cmd = false, bool shift = false, bool alt = false}) async {
  if (cmd) await t.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
  if (shift) await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  if (alt) await t.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
  await t.sendKeyEvent(k);
  if (alt) await t.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
  if (shift) await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  if (cmd) await t.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
  await t.pump();
  await t.pump();
}

String at(SheetContent b, String a1) {
  final p = CellRange.parse(a1)!;
  return b.tab.raw(p.top, p.left);
}

Finder selected(String label) => find.descendant(of: find.byTooltip('Go to cell'), matching: find.text(label));

void main() {
  group('keyboard', () {
    testWidgets('typing, Tab and Enter fill a table without the mouse', (t) async {
      final b = await open(t);
      await type(t, 'Name');
      await key(t, LogicalKeyboardKey.tab);
      expect(selected('B1'), findsOneWidget);
      await type(t, 'Price');
      await key(t, LogicalKeyboardKey.tab);
      await type(t, 'Qty');
      await key(t, LogicalKeyboardKey.enter);
      expect(selected('A2'), findsOneWidget);
      await type(t, 'Pen');
      await key(t, LogicalKeyboardKey.arrowRight);
      expect(selected('B2'), findsOneWidget);
      expect([at(b, 'A1'), at(b, 'B1'), at(b, 'C1'), at(b, 'A2')], ['Name', 'Price', 'Qty', 'Pen']);
      await key(t, LogicalKeyboardKey.tab, shift: true);
      expect(selected('A2'), findsOneWidget);
      await finish(t);
    }, variant: _desktop);

    testWidgets('fast keys are kept before the field has the focus', (t) async {
      final b = await open(t);
      for (final (k, c) in [(LogicalKeyboardKey.keyC, 'c'), (LogicalKeyboardKey.keyA, 'a'), (LogicalKeyboardKey.keyT, 't')]) {
        await t.sendKeyEvent(k, character: c);
      }
      await t.pump();
      await key(t, LogicalKeyboardKey.enter);
      expect(at(b, 'A1'), 'cat');
      await finish(t);
    }, variant: _desktop);

    testWidgets('one click then typing replaces, Escape cancels, F2 edits', (t) async {
      final b = await open(t, {'B2': 'old'});
      await click(t, cellAt(t, 'B2'));
      await type(t, 'new');
      await key(t, LogicalKeyboardKey.escape);
      expect(at(b, 'B2'), 'old');
      await key(t, LogicalKeyboardKey.f2);
      final field = t.widget<TextField>(find.byKey(const ValueKey('cell editor')));
      expect(field.controller!.text, 'old');
      expect(field.controller!.selection, const TextSelection.collapsed(offset: 3));
      await key(t, LogicalKeyboardKey.escape);
      await type(t, 'new');
      await click(t, cellAt(t, 'D4'));
      expect(at(b, 'B2'), 'new');
      expect(selected('D4'), findsOneWidget);
      await key(t, LogicalKeyboardKey.arrowUp);
      expect(selected('D3'), findsOneWidget);
      await finish(t);
    }, variant: _desktop);

    testWidgets('double click edits', (t) async {
      await open(t, {'B2': 'old'});
      for (var i = 0; i < 2; i++) {
        final g = await t.startGesture(cellAt(t, 'B2'), kind: PointerDeviceKind.mouse);
        await g.up();
        await t.pump(const Duration(milliseconds: 50));
      }
      await t.pump();
      expect(find.byKey(const ValueKey('cell editor')), findsOneWidget);
      await finish(t);
    }, variant: _desktop);

    testWidgets('extends, jumps, clears, undoes and redoes', (t) async {
      final b = await open(t, {'A1': '1', 'A2': '2', 'A3': '3'});
      await key(t, LogicalKeyboardKey.arrowDown, shift: true, cmd: true);
      expect(selected('A1:A3'), findsOneWidget);
      await key(t, LogicalKeyboardKey.enter);
      expect(selected('A1:A3'), findsOneWidget);
      await type(t, '9');
      await key(t, LogicalKeyboardKey.enter);
      expect(at(b, 'A2'), '9');
      await key(t, LogicalKeyboardKey.delete);
      expect(at(b, 'A1') + at(b, 'A2') + at(b, 'A3'), '');
      await key(t, LogicalKeyboardKey.keyZ, cmd: true);
      final now = t.state(find.byType(SheetEditor)) as dynamic;
      expect(now.book.tab.raw(1, 0), '9');
      await key(t, LogicalKeyboardKey.keyZ, cmd: true);
      expect(now.book.tab.raw(1, 0), '2');
      await key(t, LogicalKeyboardKey.keyZ, cmd: true, shift: true);
      expect(now.book.tab.raw(1, 0), '9');
      await finish(t);
    }, variant: _desktop);

    testWidgets('arrow keys and dragging point at cells in a formula', (t) async {
      final b = await open(t, {'A1': '1', 'A2': '2', 'A3': '3'});
      await click(t, cellAt(t, 'A4'));
      await type(t, '=');
      await key(t, LogicalKeyboardKey.arrowUp);
      await key(t, LogicalKeyboardKey.f4);
      await key(t, LogicalKeyboardKey.enter);
      expect(at(b, 'A4'), r'=$A$3');
      await click(t, cellAt(t, 'B1'));
      await type(t, '=SUM(');
      await drag(t, cellAt(t, 'A1'), cellAt(t, 'A3'));
      await key(t, LogicalKeyboardKey.enter);
      expect(at(b, 'B1'), '=SUM(A1:A3)');
      await finish(t);
    }, variant: _desktop);
  });

  group('mouse', () {
    testWidgets('dragging the fill handle continues serial numbers', (t) async {
      final b = await open(t, {'A1': 'S.No', 'A2': '1'});
      await click(t, cellAt(t, 'A2'));
      await drag(t, t.getCenter(find.byKey(const ValueKey('fill handle'))), cellAt(t, 'A7'));
      expect([for (var r = 2; r <= 7; r++) at(b, 'A$r')], ['1', '2', '3', '4', '5', '6']);
      expect(at(b, 'A8'), '');
      expect(selected('A2:A7'), findsOneWidget);
      await finish(t);
    }, variant: _desktop);

    testWidgets('double clicking the fill handle fills beside data', (t) async {
      final b = await open(t, {'A1': '1', 'B1': 'a', 'B2': 'b', 'B3': 'c'});
      await click(t, cellAt(t, 'A1'));
      final h = t.getCenter(find.byKey(const ValueKey('fill handle')));
      for (var i = 0; i < 2; i++) {
        final g = await t.startGesture(h, kind: PointerDeviceKind.mouse);
        await g.up();
        await t.pump(const Duration(milliseconds: 60));
      }
      await t.pump(const Duration(milliseconds: 500));
      expect([at(b, 'A2'), at(b, 'A3'), at(b, 'A4')], ['2', '3', '']);
      await finish(t);
    }, variant: _desktop);

    testWidgets('right click copies, pastes, inserts and deletes', (t) async {
      final b = await open(t, {'A1': '5', 'B1': '=A1*2'});
      Future<void> pick(String cell, String item) async {
        await click(t, cellAt(t, cell), buttons: kSecondaryMouseButton);
        await t.pumpAndSettle();
        await t.tap(find.text(item), kind: PointerDeviceKind.mouse);
        await t.pumpAndSettle();
      }

      await pick('B1', 'Copy');
      await pick('B2', 'Paste');
      expect(at(b, 'B2'), '=A2*2');
      await pick('A1', 'Insert row above');
      expect([at(b, 'A1'), at(b, 'A2'), at(b, 'B2')], ['', '5', '=A2*2']);
      await pick('A1', 'Delete row');
      expect(at(b, 'A1'), '5');
      await pick('A1', 'Insert column before');
      expect(at(b, 'C1'), '=B1*2');
      await pick('B1', 'Cut');
      expect(at(b, 'B1'), '5');
      await pick('E5', 'Paste');
      expect([at(b, 'B1'), at(b, 'E5'), at(b, 'C1')], ['', '5', '=E5*2']);
      await pick('E5', 'Clear contents');
      expect(at(b, 'E5'), '');
      // The keyboard still works after a menu closes.
      await type(t, 'ok');
      await key(t, LogicalKeyboardKey.tab);
      expect(at(b, 'E5'), 'ok');
      await finish(t);
    }, variant: _desktop);

    testWidgets('drags select, resize and move', (t) async {
      final b = await open(t, {'A1': 'x', 'C1': '=A1'});
      await drag(t, cellAt(t, 'B2'), cellAt(t, 'D5'));
      expect(selected('B2:D5'), findsOneWidget);
      final o = grid(t);
      await click(t, cellAt(t, 'A1'));
      // Double clicks are timed with the real clock.
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 400)));
      // Take the top half of the left edge of A1's outline.
      await drag(t, o + const Offset(45, 38), o + const Offset(45, 28 + 28 * 3 + 10));
      expect([at(b, 'A1'), at(b, 'A4'), at(b, 'C1')], ['', 'x', '=A4']);
      await drag(t, o + const Offset(144, 10), o + const Offset(194, 10));
      expect(b.tab.widthOf(0), 150);
      await drag(t, o + const Offset(200, 10), o + const Offset(320, 10));
      expect(selected('B1:C200'), findsOneWidget);
      await finish(t);
    }, variant: _desktop);

    testWidgets('header menu hides and shows columns', (t) async {
      final b = await open(t, {'A1': 'x'});
      final o = grid(t);
      await click(t, o + const Offset(194, 10), buttons: kSecondaryMouseButton);
      await t.pumpAndSettle();
      await t.tap(find.text('Hide columns'));
      await t.pumpAndSettle();
      expect(b.tab.hiddenCols, {1});
      await click(t, o + const Offset(94, 10), buttons: kSecondaryMouseButton);
      await t.pumpAndSettle();
      await t.tap(find.text('Unhide columns'));
      await t.pumpAndSettle();
      expect(b.tab.hiddenCols, isEmpty);
      await finish(t);
    }, variant: _desktop);
  });

  testWidgets('touch: second tap edits, long press opens the menu', (t) async {
    final b = await open(t, {'B2': 'old'});
    await t.tapAt(cellAt(t, 'B2'));
    await t.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const ValueKey('cell editor')), findsNothing);
    await t.tapAt(cellAt(t, 'B2'));
    await t.pump();
    await t.pump();
    await t.enterText(find.byKey(const ValueKey('cell editor')), 'new');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await t.pump();
    expect(at(b, 'B2'), 'new');
    expect(selected('B3'), findsOneWidget);
    await t.tap(find.byTooltip('Cancel'));
    await t.pump();
    await t.longPressAt(cellAt(t, 'B2'));
    await t.pumpAndSettle();
    expect(find.text('Copy'), findsOneWidget);
    await finish(t);
  });

  group('autofill', () {
    List<String> fill(List<String> from, int count) {
      final f = AutoFill.series([for (final s in from) Cell(s)]);
      return f == null ? [] : [for (var i = 0; i < count; i++) f(from.length + i)];
    }

    test('patterns', () {
      expect(fill(['1'], 3), ['2', '3', '4']);
      expect(fill(['2', '4'], 2), ['6', '8']);
      expect(fill(['0.1', '0.2'], 2), ['0.3', '0.4']);
      expect(fill(['9.5'], 2), ['9.5', '9.5']);
      expect(fill(['₹100'], 1), ['₹100']);
      expect(fill(['Mon'], 7).last, 'Mon');
      expect(fill(['JANUARY'], 1), ['FEBRUARY']);
      expect(fill(['Item 9'], 2), ['Item 10', 'Item 11']);
      expect(fill(['007'], 1), ['008']);
      expect(fill(['Q3'], 3), ['Q4', 'Q1', 'Q2']);
      expect(fill(['2026-12-31'], 1), ['2027-01-01']);
      expect(fill(['31/01/2026', '28/02/2026'], 1), ['28/03/2026']);
      expect(fill(['2026-01-31', '2026-03-31'], 1), ['2026-05-31']);
      expect(fill(['Apple'], 1), isEmpty);
      expect(fill(['=A1'], 1), isEmpty);
    });

    test('fills upwards, across, by formula and around hidden rows', () {
      final t = SheetContent().tab
        ..setRaw(4, 0, '5')
        ..setRaw(0, 2, '=A1')
        ..hiddenRows.add(6);
      AutoFill.apply(t, const CellRange(4, 0, 4, 0), const CellRange(2, 0, 4, 0));
      expect([t.raw(3, 0), t.raw(2, 0)], ['4', '3']);
      AutoFill.apply(t, const CellRange(4, 0, 4, 0), const CellRange(4, 0, 7, 0));
      expect([t.raw(5, 0), t.raw(6, 0), t.raw(7, 0)], ['6', '', '7']);
      AutoFill.apply(t, const CellRange(0, 2, 0, 2), const CellRange(0, 2, 0, 3));
      expect(t.raw(0, 3), '=B1');
    });
  });

  test('moving cells keeps formulas pointing at them', () {
    final b = SheetContent();
    b.tab
      ..setRaw(0, 0, '1')
      ..setRaw(1, 0, '2')
      ..setRaw(0, 1, r'=SUM(A1:A2)+$A$1+A3');
    SheetOps.move(b, b.tab, const CellRange(0, 0, 1, 0), 4, 3);
    expect(b.tab.raw(0, 1), r'=SUM(D5:D6)+$D$5+A3');
    expect([b.tab.raw(4, 3), b.tab.raw(0, 0)], ['1', '']);
  });

  test('hidden columns survive saving and Excel', () {
    final b = SheetContent()
      ..tab.setRaw(0, 0, 'x')
      ..tab.hiddenCols.add(2);
    expect(SheetContent.fromJson(b.toJson()).tab.hiddenCols, {2});
    expect(importXlsx(exportXlsx(b)).content.tab.hiddenCols, {2});
  });
}
