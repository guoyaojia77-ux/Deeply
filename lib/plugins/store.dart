import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:path_provider/path_provider.dart';

import 'manifest.dart';

const _zipLimit = 30 * 1024 * 1024;
const _unpackedLimit = 40 * 1024 * 1024;
const _fileLimit = 10 * 1024 * 1024;
const storageLimit = 1024 * 1024;
const _allowedExt = {
  'json', 'js', 'mjs', 'html', 'htm', 'css', 'svg', 'png', 'webp', 'jpg', 'jpeg', 'gif', 'md', 'txt', 'woff', 'woff2', 'ttf', 'otf',
};

/// 读出来还没装的插件包。
class PluginPackage {
  const PluginPackage(this.manifest, this.files);
  final PluginManifest manifest;
  final Map<String, Uint8List> files; // 相对插件根目录的路径 → 内容
}

class PluginInstallError implements Exception {
  const PluginInstallError(this.message);
  final String message;
  @override
  String toString() => message;
}

/// zip 里有没有 `"api"` 版的 plugin.json。没有就不是运行时插件（走旧的技能 / 快捷指令导入）。
bool isRuntimePluginZip(Uint8List bytes) {
  try {
    return _findManifest(ZipDecoder().decodeBytes(bytes)) != null;
  } catch (_) {
    return false;
  }
}

({String prefix, Map<String, dynamic> json})? _findManifest(Archive zip) {
  for (final f in zip.files) {
    if (!f.isFile) continue;
    final parts = f.name.replaceAll('\\', '/').split('/').where((s) => s.isNotEmpty).toList();
    if (parts.isEmpty || parts.last.toLowerCase() != 'plugin.json' || parts.length > 2) continue;
    if (parts.any((p) => p.startsWith('__MACOSX'))) continue;
    try {
      final j = jsonDecode(utf8.decode(f.content as List<int>, allowMalformed: true));
      if (j is Map<String, dynamic> && PluginManifest.isRuntime(j)) {
        return (prefix: parts.length == 2 ? '${parts.first}/' : '', json: j);
      }
    } catch (_) {}
  }
  return null;
}

/// 解压并校验插件包（不落盘）。
PluginPackage readPluginPackage(Uint8List bytes) {
  if (bytes.length > _zipLimit) throw const PluginInstallError('插件包太大了（超过 30 MB）');
  final Archive zip;
  try {
    zip = ZipDecoder().decodeBytes(bytes);
  } catch (_) {
    throw const PluginInstallError('这不是 zip 压缩包');
  }
  final found = _findManifest(zip);
  if (found == null) throw const PluginInstallError('压缩包里没有带 "api" 的 plugin.json');
  final PluginManifest manifest;
  try {
    manifest = PluginManifest.parse(found.json);
  } on FormatException catch (e) {
    throw PluginInstallError(e.message);
  }
  final files = <String, Uint8List>{};
  var total = 0;
  for (final f in zip.files) {
    if (!f.isFile || f.isSymbolicLink) continue;
    var name = f.name.replaceAll('\\', '/');
    if (!name.startsWith(found.prefix)) continue;
    name = name.substring(found.prefix.length);
    final path = safePath(name);
    if (path == null || path.split('/').any((p) => p.startsWith('.') || p == '__MACOSX')) continue;
    final ext = path.contains('.') ? path.split('.').last.toLowerCase() : '';
    if (!_allowedExt.contains(ext)) continue;
    if (f.size > _fileLimit) throw PluginInstallError('$path 太大了（单个文件最多 10 MB）');
    total += f.size;
    if (total > _unpackedLimit) throw const PluginInstallError('插件包解压后太大了（最多 40 MB）');
    files[path] = Uint8List.fromList(f.content as List<int>);
  }
  if (manifest.main != null && !files.containsKey(manifest.main)) {
    throw PluginInstallError('插件包里没有 ${manifest.main}');
  }
  for (final p in manifest.panels) {
    if (!files.containsKey(p.page)) throw PluginInstallError('插件包里没有面板页面 ${p.page}');
  }
  return PluginPackage(manifest, files);
}

class InstalledPlugin {
  const InstalledPlugin({required this.manifest, required this.dir, this.enabled = true, this.granted = const []});
  final PluginManifest manifest;
  final String dir;
  final bool enabled;

  /// 用户同意过的权限。清单权限比这多（升级加了权限）就要重新同意，之前不运行。
  final List<String> granted;

  String get id => manifest.id;
  bool get needsConsent => manifest.permissions.any((p) => !granted.contains(p));

  InstalledPlugin copyWith({bool? enabled, List<String>? granted}) => InstalledPlugin(
    manifest: manifest,
    dir: dir,
    enabled: enabled ?? this.enabled,
    granted: granted ?? this.granted,
  );
}

