/// File formats of the workspace. Everything serialises to plain JSON.
library;

import 'dart:math';

import 'rich_text.dart';

final _rng = Random();
String newId() =>
    DateTime.now().microsecondsSinceEpoch.toRadixString(36) + _rng.nextInt(1 << 30).toRadixString(36);

double _d(dynamic v, double fallback) => v is num ? v.toDouble() : fallback;
int _i(dynamic v, int fallback) => v is num ? v.toInt() : fallback;
Map<String, dynamic> _m(dynamic v) => v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};
List<dynamic> _l(dynamic v) => v is List ? v : const [];

/// A date and time, such as "21 Dec 2026, 14:05".
String dateTimeText(DateTime t) => '${dateText(t)}, ${timeText(t)}';
String timeText(DateTime t) => '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
String dateText(DateTime t) {
  const m = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  return '${t.day} ${m[t.month - 1]} ${t.year}';
}

enum FileKind {
  document('Document', 'docx'),
  spreadsheet('Spreadsheet', 'xlsx'),
  presentation('Presentation', 'pptx');

  const FileKind(this.label, this.extension);
  final String label;
  final String extension;

  static FileKind parse(dynamic v) =>
      FileKind.values.firstWhere((k) => k.name == v, orElse: () => FileKind.document);
}

class ShareRecord {
  ShareRecord(this.format, this.at);
  final String format;
  final DateTime at;
  Map<String, dynamic> toJson() => {'format': format, 'at': at.toIso8601String()};
  factory ShareRecord.fromJson(Map<String, dynamic> j) =>
      ShareRecord('${j['format']}', DateTime.tryParse('${j['at']}') ?? DateTime.now());
}

class FileMeta {
  FileMeta({
    required this.id,
    required this.name,
    required this.kind,
    required this.created,
    required this.modified,
    DateTime? opened,
    this.starred = false,
    this.trashedAt,
    List<ShareRecord>? shares,
    this.preview = '',
  })  : opened = opened ?? modified,
        shares = shares ?? [];

  final String id;
  String name;
  final FileKind kind;
  final DateTime created;
  DateTime modified;
  DateTime opened;
  bool starred;
  DateTime? trashedAt;
  final List<ShareRecord> shares;

  /// Plain-text extract used by search.
  String preview;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'kind': kind.name,
        'created': created.toIso8601String(),
        'modified': modified.toIso8601String(),
        'opened': opened.toIso8601String(),
        'starred': starred,
        'trashedAt': trashedAt?.toIso8601String(),
        'shares': [for (final s in shares) s.toJson()],
        'preview': preview,
      };

  factory FileMeta.fromJson(Map<String, dynamic> j) {
    DateTime date(String k) => DateTime.tryParse('${j[k]}') ?? DateTime.now();
    return FileMeta(
      id: '${j['id']}',
      name: '${j['name']}',
      kind: FileKind.parse(j['kind']),
      created: date('created'),
      modified: date('modified'),
      opened: date('opened'),
      starred: j['starred'] == true,
      trashedAt: DateTime.tryParse('${j['trashedAt']}'),
      shares: [for (final s in _l(j['shares'])) ShareRecord.fromJson(_m(s))],
      preview: '${j['preview'] ?? ''}',
    );
  }
}

/// One entry in the history of a file.
class FileVersion {
  FileVersion({required this.id, required this.from, required this.at, required this.by, required this.kind, required this.title, this.account = '', this.note = '', this.label = '', this.apart = false});

  final String id;

  /// First and last change that belong to this version.
  final DateTime from;
  DateTime at;

  /// Name of the person, or empty when none was set.
  final String by;

  /// Id of the account that made it. Stays the same when the name changes.
  final String account;

  /// start, created, edited, restored or backup. "start" is a file as it was
  /// when its history began.
  final String kind;

  /// Name of the file at that time.
  String title;

  /// Where the content came from, for example "Copied from Budget".
  final String note;

  /// Name given to the version by a person.
  String label;

  /// Changes made elsewhere at the same time as changes here, so they were
  /// kept as a version of their own instead of replacing the file.
  final bool apart;

  /// The same version under another id, kept apart from the current file.
  FileVersion keptApart(String id) =>
      FileVersion(id: id, from: from, at: at, by: by, account: account, kind: kind, title: title, note: note, label: label, apart: true);

  Map<String, dynamic> toJson() => {
        'id': id,
        'from': from.toUtc().toIso8601String(),
        'at': at.toUtc().toIso8601String(),
        'by': by,
        if (account.isNotEmpty) 'account': account,
        'kind': kind,
        'title': title,
        if (note.isNotEmpty) 'note': note,
        if (label.isNotEmpty) 'label': label,
        if (apart) 'apart': true,
      };
  static FileVersion? fromJson(dynamic v) {
    final j = _m(v);
    final at = DateTime.tryParse('${j['at']}')?.toLocal();
    // Ids become file names, and can come from a backup.
    if (at == null || !RegExp(r'^[a-z0-9]+$').hasMatch('${j['id']}')) return null;
    return FileVersion(
        id: '${j['id']}',
        from: DateTime.tryParse('${j['from']}')?.toLocal() ?? at,
        at: at,
        by: '${j['by'] ?? ''}',
        account: '${j['account'] ?? ''}',
        kind: '${j['kind'] ?? 'edited'}',
        title: '${j['title'] ?? ''}',
        note: '${j['note'] ?? ''}',
        label: '${j['label'] ?? ''}',
        apart: j['apart'] == true);
  }
}

