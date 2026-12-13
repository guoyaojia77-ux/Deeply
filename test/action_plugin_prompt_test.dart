import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_tavern/prompts/action_cards_prompt.dart';

// 2026-12-13：AI 只会做提示词插件的根因是操作卡说明里没有代码插件。这里锁住两条入口都带上代码插件说明。
void main() {
  test('做技能入口的完整说明带代码插件，且没有残留占位符', () {
    final prompt = actionCardsPrompt(allowGlobalMemory: true);
    expect(prompt, contains('"op":"install"'));
    expect(prompt, contains('deeply.slots.contribute'));
    expect(prompt, contains("reply.done"));
    expect(RegExp(r'\{[a-z_]+\}').hasMatch(prompt.replaceAll('{{input}}', '').replaceAll('{{last}}', '')), isFalse);
  });

  test('普通对话提到插件时，提示里也有代码插件接口', () {
    final hints = actionCardHints({'plugin'}, allowGlobalMemory: true).join('\n');
    expect(hints, contains('提示词插件'));
    expect(hints, contains('"op":"install"'));
    expect(hints, contains('message.footer'));
  });
}
