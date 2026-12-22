import 'dart:io';

import 'package:document/core/models.dart';
import 'package:document/core/store.dart';
import 'package:document/ui/kit.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Text on the fake system clipboard.
var clipboard = '';

/// Shows an editor for a new file in a 1200 x 900 window.
Future<void> openEditor(WidgetTester t, FileKind kind, Widget Function(WorkspaceStore, FileMeta) build) async {
  t.view.physicalSize = const Size(1200, 900);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  clipboard = '';
  t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'Clipboard.setData') clipboard = (call.arguments as Map)['text'] as String;
    if (call.method == 'Clipboard.getData') return {'text': clipboard};
    if (call.method == 'Clipboard.hasStrings') return {'value': clipboard.isNotEmpty};
    return null;
  });
  late WorkspaceStore store;
  late FileMeta file;
  await t.runAsync(() async {
    final dir = await Directory.systemTemp.createTemp('editor');
    addTearDown(() => dir.deleteSync(recursive: true));
    store = await WorkspaceStore.open(dir);
    file = await store.createBlank(kind);
  });
  await t.pumpWidget(StoreScope(store: store, child: MaterialApp(theme: Brand.theme(Brightness.light), home: build(store, file))));
  await t.pumpAndSettle();
}

/// Lets delayed saves finish.
Future<void> finish(WidgetTester t) async {
  await t.pump(const Duration(seconds: 1));
  await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
  await t.pump();
}

Future<void> press(WidgetTester t, LogicalKeyboardKey k, {bool cmd = false, bool shift = false, bool alt = false, String? character}) async {
  if (cmd) await t.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
  if (shift) await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  if (alt) await t.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
  await t.sendKeyEvent(k, character: character);
  if (alt) await t.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
  if (shift) await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  if (cmd) await t.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
  await t.pump();
  await t.pump();
}

Future<void> clickAt(WidgetTester t, Offset at, {int buttons = kPrimaryMouseButton}) async {
  final g = await t.startGesture(at, kind: PointerDeviceKind.mouse, buttons: buttons);
  await g.up();
  await t.pump(const Duration(milliseconds: 500));
  // Double clicks are timed with the real clock.
  await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 320)));
}

Future<void> doubleClickAt(WidgetTester t, Offset at) async {
  for (var i = 0; i < 2; i++) {
    final g = await t.startGesture(at, kind: PointerDeviceKind.mouse);
    await g.up();
    await t.pump(const Duration(milliseconds: 50));
  }
  await t.pump(const Duration(milliseconds: 500));
}

Future<void> dragMouse(WidgetTester t, Offset from, Offset to) async {
  final g = await t.startGesture(from, kind: PointerDeviceKind.mouse);
  await t.pump();
  for (var i = 1; i <= 6; i++) {
    await g.moveTo(Offset.lerp(from, to, i / 6)!);
    await t.pump();
  }
  await g.up();
  await t.pump(const Duration(milliseconds: 500));
}

/// Right clicks and picks an item from the menu.
Future<void> pickMenu(WidgetTester t, Offset at, String item) async {
  await clickAt(t, at, buttons: kSecondaryMouseButton);
  await t.pumpAndSettle();
  await t.tap(find.text(item), kind: PointerDeviceKind.mouse);
  await t.pumpAndSettle();
}