/// 插件装在 `<root>/plugins/<id>/`，数据放在 `<root>/plugin_data/<id>/`（升级、删除后撤销都不丢）。
class PluginStore {
  PluginStore(this.root, this.plugins, {Map<String, String>? unreadable}) : unreadable = unreadable ?? {};

  final String root;
  final Map<String, InstalledPlugin> plugins;

  /// 启动时读不了的插件目录：目录名 → 原因。目录和数据原样留着，列表里照实显示。
  final Map<String, String> unreadable;

  Directory get _pluginsDir => Directory('$root/plugins');
  Directory _dataDir(String id) => Directory('$root/plugin_data/$id');

  static Future<PluginStore> openDefault() async => open((await getApplicationSupportDirectory()).path);

  static Future<PluginStore> open(String root) async {
    final found = <String, InstalledPlugin>{};
    final unreadable = <String, String>{};
    final dir = Directory('$root/plugins');
    if (await dir.exists()) {
      final trash = Directory('$root/plugins/.trash');
      if (await trash.exists()) await trash.delete(recursive: true).catchError((_) => trash);
      await for (final d in dir.list()) {
        if (d is! Directory) continue;
        final name = d.uri.pathSegments.where((s) => s.isNotEmpty).last;
        if (name.startsWith('.')) continue;
        try {
          final m = PluginManifest.parse(jsonDecode(await File('${d.path}/plugin.json').readAsString()) as Map<String, dynamic>);
          final state = await _readJson(File('$root/plugin_data/${m.id}/state.json'));
          found[m.id] = InstalledPlugin(
            manifest: m,
            dir: d.path,
            enabled: state['enabled'] != false,
            granted: [for (final p in (state['granted'] as List?) ?? const []) '$p'],
          );
        } catch (e) {
          unreadable[name] = '$e';
        }
      }
    }
    return PluginStore(root, found, unreadable: unreadable);
  }

  /// 装（或升级）。[granted] 是用户在确认页同意的权限。
  Future<InstalledPlugin> install(PluginPackage pkg, {required List<String> granted}) async {
    final id = pkg.manifest.id;
    await _pluginsDir.create(recursive: true);
    final target = Directory('${_pluginsDir.path}/$id');
    final tmp = Directory('${_pluginsDir.path}/.$id.tmp');
    if (await tmp.exists()) await tmp.delete(recursive: true);
    for (final e in pkg.files.entries) {
      final f = File('${tmp.path}/${e.key}');
      await f.parent.create(recursive: true);
      await f.writeAsBytes(e.value);
    }
    if (await target.exists()) await target.delete(recursive: true);
    await tmp.rename(target.path);
    final plugin = InstalledPlugin(manifest: pkg.manifest, dir: target.path, granted: granted);
    plugins[id] = plugin;
    await _writeState(plugin);
    return plugin;
  }

  Future<InstalledPlugin?> setEnabled(String id, bool enabled) async {
    final p = plugins[id];
    if (p == null) return null;
    final next = p.copyWith(enabled: enabled);
    await _writeState(next);
    plugins[id] = next;
    return next;
  }

  Future<InstalledPlugin?> grant(String id) async {
    final p = plugins[id];
    if (p == null) return null;
    final next = plugins[id] = p.copyWith(granted: p.manifest.permissions, enabled: true);
    await _writeState(next);
    return next;
  }

  /// 删除先挪进回收站，撤销时挪回来；下次启动清空回收站。数据目录保留。
  Future<void> remove(String id) async {
    final p = plugins.remove(id);
    if (p == null) return;
    final bin = Directory('${_pluginsDir.path}/.trash/$id');
    if (await bin.exists()) await bin.delete(recursive: true);
    await bin.parent.create(recursive: true);
    await Directory(p.dir).rename(bin.path);
  }

  Future<InstalledPlugin?> undoRemove(InstalledPlugin p) async {
    final bin = Directory('${_pluginsDir.path}/.trash/${p.id}');
    if (!await bin.exists() || await Directory(p.dir).exists()) return null;
    await bin.rename(p.dir);
    return plugins[p.id] = p;
  }

  Future<void> _writeState(InstalledPlugin p) async {
    final f = File('${_dataDir(p.id).path}/state.json');
    await f.parent.create(recursive: true);
    await f.writeAsString(jsonEncode({'enabled': p.enabled, 'granted': p.granted}));
  }

  // ── 设置 ──

  Future<Map<String, Object?>> settings(String id) async {
    final p = plugins[id];
    if (p == null) return {};
    final saved = await _readJson(File('${_dataDir(id).path}/settings.json'));
    return {for (final s in p.manifest.settings) s.key: s.normalize(saved[s.key])};
  }

  final _dataWrites = <String, Future<void>>{};
  static const _networkAuthorizations = '@networkUser';

