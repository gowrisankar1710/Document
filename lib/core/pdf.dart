/// Minimal PDF writer that places one picture per page.
///
/// Pages are rendered by Flutter first, so every script and emoji that shows
/// on screen also shows in the PDF without embedding fonts.
library;

import 'dart:convert';
import 'dart:io' show zlib;
import 'dart:typed_data';

class PdfPage {
  PdfPage(this.width, this.height, this.pixelWidth, this.pixelHeight, Uint8List rgba) : data = _pack(rgba);

  /// Page size in points.
  final double width;
  final double height;
  final int pixelWidth;
  final int pixelHeight;
  final List<int> data;

  /// Drops alpha and compresses at once, so big pages are not kept in memory.
  static List<int> _pack(Uint8List rgba) {
    final n = rgba.length ~/ 4;
    final rgb = Uint8List(n * 3);
    for (var i = 0, a = 0, b = 0; i < n; i++, a += 4, b += 3) {
      rgb[b] = rgba[a];
      rgb[b + 1] = rgba[a + 1];
      rgb[b + 2] = rgba[a + 2];
    }
    return zlib.encode(rgb);
  }
}

Uint8List buildPdf(List<PdfPage> pages) {
  final out = BytesBuilder();
  final offsets = <int>[];
  void text(String s) => out.add(latin1.encode(s));
  void object(int id, String dict, [List<int>? stream]) {
    offsets.add(out.length);
    text('$id 0 obj\n$dict\n');
    if (stream != null) {
      text('stream\n');
      out.add(stream);
      text('\nendstream\n');
    }
    text('endobj\n');
  }

  text('%PDF-1.4\n');
  out.add([0x25, 0xE2, 0xE3, 0xCF, 0xD3, 0x0A]);
  object(1, '<< /Type /Catalog /Pages 2 0 R >>');
  object(2,
      '<< /Type /Pages /Count ${pages.length} /Kids [${[for (var i = 0; i < pages.length; i++) '${3 + i * 3} 0 R'].join(' ')}] >>');
  for (var i = 0; i < pages.length; i++) {
    final p = pages[i];
    final id = 3 + i * 3;
    object(id,
        '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 ${p.width} ${p.height}] /Contents ${id + 1} 0 R /Resources << /XObject << /Im0 ${id + 2} 0 R >> >> >>');
    final draw = latin1.encode('q ${p.width} 0 0 ${p.height} 0 0 cm /Im0 Do Q');
    object(id + 1, '<< /Length ${draw.length} >>', draw);
    object(
        id + 2,
        '<< /Type /XObject /Subtype /Image /Width ${p.pixelWidth} /Height ${p.pixelHeight} /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /FlateDecode /Length ${p.data.length} >>',
        p.data);
  }
  final xref = out.length;
  text('xref\n0 ${offsets.length + 1}\n0000000000 65535 f \n');
  for (final o in offsets) {
    text('${o.toString().padLeft(10, '0')} 00000 n \n');
  }
  text('trailer\n<< /Size ${offsets.length + 1} /Root 1 0 R >>\nstartxref\n$xref\n%%EOF\n');
  return out.toBytes();
}
