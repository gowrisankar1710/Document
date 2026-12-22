/// On-device workspace: one folder per file, plus an index.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'docx.dart';
import 'models.dart';
import 'ooxml.dart';
import 'pptx.dart';
import 'templates.dart';
import 'text_formats.dart';
import 'xlsx.dart';

class ActivityItem {
  ActivityItem(this.text, this.at, {this.fileId, this.read = false});
  final String text;
  final DateTime at;
  final String? fileId;
  bool read;
  Map<String, dynamic> toJson() => {'text': text, 'at': at.toIso8601String(), 'fileId': fileId, 'read': read};
  factory ActivityItem.fromJson(Map<String, dynamic> j) =>
      ActivityItem('${j['text']}', DateTime.tryParse('${j['at']}') ?? DateTime.now(),
          fileId: j['fileId'] as String?, read: j['read'] == true);
}

class WorkspaceStore extends ChangeNotifier {
  WorkspaceStore._(this.root);

  final Directory root;
  final List<FileMeta> files = [];
  final List<ActivityItem> activity = [];
  String userName = '';

  /// Account the files belong to, or empty when there are no accounts.
  String accountId = '';
  String themeMode = 'system';
  DateTime? lastBackup;

  static const trashDays = 30;
  static const importExtensions = ['docx', 'xlsx', 'pptx', 'csv', 'tsv', 'txt', 'md'];

  Future<void> _queue = Future.value();

  static Future<WorkspaceStore> open(Directory root) async {
    final s = WorkspaceStore._(root);
    await Directory('${root.path}/files').create(recursive: true);
    final index = File('${root.path}/index.json');
    if (await index.exists()) {
      try {
        s._readIndex(jsonDecode(await index.readAsString()) as Map<String, dynamic>);
      } on FormatException {
        // Keep the unreadable index for recovery and rebuild from the folders.
        await index.rename('${root.path}/index.damaged.json');
      }
    }
    await s._recoverOrphans();
    final limit = DateTime.now().subtract(const Duration(days: trashDays));
    for (final f in s.files.where((f) => f.trashedAt != null && f.trashedAt!.isBefore(limit)).toList()) {
      await s.deleteForever(f);
    }
    return s;
  }

  void _readIndex(Map<String, dynamic> j) {
    for (final f in j['files'] as List? ?? const []) {
      files.add(FileMeta.fromJson(Map<String, dynamic>.from(f as Map)));
    }
    for (final a in j['activity'] as List? ?? const []) {
      activity.add(ActivityItem.fromJson(Map<String, dynamic>.from(a as Map)));
    }
    userName = '${j['userName'] ?? ''}';
    themeMode = '${j['themeMode'] ?? 'system'}';
    lastBackup = DateTime.tryParse('${j['lastBackup']}');
  }

  /// Adds files whose folder exists but which the index does not list.
  Future<void> _recoverOrphans() async {
    final known = files.map((f) => f.id).toSet();
    await for (final d in Directory('${root.path}/files').list()) {
      if (d is! Directory) continue;
      final id = d.uri.pathSegments.where((s) => s.isNotEmpty).last;
      if (known.contains(id)) continue;
      final meta = File('${d.path}/meta.json');
      if (!await meta.exists()) continue;
      try {
        files.add(FileMeta.fromJson(jsonDecode(await meta.readAsString()) as Map<String, dynamic>));
      } on FormatException {
        continue;
      }
    }
  }

  String _dir(String id) => '${root.path}/files/$id';

  /// Writes to a temporary file first so a crash never leaves half a file.
  static Future<void> _write(String path, List<int> bytes) async {
    final f = File(path);
    await f.parent.create(recursive: true);
    final tmp = File('$path.tmp');
    await tmp.writeAsBytes(bytes, flush: true);
    await tmp.rename(path);
  }

  Future<T> _serial<T>(Future<T> Function() job) {
    final result = _queue.then((_) => job());
    _queue = result.then((_) {}, onError: (_) {});
    return result;
  }

  /// Waits until everything is written.
  Future<void> flush() => _queue;

  Future<void> saveIndex() {
    notifyListeners();
    final bytes = utf8.encode(jsonEncode({
      'files': [for (final f in files) f.toJson()],
      'activity': [for (final a in activity.take(100)) a.toJson()],
      'userName': userName,
      'themeMode': themeMode,
      'lastBackup': lastBackup?.toIso8601String(),
    }));
    return _serial(() => _write('${root.path}/index.json', bytes));
  }

  // -------------------------------------------------------------- queries

