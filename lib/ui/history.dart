/// Version history: who changed a file, when, and what is different.
library;

import '../core/formula.dart';
import '../core/models.dart';
import '../core/store.dart';
import '../core/version_diff.dart';
import '../editors/doc_editor.dart' show PagePreview;
import 'kit.dart';
import 'render.dart';
import 'sheet_grid.dart';

const _red = Color(0xFFD93A3F), _green = Color(0xFF12A56F);

/// Opens the history of a file. Pass the [session] when it is being edited, so
/// that restoring an old version shows up there and can be undone.
Future<void> openHistory(BuildContext context, WorkspaceStore store, FileMeta file, {EditorSession<dynamic>? session}) async {
  await session?.commit();
  if (!context.mounted) return;
  await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => HistoryPage(store: store, file: file, session: session)));
}

/// Asks for a name and gives it to the current state of an open file.
Future<void> nameVersion(BuildContext context, EditorSession<dynamic> session) async {
  final name = await askText(context, 'Name this version', hint: 'For example: Sent to the client');
  if (name == null || name.trim().isEmpty) return;
  await session.commit();
  await session.store.labelVersion(session.file, name);
  if (context.mounted) context.toast('Saved as \u201c${name.trim()}\u201d in the version history');
}

String _title(FileVersion v) => v.label.isNotEmpty
    ? v.label
    : v.apart
        ? v.by.isEmpty ? 'Changes made elsewhere' : 'Changes by ${v.by}'
        : switch (v.kind) {
        'created' => v.note.isEmpty || v.note.startsWith('You created') ? 'Created' : v.note.replaceFirst(RegExp('^You '), '').replaceFirstMapped(RegExp('^.'), (m) => m[0]!.toUpperCase()),
        'start' => 'First recorded version',
        'backup' => 'From a backup',
        'restored' => v.note,
        _ => 'Edited',
      };
Widget _badge(BuildContext context, String text, {bool warn = false}) => Container(
      margin: const EdgeInsets.only(left: 8),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
          color: warn ? Brand.orange.withValues(alpha: 0.16) : context.colors.surfaceContainerHighest, borderRadius: BorderRadius.circular(10)),
      child: Text(text, style: TextStyle(fontSize: 12, color: warn ? Brand.orange : context.colors.primary, fontWeight: FontWeight.w600)),
    );

String _who(FileVersion v, WorkspaceStore s) => v.by.isEmpty ? 'Unknown person' : v.account.isNotEmpty && v.account == s.accountId ? '${v.by} (you)' : v.by;

/// Reads versions once and works out what changed between them.
class _Versions {
  _Versions(this.store, this.file);
  final WorkspaceStore store;
  final FileMeta file;
  final _diffs = <String, Future<VersionDiff>>{};

  Future<VersionDiff> between(FileVersion a, FileVersion b) => _diffs['${a.id} ${b.id} ${b.at}'] ??= () async {
        return VersionDiff.between(file.kind, await store.versionContent(file, a), await store.versionContent(file, b), oldTitle: a.title, newTitle: b.title);
      }();
}

class HistoryPage extends StatefulWidget {
  const HistoryPage({super.key, required this.store, required this.file, this.session});
  final WorkspaceStore store;
  final FileMeta file;
  final EditorSession<dynamic>? session;
  @override
  State<HistoryPage> createState() => _HistoryPageState();
}

