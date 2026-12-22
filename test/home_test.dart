import 'dart:io';
import 'dart:ui' as ui;

import 'package:document/core/models.dart';
import 'package:document/core/store.dart';
import 'package:document/ui/kit.dart';
import 'package:document/ui/shell.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Set SHOTS to a folder (and ICONS to the icon font) to save pictures.
Future<void> _shot(WidgetTester t, String name) async {
  final dir = Platform.environment['SHOTS'];
  if (dir == null) return;
  final layer = t.binding.renderViews.first.debugLayer! as OffsetLayer;
  await t.runAsync(() async {
    final image = await layer.toImage(Offset.zero & t.view.physicalSize);
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    await File('$dir/$name.png').writeAsBytes(png!.buffer.asUint8List());
  });
}

void main() {
  for (final (name, size, count, look) in [
    ('home_wide', const Size(1505, 936), 6, Brightness.light),
    ('home_few', const Size(1505, 936), 1, Brightness.light),
    ('home_dark', const Size(1505, 936), 6, Brightness.dark),
    ('home_empty', const Size(1280, 800), 0, Brightness.light),
    ('home_huge', const Size(2560, 1300), 6, Brightness.light),
    ('home_medium', const Size(800, 900), 6, Brightness.light),
    ('home_phone', const Size(360, 780), 6, Brightness.light),
  ]) {
    testWidgets('$name starts at the top and fits', (t) async {
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      late Directory dir;
      late WorkspaceStore store;
      await t.runAsync(() async {
        if (Platform.environment['SHOTS'] != null) {
          Future<void> font(String family, String path) async =>
              (FontLoader(family)..addFont(File(path).readAsBytes().then((b) => ByteData.sublistView(b)))).load();
          for (final f in ['Roboto', 'CupertinoSystemText', 'CupertinoSystemDisplay', '.AppleSystemUIFont']) {
            await font(f, '/System/Library/Fonts/SFNS.ttf');
          }
          final icons = Platform.environment['ICONS'];
          if (icons != null) await font('MaterialIcons', icons);
        }
        dir = await Directory.systemTemp.createTemp('home');
        store = await WorkspaceStore.open(dir);
        store.userName = 'Asha Rao';
        for (var i = 0; i < count; i++) {
          await store.createBlank(FileKind.values[i % 3]);
        }
      });
      addTearDown(() => dir.deleteSync(recursive: true));
      await t.pumpWidget(StoreScope(
          store: store, child: MaterialApp(debugShowCheckedModeBanner: false, theme: Brand.theme(look), home: const Shell())));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);

      final hello = find.textContaining(', Asha');
      final top = size.width < 760 ? 190.0 : 110.0;
      expect(t.getTopLeft(hello).dy, lessThan(top));
      if (size.width >= 1200) {
        expect(find.text('Recent activity'), findsOneWidget);
        expect(t.getTopLeft(find.text('Recent activity')).dy, t.getTopLeft(find.text('Recent files')).dy);
      }
      await _shot(t, name);
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
  }
}
