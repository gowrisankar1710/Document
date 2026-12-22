/// PowerPoint (.pptx) import and export.
library;

import 'dart:typed_data';

import 'models.dart';
import 'ooxml.dart';

const _ns = 'xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" '
    'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" '
    'xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"';
const _emptyTree = '<p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr><a:xfrm>'
    '<a:off x="0" y="0"/><a:ext cx="0" cy="0"/><a:chOff x="0" y="0"/><a:chExt cx="0" cy="0"/></a:xfrm></p:grpSpPr>';

int _emu(double pt) => (pt * 12700).round();

/// [rasters] holds PNG pictures of chart elements by element id: charts are
/// exported as images because PowerPoint charts embed a whole workbook.
Uint8List exportPptx(DeckContent deck, AssetReader asset, Map<String, Uint8List> rasters) {
  final zip = ZipWriter();
  final theme = deck.theme;
  var media = 0;
  final n = deck.slides.length;

  String solid(int color, [double opacity = 1]) => '<a:solidFill><a:srgbClr val="${hex6(color)}">'
      '${opacity < 1 ? '<a:alpha val="${(opacity * 100000).round()}"/>' : ''}</a:srgbClr></a:solidFill>';
  String xfrm(SlideElement e, [String tag = 'a']) =>
      '<$tag:xfrm${e.rotation == 0 ? '' : ' rot="${((e.rotation % 360) * 60000).round()}"'}>'
      '<a:off x="${_emu(e.x)}" y="${_emu(e.y)}"/><a:ext cx="${_emu(e.w)}" cy="${_emu(e.h)}"/></$tag:xfrm>';

  String textBody(SlideElement e) {
    final anchor = const {'top': 't', 'middle': 'ctr', 'bottom': 'b'}[e.vAlign] ?? 't';
    final algn = const {'left': 'l', 'center': 'ctr', 'right': 'r'}[e.align] ?? 'l';
    final rpr = 'lang="en-US" sz="${(e.size * 100).round()}"${e.bold ? ' b="1"' : ''}${e.italic ? ' i="1"' : ''}${e.underline ? ' u="sng"' : ''}';
    return '<p:txBody><a:bodyPr wrap="square" lIns="76200" tIns="50800" rIns="76200" bIns="50800" anchor="$anchor"><a:normAutofit/></a:bodyPr><a:lstStyle/>'
        '${e.text.split('\n').map((line) => '<a:p>'
            '${e.bullets ? '<a:pPr marL="342900" indent="-342900" algn="$algn"><a:buFont typeface="Arial"/><a:buChar char="&#8226;"/></a:pPr>' : '<a:pPr algn="$algn"><a:buNone/></a:pPr>'}'
            '${line.isEmpty ? '<a:endParaRPr $rpr/>' : '<a:r><a:rPr $rpr>${solid(e.color)}</a:rPr><a:t>${esc(line)}</a:t></a:r>'}</a:p>').join()}'
        '</p:txBody>';
  }

  for (var i = 0; i < n; i++) {
    final s = deck.slides[i];
    final rels = <(String, String, String, bool)>[('rId1', 'slideLayout', '../slideLayouts/slideLayout1.xml', false)];
    final shapes = StringBuffer();
    var id = 2;
    for (final e in s.elements) {
      final nv = '<p:cNvPr id="$id" name="${e.type.name} $id"/>';
      id++;
      if (e.type == ElementType.image || e.type == ElementType.chart) {
        final bytes = e.type == ElementType.chart ? rasters[e.id] : (e.asset == null ? null : asset(e.asset!));
        if (bytes == null) continue;
        final file = 'image${++media}.${imageExtension(bytes)}';
        zip.addBytes('ppt/media/$file', bytes);
        final rid = 'rId${rels.length + 1}';
        rels.add((rid, 'image', '../media/$file', false));
        shapes.write('<p:pic><p:nvPicPr>$nv<p:cNvPicPr/><p:nvPr/></p:nvPicPr><p:blipFill><a:blip r:embed="$rid"/><a:stretch><a:fillRect/></a:stretch></p:blipFill>'
            '<p:spPr>${xfrm(e)}<a:prstGeom prst="rect"><a:avLst/></a:prstGeom></p:spPr></p:pic>');
      } else if (e.type == ElementType.table) {
        final rows = e.rows ?? const [];
        if (rows.isEmpty || rows.first.isEmpty) continue;
        final cw = _emu(e.w) ~/ rows.first.length;
        final rh = _emu(e.h) ~/ rows.length;
        shapes.write('<p:graphicFrame><p:nvGraphicFramePr>$nv<p:cNvGraphicFramePr/><p:nvPr/></p:nvGraphicFramePr>${xfrm(e, 'p')}'
            '<a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/table"><a:tbl><a:tblPr firstRow="1"/>'
            '<a:tblGrid>${'<a:gridCol w="$cw"/>' * rows.first.length}</a:tblGrid>');
        for (var r = 0; r < rows.length; r++) {
          shapes.write('<a:tr h="$rh">');
          for (final c in rows[r]) {
            final head = r == 0;
            final color = head ? 0xFFFFFFFF : e.color;
            final rpr = 'lang="en-US" sz="${(e.size * 100).round()}"${head ? ' b="1"' : ''}';
            shapes.write('<a:tc><a:txBody><a:bodyPr/><a:lstStyle/><a:p>'
                '${c.isEmpty ? '<a:endParaRPr $rpr/>' : '<a:r><a:rPr $rpr>${solid(color)}</a:rPr><a:t>${esc(c)}</a:t></a:r>'}</a:p></a:txBody>'
                '<a:tcPr anchor="ctr">${head ? solid(e.fill ?? theme.accent) : r.isEven ? solid(e.fill ?? theme.accent, 0.1) : '<a:noFill/>'}</a:tcPr></a:tc>');
          }
          shapes.write('</a:tr>');
        }
        shapes.write('</a:tbl></a:graphicData></a:graphic></p:graphicFrame>');
      } else if (e.type == ElementType.shape && e.shape == ShapeKind.line) {
        shapes.write('<p:cxnSp><p:nvCxnSpPr>$nv<p:cNvCxnSpPr/><p:nvPr/></p:nvCxnSpPr><p:spPr>'
            '<a:xfrm${e.rotation == 0 ? '' : ' rot="${((e.rotation % 360) * 60000).round()}"'}><a:off x="${_emu(e.x)}" y="${_emu(e.y + e.h / 2)}"/><a:ext cx="${_emu(e.w)}" cy="0"/></a:xfrm>'
            '<a:prstGeom prst="line"><a:avLst/></a:prstGeom><a:ln w="${_emu(e.strokeWidth == 0 ? 3 : e.strokeWidth)}">${solid(e.stroke ?? e.fill ?? theme.accent, e.opacity)}</a:ln></p:spPr></p:cxnSp>');
      } else {
        final text = e.type == ElementType.text;
        if (text && e.text.isEmpty) continue; // Unused placeholder.
        shapes.write('<p:sp><p:nvSpPr>$nv<p:cNvSpPr${text ? ' txBox="1"' : ''}/><p:nvPr/></p:nvSpPr><p:spPr>${xfrm(e)}'
            '<a:prstGeom prst="${text ? 'rect' : e.shape.ooxml}"><a:avLst/></a:prstGeom>'
            '${e.fill == null ? '<a:noFill/>' : solid(e.fill!, e.opacity)}'
            '${e.stroke == null || e.strokeWidth == 0 ? '<a:ln><a:noFill/></a:ln>' : '<a:ln w="${_emu(e.strokeWidth)}">${solid(e.stroke!)}</a:ln>'}'
            '</p:spPr>${textBody(e)}</p:sp>');
      }
    }
    final b1 = s.background ?? theme.background;
    final b2 = s.background2 ?? (s.background == null ? theme.background2 : b1);
    final bg = b1 == b2
        ? solid(b1)
        : '<a:gradFill rotWithShape="1"><a:gsLst><a:gs pos="0"><a:srgbClr val="${hex6(b1)}"/></a:gs><a:gs pos="100000"><a:srgbClr val="${hex6(b2)}"/></a:gs></a:gsLst><a:lin ang="2700000" scaled="0"/></a:gradFill>';
    const transitions = {'fade': '<p:fade/>', 'slide': '<p:push dir="l"/>', 'zoom': '<p:zoom/>'};
    final tr = transitions[s.transition];
    zip.addText(
        'ppt/slides/slide${i + 1}.xml',
        '$xmlHead<p:sld $_ns${s.hidden ? ' show="0"' : ''}><p:cSld><p:bg><p:bgPr>$bg<a:effectLst/></p:bgPr></p:bg><p:spTree>$_emptyTree$shapes</p:spTree></p:cSld>'
            '<p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr>${tr == null ? '' : '<p:transition>$tr</p:transition>'}</p:sld>');
    if (s.notes.isNotEmpty) {
      rels.add(('rId${rels.length + 1}', 'notesSlide', '../notesSlides/notesSlide${i + 1}.xml', false));
      zip.addText(
          'ppt/notesSlides/notesSlide${i + 1}.xml',
          '$xmlHead<p:notes $_ns><p:cSld><p:spTree>$_emptyTree<p:sp><p:nvSpPr><p:cNvPr id="2" name="Notes"/><p:cNvSpPr><a:spLocks noGrp="1"/></p:cNvSpPr><p:nvPr><p:ph type="body" idx="1"/></p:nvPr></p:nvSpPr><p:spPr/>'
              '<p:txBody><a:bodyPr/><a:lstStyle/>${s.notes.split('\n').map((l) => '<a:p><a:r><a:rPr lang="en-US"/><a:t>${esc(l)}</a:t></a:r></a:p>').join()}</p:txBody></p:sp></p:spTree></p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:notes>');
      zip.addText(
          'ppt/notesSlides/_rels/notesSlide${i + 1}.xml.rels',
          relsXml([
            ('rId1', 'notesMaster', '../notesMasters/notesMaster1.xml', false),
            ('rId2', 'slide', '../slides/slide${i + 1}.xml', false),
          ]));
    }
    zip.addText('ppt/slides/_rels/slide${i + 1}.xml.rels', relsXml(rels));
  }

  final notes = [for (var i = 0; i < n; i++) if (deck.slides[i].notes.isNotEmpty) i + 1];
  final hasNotes = notes.isNotEmpty;
  final themeXml = _theme(theme);
  zip.addText('ppt/theme/theme1.xml', themeXml);
  const clrMap =
      '<p:clrMap bg1="lt1" tx1="dk1" bg2="lt2" tx2="dk2" accent1="accent1" accent2="accent2" accent3="accent3" accent4="accent4" accent5="accent5" accent6="accent6" hlink="hlink" folHlink="folHlink"/>';
  if (hasNotes) {
    zip.addText('ppt/theme/theme2.xml', themeXml);
    zip.addText('ppt/notesMasters/notesMaster1.xml',
        '$xmlHead<p:notesMaster $_ns><p:cSld><p:bg><p:bgPr>${solid(0xFFFFFFFF)}<a:effectLst/></p:bgPr></p:bg><p:spTree>$_emptyTree</p:spTree></p:cSld>$clrMap</p:notesMaster>');
    zip.addText('ppt/notesMasters/_rels/notesMaster1.xml.rels', relsXml([('rId1', 'theme', '../theme/theme2.xml', false)]));
  }
  zip.addText('ppt/slideMasters/slideMaster1.xml',
      '$xmlHead<p:sldMaster $_ns><p:cSld><p:bg><p:bgPr>${solid(theme.background)}<a:effectLst/></p:bgPr></p:bg><p:spTree>$_emptyTree</p:spTree></p:cSld>$clrMap'
      '<p:sldLayoutIdLst><p:sldLayoutId id="2147483649" r:id="rId1"/></p:sldLayoutIdLst><p:txStyles><p:titleStyle/><p:bodyStyle/><p:otherStyle/></p:txStyles></p:sldMaster>');
  zip.addText('ppt/slideMasters/_rels/slideMaster1.xml.rels',
      relsXml([('rId1', 'slideLayout', '../slideLayouts/slideLayout1.xml', false), ('rId2', 'theme', '../theme/theme1.xml', false)]));
  zip.addText('ppt/slideLayouts/slideLayout1.xml',
      '$xmlHead<p:sldLayout $_ns type="blank" preserve="1"><p:cSld name="Blank"><p:spTree>$_emptyTree</p:spTree></p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sldLayout>');
  zip.addText('ppt/slideLayouts/_rels/slideLayout1.xml.rels', relsXml([('rId1', 'slideMaster', '../slideMasters/slideMaster1.xml', false)]));
  zip.addText(
      'ppt/presentation.xml',
      '$xmlHead<p:presentation $_ns><p:sldMasterIdLst><p:sldMasterId id="2147483648" r:id="rId1"/></p:sldMasterIdLst>'
          '${hasNotes ? '<p:notesMasterIdLst><p:notesMasterId r:id="rId${n + 3}"/></p:notesMasterIdLst>' : ''}'
          '<p:sldIdLst>${[for (var i = 0; i < n; i++) '<p:sldId id="${256 + i}" r:id="rId${i + 2}"/>'].join()}</p:sldIdLst>'
          '<p:sldSz cx="12192000" cy="6858000"/><p:notesSz cx="6858000" cy="9144000"/></p:presentation>');
  zip.addText(
      'ppt/_rels/presentation.xml.rels',
      relsXml([
        ('rId1', 'slideMaster', 'slideMasters/slideMaster1.xml', false),
        for (var i = 0; i < n; i++) ('rId${i + 2}', 'slide', 'slides/slide${i + 1}.xml', false),
        ('rId${n + 2}', 'theme', 'theme/theme1.xml', false),
        if (hasNotes) ('rId${n + 3}', 'notesMaster', 'notesMasters/notesMaster1.xml', false),
      ]));
  zip.addText('_rels/.rels', relsXml([('rId1', 'officeDocument', 'ppt/presentation.xml', false)]));
  zip.addText(
      '[Content_Types].xml',
      contentTypes({
        '/ppt/presentation.xml': 'presentationml.presentation.main',
        '/ppt/slideMasters/slideMaster1.xml': 'presentationml.slideMaster',
        '/ppt/slideLayouts/slideLayout1.xml': 'presentationml.slideLayout',
        '/ppt/theme/theme1.xml': 'theme',
        if (hasNotes) '/ppt/theme/theme2.xml': 'theme',
        if (hasNotes) '/ppt/notesMasters/notesMaster1.xml': 'presentationml.notesMaster',
        for (var i = 1; i <= n; i++) '/ppt/slides/slide$i.xml': 'presentationml.slide',
        for (final i in notes) '/ppt/notesSlides/notesSlide$i.xml': 'presentationml.notesSlide',
      }));
  return zip.build();
}