  FileMeta? byId(String? id) => files.where((f) => f.id == id).firstOrNull;
  List<FileMeta> _sorted(Iterable<FileMeta> list, DateTime Function(FileMeta) key) =>
      list.toList()..sort((a, b) => key(b).compareTo(key(a)));
  Iterable<FileMeta> get _live => files.where((f) => f.trashedAt == null);
  List<FileMeta> get recent => _sorted(_live, (f) => f.opened.isAfter(f.modified) ? f.opened : f.modified);
  List<FileMeta> get shared => _sorted(_live.where((f) => f.shares.isNotEmpty), (f) => f.shares.last.at);
  List<FileMeta> get trashed => _sorted(files.where((f) => f.trashedAt != null), (f) => f.trashedAt!);
  int get unread => activity.where((a) => !a.read).length;

  List<FileMeta> search(String query) {
    final words = query.toLowerCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    if (words.isEmpty) return recent;
    final hits = _live.where((f) {
      final hay = '${f.name} ${f.kind.label} ${f.preview}'.toLowerCase();
      return words.every(hay.contains);
    });
    int rank(FileMeta f) => words.every(f.name.toLowerCase().contains) ? 0 : 1;
    return hits.toList()
      ..sort((a, b) => rank(a) != rank(b) ? rank(a) - rank(b) : b.modified.compareTo(a.modified));
  }

  String uniqueName(String base) {
    final names = _live.map((f) => f.name.toLowerCase()).toSet();
    if (!names.contains(base.toLowerCase())) return base;
    var i = 2;
    while (names.contains('$base $i'.toLowerCase())) {
      i++;
    }
    return '$base $i';
  }

  // ------------------------------------------------------------- mutation

  void log(String text, {String? fileId}) {
    activity.insert(0, ActivityItem(text, DateTime.now(), fileId: fileId));
    if (activity.length > 100) activity.removeRange(100, activity.length);
  }

  static String previewOf(FileKind kind, Map<String, dynamic> json) {
    final text = switch (kind) {
      FileKind.document => DocContent.fromJson(json).plainText,
      FileKind.spreadsheet => SheetContent.fromJson(json).plainText,
      FileKind.presentation => DeckContent.fromJson(json).plainText,
    };
    return text.length > 5000 ? text.substring(0, 5000) : text;
  }

  Future<FileMeta> create(FileKind kind, String name, Map<String, dynamic> content,
      {Map<String, Uint8List> assets = const {}, String? note}) async {
    final now = DateTime.now();
    final meta = FileMeta(id: newId(), name: uniqueName(name), kind: kind, created: now, modified: now);
    for (final e in assets.entries) {
      await _write('${_dir(meta.id)}/assets/${e.key}', e.value);
    }
    await save(meta, content, note: note ?? '');
    files.add(meta);
    log(note ?? 'You created ${meta.name}', fileId: meta.id);
    await saveIndex();
    return meta;
  }

  /// Waits for saves that are still being written before reading.
  Future<Map<String, dynamic>> load(FileMeta f) async {
    await _queue;
    return jsonDecode(await File('${_dir(f.id)}/content.json').readAsString()) as Map<String, dynamic>;
  }

  /// Saves a file and records the change in its history.
  Future<void> save(FileMeta f, Map<String, dynamic> content, {String kind = 'edited', String note = ''}) async {
    final before = f.modified;
    f.modified = DateTime.now();
    f.preview = previewOf(f.kind, content);
    final body = jsonEncode(content);
    final meta = utf8.encode(jsonEncode(f.toJson()));
    final by = userName, title = f.name, now = f.modified;
    await _serial(() async {
      await _record(f.id, body, by: by, title: title, now: now, before: before, kind: kind, note: note);
      await _write('${_dir(f.id)}/content.json', utf8.encode(body));
      await _write('${_dir(f.id)}/meta.json', meta);
      await _writeHistory(f.id);
    });
  }

  // -------------------------------------------------------------- history
  //
  // The newest version is content.json itself. When the next one starts, that
  // file is packed away as history/<version id>.gz. history/index.json lists
  // every version, oldest first. Nothing in it is ever removed.

  /// Changes closer together than this are one version...
  static const versionPause = Duration(minutes: 2);

  /// ...unless it would span more than this.
  static const versionLength = Duration(minutes: 10);

  final Map<String, List<FileVersion>> _histories = {};

  /// Files whose next change starts a new version.
  final Set<String> _sealed = {};

  String _snapshot(String id, String version) => '${_dir(id)}/history/$version.gz';

