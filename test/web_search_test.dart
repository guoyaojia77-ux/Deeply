import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_tavern/core/settings.dart';
import 'package:pocket_tavern/data/models.dart';
import 'package:pocket_tavern/llm/deepseek_source.dart';
import 'package:pocket_tavern/llm/model_catalog.dart';
import 'package:pocket_tavern/llm/model_source.dart';
import 'package:pocket_tavern/llm/web_search.dart';
import 'package:pocket_tavern/prompts/ask_prompt.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _page = {'url': 'https://example.com/post', 'title': '文章', 'published_at': '2026-01-02'};
const _source = {'type': 'url', 'url': 'https://example.com/news', 'title': '消息', 'site_name': 'Example News'};
const _linkAction = {'type': 'read_link', 'url': 'https://example.com/post'};
const _searchAction = {
  'type': 'search',
  'queries': ['作者背景', '作者任职'],
};
const _read = {
  'index': 0,
  'id': 'srvtoolu_rl_00_3f2a...',
  'type': 'deepseek_read_url',
  'kind': 'read_link',
  'action': _linkAction,
  'status': 'completed',
  'page': _page,
};
const _search = {
  'index': 0,
  'id': 'srvtoolu_s_01_9c41...',
  'type': 'deepseek_web_search',
  'kind': 'search',
  'action': _searchAction,
  'status': 'completed',
  'sources': [_source, _source, _page],
};
const _steps = [
  {
    'index': 0,
    'reasoning_content': '',
    'calls': [
      {..._read, 'signature': 'q3J0b1RmZ1c4cE1x...'},
    ],
  },
  {
    'index': 1,
    'reasoning_content': '读完了，再查一下作者背景……',
    'calls': [_search],
  },
];
const _annotations = [
  {
    'type': 'url_citation',
    'url_citation': {'url': 'https://example.com/post', 'title': '文章', 'start_index': 0, 'end_index': 10},
  },
];

Map<String, dynamic> _event(String type, int step, [Map<String, dynamic>? call]) => {
  'delta': {},
  'server_tool_event': {'type': type, 'step': step, 'call': ?call},
};

// 按 web_tools.md 的 Chat Completions 示例，把工具调用和最终注解包装成 SSE。
Stream<LlmChunk> _stream(List<Map<String, dynamic>> choices) {
  final data = [
    for (final choice in choices)
      'data: ${jsonEncode({
        'choices': [choice],
      })}\r\n\r\n',
    'data: {"choices":[],"usage":{}}\r\n\r\n',
    'data: [DONE]\r\n\r\n',
  ].join();
  return parseChatStream(Stream.fromIterable(utf8.encode(data).map((byte) => [byte])));
}