class _HistoryPageState extends State<HistoryPage> {
  late final _versions = _Versions(widget.store, widget.file);
  List<FileVersion>? _all;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final all = await widget.store.history(widget.file);
      if (mounted) setState(() => _all = all);
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  Future<void> _open(int i) async {
    await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => _VersionPage(versions: _versions, all: _all!, index: i, session: widget.session)));
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final all = _all;
    return Scaffold(
      appBar: AppBar(title: const Text('Version history')),
      body: _failed
          ? const EmptyState(icon: Icons.history_rounded, title: 'History could not be read', message: 'The file itself is not affected.')
          : all == null
              ? const Center(child: CircularProgressIndicator())
              : Align(
                  alignment: Alignment.topCenter,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 760),
                    child: ListView.builder(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
                      itemCount: all.length + 1,
                      itemBuilder: (context, i) => i == 0 ? _head(all) : _row(all, i - 1),
                    ),
                  ),
                ),
    );
  }

  Widget _head(List<FileVersion> all) => ListenableBuilder(
        listenable: widget.store,
        builder: (context, _) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(widget.file.name, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
          const SizedBox(height: 2),
          Text('${all.length} ${all.length == 1 ? 'version' : 'versions'}', style: TextStyle(color: context.colors.onSurfaceVariant)),
          if (all.any((v) => v.apart))
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Panel(
                padding: const EdgeInsets.all(14),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const Icon(Icons.call_split_rounded, color: Brand.orange),
                  const SizedBox(width: 12),
                  const Expanded(
                      child: Text('Some changes were made elsewhere while this file was also changed here. '
                          'They did not replace your copy. Open one to compare it, restore it, or save it as a separate file.')),
                ]),
              ),
            ),
          if (widget.store.userName.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Panel(
                padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
                child: Row(children: [
                  const Expanded(child: Text('Add your name so new changes show who made them.')),
                  TextButton(
                      onPressed: () async {
                        final n = await askText(context, 'Your name');
                        if (n == null || n.trim().isEmpty) return;
                        widget.store.userName = n.trim();
                        await widget.store.saveIndex();
                      },
                      child: const Text('Add name')),
                ]),
              ),
            ),
        ]),
      );

  Widget _row(List<FileVersion> all, int i) {
    final v = all[i];
    final muted = context.colors.onSurfaceVariant;
    final day = i == 0 || dateText(all[i - 1].at) != dateText(v.at);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (day)
        Padding(
            padding: const EdgeInsets.fromLTRB(4, 20, 4, 8),
            child: Text(dateText(v.at) == dateText(DateTime.now()) ? 'Today' : dateText(v.at), style: TextStyle(fontWeight: FontWeight.w600, color: muted))),
      Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Panel(
          padding: EdgeInsets.zero,
          child: InkWell(
            onTap: () => _open(i),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Row(children: [
                CircleAvatar(
                    radius: 18,
                    backgroundColor: v.by.isEmpty ? muted : Brand.blue,
                    child: v.by.isEmpty
                        ? const Icon(Icons.person_rounded, color: Colors.white, size: 20)
                        : Text(v.by.characters.first.toUpperCase(), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600))),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      if (v.label.isNotEmpty) Padding(padding: const EdgeInsets.only(right: 4), child: Icon(Icons.bookmark_rounded, size: 16, color: context.colors.primary)),
                      Flexible(child: Text(_title(v), maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600))),
                      if (i == 0) _badge(context, 'Current'),
                      if (v.apart) _badge(context, 'Not applied', warn: true),
                    ]),
                    const SizedBox(height: 2),
                    Text('${_who(v, widget.store)}, ${dateTimeText(v.at)}', style: TextStyle(fontSize: 13, color: muted)),
                    if (i + 1 < all.length)
                      FutureBuilder<VersionDiff>(
                        future: _versions.between(all[i + 1], v),
                        builder: (_, s) => Text(s.hasError ? 'Changes could not be read' : s.data?.summary ?? '\u2026', style: TextStyle(fontSize: 13, color: muted)),
                      ),
                  ]),
                ),
                Icon(Icons.chevron_right_rounded, color: muted),
              ]),
            ),
          ),
        ),
      ),
    ]);
  }
}

/// One version: its changes, what it looked like, and a way back to it.
class _VersionPage extends StatefulWidget {
  const _VersionPage({required this.versions, required this.all, required this.index, this.session});
  final _Versions versions;
  final List<FileVersion> all;
  final int index;
  final EditorSession<dynamic>? session;
  @override
  State<_VersionPage> createState() => _VersionPageState();
}

class _VersionPageState extends State<_VersionPage> {
  WorkspaceStore get store => widget.versions.store;
  FileMeta get file => widget.versions.file;
  List<FileVersion> get all => widget.all;
  FileVersion get v => all[widget.index];
  bool get _isNow => widget.index == 0;

  bool _preview = false;

  /// Version to compare with, or null for the very first one.
  late int? _other = v.apart ? 0 : widget.index + 1 < all.length ? widget.index + 1 : null;
  late final Future<Map<String, dynamic>> _content = store.versionContent(file, v);

