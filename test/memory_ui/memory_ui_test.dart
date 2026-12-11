import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pocket_tavern/chat/chat_controller.dart';
import 'package:pocket_tavern/chat/jump.dart';
import 'package:pocket_tavern/core/settings.dart';
import 'package:pocket_tavern/core/tokens.dart';
import 'package:pocket_tavern/data/characters.dart';
import 'package:pocket_tavern/data/chat_store.dart';
import 'package:pocket_tavern/data/models.dart';
import 'package:pocket_tavern/kernel/api.dart';
import 'package:pocket_tavern/kernel/builtin/common.dart';
import 'package:pocket_tavern/kernel/builtin/memory_ui.dart';
import 'package:pocket_tavern/kernel/kernel.dart';
import 'package:pocket_tavern/kernel/slots.dart';
import 'package:pocket_tavern/llm/demo_source.dart';
import 'package:pocket_tavern/llm/providers.dart';
import 'package:pocket_tavern/memory/ui/entry.dart';
import 'package:pocket_tavern/memory/ui/memory_helpers.dart';
import 'package:pocket_tavern/memory/ui/profile_diff.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_memory.dart';

class _MemChatFile extends ChatFile {
  _MemChatFile() : super(Directory('.'), File('unused'));
  @override
  Future<void> write(Chat chat) async {}
  @override
  Future<void> delete(String id) async {}
}

class _MemCharFile extends CharacterFile {
  _MemCharFile() : super(Directory('.'));
  @override
  Future<void> save(CharacterBook b) async {}
}

class _TestHarness {
  _TestHarness({
    required this.container,
    required this.kernel,
    this.store,
    this.recall,
    this.consolidator,
  });

  final ProviderContainer container;
  final KernelImpl kernel;
  final FakeMemoryStore? store;
  final FakeMemoryRecall? recall;
  final FakeMemoryConsolidator? consolidator;

  void dispose() {
    store?.dispose();
    kernel.dispose();
    container.dispose();
  }
}

Future<_TestHarness> _createHarness({
  List<Character>? characters,
  List<Chat> chats = const [],
  bool provideStore = true,
  bool provideRecall = true,
  Future<ConsolidateResult> Function(ConsolidateRequest req)? onConsolidate,
  List<({String chatId, String msgId, String scope, String text})> indexedMessages = const [],
}) async {
  SharedPreferences.setMockInitialValues({'motion': false, 'petOn': false, 'promoSeen': true});
  final prefs = await SharedPreferences.getInstance();
  final slots = SlotRegistry();
  final styles = StyleSheet();
  final kernel = KernelImpl(prefs: prefs, slots: slots, styles: styles);
  final store = provideStore ? FakeMemoryStore(eventBus: kernel.events) : null;
  final recall = (provideStore && provideRecall) ? FakeMemoryRecall(store!, messages: indexedMessages) : null;
  final consolidator = onConsolidate == null ? null : FakeMemoryConsolidator(onConsolidate);

  if (store != null) kernel.caps.provide<MemoryStore>(MemCap.store, store, owner: 'test.store');
  if (recall != null) kernel.caps.provide<MemoryRecall>(MemCap.recall, recall, owner: 'test.recall');
  final pipeline = consolidator == null ? null : FakeChatMemoryPipeline(DemoSource());
  if (consolidator != null) {
    kernel.caps.provide<MemoryConsolidator>(MemCap.consolidate, consolidator, owner: 'test.consolidate');
    kernel.caps.provide<ChatMemoryPipeline>(memoryPipelineKey, pipeline!, owner: 'test.pipeline');
  }

  final book = CharacterBook(
    characters: characters ??
        [
          Character(id: 'c-xiaohe', name: '小禾', kind: 'rp'),
          Character(id: 'companion-default', name: '小满', kind: 'companion'),
        ],
    personas: const [],
  );

  final container = ProviderContainer(
    overrides: [
      prefsProvider.overrideWithValue(prefs),
      slotsProvider.overrideWithValue(slots),
      stylesProvider.overrideWithValue(styles),
      kernelProvider.overrideWithValue(kernel),
      initialBookProvider.overrideWithValue(book),
      initialChatsProvider.overrideWithValue(chats),
      chatFileProvider.overrideWithValue(_MemChatFile()),
      characterFileProvider.overrideWithValue(_MemCharFile()),
      modelSourceProvider.overrideWithValue(DemoSource()),
    ],
  );

  kernel.register(memoryUiPlugin());
  return _TestHarness(
    container: container,
    kernel: kernel,
    store: store,
    recall: recall,
    consolidator: consolidator,
  );
}

