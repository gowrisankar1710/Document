/// Cells and charts from a spreadsheet, shown in documents and slides.
library;

import 'dart:io';
import 'dart:math' as math;

import '../core/formula.dart';
import '../core/models.dart';
import '../core/store.dart';
import 'actions.dart';
import 'kit.dart';
import 'render.dart';
import 'sheet_grid.dart';

/// Largest table that stays usable in the file it is put in.
typedef TableLimit = ({int rows, int cols});
const docTableLimit = (rows: 100, cols: 12);
const slideTableLimit = (rows: 25, cols: 10);

/// Cells as shown in the spreadsheet, or a chart with its shape.
typedef SheetPart = ({List<List<({String text, CellStyle style})>>? cells, ChartData? chart, double aspect});

/// Rows and columns of [range] to insert: hidden ones and empty space past the
/// data are left out. A null range is the whole sheet.
({List<int> rows, List<int> cols}) _visible(SheetTab tab, CellRange? range) {
  final filled = filledRange(tab);
  if (filled == null) return (rows: const [], cols: const []);
  final g = range ?? filled;
  return (
    rows: [for (var r = g.top; r <= math.min(g.bottom, filled.bottom); r++) if (!tab.hiddenRows.contains(r)) r],
    cols: [for (var c = g.left; c <= math.min(g.right, filled.right); c++) if (!tab.hiddenCols.contains(c)) c],
  );
}

/// Why these cells cannot be inserted, or null when they can.
String? _problem(SheetTab tab, CellRange? range, TableLimit limit) {
  final v = _visible(tab, range);
  if (v.rows.isEmpty || v.cols.isEmpty) return 'There is nothing in these cells yet.';
  if (v.rows.length > limit.rows || v.cols.length > limit.cols) {
    return 'Choose up to ${limit.rows} rows and ${limit.cols} columns. This is ${v.rows.length} by ${v.cols.length}.';
  }
  return null;
}

/// Reads linked parts. Opens each spreadsheet once, so use a new one per update.
class SheetReader {
  SheetReader(this.store);
  final WorkspaceStore store;
  final _open = <String, SheetEngine>{};

  /// Throws a [FormatException] with a message to show.
  Future<SheetPart> read(SheetLink link, TableLimit limit) async {
    final file = store.byId(link.file);
    if (file == null) throw const FormatException('The spreadsheet this came from was deleted.');
    final SheetEngine engine;
    try {
      engine = _open[file.id] ??= SheetEngine(SheetContent.fromJson(await store.load(file)));
    } on FileSystemException {
      throw FormatException('${file.name} could not be read.');
    }
    final tabs = engine.content.tabs;
    if (link.chart != null) {
      for (final tab in tabs) {
        for (final c in tab.charts) {
          if (c.id == link.chart) return (cells: null, chart: sheetChartData(engine, tab, c), aspect: c.w / math.max(1, c.h));
        }
      }
      throw FormatException('This chart is no longer in ${file.name}.');
    }
    final tab = tabs.where((t) => t.name == link.tab).firstOrNull;
    if (tab == null) throw FormatException('${file.name} no longer has a sheet named ${link.tab}.');
    final problem = _problem(tab, link.range, limit);
    if (problem != null) throw FormatException(problem);
    final v = _visible(tab, link.range);
    return (
      cells: [
        for (final r in v.rows) [for (final c in v.cols) (text: engine.display(tab, r, c), style: tab.style(r, c))]
      ],
      chart: null,
      aspect: 1.0,
    );
  }
}

/// Where a linked part comes from, such as "Sales, Sheet1 A1:D8".
String linkLabel(WorkspaceStore store, SheetLink link) {
  final name = store.byId(link.file)?.name ?? 'a deleted spreadsheet';
  if (link.chart != null) return '$name, chart';
  return '$name, ${link.tab}${link.range == null ? '' : ' ${link.range!.label}'}';
}

/// Asks for a spreadsheet, then for cells or a chart in it. With [now], goes
/// straight to the spreadsheet that link points to.
Future<SheetLink?> pickSheetLink(BuildContext context, WorkspaceStore store, TableLimit limit, {SheetLink? now}) async {
  var file = now == null ? null : store.byId(now.file);
  if (file == null) {
    final v = await pickFrom<Object>(context, 'Choose a spreadsheet', [
      for (final f in store.recent)
        if (f.kind == FileKind.spreadsheet) MenuEntry<Object>(f, f.name, Brand.icon(f.kind)),
      const MenuEntry<Object>('open', 'Import from this device', Icons.file_download_outlined),
    ]);
    if (v == null || !context.mounted) return null;
    file = v is FileMeta ? v : await importFlow(context, FileKind.spreadsheet);
    if (file == null || !context.mounted) return null;
    if (file.kind != FileKind.spreadsheet) {
      context.toast('${file.name} is not a spreadsheet. It was added to your files.');
      return null;
    }
  }
  final source = file;
  final SheetContent content;
  try {
    content = SheetContent.fromJson(await store.load(source));
  } catch (_) {
    if (context.mounted) context.toast('${source.name} could not be opened. Its data may be damaged.');
    return null;
  }
  if (!context.mounted) return null;
  return Navigator.push(
      context,
      MaterialPageRoute<SheetLink>(
          fullscreenDialog: true, builder: (_) => SheetPickPage(file: source, content: content, limit: limit, now: now?.file == source.id ? now : null)));
}