/// Where a table or chart in a document or slide came from.
class SheetLink {
  const SheetLink(this.file, {required this.tab, this.range, this.chart});

  /// Id of the spreadsheet.
  final String file;
  final String tab;

  /// Null for the whole sheet, however much it grows.
  final CellRange? range;

  /// Id of the chart, when a chart was inserted.
  final String? chart;

  Map<String, dynamic> toJson() =>
      {'file': file, 'tab': tab, if (range != null) 'range': range!.toJson(), if (chart != null) 'chart': chart};
  static SheetLink? fromJson(dynamic v) {
    final j = _m(v);
    if (j['file'] is! String) return null;
    return SheetLink('${j['file']}',
        tab: '${j['tab'] ?? ''}',
        range: _l(j['range']).length == 4 ? CellRange.fromJson(j['range']) : null,
        chart: j['chart'] as String?);
  }
}

/// ---------------------------------------------------------------- documents

enum BlockType {
  paragraph('Normal text'),
  title('Title'),
  h1('Heading 1'),
  h2('Heading 2'),
  h3('Heading 3'),
  quote('Quote'),
  code('Code'),
  bullet('Bulleted list'),
  number('Numbered list'),
  check('Checklist'),
  image('Image'),
  table('Table'),
  divider('Divider'),
  pageBreak('Page break');

  const BlockType(this.label);
  final String label;

  bool get isText => index <= BlockType.check.index;
  bool get isList => this == bullet || this == number || this == check;
  bool get isHeading => this == h1 || this == h2 || this == h3 || this == title;
  static BlockType parse(dynamic v) =>
      BlockType.values.firstWhere((t) => t.name == v, orElse: () => BlockType.paragraph);
}

class DocComment {
  DocComment(this.text, this.at, {this.resolved = false});
  String text;
  final DateTime at;
  bool resolved;
  Map<String, dynamic> toJson() => {'text': text, 'at': at.toIso8601String(), 'resolved': resolved};
  factory DocComment.fromJson(Map<String, dynamic> j) =>
      DocComment('${j['text']}', DateTime.tryParse('${j['at']}') ?? DateTime.now(), resolved: j['resolved'] == true);
}

class DocBlock {
  DocBlock({
    String? id,
    this.type = BlockType.paragraph,
    RichContent? text,
    this.align = 'left',
    this.indent = 0,
    this.checked = false,
    this.asset,
    this.width = 1,
    this.aspect = 1.5,
    this.rows,
    this.link,
    List<DocComment>? comments,
  })  : id = id ?? newId(),
        text = text ?? RichContent.empty,
        comments = comments ?? [];

  factory DocBlock.text(String s, [BlockType type = BlockType.paragraph]) =>
      DocBlock(type: type, text: RichContent.plain(s));

  factory DocBlock.table(List<List<String>> data) => DocBlock(type: BlockType.table, rows: [
        for (var r = 0; r < data.length; r++)
          [
            for (final c in data[r])
              r == 0 ? RichContent([TextRun(c, const TextAttrs(bold: true))]) : RichContent.plain(c)
          ],
      ]);

  final String id;
  BlockType type;
  RichContent text;

  /// left, center, right or justify.
  String align;
  int indent;
  bool checked;

  /// Asset name of an image block.
  String? asset;

  /// Image width as a fraction of the text column.
  double width;

  /// Image width / height.
  double aspect;
  List<List<RichContent>>? rows;

  /// Set on a table or picture of a chart that comes from a spreadsheet.
  SheetLink? link;
  final List<DocComment> comments;

  String get plain => type == BlockType.table
      ? (rows ?? const []).map((r) => r.map((c) => c.text).join('\t')).join('\n')
      : text.text;

  Map<String, dynamic> toJson() => {
        'id': id,
        'type': type.name,
        if (!text.isEmpty) 'text': text.toJson(),
        if (align != 'left') 'align': align,
        if (indent != 0) 'indent': indent,
        if (checked) 'checked': true,
        if (asset != null) 'asset': asset,
        if (type == BlockType.image) 'width': width,
        if (type == BlockType.image) 'aspect': aspect,
        if (rows != null)
          'rows': [
            for (final r in rows!) [for (final c in r) c.toJson()]
          ],
        if (link != null) 'link': link!.toJson(),
        if (comments.isNotEmpty) 'comments': [for (final c in comments) c.toJson()],
      };