Widget _app(_TestHarness h, Widget home) => UncontrolledProviderScope(
  container: h.container,
  child: MaterialApp(
    theme: buildTheme(Tok.light, 16),
    home: home,
  ),
);

void _assertNoForbiddenJargon(WidgetTester tester) {
  final forbidden = ['token', 'rag', '向量', '作用域'];
  final texts = tester.widgetList<Text>(find.byType(Text));
  for (final w in texts) {
    final s = (w.data ?? '').toLowerCase();
    for (final word in forbidden) {
      expect(s.contains(word), isFalse, reason: '界面文案不应出现术语 "$word"，实际文本：${w.data}');
    }
  }
}

void main() {
  group('纯逻辑单元测试', () {
    test('diffParagraphs 逐段标注新增、删去与保留', () {
      final chunks = diffParagraphs(
        '叫小禾，在成都读研\n喜欢喝手冲咖啡\n养了一只橘猫',
        '叫小禾，在成都读研\n搬到了杭州工作\n养了一只橘猫\n周末常去西湖跑步',
      );
      expect(chunks, [
        const DiffChunk(DiffKind.unchanged, '叫小禾，在成都读研'),
        const DiffChunk(DiffKind.removed, '喜欢喝手冲咖啡'),
        const DiffChunk(DiffKind.added, '搬到了杭州工作'),
        const DiffChunk(DiffKind.unchanged, '养了一只橘猫'),
        const DiffChunk(DiffKind.added, '周末常去西湖跑步'),
      ]);
    });

    test('parseImportedEntries 按 Markdown 标题与空行拆条', () {
      final byHeading = parseImportedEntries('# 学院\n位于雪山脚下\n## 禁令\n夜里不能出门');
      expect(byHeading.length, 2);
      expect(byHeading[0].title, '学院');
      expect(byHeading[0].text, '位于雪山脚下');
      expect(byHeading[1].title, '禁令');
      expect(byHeading[1].text, '夜里不能出门');

      final byParagraph = parseImportedEntries('第一段设定\n\n第二段设定', fallbackTitle: '设定');
      expect(byParagraph.length, 2);
      expect(byParagraph[0].title, '设定 1');
      expect(byParagraph[1].title, '设定 2');
    });

    test('scopeLabel 全程大白话', () {
      final chars = [Character(id: 'c1', name: '小禾')];
      final libs = [Library(id: 'l1', name: '世界观', createdAt: DateTime(2026))];
      expect(scopeLabel(MemScope.user, characters: chars), '关于你');
      expect(scopeLabel(MemScope.character('c1'), characters: chars), '和 小禾 的');
      expect(scopeLabel(MemScope.chat('chat1'), currentChatId: 'chat1'), '这段对话');
      expect(scopeLabel(MemScope.library('l1'), libraries: libs), '知识库 · 世界观');
    });
  });

  group('记忆中心界面', () {
    testWidgets('四个标签空状态均有说明文案，且不出现禁用术语', (tester) async {
      final h = await _createHarness();
      addTearDown(h.dispose);

      await tester.pumpWidget(
        _app(
          h,
          Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: ElevatedButton(
                  onPressed: () => openMemoryCenter(context),
                  child: const Text('打开记忆中心'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开记忆中心'));
      await tester.pumpAndSettle();

      // 档案空状态
      expect(find.text('记忆中心'), findsOneWidget);
      expect(find.textContaining('自动沉淀「关于你」和每个角色的档案'), findsOneWidget);
      _assertNoForbiddenJargon(tester);

      // 记忆卡空状态
      await tester.tap(find.text('记忆卡'));
      await tester.pumpAndSettle();
      expect(find.textContaining('整理成记忆卡放在这里'), findsOneWidget);
      _assertNoForbiddenJargon(tester);

      // 章节空状态
      await tester.tap(find.text('章节'));
      await tester.pumpAndSettle();
      expect(find.textContaining('按时间整理成一章一章的摘要'), findsOneWidget);
      _assertNoForbiddenJargon(tester);

      // 知识库空状态
      await tester.tap(find.text('知识库'));
      await tester.pumpAndSettle();
      expect(find.textContaining('放进知识库，聊天时会自动查着用'), findsOneWidget);
      _assertNoForbiddenJargon(tester);
    });

    testWidgets('档案编辑（ProfileOp origin=user）、历史版本恢复与撤销', (tester) async {
      final h = await _createHarness();
      addTearDown(h.dispose);
      h.store!.seedProfile(
        Profile(scope: MemScope.user, text: '第一版：喜欢喝美式', version: 1, updatedAt: DateTime(2026, 12, 1), origin: 'auto'),
      );

      await tester.pumpWidget(
        _app(
          h,
          Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () => openMemoryCenter(context, tab: 'profile'),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();

      // 打开「关于你」档案编辑
      await tester.tap(find.text('第一版：喜欢喝美式'));
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField).last, '第二版：改喝乌龙茶了');
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存档案'));
      await tester.pumpAndSettle();

      final latest = await h.store!.profile(MemScope.user);
      expect(latest?.version, 2);
      expect(latest?.text, '第二版：改喝乌龙茶了');
      expect(latest?.origin, 'user');
      expect(h.store!.commitLog.last.ops.single, isA<ProfileOp>());

      // 点撤销 toast 回到第 1 版
      expect(find.text('撤销'), findsOneWidget);
      await tester.tap(find.text('撤销'));
      await tester.pumpAndSettle();
      expect((await h.store!.profile(MemScope.user))?.version, 1);

      // 再次编辑成 v2，然后从历史版本恢复 v1
      await tester.tap(find.text('第一版：喜欢喝美式'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, '新版本内容');
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存档案'));
      await tester.pumpAndSettle();

      // 回到编辑页 → 打开历史版本 → 选第 1 版 → 恢复
      await tester.tap(find.text('新版本内容'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('历史版本'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('第 1 版'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('恢复为这一版'));
      await tester.pumpAndSettle();

      final restored = await h.store!.profile(MemScope.user);
      expect(restored?.version, 3);
      expect(restored?.text, '第一版：喜欢喝美式');
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('记忆卡：编辑、置顶、看历史版本、归档、撤销与点来源跳回原文', (tester) async {
      final chat = Chat(
        id: 'chat-1',
        title: '成都之行',
        mode: 'rp',
        characterId: 'c-xiaohe',
        messages: [
          Msg(id: 'm1', role: 'user', content: '我其实住在成都'),
          Msg(id: 'm2', role: 'assistant', content: '记下来啦'),
        ],
      );
      final h = await _createHarness(chats: [chat]);
      addTearDown(h.dispose);

      h.store!.seedRecord(
        MemoryRecord(
          id: 'r1',
          scope: MemScope.user,
          kind: MemKind.fact,
          text: '住在成都',
          sources: const [MemSource(chatId: 'chat-1', msgIds: ['m1'])],
          createdAt: DateTime(2026, 12, 1),
          origin: 'auto',
        ),
      );

      await tester.pumpWidget(
        _app(
          h,
          Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () => openMemoryCenter(context, tab: 'records'),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      expect(find.text('住在成都'), findsOneWidget);

      // 点开详情 → 编辑内容（commit UpdateOp, origin=user）
      await tester.tap(find.text('住在成都'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('编辑内容'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, '搬到了杭州');
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();

      expect(h.store!.commitLog.last.origin, 'user');
      expect(h.store!.commitLog.last.ops.single, isA<UpdateOp>());
      expect(find.text('搬到了杭州'), findsOneWidget);

      // 再次打开详情 → 查看历史版本（能看到旧版本「住在成都」）
      await tester.tap(find.text('搬到了杭州'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('历史版本'));
      await tester.pumpAndSettle();
      expect(find.text('住在成都'), findsOneWidget);
      await tester.tap(find.byIcon(Icons.close_rounded).last);
      await tester.pumpAndSettle();

      // 置顶 → 提交 UpdateOp(pinned: true, origin: user)，再取消置顶 → UpdateOp(pinned: false, origin: user)
      await tester.tap(find.text('置顶这条记忆'));
      await tester.pumpAndSettle();
      expect(find.text('取消置顶'), findsOneWidget);
      final pinCommit = h.store!.commitLog.last;
      expect(pinCommit.origin, 'user');
      expect((pinCommit.ops.single as UpdateOp).pinned, isTrue);
      expect((await h.store!.records(scopes: {MemScope.user})).single.pinned, isTrue);

      await tester.tap(find.text('取消置顶'));
      await tester.pumpAndSettle();
      expect(find.text('置顶这条记忆'), findsOneWidget);
      final unpinCommit = h.store!.commitLog.last;
      expect(unpinCommit.origin, 'user');
      expect((unpinCommit.ops.single as UpdateOp).pinned, isFalse);
      expect((await h.store!.records(scopes: {MemScope.user})).single.pinned, isFalse);

      // 连点两下归档 → 撤销
      await tester.drag(find.byType(ListView).last, const Offset(0, -300));
      await tester.pumpAndSettle();
      await tester.tap(find.text('归档这条记忆'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('再点一次归档'));
      await tester.pumpAndSettle();
      expect(h.store!.commitLog.last.ops.single, isA<ArchiveOp>());

      await tester.tap(find.text('撤销'));
      await tester.pumpAndSettle();
      expect(find.text('搬到了杭州'), findsOneWidget);

      // 点来源跳回原文
      await tester.tap(find.text('搬到了杭州'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('点这里回到原文位置'));
      await tester.pumpAndSettle();

      expect(h.container.read(currentChatProvider), 'chat-1');
      expect(h.container.read(jumpTargetProvider), 'm1');
      expect(find.text('记忆中心'), findsNothing);
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('顶部搜索走 MemoryRecall，点原文命中可跳回对话定位消息', (tester) async {
      final chat = Chat(
        id: 'chat-2',
        title: '古琴夜话',
        mode: 'rp',
        characterId: 'c-xiaohe',
        messages: [
          Msg(id: 'm10', role: 'user', content: '那把古琴夜里自己响了'),
        ],
      );
      final h = await _createHarness(
        chats: [chat],
        indexedMessages: const [
          (chatId: 'chat-2', msgId: 'm10', scope: 'chat:chat-2', text: '那把古琴夜里自己响了'),
        ],
      );
      addTearDown(h.dispose);

      h.store!.seedRecord(
        MemoryRecord(
          id: 'r-qin',
          scope: MemScope.character('c-xiaohe'),
          kind: MemKind.event,
          text: '琴坊里有一张会自己响的古琴',
          createdAt: DateTime(2026, 12, 2),
          origin: 'auto',
        ),
      );

      await tester.pumpWidget(
        _app(
          h,
          Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () => openMemoryCenter(context),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField).first, '古琴');
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pumpAndSettle();

      expect(h.recall!.queries, isNotEmpty);
      expect(h.recall!.queries.last.text, '古琴');
      expect(find.text('琴坊里有一张会自己响的古琴'), findsOneWidget);
      expect(find.text('那把古琴夜里自己响了'), findsOneWidget);

      await tester.tap(find.text('那把古琴夜里自己响了'));
      await tester.pumpAndSettle();
      expect(h.container.read(currentChatProvider), 'chat-2');
      expect(h.container.read(jumpTargetProvider), 'm10');
    });

    testWidgets('章节标签查看摘要并回到这段原文', (tester) async {
      final chat = Chat(
        id: 'chat-ep',
        title: '雨夜初见',
        mode: 'rp',
        characterId: 'c-xiaohe',
        messages: [
          Msg(id: 'm1', role: 'user', content: '外面下大雨了'),
          Msg(id: 'm2', role: 'assistant', content: '先进来躲雨吧'),
        ],
      );
      final h = await _createHarness(chats: [chat]);
      addTearDown(h.dispose);

      h.store!.seedEpisode(
        Episode(
          id: 'ep1',
          chatId: 'chat-ep',
          fromMsgId: 'm1',
          toMsgId: 'm2',
          text: '两人在雨夜的琴坊初次相遇。',
          createdAt: DateTime(2026, 12, 3),
        ),
      );

      await tester.pumpWidget(
        _app(
          h,
          Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () => openMemoryCenter(context, tab: 'episodes'),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      expect(find.text('第 1 章'), findsOneWidget);
      expect(find.text('两人在雨夜的琴坊初次相遇。'), findsOneWidget);

      await tester.tap(find.text('第 1 章'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('回到这段原文'));
      await tester.pumpAndSettle();

      expect(h.container.read(currentChatProvider), 'chat-ep');
      expect(h.container.read(jumpTargetProvider), 'm1');
    });

    testWidgets('知识库标签：新建、改名、设为默认、绑定角色、导入文本与归档', (tester) async {
      final h = await _createHarness();
      addTearDown(h.dispose);

      await tester.pumpWidget(
        _app(
          h,
          Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () => openMemoryCenter(context, tab: 'library'),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();

      // 新建知识库
      await tester.tap(find.text('新建知识库'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, '江南设定');
      await tester.pumpAndSettle();
      await tester.tap(find.text('创建知识库'));
      await tester.pumpAndSettle();

      var libs = await h.store!.libraries();
      expect(libs.length, 1);
      expect(libs.first.name, '江南设定');

      // 详情页已自动打开：改名
      await tester.tap(find.text('改名'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, '琴坊设定集');
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存名字'));
      await tester.pumpAndSettle();

      libs = await h.store!.libraries();
      expect(libs.first.name, '琴坊设定集');

      // 设为默认
      await tester.tap(find.byType(Switch).last);
      await tester.pumpAndSettle();
      libs = await h.store!.libraries();
      expect(libs.first.isDefault, isTrue);

      // 绑定角色
      await tester.tap(find.text('绑定角色'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('小禾'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存绑定'));
      await tester.pumpAndSettle();
      libs = await h.store!.libraries();
      expect(libs.first.characterIds, ['c-xiaohe']);

      // 导入文本（拆成 2 条 setting）
      await tester.tap(find.text('导入文本'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, '# 琴坊\n位于城南河边\n# 古琴\n相传是前朝遗物');
      await tester.pumpAndSettle();
      await tester.tap(find.text('导入 2 条'));
      await tester.pumpAndSettle();

      final entries = await h.store!.records(scopes: {MemScope.library(libs.first.id)});
      expect(entries.length, 2);
      expect(entries.every((e) => e.kind == MemKind.setting && e.origin == 'user'), isTrue);

      // 归档知识库（ArmButton 连点两下）
      await tester.drag(find.byType(ListView).last, const Offset(0, -400));
      await tester.pumpAndSettle();
      await tester.tap(find.text('归档这个知识库'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('再点一次归档'));
      await tester.pumpAndSettle();

      expect(await h.store!.libraries(), isEmpty);
      expect(h.store!.archivedLibraryLog, [libs.first.id]);
      await tester.pump(const Duration(seconds: 5));
    });
  });

  group('从对话整理人设（openProfileReview）', () {
    testWidgets('选对话 → 跑 reason=profile → 只取 ProfileOp 展示逐段对比 → 放弃不写入 / 写入并撤销', (tester) async {
      final chat = Chat(
        id: 'chat-rp',
        title: '初遇琴坊',
        mode: 'rp',
        characterId: 'c-xiaohe',
        messages: [
          Msg(id: 'm1', role: 'user', content: '你怕打雷吗？'),
          Msg(id: 'm2', role: 'assistant', content: '才不怕呢……只是雨天会躲在屋里弹琴。'),
        ],
      );
      final h = await _createHarness(
        chats: [chat],
        onConsolidate: (req) async => ConsolidateResult(
          ops: [
            EpisodeOp(chatId: req.chatId, fromMsgId: 'm1', toMsgId: 'm2', text: '不应该被直接写入的章节'),
            const AddOp(scope: 'character:c-xiaohe', kind: MemKind.fact, text: '不应该被写入的卡'),
            const ProfileOp(
              scope: 'character:c-xiaohe',
              text: '性格嘴硬心软\n其实怕打雷，雨天会躲在屋里弹琴',
              basedOnVersion: 1,
            ),
          ],
        ),
      );
      addTearDown(h.dispose);

      h.store!.seedProfile(
        Profile(
          scope: MemScope.character('c-xiaohe'),
          text: '性格嘴硬心软\n平时大大咧咧',
          version: 1,
          updatedAt: DateTime(2026, 12, 1),
          origin: 'user',
        ),
      );

      await tester.pumpWidget(
        _app(
          h,
          Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () => openProfileReview(context, characterId: 'c-xiaohe'),
                child: const Text('整理人设'),
              ),
            ),
          ),
        ),
      );

      // 第一轮：走完对比 → 点「放弃」
      await tester.tap(find.text('整理人设'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('开始整理'));
      await tester.pumpAndSettle();

      expect(h.consolidator!.requests.length, 1);
      expect(h.consolidator!.requests.single.reason, 'profile');
      expect(h.consolidator!.requests.single.characterId, 'c-xiaohe');
      // 来源只能来自管线的 routeFor（选哪个 API 就只走哪个），界面不自己挑
      expect(h.consolidator!.requests.single.provider, 'test.provider');
      expect(h.consolidator!.requests.single.model, 'test-model');
      // 逐段对比高亮：保留 / 删去 / 新增
      expect(find.text('保留'), findsOneWidget);
      expect(find.text('删去'), findsOneWidget);
      expect(find.text('新增'), findsOneWidget);
      expect(find.text('平时大大咧咧'), findsOneWidget);
      expect(find.text('其实怕打雷，雨天会躲在屋里弹琴'), findsOneWidget);

      await tester.tap(find.text('放弃'));
      await tester.pumpAndSettle();
      expect(h.store!.commitLog, isEmpty);
      expect((await h.store!.profile(MemScope.character('c-xiaohe')))?.version, 1);

      // 第二轮：点「写入档案」→ 只提交 ProfileOp（不写 EpisodeOp/AddOp）→ 可撤销
      await tester.tap(find.text('整理人设'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('开始整理'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('写入档案'));
      await tester.pumpAndSettle();

      expect(h.store!.commitLog.length, 1);
      expect(h.store!.commitLog.single.origin, 'user');
      expect(h.store!.commitLog.single.ops.length, 1);
      expect(h.store!.commitLog.single.ops.single, isA<ProfileOp>());
      expect(await h.store!.episodes('chat-rp'), isEmpty);
      expect(await h.store!.records(scopes: {MemScope.character('c-xiaohe')}), isEmpty);
      expect((await h.store!.profile(MemScope.character('c-xiaohe')))?.version, 2);

      // 点 toast 撤销
      await tester.tap(find.text('撤销'));
      await tester.pumpAndSettle();
      expect((await h.store!.profile(MemScope.character('c-xiaohe')))?.version, 1);
      await tester.pump(const Duration(seconds: 5));
    });
  });

  group('builtin.memory.ui 四个插槽与事件联动', () {
    testWidgets('settings.sections 与 character.panel 正常渲染并可打开入口', (tester) async {
      final h = await _createHarness();
      addTearDown(h.dispose);
      h.store!.seedProfile(
        Profile(
          scope: MemScope.character('c-xiaohe'),
          text: '爱笑的江南姑娘',
          version: 2,
          updatedAt: DateTime(2026, 12, 4),
          origin: 'auto',
        ),
      );

      await tester.pumpWidget(
        _app(
          h,
          Scaffold(
            body: ListView(
              padding: const EdgeInsets.all(20),
              children: const [
                SlotHost(slot: SlotId.settingsSections),
                SlotHost(slot: SlotId.characterPanel, ctx: {'characterId': 'c-xiaohe'}),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('记忆中心'), findsOneWidget);
      expect(find.text('小禾 的档案'), findsOneWidget);
      expect(find.text('爱笑的江南姑娘'), findsOneWidget);
      expect(find.text('第 2 版'), findsOneWidget);
      expect(find.text('从对话整理人设'), findsOneWidget);
      _assertNoForbiddenJargon(tester);

      await tester.tap(find.text('记忆中心'));
      await tester.pumpAndSettle();
      expect(find.text('档案'), findsOneWidget);
      expect(find.text('知识库'), findsOneWidget);
    });

    testWidgets('chat.banner：整理连续失败 3 次展示横幅，点重试发 uiAction(memory.retry)，成功后自动消失', (tester) async {
      final h = await _createHarness();
      addTearDown(h.dispose);

      final actions = <Object?>[];
      h.kernel.events.on(Ev.uiAction, (payload) {
        actions.add(payload);
        return null;
      }, owner: 'test.listener');

      await tester.pumpWidget(
        _app(
          h,
          const Scaffold(
            body: Column(
              children: [
                SlotHost(slot: SlotId.chatBanner, ctx: {'chatId': 'chat-fail'}),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 失败次数 < 3 不显示
      h.kernel.events.emit(MemEv.consolidateFailed, {'chatId': 'chat-fail', 'error': 'timeout', 'attempts': 2});
      await tester.pumpAndSettle();
      expect(find.text('前面的内容还没整理好'), findsNothing);

      // 失败 3 次显示横幅
      h.kernel.events.emit(MemEv.consolidateFailed, {'chatId': 'chat-fail', 'error': 'timeout', 'attempts': 3});
      await tester.pumpAndSettle();
      expect(find.text('前面的内容还没整理好'), findsOneWidget);
      expect(find.text('重试'), findsOneWidget);

      // 点重试发 uiAction（固定载荷 {action: 'memory.retry', chatId}）
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(actions, [
        {'action': 'memory.retry', 'chatId': 'chat-fail'},
      ]);

      // memory.changed 到来后自动清除横幅
      h.kernel.events.emit(
        MemEv.changed,
        const MemoryChange(scopes: {'chat:chat-fail'}, chatId: 'chat-fail', origin: 'auto').toJson(),
      );
      await tester.pumpAndSettle();
      expect(find.text('前面的内容还没整理好'), findsNothing);
    });

    testWidgets('overlay：自动整理改了档案弹出「已更新 小禾 的档案 · 撤销」，点撤销回退版本', (tester) async {
      final h = await _createHarness();
      addTearDown(h.dispose);

      h.store!.seedProfile(
        Profile(
          scope: MemScope.character('c-xiaohe'),
          text: '旧档案',
          version: 1,
          updatedAt: DateTime(2026, 12, 1),
          origin: 'user',
        ),
      );

      await tester.pumpWidget(
        _app(
          h,
          const Scaffold(
            body: Stack(
              children: [
                Positioned.fill(child: SlotHost(slot: SlotId.overlay, stack: true)),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 自动整理更新了角色档案（FakeMemoryStore.commit 会自动发 MemEv.changed）
      final res = await h.store!.commit(
        [const ProfileOp(scope: 'character:c-xiaohe', text: '自动更新后的新档案', basedOnVersion: 1)],
        origin: 'auto',
        chatId: 'chat-1',
      );
      await tester.pumpAndSettle();

      expect(find.text('已更新 小禾 的档案'), findsOneWidget);
      expect(find.text('撤销'), findsOneWidget);

      await tester.tap(find.text('撤销'));
      await tester.pumpAndSettle();

      expect(h.store!.undoLog, contains(res.undoToken));
      final rolledBack = await h.store!.profile(MemScope.character('c-xiaohe'));
      expect(rolledBack?.version, 1);
      expect(rolledBack?.text, '旧档案');
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('不变量 I8：停用全部底层记忆能力后界面不崩溃', (tester) async {
      final h = await _createHarness(provideStore: false, provideRecall: false);
      addTearDown(h.dispose);

      await tester.pumpWidget(
        _app(
          h,
          Scaffold(
            body: Stack(
              children: [
                ListView(
                  children: [
                    const SlotHost(slot: SlotId.settingsSections),
                    const SlotHost(slot: SlotId.characterPanel, ctx: {'characterId': 'c-xiaohe'}),
                    const SlotHost(slot: SlotId.chatBanner, ctx: {'chatId': 'c1'}),
                    Builder(
                      builder: (context) => ElevatedButton(
                        onPressed: () => openMemoryCenter(context),
                        child: const Text('打开'),
                      ),
                    ),
                  ],
                ),
                const Positioned.fill(child: SlotHost(slot: SlotId.overlay, stack: true)),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      expect(find.textContaining('记忆存储目前没有开启'), findsOneWidget);

      await tester.enterText(find.byType(TextField).first, '任意词');
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pumpAndSettle();
      expect(find.textContaining('记忆搜索功能还没开启'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
