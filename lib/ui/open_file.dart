import '../core/models.dart';
import '../core/store.dart';
import '../editors/doc_editor.dart';
import '../editors/sheet_editor.dart';
import '../editors/slide_editor.dart';
import 'actions.dart';
import 'history.dart';
import 'kit.dart';

/// Opens a file in the editor for its kind.
Future<void> openFile(BuildContext context, FileMeta file) async {
  final store = StoreScope.read(context);
  try {
    final json = await store.load(file);
    final Widget page = switch (file.kind) {
      FileKind.document => DocEditor(store: store, file: file, content: DocContent.fromJson(json)),
      FileKind.spreadsheet => SheetEditor(store: store, file: file, content: SheetContent.fromJson(json)),
      FileKind.presentation => SlideEditor(store: store, file: file, content: DeckContent.fromJson(json)),
    };
    await store.markOpened(file);
    if (!context.mounted) return;
    await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => page));
  } catch (_) {
    if (context.mounted) context.toast('${file.name} could not be opened. Its data may be damaged.');
  }
}

Future<void> createBlank(BuildContext context, FileKind kind) async {
  final f = await StoreScope.read(context).createBlank(kind);
  if (context.mounted) await openFile(context, f);
}

/// Imports a file as a new one and opens it.
Future<void> importAndOpen(BuildContext context, [FileKind? kind]) async {
  final f = await importFlow(context, kind);
  if (f != null && context.mounted) await openFile(context, f);
}

/// Asks what to import first.
Future<void> importMenu(BuildContext context) async {
  final v = await pickFrom<Object>(context, 'Import', [
    for (final k in FileKind.values) MenuEntry<Object>(k, '${importLabels[k]} (${WorkspaceStore.importTypes[k]!.map((e) => '.$e').join(', ')})', Brand.icon(k)),
    const MenuEntry<Object>('any', 'Any of these', Icons.folder_open_rounded),
  ]);
  if (v == null || !context.mounted) return;
  await importAndOpen(context, v is FileKind ? v : null);
}

Future<void> newMenu(BuildContext context) async {
  final v = await pickFrom<Object>(context, 'Create new', [
    for (final k in FileKind.values) MenuEntry<Object>(k, k.label, Brand.icon(k)),
    const MenuEntry<Object>('open', 'Import a file', Icons.file_download_outlined),
  ]);
  if (v == null || !context.mounted) return;
  if (v is FileKind) {
    await createBlank(context, v);
  } else {
    await importMenu(context);
  }
}

Future<void> fileMenu(BuildContext context, FileMeta f) async {
  final store = StoreScope.read(context);
  if (f.trashedAt != null) {
    final v = await pickFrom<String>(context, f.name, const [
      MenuEntry('restore', 'Restore', Icons.restore_rounded),
      MenuEntry('delete', 'Delete forever', Icons.delete_forever_outlined, danger: true),
    ]);
    if (v == null || !context.mounted) return;
    if (v == 'restore') {
      await store.restore(f);
    } else if (await confirm(context, 'Delete ${f.name} forever?', 'This cannot be undone.', 'Delete')) {
      await store.deleteForever(f);
    }
    return;
  }
  final v = await pickFrom<String>(context, f.name, [
    const MenuEntry('open', 'Open', Icons.open_in_new_rounded),
    const MenuEntry('share', 'Share or export', Icons.ios_share_rounded),
    const MenuEntry('history', 'Version history', Icons.history_rounded),
    const MenuEntry('rename', 'Rename', Icons.edit_outlined),
    const MenuEntry('copy', 'Duplicate', Icons.copy_all_rounded),
    MenuEntry('star', f.starred ? 'Remove star' : 'Add star', f.starred ? Icons.star_rounded : Icons.star_border_rounded),
    const MenuEntry('trash', 'Move to Trash', Icons.delete_outline_rounded, danger: true),
  ]);
  if (v == null || !context.mounted) return;
  switch (v) {
    case 'open':
      await openFile(context, f);
    case 'share':
      await shareFlow(context, f);
    case 'history':
      await openHistory(context, store, f);
    case 'rename':
      final n = await askText(context, 'Rename file', initial: f.name);
      if (n != null) await store.rename(f, n);
    case 'copy':
      await store.duplicate(f);
    case 'star':
      await store.toggleStar(f);
    case 'trash':
      await store.trash(f);
      if (context.mounted) context.toast('${f.name} moved to Trash', action: 'Undo', onAction: () => store.restore(f));
  }
}
