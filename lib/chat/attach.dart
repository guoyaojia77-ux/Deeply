import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/services.dart';

import '../data/models.dart';

/// 读不了附件时给用户看的话。
class AttachError implements Exception {
  const AttachError(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 一条消息的文件附件最多留这么多字。
const attachCharLimit = 60000;

const _textExt = {
  'txt', 'md', 'markdown', 'csv', 'tsv', 'json', 'jsonl', 'log', 'xml', 'html', 'htm', 'yaml', 'yml', 'ini', //
  'srt', 'ass', 'tex', 'rtf', 'py', 'js', 'ts', 'dart', 'java', 'kt', 'c', 'cpp', 'h', 'cs', 'go', 'rs', 'sh', //
  'sql', 'css', 'vue', 'swift', 'php', 'rb', 'lua', 'bat', 'ps1', 'toml', 'conf', 'properties',
};

const _channel = MethodChannel('deeply/incoming');

/// 把文件变成文字。和 DeepSeek 官方一样「只识别文字」：
/// PDF、Word（doc / docx）、PPT（ppt / pptx）、Excel（xls / xlsx）、文本和代码。
Future<Attachment> readAttachment(Uint8List bytes, String name, {int charLimit = attachCharLimit}) async {
  final ext = name.contains('.') ? name.split('.').last.toLowerCase() : '';
  String text;
  if (ext == 'pdf' || _isPdf(bytes)) {
    text = await _pdfText(bytes);
  } else if (ext == 'docx' || ext == 'pptx' || ext == 'xlsx') {
    text = officeText(bytes, ext);
  } else if (ext == 'doc' || ext == 'ppt' || ext == 'xls' || _isCfb(bytes)) {
    text = legacyOfficeText(bytes);
  } else if (_textExt.contains(ext) || !_looksBinary(bytes)) {
    try {
      text = decodeText(bytes);
    } on _NotUtf8 {
      // 国内很多 txt 是 GBK：交给系统按 GB18030 解（GB18030 兼容 GBK、GB2312）
      final s = await _channel.invokeMethod<String>('decode', {'bytes': bytes, 'charset': 'GB18030'});
      if (s == null) throw const AttachError('这个文件的编码读不了，另存为 UTF-8 再发');
      text = s;
    }
  } else {
    throw const AttachError('这种文件还读不了。可以发 PDF、Word、PPT、Excel、文本或代码文件');
  }
  final clean = text.replaceAll('\r\n', '\n').replaceAll(RegExp(r'\n{3,}'), '\n\n').trim();
  if (clean.isEmpty) {
    throw AttachError(ext == 'pdf' ? '这个 PDF 里没有文字（可能是扫描的图片），可以截图用「图片」发' : '这个文件里没有文字');
  }
  if (clean.length <= charLimit) return Attachment(name: name, text: clean);
  // UTF-16 的高代理项和下一码元一起保留，避免把 emoji 等字符切成半个。
  var end = charLimit;
  if (end > 0 && (clean.codeUnitAt(end - 1) & 0xfc00) == 0xd800) end--;
  return Attachment(name: name, text: clean.substring(0, end), truncated: true);
}

bool _isPdf(Uint8List b) => b.length > 4 && b[0] == 0x25 && b[1] == 0x50 && b[2] == 0x44 && b[3] == 0x46;

bool _looksBinary(Uint8List b) => b.take(4096).contains(0);

class _NotUtf8 implements Exception {
  const _NotUtf8();
}

/// 文字文件解码：UTF-8（带不带 BOM 都行）、UTF-16。不是这几种的抛 [_NotUtf8]，再按 GBK 解。
String decodeText(Uint8List b) {
  if (b.length >= 2 && b[0] == 0xff && b[1] == 0xfe) return _utf16(b.sublist(2), little: true);
  if (b.length >= 2 && b[0] == 0xfe && b[1] == 0xff) return _utf16(b.sublist(2), little: false);
  final body = b.length >= 3 && b[0] == 0xef && b[1] == 0xbb && b[2] == 0xbf ? b.sublist(3) : b;
  try {
    return utf8.decode(body);
  } on FormatException {
    throw const _NotUtf8();
  }
}

String _utf16(Uint8List b, {required bool little}) {
  final d = ByteData.sublistView(b);
  return String.fromCharCodes([
    for (var i = 0; i + 1 < b.length; i += 2) d.getUint16(i, little ? Endian.little : Endian.big),
  ]);
}

/// Office 新格式都是 zip 里的 XML：按段落 / 幻灯片 / 单元格取出文字。
String officeText(Uint8List bytes, String ext) {
  final Archive zip;
  try {
    zip = ZipDecoder().decodeBytes(bytes);
  } catch (_) {
    throw const AttachError('文件坏了，打不开');
  }
  String xml(ArchiveFile f) => utf8.decode(f.content, allowMalformed: true);
  final out = StringBuffer();
  switch (ext) {
    case 'docx':
      final doc = zip.findFile('word/document.xml');
      if (doc == null) throw const AttachError('这不是 Word 文档');
      out.write(_runs(xml(doc), paragraph: 'w:p', run: 'w:t'));
    case 'pptx':
      final slides = zip.files.where((f) => RegExp(r'^ppt/slides/slide\d+\.xml$').hasMatch(f.name)).toList()
        ..sort((a, b) => _num(a.name).compareTo(_num(b.name)));
      for (final (i, s) in slides.indexed) {
        out.writeln('【第 ${i + 1} 页】');
        out.writeln(_runs(xml(s), paragraph: 'a:p', run: 'a:t'));
      }
    case 'xlsx':
      final shared = zip.findFile('xl/sharedStrings.xml');
      final strings = shared == null
          ? <String>[]
          : [
              for (final si in RegExp(r'<si>(.*?)</si>', dotAll: true).allMatches(xml(shared)))
                [for (final t in RegExp(r'<t[^>]*>(.*?)</t>', dotAll: true).allMatches(si[1]!)) _unescape(t[1]!)]
                    .join(),
            ];
      final sheets = zip.files.where((f) => RegExp(r'^xl/worksheets/sheet\d+\.xml$').hasMatch(f.name)).toList()
        ..sort((a, b) => _num(a.name).compareTo(_num(b.name)));
      for (final (i, s) in sheets.indexed) {
        if (sheets.length > 1) out.writeln('【表 ${i + 1}】');
        for (final row in RegExp(r'<row[^>]*>(.*?)</row>', dotAll: true).allMatches(xml(s))) {
          final cells = [
            for (final c in RegExp(r'<c([^>]*?)(?:/>|>(.*?)</c>)', dotAll: true).allMatches(row[1]!))
              _cell(c[1]!, c[2] ?? '', strings),
          ];
          if (cells.any((c) => c.isNotEmpty)) out.writeln(cells.join('\t'));
        }
      }
  }
  return out.toString();
}

String _cell(String attrs, String inner, List<String> strings) {
  final v = RegExp(r'<v>(.*?)</v>', dotAll: true).firstMatch(inner)?[1];
  if (attrs.contains('t="s"') && v != null) {
    final i = int.tryParse(v);
    return i != null && i < strings.length ? strings[i] : '';
  }
  if (attrs.contains('t="inlineStr"')) {
    return [for (final t in RegExp(r'<t[^>]*>(.*?)</t>', dotAll: true).allMatches(inner)) _unescape(t[1]!)].join();
  }
  return _unescape(v ?? '');
}

int _num(String path) => int.tryParse(RegExp(r'(\d+)\.xml$').firstMatch(path)?[1] ?? '') ?? 0;

String _runs(String xml, {required String paragraph, required String run}) {
  final paras = RegExp('<$paragraph[ >].*?</$paragraph>', dotAll: true).allMatches(xml);
  final runRe = RegExp('<$run(?: [^>]*)?>(.*?)</$run>', dotAll: true);
  return [
    for (final p in paras) [for (final r in runRe.allMatches(p[0]!)) _unescape(r[1]!)].join(),
  ].join('\n');
}

String _unescape(String s) => s
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&apos;', "'")
    .replaceAll('&amp;', '&');

Future<String> _pdfText(Uint8List bytes) async {
  final r = await _channel.invokeMapMethod<String, String>('pdfText', {'bytes': bytes});
  return switch (r?['error']) {
    'password' => throw const AttachError('这个 PDF 有密码，打不开'),
    null => r?['text'] ?? '',
    _ => throw const AttachError('这个 PDF 打不开，可能坏了'),
  };
}

bool _isCfb(Uint8List b) =>
    b.length > 512 && b[0] == 0xd0 && b[1] == 0xcf && b[2] == 0x11 && b[3] == 0xe0 && b[4] == 0xa1 && b[5] == 0xb1;

/// 老版 Office（doc / ppt / xls）是「复合文档」，按各自格式只取文字——和官方「仅识别文字」一样。
String legacyOfficeText(Uint8List bytes) {
  if (!_isCfb(bytes)) throw const AttachError('文件坏了，打不开');
  String text;
  try {
    final cfb = _Cfb(bytes);
    final word = cfb.stream('WordDocument');
    final ppt = cfb.stream('PowerPoint Document');
    final xls = cfb.stream('Workbook') ?? cfb.stream('Book');
    if (word != null) {
      text = _docText(word, cfb);
    } else if (ppt != null) {
      text = _pptText(ppt);
    } else if (xls != null) {
      text = _xlsText(xls);
    } else {
      text = '';
    }
  } on AttachError {
    rethrow;
  } catch (_) {
    text = '';
  }
  if (text.trim().isEmpty) throw const AttachError('这个文件里没读到文字。可以另存为 docx / pptx / xlsx 再发');
  return text;
}

int _u16(Uint8List b, int o) => b[o] | (b[o + 1] << 8);
int _u32(Uint8List b, int o) => b[o] | (b[o + 1] << 8) | (b[o + 2] << 16) | (b[o + 3] << 24);

/// Word 97–2003：FIB 里找到「分段表」，按段把正文拼起来（有的段是 UTF-16，有的是单字节）。
String _docText(Uint8List w, _Cfb cfb) {
  final flags = _u16(w, 0x0a);
  if (flags & 0x0100 != 0) throw const AttachError('这个 Word 文档有密码，打不开');
  final table = cfb.stream(flags & 0x0200 != 0 ? '1Table' : '0Table');
  if (table == null) return '';
  final ccpText = _u32(w, 0x4c);
  final fcClx = _u32(w, 0x01a2);
  final lcbClx = _u32(w, 0x01a6);
  if (fcClx + lcbClx > table.length) return '';
  var o = fcClx;
  while (o < fcClx + lcbClx && table[o] == 0x01) {
    o += 3 + _u16(table, o + 1); // 跳过格式块
  }
  if (table[o] != 0x02) return '';
  final lcb = _u32(table, o + 1);
  final plc = o + 5;
  final n = (lcb - 4) ~/ 12;
  final out = StringBuffer();
  var left = ccpText;
  for (var i = 0; i < n && left > 0; i++) {
    final cp0 = _u32(table, plc + i * 4), cp1 = _u32(table, plc + (i + 1) * 4);
    final pcd = plc + (n + 1) * 4 + i * 8;
    var fc = _u32(table, pcd + 2);
    final count = (cp1 - cp0).clamp(0, left);
    left -= count;
    if (fc & 0x40000000 != 0) {
      fc = (fc & 0x3fffffff) ~/ 2;
      for (var k = 0; k < count && fc + k < w.length; k++) {
        out.writeCharCode(_cp1252(w[fc + k]));
      }
    } else {
      for (var k = 0; k < count && fc + k * 2 + 1 < w.length; k++) {
        out.writeCharCode(_u16(w, fc + k * 2));
      }
    }
  }
  return _wordClean(out.toString());
}

int _cp1252(int c) => switch (c) {
  0x91 => 0x2018,
  0x92 => 0x2019,
  0x93 => 0x201c,
  0x94 => 0x201d,
  0x96 => 0x2013,
  0x97 => 0x2014,
  0x85 => 0x2026,
  _ => c,
};

/// Word 的控制字符：段落 \r、表格 \x07、域代码 \x13…\x14…\x15（只留结果）。
String _wordClean(String t) {
  final out = StringBuffer();
  var depth = 0;
  var inCode = <bool>[];
  for (final c in t.runes) {
    if (c == 0x13) {
      depth++;
      inCode.add(true);
      continue;
    }
    if (c == 0x14 && depth > 0) {
      inCode[inCode.length - 1] = false;
      continue;
    }
    if (c == 0x15 && depth > 0) {
      depth--;
      inCode.removeLast();
      continue;
    }
    if (inCode.isNotEmpty && inCode.last) continue;
    if (c == 0x0d || c == 0x0b || c == 0x0c) {
      out.write('\n');
    } else if (c == 0x07) {
      out.write('\t');
    } else if (c >= 0x20 || c == 0x09) {
      out.writeCharCode(c);
    }
  }
  return out.toString();
}

/// PPT 97–2003：顺着记录树走，收文字记录（UTF-16 的和单字节的）。母版里的占位提示不要。
String _pptText(Uint8List b) {
  final out = <String>[];
  // take：当前是否在幻灯片 / 备注里。母版（0x03F8）、讲义（0x0FC9）、母版的文字列表（实例 1）都不要
  void walk(int start, int end, int depth, bool take) {
    var o = start;
    while (o + 8 <= end && depth < 32) {
      final vi = _u16(b, o);
      final ver = vi & 0x0f, instance = vi >> 4;
      final type = _u16(b, o + 2);
      final len = _u32(b, o + 4);
      final body = o + 8;
      if (body + len > end) return;
      if (ver == 0x0f) {
        final next = switch (type) {
          0x03ee || 0x03f0 => true,
          0x03f8 || 0x0fc9 => false,
          0x0ff0 => instance != 1,
          _ => take,
        };
        walk(body, body + len, depth + 1, next);
      } else if (take && type == 0x0fa0) {
        out.add(String.fromCharCodes([for (var k = 0; k + 1 < len; k += 2) _u16(b, body + k)]));
      } else if (take && type == 0x0fa8) {
        out.add(String.fromCharCodes(b.sublist(body, body + len)));
      }
      o = body + len;
    }
  }

  walk(0, b.length, 0, false);
  final lines = <String>[];
  for (final t in out) {
    for (final line in t.replaceAll('\r', '\n').replaceAll('\x0b', '\n').split('\n')) {
      final l = line.trim();
      if (l.isNotEmpty && l != '*' && (lines.isEmpty || lines.last != l)) lines.add(l);
    }
  }
  return lines.join('\n');
}

/// Excel 97–2003（BIFF8）：共享字符串表 + 单元格（文字、数字），按工作表、按行输出。
String _xlsText(Uint8List b) {
  // 先把记录读成 (类型, 数据) 列表
  final recs = <(int, Uint8List)>[];
  for (var o = 0; o + 4 <= b.length;) {
    final type = _u16(b, o), len = _u16(b, o + 2);
    if (o + 4 + len > b.length) break;
    recs.add((type, Uint8List.sublistView(b, o + 4, o + 4 + len)));
    o += 4 + len;
  }
  // 共享字符串：SST 后面可能跟好几个 CONTINUE，跨块的字符串在新块开头会重新给一个标志字节
  final sst = <String>[];
  for (var i = 0; i < recs.length; i++) {
    if (recs[i].$1 != 0x00fc) continue;
    final blocks = [recs[i].$2];
    for (var j = i + 1; j < recs.length && recs[j].$1 == 0x003c; j++) {
      blocks.add(recs[j].$2);
    }
    var bi = 0, p = 8;
    final total = _u32(blocks[0], 4);
    int byte() {
      while (p >= blocks[bi].length) {
        bi++;
        p = 0;
        if (bi >= blocks.length) throw const FormatException();
      }
      return blocks[bi][p++];
    }

    try {
      for (var n = 0; n < total; n++) {
        final cch = byte() | (byte() << 8);
        var flag = byte();
        final rich = flag & 0x08 != 0, ext = flag & 0x04 != 0;
        final runs = rich ? byte() | (byte() << 8) : 0;
        final extLen = ext ? byte() | (byte() << 8) | (byte() << 16) | (byte() << 24) : 0;
        final chars = <int>[];
        while (chars.length < cch) {
          if (p >= blocks[bi].length) {
            bi++;
            p = 0;
            if (bi >= blocks.length) throw const FormatException();
            flag = blocks[bi][p++]; // 新块重给的标志
          }
          chars.add(flag & 0x01 != 0 ? (byte() | (byte() << 8)) : byte());
        }
        for (var k = 0; k < runs * 4 + extLen; k++) {
          byte();
        }
        sst.add(String.fromCharCodes(chars));
      }
    } on FormatException {
      // 读到多少算多少
    }
    break;
  }
  final out = StringBuffer();
  var sheet = 0;
  final rows = <int, Map<int, String>>{};
  void flushSheet() {
    if (rows.isEmpty) return;
    sheet++;
    out.writeln('【表 $sheet】');
    for (final r in rows.keys.toList()..sort()) {
      final cells = rows[r]!;
      final maxCol = cells.keys.reduce((a, b) => a > b ? a : b);
      out.writeln([for (var c = 0; c <= maxCol; c++) cells[c] ?? ''].join('\t'));
    }
    rows.clear();
  }

  String num(double v) => v == v.roundToDouble() && v.abs() < 1e15 ? v.toInt().toString() : v.toString();
  for (final (type, d) in recs) {
    switch (type) {
      case 0x0809: // BOF：新工作表开始
        flushSheet();
      case 0x00fd when d.length >= 10: // LABELSST
        final idx = _u32(d, 6);
        if (idx < sst.length) (rows[_u16(d, 0)] ??= {})[_u16(d, 2)] = sst[idx];
      case 0x0203 when d.length >= 14: // NUMBER
        (rows[_u16(d, 0)] ??= {})[_u16(d, 2)] = num(ByteData.sublistView(d, 6, 14).getFloat64(0, Endian.little));
      case 0x027e when d.length >= 10: // RK
        final rk = _u32(d, 6);
        var v = rk & 0x02 != 0
            ? (rk >> 2).toSigned(30).toDouble()
            : (ByteData(8)..setUint32(4, rk & 0xfffffffc, Endian.little)).getFloat64(0, Endian.little);
        if (rk & 0x01 != 0) v /= 100;
        (rows[_u16(d, 0)] ??= {})[_u16(d, 2)] = num(v);
    }
  }
  flushSheet();
  return out.toString().replaceAll(RegExp(r'【表 1】\n(?![\s\S]*【表 2】)'), '');
}

/// 最小的复合文档（CFB）读取：大流走 FAT，小于 4096 字节的走迷你流。
class _Cfb {
  _Cfb(this.b) {
    _size = 1 << _u16(b, 0x1e);
    final nFat = _u32(b, 0x2c);
    final fatSectors = <int>[for (var i = 0; i < 109 && i < nFat; i++) _u32(b, 0x4c + i * 4)];
    var difat = _u32(b, 0x44);
    final per = _size ~/ 4 - 1;
    for (var guard = 0; fatSectors.length < nFat && difat < 0xfffffffa && guard < 1000; guard++) {
      final o = _off(difat);
      if (o + _size > b.length) break;
      for (var i = 0; i < per && fatSectors.length < nFat; i++) {
        fatSectors.add(_u32(b, o + i * 4));
      }
      difat = _u32(b, o + per * 4);
    }
    for (final s in fatSectors) {
      final o = _off(s);
      if (o + _size > b.length) break;
      for (var i = 0; i < _size ~/ 4; i++) {
        _fat.add(_u32(b, o + i * 4));
      }
    }
    _dir = _chain(_u32(b, 0x30), 1 << 30);
    final miniFat = _chain(_u32(b, 0x3c), 1 << 30);
    for (var i = 0; i + 4 <= miniFat.length; i += 4) {
      _miniFat.add(_u32(miniFat, i));
    }
    // 根目录项（第 0 项）记着迷你流在哪
    if (_dir.length >= 128) _mini = _chain(_u32(_dir, 0x74), _u32(_dir, 0x78));
  }

  final Uint8List b;
  late final int _size;
  final _fat = <int>[];
  final _miniFat = <int>[];
  late final Uint8List _dir;
  Uint8List _mini = Uint8List(0);

  int _off(int sector) => (sector + 1) * _size;

  Uint8List _chain(int start, int length) {
    final out = BytesBuilder(copy: false);
    var s = start;
    for (var guard = 0; s < 0xfffffffa && out.length < length && guard < 1 << 20; guard++) {
      final o = _off(s);
      if (o + _size > b.length || s >= _fat.length) break;
      out.add(Uint8List.sublistView(b, o, o + _size));
      s = _fat[s];
    }
    final all = out.takeBytes();
    return all.length > length ? Uint8List.sublistView(all, 0, length) : all;
  }

  Uint8List _miniChain(int start, int length) {
    final out = BytesBuilder(copy: false);
    var s = start;
    for (var guard = 0; s < 0xfffffffa && out.length < length && guard < 1 << 20; guard++) {
      final o = s * 64;
      if (o + 64 > _mini.length || s >= _miniFat.length) break;
      out.add(Uint8List.sublistView(_mini, o, o + 64));
      s = _miniFat[s];
    }
    final all = out.takeBytes();
    return all.length > length ? Uint8List.sublistView(all, 0, length) : all;
  }

  Uint8List? stream(String name) {
    for (var o = 0; o + 128 <= _dir.length; o += 128) {
      final len = _u16(_dir, o + 0x40);
      if (len < 2 || len > 64) continue;
      final n = String.fromCharCodes([for (var i = 0; i < len - 2; i += 2) _u16(_dir, o + i)]);
      if (n != name || _dir[o + 0x42] != 2) continue;
      final size = _u32(_dir, o + 0x78);
      final start = _u32(_dir, o + 0x74);
      return size < _u32(b, 0x38) ? _miniChain(start, size) : _chain(start, size);
    }
    return null;
  }
}
