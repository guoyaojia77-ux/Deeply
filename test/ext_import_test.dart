import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_tavern/ext/incoming.dart';
import 'package:pocket_tavern/ext/pack_files.dart';
import 'package:pocket_tavern/ext/skill_pack.dart';

Uint8List _zip(Map<String, String> files) {
  final archive = Archive();
  for (final entry in files.entries) {
    archive.addFile(ArchiveFile.string(entry.key, entry.value));
  }
  return ZipEncoder().encodeBytes(archive);
}

void main() {
  late Directory dir;
  late SkillStore store;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('deeply-skills-');
    store = SkillStore(dir, {});
  });

  tearDown(() async => dir.delete(recursive: true));

  test('技能从子文件夹按路径读取各级参考资料', () async {
    final bytes = _zip({
      'writing/SKILL.md': '---\nname: 写作\ndescription: 帮你写作\n---\n正文',
      'writing/references/词表.txt': '词表',
      'writing/examples/level/one.md': '例子',
      'writing/notes.md': '笔记',
      'writing/references/code.py': '忽略脚本',
      'other/external.md': '忽略外层资料',
    });
    final pack = await store.import(bytes, 'writing.zip');
    expect(pack.name, '写作');
    expect(pack.description, '帮你写作');
    expect(
      pack.prompt,
      '正文\n\n## 参考：examples/level/one.md\n例子'
      '\n\n## 参考：notes.md\n笔记\n\n## 参考：references/词表.txt\n词表',
    );
    expect(pack.promptTruncated, isFalse);
  });

  test('技能名依次回退到所在文件夹和 zip 文件名', () async {
    final nested = await store.import(_zip({'outer/写作助手/SKILL.md': '---\nname: ""\n---\n正文'}), 'archive.zip');
    final root = await store.import(_zip({'SKILL.md': '正文'}), 'another.ZIP');
    expect(nested.name, '写作助手');
    expect(root.name, 'another');
  });

  test('粘贴的文字：大括号开头当 JSON 清单，其余当 SKILL.md', () async {
    expect(SkillStore.pastedFileName('  {"name": "x"}'), 'skill.json');
    const md = '---\nname: polish\n---\n# 润色助手\n把句子改顺';
    expect(SkillStore.pastedFileName(md), '粘贴的技能.md');
    final pack = await store.import(Uint8List.fromList(utf8.encode(md)), SkillStore.pastedFileName(md));
    expect(pack.name, '润色助手');
    expect(pack.isSkill, isTrue);
  });

  test('zip 里随便起名的插件 JSON 也能导入，多个 JSON 时说清楚', () async {
    final bytes = _zip({
      '我的插件/润色插件.json': '{"name":"润色","actions":[{"name":"润色","prompt":"帮我润色：{{input}}"}]}',
      '我的插件/说明.txt': '随包说明',
    });
    expect(detectIncomingKind(bytes, 'blob'), IncomingKind.skillZip);
    final pack = await store.import(bytes, 'x.zip');
    expect(pack.isPlugin, isTrue);
    expect(pack.actions.single.name, '润色');
  });

  test('zip 里好几个 JSON 逐个导入，JSON 数组拆开，主题跳过', () async {
    final r = await store.importAll(
      _zip({
        'p/润色.json': '{"name":"润色","actions":[{"name":"润色","prompt":"润色：{{input}}"}]}',
        'p/一组.json': '[{"name":"翻译","actions":[{"name":"翻译","prompt":"翻译：{{input}}"}]},{"name":"总结","prompt":"帮我总结"}]',
        'p/主题.json': '{"name":"蓝","type":"theme","light":{}}',
      }),
      'many.zip',
    );
    expect(r.packs.map((p) => p.name).toSet(), {'润色', '翻译', '总结'});
    expect(r.skipped, 1);
    expect(detectIncomingKind(utf8.encode('[{"name":"x","prompt":"y"}]'), 'blob'), IncomingKind.skillJson);
    final single = await store.importAll(utf8.encode('{"name":"单个","prompt":"做事"}'), '单个.json');
    expect(single.packs.single.name, '单个');
    await expectLater(store.importAll(utf8.encode('{"name":"空"}'), 'x.json'), throwsA(isA<ExtError>()));
  });

  test('英文短名（slug）改用正文第一个标题', () async {
    final pack = await store.import(
      _zip({'SKILL.md': '---\nname: xiaoguo-writing\ndescription: 写作\n---\n# 奉孝的写作skill\n正文'}),
      'x.zip',
    );
    expect(pack.name, '奉孝的写作skill');
  });

  test('拼接后最多保留 30000 个字符，并标记发生截断', () async {
    const header = '\n\n## 参考：references/sample.md\n';
    final body = '文' * (29999 - header.length);
    final pack = await store.import(_zip({'SKILL.md': body, 'references/sample.md': '𠮷' * 30}), 'long.zip');
    expect(pack.prompt, '$body$header𠮷');
    expect(pack.promptTruncated, isTrue);
    final exact = await store.import(utf8.encode('𠮷' * 30000), 'exact.md');
    expect(exact.prompt.runes.length, 30000);
    expect(exact.promptTruncated, isFalse);
  });

  test('JSON 清单仍可引用 Markdown 正文，也能读取正文目录下的参考资料', () async {
    final pack = await store.import(
      _zip({
        'skill.json': '{"name":"写作","promptFile":"writing/SKILL.md"}',
        'writing/SKILL.md': '---\nname: Markdown 名字\n---\n正文',
        'writing/references/style.md': '风格',
        'outside.md': '与正文无关',
      }),
      'json.zip',
    );
    expect(pack.name, '写作');
    expect(pack.prompt, '正文\n\n## 参考：references/style.md\n风格');
  });

  test('拒绝包含 ../ 的技能包', () async {
    final bytes = _zip({'writing/SKILL.md': '正文', 'writing/references/../../outside.md': '外层文件'});
    await expectLater(store.import(bytes, 'unsafe.zip'), throwsA(isA<ExtError>()));
    expect(store.packs, isEmpty);
  });

  test('主题包仍然只收清单同层文件', () {
    final result = readPackZip(
      _zip({'theme/theme.json': '{}', 'theme/bg.png': '图片', 'theme/sub/ref.md': '忽略'}),
      manifests: ['theme.json'],
    );
    expect(result.files.keys, unorderedEquals(['theme.json', 'bg.png']));
  });

  test('旧技能默认打开，开关状态保存到 JSON，撤销删除保留状态', () async {
    final pack = await store.import(
      utf8.encode('{"id":"old","name":"旧技能","prompt":"正文","actions":[{"name":"指令","prompt":"指令正文"}]}'),
      'skill.json',
    );
    expect(pack.enabled, isTrue);
    final file = File('${dir.path}/${pack.id}.json');
    SkillPack readDisk() =>
        SkillPack.fromJson(jsonDecode(file.readAsStringSync()) as Map<String, dynamic>, id: pack.id);

    await store.setEnabled(pack.id, false);
    final disabled = store.packs[pack.id]!;
    expect(disabled.enabled, isFalse);
    expect(readDisk().enabled, isFalse);
    expect(readDisk().actions.single.prompt, '指令正文');

    await store.remove(pack.id);
    await store.undoRemove(disabled);
    expect(readDisk().enabled, isFalse);
    await store.setEnabled(pack.id, true);
    expect(readDisk().enabled, isTrue);
    expect(readDisk().prompt, '正文');
  });

  test('外部导入按清单和内容识别，并拒绝未知文件', () {
    expect(detectIncomingKind(_zip({'sub/SKILL.md': '正文'}), 'blob'), IncomingKind.skillZip);
    expect(detectIncomingKind(_zip({'sub/plugin.json': '{}'}), 'blob'), IncomingKind.skillZip);
    expect(detectIncomingKind(_zip({'sub/theme.json': '{}'}), 'blob'), IncomingKind.theme);
    expect(detectIncomingKind(_zip({'sub/pack.json': '{}'}), 'blob'), IncomingKind.pet);
    expect(detectIncomingKind(utf8.encode('# 正文'), 'skill.MD'), IncomingKind.skillMarkdown);
    expect(detectIncomingKind(utf8.encode('{"type":"skill","prompt":"正文"}'), 'blob'), IncomingKind.skillJson);
    expect(detectIncomingKind(utf8.encode('{"name":"角色","first_mes":"你好"}'), 'blob'), IncomingKind.card);
    expect(detectIncomingKind(utf8.encode('{"unknown":true}'), 'unknown.json'), isNull);
    expect(detectIncomingKind(utf8.encode('{'), 'broken.json'), isNull);
    expect(detectIncomingKind(_zip({'unknown.md': '未知包'}), 'unknown.zip'), isNull);
  });
}
