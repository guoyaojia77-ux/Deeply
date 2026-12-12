import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_tavern/ext/skill_pack.dart';
import 'package:pocket_tavern/plugins/store.dart';

/// 更新后旧技能 / 插件读不了时，不能悄悄从列表里消失：记下原因，文件原样保留。
void main() {
  test('读不了的技能文件记下原因，文件不删，好的照常读', () async {
    final dir = await Directory.systemTemp.createTemp('deeply-skills-');
    addTearDown(() => dir.delete(recursive: true));
    File('${dir.path}/good.json').writeAsStringSync('{"name":"好技能","prompt":"整理"}');
    final broken = File('${dir.path}/broken.json')..writeAsStringSync('{"name": 坏了');
    final store = await SkillStore.open(directory: dir);
    expect(store.packs.keys, ['good']);
    expect(store.unreadable.keys, ['broken.json']);
    expect(store.unreadable['broken.json'], contains('FormatException'));
    expect(broken.existsSync(), isTrue);
  });

  test('读不了的插件目录记下原因，目录不删', () async {
    final root = await Directory.systemTemp.createTemp('deeply-plugins-');
    addTearDown(() => root.delete(recursive: true));
    final bad = Directory('${root.path}/plugins/old-plugin')..createSync(recursive: true);
    File('${bad.path}/plugin.json').writeAsStringSync('{"id": 1}');
    final store = await PluginStore.open(root.path);
    expect(store.plugins, isEmpty);
    expect(store.unreadable.keys, ['old-plugin']);
    expect(store.unreadable['old-plugin'], isNotEmpty);
    expect(File('${bad.path}/plugin.json').existsSync(), isTrue);
  });
}
