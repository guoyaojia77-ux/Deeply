// 「便签本」插件（plugins/notes）：一个 App 里从没写过对应代码的新插件，只靠导入包就能用。
// 需要 QuickJS 动态库（tools/test_plugins.ps1）。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_tavern/core/settings.dart';
import 'package:pocket_tavern/ext/theme_pack.dart';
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

void main() {
  test('便签本：消息菜单命令存进私有存储，面板接口能换主题', () async {
    final tmp = await Directory.systemTemp.createTemp('notes');
    final store = await PluginStore.open(tmp.path);
    // 换主题前宿主要记下用户原来的外观（停用时还原），所以要有设置存储，和真机一致。
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final c = ProviderContainer(overrides: [
      prefsProvider.overrideWithValue(prefs),
      pluginStoreProvider.overrideWithValue(store),
    ]);
    final host = c.read(pluginHostProvider.notifier);
    c.read(pluginHostProvider);
    final pkg = readPluginPackage(_zipDir('plugins/notes'));
    expect(pkg.files.keys, containsAll(['plugin.json', 'main.js', 'ui/index.html']));
    final p = await host.install(pkg);
    expect(p.manifest.commands.single.place, 'message');
    expect(p.manifest.panels.single.page, 'ui/index.html');

    expect((await host.runCommand('notes', 'save', {'messageText': '月亮不睡我不睡'}))!['toast'], contains('共 1 条'));
    expect((await host.runCommand('notes', 'save', {'messageText': '月亮不睡我不睡'}))!['toast'], '已经收过了');
    await host.runCommand('notes', 'save', {'messageText': '第二句'});
    final notes = await host.callHost('notes', 'storage.get', {'key': 'notes'}) as List;
    expect(notes.map((n) => n['text']), ['第二句', '月亮不睡我不睡']);

    // 面板里的「换上便签纸主题」：拿 index.html 里的主题对象走一遍宿主
    final html = await File('plugins/notes/ui/index.html').readAsString();
    final raw = RegExp(r'var PAPER = (\{[\s\S]*?\n  \});').firstMatch(html)!.group(1)!;
    final theme = jsonDecode(raw.replaceAllMapped(RegExp(r'(\b[a-zA-Z0-9]+):'), (m) => '"${m[1]}":').replaceAll("'", '"'));
    Uint8List? got;
    host.themeSink = (zip, {required apply}) async => got = zip;
    await host.callHost('notes', 'appearance.applyTheme', {'theme': theme});
    final files = ZipDecoder().decodeBytes(got!);
    final j = jsonDecode(utf8.decode(files.findFile('theme.json')!.content as List<int>)) as Map<String, dynamic>;
    final pack = parseTheme(j, id: 'x', dir: tmp.path);
    expect(pack.name, '便签纸');

    // 没声明的权限照样拒绝
    await expectLater(host.callHost('notes', 'http.fetch', {'url': 'https://a.com'}), throwsA(anything));
    c.dispose();
    await tmp.delete(recursive: true);
  });
}
