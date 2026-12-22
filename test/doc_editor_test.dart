import 'package:document/core/models.dart';
import 'package:document/core/rich_text.dart';
import 'package:document/editors/doc_editor.dart';
import 'package:document/editors/rich_field.dart';
import 'package:document/ui/kit.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'editor_harness.dart';

final _desktop = TargetPlatformVariant.only(TargetPlatform.macOS);

Future<void> open(WidgetTester t, List<DocBlock> blocks) =>
    openEditor(t, FileKind.document, (s, f) => DocEditor(store: s, file: f, content: DocContent(blocks: blocks)));

List<DocBlock> paras(List<String> s) => [for (final x in s) DocBlock.text(x)];

/// Undo replaces the content, so it is always read from the editor.
DocContent doc(WidgetTester t) => (t.state(find.byType(DocEditor)) as dynamic).doc as DocContent;
List<String> texts(WidgetTester t) => [for (final b in doc(t).blocks) b.plain];

Finder nth(WidgetTester t, int i) => find.byType(TextField).at(i);
RichController ctl(WidgetTester t, int i) => t.widget<TextField>(nth(t, i)).controller! as RichController;
bool focused(WidgetTester t, int i) => t.widget<TextField>(nth(t, i)).focusNode!.hasFocus;

/// Types through the platform text input, one character at a time.
Future<void> type(WidgetTester t, String s) async {
  for (final c in s.split('')) {
    final v = t.widgetList<TextField>(find.byType(TextField)).firstWhere((f) => f.focusNode!.hasFocus).controller!.value;
    final text = v.text;
    final from = v.selection.start, to = v.selection.end;
    t.testTextInput.updateEditingValue(TextEditingValue(text: text.replaceRange(from, to, c), selection: TextSelection.collapsed(offset: from + 1)));
    await t.pump();
    await t.pump();
  }
}