  factory DocBlock.fromJson(Map<String, dynamic> j) => DocBlock(
        id: j['id'] as String?,
        type: BlockType.parse(j['type']),
        text: RichContent.fromJson(j['text']),
        align: '${j['align'] ?? 'left'}',
        indent: _i(j['indent'], 0),
        checked: j['checked'] == true,
        asset: j['asset'] as String?,
        width: _d(j['width'], 1),
        aspect: _d(j['aspect'], 1.5),
        rows: j['rows'] == null
            ? null
            : [
                for (final r in _l(j['rows'])) [for (final c in _l(r)) RichContent.fromJson(c)]
              ],
        link: SheetLink.fromJson(j['link']),
        comments: [for (final c in _l(j['comments'])) DocComment.fromJson(_m(c))],
      );
}

class DocContent {
  DocContent({
    List<DocBlock>? blocks,
    this.paper = 'A4',
    this.landscape = false,
    this.margin = 72,
    this.header = '',
    this.footer = '',
    this.pageNumbers = true,
    this.lineSpacing = 1.4,
    this.font = 'Default',
  }) : blocks = blocks ?? [DocBlock()] {
    if (this.blocks.isEmpty) this.blocks.add(DocBlock());
  }

  final List<DocBlock> blocks;
  String paper;
  bool landscape;

  /// Points on every side.
  double margin;
  String header;
  String footer;
  bool pageNumbers;
  double lineSpacing;
  String font;

  static const papers = <String, (double, double)>{
    'A4': (595, 842),
    'Letter': (612, 792),
    'Legal': (612, 1008),
    'A5': (420, 595),
  };

  double get pageWidth => landscape ? papers[paper]!.$2 : papers[paper]!.$1;
  double get pageHeight => landscape ? papers[paper]!.$1 : papers[paper]!.$2;

  /// Number shown beside a numbered-list block.
  int numberFor(int index) {
    final indent = blocks[index].indent;
    var n = 1;
    for (var i = index - 1; i >= 0; i--) {
      final b = blocks[i];
      if (!b.type.isList || b.indent < indent) break;
      if (b.indent == indent) {
        if (b.type != BlockType.number) break;
        n++;
      }
    }
    return n;
  }

  String get plainText => blocks.map((b) => b.plain).join('\n');
  int get wordCount => RegExp(r'\S+').allMatches(plainText).length;

  Map<String, dynamic> toJson() => {
        'blocks': [for (final b in blocks) b.toJson()],
        'paper': paper,
        'landscape': landscape,
        'margin': margin,
        'header': header,
        'footer': footer,
        'pageNumbers': pageNumbers,
        'lineSpacing': lineSpacing,
        'font': font,
      };

  factory DocContent.fromJson(Map<String, dynamic> j) => DocContent(
        blocks: [for (final b in _l(j['blocks'])) DocBlock.fromJson(_m(b))],
        paper: papers.containsKey(j['paper']) ? '${j['paper']}' : 'A4',
        landscape: j['landscape'] == true,
        margin: _d(j['margin'], 72),
        header: '${j['header'] ?? ''}',
        footer: '${j['footer'] ?? ''}',
        pageNumbers: j['pageNumbers'] != false,
        lineSpacing: _d(j['lineSpacing'], 1.4),
        font: '${j['font'] ?? 'Default'}',
      );
}

/// ------------------------------------------------------------------- charts

enum ChartType {
  column('Column'),
  bar('Bar'),
  line('Line'),
  area('Area'),
  pie('Pie'),
  donut('Donut');

  const ChartType(this.label);
  final String label;
  static ChartType parse(dynamic v) =>
      ChartType.values.firstWhere((t) => t.name == v, orElse: () => ChartType.column);
}

class ChartSeries {
  ChartSeries(this.name, this.values);
  final String name;
  final List<double> values;
}

class ChartData {
  ChartData({this.type = ChartType.column, this.title = '', List<String>? labels, List<ChartSeries>? series})
      : labels = labels ?? [],
        series = series ?? [];
  ChartType type;
  String title;
  final List<String> labels;
  final List<ChartSeries> series;

  /// Builds chart data from a grid whose first row and column are headings.
  factory ChartData.fromGrid(ChartType type, String title, List<List<String>> grid) {
    if (grid.length < 2 || grid.first.length < 2) return ChartData(type: type, title: title);
    double number(String s) => double.tryParse(s.replaceAll(RegExp(r'[^0-9.\-]'), '')) ?? 0;
    return ChartData(
      type: type,
      title: title,
      labels: [for (final r in grid.skip(1)) r.first],
      series: [
        for (var c = 1; c < grid.first.length; c++)
          ChartSeries(grid.first[c], [for (final r in grid.skip(1)) c < r.length ? number(r[c]) : 0]),
      ],
    );
  }

  List<List<String>> toGrid() => [
        ['', for (final s in series) s.name],
        for (var i = 0; i < labels.length; i++)
          [labels[i], for (final s in series) i < s.values.length ? _trim(s.values[i]) : ''],
      ];
  static String _trim(double v) => v == v.roundToDouble() ? v.toStringAsFixed(0) : '$v';

