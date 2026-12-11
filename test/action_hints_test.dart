import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_tavern/agent/action_hints.dart';

void main() {
  test('末轮关键词可以同时命中多个领域，英文关键词不区分大小写', () {
    const examples = {
      '记住，以后我叫小禾': {'memory'},
      '忘掉我刚说的': {'memory'},
      '把设定存进知识库': {'kb'},
      '调取资料': {'kb'},
      '做一个插件和一个技能': {'plugin', 'skill'},
      '生成一个角色人物': {'character'},
      '修改人设身份': {'persona'},
      '切深色主题，调大字号': {'settings', 'theme'},
      '改名并新开对话': {'chat'},
      '换个 API Key': {'key'},
    };
    for (final entry in examples.entries) {
      expect(actionHintDomains(entry.key), entry.value, reason: entry.key);
    }
    expect(actionHintDomains('今天过得怎么样？'), isEmpty);
  });

  test('上一条回复的失败和待执行卡提供说明，已处理的卡跳过', () {
    expect(
      actionHintDomains(
        '再来一次',
        previousActions: [
          {'fence': 'plugin', 'status': 'failed'},
          {'fence': 'skill', 'status': 'pending'},
          {'fence': 'kb', 'status': 'waiting'},
          {'fence': 'chat', 'status': 'applied'},
          {'fence': 'memory', 'status': 'undone'},
          {'fence': 'unknown', 'status': 'failed'},
        ],
      ),
      {'plugin', 'skill', 'kb'},
    );
  });

  test('短确认取最近的一张卡，普通回复和否定跳过历史卡', () {
    const replies = [
      '可以帮你看看。',
      '${_fence}deeply-skill\n{}\n$_fence\n${_fence}deeply-theme\n{}\n$_fence',
      '${_fence}deeply-plugin\n{}\n$_fence',
    ];
    for (final text in ['确认', '导入吧！', '好']) {
      expect(actionHintDomains(text, assistantRepliesNewestFirst: replies), {
        'theme',
      });
    }
    expect(
      actionHintDomains('先不确认', assistantRepliesNewestFirst: replies),
      isEmpty,
    );
    expect(actionHintDomains('好'), isEmpty);
  });
}

const _fence = '\x60\x60\x60';