  /// Only call inside [_serial].
  Future<List<FileVersion>> _history(String id) async {
    final known = _histories[id];
    if (known != null) return known;
    final f = File('${_dir(id)}/history/index.json');
    var list = <FileVersion>[];
    if (await f.exists()) {
      try {
        list = _readVersions(await f.readAsString());
      } on FormatException {
        await f.rename('${_dir(id)}/history/index.damaged.json');
      }
    }
    return _histories[id] = list;
  }

  static List<FileVersion> _readVersions(String text) =>
      [for (final v in jsonDecode(text) as List? ?? const []) FileVersion.fromJson(v)].whereType<FileVersion>().toList();

  Future<void> _writeHistory(String id) async =>
      _write('${_dir(id)}/history/index.json', utf8.encode(jsonEncode([for (final v in await _history(id)) v.toJson()])));

  /// Packs content.json away as the last version in [list].
  Future<void> _archive(String id, List<FileVersion> list) async =>
      _write(_snapshot(id, list.last.id), gzip.encode(await File('${_dir(id)}/content.json').readAsBytes()));

  /// Which sheet is in front is not a change to the file.
  static String _comparable(String body) => body.replaceFirst(RegExp(r',"active":\d+\}$'), '}');

  FileVersion _start(String title, DateTime at) => FileVersion(id: newId(), from: at, at: at, by: '', kind: 'start', title: title);

  /// Puts a change that is about to be written in the history.
  Future<void> _record(String id, String body,
      {required String by, required String title, required DateTime now, required DateTime before, required String kind, required String note}) async {
    final list = await _history(id);
    final file = File('${_dir(id)}/content.json');
    FileVersion next(String kind) => FileVersion(id: newId(), from: now, at: now, by: by, account: accountId, kind: kind, title: title, note: note);
    if (!await file.exists()) {
      list.add(next('created'));
      return;
    }
    final same = _comparable(await file.readAsString()) == _comparable(body);
    // Files from before there was a history start with what they held.
    if (list.isEmpty) list.add(_start(title, before));
    final head = list.last;
    if (same && head.title == title && kind == 'edited') return;
    final joins = kind == 'edited' &&
        head.kind == 'edited' &&
        head.label.isEmpty &&
        head.by == by &&
        head.account == accountId &&
        !_sealed.contains(id) &&
        now.difference(head.at).abs() < versionPause &&
        now.difference(head.from).abs() < versionLength;
    if (joins) {
      head
        ..at = now
        ..title = title;
      return;
    }
    await _archive(id, list);
    list.add(next(kind));
    _sealed.remove(id);
  }

  /// Makes the next change to a file start a new version.
  void sealVersion(FileMeta f) => _sealed.add(f.id);

  /// Every version of a file, newest first. The first one is what it holds now.
  Future<List<FileVersion>> history(FileMeta f) => _serial(() async {
        final list = await _history(f.id);
        if (list.isEmpty) {
          list.add(_start(f.name, f.modified));
          await _writeHistory(f.id);
        }
        return list.reversed.toList();
      });

  /// What a file held in a version.
  Future<Map<String, dynamic>> versionContent(FileMeta f, FileVersion v) => _serial(() async {
        final list = await _history(f.id);
        final bytes = list.isEmpty || list.last.id == v.id
            ? await File('${_dir(f.id)}/content.json').readAsBytes()
            : gzip.decode(await File(_snapshot(f.id, v.id)).readAsBytes());
        return jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
      });

  /// Names a version, or the current one when [v] is null.
  Future<void> labelVersion(FileMeta f, String label, [FileVersion? v]) async {
    final all = await history(f);
    final target = v == null ? all.first : all.where((x) => x.id == v.id).firstOrNull;
    if (target == null) return;
    target.label = label.trim();
    await _serial(() => _writeHistory(f.id));
  }

  /// Brings back an old version as the newest one. Later versions are kept.
  Future<void> restoreVersion(FileMeta f, FileVersion v) async {
    await save(f, await versionContent(f, v), kind: 'restored', note: restoredNote(v));
    log('You restored an older version of ${f.name}', fileId: f.id);
    await saveIndex();
  }

  static String restoredNote(FileVersion v) => v.label.isEmpty ? 'Restored the version of ${dateTimeText(v.at)}' : 'Restored \u201c${v.label}\u201d';

