import 'dart:math' as math;

import '../core/formula.dart';
import '../core/models.dart';
import '../core/store.dart';
import '../core/templates.dart';
import 'account.dart';
import 'actions.dart';
import 'kit.dart';
import 'open_file.dart';
import 'render.dart';

class FileRow extends StatelessWidget {
  const FileRow(this.file, {super.key, this.subtitle});
  final FileMeta file;
  final String? subtitle;
  @override
  Widget build(BuildContext context) => ListTile(
        contentPadding: const EdgeInsets.only(left: 12, right: 4),
        minVerticalPadding: 4,
        dense: true,
        leading: KindIcon(file.kind, size: 34),
        title: Row(children: [
          Flexible(child: Text(file.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600))),
          if (file.starred) const Padding(padding: EdgeInsets.only(left: 6), child: Icon(Icons.star_rounded, size: 16, color: Color(0xFFF5B700), semanticLabel: 'Starred')),
        ]),
        subtitle: Text(subtitle ?? 'Edited ${timeAgo(file.modified)}', maxLines: 1, overflow: TextOverflow.ellipsis),
        trailing: IconButton(tooltip: 'Options for ${file.name}', icon: const Icon(Icons.more_horiz_rounded), onPressed: () => fileMenu(context, file)),
        onTap: () => file.trashedAt == null ? openFile(context, file) : fileMenu(context, file),
        onLongPress: () => fileMenu(context, file),
      );
}

/// A list of files with filters by kind. Used by Recent, Shared, Trash, search.
class FilesPage extends StatefulWidget {
  const FilesPage({super.key, required this.title, required this.files, required this.empty, this.subtitle, this.trailing, this.showStarred = false});
  final String title;
  final List<FileMeta> Function(WorkspaceStore) files;
  final Widget empty;
  final String Function(FileMeta)? subtitle;
  final Widget? trailing;
  final bool showStarred;
  @override
  State<FilesPage> createState() => _FilesPageState();
}

class _FilesPageState extends State<FilesPage> {
  FileKind? _kind;
  bool _starred = false;
  String _order = 'date';

  @override
  Widget build(BuildContext context) {
    final all = widget.files(context.store);
    final list = all.where((f) => (_kind == null || f.kind == _kind) && (!_starred || f.starred)).toList();
    if (_order == 'name') list.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 12, 8),
        child: Row(children: [
          Expanded(child: PageTitle(widget.title, subtitle: all.isEmpty ? null : '${all.length} ${all.length == 1 ? 'file' : 'files'}')),
          if (widget.trailing != null && all.isNotEmpty) widget.trailing!,
          IconButton(
              tooltip: _order == 'date' ? 'Sort by name' : 'Sort by date',
              icon: Icon(_order == 'date' ? Icons.schedule_rounded : Icons.sort_by_alpha_rounded),
              onPressed: () => setState(() => _order = _order == 'date' ? 'name' : 'date')),
        ]),
      ),
      if (all.isNotEmpty)
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: Row(children: [
            ChoiceChip(label: const Text('All'), selected: _kind == null && !_starred, onSelected: (_) => setState(() {
                  _kind = null;
                  _starred = false;
                })),
            for (final k in FileKind.values)
              Padding(padding: const EdgeInsets.only(left: 8), child: ChoiceChip(label: Text('${k.label}s'), selected: _kind == k, onSelected: (v) => setState(() => _kind = v ? k : null))),
            if (widget.showStarred) Padding(padding: const EdgeInsets.only(left: 8), child: ChoiceChip(label: const Text('Starred'), selected: _starred, onSelected: (v) => setState(() => _starred = v))),
          ]),
        ),
      const SizedBox(height: 8),
      Expanded(
        child: all.isEmpty
            ? widget.empty
            : list.isEmpty
                ? const EmptyState(icon: Icons.filter_alt_outlined, title: 'Nothing matches', message: 'Try a different filter.')
                : ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 96), children: [
                    Panel(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: Column(children: [
                          // A file that appears, or moves to the top, slides in.
                          for (final (i, f) in list.indexed) Reveal(key: ValueKey(f.id), order: i.clamp(0, 8), distance: 10, child: FileRow(f, subtitle: widget.subtitle?.call(f))),
                        ])),
                  ]),
      ),
    ]);
  }
}

// ------------------------------------------------------------------ home