  Future<Set<String>> authorizedUrlHosts(String id) async {
    final plugin = plugins[id];
    if (plugin == null) return {};
    final saved = await _readJson(File('${_dataDir(id).path}/settings.json'));
    final approved = saved[_networkAuthorizations];
    if (approved is! Map) return {};
    String? hostOf(Object? value) {
      if (value is! String || value.trim().isEmpty) return null;
      final address = value.trim();
      final uri = Uri.tryParse(address.contains('://') ? address : 'https://$address');
      return uri != null && const {'https', 'http'}.contains(uri.scheme) && uri.host.isNotEmpty ? uri.host : null;
    }
    return {
      for (final field in plugin.manifest.settings)
        if (field.type == 'url')
          if (hostOf(saved[field.key]) case final host?)
            if (host == hostOf(approved[field.key])) host,
    };
  }

  Future<T> _serializeWrite<T>(String path, Future<T> Function() action) {
    final write = (_dataWrites[path] ?? Future<void>.value()).then((_) => action());
    final queue = write.then<void>((_) {}, onError: (Object _) {});
    _dataWrites[path] = queue;
    unawaited(queue.then((_) {
      if (identical(_dataWrites[path], queue)) _dataWrites.remove(path);
    }));
    return write;
  }

  Future<Map<String, Object?>> setSetting(String id, String key, Object? value, {bool fromPlugin = false}) =>
      _serializeWrite('settings/$id', () => _setSetting(id, key, value, fromPlugin: fromPlugin));

  Future<Map<String, Object?>> _setSetting(String id, String key, Object? value, {required bool fromPlugin}) async {
    final p = plugins[id];
    final spec = p?.manifest.settings.where((s) => s.key == key).firstOrNull;
    if (p == null || spec == null) return {};
    final f = File('${_dataDir(id).path}/settings.json');
    final saved = await _readJson(f)
      ..[key] = spec.normalize(value);
    if (spec.type == 'url' && !fromPlugin) {
      final previous = saved[_networkAuthorizations];
      saved[_networkAuthorizations] = {
        if (previous is Map) ...previous,
        key: saved[key],
      };
    }
    await f.parent.create(recursive: true);
    await f.writeAsString(jsonEncode(saved));
    return settings(id);
  }

  // ── 开关 ──

  Future<Map<String, bool>> toggles(String id) async {
    final p = plugins[id];
    if (p == null) return {};
    final saved = await _readJson(File('${_dataDir(id).path}/toggles.json'));
    return {for (final t in p.manifest.toggles) t.id: saved[t.id] is bool ? saved[t.id] as bool : t.defaultValue};
  }

  Future<void> setToggle(String id, String toggle, bool value) async {
    final f = File('${_dataDir(id).path}/toggles.json');
    final saved = await _readJson(f)
      ..[toggle] = value;
    await f.parent.create(recursive: true);
    await f.writeAsString(jsonEncode(saved));
  }

  // ── 私有存储（合计 1 MiB）──

  File _storage(String id) => File('${_dataDir(id).path}/storage.json');

  Future<Object?> storageGet(String id, String key) async => (await _readJson(_storage(id)))[key];

  Future<List<String>> storageKeys(String id) async => (await _readJson(_storage(id))).keys.toList();

  Future<void> storageSet(String id, String key, Object? value) =>
      _serializeWrite('storage/$id', () => _setStorage(id, key, value));

  Future<void> _setStorage(String id, String key, Object? value) async {
    final f = _storage(id);
    final data = await _readJson(f);
    if (value == null) {
      data.remove(key);
    } else {
      data[key] = value;
    }
    final text = jsonEncode(data);
    if (utf8.encode(text).length > storageLimit) throw const PluginInstallError('插件存储超过 1 MB 上限');
    await f.parent.create(recursive: true);
    await f.writeAsString(text);
  }

  /// 把插件包（只有代码和资源，不含它存的用户数据、设置）打成 zip，能直接再导入。
  Future<Uint8List> exportZip(String id) async {
    final p = plugins[id];
    if (p == null) throw PluginInstallError('找不到插件 $id');
    final dir = Directory(p.dir);
    final archive = Archive();
    final files = await dir.list(recursive: true).where((e) => e is File).cast<File>().toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    for (final f in files) {
      final rel = f.path.substring(dir.path.length + 1).replaceAll('\\', '/');
      final bytes = await f.readAsBytes();
      archive.addFile(ArchiveFile(rel, bytes.length, bytes));
    }
    return Uint8List.fromList(ZipEncoder().encode(archive));
  }

  Future<String> readText(String id, String path) async {
    final p = plugins[id];
    final safe = safePath(path);
    if (p == null || safe == null) throw PluginInstallError('找不到 $path');
    return File('${p.dir}/$safe').readAsString();
  }
}

Future<Map<String, dynamic>> _readJson(File f) async {
  try {
    if (!await f.exists()) return {};
    final j = jsonDecode(await f.readAsString());
    return j is Map<String, dynamic> ? j : {};
  } catch (_) {
    return {};
  }
}
