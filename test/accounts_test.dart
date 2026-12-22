import 'dart:io';
import 'dart:ui' as ui;

import 'package:document/core/accounts.dart';
import 'package:document/core/models.dart';
import 'package:document/core/store.dart';
import 'package:document/main.dart';
import 'package:document/ui/account.dart';
import 'package:document/ui/kit.dart';
import 'package:document/ui/shell.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

Directory temp() {
  final d = Directory.systemTemp.createTempSync('accounts');
  addTearDown(() => d.deleteSync(recursive: true));
  return d;
}

Matcher problem(String field, [String text = '']) => throwsA(isA<AccountError>().having((e) => e.field, 'field', field).having((e) => e.message, 'message', contains(text)));

Future<void> until(WidgetTester t, Finder f, {bool gone = false}) async {
  for (var i = 0; i < 400; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
    await t.pump(const Duration(milliseconds: 20));
    if (f.evaluate().isEmpty == gone) break;
  }
  await t.pump(const Duration(milliseconds: 400));
  expect(f, gone ? findsNothing : findsWidgets);
}

Future<void> tapText(WidgetTester t, String s) async {
  await t.ensureVisible(find.text(s).last);
  await t.pump();
  await t.tap(find.text(s).last);
  await t.pump(const Duration(milliseconds: 400));
}

Future<void> fill(WidgetTester t, String field, String s) => t.enterText(find.byKey(ValueKey(field)), s);