  /// Puts the history from a backup beside the one already here. Call before
  /// content.json is replaced with the one from the backup.
  Future<void> _mergeHistory(FileMeta f, ZipReader zip) async {
    final prefix = 'files/${f.id}/history/';
    final index = zip.read('${prefix}index.json');
    var theirs = <FileVersion>[];
    if (index != null) {
      try {
        theirs = _readVersions(utf8.decode(index));
      } on FormatException {
        theirs = [];
      }
    }
    final head = theirs.isEmpty
        ? FileVersion(id: newId(), from: f.modified, at: f.modified, by: '', kind: 'backup', title: f.name)
        : theirs.removeLast();
    final mine = await _history(f.id);
    if (await File('${_dir(f.id)}/content.json').exists()) {
      if (mine.isEmpty) mine.add(_start(byId(f.id)?.name ?? f.name, byId(f.id)?.modified ?? f.modified));
      await _archive(f.id, mine);
    }
    final merged = {for (final v in mine) if (v.id != head.id) v.id: v};
    for (final v in theirs) {
      final data = zip.read('$prefix${v.id}.gz');
      if (data == null) continue;
      // The same version may have gone on after the backup was made.
      final here = merged[v.id];
      if (here != null && !v.at.isAfter(here.at)) continue;
      await _write(_snapshot(f.id, v.id), data);
      merged[v.id] = v;
    }
    _histories[f.id] = [...merged.values.toList()..sort((a, b) => a.at.compareTo(b.at)), head];
    _sealed.add(f.id);
  }

  Future<void> markOpened(FileMeta f) {
    f.opened = DateTime.now();
    return saveIndex();
  }

  Future<void> rename(FileMeta f, String name) async {
    final next = name.trim();
    if (next.isEmpty || next == f.name) return;
    final before = f.name;
    f.name = next;
    final by = userName, now = DateTime.now();
    await _serial(() async {
      final list = await _history(f.id);
      if (list.isEmpty) list.add(_start(before, f.modified));
      final body = await File('${_dir(f.id)}/content.json').readAsString();
      await _record(f.id, body, by: by, title: next, now: now, before: f.modified, kind: 'edited', note: '');
      await _writeHistory(f.id);
      await _write('${_dir(f.id)}/meta.json', utf8.encode(jsonEncode(f.toJson())));
    });
    await saveIndex();
  }

  Future<FileMeta> duplicate(FileMeta f) async {
    final assets = <String, Uint8List>{};
    final dir = Directory('${_dir(f.id)}/assets');
    if (await dir.exists()) {
      await for (final a in dir.list()) {
        if (a is File) assets[a.uri.pathSegments.last] = await a.readAsBytes();
      }
    }
    return create(f.kind, '${f.name} copy', await load(f), assets: assets, note: 'You duplicated ${f.name}');
  }

  Future<void> toggleStar(FileMeta f) {
    f.starred = !f.starred;
    return saveIndex();
  }

  Future<void> trash(FileMeta f) {
    f.trashedAt = DateTime.now();
    log('You moved ${f.name} to Trash');
    return saveIndex();
  }

  Future<void> restore(FileMeta f) {
    f.trashedAt = null;
    log('You restored ${f.name}', fileId: f.id);
    return saveIndex();
  }

  Future<void> deleteForever(FileMeta f) async {
    files.remove(f);
    await _serial(() async {
      _histories.remove(f.id);
      final d = Directory(_dir(f.id));
      if (await d.exists()) await d.delete(recursive: true);
    });
    await saveIndex();
  }

  Future<void> recordShare(FileMeta f, String format) {
    f.shares.add(ShareRecord(format, DateTime.now()));
    log('You shared ${f.name} as $format', fileId: f.id);
    return saveIndex();
  }

  Future<void> markAllRead() {
    for (final a in activity) {
      a.read = true;
    }
    return saveIndex();
  }

  // --------------------------------------------------------------- assets

  static final _assetName = RegExp(r'^[A-Za-z0-9]+\.[a-z]+$');
  File assetFile(String fileId, String name) => File('${_dir(fileId)}/assets/$name');

  Uint8List? asset(String fileId, String name) {
    if (!_assetName.hasMatch(name)) return null;
    final f = assetFile(fileId, name);
    return f.existsSync() ? f.readAsBytesSync() : null;
  }

  Future<String> addAsset(String fileId, Uint8List bytes) async {
    final name = '${newId()}.${imageExtension(bytes)}';
    await _write('${_dir(fileId)}/assets/$name', bytes);
    return name;
  }

  // ------------------------------------------------------ import and backup

  /// File types that can become a file of each kind.
  static const importTypes = {
    FileKind.document: ['docx', 'md', 'txt'],
    FileKind.spreadsheet: ['xlsx', 'csv', 'tsv'],
    FileKind.presentation: ['pptx'],
  };

