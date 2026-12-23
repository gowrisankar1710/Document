import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'core/accounts.dart';
import 'core/store.dart';
import 'ui/account.dart';
import 'ui/actions.dart';
import 'ui/kit.dart';
import 'ui/open_file.dart';
import 'ui/shell.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const DocumentApp());
}

class DocumentApp extends StatefulWidget {
  const DocumentApp({super.key, this.folder});

  /// Where everything is kept; the folder of the app when null.
  final Directory? folder;
  @override
  State<DocumentApp> createState() => _DocumentAppState();
}

class _DocumentAppState extends State<DocumentApp> {
  AccountStore? _accounts;

  /// Files of the person who is signed in.
  WorkspaceStore? _store;
  String? _opened;
  String _oldName = '';
  bool _hasFiles = false;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final base = widget.folder ?? await getApplicationSupportDirectory();
      final accounts = _accounts ?? await AccountStore.open(base);
      if (accounts.accounts.isEmpty) {
        // Files from before there were accounts go to the first one.
        final old = await WorkspaceStore.open(Directory('${base.path}/workspace'));
        _oldName = old.userName;
        _hasFiles = old.files.isNotEmpty;
      }
      if (!mounted) return;
      if (_accounts == null) accounts.addListener(_switch);
      setState(() => _accounts = accounts);
      await _switch();
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  /// Opens the files of whoever is signed in now.
  Future<void> _switch() async {
    final accounts = _accounts!, who = accounts.current;
    if (who?.id == _opened && (who == null || _store != null)) return;
    setState(() {
      if (_opened != null) {
        _oldName = '';
        _hasFiles = false;
      }
      _opened = who?.id;
      _store = null;
    });
    if (who == null) return;
    try {
      final store = await WorkspaceStore.open(accounts.folderOf(who));
      store
        ..userName = who.name
        ..accountId = who.id;
      if (mounted && _opened == who.id) setState(() => _store = store);
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  @override
  void dispose() {
    _accounts?.removeListener(_switch);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final store = _store, accounts = _accounts;
    if (_error == null && accounts != null && accounts.current == null) {
      return MaterialApp(
        key: const ValueKey('signed out'),
        title: 'Document',
        debugShowCheckedModeBanner: false,
        theme: Brand.theme(Brightness.light),
        home: AuthPage(accounts: accounts, oldName: accounts.accounts.isEmpty ? _oldName : '', hasFiles: _hasFiles),
      );
    }
    if (store == null || accounts == null) {
      return MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: Brand.theme(Brightness.light),
        darkTheme: Brand.theme(Brightness.dark),
        home: Scaffold(
          backgroundColor: Colors.transparent,
          body: AppBackground(
          child: _error == null
              ? const Center(child: Floating(distance: 6, breathe: 0.06, period: Duration(milliseconds: 1400), child: AppLogo(size: 84)))
              : EmptyState(
                  icon: Icons.sd_card_alert_outlined,
                  title: 'Your files could not be opened',
                  message: 'Check that this device has free space, then try again.',
                  action: 'Try again',
                  onAction: () {
                    setState(() => _error = null);
                    _load();
                  }),
          ),
        ),
      );
    }
    return AccountScope(
      accounts: accounts,
      child: StoreScope(
      store: store,
      child: ListenableBuilder(
        listenable: store,
        builder: (context, _) => MaterialApp(
          // Another person starts at the home screen, with nothing left open.
          key: ValueKey(_opened),
          title: 'Document',
          debugShowCheckedModeBanner: false,
          theme: Brand.theme(Brightness.light),
          darkTheme: Brand.theme(Brightness.dark),
          themeMode: switch (store.themeMode) { 'light' => ThemeMode.light, 'dark' => ThemeMode.dark, _ => ThemeMode.system },
          home: const IncomingFiles(child: Shell()),
        ),
      ),
      ),
    );
  }
}

/// Opens files that other apps hand to this one ("Open in Document").
class IncomingFiles extends StatefulWidget {
  const IncomingFiles({super.key, required this.child});
  final Widget child;
  @override
  State<IncomingFiles> createState() => _IncomingFilesState();
}

class _IncomingFilesState extends State<IncomingFiles> {
  static const _channel = MethodChannel('com.gc100.document/incoming');

  @override
  void initState() {
    super.initState();
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'ready') await _take();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _take());
  }

  /// Collects the paths of files copied in by the native side.
  Future<void> _take() async {
    List<String> paths;
    try {
      paths = await _channel.invokeListMethod<String>('take') ?? const [];
    } on MissingPluginException {
      return;
    } on PlatformException {
      if (mounted) context.toast('The file could not be opened.');
      return;
    }
    for (final path in paths) {
      final f = File(path);
      if (!mounted || !await f.exists()) continue;
      final bytes = await f.readAsBytes();
      await f.delete();
      if (!mounted) return;
      final meta = await importBytes(context, f.uri.pathSegments.last, bytes);
      if (meta != null && mounted) await openFile(context, meta);
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