void main() {
  _todayTests();
  test('按 choice 读取工具事件，收下最终 delta 的完整调用与注解', () async {
    final chunks = await _stream([
      _event('step_reasoning_done', 0),
      _event('call_started', 0, {'index': 0, 'action': _linkAction}),
      _event('call_completed', 0, _read),
      {
        'delta': {'reasoning_content': '读完了，再查一下作者背景……'},
      },
      _event('step_reasoning_done', 1),
      _event('call_started', 1, {'index': 0, 'action': _searchAction}),
      _event('call_completed', 1, _search),
      {
        'delta': {'content': '这篇文章主要讲……。作者此前在……任职。'},
      },
      {
        'finish_reason': 'stop',
        'delta': {'server_tool_calls': _steps, 'annotations': _annotations},
      },
    ]).toList();

    final progress = WebSearchProgress();
    final events = chunks.map((chunk) => chunk.webToolEvent).whereType<WebToolEvent>().toList();
    expect(events, hasLength(4));
    progress.apply(events[0]);
    expect(progress.query, 'https://example.com/post');
    progress.apply(events[1]);
    expect(progress.query, isNull);
    expect(progress.sources.searched, isFalse);
    expect(progress.sources.items.single.title, '文章');
    progress.apply(events[2]);
    expect(progress.query, '作者背景');
    progress.apply(events[3]);
    expect(progress.query, isNull);
    expect(progress.sources.searched, isTrue);
    expect(progress.sources.items, hasLength(2));
    expect(chunks.map((c) => c.reasoning).join(), '读完了，再查一下作者背景……');
    expect(chunks.map((c) => c.content).join(), '这篇文章主要讲……。作者此前在……任职。');
    expect(chunks.last.serverToolCalls, _steps);
    expect(chunks.last.annotations, _annotations);
  });

  test('审核拒答保留最终工具记录，并抛出聊天页使用的错误', () async {
    await expectLater(
      _stream([
        {
          'finish_reason': 'content_filter',
          'delta': {'server_tool_calls': _steps},
        },
      ]),
      emitsInOrder([
        isA<LlmChunk>().having((chunk) => chunk.serverToolCalls, '工具记录', _steps),
        emitsError(isA<ContentFilteredError>().having((e) => e.message, '提示', '这个问题没法回答')),
        emitsDone,
      ]),
    );
  });

  test('只有开启联网且实际模型为 Flash 时声明工具，思考设置沿用原值', () {
    Map<String, dynamic> request(String model, {bool search = true, String? effort}) =>
        buildChatRequest(const [LlmMessage('user', '查一下')], model: model, effort: effort, webSearch: search);

    final flash = request('deepseek-flash');
    expect(flash['tools'], [
      {'type': 'deepseek_web_search', 'name': 'deepseek_web_search'},
      {'type': 'deepseek_read_url', 'name': 'deepseek_read_url'},
    ]);
    expect(flash, isNot(contains('web_search_options')));
    expect(flash['thinking'], {'type': 'disabled'});
    expect(flash, isNot(contains('reasoning_effort')));
    final alias = request('deepseek-v4.1-flash', effort: 'high');
    expect(alias['tools'], flash['tools']);
    expect(alias['thinking'], {'type': 'enabled'});
    expect(alias['reasoning_effort'], 'high');
    expect(request('deepseek-flash', search: false), isNot(contains('tools')));
    expect(request('deepseek-v4-pro'), isNot(contains('tools')));
    expect(request('some-other-flash'), isNot(contains('tools')));
    expect(request(resolveModel('deepseek-flash', ['deepseek-v4-pro'])), isNot(contains('tools')));
    expect(request(resolveModel('deepseek-v4-pro', ['deepseek-flash']))['tools'], flash['tools']);
  });

  test('旧消息可读，保存后按选中的版本原样回传工具记录', () {
    final legacy = Msg.fromJson({'id': 'old', 'role': 'assistant', 'content': '旧回答'});
    expect(legacy.serverToolCalls, isNull);
    expect(legacy.toJson(), isNot(contains('server_tool_calls')));

    final reply = Msg(
      id: 'reply',
      role: 'assistant',
      content: '文章摘要',
      serverToolCalls: _steps,
      annotations: _annotations,
    );
    final single = Msg.fromJson(jsonDecode(jsonEncode(reply.toJson())) as Map<String, dynamic>);
    expect(single.serverToolCalls, _steps);
    expect(single.annotations, _annotations);

    reply.newVersion();
    reply.content = '另一种回答';
    final saved = Msg.fromJson(jsonDecode(jsonEncode(reply.toJson())) as Map<String, dynamic>);
    expect(saved.serverToolCalls, isNull);
    saved.cur = 0;
    final prompt = buildAskMessages([
      const LlmMessage('user', '总结这个网页'),
      saved.toPromptMessage(),
      const LlmMessage('user', '引用第一句话'),
    ]);
    final next = buildChatRequest(prompt, model: 'deepseek-flash', effort: null);
    expect(next, isNot(contains('tools')));
    expect((next['messages'] as List)[2], {'role': 'assistant', 'content': '文章摘要', 'server_tool_calls': _steps});
  });

  test('来源跨搜索和阅读按 URL 去重，保留顺序并回退到域名', () {
    final sources = WebSources.fromSteps(_steps);
    expect(sources.searched, isTrue);
    expect(sources.items.map((s) => s.url.toString()), ['https://example.com/post', 'https://example.com/news']);
    expect(sources.items.map((s) => s.site), ['example.com', 'Example News']);
    final readOnly = WebSources.fromSteps([_steps.first, _steps.first]);
    expect(readOnly.searched, isFalse);
    expect(readOnly.items, hasLength(1));
  });

  test('联网默认关闭，开关跨设置重载保留', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    ProviderContainer load() => ProviderContainer(overrides: [prefsProvider.overrideWithValue(prefs)]);
    final initial = load();
    addTearDown(initial.dispose);
    expect(initial.read(settingsProvider).webSearch, isFalse);
    initial.read(settingsProvider.notifier).setWebSearch(true);
    final reopened = load();
    addTearDown(reopened.dispose);
    expect(reopened.read(settingsProvider).webSearch, isTrue);
    reopened.read(settingsProvider.notifier).setWebSearch(false);
    expect(load().read(settingsProvider).webSearch, isFalse);
  });
}

void _todayTests() {
  test('联网日期放到末轮，系统消息仍然相同', () {
    final day = DateTime(2026, 11, 23);
    final out = withToday([const LlmMessage('system', '规则'), const LlmMessage('user', '今天的新闻')], day);
    expect(out.first.content, '规则');
    expect(out.last.content, contains('今天是 2026 年 11 月 23 日，星期一。'));
    expect(out.last.content, endsWith('今天的新闻'));
    final bare = withToday([const LlmMessage('user', 'hi')], day);
    expect(bare.first.role, 'user');
    expect(bare, hasLength(1));
    expect(bare.single.content, contains('<场外补充>'));
  });
}