  Future<FileMeta> importFile(String fileName, Uint8List bytes) async {
    lastImport = null;
    final carried = _carried(bytes);
    if (carried != null) {
      final known = {for (final f in files) f.id};
      final results = await _restore(carried);
      if (results.length == 1) {
        final (:file, :how, :by) = results.single;
        bool existedBefore(FileMeta f) => known.contains(f.id);
        final who = by.isEmpty ? 'someone else' : by;
        lastImport = switch (how) {
          _Relation.behind => 'You already have every change in ${file.name}.',
          _Relation.ahead => existedBefore(file) ? '${file.name} now has the changes by $who.' : null,
          _Relation.apart => '$who also changed ${file.name}. You kept yours; theirs is in version history.',
        };
        if (lastImport != null && how != _Relation.apart) log(lastImport!, fileId: file.id);
        if (how == _Relation.ahead && !existedBefore(file)) log('You imported $fileName', fileId: file.id);
        if (file.trashedAt != null) file.trashedAt = null;
        await saveIndex();
        return file;
      }
    }
    final f = readImport(fileName, bytes);
    return create(f.kind, f.name, f.content, assets: f.assets, note: 'You imported $fileName');
  }

  /// Reads a file from another app without storing it.
  static ({FileKind kind, String name, Map<String, dynamic> content, Map<String, Uint8List> assets}) readImport(String fileName, Uint8List bytes) {
    final dot = fileName.lastIndexOf('.');
    final named = dot < 0 ? '' : fileName.substring(dot + 1).toLowerCase();
    final name = dot <= 0 ? fileName : fileName.substring(0, dot);
    // What the file holds counts, not its name: a file can be renamed.
    final ext = _sniff(bytes, named);
    String text() => utf8.decode(bytes, allowMalformed: true);
    ({FileKind kind, String name, Map<String, dynamic> content, Map<String, Uint8List> assets}) as(FileKind k, Map<String, dynamic> json, [Map<String, Uint8List> assets = const {}]) =>
        (kind: k, name: name, content: json, assets: assets);
    switch (ext) {
      case 'docx':
        final r = importDocx(bytes);
        return as(FileKind.document, r.content.toJson(), r.assets);
      case 'xlsx':
        return as(FileKind.spreadsheet, importXlsx(bytes).content.toJson());
      case 'pptx':
        final r = importPptx(bytes);
        return as(FileKind.presentation, r.content.toJson(), r.assets);
      case 'csv' || 'tsv':
        return as(FileKind.spreadsheet, sheetFromCsv(text()).toJson());
      case 'md':
        return as(FileKind.document, DocContent(blocks: blocksFromMarkdown(text())).toJson());
      case 'txt':
        return as(FileKind.document, DocContent(blocks: blocksFromPlainText(text())).toJson());
      case 'doc' || 'xls' || 'ppt':
        throw FormatException('Older .$ext files are not supported. Save it as .${ext}x and import it again.');
      default:
        throw const FormatException('This file type is not supported. Use Word, Excel, PowerPoint, CSV, Markdown or text.');
    }
  }

  /// The type of a file from its first bytes, or [named] when they do not
  /// tell. Explains files that cannot be imported whatever their name.
  static String _sniff(Uint8List b, String named) {
    bool starts(List<int> sig) => b.length >= sig.length && [for (var i = 0; i < sig.length; i++) b[i] == sig[i]].every((x) => x);
    final as = named.isEmpty ? '' : ' named .$named';
    if (starts('%PDF'.codeUnits)) {
      throw FormatException('This is a PDF file$as. A PDF cannot be edited here. '
          'Export the file as Word, Excel or PowerPoint instead, then import that.');
    }
    if (starts(const [0xD0, 0xCF, 0x11, 0xE0])) {
      throw FormatException('This is an older Office file$as (.doc, .xls or .ppt). Save it as .docx, .xlsx or .pptx and import it again.');
    }
    if (starts(const [0x50, 0x4B, 0x03, 0x04])) {
      final ZipReader zip;
      try {
        zip = ZipReader(b);
      } on FormatException {
        return named;
      }
      final names = zip.names.toSet();
      if (names.contains('word/document.xml')) return 'docx';
      if (names.contains('xl/workbook.xml')) return 'xlsx';
      if (names.contains('ppt/presentation.xml')) return 'pptx';
      if (names.contains('workspace.json')) {
        throw const FormatException('This is a backup of Document files. Restore it from Settings instead of importing it.');
      }
      if (const ['docx', 'xlsx', 'pptx'].contains(named)) {
        throw FormatException('This file$as is a ZIP archive, not ${named == 'docx' ? 'a Word' : named == 'xlsx' ? 'an Excel' : 'a PowerPoint'} file.');
      }
      return named;
    }
    if (const ['docx', 'xlsx', 'pptx'].contains(named)) {
      throw FormatException('This file is named .$named but is not ${named == 'docx' ? 'a Word' : named == 'xlsx' ? 'an Excel' : 'a PowerPoint'} file. '
          'It may be a different kind of file, or it was not saved completely. Export it again and import the new file.');
    }
    return named;
  }