String _theme(DeckTheme t) {
  String c(String n, int v) => '<a:$n><a:srgbClr val="${hex6(v)}"/></a:$n>';
  const ph = '<a:solidFill><a:schemeClr val="phClr"/></a:solidFill>';
  const line = '<a:ln w="9525">$ph</a:ln>';
  const effect = '<a:effectStyle><a:effectLst/></a:effectStyle>';
  const font = '<a:latin typeface="Calibri"/><a:ea typeface=""/><a:cs typeface=""/>';
  return '$xmlHead<a:theme xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" name="${t.label}"><a:themeElements>'
      '<a:clrScheme name="${t.label}">${c('dk1', 0xFF0B1B4A)}${c('lt1', 0xFFFFFFFF)}${c('dk2', 0xFF44506B)}${c('lt2', 0xFFF5F8FF)}'
      '${c('accent1', t.accent)}${c('accent2', t.accent2)}${c('accent3', 0xFFFF8A2B)}${c('accent4', 0xFF7A5AF8)}${c('accent5', 0xFFE5484D)}${c('accent6', 0xFF16A3C7)}'
      '${c('hlink', 0xFF2F6BFF)}${c('folHlink', 0xFF7A5AF8)}</a:clrScheme>'
      '<a:fontScheme name="Office"><a:majorFont>$font</a:majorFont><a:minorFont>$font</a:minorFont></a:fontScheme>'
      '<a:fmtScheme name="Office"><a:fillStyleLst>$ph$ph$ph</a:fillStyleLst><a:lnStyleLst>$line$line$line</a:lnStyleLst>'
      '<a:effectStyleLst>$effect$effect$effect</a:effectStyleLst><a:bgFillStyleLst>$ph$ph$ph</a:bgFillStyleLst></a:fmtScheme>'
      '</a:themeElements></a:theme>';
}

