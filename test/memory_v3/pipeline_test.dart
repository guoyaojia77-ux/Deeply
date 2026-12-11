import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart';

import 'package:pocket_tavern/core/settings.dart';
import 'package:pocket_tavern/data/chat_store.dart';
import 'package:pocket_tavern/data/models.dart';
import 'package:pocket_tavern/kernel/api.dart';
import 'package:pocket_tavern/kernel/builtin/common.dart';
import 'package:pocket_tavern/kernel/builtin/context_budget.dart';
import 'package:pocket_tavern/kernel/builtin/memory_compat.dart';
import 'package:pocket_tavern/kernel/builtin/memory_consolidate.dart';
import 'package:pocket_tavern/kernel/builtin/memory_pipeline.dart';
import 'package:pocket_tavern/kernel/builtin/memory_recall.dart';
import 'package:pocket_tavern/kernel/builtin/memory_store.dart';
import 'package:pocket_tavern/kernel/kernel.dart';
import 'package:pocket_tavern/llm/model_source.dart';
import 'package:pocket_tavern/llm/providers.dart';
import 'package:pocket_tavern/memory/v3/store.dart';

class TestSite implements LlmProvider {
  @override
  String get id => 'site';

  @override
  String get name => '测试站点';

  @override
  String get owner => 'test.site';

  @override
  Future<List<String>> models() async => ['test'];

  @override
  Stream<LlmChunk> chat(RequestDraft request, {required List<LlmMessage> messages, required CancelToken cancel}) =>
      const Stream.empty();
}

class FakeConsolidator extends MemoryConsolidator {
  FakeConsolidator(this.respond);
  final ConsolidateResult Function(ConsolidateRequest) respond;
  final requests = <ConsolidateRequest>[];
  int calls = 0;
  String? source;

  @override
  Future<ConsolidateResult> consolidate(ConsolidateRequest request) async {
    calls++;
    source = request.source.label;
    requests.add(request);
    return respond(request);
  }
}

