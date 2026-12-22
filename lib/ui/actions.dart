/// Sharing, exporting and importing used across screens.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../core/docx.dart';
import '../core/models.dart';
import '../core/pptx.dart';
import '../core/store.dart';
import '../core/text_formats.dart';
import '../core/xlsx.dart';
import 'kit.dart';
import 'render.dart';

const exportFormats = {
  FileKind.document: ['docx', 'pdf', 'md', 'txt'],
  FileKind.spreadsheet: ['xlsx', 'pdf', 'csv'],
  FileKind.presentation: ['pptx', 'pdf'],
};
const _formatNames = {
  'docx': 'Word (.docx)',
  'xlsx': 'Excel (.xlsx)',
  'pptx': 'PowerPoint (.pptx)',
  'pdf': 'PDF',
  'md': 'Markdown (.md)',
  'txt': 'Plain text (.txt)',
  'csv': 'CSV, current sheet (.csv)',
};
const _mime = {
  'docx': 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
  'xlsx': 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
  'pptx': 'application/vnd.openxmlformats-officedocument.presentationml.presentation',
  'pdf': 'application/pdf',
  'md': 'text/markdown',
  'txt': 'text/plain',
  'csv': 'text/csv',
  'zip': 'application/zip',
};

Future<Uint8List> exportFile(WorkspaceStore store, FileMeta file, String format) async {
  final json = await store.load(file);
  final images = ImageCache2(store, file.id);
  Uint8List? asset(String name) => store.asset(file.id, name);
  try {
    switch (file.kind) {
      case FileKind.document:
        final doc = DocContent.fromJson(json);
        return switch (format) {
          'docx' => await store.withHistory(file, DocxExporter(doc, asset).build()),
          'md' => utf8.encode(blocksToMarkdown(doc)),
          'txt' => utf8.encode(docToPlainText(doc)),
          _ => await documentPdf(doc, images),
        };
      case FileKind.spreadsheet:
        final sheet = SheetContent.fromJson(json);
        return switch (format) {
          'xlsx' => await store.withHistory(file, exportXlsx(sheet)),
          // The byte order mark makes Excel read the file as UTF-8.
          'csv' => utf8.encode('\uFEFF${sheetToCsv(sheet, sheet.tab)}'),
          _ => await sheetPdf(sheet, file.name),
        };
      case FileKind.presentation:
        final deck = DeckContent.fromJson(json);
        return format == 'pptx' ? await store.withHistory(file, exportPptx(deck, asset, await deckChartPictures(deck))) : await deckPdf(deck, images);
    }
  } finally {
    images.dispose();
  }
}

String _safeName(String s) {
  final t = s.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1F]'), ' ').trim();
  return t.isEmpty ? 'Document' : (t.length > 100 ? t.substring(0, 100) : t);
}

Rect? _origin(BuildContext context) {
  final box = context.findRenderObject();
  return box is RenderBox && box.hasSize ? box.localToGlobal(Offset.zero) & box.size : null;
}

Future<T?> _busy<T>(BuildContext context, String label, Future<T> Function() job) async {
  final nav = Navigator.of(context, rootNavigator: true);
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => PopScope(
      canPop: false,
      child: AlertDialog(
        content: Row(children: [
          const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 3)),
          const SizedBox(width: 18),
          Expanded(child: Text(label)),
        ]),
      ),
    ),
  );
  // Lets the dialog appear before heavy work starts.
  await Future<void>.delayed(const Duration(milliseconds: 80));
  try {
    return await job();
  } on FormatException catch (e) {
    if (context.mounted) context.toast(e.message);
  } on FileSystemException catch (e) {
    if (context.mounted) context.toast('The file could not be saved: ${e.message}');
  } on PlatformException catch (e) {
    if (context.mounted) context.toast(e.message ?? 'That did not work. Try again.');
  } catch (e, stack) {
    // Unexpected: the person can see what went wrong and pass it on.
    debugPrint('$label failed: $e\n$stack');
    if (context.mounted) {
      final messenger = ScaffoldMessenger.of(context);
      context.toast('This file could not be read. It may be damaged or protected with a password.',
          action: 'Details', onAction: () => _showError(messenger.context, label, e, stack));
    }
  } finally {
    nav.pop();
  }
  return null;
}