  Map<String, dynamic> toJson() => {
        'type': type.name,
        'title': title,
        'labels': labels,
        'series': [
          for (final s in series) {'name': s.name, 'values': s.values}
        ],
      };
  factory ChartData.fromJson(Map<String, dynamic> j) => ChartData(
        type: ChartType.parse(j['type']),
        title: '${j['title'] ?? ''}',
        labels: [for (final x in _l(j['labels'])) '$x'],
        series: [
          for (final s in _l(j['series']))
            ChartSeries('${_m(s)['name'] ?? ''}', [for (final v in _l(_m(s)['values'])) _d(v, 0)]),
        ],
      );
}

/// ------------------------------------------------------------- spreadsheets

class CellPos {
  const CellPos(this.row, this.col);
  final int row;
  final int col;
  int get key => row * 16384 + col;
  static CellPos fromKey(int k) => CellPos(k ~/ 16384, k % 16384);
  @override
  bool operator ==(Object other) => other is CellPos && other.row == row && other.col == col;
  @override
  int get hashCode => key;
}

String columnName(int col) {
  var n = col + 1;
  var s = '';
  while (n > 0) {
    final r = (n - 1) % 26;
    s = String.fromCharCode(65 + r) + s;
    n = (n - 1) ~/ 26;
  }
  return s;
}

int columnIndex(String name) {
  var n = 0;
  for (final c in name.toUpperCase().codeUnits) {
    n = n * 26 + (c - 64);
  }
  return n - 1;
}

class CellRange {
  const CellRange(this.top, this.left, this.bottom, this.right);
  factory CellRange.between(CellPos a, CellPos b) =>
      CellRange(min(a.row, b.row), min(a.col, b.col), max(a.row, b.row), max(a.col, b.col));

  final int top;
  final int left;
  final int bottom;
  final int right;

  int get rowCount => bottom - top + 1;
  int get colCount => right - left + 1;
  bool get isSingle => rowCount == 1 && colCount == 1;
  bool contains(int r, int c) => r >= top && r <= bottom && c >= left && c <= right;
  bool overlaps(CellRange o) => !(o.left > right || o.right < left || o.top > bottom || o.bottom < top);
  String get label => isSingle
      ? '${columnName(left)}${top + 1}'
      : '${columnName(left)}${top + 1}:${columnName(right)}${bottom + 1}';

  static CellRange? parse(String s) {
    final m = RegExp(r'^\$?([A-Za-z]{1,3})\$?(\d+)(?::\$?([A-Za-z]{1,3})\$?(\d+))?$').firstMatch(s.trim());
    if (m == null) return null;
    final a = CellPos(int.parse(m[2]!) - 1, columnIndex(m[1]!));
    final b = m[3] == null ? a : CellPos(int.parse(m[4]!) - 1, columnIndex(m[3]!));
    if (a.row < 0 || b.row < 0) return null;
    return CellRange.between(a, b);
  }

  List<int> toJson() => [top, left, bottom, right];
  factory CellRange.fromJson(dynamic j) {
    final l = _l(j);
    return CellRange(_i(l[0], 0), _i(l[1], 0), _i(l[2], 0), _i(l[3], 0));
  }
}

class CellStyle {
  const CellStyle({
    this.bold = false,
    this.italic = false,
    this.underline = false,
    this.strike = false,
    this.wrap = false,
    this.color,
    this.fill,
    this.align,
    this.size,
    this.format = 'general',
    this.symbol = '₹',
    this.decimals,
    this.borders = 0,
  });
  static const plain = CellStyle();

  final bool bold;
  final bool italic;
  final bool underline;
  final bool strike;
  final bool wrap;
  final int? color;
  final int? fill;

  /// left, center, right, or null to follow the value type.
  final String? align;
  final double? size;

  /// general, number, currency, percent, date, time, datetime, scientific, text.
  final String format;
  final String symbol;
  final int? decimals;

  /// Bit mask: 1 top, 2 right, 4 bottom, 8 left.
  final int borders;

  factory CellStyle.fromJson(Map<String, dynamic> j) => CellStyle(
        bold: j['b'] == true,
        italic: j['i'] == true,
        underline: j['u'] == true,
        strike: j['s'] == true,
        wrap: j['w'] == true,
        color: (j['c'] as num?)?.toInt(),
        fill: (j['bg'] as num?)?.toInt(),
        align: j['a'] as String?,
        size: (j['z'] as num?)?.toDouble(),
        format: '${j['f'] ?? 'general'}',
        symbol: '${j['y'] ?? '₹'}',
        decimals: (j['d'] as num?)?.toInt(),
        borders: _i(j['o'], 0),
      );
  Map<String, dynamic> toJson() => {
        if (bold) 'b': true,
        if (italic) 'i': true,
        if (underline) 'u': true,
        if (strike) 's': true,
        if (wrap) 'w': true,
        if (color != null) 'c': color,
        if (fill != null) 'bg': fill,
        if (align != null) 'a': align,
        if (size != null) 'z': size,
        if (format != 'general') 'f': format,
        if (symbol != '₹') 'y': symbol,
        if (decimals != null) 'd': decimals,
        if (borders != 0) 'o': borders,
      };
  CellStyle patched(Map<String, dynamic> patch) => CellStyle.fromJson({...toJson(), ...patch});
  bool get isPlain => toJson().isEmpty;
}

