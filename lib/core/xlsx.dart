/// Excel (.xlsx) import and export.
library;

import 'dart:typed_data';

import 'formula.dart';
import 'models.dart';
import 'ooxml.dart';

const _s = 'http://schemas.openxmlformats.org/spreadsheetml/2006/main';

String _formatCode(CellStyle s) {
  String zeros(int n) => n == 0 ? '' : '.${'0' * n}';
  switch (s.format) {
    case 'number':
      return '#,##0${zeros(s.decimals ?? 2)}';
    case 'currency':
      final d = zeros(s.decimals ?? 2);
      return s.symbol == '₹'
          ? '[>=10000000]"₹"##\\,##\\,##\\,##0$d;[>=100000]"₹"##\\,##\\,##0$d;"₹"##,##0$d'
          : '"${s.symbol}"#,##0$d';
    case 'percent':
      return '0${zeros(s.decimals ?? 0)}%';
    case 'date':
      return 'dd mmm yyyy';
    case 'time':
      return 'hh:mm';
    case 'datetime':
      return 'dd mmm yyyy hh:mm';
    case 'scientific':
      return '0${zeros(s.decimals ?? 2)}E+00';
    case 'text':
      return '@';
    default:
      return s.decimals == null ? 'General' : '0${zeros(s.decimals!)}';
  }
}