void main() {
  late ProviderContainer container;
  late SqliteMemoryStore memory;
  late Chat chat;
  late KernelImpl kernel;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    chat = Chat(id: 'c1', title: '站点对话', model: 'test', messages: [
      Msg(id: 'u1', role: 'user', content: '前' * 3500),
      Msg(id: 'a1', role: 'assistant', content: '后' * 3500),
    ]);
    memory = SqliteMemoryStore(sqlite3.openInMemory());
    container = ProviderContainer(overrides: [
      prefsProvider.overrideWithValue(prefs),
      usesSiteProvider.overrideWithValue(true),
      initialChatsProvider.overrideWithValue([chat]),
      nativeMemoryStoreProvider.overrideWith((_) async => memory),
    ]);
    kernel = container.read(Provider((ref) {
      final k = KernelImpl(prefs: prefs);
      ref.onDispose(k.dispose);
      k.register(MemoryStorePlugin(ref));
      k.register(memoryConsolidatePlugin());
      k.register(memoryPipelinePlugin(ref));
      k.register(memoryRecallPlugin());
      k.register(contextBudgetPlugin());
      k.register(memoryCompatPlugin());
      k.caps.contribute(CapKey.llmProviders, TestSite(), owner: 'test.site');
      return k;
    }));
    await container.read(nativeMemoryStoreProvider.future);
    await Future<void>.delayed(Duration.zero);
  });

  tearDown(() {
    container.dispose();
    memory.close();
  });

  RequestDraft draft() => RequestDraft(chatId: chat.id, mode: chat.mode, provider: 'site', model: chat.model,
    messages: chat.messages.map((msg) => msg.toPromptMessage()).toList());

  test('站点同步整理失败后可见降级，原文文件仍完整', () async {
    final failure = FakeConsolidator((_) => const ConsolidateResult(ops: [], error: '站点暂时不可用'));
    kernel.caps.provide(MemCap.consolidate, failure, owner: 'test.organizer', priority: 1);
    final reported = <Object?>[];
    kernel.events.on(MemEv.consolidateFailed, (event) => reported.add(event), owner: 'test.listener');
    kernel.events.on(MemEv.allocate, (_) => {
      'plan': const ContextPlan(rawFrom: 'a1', hitIds: [], episodeIds: [], profileScopes: []).toJson(),
    }, owner: 'test.budget');
    final request = draft();
    final pipeline = kernel.caps.get<ChatMemoryPipeline>(memoryPipelineKey)!;
    await pipeline.prepare(request, chat, chat.messages.length, includeKnowledge: true);
    expect(failure.calls, 1);
    expect(failure.source, '测试站点');
    expect(await memory.cursor(chat.id), isNull);
    expect(request.messages.map((m) => m.content), [chat.messages.last.content]);
    expect(chat.messages, hasLength(2));
    expect(container.read(memoryDegradationProvider(chat.id)), 1);
    expect(reported, [containsPair('error', contains('站点暂时不可用'))]);
  });

  test('停用每个内置记忆插件后请求仍可组装，第三方整理器可接管', () async {
    final fake = FakeConsolidator((request) => ConsolidateResult(ops: [
      EpisodeOp(chatId: chat.id, fromMsgId: request.messages.first.id, toMsgId: request.messages.last.id,
        text: '一章', model: request.model),
    ]));
    for (final id in ['builtin.memory.store', 'builtin.memory.consolidate', 'builtin.memory.recall',
        'builtin.context.budget', 'builtin.memory.pipeline', 'builtin.memory.compat']) {
      await kernel.setEnabled(id, false);
      final request = draft();
      await kernel.caps.get<ChatMemoryPipeline>(memoryPipelineKey)
          ?.prepare(request, chat, chat.messages.length, includeKnowledge: true);
      expect(request.messages, isNotEmpty, reason: id);
      await kernel.setEnabled(id, true);
    }
    await kernel.setEnabled('builtin.memory.consolidate', false);
    final dispose = kernel.caps.provide(MemCap.consolidate, fake, owner: 'test.organizer', priority: 1);
    await kernel.caps.get<ChatMemoryPipeline>(memoryPipelineKey)!
        .prepare(draft(), chat, chat.messages.length, includeKnowledge: true);
    expect(fake.calls, 2);
    expect(fake.requests.map((r) => r.provider), ['site', 'site']);
    expect(fake.requests.expand((r) => r.messages).map((m) => m.text), chat.messages.map((m) => m.content));
    expect((await memory.episodes(chat.id)).map((e) => (e.fromMsgId, e.toMsgId, e.model)),
      [('u1', 'u1', 'test'), ('a1', 'a1', 'test')]);
    expect(await memory.cursor(chat.id), 'a1');
    dispose();
    expect(kernel.caps.get<MemoryConsolidator>(MemCap.consolidate), isNull);
  });
  test('后续批失败保留前批章节，重试从已提交游标继续', () async {
    var refuse = true;
    final fake = FakeConsolidator((request) {
      final id = request.messages.single.id;
      if (id == 'a1' && refuse) return const ConsolidateResult(ops: [], error: '第二段失败');
      return ConsolidateResult(ops: [EpisodeOp(chatId: chat.id, fromMsgId: id, toMsgId: id, text: '一章')]);
    });
    kernel.caps.provide(MemCap.consolidate, fake, owner: 'test.organizer', priority: 1);
    final pipeline = kernel.caps.get<ChatMemoryPipeline>(memoryPipelineKey)!;
    await pipeline.prepare(draft(), chat, chat.messages.length, includeKnowledge: true);
    expect(await memory.cursor(chat.id), 'u1');
    expect((await memory.episodes(chat.id)).map((e) => e.fromMsgId), ['u1']);
    refuse = false;
    expect(await pipeline.organize(chat), isTrue);
    expect(await memory.cursor(chat.id), 'a1');
    expect(fake.requests.map((r) => r.messages.single.id), ['u1', 'a1', 'a1']);
  });

  test('活跃卡超过注入预算时给整理器同范围全文并保留合并历史', () async {
    for (var i = 0; i < 10; i++) {
      await memory.commit([AddOp(scope: 'chat:c1', kind: 'fact', text: '散步' * 170)], origin: 'user');
    }
    final fake = FakeConsolidator((request) {
      final id = request.messages.single.id;
      return ConsolidateResult(ops: [
        EpisodeOp(chatId: chat.id, fromMsgId: id, toMsgId: id, text: '一章'),
        if (request.related.length > 1) MergeOp(targets: request.related.map((r) => r.id).toList(),
          text: '喜欢散步', kind: 'fact'),
      ]);
    });
    kernel.caps.provide(MemCap.consolidate, fake, owner: 'test.organizer', priority: 1);
    final pipeline = kernel.caps.get<ChatMemoryPipeline>(memoryPipelineKey)!;
    await pipeline.prepare(draft(), chat, chat.messages.length, includeKnowledge: true);
    expect(fake.requests.first.related, hasLength(10));
    expect((await memory.records(scopes: {'chat:c1'})).single.text, '喜欢散步');
    expect(await memory.records(scopes: {'chat:c1'}, status: 'archived'), hasLength(10));
  });
}