class Cell {
  const Cell(this.raw, [this.style = CellStyle.plain]);
  final String raw;
  final CellStyle style;
  bool get isFormula => raw.length > 1 && raw.startsWith('=');
}

/// Highlights cells whose value satisfies [op] against [value].
class CondRule {
  CondRule(this.range, this.op, this.value, this.fill, this.color);
  CellRange range;

  /// gt, lt, eq, contains, empty or notEmpty.
  final String op;
  final String value;
  final int fill;
  final int color;
  Map<String, dynamic> toJson() =>
      {'range': range.toJson(), 'op': op, 'value': value, 'fill': fill, 'color': color};
  factory CondRule.fromJson(Map<String, dynamic> j) => CondRule(CellRange.fromJson(j['range']), '${j['op']}',
      '${j['value']}', _i(j['fill'], 0xFFFFF2CC), _i(j['color'], 0xFF7F6000));
}

/// A drop-down list limiting what can be entered in [range].
class ListRule {
  ListRule(this.range, this.options);
  CellRange range;
  final List<String> options;
  Map<String, dynamic> toJson() => {'range': range.toJson(), 'options': options};
  factory ListRule.fromJson(Map<String, dynamic> j) =>
      ListRule(CellRange.fromJson(j['range']), [for (final o in _l(j['options'])) '$o']);
}

class SheetChart {
  SheetChart({String? id, required this.type, required this.title, required this.range, this.x = 80, this.y = 80, this.w = 340, this.h = 230})
      : id = id ?? newId();
  final String id;
  ChartType type;
  String title;
  CellRange range;
  double x;
  double y;
  double w;
  double h;
  Map<String, dynamic> toJson() =>
      {'id': id, 'type': type.name, 'title': title, 'range': range.toJson(), 'x': x, 'y': y, 'w': w, 'h': h};
  factory SheetChart.fromJson(Map<String, dynamic> j) => SheetChart(
      id: j['id'] as String?,
      type: ChartType.parse(j['type']),
      title: '${j['title'] ?? ''}',
      range: CellRange.fromJson(j['range']),
      x: _d(j['x'], 80),
      y: _d(j['y'], 80),
      w: _d(j['w'], 340),
      h: _d(j['h'], 230));
}

class SheetTab {
  SheetTab(this.name);
  static const defaultWidth = 100.0;
  static const defaultHeight = 28.0;

  String name;
  int rowCount = 200;
  int colCount = 26;
  final Map<int, Cell> cells = {};
  final Map<int, double> colWidths = {};
  final Map<int, double> rowHeights = {};
  final Set<int> hiddenRows = {};
  final Set<int> hiddenCols = {};
  final List<CellRange> merges = [];
  final List<SheetChart> charts = [];
  final List<CondRule> condRules = [];
  final List<ListRule> listRules = [];
  int freezeRows = 0;
  int freezeCols = 0;

  Cell? cell(int r, int c) => cells[r * 16384 + c];
  String raw(int r, int c) => cell(r, c)?.raw ?? '';
  CellStyle style(int r, int c) => cell(r, c)?.style ?? CellStyle.plain;

  void put(int r, int c, Cell value) {
    if (r >= rowCount) rowCount = r + 20;
    if (c >= colCount) colCount = c + 5;
    final key = r * 16384 + c;
    if (value.raw.isEmpty && value.style.isPlain) {
      cells.remove(key);
    } else {
      cells[key] = value;
    }
  }

  void setRaw(int r, int c, String raw) => put(r, c, Cell(raw, style(r, c)));
  void patchStyle(int r, int c, Map<String, dynamic> patch) =>
      put(r, c, Cell(raw(r, c), style(r, c).patched(patch)));

  double widthOf(int c) => hiddenCols.contains(c) ? 0 : colWidths[c] ?? defaultWidth;
  double heightOf(int r) => hiddenRows.contains(r) ? 0 : rowHeights[r] ?? defaultHeight;

  /// Smallest range from A1 that covers every non-empty cell.
  CellRange get usedRange {
    var r = 0, c = 0;
    cells.forEach((k, v) {
      if (v.raw.isEmpty) return;
      final p = CellPos.fromKey(k);
      r = max(r, p.row);
      c = max(c, p.col);
    });
    return CellRange(0, 0, r, c);
  }

  CellRange? mergeAt(int r, int c) {
    for (final m in merges) {
      if (m.contains(r, c)) return m;
    }
    return null;
  }

