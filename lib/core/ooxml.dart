/// Zip container and XML helpers used by the Office importers and exporters.
library;

import 'dart:convert';
import 'dart:io' show ZLibDecoder, ZLibEncoder;
import 'dart:typed_data';

/// Resolves an asset name (image file) to its bytes.
typedef AssetReader = Uint8List? Function(String name);

class ImportResult<T> {
  ImportResult(this.content, [Map<String, Uint8List>? assets]) : assets = assets ?? {};
  final T content;

  /// Extracted pictures, keyed by the asset name used in [content].
  final Map<String, Uint8List> assets;
}

final List<int> _crcTable = List.generate(256, (n) {
  var c = n;
  for (var k = 0; k < 8; k++) {
    c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1;
  }
  return c;
});

int crc32(List<int> data) {
  var c = 0xFFFFFFFF;
  for (final b in data) {
    c = _crcTable[(c ^ b) & 0xFF] ^ (c >> 8);
  }
  return c ^ 0xFFFFFFFF;
}

class ZipWriter {
  final Map<String, List<int>> _files = {};
  void addText(String path, String text) => _files[path] = utf8.encode(text);
  void addBytes(String path, List<int> bytes) => _files[path] = bytes;

  Uint8List build() {
    final out = BytesBuilder();
    final central = BytesBuilder();
    List<int> u16(int v) => [v & 0xFF, (v >> 8) & 0xFF];
    List<int> u32(int v) => [v & 0xFF, (v >> 8) & 0xFF, (v >> 16) & 0xFF, (v >> 24) & 0xFF];
    _files.forEach((path, data) {
      final name = utf8.encode(path);
      final packed = ZLibEncoder(raw: true).convert(data);
      final offset = out.length;
      // Version, UTF-8 flag, deflate, 1 Jan 2000 timestamp, CRC, sizes.
      final info = <int>[
        ...u16(20), ...u16(0x0800), ...u16(8), ...u16(0), ...u16(0x2821),
        ...u32(crc32(data)), ...u32(packed.length), ...u32(data.length), ...u16(name.length), ...u16(0),
      ];
      out
        ..add(u32(0x04034B50))
        ..add(info)
        ..add(name)
        ..add(packed);
      central
        ..add(u32(0x02014B50))
        ..add(u16(20))
        ..add(info)
        ..add([...u16(0), ...u16(0), ...u16(0), ...u32(0), ...u32(offset)])
        ..add(name);
    });
    final dir = central.toBytes();
    final start = out.length;
    out
      ..add(dir)
      ..add([
        ...u32(0x06054B50), ...u16(0), ...u16(0), ...u16(_files.length), ...u16(_files.length),
        ...u32(dir.length), ...u32(start), ...u16(0),
      ]);
    return out.toBytes();
  }
}