class HomePage extends StatelessWidget {
  const HomePage({super.key, required this.onSeeRecent, required this.onSeeTemplates});
  final VoidCallback onSeeRecent;
  final VoidCallback onSeeTemplates;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
        final wide = box.maxWidth >= 900;
        final gap = SizedBox(height: wide ? 14 : 12);
        final store = context.store;
        // Both panels show the same number of rows, so they end level.
        final rows = store.recent.length.clamp(3, 5);
        final recent = _RecentPanel(onSeeRecent);
        return SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(wide ? 22 : 12, 14, wide ? 22 : 12, wide ? 22 : 96),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1800),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Reveal(child: _Greeting(store.userName)),
                gap,
                const Reveal(order: 1, child: _CreateCards()),
                gap,
                if (wide)
                  Reveal(order: 2, child: IntrinsicHeight(
                    child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      Expanded(flex: 5, child: recent),
                      const SizedBox(width: 14),
                      Expanded(flex: 3, child: _ActivityPanel(rows)),
                    ]),
                  ))
                else
                  Reveal(order: 2, child: recent),
                gap,
                Reveal(order: 3, child: _TemplatesPanel(onSeeTemplates)),
              ]),
            ),
          ),
        );
      });
}

class _Greeting extends StatelessWidget {
  const _Greeting(this.name);
  final String name;
  @override
  Widget build(BuildContext context) {
    final hour = DateTime.now().hour;
    final hello = hour < 12 ? 'Good morning' : hour < 17 ? 'Good afternoon' : 'Good evening';
    final first = name.trim().split(RegExp(r'\s+')).first;
    return LayoutBuilder(builder: (context, box) {
      final wide = box.maxWidth >= 640;
      final words = Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        Text(first.isEmpty ? hello : '$hello, $first',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: Colors.white, fontSize: wide ? 23 : 20, fontWeight: FontWeight.w800, letterSpacing: -0.5, height: 1.2)),
        const SizedBox(height: 3),
        Text('Start something new or pick up where you left off.',
            style: TextStyle(fontSize: 13, height: 1.4, color: Colors.white.withValues(alpha: 0.85))),
      ]);
      final buttons = Wrap(spacing: 8, runSpacing: 8, children: [
        Pressable(child: FilledButton.icon(
          onPressed: () => newMenu(context),
          style: FilledButton.styleFrom(backgroundColor: Colors.white, foregroundColor: Brand.deep),
          icon: const Icon(Icons.add_rounded, size: 18),
          label: const Text('Create new'),
        )),
        Pressable(child: OutlinedButton.icon(
          onPressed: () => importMenu(context),
          style: OutlinedButton.styleFrom(foregroundColor: Colors.white, side: BorderSide(color: Colors.white.withValues(alpha: 0.5))),
          icon: const Icon(Icons.file_download_outlined, size: 18),
          label: const Text('Import a file'),
        )),
      ]);
      return Container(
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(18),
          gradient: const LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: Brand.hero),
          boxShadow: [BoxShadow(color: Brand.teal.withValues(alpha: 0.25), blurRadius: 30, offset: const Offset(0, 12))],
        ),
        child: Stack(children: [
          // Soft rings for depth; they hold no information.
          Positioned(right: -60, top: -80, child: Floating(distance: 6, breathe: 0.05, period: const Duration(seconds: 5), child: _Ring(220))),
          Positioned(right: 80, bottom: -110, child: Floating(distance: 8, breathe: 0.06, period: const Duration(seconds: 7), child: _Ring(180))),
          Padding(
            padding: wide ? const EdgeInsets.symmetric(horizontal: 22, vertical: 16) : const EdgeInsets.all(16),
            child: wide
                ? Row(children: [Expanded(child: words), const SizedBox(width: 20), buttons])
                : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [words, const SizedBox(height: 12), buttons]),
          ),
        ]),
      );
    });
  }
}

class _Ring extends StatelessWidget {
  const _Ring(this.size);
  final double size;
  @override
  Widget build(BuildContext context) => IgnorePointer(
        child: Container(
          width: size,
          height: size,
          decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: Colors.white.withValues(alpha: 0.12), width: 28)),
        ),
      );
}

class _SectionHead extends StatelessWidget {
  const _SectionHead(this.title, this.onAll);
  final String title;
  final VoidCallback onAll;
  @override
  Widget build(BuildContext context) => Row(children: [
        Expanded(child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, letterSpacing: -0.2))),
        TextButton(onPressed: onAll, child: const Text('See all')),
      ]);
}