  Future<void> _restore() async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(v.apart ? 'Use these changes?' : 'Restore this version?'),
        content: Text(v.apart
            ? '${file.name} becomes the copy ${_who(v, store)} saved on ${dateTimeText(v.at)}. The current version stays in the history.'
            : '${file.name} goes back to how it was on ${dateTimeText(v.at)}. The current version stays in the history.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Restore')),
        ],
      ),
    );
    if (yes != true || !mounted) return;
    final session = widget.session;
    try {
      if (session == null) {
        await store.restoreVersion(file, v);
      } else {
        session.restore(await store.versionContent(file, v), WorkspaceStore.restoredNote(v));
      }
    } catch (_) {
      if (mounted) context.toast('This version could not be restored.');
      return;
    }
    if (!mounted) return;
    context.toast('Version restored');
    Navigator.pop(context);
    // Back to the open file, where the result can be seen.
    if (session != null) Navigator.pop(context);
  }

  Future<void> _copy() async {
    try {
      final f = await store.copyVersion(file, v);
      if (mounted) context.toast('Saved as ${f.name}');
    } catch (_) {
      if (mounted) context.toast('This version could not be copied.');
    }
  }

  Future<void> _rename() async {
    final n = await askText(context, 'Name this version', initial: v.label);
    if (n == null) return;
    await store.labelVersion(file, n, v);
    if (mounted) setState(() {});
  }

  Future<void> _chooseOther() async {
    final to = await pickFrom<int>(context, 'Compare with', [
      for (final (i, x) in all.indexed)
        if (i != widget.index)
          MenuEntry(i, '${i == 0 ? 'Current version' : _title(x)}, ${dateTimeText(x.at)}${i == widget.index + 1 ? ' (the one before)' : ''}', null, selected: i == _other),
    ]);
    if (to != null && mounted) setState(() => _other = to);
  }

  String _short(int i) => i == 0 ? 'the current version' : i == widget.index + 1 ? 'the version before' : dateTimeText(all[i].at);

  @override
  Widget build(BuildContext context) {
    final muted = context.colors.onSurfaceVariant;
    return Scaffold(
      appBar: AppBar(
        title: Text(_title(v), maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          IconButton(tooltip: 'Name this version', icon: const Icon(Icons.bookmark_add_outlined), onPressed: _rename),
          if (!_isNow) IconButton(tooltip: 'Save as a copy', icon: const Icon(Icons.file_copy_outlined), onPressed: _copy),
          if (!_isNow) Padding(padding: const EdgeInsets.only(left: 4, right: 12), child: FilledButton(onPressed: _restore, child: const Text('Restore'))),
        ],
      ),
      body: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${_who(v, store)}, ${dateTimeText(v.at)}${timeText(v.from) == timeText(v.at) ? '' : ' (started ${timeText(v.from)})'}', style: TextStyle(color: muted)),
            const SizedBox(height: 8),
            Wrap(spacing: 10, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
              ChoiceChip(label: const Text('Changes'), selected: !_preview, onSelected: (_) => setState(() => _preview = false)),
              ChoiceChip(label: const Text('Full version'), selected: _preview, onSelected: (_) => setState(() => _preview = true)),
              if (!_preview && _other != null)
                TextButton.icon(onPressed: _chooseOther, icon: const Icon(Icons.compare_arrows_rounded), label: Text('Compared with ${_short(_other!)}')),
            ]),
          ]),
        ),
        Expanded(child: _preview ? _full() : _changes()),
      ]),
    );
  }

  Widget _changes() {
    final other = _other;
    if (other == null) {
      return EmptyState(
          icon: Icons.history_rounded,
          title: v.kind == 'start' ? 'History starts here' : 'This is the first version',
          message: 'There is nothing earlier to compare it with.',
          action: all.length > 1 ? 'Compare with the current version' : null,
          onAction: () => setState(() => _other = 0));
    }
    // Reads from the older version to the newer one, and for changes that
    // were not applied, from the current file to what using them would give.
    final mineFirst = v.apart ? other == 0 : other > widget.index;
    final old = all[mineFirst ? other : widget.index], now = all[mineFirst ? widget.index : other];
    return FutureBuilder<VersionDiff>(
      key: ValueKey('${old.id} ${now.id}'),
      future: widget.versions.between(old, now),
      builder: (context, s) {
        if (s.hasError) return const EmptyState(icon: Icons.error_outline_rounded, title: 'Changes could not be read', message: 'The saved copy of this version may be damaged.');
        final d = s.data;
        if (d == null) return const Center(child: CircularProgressIndicator());
        if (d.changes.isEmpty) return const EmptyState(icon: Icons.check_rounded, title: 'No visible changes', message: 'Both versions show the same.');
        return Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 820),
            child: ListView.builder(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 40),
              itemCount: d.changes.length + 1,
              itemBuilder: (_, i) => i == 0
                  ? Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Text('From ${dateTimeText(old.at)} to ${dateTimeText(now.at)}: ${d.summary}', style: TextStyle(color: context.colors.onSurfaceVariant)))
                  : _ChangeCard(d.changes[i - 1]),
            ),
          ),
        );
      },
    );
  }

  Widget _full() => FutureBuilder<Map<String, dynamic>>(
        future: _content,
        builder: (context, s) => s.hasError
            ? const EmptyState(icon: Icons.error_outline_rounded, title: 'This version could not be read', message: 'Its saved copy may be damaged.')
            : s.data == null
                ? const Center(child: CircularProgressIndicator())
                : _VersionView(store: store, file: file, json: s.data!),
      );
}