class ZipReader {
  ZipReader(Uint8List bytes) : _bytes = bytes, _view = ByteData.sublistView(bytes) {
    var end = -1;
    for (var i = bytes.length - 22; i >= 0 && i > bytes.length - 66000; i--) {
      if (_view.getUint32(i, Endian.little) == 0x06054B50) {
        end = i;
        break;
      }
    }
    if (end < 0) throw const FormatException('This file is damaged or is not an Office file.');
    // Every offset is checked: a file that was cut short, for example by a
    // download that did not finish, must be explained and not crash.
    try {
      final count = _view.getUint16(end + 10, Endian.little);
      var p = _view.getUint32(end + 16, Endian.little);
      for (var i = 0; i < count; i++) {
        if (p + 46 > end || _view.getUint32(p, Endian.little) != 0x02014B50) throw damaged;
        final nameLen = _view.getUint16(p + 28, Endian.little);
        final skip = _view.getUint16(p + 30, Endian.little) + _view.getUint16(p + 32, Endian.little);
        if (p + 46 + nameLen > end) throw damaged;
        // Some tools on Windows write folders with backslashes.
        final name = utf8.decode(bytes.sublist(p + 46, p + 46 + nameLen), allowMalformed: true).replaceAll(r'\', '/');
        _entries[name] = p;
        p += 46 + nameLen + skip;
      }
    } on RangeError {
      throw damaged;
    }
  }

  static const damaged = FormatException('This file is damaged or was not downloaded completely. Download or export it again, then import the new file.');

  /// Guards against archives crafted to expand enormously.
  static const maxEntrySize = 200 * 1024 * 1024;

  final Uint8List _bytes;
  final ByteData _view;
  final Map<String, int> _entries = {};
  Iterable<String> get names => _entries.keys;

  Uint8List? read(String name) {
    final p = _entries[name];
    if (p == null) return null;
    try {
      return _read(p);
    } on RangeError {
      throw damaged;
    }
  }

  Uint8List _read(int p) {
    final method = _view.getUint16(p + 10, Endian.little);
    final packed = _view.getUint32(p + 20, Endian.little);
    final size = _view.getUint32(p + 24, Endian.little);
    if (size > maxEntrySize) throw const FormatException('This file is too large to open.');
    final local = _view.getUint32(p + 42, Endian.little);
    if (_view.getUint32(local, Endian.little) != 0x04034B50) throw damaged;
    final start =
        local + 30 + _view.getUint16(local + 26, Endian.little) + _view.getUint16(local + 28, Endian.little);
    if (start + packed > _bytes.length) throw damaged;
    final data = Uint8List.sublistView(_bytes, start, start + packed);
    if (method == 0) return data;
    if (method != 8) throw const FormatException('Unsupported compression in this file.');
    try {
      return Uint8List.fromList(ZLibDecoder(raw: true).convert(data));
    } on FormatException {
      throw damaged;
    }
  }

  XmlNode? xml(String name) {
    final b = read(name);
    return b == null ? null : XmlNode.parse(utf8.decode(b, allowMalformed: true));
  }

  /// Relationship id to target path for the part at [path].
  Map<String, String> rels(String path) {
    final slash = path.lastIndexOf('/');
    final dir = slash < 0 ? '' : path.substring(0, slash + 1);
    final x = xml('${dir}_rels/${path.substring(slash + 1)}.rels');
    if (x == null) return {};
    return {
      for (final r in x.all('Relationship'))
        r.attr('Id') ?? '': r.attr('TargetMode') == 'External' ? r.attr('Target') ?? '' : _join(dir, r.attr('Target') ?? ''),
    };
  }

  static String _join(String dir, String target) {
    if (target.startsWith('/')) return target.substring(1);
    final parts = dir.split('/').where((s) => s.isNotEmpty).toList();
    for (final s in target.split('/')) {
      if (s == '..') {
        if (parts.isNotEmpty) parts.removeLast();
      } else if (s != '.') {
        parts.add(s);
      }
    }
    return parts.join('/');
  }
}

String esc(String s) => s
    .replaceAll(RegExp(r'[\x00-\x08\x0B\x0C\x0E-\x1F]'), '')
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;');

/// RRGGBB without alpha.
String hex6(int argb) => (argb & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase();
int? parseHex(String? s) {
  if (s == null) return null;
  final t = s.length == 8 ? s.substring(2) : s;
  final v = t.length == 6 ? int.tryParse(t, radix: 16) : null;
  return v == null ? null : 0xFF000000 | v;
}

/// Small non-validating XML tree. Names are matched without their prefix.
class XmlNode {
  XmlNode(this.name, this.attrs);
  final String name;
  final Map<String, String> attrs;
  final List<XmlNode> children = [];

  /// Set on text nodes, whose [name] is empty.
  String value = '';

  static String _local(String s) => s.substring(s.indexOf(':') + 1);

  String? attr(String key) {
    final exact = attrs[key];
    if (exact != null) return exact;
    if (key.contains(':')) return null;
    for (final e in attrs.entries) {
      if (_local(e.key) == key) return e.value;
    }
    return null;
  }

  XmlNode? child(String n) {
    for (final c in children) {
      if (c.name == n) return c;
    }
    return null;
  }

  /// Follows child names, e.g. path(['spPr', 'xfrm', 'off']).
  XmlNode? path(List<String> names) {
    XmlNode? n = this;
    for (final s in names) {
      n = n?.child(s);
    }
    return n;
  }

  Iterable<XmlNode> all(String n) => children.where((c) => c.name == n);
  Iterable<XmlNode> descendants(String n) sync* {
    for (final c in children) {
      if (c.name == n) yield c;
      yield* c.descendants(n);
    }
  }

  String get text => name.isEmpty ? value : children.map((c) => c.text).join();

  static String unescape(String s) => !s.contains('&')
      ? s
      : s.replaceAllMapped(RegExp(r'&(#x[0-9a-fA-F]+|#\d+|\w+);'), (m) {
          final k = m[1]!;
          if (k.startsWith('#x')) return String.fromCharCode(int.parse(k.substring(2), radix: 16));
          if (k.startsWith('#')) return String.fromCharCode(int.parse(k.substring(1)));
          return const {'amp': '&', 'lt': '<', 'gt': '>', 'quot': '"', 'apos': "'"}[k] ?? m[0]!;
        });

  static final _attr = RegExp(r"""([\w:.\-]+)\s*=\s*(?:"([^"]*)"|'([^']*)')""");

  static XmlNode parse(String src) {
    final root = XmlNode('#root', {});
    final stack = [root];
    var i = 0;
    while (i < src.length) {
      final lt = src.indexOf('<', i);
      if (lt < 0) break;
      if (lt > i) stack.last.children.add(XmlNode('', const {})..value = unescape(src.substring(i, lt)));
      if (src.startsWith('<!--', lt)) {
        final e = src.indexOf('-->', lt);
        i = e < 0 ? src.length : e + 3;
        continue;
      }
      if (src.startsWith('<![CDATA[', lt)) {
        final e = src.indexOf(']]>', lt);
        final stop = e < 0 ? src.length : e;
        stack.last.children.add(XmlNode('', const {})..value = src.substring(lt + 9, stop));
        i = e < 0 ? src.length : e + 3;
        continue;
      }
      final gt = src.indexOf('>', lt);
      if (gt < 0) break;
      i = gt + 1;
      final first = src[lt + 1];
      if (first == '?' || first == '!') continue;
      if (first == '/') {
        if (stack.length > 1) stack.removeLast();
        continue;
      }
      final selfClose = src[gt - 1] == '/';
      final body = src.substring(lt + 1, selfClose ? gt - 1 : gt);
      final space = body.indexOf(RegExp(r'\s'));
      final tag = space < 0 ? body : body.substring(0, space);
      final node = XmlNode(_local(tag), {
        if (space >= 0)
          for (final m in _attr.allMatches(body.substring(space))) m[1]!: unescape(m[2] ?? m[3] ?? ''),
      });
      stack.last.children.add(node);
      if (!selfClose) stack.add(node);
    }
    return root.children.firstWhere((c) => c.name.isNotEmpty, orElse: () => root);
  }
}

const xmlHead = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n';
const relNs = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships';

String relsXml(Iterable<(String id, String type, String target, bool external)> rels) => '$xmlHead'
    '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
    '${rels.map((r) => '<Relationship Id="${r.$1}" Type="$relNs/${r.$2}" Target="${esc(r.$3)}"${r.$4 ? ' TargetMode="External"' : ''}/>').join()}'
    '</Relationships>';

String contentTypes(Map<String, String> overrides) => '$xmlHead'
    '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
    '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
    '<Default Extension="xml" ContentType="application/xml"/>'
    '<Default Extension="png" ContentType="image/png"/>'
    '<Default Extension="jpg" ContentType="image/jpeg"/>'
    '<Default Extension="jpeg" ContentType="image/jpeg"/>'
    '<Default Extension="gif" ContentType="image/gif"/>'
    '${overrides.entries.map((e) => '<Override PartName="${e.key}" ContentType="application/vnd.openxmlformats-officedocument.${e.value}+xml"/>').join()}'
    '</Types>';

/// File extension matching the picture's actual bytes.
String imageExtension(Uint8List b) {
  if (b.length > 3 && b[0] == 0xFF && b[1] == 0xD8) return 'jpg';
  if (b.length > 3 && b[0] == 0x47 && b[1] == 0x49) return 'gif';
  return 'png';
}