/// One card per format: tap it for a blank file, or import into that format.
class _CreateCards extends StatelessWidget {
  const _CreateCards();
  static const _lines = {
    FileKind.document: 'Write, edit and create with clarity',
    FileKind.spreadsheet: 'Analyse, calculate and visualise',
    FileKind.presentation: 'Design, present and inspire',
  };
  static const _imports = {
    FileKind.document: 'Import Word',
    FileKind.spreadsheet: 'Import Excel',
    FileKind.presentation: 'Import PowerPoint',
  };

  Widget _import(BuildContext context, FileKind k) => TextButton.icon(
      onPressed: () => importAndOpen(context, k),
      style: TextButton.styleFrom(foregroundColor: context.colors.onSurfaceVariant),
      icon: Icon(Icons.file_download_outlined, size: 18, color: Brand.of(k)),
      label: Text(_imports[k]!));

  Widget _card(BuildContext context, FileKind k, bool small) => _CreateCard(k, small: small, line: _lines[k]!, import: small ? null : _import(context, k));

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
        final small = box.maxWidth < 700;
        final cards = Row(children: [
          for (final (i, k) in FileKind.values.indexed) ...[
            if (i > 0) SizedBox(width: small ? 8 : 14),
            Expanded(child: _card(context, k, small)),
          ],
        ]);
        if (!small) return cards;
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          cards,
          const SizedBox(height: 6),
          SingleChildScrollView(scrollDirection: Axis.horizontal, child: Row(children: [for (final k in FileKind.values) _import(context, k)])),
        ]);
      });
}

/// A card that makes a new file of [kind], with a drawing of one behind it.
/// On hover it lifts and the drawing moves a little.
class _CreateCard extends StatefulWidget {
  const _CreateCard(this.kind, {required this.small, required this.line, this.import});
  final FileKind kind;
  final bool small;
  final String line;
  final Widget? import;
  @override
  State<_CreateCard> createState() => _CreateCardState();
}

class _CreateCardState extends State<_CreateCard> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final k = widget.kind, small = widget.small, color = Brand.of(k);
    final speed = motion(context, 220);
    final title = Text(k.label, maxLines: 1, style: TextStyle(fontSize: small ? 13 : 15, fontWeight: FontWeight.w700, letterSpacing: -0.2));
    final body = small
        ? Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
            child: Column(children: [KindIcon(k, size: 36), const SizedBox(height: 8), FittedBox(fit: BoxFit.scaleDown, child: title)]),
          )
        : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
              child: Row(children: [
                KindIcon(k, size: 40),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    title,
                    const SizedBox(height: 2),
                    Text(widget.line, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: context.colors.onSurfaceVariant)),
                  ]),
                ),
                AnimatedRotation(turns: _hover ? 0.25 : 0, duration: speed, child: Icon(Icons.add_rounded, color: color)),
              ]),
            ),
            Divider(height: 1, color: color.withValues(alpha: 0.16)),
            Padding(padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 0), child: widget.import),
          ]);
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: Pressable(child: AnimatedSlide(
        offset: Offset(0, _hover ? -0.025 : 0),
        duration: speed,
        curve: Curves.easeOut,
        child: AnimatedContainer(
          duration: speed,
          curve: Curves.easeOut,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            boxShadow: [BoxShadow(color: color.withValues(alpha: _hover ? 0.22 : 0.0), blurRadius: 24, offset: const Offset(0, 10))],
          ),
          child: Material(
            color: Color.alphaBlend(color.withValues(alpha: 0.07), context.colors.surface),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18), side: BorderSide(color: color.withValues(alpha: _hover ? 0.45 : 0.22))),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () => createBlank(context, k),
              child: Stack(children: [
                // The drawing sits behind, at the right, and drifts on hover.
                // Kept clear of the text: beside the import link on wide
                // cards, in the top corner on small ones.
                Positioned(
                  right: small ? -22 : -10,
                  top: small ? -14 : null,
                  bottom: small ? null : -16,
                  width: small ? 60 : 100,
                  height: small ? 50 : 62,
                  child: IgnorePointer(
                    child: AnimatedScale(
                      scale: _hover ? 1.08 : 1,
                      duration: motion(context, 320),
                      curve: Curves.easeOutBack,
                      child: AnimatedRotation(
                        turns: _hover ? -0.012 : 0.012,
                        duration: motion(context, 320),
                        child: AnimatedOpacity(opacity: _hover ? 0.95 : (small ? 0.4 : 0.7), duration: speed, child: KindArt(k)),
                      ),
                    ),
                  ),
                ),
                body,
              ]),
            ),
          ),
        ),
      )),
    );
  }
}

