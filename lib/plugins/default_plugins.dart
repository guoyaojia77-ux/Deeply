import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/settings.dart';
import '../diag/diag_log.dart';
import 'host.dart';
import 'manifest.dart';
import 'store.dart';

/// 随 Deeply 默认装上的 JS 插件（包在 `plugins/<id>/`，和示例插件同一份文件）。
/// 每个只自动装一次：用户删了就不再装回来。作者 2026-12-13 定：Token 用量、Token 管家默认加上。
const kDefaultPlugins = ['token-usage', 'token-guard'];
const _offeredKey = 'defaultPluginsOffered';

Future<void> installDefaultPlugins(ProviderContainer c, {List<String> ids = kDefaultPlugins, AssetBundle? bundle}) async {
  final prefs = c.read(prefsProvider);
  final assets = bundle ?? rootBundle;
  final host = c.read(pluginHostProvider.notifier);
  await host.ready;
  final offered = prefs.getStringList(_offeredKey) ?? const <String>[];
  for (final id in ids) {
    if (offered.contains(id)) continue;
    try {
      if (!c.read(pluginHostProvider).plugins.containsKey(id)) {
        final manifest = PluginManifest.parse(jsonDecode(await assets.loadString('plugins/$id/plugin.json')) as Map<String, dynamic>);
        // 默认插件不经过导入页，所以不许带重要权限；带了就是打包错了，不装并记下来。
        final sensitive = manifest.permissions.where(isSensitivePermission).toList();
        if (sensitive.isNotEmpty) throw StateError('默认插件 $id 带了重要权限 $sensitive，不自动安装');
        final files = <String, Uint8List>{'plugin.json': utf8.encode(await assets.loadString('plugins/$id/plugin.json'))};
        if (manifest.main case final main?) files[main] = utf8.encode(await assets.loadString('plugins/$id/$main'));
        await host.install(PluginPackage(manifest, files));
      }
      await prefs.setStringList(_offeredKey, [...prefs.getStringList(_offeredKey) ?? const <String>[], id]);
    } catch (e, st) {
      DiagLog.instance?.error('默认插件 $id', e, st);
    }
  }
}