  Future<Uint8List> backup() => _bundle(files);

  /// Files with their history and pictures, as one ZIP.
  Future<Uint8List> _bundle(List<FileMeta> list) async {
    await _queue;
    // A version that was sent or backed up is never added to afterwards.
    _sealed.addAll(list.map((f) => f.id));
    final zip = ZipWriter();
    zip.addText('workspace.json', jsonEncode({'version': 1, 'files': [for (final f in list) f.toJson()]}));
    for (final f in list) {
      await for (final e in Directory(_dir(f.id)).list(recursive: true)) {
        if (e is File && !e.path.endsWith('.tmp')) {
          zip.addBytes('files/${f.id}/${e.path.substring(_dir(f.id).length + 1)}', await e.readAsBytes());
        }
      }
    }
    return zip.build();
  }

  /// The versions of a file in a backup, oldest first. The last one is what
  /// its content.json holds.
  static List<FileVersion> _backupVersions(ZipReader zip, String id) {
    final index = zip.read('files/$id/history/index.json');
    if (index == null) return [];
    try {
      return _readVersions(utf8.decode(index));
    } on FormatException {
      return [];
    }
  }

  /// How the copy of a file in a backup stands to the one here, the way
  /// commits do: only a copy that builds on this one may replace it.
  /// Only call inside [_serial].
  Future<_Relation> _relation(String id, List<FileVersion> theirs, List<int> content) async {
    final here = await File('${_dir(id)}/content.json').readAsString();
    if (_comparable(here) == _comparable(utf8.decode(content, allowMalformed: true))) return _Relation.behind;
    final mine = await _history(id);
    final mineById = {for (final v in mine) v.id: v}, theirsById = {for (final v in theirs) v.id: v};
    // A version id stays the same while one person goes on changing it, so
    // the copy that went on longer is the later one.
    final theirHead = theirs.lastOrNull, myHead = mine.lastOrNull;
    final known = theirHead == null ? null : mineById[theirHead.id];
    if (known != null && !theirHead!.at.isAfter(known.at)) return _Relation.behind;
    final built = myHead == null ? null : theirsById[myHead.id];
    if (built != null && !myHead!.at.isAfter(built.at)) return _Relation.ahead;
    return _Relation.apart;
  }

  /// Keeps the copy of a file in a backup as a version of its own, beside
  /// the current one, which stays as it is. Only call inside [_serial].
  Future<FileVersion> _keepApart(FileMeta here, FileMeta f, ZipReader zip, List<FileVersion> theirs, List<int> content) async {
    final mine = await _history(here.id);
    if (mine.isEmpty) mine.add(_start(here.name, here.modified));
    final head = mine.last;
    final known = {for (final v in mine) v.id: v};
    for (final v in theirs.take(theirs.length - 1)) {
      final had = known[v.id];
      if (had != null && !v.at.isAfter(had.at)) continue;
      // The version here is the current file and is not packed away.
      if (v.id == head.id) continue;
      final data = zip.read('files/${f.id}/history/${v.id}.gz');
      if (data == null) continue;
      await _write(_snapshot(f.id, v.id), data);
      known[v.id] = v;
    }
    final tip = theirs.lastOrNull ?? FileVersion(id: newId(), from: f.modified, at: f.modified, by: '', kind: 'backup', title: f.name);
    final apart = tip.keptApart(known.containsKey(tip.id) ? newId() : tip.id);
    await _write(_snapshot(f.id, apart.id), gzip.encode(content));
    known
      ..remove(head.id)
      ..[apart.id] = apart;
    _histories[f.id] = [...known.values.toList()..sort((a, b) => a.at.compareTo(b.at)), head];
    _sealed.add(f.id);
    await _writeHistory(f.id);
    return apart;
  }

  /// Adds the files from a backup. A file that is here already is replaced
  /// only when the copy in the backup was made from it. When both were
  /// changed, the one here stays and the other is kept in its history.
  Future<({int restored, int apart})> restoreBackup(Uint8List bytes) async {
    final zip = ZipReader(bytes);
    if (zip.read('workspace.json') == null) throw const FormatException('This is not a Document backup.');
    final results = await _restore(zip);
    final restored = results.where((r) => r.how == _Relation.ahead).length;
    final apart = results.where((r) => r.how == _Relation.apart).length;
    if (restored > 0 || apart == 0) log('You restored $restored ${restored == 1 ? 'file' : 'files'} from a backup');
    await saveIndex();
    return (restored: restored, apart: apart);
  }

