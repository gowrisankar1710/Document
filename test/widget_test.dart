import 'dart:io';

import 'package:document/core/models.dart';
import 'package:document/core/store.dart';
import 'package:document/ui/kit.dart';
import 'package:document/ui/open_file.dart';
import 'package:document/ui/shell.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('home opens a spreadsheet', (tester) async {
    late Directory dir;
    late WorkspaceStore store;
    late FileMeta file;
    await tester.runAsync(() async {
      dir = await Directory.systemTemp.createTemp('widget');
      store = await WorkspaceStore.open(dir);
      file = await store.createBlank(FileKind.spreadsheet);
    });
    addTearDown(() => dir.deleteSync(recursive: true));

    await tester.pumpWidget(StoreScope(
      store: store,
      child: MaterialApp(theme: Brand.theme(Brightness.light), home: const Shell()),
    ));
    await tester.pump();
    expect(tester.takeException(), isNull);

    await tester.runAsync(() async {
      openFile(tester.element(find.byType(Shell)), file);
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(tester.takeException(), isNull);
    expect(find.byTooltip('Functions'), findsOneWidget);
  });

  testWidgets('a message with a button closes by itself or with the cross', (tester) async {
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (c) => TextButton(onPressed: () => c.toast('Moved', action: 'Undo'), child: const Text('Go'))))));
    await tester.tap(find.text('Go'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 5));
    expect(find.text('Undo'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(find.text('Undo'), findsNothing);
    await tester.tap(find.text('Go'));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();
    expect(find.text('Moved'), findsNothing);
  });
}