/// The technical details of an error, to copy and send to whoever helps.
void _showError(BuildContext context, String label, Object error, StackTrace stack) {
  final text = '$label\n${error.runtimeType}: $error\n\n${stack.toString().split('\n').take(12).join('\n')}';
  showDialog<void>(
    context: context,
    builder: (c) => AlertDialog(
      title: const Text('What went wrong'),
      content: SizedBox(width: 520, child: SingleChildScrollView(child: SelectableText(text, style: const TextStyle(fontSize: 12.5, fontFamily: 'monospace')))),
      actions: [
        TextButton(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: text));
              Navigator.pop(c);
            },
            child: const Text('Copy')),
        FilledButton(onPressed: () => Navigator.pop(c), child: const Text('Close')),
      ],
    ),
  );
}

Future<void> _shareBytes(BuildContext context, String name, String format, Uint8List bytes) async {
  final origin = _origin(context);
  final dir = await Directory('${(await getTemporaryDirectory()).path}/share').create(recursive: true);
  final f = File('${dir.path}/${_safeName(name)}.$format');
  await f.writeAsBytes(bytes, flush: true);
  await SharePlus.instance.share(ShareParams(files: [XFile(f.path, mimeType: _mime[format])], subject: name, sharePositionOrigin: origin));
}

/// Share sheet for a file: pick a format, then send it or save it.
Future<void> shareFlow(BuildContext context, FileMeta file, {Future<void> Function()? beforeExport}) async {
  final store = StoreScope.read(context);
  final format = await pickFrom<String>(context, 'Share or export as', [
    for (final f in exportFormats[file.kind]!) MenuEntry(f, _formatNames[f]!, f == 'pdf' ? Icons.picture_as_pdf_outlined : Brand.icon(file.kind)),
  ]);
  if (format == null || !context.mounted) return;
  final where = await pickFrom<String>(context, _formatNames[format]!, const [
    MenuEntry('share', 'Send to people or apps', Icons.ios_share_rounded),
    MenuEntry('save', 'Save to this device', Icons.download_rounded),
  ]);
  if (where == null || !context.mounted) return;
  final bytes = await _busy(context, 'Preparing ${file.name}', () async {
    await beforeExport?.call();
    return exportFile(store, file, format);
  });
  if (bytes == null || !context.mounted) return;
  if (where == 'share') {
    await _shareBytes(context, file.name, format, bytes);
    await store.recordShare(file, format.toUpperCase());
  } else {
    // Only the chosen format's extension is allowed, so a PDF cannot end up
    // named .docx and fail to open later.
    final saved = await FilePicker.saveFile(
        fileName: '${_safeName(file.name)}.$format',
        bytes: bytes,
        mimeType: _mime[format]!,
        darwinOptions: DarwinOptions(saveExtensions: [format]),
        windowsOptions: WindowsOptions(saveExtensions: [format]),
        linuxOptions: LinuxOptions(saveExtensions: [format]));
    if (saved != null && context.mounted) context.toast('Saved ${file.name}.$format');
  }
}

Future<FileMeta?> importBytes(BuildContext context, String name, Uint8List bytes) async {
  final store = StoreScope.read(context);
  final f = await _busy(context, 'Opening $name', () => store.importFile(name, bytes));
  // A file shared from this app joins the copy here with its history.
  final note = store.lastImport;
  if (f != null && note != null && context.mounted) context.toast(note);
  return f;
}

const importLabels = {
  FileKind.document: 'Word document',
  FileKind.spreadsheet: 'Excel spreadsheet',
  FileKind.presentation: 'PowerPoint presentation',
};