Uint8List exportXlsx(SheetContent content) {
  final engine = SheetEngine(content);
  final zip = ZipWriter();
  final fonts = <String>['<font><sz val="11"/><name val="Calibri"/></font>'];
  final fills = <String>['<fill><patternFill patternType="none"/></fill>', '<fill><patternFill patternType="gray125"/></fill>'];
  final borders = <String>['<border><left/><right/><top/><bottom/><diagonal/></border>'];
  final formats = <String>[];
  final xfs = <String>['<xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>'];
  int intern(List<String> list, String v) {
    final i = list.indexOf(v);
    if (i >= 0) return i;
    list.add(v);
    return list.length - 1;
  }

  final styleCache = <String, int>{'{}': 0};
  int styleId(CellStyle s) => styleCache.putIfAbsent(s.toJson().toString(), () {
        final font = intern(
            fonts,
            '<font>${s.bold ? '<b/>' : ''}${s.italic ? '<i/>' : ''}${s.strike ? '<strike/>' : ''}${s.underline ? '<u/>' : ''}'
            '<sz val="${s.size ?? 11}"/>${s.color == null ? '' : '<color rgb="FF${hex6(s.color!)}"/>'}<name val="Calibri"/></font>');
        final fill = s.fill == null
            ? 0
            : intern(fills,
                '<fill><patternFill patternType="solid"><fgColor rgb="FF${hex6(s.fill!)}"/><bgColor indexed="64"/></patternFill></fill>');
        String edge(String n, int bit) =>
            s.borders & bit == 0 ? '<$n/>' : '<$n style="thin"><color rgb="FF6B7793"/></$n>';
        final border = intern(borders,
            '<border>${edge('left', 8)}${edge('right', 2)}${edge('top', 1)}${edge('bottom', 4)}<diagonal/></border>');
        final code = _formatCode(s);
        final fmt = code == 'General' ? 0 : 164 + intern(formats, code);
        final align = s.align == null && !s.wrap
            ? ''
            : '<alignment${s.align == null ? '' : ' horizontal="${s.align}"'}${s.wrap ? ' wrapText="1"' : ''}/>';
        return intern(
            xfs,
            '<xf numFmtId="$fmt" fontId="$font" fillId="$fill" borderId="$border" xfId="0" applyNumberFormat="1" applyFont="1" applyFill="1" applyBorder="1"'
            '${align.isEmpty ? '/>' : ' applyAlignment="1">$align</xf>'}');
      });

  final sheetNames = <String>[];
  for (var t = 0; t < content.tabs.length; t++) {
    final tab = content.tabs[t];
    var name = tab.name.replaceAll(RegExp(r'[\\/?*\[\]:]'), ' ').trim();
    if (name.isEmpty) name = 'Sheet${t + 1}';
    if (name.length > 31) name = name.substring(0, 31);
    while (sheetNames.any((n) => n.toLowerCase() == name.toLowerCase())) {
      name = '${name.substring(0, name.length > 27 ? 27 : name.length)} (${t + 1})';
    }
    sheetNames.add(name);

    final keys = tab.cells.keys.toList()..sort();
    final byRow = <int, List<int>>{};
    for (final k in keys) {
      byRow.putIfAbsent(k ~/ 16384, () => []).add(k % 16384);
    }
    for (final r in [...tab.rowHeights.keys, ...tab.hiddenRows]) {
      byRow.putIfAbsent(r, () => []);
    }
    final data = StringBuffer();
    for (final r in byRow.keys.toList()..sort()) {
      final h = tab.rowHeights[r];
      data.write('<row r="${r + 1}"${h == null ? '' : ' ht="${h * 0.75}" customHeight="1"'}'
          '${tab.hiddenRows.contains(r) ? ' hidden="1"' : ''}>');
      for (final c in byRow[r]!) {
        final cell = tab.cell(r, c)!;
        final ref = '${columnName(c)}${r + 1}';
        final s = styleId(cell.style);
        final at = '<c r="$ref"${s == 0 ? '' : ' s="$s"'}';
        final v = engine.value(tab, r, c);
        final f = cell.isFormula ? '<f>${esc(cell.raw.substring(1))}</f>' : '';
        if (v == null && f.isEmpty) {
          data.write('$at/>');
        } else if (v is double) {
          data.write('$at>$f<v>$v</v></c>');
        } else if (v is bool) {
          data.write('$at t="b">$f<v>${v ? 1 : 0}</v></c>');
        } else if (v is FormulaError) {
          final known = const {'#DIV/0!', '#VALUE!', '#REF!', '#NAME?', '#N/A', '#NUM!'}.contains(v.code);
          data.write('$at t="e">$f<v>${known ? v.code : '#VALUE!'}</v></c>');
        } else if (f.isNotEmpty) {
          data.write('$at t="str">$f<v>${esc('${v ?? ''}')}</v></c>');
        } else {
          data.write('$at t="inlineStr"><is><t xml:space="preserve">${esc('$v')}</t></is></c>');
        }
      }
      data.write('</row>');
    }
    final fr = tab.freezeRows;
    final fc = tab.freezeCols;
    final pane = fr == 0 && fc == 0
        ? ''
        : '<pane${fc > 0 ? ' xSplit="$fc"' : ''}${fr > 0 ? ' ySplit="$fr"' : ''} topLeftCell="${columnName(fc)}${fr + 1}" '
            'activePane="${fr > 0 && fc > 0 ? 'bottomRight' : fr > 0 ? 'bottomLeft' : 'topRight'}" state="frozen"/>';
    final cols = {...tab.colWidths.keys, ...tab.hiddenCols}.toList()..sort();
    final lists = tab.listRules.where((l) => l.options.join(',').length < 255).toList();
    zip.addText(
        'xl/worksheets/sheet${t + 1}.xml',
        '$xmlHead<worksheet xmlns="$_s"><sheetViews><sheetView workbookViewId="0"${t == content.active ? ' tabSelected="1"' : ''}>$pane</sheetView></sheetViews>'
            '${cols.isEmpty ? '' : '<cols>${cols.map((c) => '<col min="${c + 1}" max="${c + 1}" width="${((tab.colWidths[c] ?? SheetTab.defaultWidth) / 7).toStringAsFixed(2)}" customWidth="1"${tab.hiddenCols.contains(c) ? ' hidden="1"' : ''}/>').join()}</cols>'}'
            '<sheetData>$data</sheetData>'
            '${tab.merges.isEmpty ? '' : '<mergeCells count="${tab.merges.length}">${tab.merges.map((m) => '<mergeCell ref="${m.label}"/>').join()}</mergeCells>'}'
            '${lists.isEmpty ? '' : '<dataValidations count="${lists.length}">${lists.map((l) => '<dataValidation type="list" allowBlank="1" showErrorMessage="1" sqref="${l.range.label}"><formula1>"${esc(l.options.join(','))}"</formula1></dataValidation>').join()}</dataValidations>'}'
            '</worksheet>');
  }
  final n = content.tabs.length;
  zip.addText(
      'xl/workbook.xml',
      '$xmlHead<workbook xmlns="$_s" xmlns:r="$relNs"><bookViews><workbookView activeTab="${content.active}"/></bookViews><sheets>'
          '${[for (var i = 0; i < n; i++) '<sheet name="${esc(sheetNames[i])}" sheetId="${i + 1}" r:id="rId${i + 1}"/>'].join()}'
          '</sheets><calcPr calcId="191029" fullCalcOnLoad="1"/></workbook>');
  zip.addText(
      'xl/styles.xml',
      '$xmlHead<styleSheet xmlns="$_s">'
          '${formats.isEmpty ? '' : '<numFmts count="${formats.length}">${[for (var i = 0; i < formats.length; i++) '<numFmt numFmtId="${164 + i}" formatCode="${esc(formats[i])}"/>'].join()}</numFmts>'}'
          '<fonts count="${fonts.length}">${fonts.join()}</fonts><fills count="${fills.length}">${fills.join()}</fills>'
          '<borders count="${borders.length}">${borders.join()}</borders>'
          '<cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>'
          '<cellXfs count="${xfs.length}">${xfs.join()}</cellXfs>'
          '<cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles></styleSheet>');
  zip.addText(
      'xl/_rels/workbook.xml.rels',
      relsXml([
        for (var i = 0; i < n; i++) ('rId${i + 1}', 'worksheet', 'worksheets/sheet${i + 1}.xml', false),
        ('rId${n + 1}', 'styles', 'styles.xml', false),
      ]));
  zip.addText('_rels/.rels', relsXml([('rId1', 'officeDocument', 'xl/workbook.xml', false)]));
  zip.addText(
      '[Content_Types].xml',
      contentTypes({
        '/xl/workbook.xml': 'spreadsheetml.sheet.main',
        '/xl/styles.xml': 'spreadsheetml.styles',
        for (var i = 0; i < n; i++) '/xl/worksheets/sheet${i + 1}.xml': 'spreadsheetml.worksheet',
      }));
  return zip.build();
}

/// Maps an Excel number format to the closest cell format here.
Map<String, dynamic> _fromCode(int id, String? code) {
  if (code == null) {
    if (id == 1) return {'d': 0};
    if (id == 2) return {'d': 2};
    if (id == 3) return {'f': 'number', 'd': 0};
    if (id == 4) return {'f': 'number', 'd': 2};
    if (id == 9) return {'f': 'percent', 'd': 0};
    if (id == 10) return {'f': 'percent', 'd': 2};
    if (id == 11) return {'f': 'scientific'};
    if (id >= 14 && id <= 17) return {'f': 'date'};
    if (id >= 18 && id <= 21) return {'f': 'time'};
    if (id == 22) return {'f': 'datetime'};
    if (id == 49) return {'f': 'text'};
    return {};
  }
  if (code == 'General') return {};
  if (code == '@') return {'f': 'text'};
  final bare = code.replaceAll(RegExp(r'"[^"]*"|\\.|\[[^\]]*\]'), '');
  final decimals = RegExp(r'\.(0+)').firstMatch(bare.split(';').first)?[1]?.length ?? 0;
  if (bare.contains('%')) return {'f': 'percent', 'd': decimals};
  if (RegExp(r'[yd]', caseSensitive: false).hasMatch(bare)) {
    return {'f': RegExp('h', caseSensitive: false).hasMatch(bare) ? 'datetime' : 'date'};
  }
  if (RegExp(r'[hs]', caseSensitive: false).hasMatch(bare)) return {'f': 'time'};
  final cur = RegExp(r'[₹$€£¥]').firstMatch(code.replaceAll(RegExp(r'\[\$-[^\]]*\]'), '').replaceAll('[\$', '['));
  if (cur != null) return {'f': 'currency', 'y': cur[0], 'd': decimals};
  if (RegExp(r'E\+?').hasMatch(bare)) return {'f': 'scientific', 'd': decimals};
  if (bare.contains(',')) return {'f': 'number', 'd': decimals};
  return RegExp('0').hasMatch(bare) ? {'d': decimals} : {};
}

ImportResult<SheetContent> importXlsx(Uint8List bytes) {
  final zip = ZipReader(bytes);
  const main = 'xl/workbook.xml';
  final book = zip.xml(main);
  if (book == null) throw const FormatException('This is not an Excel workbook.');
  final rels = zip.rels(main);
  final shared = [
    for (final si in zip.xml('xl/sharedStrings.xml')?.all('si') ?? const <XmlNode>[])
      [
        ...si.all('t').map((t) => t.text),
        for (final r in si.all('r')) r.child('t')?.text ?? '',
      ].join()
  ];

  final sx = zip.xml('xl/styles.xml');
  final codes = {
    for (final f in sx?.child('numFmts')?.all('numFmt') ?? const <XmlNode>[])
      int.tryParse(f.attr('numFmtId') ?? '') ?? -1: f.attr('formatCode') ?? ''
  };
  bool on(XmlNode? n) => n != null && n.attr('val') != '0';
  final fonts = [
    for (final f in sx?.child('fonts')?.all('font') ?? const <XmlNode>[])
      <String, dynamic>{
        if (on(f.child('b'))) 'b': true,
        if (on(f.child('i'))) 'i': true,
        if (on(f.child('u'))) 'u': true,
        if (on(f.child('strike'))) 's': true,
        if (parseHex(f.child('color')?.attr('rgb')) != null) 'c': parseHex(f.child('color')?.attr('rgb')),
        if ((double.tryParse(f.child('sz')?.attr('val') ?? '') ?? 11) != 11)
          'z': double.tryParse(f.child('sz')?.attr('val') ?? ''),
      }
  ];
  final fills = [
    for (final f in sx?.child('fills')?.all('fill') ?? const <XmlNode>[])
      f.child('patternFill')?.attr('patternType') == 'solid'
          ? parseHex(f.path(['patternFill', 'fgColor'])?.attr('rgb'))
          : null
  ];
  final borders = [
    for (final b in sx?.child('borders')?.all('border') ?? const <XmlNode>[])
      (b.child('top')?.attr('style') != null ? 1 : 0) |
          (b.child('right')?.attr('style') != null ? 2 : 0) |
          (b.child('bottom')?.attr('style') != null ? 4 : 0) |
          (b.child('left')?.attr('style') != null ? 8 : 0)
  ];
  T? at<T>(List<T> l, String? i) {
    final n = int.tryParse(i ?? '') ?? -1;
    return n >= 0 && n < l.length ? l[n] : null;
  }

  final styles = [
    for (final x in sx?.child('cellXfs')?.all('xf') ?? const <XmlNode>[])
      CellStyle.fromJson({
        ...?at(fonts, x.attr('fontId')),
        if (at(fills, x.attr('fillId')) != null) 'bg': at(fills, x.attr('fillId')),
        'o': at(borders, x.attr('borderId')) ?? 0,
        ..._fromCode(int.tryParse(x.attr('numFmtId') ?? '') ?? 0, codes[int.tryParse(x.attr('numFmtId') ?? '') ?? -1]),
        if (const {'left', 'center', 'right'}.contains(x.child('alignment')?.attr('horizontal')))
          'a': x.child('alignment')?.attr('horizontal'),
        if (x.child('alignment')?.attr('wrapText') == '1') 'w': true,
      })
  ];

  final tabs = <SheetTab>[];
  for (final s in book.child('sheets')?.all('sheet') ?? const <XmlNode>[]) {
    final path = rels[s.attr('r:id')];
    final x = path == null ? null : zip.xml(path);
    if (x == null || x.name != 'worksheet') continue;
    final tab = SheetTab(s.attr('name') ?? 'Sheet${tabs.length + 1}');
    final sharedFormulas = <String, (String, int, int)>{};
    var nextRow = 0;
    for (final row in x.child('sheetData')?.all('row') ?? const <XmlNode>[]) {
      final r = (int.tryParse(row.attr('r') ?? '') ?? nextRow + 1) - 1;
      nextRow = r + 1;
      if (row.attr('hidden') == '1') tab.hiddenRows.add(r);
      final ht = double.tryParse(row.attr('ht') ?? '');
      if (ht != null && row.attr('customHeight') == '1') tab.rowHeights[r] = ht / 0.75;
      var nextCol = 0;
      for (final c in row.all('c')) {
        final pos = CellRange.parse(c.attr('r') ?? '');
        final col = pos?.left ?? nextCol;
        nextCol = col + 1;
        final style = at(styles, c.attr('s')) ?? CellStyle.plain;
        final v = c.child('v')?.text ?? '';
        final f = c.child('f');
        var raw = '';
        switch (c.attr('t')) {
          case 's':
            raw = _asText(at(shared, v) ?? '');
          case 'inlineStr':
            raw = _asText(c.descendants('t').map((t) => t.text).join());
          case 'str':
            raw = _asText(v);
          case 'b':
            raw = v == '1' ? 'TRUE' : 'FALSE';
          case 'e':
            raw = v;
          default:
            final d = double.tryParse(v);
            raw = d == null ? v : (d == d.roundToDouble() && d.abs() < 1e15 ? d.toStringAsFixed(0) : '$d');
        }
        if (f != null) {
          final si = f.attr('si');
          if (f.text.isNotEmpty) {
            raw = '=${f.text.replaceAll('_xlfn.', '')}';
            if (f.attr('t') == 'shared' && si != null) sharedFormulas[si] = (raw, r, col);
          } else if (si != null && sharedFormulas[si] != null) {
            final (base, r0, c0) = sharedFormulas[si]!;
            raw = shiftFormula(base, r - r0, col - c0);
          }
        }
        if (raw.isNotEmpty || !style.isPlain) tab.put(r, col, Cell(raw, style));
      }
    }
    for (final c in x.child('cols')?.all('col') ?? const <XmlNode>[]) {
      final a = int.tryParse(c.attr('min') ?? '') ?? 1;
      final b = int.tryParse(c.attr('max') ?? '') ?? a;
      if (c.attr('hidden') == '1') {
        for (var i = a; i <= b && i <= 200; i++) {
          tab.hiddenCols.add(i - 1);
        }
      }
      final w = double.tryParse(c.attr('width') ?? '');
      if (w == null) continue;
      for (var i = a; i <= b && i <= 200; i++) {
        tab.colWidths[i - 1] = (w * 7).clamp(24, 600).toDouble();
      }
    }
    for (final m in x.child('mergeCells')?.all('mergeCell') ?? const <XmlNode>[]) {
      final g = CellRange.parse(m.attr('ref') ?? '');
      if (g != null && !g.isSingle) tab.merges.add(g);
    }
    for (final d in x.child('dataValidations')?.all('dataValidation') ?? const <XmlNode>[]) {
      final list = d.child('formula1')?.text ?? '';
      final g = CellRange.parse((d.attr('sqref') ?? '').split(' ').first);
      if (d.attr('type') == 'list' && list.startsWith('"') && g != null) {
        tab.listRules.add(ListRule(g, list.replaceAll('"', '').split(',').map((e) => e.trim()).toList()));
      }
    }
    final pane = x.child('sheetViews')?.child('sheetView')?.child('pane');
    if (pane?.attr('state') == 'frozen') {
      tab.freezeRows = (double.tryParse(pane?.attr('ySplit') ?? '') ?? 0).toInt();
      tab.freezeCols = (double.tryParse(pane?.attr('xSplit') ?? '') ?? 0).toInt();
    }
    tabs.add(tab);
  }
  final active = int.tryParse(book.path(['bookViews', 'workbookView'])?.attr('activeTab') ?? '') ?? 0;
  return ImportResult(SheetContent(tabs: tabs, active: active));
}

/// Keeps text that looks like a number or formula as text.
String _asText(String s) => s.startsWith('=') || (s.isNotEmpty && parseLiteral(s) is! String) ? "'$s" : s;