  /// Brings in the files of a backup or of a shared file, with their history.
  /// Gives each file as it is here afterwards, and how it was brought in.
  Future<List<({FileMeta file, _Relation how, String by})>> _restore(ZipReader zip) async {
    final j = jsonDecode(utf8.decode(zip.read('workspace.json')!)) as Map<String, dynamic>;
    final results = <({FileMeta file, _Relation how, String by})>[];
    for (final raw in j['files'] as List? ?? const []) {
      final f = FileMeta.fromJson(Map<String, dynamic>.from(raw as Map));
      if (!RegExp(r'^[a-z0-9]+$').hasMatch(f.id)) continue;
      final existing = byId(f.id);
      final content = zip.read('files/${f.id}/content.json');
      if (content == null) continue;
      final theirs = _backupVersions(zip, f.id);
      final by = theirs.lastOrNull?.by ?? '';
      final relation = existing == null ? _Relation.ahead : await _serial(() => _relation(f.id, theirs, content));
      if (relation == _Relation.behind) {
        results.add((file: existing!, how: relation, by: by));
        continue;
      }
      final prefix = 'files/${f.id}/assets/';
      for (final n in zip.names.where((n) => n.startsWith(prefix))) {
        final asset = n.substring(prefix.length);
        // Names are unique, so one that is here already holds the same.
        if (_assetName.hasMatch(asset) && (relation == _Relation.ahead || !assetFile(f.id, asset).existsSync())) {
          await _write('${_dir(f.id)}/assets/$asset', zip.read(n)!);
        }
      }
      if (relation == _Relation.apart) {
        final v = await _serial(() => _keepApart(existing!, f, zip, theirs, content));
        log('${v.by.isEmpty ? 'Someone' : v.by} also changed ${existing!.name}. '
            'Your copy was kept and theirs is in its version history.', fileId: f.id);
        results.add((file: existing, how: relation, by: by));
        continue;
      }
      if (existing != null) {
        // How it is kept here is not part of the change.
        f
          ..starred = existing.starred
          ..opened = existing.opened
          ..trashedAt = existing.trashedAt
          ..shares.clear()
          ..shares.addAll(existing.shares);
      }
      await _serial(() async {
        await _mergeHistory(f, zip);
        await _write('${_dir(f.id)}/content.json', content);
        await _write('${_dir(f.id)}/meta.json', utf8.encode(jsonEncode(f.toJson())));
        await _writeHistory(f.id);
      });
      if (existing != null) files.remove(existing);
      files.add(f);
      results.add((file: f, how: relation, by: by));
    }
    return results;
  }

  // ------------------------------------------------- history in Office files
  //
  // A Word, Excel or PowerPoint file exported from here carries the file's
  // history, so whoever imports it gets the same file, and edits from both
  // sides end up in one history. Office apps leave the extra part alone when
  // they open the file; if one saves it, the check no longer matches and the
  // file is imported as an ordinary one.

  static const _historyPart = 'docapp/history.bin';
  static const _checkPart = 'docapp/check.txt';

  /// What an Office file holds apart from the history, to see if it changed.
  static String _fingerprint(ZipReader zip) => [
        for (final n in zip.names.toList()..sort())
          if (n != '[Content_Types].xml' && !n.startsWith('docapp/')) '$n ${crc32(zip.read(n)!)}',
      ].join('\n');

  /// Puts the history of [f] into its exported Office file.
  Future<Uint8List> withHistory(FileMeta f, Uint8List office) async {
    final bundle = await _bundle([f]);
    final zip = ZipReader(office);
    final out = ZipWriter();
    for (final n in zip.names) {
      if (n == '[Content_Types].xml') {
        var types = utf8.decode(zip.read(n)!);
        for (final (ext, type) in const [('bin', 'application/octet-stream'), ('txt', 'text/plain')]) {
          if (!types.contains('Extension="$ext"')) {
            types = types.replaceFirstMapped(RegExp(r'<Types[^>]*>'), (m) => '${m[0]}<Default Extension="$ext" ContentType="$type"/>');
          }
        }
        out.addText(n, types);
      } else {
        out.addBytes(n, zip.read(n)!);
      }
    }
    out
      ..addBytes(_historyPart, bundle)
      ..addText(_checkPart, _fingerprint(zip));
    return out.build();
  }

