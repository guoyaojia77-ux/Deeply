// 插件换上的主题：停用插件要把用户原来的外观整套还回去（「停用即全部还原」）。
// 需要 QuickJS 动态库（tools/test_plugins.ps1）。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_tavern/core/settings.dart';
import 'package:pocket_tavern/plugins/host.dart';
import 'package:pocket_tavern/plugins/store.dart';
import 'package:shared_preferences/shared_preferences.dart';

Uint8List _zipDir(String path) {
  final root = Directory(path);
  final a = Archive();
  for (final f in root.listSync(recursive: true).whereType<File>()) {
    final rel = f.path.substring(root.path.length + 1).replaceAll(Platform.pathSeparator, '/');
    final b = f.readAsBytesSync();
    a.addFile(ArchiveFile(rel, b.length, b));
  }
  return Uint8List.fromList(ZipEncoder().encode(a));
}

Map<String, dynamic> _paperTheme() {
  final html = File('plugins/notes/ui/index.html').readAsStringSync();
  final raw = RegExp(r'var PAPER = (\{[\s\S]*?\n  \});').firstMatch(html)!.group(1)!;
  return jsonDecode(raw.replaceAllMapped(RegExp(r'(\b[a-zA-Z0-9]+):'), (m) => '"${m[1]}":').replaceAll("'", '"'))
      as Map<String, dynamic>;
}

void main() {
  late Directory tmp;
  late ProviderContainer c;
  late PluginHost host;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('theme_restore');
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final store = await PluginStore.open(tmp.path);
    c = ProviderContainer(overrides: [
      prefsProvider.overrideWithValue(prefs),
      pluginStoreProvider.overrideWithValue(store),
    ]);
    host = c.read(pluginHostProvider.notifier);
    c.read(pluginHostProvider);
    await host.install(readPluginPackage(_zipDir('plugins/notes')));
    // 用户自己原来的外观
    c.read(settingsProvider.notifier).update((s) => s.copyWith(
          themeId: 'mine',
          finish: Finish.plain,
          appearance: s.appearance.copyWith(wallpaper: 'my.jpg', wallpaperOn: true),
        ));
    // 和真机的 themeSink 一样：apply 时把设置切到插件主题（换主题 id、清掉壁纸、换质感）
    host.themeSink = (zip, {required apply}) async {
      if (!apply) return;
      c.read(settingsProvider.notifier).update((s) => s.copyWith(
            themeId: 'plugin_notes',
            finish: Finish.glass,
            appearance: s.appearance.copyWith(wallpaper: ''),
          ));
    };
  });

  tearDown(() async {
    c.dispose();
    await tmp.delete(recursive: true);
  });

  test('停用插件：还在用插件主题时，外观整套还回去', () async {
    final before = c.read(settingsProvider);
    await host.callHost('notes', 'appearance.applyTheme', {'theme': _paperTheme()});
    await host.callHost('notes', 'appearance.applyTheme', {'theme': _paperTheme()}); // 换两次也只记第一次之前的
    expect(c.read(settingsProvider).themeId, 'plugin_notes');

    await host.setEnabled('notes', false);
    final after = c.read(settingsProvider);
    expect(after.themeId, before.themeId);
    expect(after.finish, before.finish);
    expect(after.appearance.wallpaper, 'my.jpg');
  });

  test('停用插件：用户中途自己换了主题，就不去动它', () async {
    await host.callHost('notes', 'appearance.applyTheme', {'theme': _paperTheme()});
    c.read(settingsProvider.notifier).update((s) => s.copyWith(themeId: 'other'));

    await host.setEnabled('notes', false);
    expect(c.read(settingsProvider).themeId, 'other');
  });

  test('App 重启后插件又换了一次主题，停用时仍还原到最初用户的外观', () async {
    await host.callHost('notes', 'appearance.applyTheme', {'theme': _paperTheme()});
    expect(c.read(settingsProvider).themeId, 'plugin_notes');

    // 模拟重启：同一份本机设置、同一个插件目录，新开一个容器（内存里的东西全没了）
    final prefs = c.read(prefsProvider);
    final store = c.read(pluginStoreProvider);
    c.dispose();
    c = ProviderContainer(overrides: [
      prefsProvider.overrideWithValue(prefs),
      pluginStoreProvider.overrideWithValue(store),
    ]);
    host = c.read(pluginHostProvider.notifier);
    c.read(pluginHostProvider);
    await host.ready;
    expect(c.read(settingsProvider).themeId, 'plugin_notes', reason: '重启后设置里还是插件主题');
    host.themeSink = (zip, {required apply}) async {
      if (apply) c.read(settingsProvider.notifier).update((s) => s.copyWith(themeId: 'plugin_notes'));
    };
    await host.callHost('notes', 'appearance.applyTheme', {'theme': _paperTheme()}); // 插件启动时又换一次

    await host.setEnabled('notes', false);
    final after = c.read(settingsProvider);
    expect(after.themeId, 'mine');
    expect(after.appearance.wallpaper, 'my.jpg');
  });
}