class _RecentPanel extends StatelessWidget {
  const _RecentPanel(this.onAll);
  final VoidCallback onAll;
  @override
  Widget build(BuildContext context) {
    final files = context.store.recent.take(5).toList();
    return Panel(
      padding: const EdgeInsets.fromLTRB(0, 10, 0, 8),
      child: Column(children: [
        Padding(padding: const EdgeInsets.symmetric(horizontal: 14), child: _SectionHead('Recent files', onAll)),
        if (files.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 24, 16, 24),
            child: Column(children: [
              Icon(Icons.folder_open_rounded, size: 40, color: context.colors.primary),
              const SizedBox(height: 10),
              Text('Files you create or import will show here.', textAlign: TextAlign.center, style: TextStyle(color: context.colors.onSurfaceVariant)),
              const SizedBox(height: 12),
              OutlinedButton.icon(onPressed: () => importMenu(context), icon: const Icon(Icons.file_download_outlined), label: const Text('Import a file')),
            ]),
          )
        else
          for (final (i, f) in files.indexed) Reveal(key: ValueKey(f.id), order: i, distance: 10, child: FileRow(f, subtitle: '${f.kind.label} · Edited ${timeAgo(f.modified)}')),
      ]),
    );
  }
}

class _ActivityPanel extends StatelessWidget {
  const _ActivityPanel(this.rows);
  final int rows;
  @override
  Widget build(BuildContext context) {
    final items = context.store.activity.take(rows).toList();
    return Panel(
      padding: const EdgeInsets.fromLTRB(0, 10, 0, 8),
      child: Column(children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: _SectionHead('Recent activity', () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const ActivityPage()))),
        ),
        if (items.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 24, 16, 24),
            child: Column(children: [
              Icon(Icons.history_rounded, size: 40, color: context.colors.primary),
              const SizedBox(height: 10),
              Text('What you create, share and restore will show here.', textAlign: TextAlign.center, style: TextStyle(color: context.colors.onSurfaceVariant)),
            ]),
          )
        else
          for (final a in items) ActivityRow(a, compact: true),
      ]),
    );
  }
}

class _TemplatesPanel extends StatelessWidget {
  const _TemplatesPanel(this.onAll);
  final VoidCallback onAll;
  @override
  Widget build(BuildContext context) => Panel(
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          _SectionHead('Start with a template', onAll),
          const SizedBox(height: 8),
          LayoutBuilder(builder: (context, box) {
            const gap = 16.0;
            if (box.maxWidth < 600) {
              return SizedBox(
                height: 168,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: templates.length,
                  separatorBuilder: (_, __) => const SizedBox(width: 12),
                  itemBuilder: (_, i) => SizedBox(width: 118, child: TemplateCard(templates[i])),
                ),
              );
            }
            // As many as fit, stretched so the row ends at the panel's edge.
            final n = ((box.maxWidth + gap) / (124 + gap)).floor().clamp(1, templates.length);
            return SizedBox(
              height: 186,
              child: Row(children: [
                for (var i = 0; i < n; i++) ...[
                  if (i > 0) const SizedBox(width: gap),
                  Expanded(child: TemplateCard(templates[i])),
                ],
              ]),
            );
          }),
        ]),
      );
}

// ------------------------------------------------------------- templates

class TemplateCard extends StatelessWidget {
  const TemplateCard(this.template, {super.key});
  final Template template;

  Future<void> _use(BuildContext context) async {
    final store = StoreScope.read(context);
    final f = await store.create(template.kind, template.name, template.build());
    if (context.mounted) await openFile(context, f);
  }

  @override
  Widget build(BuildContext context) => Pressable(
        lift: 4,
        child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => _use(context),
        child: Column(children: [
          Expanded(
            child: Container(
              width: double.infinity,
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(10), border: Border.all(color: context.colors.outlineVariant)),
              child: _TemplatePreview(template),
            ),
          ),
          const SizedBox(height: 8),
          Text(template.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500)),
        ]),
      ),
      );
}

/// Draws the real first page, sheet or slide of a template.
class _TemplatePreview extends StatefulWidget {
  const _TemplatePreview(this.template);
  final Template template;
  @override
  State<_TemplatePreview> createState() => _TemplatePreviewState();
}