  Map<String, dynamic> toJson() => {
        'name': name,
        'rows': rowCount,
        'cols': colCount,
        'cells': {
          for (final e in cells.entries)
            '${e.key}': e.value.style.isPlain ? e.value.raw : [e.value.raw, e.value.style.toJson()]
        },
        'widths': {for (final e in colWidths.entries) '${e.key}': e.value},
        'heights': {for (final e in rowHeights.entries) '${e.key}': e.value},
        'hidden': hiddenRows.toList(),
        'hiddenCols': hiddenCols.toList(),
        'merges': [for (final m in merges) m.toJson()],
        'charts': [for (final c in charts) c.toJson()],
        'cond': [for (final c in condRules) c.toJson()],
        'lists': [for (final c in listRules) c.toJson()],
        'freezeRows': freezeRows,
        'freezeCols': freezeCols,
      };

  factory SheetTab.fromJson(Map<String, dynamic> j) {
    final t = SheetTab('${j['name'] ?? 'Sheet'}')
      ..rowCount = _i(j['rows'], 200)
      ..colCount = _i(j['cols'], 26)
      ..freezeRows = _i(j['freezeRows'], 0)
      ..freezeCols = _i(j['freezeCols'], 0);
    _m(j['cells']).forEach((k, v) {
      t.cells[int.parse(k)] =
          v is List ? Cell('${v[0]}', CellStyle.fromJson(_m(v[1]))) : Cell('$v');
    });
    _m(j['widths']).forEach((k, v) => t.colWidths[int.parse(k)] = _d(v, defaultWidth));
    _m(j['heights']).forEach((k, v) => t.rowHeights[int.parse(k)] = _d(v, defaultHeight));
    t.hiddenRows.addAll([for (final r in _l(j['hidden'])) _i(r, 0)]);
    t.hiddenCols.addAll([for (final c in _l(j['hiddenCols'])) _i(c, 0)]);
    t.merges.addAll([for (final x in _l(j['merges'])) CellRange.fromJson(x)]);
    t.charts.addAll([for (final x in _l(j['charts'])) SheetChart.fromJson(_m(x))]);
    t.condRules.addAll([for (final x in _l(j['cond'])) CondRule.fromJson(_m(x))]);
    t.listRules.addAll([for (final x in _l(j['lists'])) ListRule.fromJson(_m(x))]);
    return t;
  }
}

class SheetContent {
  SheetContent({List<SheetTab>? tabs, this.active = 0}) : tabs = tabs ?? [SheetTab('Sheet1')] {
    if (this.tabs.isEmpty) this.tabs.add(SheetTab('Sheet1'));
    if (active < 0 || active >= this.tabs.length) active = 0;
  }
  final List<SheetTab> tabs;
  int active;
  SheetTab get tab => tabs[active];

  String get plainText => tabs.map((t) => t.cells.values.map((c) => c.raw).join(' ')).join('\n');

  Map<String, dynamic> toJson() => {
        'tabs': [for (final t in tabs) t.toJson()],
        'active': active
      };
  factory SheetContent.fromJson(Map<String, dynamic> j) =>
      SheetContent(tabs: [for (final t in _l(j['tabs'])) SheetTab.fromJson(_m(t))], active: _i(j['active'], 0));
}

/// ------------------------------------------------------------ presentations

enum ElementType { text, shape, image, chart, table }

enum ShapeKind {
  rectangle('Rectangle', 'rect'),
  rounded('Rounded', 'roundRect'),
  ellipse('Ellipse', 'ellipse'),
  triangle('Triangle', 'triangle'),
  diamond('Diamond', 'diamond'),
  arrow('Arrow', 'rightArrow'),
  star('Star', 'star5'),
  line('Line', 'line');

  const ShapeKind(this.label, this.ooxml);
  final String label;
  final String ooxml;
}

class SlideElement {
  SlideElement({
    String? id,
    required this.type,
    required this.x,
    required this.y,
    required this.w,
    required this.h,
    this.rotation = 0,
    this.text = '',
    this.placeholder = '',
    this.size = 24,
    this.color = 0xFF0B1B4A,
    this.bold = false,
    this.italic = false,
    this.underline = false,
    this.align = 'left',
    this.vAlign = 'top',
    this.bullets = false,
    this.shape = ShapeKind.rectangle,
    this.fill,
    this.stroke,
    this.strokeWidth = 0,
    this.opacity = 1,
    this.asset,
    this.chart,
    this.rows,
    this.link,
  }) : id = id ?? newId();

  final String id;
  final ElementType type;

  /// Position and size in points on a 960 x 540 slide.
  double x;
  double y;
  double w;
  double h;

  /// Degrees, clockwise.
  double rotation;
  String text;
  String placeholder;
  double size;
  int color;
  bool bold;
  bool italic;
  bool underline;
  String align;
  String vAlign;
  bool bullets;
  ShapeKind shape;
  int? fill;
  int? stroke;
  double strokeWidth;
  double opacity;
  String? asset;
  ChartData? chart;
  List<List<String>>? rows;

  /// Set on a table or chart that comes from a spreadsheet.
  SheetLink? link;

  SlideElement duplicate() => SlideElement.fromJson({...toJson(), 'id': newId(), 'x': x + 20, 'y': y + 20});

