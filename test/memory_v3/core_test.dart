import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart';

import 'package:pocket_tavern/data/models.dart';
import 'package:pocket_tavern/kernel/builtin/context_budget.dart';
import 'package:pocket_tavern/kernel/capabilities.dart';
import 'package:pocket_tavern/kernel/memory_api.dart';
import 'package:pocket_tavern/llm/model_source.dart';
import 'package:pocket_tavern/memory/v3/consolidate.dart';
import 'package:pocket_tavern/memory/v3/legacy.dart';
import 'package:pocket_tavern/memory/v3/recall.dart';
import 'package:pocket_tavern/memory/v3/store.dart';

import '../memory_ui/fake_memory.dart';

class RecordingSource implements ModelSource {
  final calls = <String>[];

  @override
  bool get isDemo => false;

  @override
  String get label => 'test';

  @override
  Future<List<String>> listModels() async => ['main', 'site-flash'];

  @override
  Stream<LlmChunk> chat(List<LlmMessage> messages, {
    required String model,
    required String? effort,
    required CancelToken cancel,
    bool webSearch = false,
    List<Map<String, dynamic>> tools = const [],
  }) async* {
    calls.add(model);
    yield LlmChunk(content: '{"episode":"约好去成都","ops":[]}');
  }
}

ConsolidateRequest request({
  String mode = 'ask', ModelSource? source, List<MemoryRecord> related = const [],
}) => ConsolidateRequest(
  chatId: 'one', mode: mode, characterId: 'fox', reason: 'auto',
  messages: const [(id: 'm1', role: 'user', text: '2026年去成都')],
  related: related, profiles: const [], source: source ?? RecordingSource(), provider: 'test', model: 'main',
);

