import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_tavern/llm/deepseek_source.dart';
import 'package:pocket_tavern/llm/model_source.dart';

void main() {
  List<String> roles(List<LlmMessage> m) => [for (final x in normalizeTurns(m)) '${x.role}:${x.content}'];

  test('角色开场白前面垫一条用户占位', () {
    expect(
      roles(const [LlmMessage('system', 's'), LlmMessage('assistant', '开场'), LlmMessage('user', '你好')]),
      ['system:s', 'user:（开始）', 'assistant:开场', 'user:你好'],
    );
  });

  test('连着两条回复中间也补上；正常轮次不动', () {
    expect(
      roles(const [LlmMessage('user', 'a'), LlmMessage('assistant', 'b'), LlmMessage('assistant', 'c')]),
      ['user:a', 'assistant:b', 'user:（继续）', 'assistant:c'],
    );
    expect(
      roles(const [LlmMessage('system', 's'), LlmMessage('user', 'a'), LlmMessage('system', 'x'), LlmMessage('assistant', 'b')]),
      ['system:s', 'user:a', 'system:x', 'assistant:b'],
    );
  });
}