  Map<String, dynamic> toJson() => {
        'id': id,
        'type': type.name,
        'x': x,
        'y': y,
        'w': w,
        'h': h,
        'rotation': rotation,
        'text': text,
        'placeholder': placeholder,
        'size': size,
        'color': color,
        'bold': bold,
        'italic': italic,
        'underline': underline,
        'align': align,
        'vAlign': vAlign,
        'bullets': bullets,
        'shape': shape.name,
        'fill': fill,
        'stroke': stroke,
        'strokeWidth': strokeWidth,
        'opacity': opacity,
        'asset': asset,
        'chart': chart?.toJson(),
        'rows': rows,
        if (link != null) 'link': link!.toJson(),
      };

  factory SlideElement.fromJson(Map<String, dynamic> j) => SlideElement(
        id: j['id'] as String?,
        type: ElementType.values.firstWhere((t) => t.name == j['type'], orElse: () => ElementType.text),
        x: _d(j['x'], 0),
        y: _d(j['y'], 0),
        w: _d(j['w'], 200),
        h: _d(j['h'], 100),
        rotation: _d(j['rotation'], 0),
        text: '${j['text'] ?? ''}',
        placeholder: '${j['placeholder'] ?? ''}',
        size: _d(j['size'], 24),
        color: _i(j['color'], 0xFF0B1B4A),
        bold: j['bold'] == true,
        italic: j['italic'] == true,
        underline: j['underline'] == true,
        align: '${j['align'] ?? 'left'}',
        vAlign: '${j['vAlign'] ?? 'top'}',
        bullets: j['bullets'] == true,
        shape: ShapeKind.values.firstWhere((s) => s.name == j['shape'], orElse: () => ShapeKind.rectangle),
        fill: (j['fill'] as num?)?.toInt(),
        stroke: (j['stroke'] as num?)?.toInt(),
        strokeWidth: _d(j['strokeWidth'], 0),
        opacity: _d(j['opacity'], 1),
        asset: j['asset'] as String?,
        chart: j['chart'] == null ? null : ChartData.fromJson(_m(j['chart'])),
        rows: j['rows'] == null
            ? null
            : [
                for (final r in _l(j['rows'])) [for (final c in _l(r)) '$c']
              ],
        link: SheetLink.fromJson(j['link']),
      );
}

class DeckTheme {
  const DeckTheme(this.id, this.label, this.background, this.background2, this.title, this.body, this.accent, this.accent2);
  final String id;
  final String label;
  final int background;
  final int background2;
  final int title;
  final int body;
  final int accent;
  final int accent2;

  static const all = [
    DeckTheme('clean', 'Clean', 0xFFFFFFFF, 0xFFFFFFFF, 0xFF0B1B4A, 0xFF44506B, 0xFF2F6BFF, 0xFF12C784),
    DeckTheme('sky', 'Sky', 0xFFFFFFFF, 0xFFDCEBFF, 0xFF0B1B4A, 0xFF3B4A6B, 0xFF1E88FF, 0xFF16C7A3),
    DeckTheme('midnight', 'Midnight', 0xFF0B1B4A, 0xFF152C70, 0xFFFFFFFF, 0xFFD5DEF5, 0xFF4F8BFF, 0xFF2FE0A0),
    DeckTheme('sunrise', 'Sunrise', 0xFFFFF8F1, 0xFFFFE3C7, 0xFF5A2A06, 0xFF6B4A33, 0xFFFF8A2B, 0xFFE5484D),
    DeckTheme('forest', 'Forest', 0xFFF4FBF7, 0xFFD7F3E5, 0xFF07382A, 0xFF35574A, 0xFF0E9F6E, 0xFF2F6BFF),
    DeckTheme('slate', 'Slate', 0xFF1F2430, 0xFF1F2430, 0xFFFFFFFF, 0xFFC5CBD8, 0xFFFF8A2B, 0xFF4F8BFF),
  ];
  static DeckTheme byId(String id) => all.firstWhere((t) => t.id == id, orElse: () => all.first);
}

class Slide {
  Slide({String? id, List<SlideElement>? elements, this.background, this.background2, this.notes = '', this.transition = 'fade', this.hidden = false})
      : id = id ?? newId(),
        elements = elements ?? [];
  final String id;
  final List<SlideElement> elements;

  /// Overrides the theme background when set.
  int? background;
  int? background2;
  String notes;

  /// none, fade, slide or zoom.
  String transition;
  bool hidden;

  Slide duplicate() => Slide.fromJson({
        ...toJson(),
        'id': newId(),
        'elements': [
          for (final e in elements) {...e.toJson(), 'id': newId()}
        ],
      });