  /// The history an Office file carries, if it has one and the file was not
  /// changed elsewhere since.
  static ZipReader? _carried(Uint8List bytes) {
    try {
      if (bytes.length < 4 || bytes[0] != 0x50 || bytes[1] != 0x4B) return null;
      final zip = ZipReader(bytes);
      final bundle = zip.read(_historyPart), check = zip.read(_checkPart);
      if (bundle == null || check == null || utf8.decode(check) != _fingerprint(zip)) return null;
      final inner = ZipReader(bundle);
      return inner.read('workspace.json') == null ? null : inner;
    } on Object {
      return null;
    }
  }

  /// What happened to the last imported file, to tell the person.
  String? lastImport;

  /// Makes a new file from an old version, and leaves this one as it is.
  Future<FileMeta> copyVersion(FileMeta f, FileVersion v) async {
    final assets = <String, Uint8List>{};
    final dir = Directory('${_dir(f.id)}/assets');
    if (await dir.exists()) {
      await for (final a in dir.list()) {
        if (a is File) assets[a.uri.pathSegments.last] = await a.readAsBytes();
      }
    }
    final from = v.label.isNotEmpty ? v.label : v.by.isNotEmpty ? 'version by ${v.by}' : 'old version';
    return create(f.kind, '${f.name} ($from)', await versionContent(f, v), assets: assets, note: 'You made a copy of ${f.name} from ${dateTimeText(v.at)}');
  }

  Future<FileMeta> createBlank(FileKind kind) => create(kind, 'Untitled ${kind.label.toLowerCase()}', blankContent(kind));
}

/// The copy of a file in a backup: [behind] adds nothing, [ahead] was made
/// from the one here, [apart] was changed while this one was changed too.
enum _Relation { behind, ahead, apart }

/// An open file: holds its content, undo history and autosave.
class EditorSession<T> extends ChangeNotifier {
  EditorSession(this.store, this.file, this.content, this._decode, this._encode) {
    _current = jsonEncode(_encode(content));
  }

  final WorkspaceStore store;
  final FileMeta file;
  T content;
  final T Function(Map<String, dynamic>) _decode;
  final Map<String, dynamic> Function(T) _encode;

  late String _current;
  final List<String> _undo = [];
  final List<String> _redo = [];
  bool _pending = false;
  bool _disposed = false;
  int _ticket = 0;
  bool saving = false;
  String? saveError;

  /// Increases whenever content is replaced, so editors drop cached state.
  int generation = 0;

  bool get canUndo => _undo.isNotEmpty || _pending;
  bool get canRedo => _redo.isNotEmpty;

  /// Records an edit. Quick successive edits become one undo step.
  void touch({bool now = false}) {
    _pending = true;
    saving = true;
    final ticket = ++_ticket;
    if (now) {
      commit();
    } else {
      Future.delayed(const Duration(milliseconds: 600), () {
        if (ticket == _ticket && !_disposed) commit();
      });
    }
    notifyListeners();
  }

  Future<void> commit() async {
    if (!_pending) return;
    _pending = false;
    final next = jsonEncode(_encode(content));
    if (next != _current) {
      _undo.add(_current);
      if (_undo.length > 60) _undo.removeAt(0);
      _redo.clear();
      _current = next;
    }
    await _save();
  }

  Future<void> _save({String kind = 'edited', String note = ''}) async {
    try {
      await store.save(file, jsonDecode(_current) as Map<String, dynamic>, kind: kind, note: note);
      saveError = null;
    } on FileSystemException catch (e) {
      saveError = e.message;
    }
    saving = _pending;
    if (!_disposed) notifyListeners();
  }

  void _show(String snapshot, {String kind = 'edited', String note = ''}) {
    _current = snapshot;
    content = _decode(jsonDecode(snapshot) as Map<String, dynamic>);
    generation++;
    saving = true;
    _save(kind: kind, note: note);
    notifyListeners();
  }

  /// Goes back to an older version. Undo returns to the content before it.
  void restore(Map<String, dynamic> old, String note) {
    commit();
    _undo.add(_current);
    _redo.clear();
    _show(jsonEncode(old), kind: 'restored', note: note);
  }

  void undo() {
    commit();
    if (_undo.isEmpty) return;
    _redo.add(_current);
    _show(_undo.removeLast());
  }

  void redo() {
    if (_redo.isEmpty) return;
    _undo.add(_current);
    _show(_redo.removeLast());
  }

  /// Saves everything that is still pending and refreshes the file list.
  Future<void> close() async {
    await commit();
    store.sealVersion(file);
    await store.saveIndex();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