/// Shows a spreadsheet to choose cells or a chart from.
class SheetPickPage extends StatefulWidget {
  const SheetPickPage({super.key, required this.file, required this.content, required this.limit, this.now});
  final FileMeta file;
  final SheetContent content;
  final TableLimit limit;
  final SheetLink? now;
  @override
  State<SheetPickPage> createState() => _SheetPickPageState();
}

class _SheetPickPageState extends State<SheetPickPage> {
  late final _engine = SheetEngine(widget.content);
  final _text = TextEditingController();
  late SheetTab _tab;

  /// Null for the whole sheet.
  CellRange? _range;
  String? _chart;
  bool _badText = false;
  @override
  void initState() {
    super.initState();
    final now = widget.now;
    final tabs = widget.content.tabs;
    var tab = widget.content.tab;
    if (now?.chart != null) {
      final home = tabs.where((t) => t.charts.any((c) => c.id == now!.chart)).firstOrNull;
      if (home != null) {
        tab = home;
        _chart = now!.chart;
      }
    } else if (now != null) {
      final home = tabs.where((t) => t.name == now.tab).firstOrNull;
      if (home != null) {
        tab = home;
        _range = now.range;
      }
    }
    _show(tab);
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _show(SheetTab tab) {
    _tab = tab;
    _writeText();
  }

  void _writeText() {
    _badText = false;
    _text.text = _chart != null ? '' : (_range ?? filledRange(_tab))?.label ?? '';
  }

  void _pick(CellRange? range) => setState(() {
        _range = range;
        _chart = null;
        _writeText();
      });

  void _typed(String s) {
    final g = CellRange.parse(s);
    setState(() {
      _badText = g == null;
      if (g == null) return;
      _range = g;
      _chart = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final problem = _chart != null
        ? null
        : _badText
            ? 'Type cells such as A1:D8'
            : _problem(_tab, _range, widget.limit);
    return Scaffold(
      appBar: AppBar(title: Text(widget.file.name), actions: [
        Padding(
          padding: const EdgeInsets.only(right: 12),
          child: FilledButton(
            onPressed: problem != null
                ? null
                : () => Navigator.pop(context, SheetLink(widget.file.id, tab: _tab.name, range: _chart == null ? _range : null, chart: _chart)),
            child: Text(widget.now == null ? 'Insert' : 'Use this'),
          ),
        ),
      ]),
      body: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (widget.content.tabs.length > 1)
          SizedBox(
            height: 52,
            child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6), children: [
              for (final t in widget.content.tabs)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    label: Text(t.name),
                    selected: t == _tab,
                    onSelected: (_) => setState(() {
                      _range = null;
                      _chart = null;
                      _show(t);
                    }),
                  ),
                ),
            ]),
          ),
        if (_tab.charts.isNotEmpty)
          SizedBox(
            height: 150,
            child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6), children: [
              for (final c in _tab.charts)
                Padding(
                  padding: const EdgeInsets.only(right: 12),
                  child: Semantics(
                    button: true,
                    selected: _chart == c.id,
                    label: c.title.isEmpty ? 'Chart' : 'Chart, ${c.title}',
                    child: GestureDetector(
                      key: ValueKey('chart ${c.id}'),
                      onTap: () => setState(() {
                        _chart = c.id;
                        _writeText();
                      }),
                      child: Container(
                        width: 210,
                        clipBehavior: Clip.antiAlias,
                        foregroundDecoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: _chart == c.id ? colors.primary : colors.outlineVariant, width: _chart == c.id ? 3 : 1)),
                        decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(10)),
                        child: CustomPaint(
                            painter: CallbackPainter((canvas, size) => paintChart(canvas, Offset.zero & size, sheetChartData(_engine, _tab, c), fontSize: 9))),
                      ),
                    ),
                  ),
                ),
            ]),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
          child: Row(children: [
            SizedBox(
                width: 150,
                child: TextField(controller: _text, onChanged: _typed, autocorrect: false, decoration: const InputDecoration(isDense: true, labelText: 'Cells'))),
            const SizedBox(width: 10),
            ChoiceChip(label: const Text('Whole sheet'), selected: _chart == null && _range == null && !_badText, onSelected: (_) => _pick(null)),
          ]),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: Text(
            problem ??
                (_chart != null
                    ? 'The selected chart will be inserted.'
                    : isDesktop
                        ? 'Drag over the cells to insert${_tab.charts.isEmpty ? '' : ', or click a chart'}.'
                        : 'Tap the first cell, then the last${_tab.charts.isEmpty ? '' : ', or tap a chart'}.'),
            style: TextStyle(fontSize: 13, color: problem == null ? colors.onSurfaceVariant : Brand.danger),
          ),
        ),
        Expanded(
          child: Container(
            color: colors.surface,
            alignment: Alignment.topLeft,
            child: SheetGrid(
              key: ObjectKey(_tab),
              tab: _tab,
              engine: _engine,
              selection: _chart != null || _badText ? null : _range ?? filledRange(_tab),
              onSelect: _pick,
            ),
          ),
        ),
      ]),
    );
  }
}
