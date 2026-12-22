/// Word (.docx) import and export.
library;

import 'dart:typed_data';

import 'models.dart';
import 'ooxml.dart';
import 'rich_text.dart';

const _w = 'http://schemas.openxmlformats.org/wordprocessingml/2006/main';
const _styleIds = {
  BlockType.title: 'Title',
  BlockType.h1: 'Heading1',
  BlockType.h2: 'Heading2',
  BlockType.h3: 'Heading3',
  BlockType.quote: 'Quote',
  BlockType.code: 'Code',
};

class DocxExporter {
  DocxExporter(this.doc, this.asset);
  final DocContent doc;
  final AssetReader asset;
  final _rels = <(String, String, String, bool)>[
    ('rId1', 'styles', 'styles.xml', false),
    ('rId2', 'numbering', 'numbering.xml', false),
  ];
  final _zip = ZipWriter();
  int _pictures = 0;
  int _lists = 0;

  String _rel(String type, String target, {bool external = false}) {
    final id = 'rId${_rels.length + 1}';
    _rels.add((id, type, target, external));
    return id;
  }

  /// Child order follows the schema: Word rejects files that ignore it.
  String _runProps(TextAttrs a) => [
        if (a.font != null && a.font != 'Default')
          '<w:rFonts w:ascii="${esc(a.font!)}" w:hAnsi="${esc(a.font!)}" w:cs="${esc(a.font!)}"/>',
        if (a.bold) '<w:b/>',
        if (a.italic) '<w:i/>',
        if (a.strike) '<w:strike/>',
        if (a.color != null) '<w:color w:val="${hex6(a.color!)}"/>' else if (a.link != null) '<w:color w:val="2F6BFF"/>',
        if (a.size != null) '<w:sz w:val="${(a.size! * 2).round()}"/><w:szCs w:val="${(a.size! * 2).round()}"/>',
        if (a.underline || a.link != null) '<w:u w:val="single"/>',
        if (a.highlight != null) '<w:shd w:val="clear" w:color="auto" w:fill="${hex6(a.highlight!)}"/>',
        if (a.script != 0) '<w:vertAlign w:val="${a.script > 0 ? 'superscript' : 'subscript'}"/>',
      ].join();

  String _runs(RichContent c) => c.runs.map((r) {
        final p = _runProps(r.attrs);
        final run = '<w:r>${p.isEmpty ? '' : '<w:rPr>$p</w:rPr>'}<w:t xml:space="preserve">${esc(r.text)}</w:t></w:r>';
        final link = r.attrs.link;
        return link == null
            ? run
            : '<w:hyperlink r:id="${_rel('hyperlink', link, external: true)}">$run</w:hyperlink>';
      }).join();

  String _jc(String align) => align == 'left' ? '' : '<w:jc w:val="${align == 'justify' ? 'both' : align}"/>';

  String _image(DocBlock b) {
    final bytes = b.asset == null ? null : asset(b.asset!);
    if (bytes == null) return '';
    final n = ++_pictures;
    final file = 'media/image$n.${imageExtension(bytes)}';
    _zip.addBytes('word/$file', bytes);
    final id = _rel('image', file);
    final w = (doc.pageWidth - doc.margin * 2) * b.width;
    final cx = (w * 12700).round();
    final cy = (w / b.aspect * 12700).round();
    return '<w:p>${b.align == 'left' ? '' : '<w:pPr>${_jc(b.align)}</w:pPr>'}<w:r><w:drawing>'
        '<wp:inline distT="0" distB="0" distL="0" distR="0"><wp:extent cx="$cx" cy="$cy"/>'
        '<wp:docPr id="$n" name="Picture $n"/><a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture">'
        '<pic:pic><pic:nvPicPr><pic:cNvPr id="$n" name="Picture $n"/><pic:cNvPicPr/></pic:nvPicPr>'
        '<pic:blipFill><a:blip r:embed="$id"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill>'
        '<pic:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="$cx" cy="$cy"/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></pic:spPr>'
        '</pic:pic></a:graphicData></a:graphic></wp:inline></w:drawing></w:r></w:p>';
  }

