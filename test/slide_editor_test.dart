import 'package:document/core/models.dart';
import 'package:document/editors/present.dart';
import 'package:document/editors/slide_editor.dart';
import 'package:document/ui/kit.dart';
import 'package:document/ui/render.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'editor_harness.dart';

final _desktop = TargetPlatformVariant.only(TargetPlatform.macOS);

SlideElement box(double x, double y, {String text = '', double w = 100, double h = 80}) =>
    SlideElement(type: ElementType.text, x: x, y: y, w: w, h: h, text: text);

Future<void> open(WidgetTester t, List<Slide> slides) =>
    openEditor(t, FileKind.presentation, (s, f) => SlideEditor(store: s, file: f, content: DeckContent(slides: slides)));

DeckContent deck(WidgetTester t) => (t.state(find.byType(SlideEditor)) as dynamic).deck as DeckContent;
List<SlideElement> items(WidgetTester t, [int slide = 0]) => deck(t).slides[slide].elements;

/// Screen position of a point on the 960 x 540 slide.
Offset on(WidgetTester t, double x, double y) {
  final r = t.getRect(find.byWidgetPredicate((w) => w is SlideView && w.placeholders));
  return r.topLeft + Offset(x, y) * (r.width / 960);
}

void main() {
  testWidgets('arrows nudge, Tab cycles, Delete removes, undo restores', (t) async {
    await open(t, [Slide(elements: [box(100, 100), box(400, 300)])]);
    await clickAt(t, on(t, 150, 140));
    await press(t, LogicalKeyboardKey.arrowRight);
    await press(t, LogicalKeyboardKey.arrowDown, shift: true);
    expect([items(t)[0].x, items(t)[0].y], [105, 101]);
    await finish(t);
    await press(t, LogicalKeyboardKey.tab);
    await press(t, LogicalKeyboardKey.delete);
    expect(items(t).single.x, 105);
    await press(t, LogicalKeyboardKey.keyZ, cmd: true);
    expect(items(t).length, 2);
    await finish(t);
  }, variant: _desktop);

  testWidgets('typing starts at once and keeps every letter', (t) async {
    await open(t, [Slide(elements: [box(100, 100, text: 'Hi')])]);
    await clickAt(t, on(t, 150, 140));
    await t.sendKeyEvent(LogicalKeyboardKey.digit1, character: '!');
    await t.sendKeyEvent(LogicalKeyboardKey.keyA, character: 'a');
    await t.pump();
    await t.pump();
    expect(items(t).single.text, 'Hi!a');
    final field = t.widget<TextField>(find.byType(TextField));
    expect(field.focusNode!.hasFocus, isTrue);
    await press(t, LogicalKeyboardKey.keyB, cmd: true);
    expect(items(t).single.bold, isTrue);
    await press(t, LogicalKeyboardKey.escape);
    expect(find.byType(TextField), findsNothing);
    await press(t, LogicalKeyboardKey.delete);
    expect(items(t), isEmpty);
    await finish(t);
  }, variant: _desktop);

  testWidgets('double click edits text', (t) async {
    await open(t, [Slide(elements: [box(100, 100, text: 'Hi')])]);
    await doubleClickAt(t, on(t, 150, 140));
    expect(find.byType(TextField), findsOneWidget);
    await finish(t);
  }, variant: _desktop);

  testWidgets('several items are selected, moved and aligned together', (t) async {
    await open(t, [Slide(elements: [box(100, 100), box(300, 200), box(700, 420)])]);
    await dragMouse(t, on(t, 50, 60), on(t, 420, 300));
    expect(find.text('2 items'), findsOneWidget);
    await dragMouse(t, on(t, 150, 140), on(t, 187, 173));
    expect([for (final e in items(t)) e.x.round()], [137, 337, 700]);
    expect([for (final e in items(t)) e.y.round()], [133, 233, 420]);
    await t.tap(find.byTooltip('Align left'));
    await t.pump();
    expect(items(t)[1].x, items(t)[0].x);
    await press(t, LogicalKeyboardKey.keyA, cmd: true);
    expect(find.text('3 items'), findsOneWidget);
    await press(t, LogicalKeyboardKey.escape);
    expect(find.text('3 items'), findsNothing);
    await finish(t);
  }, variant: _desktop);

  testWidgets('copy, cut, paste and duplicate, also between slides', (t) async {
    await open(t, [Slide(elements: [box(100, 100, text: 'A')]), Slide()]);
    await clickAt(t, on(t, 150, 140));
    await press(t, LogicalKeyboardKey.keyC, cmd: true);
    expect(clipboard, 'A');
    await press(t, LogicalKeyboardKey.keyV, cmd: true);
    expect([for (final e in items(t)) e.x], [100, 120]);
    await press(t, LogicalKeyboardKey.keyD, cmd: true);
    expect(items(t).length, 3);
    await press(t, LogicalKeyboardKey.keyX, cmd: true);
    expect(items(t).length, 2);
    await press(t, LogicalKeyboardKey.pageDown);
    await press(t, LogicalKeyboardKey.keyV, cmd: true);
    expect(items(t, 1).single.text, 'A');
    clipboard = 'From elsewhere';
    await press(t, LogicalKeyboardKey.keyV, cmd: true);
    expect(items(t, 1).last.text, 'From elsewhere');
    await finish(t);
  }, variant: _desktop);

  testWidgets('right click menus arrange items and manage slides', (t) async {
    await open(t, [Slide(elements: [box(100, 100, text: 'A'), box(120, 120, text: 'B')])]);
    await pickMenu(t, on(t, 105, 105), 'Bring to front');
    expect([for (final e in items(t)) e.text], ['B', 'A']);
    await pickMenu(t, on(t, 150, 140), 'Delete');
    expect(items(t).single.text, 'B');
    await pickMenu(t, on(t, 800, 500), 'Duplicate');
    expect(deck(t).slides.length, 2);
    await pickMenu(t, on(t, 800, 500), 'Delete slide');
    expect(deck(t).slides.length, 1);
    await finish(t);
  }, variant: _desktop);

  testWidgets('sides and corners resize', (t) async {
    await open(t, [Slide(elements: [box(200, 200, w: 200, h: 150)])]);
    await clickAt(t, on(t, 300, 270));
    await dragMouse(t, on(t, 400, 275), on(t, 500, 300));
    expect([items(t).single.w.round(), items(t).single.h.round()], [300, 150]);
    await dragMouse(t, on(t, 500, 350), on(t, 540, 400));
    expect([items(t).single.w.round(), items(t).single.h.round(), items(t).single.x.round()], [340, 200, 200]);
    await finish(t);
  }, variant: _desktop);

  testWidgets('the slide list takes keys after a click on it', (t) async {
    await open(t, [Slide(elements: [box(1, 1, text: '1')]), Slide(elements: [box(1, 1, text: '2')]), Slide(elements: [box(1, 1, text: '3')])]);
    List<String> order() => [for (final s in deck(t).slides) s.elements.single.text];
    await clickAt(t, t.getCenter(find.text('1').last));
    await press(t, LogicalKeyboardKey.arrowDown);
    await press(t, LogicalKeyboardKey.arrowDown, cmd: true);
    expect(order(), ['1', '3', '2']);
    await clickAt(t, t.getCenter(find.text('1').last));
    await press(t, LogicalKeyboardKey.keyD, cmd: true);
    expect(order(), ['1', '1', '3', '2']);
    await clickAt(t, t.getCenter(find.text('1').last));
    await press(t, LogicalKeyboardKey.delete);
    expect(order(), ['1', '3', '2']);
    await finish(t);
  }, variant: _desktop);

  testWidgets('touch: tap selects, second tap edits, drag moves', (t) async {
    await open(t, [Slide(elements: [box(100, 100, text: 'Hi')])]);
    await t.dragFrom(on(t, 150, 140), const Offset(60, 40));
    await t.pump();
    expect(items(t).single.x, greaterThan(110));
    final e = items(t).single;
    await t.tapAt(on(t, e.x + 50, e.y + 40));
    await t.pump();
    await t.pump();
    expect(find.byType(TextField), findsOneWidget);
    await finish(t);
  });

  testWidgets('slide show keys', (t) async {
    await open(t, [Slide(elements: [box(1, 1)]), Slide(), Slide()]);
    await press(t, LogicalKeyboardKey.f5);
    await t.pumpAndSettle();
    expect(find.byType(PresentPage), findsOneWidget);
    int now() => (t.state(find.byType(PresentPage)) as dynamic).position as int;
    await press(t, LogicalKeyboardKey.end);
    expect(now(), 2);
    await press(t, LogicalKeyboardKey.home);
    await press(t, LogicalKeyboardKey.enter);
    expect(now(), 1);
    // B blanks the screen and any step brings the same slide back.
    await press(t, LogicalKeyboardKey.keyB);
    await press(t, LogicalKeyboardKey.arrowRight);
    expect(now(), 1);
    await press(t, LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(find.byType(PresentPage), findsNothing);
    await finish(t);
  }, variant: _desktop);
}
