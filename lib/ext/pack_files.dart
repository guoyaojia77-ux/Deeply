import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';

/// 扩展包（主题、技能、插件）读不出来时给用户看的话。
class ExtError implements Exception {
  const ExtError(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 从 zip 里安全地取出扩展包文件：找到清单文件所在的文件夹，只收这一层的图片、JSON 和文字，
/// 技能包还可以读取子目录里的文字，并返回清单路径。
({Map<String, dynamic>? manifest, String? text, String manifestPath, Map<String, List<int>> files}) readPackZip(
  Uint8List bytes, {
  required List<String> manifests,
  int maxBytes = 30 * 1024 * 1024,
  bool includeReferences = false,
  // 找不到约定的清单名时，压缩包里只有一个 JSON 就用它（用户常把插件 JSON 起成「润色插件.json」）
  bool anyJson = false,
}) {
  if (bytes.length > maxBytes) throw const ExtError('文件太大了（超过 30 MB）');
  Archive zip;
  try {
    zip = ZipDecoder().decodeBytes(bytes);
  } catch (_) {
    throw const ExtError('这不是 zip 压缩包');
  }
  final files = zip.files.where((f) => f.isFile).toList();
  if (includeReferences && zip.files.any((f) => !_safeZipPath(f.name))) {
    throw const ExtError('压缩包里有不安全的文件路径');
  }
  ArchiveFile? entry;
  for (final m in manifests) {
    entry = files
        .where(
          (f) => (!includeReferences || !f.isSymbolicLink) && f.name.split('/').last.toLowerCase() == m.toLowerCase(),
        )
        .firstOrNull;
    if (entry != null) break;
  }
  if (entry == null && anyJson) {
    final jsons = files
        .where((f) => !f.isSymbolicLink && f.name.split('/').last.toLowerCase().endsWith('.json'))
        .toList();
    if (jsons.length > 1) throw const ExtError('压缩包里有好几个 JSON，不知道用哪个。只留插件那一个再试');
    entry = jsons.firstOrNull;
  }
  if (entry == null) throw ExtError('压缩包里没有 ${manifests.join(' 或 ')}');
  final name = entry.name.split('/').last;
  final prefix = entry.name.substring(0, entry.name.length - name.length);
  const maxUnpacked = 40 * 1024 * 1024;
  if (includeReferences && entry.size > maxUnpacked) {
    throw const ExtError('解压后太大了');
  }
  final raw = utf8.decode(entry.content, allowMalformed: true);
  Map<String, dynamic>? manifest;
  if (name.toLowerCase().endsWith('.json')) {
    try {
      manifest = jsonDecode(raw) as Map<String, dynamic>;
    } catch (_) {
      throw ExtError('$name 写坏了，读不出来');
    }
  }
  final ok = RegExp(r'^[\w\-. ]+\.(png|webp|jpe?g|json|md|txt)$', caseSensitive: false);
  final textFile = RegExp(r'\.(md|txt)$', caseSensitive: false);
  var total = includeReferences ? entry.size : 0;
  final keep = <String, List<int>>{};
  for (final f in files) {
    if (!f.name.startsWith(prefix) || (includeReferences && f.isSymbolicLink)) continue;
    final rel = f.name.substring(prefix.length);
    final isReference = includeReferences && textFile.hasMatch(rel);
    final isPeerFile = !rel.contains('/') && !rel.contains('\\') && ok.hasMatch(rel);
    if (!isReference && !isPeerFile) continue;
    if (includeReferences && identical(f, entry)) {
      keep[rel] = f.content;
      continue;
    }
    total += f.size;
    if (total > maxUnpacked) throw const ExtError('解压后太大了');
    keep[rel] = f.content;
  }
  return (manifest: manifest, text: manifest == null ? raw : null, manifestPath: entry.name, files: keep);
}

bool _safeZipPath(String path) =>
    !path.startsWith('/') && !path.contains('\\') && !path.contains(':') && !path.split('/').contains('..');

/// 把包里的 id 变成安全的文件夹名。
String safeId(Object? raw, String fallback) {
  final s = '${raw ?? ''}'.trim().replaceAll(RegExp(r'[^\w\-]'), '_');
  return s.isEmpty ? fallback : s;
}