Future<void> shot(WidgetTester t, String name) async {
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
  test('sign up, sign in, and nothing secret on disk', () async {
    final dir = temp();
    final s = await AccountStore.open(dir);
    final r = await s.signUp(name: ' Asha ', username: 'asha', email: 'asha@example.com', password: 'correct horse');
    expect(s.current, isNull);
    expect(r.code, matches(RegExp(r'^([A-Z2-9]{4}-){4}[A-Z2-9]{4}$')));
    await s.enter(r.account);
    final text = File('${dir.path}/accounts.json').readAsStringSync();
    expect(text, isNot(contains('correct horse')));
    expect(text, isNot(contains(r.code)));

    // Still signed in after a restart.
    final again = await AccountStore.open(dir);
    expect(again.current!.name, 'Asha');
    await again.signOut();
    expect((await AccountStore.open(dir)).current, isNull);
    await expectLater(again.signIn('asha', 'wrong one'), problem('password'));
    await expectLater(again.signIn('nobody', 'correct horse'), problem('password'));
    expect((await again.signIn('ASHA@example.com', 'correct horse')).username, 'asha');
  });

  test('sign-up rules', () async {
    final s = await AccountStore.open(temp());
    Future<void> up({String name = 'A', String user = 'someone', String email = '', String pass = 'long enough'}) => s.signUp(name: name, username: user, email: email, password: pass);
    await expectLater(up(name: ' '), problem('name'));
    await expectLater(up(user: 'a b'), problem('username'));
    await expectLater(up(email: 'nope'), problem('email'));
    await expectLater(up(pass: 'short'), problem('password'));
    await expectLater(up(user: 'someone.else', pass: 'Someone.Else'), problem('password'));
    await up(email: 'x@y.co');
    await expectLater(up(user: 'SomeOne'), problem('username', 'taken'));
    await expectLater(up(user: 'other', email: 'X@y.co'), problem('email'));
    expect(s.accounts.length, 1);
  });

  test('guessing is slowed down, also after a restart', () async {
    final dir = temp();
    final s = await AccountStore.open(dir);
    await s.signUp(name: 'A', username: 'asha', password: 'long enough');
    for (var i = 0; i < AccountStore.maxFails; i++) {
      await expectLater(s.signIn('asha', 'bad guess'), problem('password', 'not right'));
    }
    final again = await AccountStore.open(dir);
    await expectLater(again.signIn('asha', 'long enough'), problem('password', 'Wait'));
    again.accounts.single.blockedUntil = DateTime.now();
    await again.signIn('asha', 'long enough');
    expect(again.accounts.single.fails, 0);
  });

  test('recovery code and password change', () async {
    final s = await AccountStore.open(temp());
    final r = await s.signUp(name: 'A', username: 'asha', password: 'long enough');
    await expectLater(s.resetPassword('asha', 'AAAA-AAAA-AAAA-AAAA-AAAA', 'new password'), problem('code'));
    final next = await s.resetPassword('asha', r.code.toLowerCase().replaceAll('-', ' '), 'new password');
    await expectLater(s.signIn('asha', 'long enough'), problem('password'));
    await s.signIn('asha', 'new password');
    // A code works once.
    await expectLater(s.resetPassword('asha', r.code, 'third password'), problem('code'));
    expect(next.code, isNot(r.code));
    await expectLater(s.changePassword(s.current!, 'wrong', 'fourth password'), problem('password'));
    await s.changePassword(s.current!, 'new password', 'fourth password');
    await s.signIn('asha', 'fourth password');
  });

  test('files belong to one account; the first takes over the old ones', () async {
    final dir = temp();
    final old = await WorkspaceStore.open(Directory('${dir.path}/workspace'));
    await old.createBlank(FileKind.document);
    final s = await AccountStore.open(dir);
    final a = (await s.signUp(name: 'A', username: 'asha', password: 'long enough')).account;
    final b = (await s.signUp(name: 'B', username: 'ravi', password: 'long enough')).account;
    expect((await WorkspaceStore.open(s.folderOf(a))).files.length, 1);
    final own = await WorkspaceStore.open(s.folderOf(b))
      ..userName = 'B'
      ..accountId = b.id;
    expect(own.files, isEmpty);
    final f = await own.createBlank(FileKind.document);
    expect((await own.history(f)).single.account, b.id);
    await expectLater(s.delete(b, 'wrong'), problem('password'));
    await s.delete(b, 'long enough');
    expect(s.folderOf(b).existsSync(), isFalse);
    expect((await WorkspaceStore.open(s.folderOf(a))).files.length, 1);
  });

  test('a damaged account list is an error, not an empty one', () async {
    final dir = temp();
    File('${dir.path}/accounts.json').writeAsStringSync('{');
    await expectLater(AccountStore.open(dir), throwsFormatException);
  });

  testWidgets('the app: create an account, sign out, sign in, second person', (t) async {
    t.view.physicalSize = const Size(1280, 860);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    if (Platform.environment['SHOTS'] != null) {
      // Real letters instead of the blocks of the test font.
      await t.runAsync(() async {
        Future<void> font(String family, String path) async =>
            (FontLoader(family)..addFont(File(path).readAsBytes().then((b) => ByteData.sublistView(b)))).load();
        for (final f in ['Roboto', 'CupertinoSystemText', 'CupertinoSystemDisplay', '.AppleSystemUIFont']) {
          await font(f, '/System/Library/Fonts/SFNS.ttf');
        }
        final icons = Platform.environment['ICONS'];
        if (icons != null) await font('MaterialIcons', icons);
      });
    }
    final dir = temp();
    await t.runAsync(() async {
      final old = await WorkspaceStore.open(Directory('${dir.path}/workspace'));
      await old.createBlank(FileKind.document);
    });
    await t.pumpWidget(DocumentApp(folder: dir));
    await until(t, find.text('Create your account'));
    expect(find.textContaining('already on this device'), findsOneWidget);
    await shot(t, 'signup');
    await fill(t, 'name', 'Asha');
    await fill(t, 'username', 'asha');
    await fill(t, 'password', 'long enough');
    await fill(t, 'repeat', 'different');
    await tapText(t, 'Create account');
    expect(find.text('The passwords are not the same'), findsOneWidget);
    await fill(t, 'repeat', 'long enough');
    await tapText(t, 'Create account');
    await until(t, find.byKey(const ValueKey('recovery code')));
    expect(find.byType(Shell), findsNothing);
    await shot(t, 'recovery');
    await tapText(t, 'I have saved it');
    await until(t, find.byType(Shell));
    expect(find.text('Untitled document'), findsWidgets);

    await t.tap(find.byTooltip('Settings'));
    await until(t, find.byType(AccountSettings));
    expect(find.text('asha'), findsOneWidget);
    await shot(t, 'account');
    await tapText(t, 'Sign out');
    await until(t, find.byType(AuthPage));
    expect(find.byType(Shell), findsNothing);
    await shot(t, 'signin');
    expect(find.text('Welcome back'), findsOneWidget);
    await tapText(t, 'Forgot password?');
    expect(find.byKey(const ValueKey('code')), findsOneWidget);
    await shot(t, 'reset');
    await tapText(t, 'Back to sign in');
    await fill(t, 'username', 'asha');
    await fill(t, 'password', 'not this one');
    await tapText(t, 'Sign in');
    await until(t, find.text('The username or password is not right'));
    // The same on a phone.
    t.view.physicalSize = const Size(390, 844);
    await t.pump(const Duration(milliseconds: 400));
    expect(t.takeException(), isNull);
    await shot(t, 'signin-phone');

    await tapText(t, 'Create an account');
    await shot(t, 'signup-phone');
    t.view.physicalSize = const Size(1280, 860);
    await t.pump(const Duration(milliseconds: 400));
    await fill(t, 'name', 'Ravi');
    await fill(t, 'username', 'ravi');
    await fill(t, 'password', 'long enough');
    await fill(t, 'repeat', 'long enough');
    await tapText(t, 'Create account');
    await until(t, find.byKey(const ValueKey('recovery code')));
    await tapText(t, 'I have saved it');
    await until(t, find.byType(Shell));
    expect(find.text('Untitled document'), findsNothing);
    await t.pumpWidget(const SizedBox());
  });
}