void main() {
  late Database database;
  late SqliteMemoryStore store;
  setUp(() {
    database = sqlite3.openInMemory();
    store = SqliteMemoryStore(database);
  });
  tearDown(() => store.close());

  test('I1 站点超额且整理失败时完整保留未经章节覆盖的原文', () async {
    final failed = parseConsolidation('模型返回失效', request());
    expect(failed.error, isNotNull);
    final plan = await DefaultContextBudget().allocate(const ContextRequest(
      chatId: 'one', mode: 'ask', provider: 'site', totalTokens: 6000, fixedTokens: 100,
      messages: [(id: 'm1', tokens: 4500), (id: 'm2', tokens: 4500)],
      coveredThrough: null, episodes: [], hits: [], profiles: [],
    ));
    expect(plan.rawFrom, 'm1');
    expect(await store.cursor('one'), isNull);
  });

  test('I2 更新创建新版本并保留旧全文', () async {
    final saved = await store.commit([const AddOp(scope: 'user', kind: 'fact', text: '在成都')], origin: 'user');
    final updated = await store.commit([UpdateOp(target: saved.applied.single, text: '搬去杭州')], origin: 'user');
    final history = await store.history(updated.applied.single);
    expect(history.map((r) => (r.text, r.status)), [('搬去杭州', 'active'), ('在成都', 'archived')]);
  });

  test('I3 SQLite 提交出错时章节、卡片和游标一起回滚', () async {
    database.execute("CREATE TRIGGER fail_cursor BEFORE INSERT ON cursors BEGIN SELECT RAISE(ABORT, 'write failed'); END");
    await expectLater(store.commit([
      const AddOp(scope: 'chat:one', kind: 'fact', text: '成都'),
      const EpisodeOp(chatId: 'one', fromMsgId: 'm1', toMsgId: 'm1', text: '到了成都'),
    ], origin: 'auto', chatId: 'one', advanceCursorTo: 'm1'), throwsA(isA<SqliteException>()));
    expect(await store.cursor('one'), isNull);
    expect(await store.records(), isEmpty);
    expect(await store.episodes('one'), isEmpty);
  });

  test('已整理原文改写或恢复时重新验证章节区间', () async {
    final at = DateTime(2026);
    Future<void> index(String text) => store.indexMessages('one', [
      (id: 'm1', role: 'user', text: '首条', at: at),
      (id: 'm2', role: 'assistant', text: text, at: at),
    ]);
    await index('原回答');
    await store.commit([
      const EpisodeOp(chatId: 'one', fromMsgId: 'm1', toMsgId: 'm2', text: '整理原回答'),
    ], origin: 'auto', chatId: 'one', advanceCursorTo: 'm2');
    expect((await store.episodes('one')).length, 1);
    await index('改了回答');
    expect(await store.episodes('one'), isEmpty);
    expect(await store.cursor('one'), isNull);
    expect(database.select('SELECT id FROM episodes').length, 1);
    await index('原回答');
    expect((await store.episodes('one')).length, 1);
  });

  test('I4 坏行隔离后其他卡片可查', () async {
    final saved = await store.commit([const AddOp(scope: 'user', kind: 'fact', text: '成都读研')], origin: 'user');
    database.execute("INSERT INTO records(id,data) VALUES ('bad', '{')");
    expect((await store.records()).single.id, saved.applied.single);
    expect(database.select('SELECT id FROM quarantine').single['id'], 'records:bad');
    expect(database.select("SELECT * FROM records WHERE id='bad'"), isEmpty);
  });

  test('I5 两段对话并发写同一角色的事件，各自保留来源，rp 不写 user', () async {
    const kind = MemKind.event;
    await Future.wait([
      for (final id in ['one', 'two'])
        store.commit([AddOp(scope: 'character:fox', kind: kind, text: '事件 $id',
          sources: [MemSource(chatId: id, msgIds: ['m1'])])], origin: 'auto', chatId: id),
    ]);
    expect((await store.records()).map((record) => record.sources.single.chatId).toSet(), {'one', 'two'});
    final parsed = parseConsolidation(
      '{"episode":"当天剧情","ops":[{"op":"add","scope":"user","kind":"fact","text":"用户事实"}]}',
      request(mode: 'rp'),
    );
    expect(parsed.ops.single, isA<EpisodeOp>());
  });

  test('I6 撤销章节和游标，档案回退以新版本保留历史', () async {
    final first = await store.commit([const ProfileOp(scope: 'user', text: '旧档案', basedOnVersion: 0)], origin: 'user');
    expect(first.undoToken, isNotNull);
    final result = await store.commit([
      const ProfileOp(scope: 'user', text: '新档案', basedOnVersion: 1),
      const EpisodeOp(chatId: 'one', fromMsgId: 'm1', toMsgId: 'm1', text: '一章'),
    ], origin: 'auto', chatId: 'one', advanceCursorTo: 'm1');
    expect(await store.cursor('one'), 'm1');
    expect(await store.undo(result.undoToken!), isTrue);
    expect(await store.cursor('one'), isNull);
    expect(await store.episodes('one'), isEmpty);
    expect((await store.profile('user'))!.text, '旧档案');
    expect((await store.profileHistory('user')).map((p) => p.version), [3, 2, 1]);
  });

  test('撤销只跳过有冲突的版本链，同批独立卡片仍可撤销', () async {
    final result = await store.commit([
      const AddOp(scope: 'user', kind: 'fact', text: '新卡甲'),
      const AddOp(scope: 'user', kind: 'fact', text: '新卡乙'),
    ], origin: 'user');
    await store.commit([UpdateOp(target: result.applied.first, text: '新版甲')], origin: 'user');
    expect(await store.undo(result.undoToken!), isFalse);
    expect((await store.records()).map((r) => r.text), ['新版甲']);
  });

  test('旧备份缺少角色和知识库时，当前对应数据保留', () async {
    await store.saveLibrary(Library(id: 'k', name: '当前库', createdAt: DateTime(2026)));
    await store.commit([
      const AddOp(scope: 'character:fox', kind: 'event', text: '当前角色记录'),
      const ProfileOp(scope: 'user', text: '原档案', basedOnVersion: 0),
    ], origin: 'user');
    store.importLegacy(mapLegacy(null, {'memory.json': jsonEncode([
      {'id': 'me', 'kind': 'me', 'text': '导入的档案'},
    ])}), firstRun: false);
    expect((await store.libraries()).single.id, 'k');
    expect((await store.records(scopes: {'character:fox'})).single.text, '当前角色记录');
    expect((await store.profileHistory('user')).map((p) => p.text), ['导入的档案', '原档案']);
  });

  test('I7 站点沿用所选来源的 flash，自己钥匙沿用自身模型', () async {
    final site = RecordingSource();
    final own = RecordingSource();
    final organizer = ModelMemoryConsolidator(prompt: (key) => key == 'mem_consolidate_input' ? '{messages}' : key);
    expect((await organizer.run(request(source: site), usesSite: true)).error, isNull);
    expect((await organizer.run(request(source: own))).error, isNull);
    expect(site.calls, ['site-flash']);
    expect(own.calls, ['main']);
  });

  test('I8 替换和撤回存储能力会切换到正确的实现', () async {
    final registry = CapabilitiesImpl();
    final fake = SqliteMemoryStore(sqlite3.openInMemory());
    addTearDown(fake.close);
    final base = registry.provide(MemCap.store, store, owner: 'builtin.memory.store', priority: -100);
    final replacement = registry.provide(MemCap.store, fake, owner: 'test.replacement', priority: 1);
    expect(registry.get<MemoryStore>(MemCap.store), same(fake));
    replacement();
    expect(registry.get<MemoryStore>(MemCap.store), same(store));
    base();
    expect(registry.get<MemoryStore>(MemCap.store), isNull);
  });

  test('模型输出容错，逐条拒绝未知种类、越权范围、无效目标和错误引用', () {
    final parsed = parseConsolidation('说明\n\x60\x60\x60json\n'
      '{"episode":"原话：\\"先去成都\\"，后面有 { 设定", "ops":['
      '{"op":"add","scope":"user","kind":"fact","text":"2026 年读研","msgs":["m1"],},'
      '{"op":"add","scope":"user","kind":"profile","text":"错"},'
      '{"op":"add","scope":"character:other","kind":"fact","text":"越权"},'
      '{"op":"update","target":"missing","text":"没看过"},'
      '{"op":"add","scope":"chat:one","kind":"fact","text":"引用错","msgs":["elsewhere"]},'
      '],}\n\x60\x60\x60\n另外 {"episode":"应忽略"}', request());
    expect(parsed.error, isNull);
    expect(parsed.ops.length, 2);
    expect((parsed.ops[1] as AddOp).text, '2026 年读研');
    expect((parsed.ops[1] as AddOp).sources.single.msgIds, ['m1']);
  });

  test('六类旧数据迁移与游标、挂载对账，保留原 prefs', () async {
    SharedPreferences.setMockInitialValues({
      'globalMemoryEntries': jsonEncode([
        {'id': 'global', 'text': '喜欢重庆', 'createdAt': 1},
        {'id': 'me', 'text': '我叫小禾', 'kind': 'me', 'createdAt': 2},
      ]),
      'characterMemoryEntries': jsonEncode({
        'fox': {'items': ['一起散步'], 'summary': '旧版过往', 'updatedAt': 2},
      }),
      'recentChatTopics': jsonEncode([{'chatId': 'one', 'text': '去成都', 'at': 3}]),
      'knowledgeBases': jsonEncode([
        {'id': 'k1', 'name': '资料', 'createdAt': 4, 'entries': [
          {'id': 'e', 'title': '成都', 'content': '四川', 'updatedAt': 4},
        ]},
      ]),
    });
    final prefs = await SharedPreferences.getInstance();
    final tmp = await Directory.systemTemp.createTemp('memory-migrate-');
    addTearDown(() => tmp.delete(recursive: true));
    final chat = Chat.fromJson({
      'id': 'one', 'title': '对话', 'updated': 1, 'memory': ['记得带伞'],
      'summary': '旧章', 'summaryUpTo': 2, 'rememberedThrough': 'm1', 'kbSyncedThrough': 'm2',
      'kbIds': ['k1'], 'messages': [
        {'id': 'm1', 'role': 'user', 'content': '你好'},
        {'id': 'm2', 'role': 'assistant', 'content': '好'},
      ],
    });
    await migrateLegacy(store, tmp, prefs, [chat]);
    await migrateLegacy(store, tmp, prefs, [chat]);
    expect((await store.episodes('one')).single.toMsgId, 'm2');
    expect(await store.cursor('one'), 'm1');
    expect((await store.records(scopes: {'chat:one'})).single.text, '记得带伞');
    expect((await store.records(scopes: {'character:fox'})).length, 2);
    expect((await store.records(scopes: {'user'})).map((r) => r.importance), [1, 0]);
    expect((await store.profile('user'))!.text, '我叫小禾');
    expect((await store.libraries()).single.id, 'k1');
    expect((await store.records(scopes: {'library:k1'})).single.title, '成都');
    expect(await store.chatScopes('one'), {MemScope.library('k1')});
    expect(prefs.containsKey('knowledgeBases'), isTrue);
    expect((await tmp.list().toList()).where((f) => f.path.endsWith('.zip')).length, 1);
  });

  test('FTS 从命中处取片段，并限制作用域', () async {
    await store.commit([
      AddOp(scope: 'chat:one', kind: 'fact', text: '${'前' * 220}成都读研${'后' * 220}'),
      const AddOp(scope: 'chat:two', kind: 'fact', text: '成都读研'),
    ], origin: 'user');
    final hits = await searchMemoryStore(store, const MemoryQuery(text: '成都', scopes: {'chat:one'}));
    expect(hits.single.text, contains('成都'));
    expect(hits.single.text.runes.length, lessThan(170));
  });

  test('恢复坏备份时原库保留', () async {
    await store.commit([const AddOp(scope: 'user', kind: 'fact', text: '保留')], origin: 'user');
    await expectLater(store.restore(utf8.encode('{"version":1,"tables":{"records":{}}}')), throwsA(isA<TypeError>()));
    expect((await store.records()).single.text, '保留');
  });
  test('同一 SQLite 事务保存回执，重复提交不重放，失败不写回执', () async {
    const operations = [AddOp(scope: 'user', kind: 'fact', text: '成都')];
    database.execute("CREATE TRIGGER receipt_failure BEFORE INSERT ON action_receipts BEGIN SELECT RAISE(ABORT, 'io failed'); END");
    await expectLater(store.commit(operations, origin: 'user', receiptKey: 'one', receipt: {'source': 'test'}),
      throwsA(isA<SqliteException>()));
    expect(await store.records(), isEmpty);
    expect(await store.receipt('one'), isNull);
    database.execute('DROP TRIGGER receipt_failure');
    final result = await store.commit(operations, origin: 'user', receiptKey: 'one', receipt: {'source': 'test'});
    expect(await store.receipt('one'), {'source': 'test', 'token': result.undoToken});
    expect((await store.commit(operations, origin: 'user', receiptKey: 'one')).undoToken, result.undoToken);
    expect(await store.records(), hasLength(1));
    expect(await store.undo(result.undoToken!), isTrue);
    expect(await store.receipt('one'), isNull);
  });

  test('隔离条目保留原始行和错误，可单条删除', () async {
    database.execute("INSERT INTO records(id,data) VALUES (?,?)", ["bad", "{broken"]);
    expect(await store.records(), isEmpty);
    final row = (await store.quarantined()).single;
    expect(row.id, 'bad');
    expect(row.raw, '{broken');
    expect(row.error, isNotEmpty);
    await store.dropQuarantined(row.table, row.id);
    expect(await store.quarantined(), isEmpty);
  });
  test('内置召回能用替代存储检索原文', () async {
    final external = FakeMemoryStore();
    addTearDown(external.dispose);
    await external.indexMessages('one', [(id: 'm1', role: 'user', text: '看戏', at: DateTime.utc(2026))]);
    await external.indexMessages('two', [(id: 'm2', role: 'user', text: '看戏', at: DateTime.utc(2026))]);
    final hits = await searchMemoryStore(external, const MemoryQuery(text: '看戏', scopes: {'chat:one'}, layers: {'message'}));
    expect(hits.single.chatId, 'one');
    expect(hits.single.msgId, 'm1');
  });
}