class _TemplatePreviewState extends State<_TemplatePreview> {
  late final ImageCache2 _images;
  late final void Function(Canvas, Size) _paint;

  @override
  void initState() {
    super.initState();
    _images = ImageCache2(StoreScope.read(context), 'template');
    _paint = _build();
  }

  void Function(Canvas, Size) _build() {
    final json = widget.template.build();
    switch (widget.template.kind) {
      case FileKind.document:
        final doc = DocContent.fromJson(json)..pageNumbers = false;
        final pages = DocPages(doc, _images);
        return (canvas, size) {
          canvas.scale(size.width / doc.pageWidth);
          pages.paint(canvas, 0);
        };
      case FileKind.spreadsheet:
        final book = SheetContent.fromJson(json);
        final engine = SheetEngine(book);
        final tab = book.tab;
        return (canvas, size) {
          final k = size.width / 460;
          canvas.scale(k);
          final line = Paint()
            ..color = const Color(0xFFE1E8F5)
            ..style = PaintingStyle.stroke;
          var y = 0.0;
          for (var r = 0; r < tab.rowCount && y < size.height / k; r++) {
            var x = 0.0;
            for (var c = 0; c < tab.colCount && x < 460; c++) {
              final rect = Rect.fromLTWH(x, y, tab.widthOf(c), tab.heightOf(r));
              canvas.drawRect(rect, line);
              paintCell(canvas, rect, engine, tab, r, c, ink: Brand.navy);
              x += tab.widthOf(c);
            }
            y += tab.heightOf(r);
          }
          for (final c in tab.charts) {
            final rect = Rect.fromLTWH(c.x, c.y, c.w, c.h);
            canvas.drawRect(rect, Paint()..color = Colors.white);
            paintChart(canvas, rect, sheetChartData(engine, tab, c));
          }
        };
      case FileKind.presentation:
        final deck = DeckContent.fromJson(json);
        return (canvas, size) {
          // Cover the card: a slide is wider than the thumbnail.
          final k = math.max(size.width / DeckContent.width, 0.0);
          canvas.drawRect(Offset.zero & size, Paint()..color = Color(deck.theme.background2));
          canvas
            ..translate(0, (size.height - DeckContent.height * k) / 2)
            ..scale(k);
          paintSlide(canvas, deck.slides.first, deck.theme, _images);
        };
    }
  }

  @override
  void dispose() {
    _images.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
        child: CustomPaint(
          size: Size.infinite,
          painter: CallbackPainter((canvas, size) {
            canvas
              ..save()
              ..clipRect(Offset.zero & size);
            _paint(canvas, size);
            canvas.restore();
          }),
        ),
      );
}

class TemplatesPage extends StatefulWidget {
  const TemplatesPage({super.key});
  @override
  State<TemplatesPage> createState() => _TemplatesPageState();
}

class _TemplatesPageState extends State<TemplatesPage> {
  String _category = 'All';
  @override
  Widget build(BuildContext context) {
    final list = templates.where((t) => _category == 'All' || t.category == _category).toList();
    return CustomScrollView(slivers: [
      SliverPadding(
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 14),
        sliver: SliverToBoxAdapter(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Templates', style: TextStyle(fontSize: 24, fontWeight: FontWeight.w700)),
            const SizedBox(height: 12),
            Wrap(spacing: 8, children: [
              for (final c in ['All', ...{for (final t in templates) t.category}])
                ChoiceChip(label: Text(c), selected: c == _category, onSelected: (_) => setState(() => _category = c)),
            ]),
          ]),
        ),
      ),
      SliverPadding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 110),
        sliver: SliverGrid(
          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(maxCrossAxisExtent: 200, mainAxisSpacing: 18, crossAxisSpacing: 16, childAspectRatio: 0.78),
          delegate: SliverChildBuilderDelegate(
              (_, i) => Reveal(key: ValueKey('$_category ${list[i].name}'), order: i.clamp(0, 10), child: TemplateCard(list[i])),
              childCount: list.length),
        ),
      ),
    ]);
  }
}

// ------------------------------------------------- notifications, settings

class ActivityRow extends StatelessWidget {
  const ActivityRow(this.item, {super.key, this.compact = false});
  final ActivityItem item;
  final bool compact;
  @override
  Widget build(BuildContext context) {
    final file = context.store.byId(item.fileId);
    return ListTile(
      dense: true,
      minVerticalPadding: 4,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12),
      leading: file == null ? const SizedBox(width: 34, child: Icon(Icons.history_rounded)) : KindIcon(file.kind, size: 34),
      title: Text(item.text, maxLines: compact ? 1 : null, overflow: compact ? TextOverflow.ellipsis : null),
      subtitle: Text(timeAgo(item.at)),
      onTap: file == null || file.trashedAt != null ? null : () => openFile(context, file),
    );
  }
}