  Map<String, dynamic> toJson() => {
        'id': id,
        'elements': [for (final e in elements) e.toJson()],
        'background': background,
        'background2': background2,
        'notes': notes,
        'transition': transition,
        'hidden': hidden,
      };
  factory Slide.fromJson(Map<String, dynamic> j) => Slide(
        id: j['id'] as String?,
        elements: [for (final e in _l(j['elements'])) SlideElement.fromJson(_m(e))],
        background: (j['background'] as num?)?.toInt(),
        background2: (j['background2'] as num?)?.toInt(),
        notes: '${j['notes'] ?? ''}',
        transition: '${j['transition'] ?? 'fade'}',
        hidden: j['hidden'] == true,
      );
}

/// Ready-made slide arrangements.
enum SlideLayout {
  title('Title slide'),
  content('Title and content'),
  twoColumns('Two columns'),
  section('Section header'),
  picture('Picture and caption'),
  quote('Quote'),
  blank('Blank');

  const SlideLayout(this.label);
  final String label;

  Slide build(DeckTheme t, {String title = '', String body = '', String body2 = ''}) {
    SlideElement text(double x, double y, double w, double h, String s, String hint,
            {double size = 22, bool bold = false, bool bullets = false, String align = 'left', String v = 'top', int? color}) =>
        SlideElement(
            type: ElementType.text, x: x, y: y, w: w, h: h, text: s, placeholder: hint,
            size: size, bold: bold, bullets: bullets, align: align, vAlign: v, color: color ?? t.body);
    SlideElement bar(double x, double y, double w, double h) => SlideElement(
        type: ElementType.shape, shape: ShapeKind.rounded, x: x, y: y, w: w, h: h, fill: t.accent);
    final heading =
        text(56, 36, 848, 64, title, 'Slide title', size: 34, bold: true, v: 'middle', color: t.title);
    switch (this) {
      case SlideLayout.title:
        return Slide(elements: [
          bar(80, 170, 72, 6),
          text(80, 188, 800, 110, title, 'Presentation title', size: 52, bold: true, v: 'middle', color: t.title),
          text(80, 306, 800, 60, body, 'Subtitle', size: 24),
        ]);
      case SlideLayout.content:
        return Slide(elements: [heading, text(56, 124, 848, 360, body, 'Add your points', bullets: true)]);
      case SlideLayout.twoColumns:
        return Slide(elements: [
          heading,
          text(56, 124, 412, 360, body, 'Left column', bullets: true, size: 20),
          text(492, 124, 412, 360, body2, 'Right column', bullets: true, size: 20),
        ]);
      case SlideLayout.section:
        return Slide(background: t.accent, background2: t.accent, elements: [
          text(80, 200, 800, 90, title, 'Section title', size: 46, bold: true, v: 'middle', color: 0xFFFFFFFF),
          text(80, 296, 800, 60, body, 'Short description', color: 0xFFFFFFFF),
        ]);
      case SlideLayout.picture:
        return Slide(elements: [
          heading,
          SlideElement(type: ElementType.shape, shape: ShapeKind.rounded, x: 56, y: 124, w: 480, h: 360, fill: t.accent2, opacity: 0.18),
          text(564, 124, 340, 360, body, 'Caption', size: 20, v: 'middle'),
        ]);
      case SlideLayout.quote:
        return Slide(elements: [
          bar(80, 140, 6, 220),
          text(112, 140, 760, 170, title, 'Quote', size: 36, bold: true, v: 'middle', color: t.title),
          text(112, 320, 760, 40, body, 'Name, role', size: 20),
        ]);
      case SlideLayout.blank:
        return Slide();
    }
  }
}

class DeckContent {
  DeckContent({List<Slide>? slides, this.themeId = 'clean'}) : slides = slides ?? [] {
    if (this.slides.isEmpty) this.slides.add(SlideLayout.title.build(theme));
  }
  final List<Slide> slides;
  String themeId;
  static const width = 960.0;
  static const height = 540.0;

  DeckTheme get theme => DeckTheme.byId(themeId);

  /// Recolours every element that still uses a colour from the old theme.
  void applyTheme(String id) {
    final from = theme;
    themeId = id;
    final to = theme;
    int? map(int? c) {
      if (c == null) return null;
      if (c == from.accent) return to.accent;
      if (c == from.accent2) return to.accent2;
      if (c == from.title) return to.title;
      if (c == from.body) return to.body;
      return c;
    }

    for (final s in slides) {
      final onAccent = s.background == from.accent;
      s.background = map(s.background);
      s.background2 = map(s.background2);
      for (final e in s.elements) {
        if (!onAccent) e.color = map(e.color) ?? e.color;
        e.fill = map(e.fill);
        e.stroke = map(e.stroke);
      }
    }
  }

  String get plainText => slides
      .map((s) => [...s.elements.map((e) => e.text), s.notes].where((t) => t.isNotEmpty).join('\n'))
      .join('\n');

  Map<String, dynamic> toJson() => {
        'theme': themeId,
        'slides': [for (final s in slides) s.toJson()]
      };
  factory DeckContent.fromJson(Map<String, dynamic> j) => DeckContent(
      themeId: '${j['theme'] ?? 'clean'}', slides: [for (final s in _l(j['slides'])) Slide.fromJson(_m(s))]);
}
