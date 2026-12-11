import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_tavern/ext/skill_pack.dart';
import 'package:pocket_tavern/ext/skill_wizard.dart';

void main() {
  test('拆出技能卡和前后文字', () {
    const reply =
        '我帮你把会议记录变成待办。\n'
        '```deeply-skill\n'
        r'{"name":"会议待办","description":"整理会议记录","greeting":"发我会议记录","prompt":"提取待办。\n按负责人分组。"}'
        '\n```\n不满意随时说。';
    final parts = splitSkillCard(reply)!;
    expect(parts.before, '我帮你把会议记录变成待办。');
    expect(parts.after, '不满意随时说。');
    expect(parts.writing, isFalse);
    expect(parts.card, {'name': '会议待办', 'description': '整理会议记录', 'greeting': '发我会议记录', 'prompt': '提取待办。\n按负责人分组。'});
  });

  test('AI 在字符串里直接换行也能读', () {
    final parts = splitSkillCard('```deeply-skill\n{"name":"会议待办","prompt":"第一行\r\n第二行\t缩进"}\n```')!;
    expect(parts.card?['prompt'], '第一行\n第二行\t缩进');
  });

  test('还在写的时候隐藏未完成的卡片', () {
    final parts = splitSkillCard('好的\n```deeply-skill\n{"name":"会议')!;
    expect(parts.before, '好的');
    expect(parts.after, isEmpty);
    expect(parts.writing, isTrue);
    expect(parts.card, isNull);
  });

  test('JSON 坏了不崩', () {
    final parts = splitSkillCard('```deeply-skill\n{坏的}\n```')!;
    expect(parts.card, isNull);
    expect(parts.writing, isFalse);
  });

  test('缺少名字或技能说明不算卡', () {
    for (final json in ['{"name":"会议待办"}', '{"prompt":"整理会议记录"}', '{"name":"会议待办","prompt":" "}']) {
      final parts = splitSkillCard('```deeply-skill\n$json\n```')!;
      expect(parts.card, isNull);
      expect(parts.writing, isFalse);
    }
  });

  test('普通回复和角色卡不受影响', () {
    expect(splitSkillCard('你好'), isNull);
    expect(splitSkillCard('```deeply-character\n{"name":"阿野"}\n```'), isNull);
  });

  test('同时添加同名技能会保存到不同文件', () async {
    final dir = await Directory.systemTemp.createTemp('deeply_skill_wizard_test_');
    addTearDown(() => dir.delete(recursive: true));
    final store = SkillStore(dir, {});
    final packs = await Future.wait([
      store.add({'name': 'meeting notes', 'prompt': '列出待办', 'greeting': '发我会议记录'}),
      store.add({'name': 'meeting notes', 'prompt': '按负责人分组'}),
    ]);
    expect(packs.first.id, startsWith('skill_meeting_notes_'));
    expect(packs.first.id, isNot(packs.last.id));
    expect(store.packs, {for (final pack in packs) pack.id: pack});
    for (final pack in packs) {
      final file = File('${dir.path}/${pack.id}.json');
      final restored = SkillPack.fromJson(jsonDecode(await file.readAsString()) as Map<String, dynamic>, id: pack.id);
      expect(restored.toJson(), pack.toJson());
    }
  });
}
