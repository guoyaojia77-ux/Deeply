import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_tavern/llm/deepseek_source.dart';
import 'package:pocket_tavern/llm/model_source.dart';

void main() {
  test('524 等超时说明可能已扣费、别连点重试', () {
    for (final status in [504, 520, 522, 524]) {
      final e = humanize(status, '');
      expect(e.message, contains('超时'));
      expect(e.fixHint, contains('扣'));
    }
    expect(humanize(503, '').message, isNot(contains('DeepSeek')));
  });

  test('非 DeepSeek 平台的请求体不带 thinking 与 DeepSeek 搜索工具', () {
    final body = buildChatRequest(
      [const LlmMessage('user', '你好')],
      model: 'gemini-3.8-flash',
      effort: 'high',
      webSearch: true,
      platform: 'other',
    );
    expect(body.containsKey('thinking'), isFalse);
    expect(body.containsKey('reasoning_effort'), isFalse);
    expect(body.containsKey('tools'), isFalse);
  });
}