  String _table(DocBlock b) {
    final rows = b.rows ?? const [];
    if (rows.isEmpty || rows.first.isEmpty) return '';
    final colW = ((doc.pageWidth - doc.margin * 2) * 20 / rows.first.length).round();
    const edges = ['top', 'left', 'bottom', 'right', 'insideH', 'insideV'];
    return '<w:tbl><w:tblPr><w:tblW w:w="0" w:type="auto"/><w:tblBorders>'
        '${edges.map((e) => '<w:$e w:val="single" w:sz="4" w:space="0" w:color="C9D3E6"/>').join()}'
        '</w:tblBorders></w:tblPr><w:tblGrid>${'<w:gridCol w:w="$colW"/>' * rows.first.length}</w:tblGrid>'
        '${rows.map((r) => '<w:tr>${r.map((c) => '<w:tc><w:tcPr><w:tcW w:w="$colW" w:type="dxa"/></w:tcPr><w:p>${_runs(c)}</w:p></w:tc>').join()}</w:tr>').join()}'
        '</w:tbl><w:p/>';
  }

  Uint8List build() {
    final body = StringBuffer();
    final listInstances = <int>[]; // Abstract numbering used by each w:num.
    DocBlock? prev;
    for (final b in doc.blocks) {
      switch (b.type) {
        case BlockType.image:
          body.write(_image(b));
        case BlockType.table:
          body.write(_table(b));
        case BlockType.pageBreak:
          body.write('<w:p><w:r><w:br w:type="page"/></w:r></w:p>');
        case BlockType.divider:
          body.write('<w:p><w:pPr><w:pBdr><w:bottom w:val="single" w:sz="6" w:space="1" w:color="C9D3E6"/></w:pBdr></w:pPr></w:p>');
        default:
          final p = StringBuffer();
          final style = _styleIds[b.type];
          if (style != null) p.write('<w:pStyle w:val="$style"/>');
          if (b.type == BlockType.bullet || b.type == BlockType.number) {
            final fresh = prev == null || !prev.type.isList || (b.type == BlockType.number && prev.type != b.type && prev.indent == b.indent);
            if (fresh || _lists == 0) {
              _lists++;
              listInstances.add(b.type == BlockType.bullet ? 0 : 1);
            } else if (listInstances.last != (b.type == BlockType.bullet ? 0 : 1)) {
              _lists++;
              listInstances.add(b.type == BlockType.bullet ? 0 : 1);
            }
            p.write('<w:numPr><w:ilvl w:val="${b.indent.clamp(0, 8)}"/><w:numId w:val="$_lists"/></w:numPr>');
          } else if (b.indent > 0 || b.type == BlockType.check) {
            p.write('<w:ind w:left="${b.indent * 480}"/>');
          }
          p.write(_jc(b.align));
          final box = b.type == BlockType.check
              ? '<w:r><w:t xml:space="preserve">${b.checked ? '\u2612' : '\u2610'} </w:t></w:r>'
              : '';
          body.write('<w:p>${p.isEmpty ? '' : '<w:pPr>$p</w:pPr>'}$box${_runs(b.text)}</w:p>');
      }
      prev = b;
    }

    final hasHeader = doc.header.isNotEmpty;
    final hasFooter = doc.footer.isNotEmpty || doc.pageNumbers;
    final overrides = {
      '/word/document.xml': 'wordprocessingml.document.main',
      '/word/styles.xml': 'wordprocessingml.styles',
      '/word/numbering.xml': 'wordprocessingml.numbering',
    };
    var refs = '';
    if (hasHeader) {
      refs += '<w:headerReference w:type="default" r:id="${_rel('header', 'header1.xml')}"/>';
      overrides['/word/header1.xml'] = 'wordprocessingml.header';
      _zip.addText('word/header1.xml',
          '$xmlHead<w:hdr xmlns:w="$_w"><w:p><w:r><w:t>${esc(doc.header)}</w:t></w:r></w:p></w:hdr>');
    }
    if (hasFooter) {
      refs += '<w:footerReference w:type="default" r:id="${_rel('footer', 'footer1.xml')}"/>';
      overrides['/word/footer1.xml'] = 'wordprocessingml.footer';
      final text = doc.footer.isEmpty
          ? ''
          : '<w:r><w:t xml:space="preserve">${esc(doc.footer)}${doc.pageNumbers ? '  |  ' : ''}</w:t></w:r>';
      final number = doc.pageNumbers ? '<w:fldSimple w:instr=" PAGE "><w:r><w:t>1</w:t></w:r></w:fldSimple>' : '';
      _zip.addText('word/footer1.xml',
          '$xmlHead<w:ftr xmlns:w="$_w"><w:p><w:pPr><w:jc w:val="center"/></w:pPr>$text$number</w:p></w:ftr>');
    }
    int tw(double pt) => (pt * 20).round();
    final m = tw(doc.margin);
    _zip.addText(
        'word/document.xml',
        '$xmlHead<w:document xmlns:w="$_w" xmlns:r="$relNs" '
            'xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing" '
            'xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" '
            'xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture"><w:body>$body'
            '<w:sectPr>$refs<w:pgSz w:w="${tw(doc.pageWidth)}" w:h="${tw(doc.pageHeight)}"${doc.landscape ? ' w:orient="landscape"' : ''}/>'
            '<w:pgMar w:top="$m" w:right="$m" w:bottom="$m" w:left="$m" w:header="${m ~/ 2}" w:footer="${m ~/ 2}" w:gutter="0"/>'
            '</w:sectPr></w:body></w:document>');
    _zip.addText('word/styles.xml', _styles());
    _zip.addText('word/numbering.xml', _numbering(listInstances));
    _zip.addText('word/_rels/document.xml.rels', relsXml(_rels));
    _zip.addText('_rels/.rels', relsXml([('rId1', 'officeDocument', 'word/document.xml', false)]));
    _zip.addText('[Content_Types].xml', contentTypes(overrides));
    return _zip.build();
  }