class ActivityPage extends StatefulWidget {
  const ActivityPage({super.key});
  @override
  State<ActivityPage> createState() => _ActivityPageState();
}

class _ActivityPageState extends State<ActivityPage> {
  @override
  void initState() {
    super.initState();
    final store = StoreScope.read(context);
    WidgetsBinding.instance.addPostFrameCallback((_) => store.markAllRead());
  }

  @override
  Widget build(BuildContext context) {
    final store = context.store;
    return Scaffold(
      backgroundColor: Colors.transparent,
      appBar: AppBar(title: const Text('Activity')),
      body: AppBackground(
        child: store.activity.isEmpty
            ? const EmptyState(icon: Icons.notifications_none_rounded, title: 'Nothing yet', message: 'What you create, share and restore will be listed here.')
            : ListView(padding: const EdgeInsets.all(16), children: [
                Reveal(
                  child: Panel(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Column(children: [
                      for (final (i, a) in store.activity.indexed) Reveal(order: i.clamp(0, 10), distance: 10, child: ActivityRow(a)),
                    ]),
                  ),
                ),
              ]),
      ),
    );
  }
}

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final store = context.store;
    final accounts = AccountScope.maybeOf(context);
    Widget head(String s) => Padding(padding: const EdgeInsets.fromLTRB(4, 20, 4, 8), child: Text(s, style: TextStyle(fontWeight: FontWeight.w600, color: context.colors.onSurfaceVariant)));
    // Each heading and its panel come in one after another.
    var order = 0;
    Widget reveal(Widget w) => Reveal(order: order++ ~/ 2, child: w);
    return Scaffold(
      backgroundColor: Colors.transparent,
      appBar: AppBar(title: const Text('Settings')),
      body: AppBackground(
        child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680),
          child: ListView(padding: const EdgeInsets.fromLTRB(16, 0, 16, 40), children: [
            head(accounts == null ? 'Profile' : 'Account'),
            if (accounts != null) AccountSettings(accounts: accounts) else Panel(
              padding: EdgeInsets.zero,
              child: ListTile(
                leading: const Icon(Icons.person_outline_rounded),
                title: const Text('Your name'),
                subtitle: Text(store.userName.isEmpty ? 'Not set' : store.userName),
                onTap: () async {
                  final n = await askText(context, 'Your name', initial: store.userName);
                  if (n == null) return;
                  store.userName = n.trim();
                  await store.saveIndex();
                },
              ),
            ),
            head('Appearance'),
            Panel(
              child: Wrap(spacing: 8, children: [
                for (final (id, label) in const [('system', 'Same as device'), ('light', 'Light'), ('dark', 'Dark')])
                  ChoiceChip(
                      label: Text(label),
                      selected: store.themeMode == id,
                      onSelected: (_) {
                        store.themeMode = id;
                        store.saveIndex();
                      }),
              ]),
            ),
            head('Backup'),
            Panel(
              padding: EdgeInsets.zero,
              child: Column(children: [
                Builder(
                  builder: (c) => ListTile(
                    leading: const Icon(Icons.cloud_upload_outlined),
                    title: const Text('Back up all files'),
                    subtitle: Text(store.lastBackup == null ? 'Save a copy to Drive, iCloud or another app' : 'Last backup ${timeAgo(store.lastBackup!)}'),
                    onTap: () => backupFlow(c),
                  ),
                ),
                ListTile(
                  leading: const Icon(Icons.settings_backup_restore_rounded),
                  title: const Text('Restore from a backup'),
                  subtitle: const Text('Newer files on this device are kept'),
                  onTap: () => restoreFlow(context),
                ),
              ]),
            ),
            head('About'),
            Panel(
              padding: EdgeInsets.zero,
              child: ListTile(
                leading: const AppLogo(),
                title: const Text('Document'),
                subtitle: const Text('Version 1.0.0'),
                onTap: () => showLicensePage(context: context, applicationName: 'Document', applicationVersion: '1.0.0'),
              ),
            ),
          ].map(reveal).toList()),
        ),
      ),
      ),
    );
  }
}