ImportResult<DeckContent> importPptx(Uint8List bytes) {
  final zip = ZipReader(bytes);
  const main = 'ppt/presentation.xml';
  final pres = zip.xml(main);
  if (pres == null) throw const FormatException('This is not a PowerPoint presentation.');
  final rels = zip.rels(main);
  final assets = <String, Uint8List>{};
  final cx = double.tryParse(pres.child('sldSz')?.attr('cx') ?? '') ?? 12192000;
  final cy = double.tryParse(pres.child('sldSz')?.attr('cy') ?? '') ?? 6858000;
  final sx = DeckContent.width / cx;
  final sy = DeckContent.height / cy;
  final fontScale = 12700 * sy;

  final palette = <String, int>{};
  final themePath = rels.values.where((p) => p.contains('/theme/')).firstOrNull ?? 'ppt/theme/theme1.xml';
  final scheme = zip.xml(themePath)?.path(['themeElements', 'clrScheme']);
  for (final c in scheme?.children ?? const <XmlNode>[]) {
    final v = parseHex(c.child('srgbClr')?.attr('val') ?? c.child('sysClr')?.attr('lastClr'));
    if (v != null) palette[c.name] = v;
  }
  const alias = {'tx1': 'dk1', 'bg1': 'lt1', 'tx2': 'dk2', 'bg2': 'lt2'};
  int? color(XmlNode? fill) {
    final rgb = parseHex(fill?.child('srgbClr')?.attr('val'));
    if (rgb != null) return rgb;
    final s = fill?.child('schemeClr')?.attr('val');
    return s == null ? null : palette[alias[s] ?? s];
  }

  double opacity(XmlNode? fill) {
    final a = fill?.descendants('alpha').firstOrNull?.attr('val');
    return a == null ? 1 : ((double.tryParse(a) ?? 100000) / 100000).clamp(0, 1).toDouble();
  }

  /// Box of the matching placeholder on the layout or master.
  XmlNode? inherited(XmlNode? ph, List<XmlNode?> parents) {
    if (ph == null) return null;
    final type = ph.attr('type') ?? 'body';
    final idx = ph.attr('idx');
    bool same(String a, String b) => a == b || {a, b}.containsAll({'ctrTitle', 'title'});
    for (final p in parents) {
      for (final sp in p?.path(['cSld', 'spTree'])?.all('sp') ?? const <XmlNode>[]) {
        final q = sp.path(['nvSpPr', 'nvPr', 'ph']);
        if (q == null) continue;
        if ((idx != null && q.attr('idx') == idx) || same(q.attr('type') ?? 'body', type)) {
          final x = sp.path(['spPr', 'xfrm']);
          if (x != null) return x;
        }
      }
    }
    return null;
  }

  final slides = <Slide>[];
  for (final ref in pres.child('sldIdLst')?.all('sldId') ?? const <XmlNode>[]) {
    final path = rels[ref.attr('r:id')];
    final x = path == null ? null : zip.xml(path);
    if (x == null) continue;
    final srels = zip.rels(path!);
    final layoutPath = srels.values.where((p) => p.contains('slideLayouts/')).firstOrNull;
    final masterPath =
        layoutPath == null ? null : zip.rels(layoutPath).values.where((p) => p.contains('slideMasters/')).firstOrNull;
    final parents = [layoutPath == null ? null : zip.xml(layoutPath), masterPath == null ? null : zip.xml(masterPath)];

    XmlNode? background;
    for (final p in [x, ...parents]) {
      background ??= p?.path(['cSld', 'bg']);
    }
    final bgPr = background?.child('bgPr');
    final stops = bgPr?.path(['gradFill', 'gsLst'])?.all('gs').toList() ?? const <XmlNode>[];
    final bg = color(bgPr?.child('solidFill')) ??
        (stops.isEmpty ? null : color(stops.first)) ??
        color(background?.child('bgRef')) ??
        0xFFFFFFFF;
    final dark = ((bg >> 16 & 0xFF) * 0.3 + (bg >> 8 & 0xFF) * 0.59 + (bg & 0xFF) * 0.11) < 120;
    final slide = Slide(background: bg, background2: stops.isEmpty ? bg : color(stops.last), hidden: x.attr('show') == '0');

    // Offsets and scale accumulated through nested groups.
    void walk(XmlNode tree, double ox, double oy, double kx, double ky) {
      for (final sp in tree.children) {
        if (sp.name == 'grpSp') {
          final g = sp.path(['grpSpPr', 'xfrm']);
          double v(String c, String a) => double.tryParse(g?.child(c)?.attr(a) ?? '') ?? 0;
          final w = v('chExt', 'cx');
          final h = v('chExt', 'cy');
          final gx = w == 0 ? 1.0 : v('ext', 'cx') / w;
          final gy = h == 0 ? 1.0 : v('ext', 'cy') / h;
          walk(sp, ox + (v('off', 'x') - v('chOff', 'x') * gx) * kx, oy + (v('off', 'y') - v('chOff', 'y') * gy) * ky, kx * gx, ky * gy);
          continue;
        }
        if (!const {'sp', 'pic', 'cxnSp', 'graphicFrame'}.contains(sp.name)) continue;
        final spPr = sp.child('spPr');
        final ph = sp.path(['nvSpPr', 'nvPr', 'ph']);
        if (ph != null && const {'dt', 'ftr', 'sldNum'}.contains(ph.attr('type'))) continue;
        final xf = spPr?.child('xfrm') ?? sp.child('xfrm') ?? inherited(ph, parents);
        double v(String c, String a) => double.tryParse(xf?.child(c)?.attr(a) ?? '') ?? 0;
        final ex = (ox + v('off', 'x') * kx) * sx;
        final ey = (oy + v('off', 'y') * ky) * sy;
        final ew = v('ext', 'cx') * kx * sx;
        final eh = v('ext', 'cy') * ky * sy;
        final rot = (double.tryParse(xf?.attr('rot') ?? '') ?? 0) / 60000;

        if (sp.name == 'pic') {
          final p = srels[sp.path(['blipFill', 'blip'])?.attr('embed')];
          final data = p == null ? null : zip.read(p);
          if (data == null || p!.endsWith('.emf') || p.endsWith('.wmf') || p.endsWith('.svg')) continue;
          final name = '${newId()}.${imageExtension(data)}';
          assets[name] = data;
          slide.elements.add(SlideElement(type: ElementType.image, x: ex, y: ey, w: ew, h: eh, rotation: rot, asset: name));
          continue;
        }
        if (sp.name == 'graphicFrame') {
          final tbl = sp.descendants('tbl').firstOrNull;
          if (tbl == null) continue;
          final rows = [
            for (final tr in tbl.all('tr'))
              [for (final tc in tr.all('tc')) tc.descendants('t').map((t) => t.text).join()]
          ];
          if (rows.isEmpty || rows.first.isEmpty) continue;
          final sz = double.tryParse(tbl.descendants('rPr').firstOrNull?.attr('sz') ?? '');
          slide.elements.add(SlideElement(
              type: ElementType.table, x: ex, y: ey, w: ew, h: eh, rows: rows,
              size: ((sz ?? 1600) / 100 * fontScale).clamp(8, 40).toDouble(), fill: palette['accent1'], color: dark ? 0xFFFFFFFF : 0xFF0B1B4A));
          continue;
        }
        final body = sp.child('txBody');
        final paras = body?.all('p').toList() ?? const <XmlNode>[];
        final text = paras
            .map((p) => p.children
                .map((c) => c.name == 'r' || c.name == 'fld' ? c.child('t')?.text ?? '' : c.name == 'br' ? ' ' : '')
                .join())
            .join('\n')
            .trimRight();
        final fillNode = spPr?.child('solidFill');
        final style = sp.child('style');
        final noFill = spPr?.child('noFill') != null;
        final ln = spPr?.child('ln');
        final styleFill = style?.child('fillRef');
        final fill = color(fillNode) ?? (noFill || styleFill?.attr('idx') == '0' ? null : color(styleFill));
        final stroke = color(ln?.child('solidFill'));
        final prst = sp.name == 'cxnSp' ? 'line' : spPr?.child('prstGeom')?.attr('prst') ?? 'rect';
        final kind = ShapeKind.values.where((k) => k.ooxml == prst).firstOrNull ?? ShapeKind.rectangle;
        final isText = fill == null && stroke == null && kind != ShapeKind.line;
        if (isText && text.isEmpty) continue;
        final rPr = body?.descendants('rPr').firstOrNull ?? body?.descendants('endParaRPr').firstOrNull;
        final type = ph?.attr('type') ?? '';
        final title = type == 'title' || type == 'ctrTitle';
        final sz = double.tryParse(rPr?.attr('sz') ?? '') ?? (title ? 4000 : type == 'subTitle' ? 2400 : ph != null ? 2400 : 1800);
        final pPr = paras.isEmpty ? null : paras.first.child('pPr');
        final algn = pPr?.attr('algn');
        final bullets = pPr?.child('buChar') != null ||
            (ph != null && !title && type != 'subTitle' && pPr?.child('buNone') == null && paras.length > 1);
        slide.elements.add(SlideElement(
          type: isText ? ElementType.text : ElementType.shape,
          x: ex,
          y: kind == ShapeKind.line ? ey - 6 : ey,
          w: ew,
          h: kind == ShapeKind.line ? (eh < 12 ? 12 : eh) : eh,
          rotation: rot,
          text: text,
          size: (sz / 100 * fontScale).clamp(6, 160).toDouble(),
          bold: rPr?.attr('b') == '1',
          italic: rPr?.attr('i') == '1',
          underline: (rPr?.attr('u') ?? 'none') != 'none',
          color: color(rPr?.child('solidFill')) ?? color(style?.child('fontRef')) ?? (dark ? 0xFFFFFFFF : 0xFF0B1B4A),
          align: algn == 'ctr' || (algn == null && type == 'ctrTitle') ? 'center' : algn == 'r' ? 'right' : 'left',
          vAlign: const {'ctr': 'middle', 'b': 'bottom'}[body?.child('bodyPr')?.attr('anchor')] ?? (title ? 'middle' : 'top'),
          bullets: bullets,
          shape: kind,
          fill: fill,
          stroke: stroke,
          strokeWidth: (double.tryParse(ln?.attr('w') ?? '') ?? (stroke == null ? 0 : 12700)) / 12700,
          opacity: opacity(fillNode),
        ));
      }
    }

    final tree = x.path(['cSld', 'spTree']);
    if (tree != null) walk(tree, 0, 0, 1, 1);
    final notesPath = srels.values.where((p) => p.contains('notesSlides/')).firstOrNull;
    final notes = notesPath == null ? null : zip.xml(notesPath);
    for (final sp in notes?.descendants('sp') ?? const <XmlNode>[]) {
      if (sp.path(['nvSpPr', 'nvPr', 'ph'])?.attr('type') == 'body') {
        slide.notes =
            sp.child('txBody')?.all('p').map((p) => p.descendants('t').map((t) => t.text).join()).join('\n').trim() ?? '';
      }
    }
    slides.add(slide);
  }
  return ImportResult(DeckContent(slides: slides), assets);
}