  String _styles() {
    final font = doc.font == 'Default' ? 'Calibri' : esc(doc.font);
    String style(String id, String name, String ppr, String rpr) =>
        '<w:style w:type="paragraph" w:styleId="$id"><w:name w:val="$name"/><w:basedOn w:val="Normal"/><w:qFormat/>'
        '<w:pPr>$ppr</w:pPr><w:rPr>$rpr</w:rPr></w:style>';
    String heading(String id, String name, int level, int size) => style(
        id, name, '<w:keepNext/><w:spacing w:before="240" w:after="80"/><w:outlineLvl w:val="$level"/>',
        '<w:b/><w:color w:val="0B1B4A"/><w:sz w:val="$size"/>');
    return '$xmlHead<w:styles xmlns:w="$_w"><w:docDefaults><w:rPrDefault><w:rPr>'
        '<w:rFonts w:ascii="$font" w:hAnsi="$font" w:cs="$font"/><w:sz w:val="22"/></w:rPr></w:rPrDefault>'
        '<w:pPrDefault><w:pPr><w:spacing w:after="120" w:line="${(doc.lineSpacing * 240 / 1.2).round()}" w:lineRule="auto"/></w:pPr></w:pPrDefault></w:docDefaults>'
        '<w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/><w:qFormat/></w:style>'
        '${style('Title', 'Title', '<w:spacing w:after="160"/>', '<w:b/><w:color w:val="0B1B4A"/><w:sz w:val="56"/>')}'
        '${heading('Heading1', 'heading 1', 0, 40)}${heading('Heading2', 'heading 2', 1, 32)}${heading('Heading3', 'heading 3', 2, 26)}'
        '${style('Quote', 'Quote', '<w:pBdr><w:left w:val="single" w:sz="18" w:space="10" w:color="2F6BFF"/></w:pBdr><w:ind w:left="240"/>', '<w:i/><w:color w:val="44506B"/>')}'
        '${style('Code', 'Code', '<w:shd w:val="clear" w:color="auto" w:fill="F1F4FA"/>', '<w:rFonts w:ascii="Courier New" w:hAnsi="Courier New"/><w:sz w:val="20"/>')}'
        '</w:styles>';
  }

  String _numbering(List<int> instances) {
    const bullets = ['\u2022', '\u25E6', '\u25AA'];
    const formats = ['decimal', 'lowerLetter', 'lowerRoman'];
    String level(int i, bool bullet) =>
        '<w:lvl w:ilvl="$i"><w:start w:val="1"/><w:numFmt w:val="${bullet ? 'bullet' : formats[i % 3]}"/>'
        '<w:lvlText w:val="${bullet ? bullets[i % 3] : '%${i + 1}.'}"/><w:lvlJc w:val="left"/>'
        '<w:pPr><w:ind w:left="${(i + 1) * 480}" w:hanging="360"/></w:pPr></w:lvl>';
    String abstract(int id) => '<w:abstractNum w:abstractNumId="$id"><w:multiLevelType w:val="hybridMultilevel"/>'
        '${[for (var i = 0; i < 9; i++) level(i, id == 0)].join()}</w:abstractNum>';
    return '$xmlHead<w:numbering xmlns:w="$_w">${abstract(0)}${abstract(1)}'
        '${[
      for (var i = 0; i < instances.length; i++)
        '<w:num w:numId="${i + 1}"><w:abstractNumId w:val="${instances[i]}"/>'
            '${instances[i] == 1 ? '<w:lvlOverride w:ilvl="0"><w:startOverride w:val="1"/></w:lvlOverride>' : ''}</w:num>'
    ].join()}</w:numbering>';
  }
}

