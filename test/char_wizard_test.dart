import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_tavern/characters/card_import.dart';
import 'package:pocket_tavern/characters/char_wizard.dart';

void main() {
  // 注意：r'' 原样字符串，\n 是 JSON 里的转义（两个字符），和真实回复一样
  final reply =
      '好啦，他叫沈砚，是你的师兄。\n'
      '```deeply-character\n'
      r'{"name":"沈砚","description":"{{user}}的师兄，嘴硬心软。","personality":"话少","scenario":"山门","first_mes":"*抬眼* 又迟到了。","mes_example":"<START>\n{{user}}: 早\n{{char}}: 嗯。","tags":["古风"]}'
      '\n```\n不满意随时说。';

  test('拆出角色卡并建成角色', () {
    final p = splitCharCard(reply)!;
    expect(p.before, '好啦，他叫沈砚，是你的师兄。');
    expect(p.after, '不满意随时说。');
    expect(p.writing, false);
    final ch = characterFromCardJson(p.card!);
    expect(ch.name, '沈砚');
    expect(ch.firstMes, '*抬眼* 又迟到了。');
    expect(ch.mesExample, '<START>\n{{user}}: 早\n{{char}}: 嗯。');
    expect(ch.tags, ['古风']);
    expect(ch.kind, 'rp');
  });

  test('AI 在字符串里直接换行也能读', () {
    final p = splitCharCard('```deeply-character\n{"name":"阿野","first_mes":"第一行\n第二行"}\n```')!;
    expect(characterFromCardJson(p.card!).firstMes, '第一行\n第二行');
  });

  test('还在写的时候显示占位，不露出 JSON', () {
    final p = splitCharCard('好的\n```deeply-character\n{"name":"沈')!;
    expect(p.writing, true);
    expect(p.card, isNull);
    expect(p.before, '好的');
  });

  test('JSON 坏了不崩', () {
    final p = splitCharCard('```deeply-character\n{坏的}\n```')!;
    expect(p.card, isNull);
    expect(p.writing, false);
  });

  test('普通回复不受影响', () => expect(splitCharCard('你好'), isNull));
}
