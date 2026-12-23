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

const _red = Color(0xFFDC2626), _green = Color(0xFF0E9F6E);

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

String _who(FileVersion v, WorkspaceStore s) => v.by.isEmpty ? 'Unknown person' : v.account.isNotEmpty && v.account == s.accountId ? '${v.by} (you)' : v.by;

/// Short form of a version id, like a short commit hash. Ids start with the
/// time, so the end is what tells them apart.
String _shortId(FileVersion v) => v.id.length > 7 ? v.id.substring(v.id.length - 7) : v.id;

/// How long a version was being worked on, or empty for a single save.
String _span(FileVersion v) {
  final d = v.at.difference(v.from);
  if (d.inMinutes < 1) return '';
  return d.inMinutes == 1 ? '1 min of edits' : '${d.inMinutes} mins of edits';
}

IconData _kindIcon(FileVersion v) => v.apart
    ? Icons.call_split_rounded
    : v.label.isNotEmpty
        ? Icons.bookmark_rounded
        : switch (v.kind) {
            'created' => Icons.add_circle_outline_rounded,
            'restored' => Icons.restore_rounded,
            'backup' => Icons.cloud_download_outlined,
            'start' => Icons.flag_outlined,
            _ => Icons.edit_outlined,
          };

const _avatarColors = [Color(0xFF087F9E), Color(0xFF0E9F6E), Color(0xFFF2620F), Color(0xFFDB2777), Color(0xFF2563EB), Color(0xFF155E75), Color(0xFFCA8A04)];

/// A round picture with the first letter of a name, in a colour of its own.
class _Avatar extends StatelessWidget {
  const _Avatar(this.name, {this.size = 36});
  final String name;
  final double size;
  @override
  Widget build(BuildContext context) {
    final color = name.isEmpty ? context.colors.onSurfaceVariant : _avatarColors[name.codeUnits.fold(0, (a, b) => a + b) % _avatarColors.length];
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: color, shape: BoxShape.circle, border: Border.all(color: context.colors.surface, width: size > 30 ? 2 : 1.5)),
      child: name.isEmpty
          ? Icon(Icons.person_rounded, color: Colors.white, size: size * 0.55)
          : Text(name.characters.first.toUpperCase(), style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: size * 0.42)),
    );
  }
}

Widget _badge(BuildContext context, String text, {Color? color, IconData? icon}) {
  final c = color ?? context.colors.primary;
  return Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
    decoration: BoxDecoration(color: c.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(999)),
    child: Row(mainAxisSize: MainAxisSize.min, children: [
      if (icon != null) Padding(padding: const EdgeInsets.only(right: 4), child: Icon(icon, size: 13, color: c)),
      Text(text, style: TextStyle(fontSize: 12, color: c, fontWeight: FontWeight.w700)),
    ]),
  );
}

/// The id of a version, in a small box like a commit hash.
Widget _idChip(BuildContext context, FileVersion v) => Tooltip(
      message: 'Version ${v.id}',
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
        decoration: BoxDecoration(
            color: context.colors.surfaceContainer, borderRadius: BorderRadius.circular(6), border: Border.all(color: context.colors.outlineVariant)),
        child: Text(_shortId(v),
            style: TextStyle(fontFamily: 'monospace', fontFamilyFallback: const ['Menlo', 'Courier'], fontSize: 12, color: context.colors.onSurfaceVariant)),
      ),
    );

(Color, String, IconData) _changeLook(ChangeKind k) => switch (k) {
      ChangeKind.added => (_green, 'Added', Icons.add_rounded),
      ChangeKind.removed => (_red, 'Removed', Icons.remove_rounded),
      ChangeKind.changed => (Brand.blue, 'Changed', Icons.edit_rounded),
      ChangeKind.moved => (Brand.orange, 'Moved', Icons.swap_vert_rounded),
    };

