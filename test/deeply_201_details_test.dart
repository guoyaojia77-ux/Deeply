import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_tavern/agent/card_parser.dart';
import 'package:pocket_tavern/chat/usage_summary.dart';
import 'package:pocket_tavern/data/models.dart';
import 'package:pocket_tavern/llm/deepseek_source.dart';
import 'package:pocket_tavern/llm/key_detect.dart';
import 'package:pocket_tavern/llm/key_profiles.dart';
import 'package:pocket_tavern/llm/model_source.dart';
import 'package:pocket_tavern/llm/providers_table.dart';
import 'package:pocket_tavern/llm/request_usage.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('充值默认随已识别平台或中转站，手填覆盖默认', () async {
    for (final entry in keyPlatforms.entries) {
      final detected = describeKey('fixture', url: entry.value.baseUrl);
      expect(detected.provider, entry.key);
      expect(detected.siteUrl, entry.value.rechargeUrl);
      expect(keyEndpoint(entry.value.rechargeUrl), isNotNull);
    }
    final detected = describeKey(
      'fixture',
      url: 'https://router.example/nested/v1/chat/completions',
    );
    expect(detected.provider, 'compatible');
    expect(detected.siteUrl, 'https://router.example');
    final container = ProviderContainer(
      overrides: [keyProfilesWriterProvider.overrideWithValue((_) async {})],
    );
    addTearDown(container.dispose);
    final store = container.read(keyProfilesProvider.notifier);
    final openai = keyPlatforms['openai']!;
    final imported = await store.importKey((
      key: 'fixture',
      provider: 'openai',
      baseUrl: openai.baseUrl,
      name: openai.name,
      siteUrl: null,
      webCredential: false,
    ));
    expect(imported.profile.siteUrl, openai.rechargeUrl);
    final edited = imported.profile.edit({
      'siteUrl': 'https://billing.example/credits',
    });
    expect(edited.rechargeUri.toString(), 'https://billing.example/credits');
    expect(humanize(402, '').canRecharge, isTrue);
    expect(humanize(403, '{"error":{"message":"余额不足"}}').canRecharge, isTrue);
    expect(
      humanize(429, '{"error":{"message":"rate limit"}}').canRecharge,
      isFalse,
    );
  });

  test('兼容流返回缓存细项和缺少缓存细项的用量', () async {
    const frames =
        'data: {"choices":[],"usage":{"prompt_tokens":100,"prompt_tokens_details":{"cached_tokens":72},'
        '"completion_tokens":12}}\n'
        'data: {"choices":[],"usage":{"prompt_tokens":80,"completion_tokens":9}}\n'
        'data: [DONE]\n';
    final chunks = await parseChatStream(Stream.value(utf8.encode(frames)))
        .toList();
    expect(
      chunks.map((c) => (c.promptTokens, c.cachedTokens, c.completionTokens)),
      [(100, 72, 12), (80, null, 9)],
    );
  });

  test('本轮费用按请求和缓存计，版本切换与旧消息兼容', () async {
    const frame = LlmChunk(
      promptTokens: 10000,
      cachedTokens: 7200,
      completionTokens: 200,
    );
    final source = DeepSeekSource('fixture');
    final peak = DateTime.utc(2026, 12, 2, 2);
    final offPeak = DateTime.utc(2026, 12, 2, 4);
    expect(source.priceFor('deepseek-flash', at: offPeak)?.input, 1.0);
    final collected = <RequestUsage>[];
    await trackUsage(
      Stream.fromIterable([frame, frame, const LlmChunk(content: '答复')]),
      source: source,
      model: 'deepseek-flash',
      startedAt: peak,
      onUsage: collected.add,
    ).drain<void>();
    expect(collected, hasLength(1));
    expect(collected.single.amount, closeTo(.007488, 1e-10));
    expect(collected.single.currency, 'CNY');

    final message = Msg.fromJson({
      'id': 'legacy',
      'role': 'assistant',
      'content': '以前的回答',
    });
    expect(message.usage, isEmpty);
    message.usage.add(collected.single);
    message.newVersion();
    message.usage.add(collected.single);
    final background = RequestUsage.fromChunk(
      frame,
      price: source.priceFor('deepseek-v4-pro', at: peak),
      background: true,
    )!;
    message.usage.add(background);
    message.cur = 0;
    final restored = Msg.fromJson(
      jsonDecode(jsonEncode(message.toJson())) as Map<String, dynamic>,
    );
    final chat = Chat(id: 'chat', messages: [restored]);
    var summary = ChatUsageSummary(chat);
    expect(summary.reply.cachePercent, 72);
    expect(summary.background.input, 10000);
    expect(summary.total.input, 30000);
    expect(summary.latest.estimatedCost, '约 ¥0.040248');
    expect(usageWords(summary.reply.input), '约 1.0 万字');

    final site = DeepSeekSource(
      'fixture',
      base: 'https://site.example/v1',
      repairApiKeyAfter403: () async => null,
    );
    expect(site.priceFor('deepseek-flash'), isNull);
    expect(source.priceFor('unlisted'), isNull);
    final missingCache = RequestUsage.fromChunk(
      const LlmChunk(promptTokens: 950, completionTokens: 130),
      price: source.priceFor('deepseek-flash'),
    )!;
    expect(missingCache.amount, isNull);
    expect(missingCache.output, 130);
    restored.versions.last.usage.add(missingCache);
    summary = ChatUsageSummary(chat);
    expect(summary.latest.estimatedCost, isNull);
    expect(summary.total.estimatedCost, isNull);
    // 缓存没报：命中率写未检测到；价钱算不出就改写字数
    expect(summary.cacheHitText, '--（未检测到）');
    expect(summary.consumedText(showCost: true), startsWith('约 '));
  });

  test('中转站完全没报用量：用量行照样出现，命中和本轮消耗都写未检测到', () {
    final chat = Chat(id: 'relay', messages: [
      Msg(id: 'u', role: 'user', content: '你好'),
      Msg(id: 'a', role: 'assistant', content: '你好呀'),
    ]);
    final summary = ChatUsageSummary(chat);
    expect(summary.hasReply, isTrue);
    expect(summary.cacheHitText, '--（未检测到）');
    expect(summary.consumedText(showCost: true), '--（未检测到）');
    expect(usageWords(null), '--（未检测到）');
    expect(ChatUsageSummary(Chat(id: 'empty')).hasReply, isFalse);
  });

  test('草稿里的多卡操作、错围栏、尾逗号和口头确认可离线判定', () {
    const fence = '\x60\x60\x60';
    final parsed = parseActionCards(
      '${fence}deeply_theme\n{"op":"use","name":"海盐",}\n$fence\n'
      '${fence}json\n{"op":"set","field":"fontSize","value":18}\n$fence\n'
      '${fence}deeply-kb\n{"op":"load"}\n$fence',
    );
    expect(parsed.map((card) => (card.fence, card.op)), [
      ('theme', 'use'),
      ('settings', 'set'),
      ('kb', 'load'),
    ]);
    expect(parsed[0].json?['name'], '海盐');
    expect(parsed[1].json?['value'], 18);
    expect(parsed[2].json?.containsKey('kb'), isFalse);
    expect(isActionConfirmation('可以，导入吧'), isTrue);
    expect(isActionConfirmation('可以先不导入'), isFalse);
    expect(isActionConfirmation('刚才那个插件没装上啊'), isFalse);
  });


}
