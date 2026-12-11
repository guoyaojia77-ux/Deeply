import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

/// 导入时给用户看的错误。
class ImportError implements Exception {
  ImportError(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 能按字节区间读的来源：本地文件或支持分段下载的链接。
/// 这样 870 MB 的导出包只用读开头的对话部分和末尾的目录，不用整个下载。
abstract class RangeSource {
  Future<int> length();

  /// 读 [start, end)。
  Stream<List<int>> read(int start, int end);

  Future<Uint8List> readAll(int start, int end) async {
    final b = BytesBuilder(copy: false);
    await for (final c in read(start, end)) {
      b.add(c);
    }
    return b.takeBytes();
  }

  void close() {}
}

class FileRange extends RangeSource {
  FileRange(this.file);
  final File file;
  @override
  Future<int> length() => file.length();
  @override
  Stream<List<int>> read(int start, int end) => file.openRead(start, end);
}

class HttpRange extends RangeSource {
  HttpRange(this.url, [http.Client? client]) : _c = client ?? http.Client();
  final Uri url;
  final http.Client _c;
  int? _len;

  Future<http.StreamedResponse> _get(int start, int end) async {
    final http.StreamedResponse r;
    try {
      r = await _c
          .send(http.Request('GET', url)..headers['Range'] = 'bytes=$start-${end - 1}')
          .timeout(const Duration(seconds: 30));
    } on TimeoutException {
      throw ImportError('连不上下载地址，检查一下网络再试');
    } on SocketException {
      throw ImportError('连不上下载地址，检查一下网络再试');
    } on http.ClientException {
      throw ImportError('连不上下载地址，检查一下网络再试');
    }
    if (r.statusCode == 206) return r;
    unawaited(r.stream.drain<void>().catchError((_) {}));
    if (r.statusCode == 403 || r.statusCode == 401) {
      throw ImportError('链接过期了。回到 DeepSeek 重新导出一次，复制新的链接');
    }
    if (r.statusCode == 404) throw ImportError('链接里的文件已经不在了，回到 DeepSeek 重新导出一次');
    if (r.statusCode == 200) throw ImportError('这个链接不支持分段下载。先用浏览器把压缩包下载下来，再选「从文件导入」');
    throw ImportError('下载出错（${r.statusCode}），过一会儿再试');
  }

  @override
  Future<int> length() async {
    if (_len != null) return _len!;
    final r = await _get(0, 1);
    await r.stream.drain<void>();
    final m = RegExp(r'/(\d+)$').firstMatch(r.headers['content-range'] ?? '');
    if (m == null) throw ImportError('这个链接不支持分段下载。先用浏览器把压缩包下载下来，再选「从文件导入」');
    return _len = int.parse(m.group(1)!);
  }

  @override
  Stream<List<int>> read(int start, int end) async* {
    final r = await _get(start, end);
    yield* r.stream;
  }

  @override
  void close() => _c.close();
}

class ZipEntry {
  ZipEntry(this.name, this.method, this.compSize, this.size, this.offset);
  final String name;
  final int method; // 0 不压缩，8 deflate
  final int compSize, size, offset;
}

/// 只读 zip 的最小实现：读末尾目录，再按需取某几个文件。
class ZipReader {
  ZipReader._(this.src, this.entries, this._cdOffset);
  final RangeSource src;
  final List<ZipEntry> entries;
  final int _cdOffset;

  static Future<ZipReader> open(RangeSource src) async {
    final len = await src.length();
    if (len < 22) throw ImportError('这不是一个压缩包');
    final tailLen = min(len, 65557 + 20);
    final tailStart = len - tailLen;
    final tail = ByteData.sublistView(await src.readAll(tailStart, len));
    var at = -1;
    for (var i = tail.lengthInBytes - 22; i >= 0; i--) {
      if (tail.getUint32(i, Endian.little) == 0x06054b50) {
        at = i;
        break;
      }
    }
    if (at < 0) throw ImportError('这不是一个压缩包，或者没下载完整');
    var count = tail.getUint16(at + 10, Endian.little);
    var cdSize = tail.getUint32(at + 12, Endian.little);
    var cdOff = tail.getUint32(at + 16, Endian.little);
    if (count == 0xFFFF || cdSize == 0xFFFFFFFF || cdOff == 0xFFFFFFFF) {
      // zip64
      final loc = at - 20;
      if (loc < 0 || tail.getUint32(loc, Endian.little) != 0x07064b50) throw ImportError('压缩包格式不认识');
      final e64 = tail.getUint64(loc + 8, Endian.little);
      final d = ByteData.sublistView(await src.readAll(e64, e64 + 56));
      if (d.getUint32(0, Endian.little) != 0x06064b50) throw ImportError('压缩包格式不认识');
      count = d.getUint64(32, Endian.little);
      cdSize = d.getUint64(40, Endian.little);
      cdOff = d.getUint64(48, Endian.little);
    }
    final cd = await src.readAll(cdOff, cdOff + cdSize);
    final b = ByteData.sublistView(cd);
    final out = <ZipEntry>[];
    var p = 0;
    for (var n = 0; n < count && p + 46 <= cd.length; n++) {
      if (b.getUint32(p, Endian.little) != 0x02014b50) break;
      final method = b.getUint16(p + 10, Endian.little);
      var comp = b.getUint32(p + 20, Endian.little);
      var size = b.getUint32(p + 24, Endian.little);
      final nl = b.getUint16(p + 28, Endian.little);
      final el = b.getUint16(p + 30, Endian.little);
      final cl = b.getUint16(p + 32, Endian.little);
      var off = b.getUint32(p + 42, Endian.little);
      final name = utf8.decode(cd.sublist(p + 46, p + 46 + nl), allowMalformed: true);
      // zip64 扩展字段
      var x = p + 46 + nl;
      final xe = x + el;
      while (x + 4 <= xe) {
        final id = b.getUint16(x, Endian.little), sz = b.getUint16(x + 2, Endian.little);
        if (id == 1) {
          var q = x + 4;
          if (size == 0xFFFFFFFF) {
            size = b.getUint64(q, Endian.little);
            q += 8;
          }
          if (comp == 0xFFFFFFFF) {
            comp = b.getUint64(q, Endian.little);
            q += 8;
          }
          if (off == 0xFFFFFFFF) off = b.getUint64(q, Endian.little);
        }
        x += 4 + sz;
      }
      out.add(ZipEntry(name, method, comp, size, off));
      p += 46 + nl + el + cl;
    }
    return ZipReader._(src, out, cdOff);
  }

  /// 依次读出这些文件。挨着的文件合成一次下载，中间空隙大（比如跳过的图片）就分开下。
  /// [onBytes] 报告已经读过的压缩字节数，用来画进度。
  Future<void> readEach(
    List<ZipEntry> list,
    FutureOr<void> Function(ZipEntry e, Uint8List data) onEntry, {
    void Function(int bytes)? onBytes,
  }) async {
    final sorted = [...list]..sort((a, b) => a.offset.compareTo(b.offset));
    var done = 0;
    var i = 0;
    while (i < sorted.length) {
      // 一组：相邻间隔小于 4 MB
      var j = i;
      while (j + 1 < sorted.length && sorted[j + 1].offset - _end(sorted[j]) < 4 << 20) {
        j++;
      }
      final start = sorted[i].offset;
      final end = min(_end(sorted[j]) + 1024, _cdOffset); // 本地头的扩展字段长度事先不知道，多读一点
      final r = _Reader(StreamIterator(src.read(start, end)));
      var pos = start;
      for (var k = i; k <= j; k++) {
        final e = sorted[k];
        await r.skip(e.offset - pos);
        final h = ByteData.sublistView(await r.take(30));
        if (h.getUint32(0, Endian.little) != 0x04034b50) throw ImportError('压缩包内容不对，可能没下载完整');
        final nl = h.getUint16(26, Endian.little), el = h.getUint16(28, Endian.little);
        await r.skip(nl + el);
        final raw = await r.take(e.compSize);
        pos = e.offset + 30 + nl + el + e.compSize;
        final data = switch (e.method) {
          0 => raw,
          8 => Uint8List.fromList(ZLibDecoder(raw: true).convert(raw)),
          _ => throw ImportError('压缩包用了不认识的压缩方式'),
        };
        done += e.compSize;
        onBytes?.call(done);
        await onEntry(e, data);
      }
      await r.cancel();
      i = j + 1;
    }
  }

  int _end(ZipEntry e) => e.offset + 30 + e.name.length * 3 + e.compSize;
}

/// 从数据流里按字节取。
class _Reader {
  _Reader(this._it);
  final StreamIterator<List<int>> _it;
  List<int> _buf = const [];
  int _p = 0;

  Future<bool> _fill() async {
    if (_p < _buf.length) return true;
    if (!await _it.moveNext()) return false;
    _buf = _it.current;
    _p = 0;
    return true;
  }

  Future<void> skip(int n) async {
    while (n > 0) {
      if (!await _fill()) throw ImportError('下载中断了，再试一次');
      final k = min(n, _buf.length - _p);
      _p += k;
      n -= k;
    }
  }

  Future<Uint8List> take(int n) async {
    final out = Uint8List(n);
    var o = 0;
    while (o < n) {
      if (!await _fill()) throw ImportError('下载中断了，再试一次');
      final k = min(n - o, _buf.length - _p);
      out.setRange(o, o + k, _buf, _p);
      _p += k;
      o += k;
    }
    return out;
  }

  Future<void> cancel() => _it.cancel();
}