class _ChangeCard extends StatelessWidget {
  const _ChangeCard(this.change);
  final Change change;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final (color, word) = switch (change.kind) {
      ChangeKind.added => (_green, 'Added'),
      ChangeKind.removed => (_red, 'Removed'),
      ChangeKind.changed => (Brand.blue, 'Changed'),
      ChangeKind.moved => (Brand.orange, 'Moved'),
    };
    // Between two edits only the nearest text is needed.
    String near(int i) {
      final t = change.text[i].text;
      if (t.length <= 160 || change.text.length == 1) return t;
      final first = i == 0, last = i == change.text.length - 1;
      return '${first ? '' : t.substring(0, 60)} \u2026 ${last ? '' : t.substring(t.length - 60)}';
    }

    final touched = change.text.any((p) => p.kind != PartKind.same);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Panel(
        padding: EdgeInsets.zero,
        child: Container(
          decoration: BoxDecoration(border: Border(left: BorderSide(color: color, width: 4))),
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              Expanded(child: Text(change.place, style: const TextStyle(fontWeight: FontWeight.w600))),
              Text(word, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: color)),
            ]),
            if (change.text.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text.rich(
                  TextSpan(children: [
                    for (var i = 0; i < change.text.length; i++)
                      switch (change.text[i].kind) {
                        PartKind.same => TextSpan(text: near(i)),
                        PartKind.added => TextSpan(
                            text: change.text[i].text,
                            semanticsLabel: 'added: ${change.text[i].text}',
                            style: TextStyle(backgroundColor: _green.withValues(alpha: dark ? 0.35 : 0.2))),
                        // Struck through as well, so it does not depend on colour.
                        PartKind.removed => TextSpan(
                            text: change.text[i].text,
                            semanticsLabel: 'removed: ${change.text[i].text}',
                            style: TextStyle(backgroundColor: _red.withValues(alpha: dark ? 0.35 : 0.16), decoration: TextDecoration.lineThrough)),
                      },
                  ]),
                  maxLines: touched ? 30 : 3,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(height: 1.45, color: touched ? null : context.colors.onSurfaceVariant),
                ),
              ),
            for (final d in change.details) Padding(padding: const EdgeInsets.only(top: 4), child: Text(d, style: TextStyle(fontSize: 13, color: context.colors.onSurfaceVariant))),
          ]),
        ),
      ),
    );
  }
}

/// A whole version, to look at only.
class _VersionView extends StatefulWidget {
  const _VersionView({required this.store, required this.file, required this.json});
  final WorkspaceStore store;
  final FileMeta file;
  final Map<String, dynamic> json;
  @override
  State<_VersionView> createState() => _VersionViewState();
}

class _VersionViewState extends State<_VersionView> {
  late final _images = ImageCache2(widget.store, widget.file.id);
  late final _content = switch (widget.file.kind) {
    FileKind.document => DocContent.fromJson(widget.json),
    FileKind.spreadsheet => SheetContent.fromJson(widget.json),
    FileKind.presentation => DeckContent.fromJson(widget.json),
  };
  SheetEngine? _engine;

  @override
  void dispose() {
    _images.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => switch (_content) {
        final DocContent doc => ListenableBuilder(listenable: _images, builder: (_, _) => PagePreview(doc: doc, images: _images, bare: true)),
        final SheetContent book => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (book.tabs.length > 1)
              SizedBox(
                height: 48,
                child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4), children: [
                  for (final (i, t) in book.tabs.indexed)
                    Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: ChoiceChip(label: Text(t.name), selected: i == book.active, onSelected: (_) => setState(() => book.active = i))),
                ]),
              ),
            Expanded(
              child: Container(
                color: context.colors.surface,
                alignment: Alignment.topLeft,
                child: SheetGrid(key: ObjectKey(book.tab), tab: book.tab, engine: _engine ??= SheetEngine(book), charts: true),
              ),
            ),
          ]),
        final DeckContent deck => ListView.separated(
            padding: const EdgeInsets.all(16),
            itemCount: deck.slides.length,
            separatorBuilder: (_, _) => const SizedBox(height: 16),
            itemBuilder: (_, i) => Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 760),
                child: SlideView(slide: deck.slides[i], theme: deck.theme, images: _images),
              ),
            ),
          ),
        _ => const SizedBox.shrink(),
      };
}