/// Asks for a file on the device. Replaced in tests.
Future<({String name, Uint8List bytes})?> Function(List<String> extensions) chooseImportFile = (extensions) async {
  final picked = await FilePicker.pickFile(type: FileType.custom, allowedExtensions: extensions);
  return picked == null ? null : (name: picked.name, bytes: await picked.readAsBytes());
};

Future<({String name, Uint8List bytes})?> _choose(BuildContext context, FileKind? kind) async {
  try {
    return await chooseImportFile(kind == null ? WorkspaceStore.importExtensions : WorkspaceStore.importTypes[kind]!);
  } catch (_) {
    if (context.mounted) context.toast('The file could not be opened. Try again.');
    return null;
  }
}

/// Imports a file as a new one. With [kind], offers only files of that kind.
Future<FileMeta?> importFlow(BuildContext context, [FileKind? kind]) async {
  final picked = await _choose(context, kind);
  if (picked == null || !context.mounted) return null;
  return importBytes(context, picked.name, picked.bytes);
}

/// Reads a file to put in an open file of the same [kind]. Its pictures are
/// stored with [into], and [rename] gives their new names.
Future<({Map<String, dynamic> content, Map<String, String> rename})?> importInto(BuildContext context, WorkspaceStore store, FileMeta into) async {
  final picked = await _choose(context, into.kind);
  if (picked == null || !context.mounted) return null;
  return _busy(context, 'Importing ${picked.name}', () async {
    final r = WorkspaceStore.readImport(picked.name, picked.bytes);
    if (r.kind != into.kind) throw FormatException('Choose a ${importLabels[into.kind]}. Other files can be imported from the home screen.');
    final rename = <String, String>{};
    for (final e in r.assets.entries) {
      rename[e.key] = await store.addAsset(into.id, e.value);
    }
    return (content: r.content, rename: rename);
  });
}

/// Lets the person choose a picture and stores it with the file.
Future<({String name, double aspect})?> pickImage(BuildContext context, WorkspaceStore store, FileMeta file) async {
  final picked = await FilePicker.pickFile(type: FileType.image);
  if (picked == null) return null;
  final bytes = await picked.readAsBytes();
  try {
    final image = await decodeImageFromList(bytes);
    final aspect = image.width / image.height;
    // Formats Office cannot read, such as HEIC and WebP, are stored as PNG.
    final office = bytes.length > 4 && ((bytes[0] == 0xFF && bytes[1] == 0xD8) || (bytes[0] == 0x89 && bytes[1] == 0x50));
    final data = office
        ? bytes
        : await rasterPng(image.width.toDouble(), image.height.toDouble(), 1, (c) => c.drawImage(image, Offset.zero, Paint()));
    image.dispose();
    return (name: await store.addAsset(file.id, data), aspect: aspect);
  } catch (_) {
    if (context.mounted) context.toast('This picture could not be opened.');
    return null;
  }
}

Future<void> backupFlow(BuildContext context) async {
  final store = StoreScope.read(context);
  final bytes = await _busy(context, 'Creating backup', store.backup);
  if (bytes == null || !context.mounted) return;
  final d = DateTime.now();
  final name = 'Document backup ${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  await _shareBytes(context, name, 'zip', bytes);
  store.lastBackup = d;
  await store.saveIndex();
}

Future<void> restoreFlow(BuildContext context) async {
  final store = StoreScope.read(context);
  final picked = await FilePicker.pickFile(type: FileType.custom, allowedExtensions: ['zip']);
  if (picked == null || !context.mounted) return;
  final bytes = await picked.readAsBytes();
  if (!context.mounted) return;
  final n = await _busy(context, 'Restoring files', () => store.restoreBackup(bytes));
  if (n == null || !context.mounted) return;
  final restored = '${n.restored} ${n.restored == 1 ? 'file' : 'files'} restored';
  context.toast(n.apart == 0
      ? restored
      : '$restored. ${n.apart} ${n.apart == 1 ? 'file was' : 'files were'} also changed here, so you kept yours and '
          'the other changes are in version history.');
}