void main() {
  testWidgets('arrow keys walk between paragraphs', (t) async {
    await open(t, paras(['One', 'Two', 'Three']));
    expect(focused(t, 0), isTrue);
    await press(t, LogicalKeyboardKey.arrowDown);
    expect(focused(t, 1), isTrue);
    await press(t, LogicalKeyboardKey.end, cmd: true);
    expect(focused(t, 2), isTrue);
    expect(ctl(t, 2).caret, 5);
    ctl(t, 2).selectRange(0, 0);
    await press(t, LogicalKeyboardKey.arrowLeft);
    expect(focused(t, 1), isTrue);
    expect(ctl(t, 1).caret, 3);
    await press(t, LogicalKeyboardKey.arrowRight);
    expect(focused(t, 2), isTrue);
    await press(t, LogicalKeyboardKey.arrowUp);
    await press(t, LogicalKeyboardKey.arrowUp);
    expect(focused(t, 0), isTrue);
    await finish(t);
  }, variant: _desktop);

  testWidgets('dragging selects across paragraphs; typing replaces it', (t) async {
    await open(t, paras(['Alpha', 'Beta', 'Gamma']));
    final a = t.getTopLeft(nth(t, 0)), c = t.getTopLeft(nth(t, 2));
    await dragMouse(t, a + const Offset(1, 12), c + const Offset(400, 12));
    expect(ctl(t, 1).mark, const TextRange(start: 0, end: 4));
    await press(t, LogicalKeyboardKey.keyB, cmd: true);
    expect(doc(t).blocks.every((b) => b.text.attrsAt(1).bold), isTrue);
    await press(t, LogicalKeyboardKey.keyX, character: 'X');
    expect(texts(t), ['X']);
    await type(t, 'yz');
    expect(texts(t), ['Xyz']);
    await press(t, LogicalKeyboardKey.keyZ, cmd: true);
    await press(t, LogicalKeyboardKey.keyZ, cmd: true);
    expect(texts(t), ['Alpha', 'Beta', 'Gamma']);
    await finish(t);
  }, variant: _desktop);

  testWidgets('select all, copy and paste keep formatting', (t) async {
    await open(t, [
      DocBlock.text('Title', BlockType.h1),
      DocBlock(text: RichContent([const TextRun('bold', TextAttrs(bold: true)), const TextRun(' end')])),
    ]);
    await press(t, LogicalKeyboardKey.keyA, cmd: true);
    await press(t, LogicalKeyboardKey.keyC, cmd: true);
    expect(clipboard, 'Title\nbold end');
    await press(t, LogicalKeyboardKey.arrowRight);
    await press(t, LogicalKeyboardKey.keyV, cmd: true);
    expect(texts(t), ['Title', 'bold endTitle', 'bold end']);
    expect(doc(t).blocks.last.text.attrsAt(1).bold, isTrue);
    // Without formatting.
    await press(t, LogicalKeyboardKey.keyA, cmd: true);
    await press(t, LogicalKeyboardKey.backspace);
    expect(texts(t), ['']);
    await press(t, LogicalKeyboardKey.keyV, cmd: true, shift: true);
    expect(texts(t), ['Title', 'bold end']);
    expect(doc(t).blocks.last.text.attrsAt(1).bold, isFalse);
    await finish(t);
  }, variant: _desktop);

  testWidgets('spreadsheet cells paste as a table', (t) async {
    await open(t, paras(['']));
    clipboard = 'Item\tQty\nPen\t2\n';
    await press(t, LogicalKeyboardKey.keyV, cmd: true);
    expect(doc(t).blocks.first.type, BlockType.table);
    expect(doc(t).blocks.first.plain, 'Item\tQty\nPen\t2');
    await finish(t);
  }, variant: _desktop);

  testWidgets('Tab indents lists and walks through tables', (t) async {
    await open(t, [
      DocBlock.text('item', BlockType.bullet),
      DocBlock.table([['a', 'b'], ['c', 'd']]),
      DocBlock(),
    ]);
    await press(t, LogicalKeyboardKey.tab);
    expect(doc(t).blocks.first.indent, 1);
    await press(t, LogicalKeyboardKey.tab, shift: true);
    expect(doc(t).blocks.first.indent, 0);
    await press(t, LogicalKeyboardKey.arrowDown);
    expect(focused(t, 1), isTrue);
    for (var i = 0; i < 3; i++) {
      await press(t, LogicalKeyboardKey.tab);
    }
    expect(focused(t, 4), isTrue);
    await press(t, LogicalKeyboardKey.tab);
    expect(doc(t).blocks[1].rows!.length, 3);
    expect(focused(t, 5), isTrue);
    await press(t, LogicalKeyboardKey.arrowDown);
    expect(focused(t, 7), isTrue);
    await finish(t);
  }, variant: _desktop);

  testWidgets('typing marks makes lists, headings and dividers', (t) async {
    await open(t, paras(['']));
    await type(t, '# Plan');
    expect(doc(t).blocks.single.type, BlockType.h1);
    await type(t, '\n');
    await type(t, '- milk');
    expect([doc(t).blocks[1].type, texts(t)[1]], [BlockType.bullet, 'milk']);
    await type(t, '\n');
    await type(t, '\n');
    await type(t, '---');
    await press(t, LogicalKeyboardKey.enter);
    expect([for (final b in doc(t).blocks) b.type], [BlockType.h1, BlockType.bullet, BlockType.divider, BlockType.paragraph]);
    await finish(t);
  }, variant: _desktop);

  testWidgets('Delete joins the next paragraph; Backspace the previous', (t) async {
    await open(t, paras(['ab', 'cd', 'ef']));
    ctl(t, 0).selectRange(2, 2);
    await press(t, LogicalKeyboardKey.delete);
    expect(texts(t), ['abcd', 'ef']);
    expect(ctl(t, 0).caret, 2);
    ctl(t, 1).selectRange(0, 0);
    await t.showKeyboard(nth(t, 1));
    ctl(t, 1).selectRange(0, 0);
    await press(t, LogicalKeyboardKey.backspace);
    expect(texts(t), ['abcdef']);
    await finish(t);
  }, variant: _desktop);

  testWidgets('right click menu works on text and tables', (t) async {
    await open(t, [
      DocBlock.text('one'),
      DocBlock.text('two'),
      DocBlock.table([['a', 'b'], ['c', 'd']]),
      DocBlock(),
    ]);
    await pickMenu(t, t.getCenter(nth(t, 1)), 'Duplicate');
    expect(texts(t).take(3), ['one', 'two', 'two']);
    await pickMenu(t, t.getCenter(nth(t, 0)), 'Delete paragraph');
    expect(texts(t).take(2), ['two', 'two']);
    await pickMenu(t, t.getCenter(nth(t, 5)), 'Add row above');
    expect(doc(t).blocks[2].plain, 'a\tb\n\t\nc\td');
    await pickMenu(t, t.getCenter(nth(t, 3)), 'Delete column');
    expect(doc(t).blocks[2].plain, 'a\n\nc');
    await pickMenu(t, t.getCenter(nth(t, 0)), 'Select all');
    await press(t, LogicalKeyboardKey.delete);
    expect(texts(t), ['']);
    await finish(t);
  }, variant: _desktop);

  testWidgets('pictures and dividers can be selected, resized and deleted', (t) async {
    await open(t, [DocBlock.text('top'), DocBlock(type: BlockType.image, width: 0.5, aspect: 2), DocBlock.text('end')]);
    await press(t, LogicalKeyboardKey.arrowDown);
    final grip = find.byKey(const ValueKey('picture size'));
    expect(grip, findsOneWidget);
    await dragMouse(t, t.getCenter(grip), t.getCenter(grip) + const Offset(100, 0));
    expect(doc(t).blocks[1].width, greaterThan(0.6));
    await press(t, LogicalKeyboardKey.delete);
    expect(texts(t), ['top', 'end']);
    expect(focused(t, 1), isTrue);
    await finish(t);
  }, variant: _desktop);

  testWidgets('shortcuts set styles; search keeps its own keys', (t) async {
    await open(t, paras(['one', 'two']));
    await press(t, LogicalKeyboardKey.digit2, cmd: true, alt: true);
    expect(doc(t).blocks.first.type, BlockType.h2);
    await press(t, LogicalKeyboardKey.digit8, cmd: true, shift: true);
    expect(doc(t).blocks.first.type, BlockType.bullet);
    await press(t, LogicalKeyboardKey.keyE, cmd: true, shift: true);
    expect(doc(t).blocks.first.align, 'center');
    await press(t, LogicalKeyboardKey.arrowDown, alt: true, shift: true);
    expect(texts(t), ['two', 'one']);
    await press(t, LogicalKeyboardKey.keyF, cmd: true);
    await t.pump();
    expect(find.text('Replace with'), findsOneWidget);
    await press(t, LogicalKeyboardKey.delete);
    expect(texts(t), ['two', 'one']);
    await press(t, LogicalKeyboardKey.escape);
    expect(find.text('Replace with'), findsNothing);
    await finish(t);
  }, variant: _desktop);
}