ImportResult<DocContent> importDocx(Uint8List bytes) {
  final zip = ZipReader(bytes);
  const main = 'word/document.xml';
  final root = zip.xml(main);
  final body = root?.child('body');
  if (body == null) throw const FormatException('This is not a Word document.');
  final rels = zip.rels(main);
  final assets = <String, Uint8List>{};

  // numId and level -> true when the list is a bulleted one.
  final numbering = zip.xml('word/numbering.xml');
  final abstracts = {
    for (final a in numbering?.all('abstractNum') ?? const <XmlNode>[])
      a.attr('abstractNumId'): {
        for (final l in a.all('lvl')) l.attr('ilvl'): l.child('numFmt')?.attr('val') == 'bullet'
      }
  };
  final nums = {
    for (final n in numbering?.all('num') ?? const <XmlNode>[])
      n.attr('numId'): abstracts[n.child('abstractNumId')?.attr('val')]
  };
  final styleNames = {
    for (final s in zip.xml('word/styles.xml')?.all('style') ?? const <XmlNode>[])
      s.attr('styleId'): (s.child('name')?.attr('val') ?? '').toLowerCase()
  };

  bool on(XmlNode? n) => n != null && !const {'0', 'false', 'none'}.contains(n.attr('val'));

  TextAttrs attrs(XmlNode? p, String? link) {
    if (p == null) return TextAttrs(link: link);
    final size = double.tryParse(p.child('sz')?.attr('val') ?? '');
    final v = p.child('vertAlign')?.attr('val');
    final hl = p.child('highlight')?.attr('val');
    const named = {'yellow': 0xFFFFF59D, 'green': 0xFFB9F6CA, 'cyan': 0xFFB2EBF2, 'magenta': 0xFFF8BBD0, 'red': 0xFFFFCDD2, 'blue': 0xFFBBDEFB};
    return TextAttrs(
      bold: on(p.child('b')),
      italic: on(p.child('i')),
      underline: link == null && on(p.child('u')),
      strike: on(p.child('strike')),
      script: v == 'superscript' ? 1 : v == 'subscript' ? -1 : 0,
      color: link == null ? parseHex(p.child('color')?.attr('val')) : null,
      highlight: hl != null ? named[hl] : parseHex(p.child('shd')?.attr('fill')),
      size: size == null ? null : size / 2,
      font: p.child('rFonts')?.attr('ascii'),
      link: link,
    );
  }

  final blocks = <DocBlock>[];

  RichContent inline(XmlNode p, {void Function(DocBlock)? special}) {
    final runs = <TextRun>[];
    void walk(XmlNode n, String? link) {
      for (final c in n.children) {
        if (c.name == 'hyperlink') {
          walk(c, rels[c.attr('r:id')] ?? link);
        } else if (c.name == 'r') {
          final a = attrs(c.child('rPr'), link);
          for (final t in c.children) {
            switch (t.name) {
              case 't':
                runs.add(TextRun(t.text, a));
              case 'tab':
                runs.add(TextRun('\t', a));
              case 'br':
                if (t.attr('type') == 'page') {
                  special?.call(DocBlock(type: BlockType.pageBreak));
                } else {
                  runs.add(TextRun(' ', a));
                }
              case 'drawing':
                final blips = t.descendants('blip');
                final ext = t.descendants('extent');
                if (blips.isEmpty) break;
                final path = rels[blips.first.attr('embed')];
                final data = path == null ? null : zip.read(path);
                if (data == null || path!.endsWith('.emf') || path.endsWith('.wmf')) break;
                final name = '${newId()}.${imageExtension(data)}';
                assets[name] = data;
                final cx = double.tryParse(ext.isEmpty ? '' : ext.first.attr('cx') ?? '') ?? 1;
                final cy = double.tryParse(ext.isEmpty ? '' : ext.first.attr('cy') ?? '') ?? 1;
                special?.call(DocBlock(
                    type: BlockType.image,
                    asset: name,
                    width: (cx / 12700 / 451).clamp(0.1, 1).toDouble(),
                    aspect: cy <= 0 ? 1.5 : cx / cy));
            }
          }
        } else if (const {'ins', 'smartTag', 'sdt', 'sdtContent', 'fldSimple'}.contains(c.name)) {
          walk(c, link);
        }
      }
    }

    walk(p, null);
    return RichContent(runs);
  }

  void paragraph(XmlNode p) {
    final pr = p.child('pPr');
    final styleId = pr?.child('pStyle')?.attr('val');
    final style = styleNames[styleId] ?? styleId?.toLowerCase() ?? '';
    final specials = <DocBlock>[];
    var text = inline(p, special: specials.add);
    var type = BlockType.paragraph;
    if (style == 'title') type = BlockType.title;
    if (style == 'heading 1') type = BlockType.h1;
    if (style == 'heading 2') type = BlockType.h2;
    if (style.startsWith('heading ') && type == BlockType.paragraph) type = BlockType.h3;
    if (style.contains('quote')) type = BlockType.quote;
    if (style == 'code' || style.contains('html preformatted')) type = BlockType.code;
    var indent = 0;
    var checked = false;
    final num = pr?.child('numPr');
    final numId = num?.child('numId')?.attr('val');
    if (num != null && numId != null && numId != '0' && !type.isHeading) {
      final lvl = num.child('ilvl')?.attr('val') ?? '0';
      indent = (int.tryParse(lvl) ?? 0).clamp(0, 8).toInt();
      type = (nums[numId]?[lvl] ?? true) ? BlockType.bullet : BlockType.number;
    } else {
      final left = int.tryParse(pr?.child('ind')?.attr('left') ?? '') ?? 0;
      if (type == BlockType.paragraph) indent = (left ~/ 480).clamp(0, 8).toInt();
      if (text.text.startsWith('\u2610 ') || text.text.startsWith('\u2612 ')) {
        type = BlockType.check;
        checked = text.text.startsWith('\u2612');
        text = text.slice(2);
      }
    }
    if (text.isEmpty && specials.isEmpty && pr?.child('pBdr')?.child('bottom') != null) {
      blocks.add(DocBlock(type: BlockType.divider));
      return;
    }
    final jc = pr?.child('jc')?.attr('val');
    final align = jc == 'both' ? 'justify' : (jc == 'center' ? 'center' : (jc == 'right' || jc == 'end' ? 'right' : 'left'));
    for (final s in specials) {
      s.align = align;
    }
    blocks.addAll(specials);
    if (specials.isEmpty || !text.isEmpty) {
      blocks.add(DocBlock(type: type, text: text, indent: indent, checked: checked, align: align));
    }
  }

  void walkBody(XmlNode parent) {
    for (final n in parent.children) {
      if (n.name == 'p') {
        paragraph(n);
      } else if (n.name == 'sdt') {
        final c = n.child('sdtContent');
        if (c != null) walkBody(c);
      } else if (n.name == 'tbl') {
        final rows = [
          for (final tr in n.all('tr'))
            [
              for (final tc in tr.all('tc'))
                tc.all('p').map(inline).fold(RichContent.empty,
                    (RichContent a, b) => a.isEmpty ? b : b.isEmpty ? a : a + RichContent.plain(' ') + b)
            ]
        ];
        final width = rows.fold(0, (int m, r) => r.length > m ? r.length : m);
        if (width == 0) continue;
        for (final r in rows) {
          while (r.length < width) {
            r.add(RichContent.empty);
          }
        }
        blocks.add(DocBlock(type: BlockType.table, rows: rows));
      }
    }
  }

  walkBody(body);
  final sect = body.child('sectPr');
  final size = sect?.child('pgSz');
  final w = (double.tryParse(size?.attr('w') ?? '') ?? 11900) / 20;
  final h = (double.tryParse(size?.attr('h') ?? '') ?? 16840) / 20;
  final short = w < h ? w : h;
  final long = w < h ? h : w;
  var paper = 'A4';
  var best = double.infinity;
  DocContent.papers.forEach((k, v) {
    final d = (v.$1 - short).abs() + (v.$2 - long).abs();
    if (d < best) {
      best = d;
      paper = k;
    }
  });
  String part(String kind) {
    final id = sect?.all('${kind}Reference').where((r) => r.attr('type') == 'default').firstOrNull?.attr('r:id');
    final path = rels[id];
    final x = path == null ? null : zip.xml(path);
    return x == null ? '' : x.descendants('p').map((p) => inline(p).text).join(' ').trim();
  }

  final margin = (double.tryParse(sect?.child('pgMar')?.attr('left') ?? '') ?? 1440) / 20;
  return ImportResult(
      DocContent(
          blocks: blocks,
          paper: paper,
          landscape: w > h,
          margin: margin.clamp(18, 144).toDouble(),
          header: part('header'),
          footer: part('footer').replaceAll(RegExp(r'\s*\|?\s*\d+$'), '')),
      assets);
}