/// Counts of each kind of change, as small coloured marks.
class _DiffMarks extends StatelessWidget {
  const _DiffMarks(this.diff);
  final VersionDiff diff;
  @override
  Widget build(BuildContext context) => Wrap(spacing: 6, runSpacing: 4, children: [
        for (final k in ChangeKind.values)
          if (diff.changes.where((c) => c.kind == k).length case final n when n > 0)
            Tooltip(
              message: '$n ${_changeLook(k).$2.toLowerCase()}',
              child: Text('${switch (k) { ChangeKind.added => '+', ChangeKind.removed => '\u2212', ChangeKind.changed => '~', ChangeKind.moved => '\u2195' }}$n',
                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: _changeLook(k).$1)),
            ),
      ]);
}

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
  bool _namedOnly = false;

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
    final shown = all == null ? const <int>[] : [for (var i = 0; i < all.length; i++) if (!_namedOnly || all[i].label.isNotEmpty || i == 0) i];
    return Scaffold(
      backgroundColor: Colors.transparent,
      appBar: AppBar(title: const Text('Version history')),
      body: AppBackground(child: _failed
          ? const EmptyState(icon: Icons.history_rounded, title: 'History could not be read', message: 'The file itself is not affected.')
          : all == null
              ? const Center(child: CircularProgressIndicator())
              : Align(
                  alignment: Alignment.topCenter,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 880),
                    child: ListView.builder(
                      padding: const EdgeInsets.fromLTRB(14, 14, 14, 40),
                      itemCount: shown.length + 1,
                      // The first rows come in one after another; rows
                      // scrolled to later just rise into place.
                      itemBuilder: (context, n) => Reveal(order: n < 12 ? n : 0, distance: 10, child: n == 0 ? _head(all) : _row(all, shown, n - 1)),
                    ),
                  ),
                )),
    );
  }

  Widget _stat(IconData icon, String text) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
        decoration: BoxDecoration(color: context.colors.surfaceContainer, borderRadius: BorderRadius.circular(999)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 15, color: context.colors.onSurfaceVariant),
          const SizedBox(width: 6),
          Text(text, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: context.colors.onSurface)),
        ]),
      );

  Widget _head(List<FileVersion> all) => ListenableBuilder(
        listenable: widget.store,
        builder: (context, _) {
          final people = <String>{for (final v in all) if (v.by.isNotEmpty) v.by}.toList();
          final named = all.where((v) => v.label.isNotEmpty).length;
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Panel(
              padding: const EdgeInsets.all(14),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  KindIcon(widget.file.kind, size: 40),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(widget.file.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.titleLarge),
                      const SizedBox(height: 4),
                      Text('${widget.file.kind.label} \u00b7 last changed ${timeAgo(all.first.at)}', style: TextStyle(fontSize: 13.5, color: context.colors.onSurfaceVariant)),
                    ]),
                  ),
                  if (people.isNotEmpty)
                    Tooltip(
                      message: people.join(', '),
                      child: SizedBox(
                        width: 32.0 + 20 * (people.take(4).length - 1),
                        height: 32,
                        child: Stack(children: [
                          for (final (i, p) in people.take(4).indexed) Positioned(left: 20.0 * i, child: _Avatar(p, size: 32)),
                        ]),
                      ),
                    ),
                ]),
                const SizedBox(height: 10),
                Wrap(spacing: 6, runSpacing: 6, children: [
                  _stat(Icons.history_rounded, '${all.length} ${all.length == 1 ? 'version' : 'versions'}'),
                  _stat(Icons.people_outline_rounded, '${people.length} ${people.length == 1 ? 'person' : 'people'}'),
                  _stat(Icons.bookmark_border_rounded, '$named named'),
                ]),
              ]),
            ),
            if (widget.store.userName.isEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Panel(
                  padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
                  child: Row(children: [
                    Icon(Icons.badge_outlined, color: context.colors.primary),
                    const SizedBox(width: 12),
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
            if (all.any((v) => v.apart))
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: Brand.orange.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(Brand.radius),
                    border: Border.all(color: Brand.orange.withValues(alpha: 0.3)),
                  ),
                  child: const Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Icon(Icons.call_split_rounded, color: Brand.orange),
                    SizedBox(width: 12),
                    Expanded(
                        child: Text('Some changes were made elsewhere while this file was also changed here. '
                            'They did not replace your copy. Open one to compare it, restore it, or save it as a separate file.',
                            style: TextStyle(height: 1.45))),
                  ]),
                ),
              ),
            const SizedBox(height: 14),
            Row(children: [
              Expanded(child: Text('Timeline', style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700))),
              if (named > 0)
                SegmentedButton<bool>(
                  showSelectedIcon: false,
                  style: SegmentedButton.styleFrom(visualDensity: VisualDensity.compact),
                  segments: const [ButtonSegment(value: false, label: Text('All')), ButtonSegment(value: true, label: Text('Named'))],
                  selected: {_namedOnly},
                  onSelectionChanged: (v) => setState(() => _namedOnly = v.first),
                ),
            ]),
          ]);
        },
      );

  Widget _row(List<FileVersion> all, List<int> shown, int n) {
    final i = shown[n];
    final v = all[i];
    final muted = context.colors.onSurfaceVariant;
    final day = n == 0 || dateText(all[shown[n - 1]].at) != dateText(v.at);
    final lastOfDay = n == shown.length - 1 || dateText(all[shown[n + 1]].at) != dateText(v.at);
    final node = v.apart ? Brand.orange : i == 0 ? context.colors.primary : v.label.isNotEmpty ? context.colors.secondary : context.colors.outline;
    final span = _span(v);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (day)
        Padding(
          padding: const EdgeInsets.fromLTRB(2, 10, 4, 6),
          child: Row(children: [
            Icon(Icons.calendar_today_rounded, size: 14, color: muted),
            const SizedBox(width: 8),
            Text(dateText(v.at) == dateText(DateTime.now()) ? 'Today' : dateText(v.at), style: TextStyle(fontWeight: FontWeight.w700, color: muted)),
          ]),
        ),
      IntrinsicHeight(
        child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          // The line that joins versions, with a mark for each one.
          SizedBox(
            width: 36,
            child: Stack(alignment: Alignment.topCenter, children: [
              Positioned(top: 0, bottom: lastOfDay ? null : 0, height: lastOfDay ? 26 : null, child: Container(width: 2, color: context.colors.outlineVariant)),
              Positioned(
                top: 14,
                child: Container(
                  width: 24,
                  height: 24,
                  decoration: BoxDecoration(
                    color: i == 0 ? node : context.colors.surface,
                    shape: BoxShape.circle,
                    border: Border.all(color: node, width: 2),
                  ),
                  child: Icon(_kindIcon(v), size: 14, color: i == 0 ? context.colors.onPrimary : node),
                ),
              ),
            ]),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Panel(
                padding: EdgeInsets.zero,
                child: InkWell(
                  onTap: () => _open(i),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
                    child: Row(children: [
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Wrap(spacing: 8, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
                            Text(_title(v), maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
                            if (i == 0) _badge(context, 'Current'),
                            if (v.apart) _badge(context, 'Not applied', color: Brand.orange),
                            if (v.label.isNotEmpty) _badge(context, 'Named', color: context.colors.secondary, icon: Icons.bookmark_rounded),
                          ]),
                          const SizedBox(height: 5),
                          Row(children: [
                            _Avatar(v.by, size: 20),
                            const SizedBox(width: 8),
                            Flexible(
                              child: Text('${_who(v, widget.store)}, ${timeText(v.at)}${span.isEmpty ? '' : ' \u00b7 $span'}',
                                  maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, color: muted)),
                            ),
                          ]),
                          if (i + 1 < all.length)
                            Padding(
                              padding: const EdgeInsets.only(top: 5),
                              child: FutureBuilder<VersionDiff>(
                                future: _versions.between(all[i + 1], v),
                                builder: (_, s) {
                                  final d = s.data;
                                  if (s.hasError) return Text('Changes could not be read', style: TextStyle(fontSize: 13, color: muted));
                                  if (d == null) return Text('\u2026', style: TextStyle(fontSize: 13, color: muted));
                                  return Wrap(spacing: 10, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                                    _DiffMarks(d),
                                    Text(d.summary, style: TextStyle(fontSize: 13, color: muted)),
                                  ]);
                                },
                              ),
                            ),
                        ]),
                      ),
                      const SizedBox(width: 8),
                      Column(crossAxisAlignment: CrossAxisAlignment.end, mainAxisAlignment: MainAxisAlignment.center, children: [
                        _idChip(context, v),
                        const SizedBox(height: 6),
                        Icon(Icons.chevron_right_rounded, color: muted, size: 20),
                      ]),
                    ]),
                  ),
                ),
              ),
            ),
          ),
        ]),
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
    final yes = await popDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        icon: Icon(v.apart ? Icons.call_merge_rounded : Icons.restore_rounded, color: c.colors.primary),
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

  Widget _info(String label, Widget value) => Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        Text(label.toUpperCase(), style: TextStyle(fontSize: 10.5, letterSpacing: 0.9, fontWeight: FontWeight.w700, color: context.colors.onSurfaceVariant)),
        const SizedBox(height: 4),
        value,
      ]);

  Widget _header(bool wide) {
    final muted = context.colors.onSurfaceVariant;
    final span = _span(v);
    final restore = FilledButton.icon(onPressed: _restore, icon: const Icon(Icons.restore_rounded, size: 18), label: const Text('Restore'));
    // On phones the main action comes first, where the thumb reaches it.
    final actions = Wrap(spacing: 8, runSpacing: 8, alignment: wide ? WrapAlignment.end : WrapAlignment.start, children: [
      if (!_isNow && !wide) restore,
      OutlinedButton.icon(onPressed: _rename, icon: const Icon(Icons.bookmark_add_outlined, size: 18), label: Text(v.label.isEmpty ? 'Name it' : 'Rename')),
      if (!_isNow) OutlinedButton.icon(onPressed: _copy, icon: const Icon(Icons.file_copy_outlined, size: 18), label: const Text('Save as a copy')),
      if (!_isNow && wide) restore,
    ]);
    final title = Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      _Avatar(v.by, size: 36),
      const SizedBox(width: 12),
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Wrap(spacing: 8, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
            Text(_title(v), style: Theme.of(context).textTheme.titleLarge),
            if (_isNow) _badge(context, 'Current'),
            if (v.apart) _badge(context, 'Not applied', color: Brand.orange),
            if (v.label.isNotEmpty) _badge(context, 'Named', color: context.colors.secondary, icon: Icons.bookmark_rounded),
          ]),
          const SizedBox(height: 4),
          Text('${_who(v, store)}, ${dateTimeText(v.at)}${timeText(v.from) == timeText(v.at) ? '' : ' (started ${timeText(v.from)})'}',
              style: TextStyle(color: muted)),
        ]),
      ),
      if (wide) ...[const SizedBox(width: 16), actions],
    ]);
    return Panel(
      padding: const EdgeInsets.all(14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        title,
        if (!wide) ...[const SizedBox(height: 10), Align(alignment: Alignment.centerLeft, child: actions)],
        const SizedBox(height: 10),
        const Divider(),
        const SizedBox(height: 10),
        Wrap(spacing: 28, runSpacing: 10, children: [
          _info('Version', _idChip(context, v)),
          _info('Saved', Text(timeAgo(v.at), style: const TextStyle(fontWeight: FontWeight.w600))),
          if (span.isNotEmpty) _info('Editing', Text(span, style: const TextStyle(fontWeight: FontWeight.w600))),
          _info('File name', Text(v.title, style: const TextStyle(fontWeight: FontWeight.w600))),
          _info('Position', Text('${all.length - widget.index} of ${all.length}', style: const TextStyle(fontWeight: FontWeight.w600))),
        ]),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Version details')),
        body: LayoutBuilder(builder: (context, box) {
          final wide = box.maxWidth >= 760;
          final pad = wide ? 18.0 : 12.0;
          final tabs = Wrap(spacing: 12, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
            SegmentedButton<bool>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: false, icon: Icon(Icons.difference_outlined, size: 18), label: Text('Changes')),
                ButtonSegment(value: true, icon: Icon(Icons.visibility_outlined, size: 18), label: Text('Full version')),
              ],
              selected: {_preview},
              onSelectionChanged: (s) => setState(() => _preview = s.first),
            ),
            if (!_preview && _other != null)
              TextButton.icon(onPressed: _chooseOther, icon: const Icon(Icons.compare_arrows_rounded), label: Text('Compared with ${_short(_other!)}')),
          ]);
          // The changes scroll with the header above them. A whole version
          // needs the room of the screen, so only the tabs stay above it.
          if (!_preview) {
            return Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 980),
                child: _changes(pad, [_header(wide), const SizedBox(height: 12), tabs, const SizedBox(height: 10)]),
              ),
            );
          }
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Padding(padding: EdgeInsets.fromLTRB(pad, 14, pad, 12), child: tabs),
            Expanded(child: _full()),
          ]);
        }),
      );

  Widget _changes(double pad, List<Widget> top) {
    Widget list(List<Widget> rest) => ListView(padding: EdgeInsets.fromLTRB(pad, 12, pad, 32), children: [...top, ...rest]);
    Widget empty(Widget state) => list([SizedBox(height: 340, child: state)]);
    final other = _other;
    if (other == null) {
      return empty(EmptyState(
          icon: Icons.history_rounded,
          title: v.kind == 'start' ? 'History starts here' : 'This is the first version',
          message: 'There is nothing earlier to compare it with.',
          action: all.length > 1 ? 'Compare with the current version' : null,
          onAction: () => setState(() => _other = 0)));
    }
    // Reads from the older version to the newer one, and for changes that
    // were not applied, from the current file to what using them would give.
    final mineFirst = v.apart ? other == 0 : other > widget.index;
    final old = all[mineFirst ? other : widget.index], now = all[mineFirst ? widget.index : other];
    return FutureBuilder<VersionDiff>(
      key: ValueKey('${old.id} ${now.id}'),
      future: widget.versions.between(old, now),
      builder: (context, s) {
        if (s.hasError) {
          return empty(const EmptyState(icon: Icons.error_outline_rounded, title: 'Changes could not be read', message: 'The saved copy of this version may be damaged.'));
        }
        final d = s.data;
        if (d == null) return empty(const Center(child: CircularProgressIndicator()));
        if (d.changes.isEmpty) return empty(const EmptyState(icon: Icons.check_rounded, title: 'No visible changes', message: 'Both versions show the same.'));
        return list([_overview(d, old, now), for (final c in d.changes) _ChangeCard(c)]);
      },
    );
  }

  /// How many things changed of each kind, and between which versions.
  Widget _overview(VersionDiff d, FileVersion old, FileVersion now) {
    Widget tile(ChangeKind k) {
      final (color, word, icon) = _changeLook(k);
      final n = d.changes.where((c) => c.kind == k).length;
      return Container(
        constraints: const BoxConstraints(minWidth: 112),
        padding: const EdgeInsets.fromLTRB(10, 8, 14, 8),
        decoration: BoxDecoration(
          color: n == 0 ? context.colors.surface : color.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(Brand.smallRadius),
          border: Border.all(color: n == 0 ? context.colors.outlineVariant : color.withValues(alpha: 0.3)),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 18, color: n == 0 ? context.colors.outline : color),
          const SizedBox(width: 10),
          Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('$n', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: n == 0 ? context.colors.onSurfaceVariant : color)),
            Text(word.toLowerCase(), style: TextStyle(fontSize: 12, color: context.colors.onSurfaceVariant)),
          ]),
        ]),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Wrap(spacing: 10, runSpacing: 10, children: [for (final k in ChangeKind.values) tile(k)]),
        const SizedBox(height: 12),
        Text('From ${dateTimeText(old.at)} to ${dateTimeText(now.at)}: ${d.summary}', style: TextStyle(fontSize: 13, color: context.colors.onSurfaceVariant)),
      ]),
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
    final (color, word, icon) = _changeLook(change.kind);
    // Between two edits only the nearest text is needed.
    String near(int i) {
      final t = change.text[i].text;
      if (t.length <= 160 || change.text.length == 1) return t;
      final first = i == 0, last = i == change.text.length - 1;
      return '${first ? '' : t.substring(0, 60)} \u2026 ${last ? '' : t.substring(t.length - 60)}';
    }

    final touched = change.text.any((p) => p.kind != PartKind.same);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Panel(
        padding: EdgeInsets.zero,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Container(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
            decoration: BoxDecoration(
              color: color.withValues(alpha: dark ? 0.14 : 0.06),
              border: Border(bottom: BorderSide(color: context.colors.outlineVariant)),
            ),
            child: Row(children: [
              Container(
                width: 24,
                height: 24,
                decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(7)),
                child: Icon(icon, size: 16, color: Colors.white),
              ),
              const SizedBox(width: 10),
              Expanded(child: Text(change.place, style: const TextStyle(fontWeight: FontWeight.w700))),
              _badge(context, word, color: color),
            ]),
          ),
          if (change.text.isNotEmpty || change.details.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                if (change.text.isNotEmpty)
                  Text.rich(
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
                    style: TextStyle(fontSize: 14.5, height: 1.55, color: touched ? null : context.colors.onSurfaceVariant),
                  ),
                for (final d in change.details)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Row(children: [
                      Icon(Icons.tune_rounded, size: 14, color: context.colors.onSurfaceVariant),
                      const SizedBox(width: 6),
                      Expanded(child: Text(d, style: TextStyle(fontSize: 13, color: context.colors.onSurfaceVariant))),
                    ]),
                  ),
              ]),
            ),
        ]),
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
