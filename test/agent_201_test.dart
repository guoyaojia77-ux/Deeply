import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:pocket_tavern/kernel/memory_api.dart';
import 'package:pocket_tavern/kernel/builtin/memory_store.dart';
import 'package:pocket_tavern/memory/v3/store.dart';
import 'package:sqlite3/sqlite3.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pocket_tavern/agent/action_context.dart';
import 'package:pocket_tavern/agent/action_log.dart';
import 'package:pocket_tavern/agent/action_view.dart';
import 'package:pocket_tavern/agent/actions.dart';
import 'package:pocket_tavern/agent/card_parser.dart';
import 'package:pocket_tavern/chat/chat_controller.dart';
import 'package:pocket_tavern/chat/message_view.dart';
import 'package:pocket_tavern/core/settings.dart';
import 'package:pocket_tavern/core/shield_vault.dart';
import 'package:pocket_tavern/core/tokens.dart';
import 'package:pocket_tavern/data/characters.dart';
import 'package:pocket_tavern/data/chat_store.dart';
import 'package:pocket_tavern/data/models.dart';
import 'package:pocket_tavern/ext/skill_pack.dart';
import 'package:pocket_tavern/ext/theme_pack.dart';
import 'package:pocket_tavern/llm/model_source.dart';
import 'package:pocket_tavern/llm/providers.dart';
import 'package:pocket_tavern/plugins/host.dart';
import 'package:pocket_tavern/plugins/store.dart';
import 'package:pocket_tavern/prompts/action_cards_prompt.dart';
import 'package:pocket_tavern/prompts/context_blocks.dart';
import 'package:shared_preferences/shared_preferences.dart';

const fence = '\x60\x60\x60';

String card(String kind, Map<String, Object?> data) => '${fence}deeply-$kind\n${jsonEncode(data)}\n$fence';

class _File extends ChatFile {
  _File(Directory dir) : super(dir, File('${dir.path}/index'));

  @override
  Future<void> write(Chat chat) async {}
  @override
  Future<void> delete(String id) async {}
}

class _Source implements ModelSource {
  @override
  bool get isDemo => demo;
  bool demo = true;
  @override
  String get label => '测试';

  String reply = '好的';
  String memoryReply = '无';
  final memoryRequests = <List<LlmMessage>>[];
  final requests = <List<LlmMessage>>[];
  void Function()? beforeReply;

  @override
  Future<List<String>> listModels() async => [defaultModel];

  @override
  Stream<LlmChunk> chat(
    List<LlmMessage> messages, {
    required String model,
    required String? effort,
    required CancelToken cancel,
    bool webSearch = false,
    List<Map<String, dynamic>> tools = const [],
  }) async* {
    if (!demo && messages.first.content.contains(ShieldVault.text('memory_extract_common'))) {
      memoryRequests.add(messages);
      yield LlmChunk(content: memoryReply, promptTokens: 50, cachedTokens: 30, completionTokens: 10);
      return;
    }
    requests.add(messages);
    beforeReply?.call();
    yield LlmChunk(content: reply, promptTokens: 100, cachedTokens: 72);
  }
}

class _Fixture {
  _Fixture(this.container, this.chat, this.source, this.memory);
  final SqliteMemoryStore memory;
  final ProviderContainer container;
  final Chat chat;
  final _Source source;

  GenNotifier get gen => container.read(genProvider.notifier);
  ActionLog get log => container.read(actionLogProvider.notifier);
  Msg get last => chat.messages.last;
  Map<String, dynamic> get action => last.v.actions.single;

  Future<void> run(String kind, String op, Map<String, Object?> data, {String request = '请执行这项操作'}) async {
    source.reply = card(kind, {'op': op, ...data});
    await gen.send(request);
    expect(action['status'], 'applied', reason: '${action['fence']}: ${action['error']}');
  }

  Future<void> undoLast() async {
    expect(await log.undo(action['undoId'] as String), isNull, reason: '${action['fence']}/${action['op']}');
    expect(action['status'], 'undone');
  }
}

Future<_Fixture> _fixture({bool direct = true, DateTime Function()? clock}) async {
  SharedPreferences.setMockInitialValues({'aiDirectActions': direct, 'webSearch': clock != null});
  final prefs = await SharedPreferences.getInstance();
  final dir = await Directory.systemTemp.createTemp('deeply-agent-');
  addTearDown(() => dir.delete(recursive: true));
  final memory = SqliteMemoryStore(sqlite3.openInMemory());
  addTearDown(memory.close);
  final pluginStore = await PluginStore.open('${dir.path}/plugins');
  final chat = Chat(id: 'chat');
  final source = _Source();
  final container = ProviderContainer(
    overrides: [
      prefsProvider.overrideWithValue(prefs),
      nativeMemoryStoreProvider.overrideWith((_) async => memory),
      initialChatsProvider.overrideWithValue([chat]),
      chatFileProvider.overrideWithValue(_File(dir)),
      characterFileProvider.overrideWithValue(CharacterFile(dir)),
      skillStoreProvider.overrideWithValue(SkillStore(Directory('${dir.path}/skills'), {})),
      themeStoreProvider.overrideWithValue(ThemeStore(Directory('${dir.path}/themes'), {})),
      pluginStoreProvider.overrideWithValue(pluginStore),
      modelSourceProvider.overrideWithValue(source),
      keyProfilesWriterProvider.overrideWithValue((_) async {}),
      if (clock != null) promptClockProvider.overrideWithValue(clock),
    ],
  );
  addTearDown(container.dispose);
  container.read(currentChatProvider.notifier).open(chat.id);
  await container.read(nativeMemoryStoreProvider.future);
  await container.read(pluginHostProvider.notifier).ready;
  await Future<void>.delayed(Duration.zero);
  return _Fixture(container, chat, source, memory);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('短口头确认准确识别，问句和否定照常发送', () {
    for (final value in ['确认', ' 可以 ', '导入吧！', '好', '就这样', '行', '好，导入吧']) {
      expect(isActionConfirmation(value), isTrue, reason: value);
    }
    for (final value in ['不确认', '好像不行', '行吗？', '好的但是先不要导入', '好！！！！！！！！！！！']) {
      expect(isActionConfirmation(value), isFalse, reason: value);
    }
  });

  final prompt = List.generate(80, (i) => '第 ${i + 1} 步：保留事实并整理内容。').join('\n');
  final plugin = {
    'name': '整理助手',
    'actions': [
      {'name': '整理', 'prompt': prompt},
    ],
  };
  final json = jsonEncode(plugin);
  for (final (label, lang, body) in [
    ('完整长卡', 'deeply-plugin', json),
    ('缺少闭合括号', 'deeply-plugin', json.substring(0, json.length - 3)),
    ('尾逗号', 'deeply-plugin', json.replaceFirst('}]}', ',},],}')),
    ('语言错写', 'deeply_plugin', json),
    ('通用 JSON 围栏', 'json', json),
    ('缺少语言', '', json),
    ('中文引号、换行及说明', 'json', '卡片如下\n{“name”:“整理助手”,“actions”:[{“name”:“整理”,“prompt”:“$prompt”}]}\n以上。'),
  ]) {
    test('$label 经对话导入，插件可用且可撤销', () async {
      final f = await _fixture();
      f.source.reply = '已经准备好。\n$fence$lang\n$body\n$fence\n结束。';
      await f.gen.send('帮我写个插件并导入');
      final pack = f.container.read(skillsProvider).values.single;
      expect((pack.name, pack.isPlugin, pack.enabled), ('整理助手', true, true));
      expect(pack.actions.single.prompt, prompt);
      final restored = Msg.fromJson(jsonDecode(jsonEncode(f.last.toJson())) as Map<String, dynamic>);
      expect(restored.v.actions.single['status'], 'applied');
      await f.undoLast();
      expect(f.container.read(skillsProvider), isEmpty);
    });
  }

  test('配色卡可以用用户发的图当背景：图拷进主题包，写错名字如实报可用的图', () async {
    final f = await _fixture();
    final dir = f.container.read(characterFileProvider).dir;
    final photo = File('${dir.path}/images/sea.jpg')..createSync(recursive: true);
    photo.writeAsBytesSync([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3]);
    final theme = {
      'name': '海边',
      'light': {'bg': '#FFFFFF', 'label': '#111111', 'accent': '#3366AA', 'background': '@图1', 'dim': 0.3},
      'dark': {'bg': '#101014', 'label': '#F2F2F2', 'accent': '#7799DD', 'background': '@图1', 'dim': 0.5},
    };
    f.source.reply = card('theme', {'op': 'create', 'theme': theme});
    await f.gen.send('用这张图做个主题', images: [photo.path]);
    expect(f.action['status'], 'applied', reason: '${f.action['error']}');
    expect(f.source.requests.single.map((m) => m.content).join(), contains('@图1'));
    final pack = f.container.read(themesProvider).values.single;
    expect(File(pack.light.background!).readAsBytesSync(), photo.readAsBytesSync());
    expect(pack.dark.background, endsWith('background_dark.jpg'));
    expect(f.container.read(settingsProvider).themeId, pack.id);
    await f.undoLast();
    expect(f.container.read(themesProvider), isEmpty);

    f.source.reply = card('theme', {
      'op': 'create',
      'theme': {...theme, 'light': {...theme['light']! as Map, 'background': '@图2'}},
    });
    await f.gen.send('再做一个', images: [photo.path]);
    expect(f.action['status'], 'failed');
    expect(f.action['error'], allOf(contains('@图2'), contains('@图1')));
  });

  test('坏卡确认失败照常请求，附上原因并接受模型重出卡', () async {
    final f = await _fixture();
    f.source.reply = '${fence}json\n{"name":"坏卡","actions":[{"name":"整理","prompt":"被截在字符串里面';
    await f.gen.send('帮我导入插件');
    expect(f.action['status'], 'failed');
    f.source.reply = card('plugin', plugin);
    await f.gen.send('导入吧');
    expect(f.source.requests, hasLength(2));
    expect(f.source.requests.last.last.content, allOf(contains('卡片内容不完整或格式有误'), endsWith('导入吧')));
    expect(f.source.requests.last.last.content, contains('deeply-plugin：插件分两种'));
    expect(f.container.read(skillsProvider).values.single.name, '整理助手');
  });

  test('关闭开关后口头确认走本地；同一回复重复卡去重；重答先撤销', () async {
    final f = await _fixture(direct: false);
    final first = card('plugin', plugin);
    f.source.reply = '$first\n再列一次。\n$first';
    await f.gen.send('帮我导入插件');
    final reply = f.last;
    expect(f.action['status'], 'pending');
    expect(f.container.read(skillsProvider), isEmpty);
    await f.gen.send('好');
    expect(f.source.requests, hasLength(1));
    expect(f.action['status'], 'applied');
    expect(f.container.read(skillsProvider), hasLength(1));
    f.container.read(settingsProvider.notifier).update((s) => s.copyWith(aiDirectActions: true));
    f.source.beforeReply = () => expect(f.container.read(skillsProvider), isEmpty);
    f.source.reply = card('plugin', {...plugin, 'name': '新插件'});
    await f.gen.regenerate(f.chat);
    expect(reply.versions.first.actions.single['status'], 'undone');
    expect(f.container.read(skillsProvider).values.single.name, '新插件');
  });

  testWidgets('回执重绘不重放，历史可以撤销', (tester) async {
    final f = (await tester.runAsync(_fixture))!;
    await tester.runAsync(() => f.run('plugin', 'create', plugin));
    Widget view(Msg message) => UncontrolledProviderScope(
      container: f.container,
      child: MaterialApp(
        theme: buildTheme(Tok.light, 16),
        home: Scaffold(
          body: Builder(
            builder: (context) => Column(
              children: [
                TextButton(onPressed: () => showAgentHistory(context), child: const Text('打开记录')),
                Expanded(
                  child: SingleChildScrollView(
                    child: AssistantMessage(
                      msg: message,
                      chatId: f.chat.id,
                      fontSize: 16,
                      streaming: false,
                      isLast: true,
                      onRetry: () {},
                      onSwitch: (_) {},
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpWidget(view(f.last));
    expect(find.text('已导入插件「整理助手」'), findsOneWidget);
    await tester.pumpWidget(view(Msg.fromJson(f.last.toJson())));
    expect(f.container.read(skillsProvider), hasLength(1));
    await tester.tap(find.text('打开记录'));
    await tester.pumpAndSettle();
    await tester.runAsync(() => tester.tap(find.text('撤销').last));
    for (var i = 0; i < 30 && f.action['status'] != 'undone'; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    }
    await tester.pump();
    expect(f.container.read(skillsProvider), isEmpty);
    expect(find.text('已撤销'), findsWidgets);
  });

  test('设置白名单的每个字段生效并还原，拒绝其他字段', () async {
    final f = await _fixture();
    final prefs = f.container.read(prefsProvider);
    for (final (field, value) in <(String, Object)>[
      ('memoryOn', false),
      ('knowledgeOn', false),
      ('globalMemory', true),
      ('webSearch', true),
      ('think', 'off'),
      ('model', 'chosen-model'),
      ('themeMode', 'dark'),
      ('fontSize', 18),
      ('motion', false),
      ('petOn', false),
      ('themeId', ''),
    ]) {
      final before = prefs.get(field);
      await f.run('settings', 'set', {'field': field, 'value': value});
      if (field != 'themeId') expect(prefs.get(field), value);
      await f.undoLast();
      if (before != null) expect(prefs.get(field), before);
    }
    f.source.reply = card('settings', {'op': 'set', 'field': 'guestMode', 'value': true});
    await f.gen.send('帮我改一项设置');
    expect(f.container.read(settingsProvider).guestMode, isFalse);
    expect(f.action['error'], '这个我改不了，在设置里改');
  });

  test('注册表中每个操作用真实存储执行，并还原变更', () async {
    final f = await _fixture();
    final knowledge = f.memory;
    final past = DateTime(2000);
    await knowledge.saveLibrary(Library(id: 'old', name: '旧库', createdAt: past));
    await f.run('kb', 'save', {
      'kb': '最新故事',
      'entries': [
        {'title': '人物', 'content': '天天'},
      ],
    });
    final base = (await knowledge.libraries()).singleWhere((item) => item.name == '最新故事');
    final book = f.container.read(bookProvider.notifier);
    await f.run('character', 'create', {'name': '小叶', 'first_mes': '你好'});
    final character = f.container.read(bookProvider).characters.singleWhere((item) => item.name == '小叶');
    final story = Chat(id: 'story', mode: 'rp', characterId: character.id);
    f.container.read(chatsProvider.notifier).add(story);
    await f.run('persona', 'create', {'name': '我的人设', 'description': '住在海边'});
    await f.run('skill', 'create', {'name': '技能示例', 'prompt': '整理全文'});
    await f.run('plugin', 'create', plugin);
    await f.run('theme', 'create', {
      'theme': {
        'name': '新配色',
        'light': {'bg': '#FFFFFF', 'label': '#111111', 'accent': '#445566'},
      },
    });
    final theme = f.container.read(themesProvider).values.single;
    expect(f.container.read(settingsProvider).themeId, theme.id);
    f.container.read(settingsProvider.notifier).update((s) => s.copyWith(themeId: ''));
    await f.run('key', 'add', {'name': '中转站', 'baseUrl': 'https://router.example'});
    expect(f.container.read(keyProfilesProvider).profiles.single.activeKey, isNull);
    await f.container
        .read(keyProfilesProvider.notifier)
        .put(
          KeyProfile(
            id: 'selectable',
            name: '本地配置',
            provider: 'compatible',
            baseUrl: 'https://router.example/v1',
            createdAt: DateTime.now(),
            keys: ['fixture'],
          ),
        );
    await f.container.read(keyProfilesProvider.notifier).use(null);

    void Function() checkAbsent(String id) =>
        () => expect(f.container.read(chatsProvider.notifier).byId(id), isNull);
    final cases = <(String, String, Map<String, Object?>, FutureOr<void> Function())>[
      ('kb', 'load', {}, () async => expect(await knowledge.chatScopes(f.chat.id), {MemScope.library(base.id)})),
      (
        'kb',
        'rename',
        {'kb': '《最新　故事》', 'newName': '新名字'},
        () async => expect((await knowledge.libraries()).singleWhere((b) => b.id == base.id).name, '新名字'),
      ),
      (
        'kb',
        'remove_entry',
        {'kb': base.name, 'entry': '人物'},
        () async => expect(await knowledge.records(scopes: {MemScope.library(base.id)}), isEmpty),
      ),
      ('kb', 'delete', {'kb': base.name}, () async => expect((await knowledge.libraries()).any((b) => b.id == base.id), isFalse)),
      (
        'character',
        'update',
        {'name': character.name, 'personality': '安静'},
        () => expect(book.char(character.id)?.personality, '安静'),
      ),
      ('character', 'forget', {'name': character.name}, checkAbsent(story.id)),
      ('character', 'delete', {'name': character.name}, () => expect(book.char(character.id), isNull)),
      (
        'persona',
        'update',
        {'name': '我的人设', 'description': '住在山里'},
        () => expect(f.container.read(bookProvider).personas.single.description, '住在山里'),
      ),
      (
        'persona',
        'use',
        {'name': '我的人设'},
        () => expect(f.container.read(bookProvider).defaultPersona, f.container.read(bookProvider).personas.single.id),
      ),
      ('theme', 'use', {'name': theme.name}, () => expect(f.container.read(settingsProvider).themeId, theme.id)),
      ('chat', 'rename', {'title': '新的名字'}, () => expect(f.chat.alias, '新的名字')),
      ('chat', 'set_model', {'model': 'other-model'}, () => expect(f.chat.model, 'other-model')),
      (
        'chat',
        'new',
        {'title': '新对话', 'mode': 'ask', 'firstMessage': '我们从哪里开始？'},
        () => expect(
          f.container.read(chatsProvider).singleWhere((c) => c.title == '新对话').messages.single.content,
          '我们从哪里开始？',
        ),
      ),
      ('key', 'use', {'name': '本地配置'}, () => expect(f.container.read(keyProfilesProvider).active, 'selectable')),
    ];
    for (final (kind, op, fields, check) in cases) {
      await f.run(kind, op, fields);
      await check();
      await f.undoLast();
    }

    await f.run('kb', 'rename', {'kb': base.name, 'newName': '临时名字'});
    final libraryScope = MemScope.library(base.id);
    await knowledge.commit([AddOp(scope: libraryScope, kind: MemKind.setting, title: '地点', text: '城南')], origin: 'user');
    final edited = await knowledge.records(scopes: {libraryScope});
    await f.undoLast();
    expect((await knowledge.libraries()).singleWhere((b) => b.id == base.id).name, base.name);
    expect((await knowledge.records(scopes: {libraryScope})).map((r) => r.toJson()), edited.map((r) => r.toJson()));
    await f.run('kb', 'follow', {'kb': base.name});
    expect(await knowledge.chatScopes(f.chat.id), {libraryScope});
    await f.run('kb', 'unfollow', {'kb': base.name});
    expect(await knowledge.chatScopes(f.chat.id), isEmpty);
    await f.undoLast();
    expect(await knowledge.chatScopes(f.chat.id), {libraryScope});
    await f.run('kb', 'unload', {'kb': base.name});
    expect(await knowledge.chatScopes(f.chat.id), isEmpty);
    await f.undoLast();
    expect(await knowledge.chatScopes(f.chat.id), {libraryScope});

    for (final kind in ['skill', 'plugin']) {
      final name = kind == 'skill' ? '技能示例' : '整理助手';
      SkillPack? pack() => f.container.read(skillsProvider).values.where((p) => p.name == name).firstOrNull;
      await f.run(kind, 'update', {'name': name, 'description': '新的说明'});
      expect(pack()?.description, '新的说明');
      await f.undoLast();
      await f.run(kind, 'disable', {'name': name});
      expect(pack()?.enabled, isFalse);
      await f.run(kind, 'enable', {'name': name});
      expect(pack()?.enabled, isTrue);
      await f.undoLast();
      expect(pack()?.enabled, isFalse);
      await f.run(kind, 'delete', {'name': name});
      expect(pack(), isNull);
      await f.undoLast();
      expect(pack()?.enabled, isFalse);
      if (kind == 'skill') {
        await f.run(kind, 'set_global', {'name': name, 'global': true});
        expect(pack()?.global, isTrue);
        await f.undoLast();
      }
    }

    const runtimeId = 'mini-runtime';
    final runtimeCard = <String, Object?>{
      'manifest': {'api': 2, 'id': runtimeId, 'name': '最小运行时插件', 'version': '1.0.0'},
    };
    await f.run('plugin', 'install', runtimeCard);
    expect(f.container.read(pluginHostProvider).plugins.containsKey(runtimeId), isTrue);
    await f.undoLast();
    expect(f.container.read(pluginHostProvider).plugins.containsKey(runtimeId), isFalse);

    await f.run('plugin', 'install', runtimeCard);
    expect(f.container.read(pluginHostProvider).plugins.containsKey(runtimeId), isTrue);
    await f.run('plugin', 'uninstall', {'id': runtimeId});
    expect(f.container.read(pluginHostProvider).plugins.containsKey(runtimeId), isFalse);
    await f.undoLast();
    expect(f.container.read(pluginHostProvider).plugins.containsKey(runtimeId), isTrue);

    expect(agentActions, hasLength(39));
  });

  test('记忆四个范围都能增改删，档案跨问问与陪聊', () async {
    final f = await _fixture();
    for (final scope in ['chat', 'global', 'character', 'me']) {
      final fields = {'scope': scope, 'name': '清弦'};
      await f.run('memory', 'add', {
        ...fields,
        'items': ['称呼我小禾'],
      });
      await f.run('memory', 'edit', {...fields, 'target': '小禾', 'text': '称呼我小云'});
      await f.undoLast();
      await f.run('memory', 'remove', {...fields, 'target': '小禾'});
      if (scope == 'me') await f.undoLast();
    }
    expect((await f.memory.profile(MemScope.user))?.text, '称呼我小禾');
    f.source.reply = '你好';
    f.container.read(currentChatProvider.notifier).open(null);
    await f.gen.send('你好');
    expect(f.source.requests.last.first.content, contains('称呼我小禾'));
    f.gen.openCompanion();
    await f.gen.send('你好');
    expect(f.source.requests.last.first.content, contains('称呼我小禾'));
    f.gen.startRp(defaultStory());
    await f.gen.send('你好');
    expect(f.source.requests.last.first.content, isNot(contains('称呼我小禾')));
  });

  test('状态简表提供挂载库和两类配色，内置配色可以切换和撤销', () async {
    final f = await _fixture();
    final attached = await f.memory.saveLibrary(Library(id: 'story', name: '天天和戏子', createdAt: DateTime.utc(2026)));
    await f.memory.saveLibrary(Library(id: 'recipes', name: '菜谱', createdAt: DateTime.utc(2026)));
    await f.memory.setChatScopes(f.chat.id, {MemScope.library(attached.id)});
    await f.run('theme', 'create', {
      'theme': {
        'name': '海盐',
        'light': {'bg': '#FFFFFF', 'label': '#111111', 'accent': '#445566'},
      },
    });
    final theme = f.container.read(themesProvider).values.single;
    final previous = f.container.read(settingsProvider).palette;
    await f.run('theme', 'use', {'name': '《${Palette.ink.title}》'}, request: '换个配色');
    expect(f.source.requests.last.last.content, allOf(
      contains('"当前知识库":["天天和戏子"]'),
      contains('"配色":'),
      contains('"海盐"'),
      contains('"${Palette.ink.title}"'),
    ));
    expect(f.container.read(settingsProvider).themeId, '');
    expect(f.container.read(settingsProvider).palette, Palette.ink);
    await f.undoLast();
    expect(f.container.read(settingsProvider).themeId, theme.id);
    expect(f.container.read(settingsProvider).palette, previous);
    await f.run('kb', 'unload', {});
    expect(await f.memory.chatScopes(f.chat.id), isEmpty);
    expect((await f.memory.libraries()).any((library) => library.id == attached.id), isTrue);
    await f.undoLast();
    expect(await f.memory.chatScopes(f.chat.id), {MemScope.library(attached.id)});
  });

  test('角色失忆撤销还原所有对话、排序、上下文与消息版本', () async {
    final f = await _fixture();
    final character = defaultStory();
    await f.run('character', 'create', {'name': '沈青', 'first_mes': character.firstMes});
    final saved = f.container.read(bookProvider).characters.singleWhere((c) => c.name == '沈青');
    final scope = MemScope.character(saved.id);
    await f.memory.commit([AddOp(scope: scope, kind: MemKind.event, text: '一起下过山')], origin: 'user');
    final beforeMemory = await f.memory.records(scopes: {scope});
    final chats = f.container.read(chatsProvider.notifier);
    final stories = [
      for (var i = 0; i < 2; i++)
        Chat(
          id: 'story-$i',
          title: '故事 $i',
          mode: 'rp',
          characterId: saved.id,
          updated: DateTime(2026, 11, i + 1),

          messages: [
            Msg(id: 'user-$i', role: 'user', content: '出发吧', images: ['picture-$i.jpg']),
            Msg(
              id: 'reply-$i',
              role: 'assistant',
              cur: 1,
              versions: [MsgVersion(content: '初稿'), MsgVersion(content: '第二稿', reasoning: '提纲')],
            ),
          ],
        ),
    ];
    chats.addAll(stories);
    final before = {for (final story in stories) story.id: story.toJson()};
    await f.run('character', 'forget', {'name': '沈青'});
    expect(await f.memory.records(scopes: {scope}), isEmpty);
    expect(f.container.read(bookProvider).characters.any((c) => c.id == saved.id), isTrue);
    for (final story in stories) {
      expect(chats.byId(story.id), isNull);
    }
    await f.undoLast();
    expect((await f.memory.records(scopes: {scope})).map((r) => r.toJson()), beforeMemory.map((r) => r.toJson()));
    final restored = f.container.read(chatsProvider).where((chat) => before.containsKey(chat.id)).toList();
    expect(restored.map((chat) => chat.id), stories.reversed.map((chat) => chat.id));
    for (final chat in restored) {
      expect(chat.toJson(), before[chat.id]);
    }
  });

  test('闲聊请求缩短，操作详情和状态简表只出现在命中当轮，首条 system 一致', () async {
    final f = await _fixture();
    const greeting = '今天天气真好。';
    await f.gen.send(greeting);
    final first = f.source.requests.single;
    final core = ShieldVault.text('action_cards_core');
    final kb = ShieldVault.text('action_kb');
    expect(core.runes.length, inInclusiveRange(1, 700));
    expect(first.first.content, contains(core));
    expect(first.first.content, isNot(contains(kb)));
    expect(first.first.content, isNot(contains(ShieldVault.text('action_settings'))));
    expect(first.last.content, greeting);

    final oldRequest = withTurnSupplement([
      LlmMessage('system', "${ShieldVault.text('ask_system')}\n\n${actionCardsPrompt(allowGlobalMemory: true)}"),
      LlmMessage('user', greeting),
    ], [f.container.read(Provider((ref) => actionState(ref, f.chat)))]);
    int length(List<LlmMessage> request) => request.fold(0, (sum, message) => sum + message.content.runes.length);
    expect(length(first), lessThan(length(oldRequest) ~/ 3));

    const operation = '把设定存进知识库';
    await f.gen.send(operation);
    final second = f.source.requests.last;
    expect(second.first.content, first.first.content);
    expect(second[1].content, greeting);
    expect(second.last.content, allOf(
      startsWith('<场外补充>\n'),
      contains(kb),
      contains('下列是 Deeply 当前的状态'),
      endsWith(operation),
    ));
    expect(second.last.content, isNot(contains(ShieldVault.text('action_settings'))));
  });

  test('关键词和日期在末轮，首条 system 与历史前缀稳定，缓存按对话累计', () async {
    var clock = DateTime(2026, 11, 23);
    final f = await _fixture(clock: () => clock);
    final base = await f.memory.saveLibrary(Library(id: 'big', name: '大库', createdAt: clock));
    final scope = MemScope.library(base.id);
    await f.memory.commit([
      AddOp(scope: scope, kind: MemKind.setting, title: '甲城', text: '甲城的桥'),
      AddOp(scope: scope, kind: MemKind.setting, title: '乙城', text: '乙城的灯'),
      AddOp(scope: scope, kind: MemKind.setting, title: '其他资料', text: '字' * 9000),
    ], origin: 'user');
    await f.memory.setChatScopes(f.chat.id, {scope});
    await f.gen.send('甲城');
    clock = DateTime(2026, 11, 24);
    await f.gen.send('乙城');
    final [first, second] = f.source.requests;
    expect(first.first.content, second.first.content);
    expect(first.last.content, allOf(contains('甲城的桥'), contains('11 月 23 日')));
    expect(second.last.content, allOf(contains('乙城的灯'), contains('11 月 24 日')));
    // 召回也会利用此前一两条原文，历史前缀仍保持完整。
    expect(second[1].content, '甲城');
    expect((f.chat.promptTokens, f.chat.cachedTokens), (200, 144));
  });

  test('模型写成 tool/action/name 的知识库卡也能认', () {
    final cards = parseActionCards('正在调取。\n$fence\n{"tool":"deeply-kb","action":"get","name":"彼岸号"}\n$fence');
    expect(cards.single.fence, 'kb');
    expect(cards.single.op, 'load');
    expect(cards.single.json?['kb'], '彼岸号');
  });

  test('演故事里的关于我、全局记忆卡只记进当前角色，不进全局', () async {
    final f = await _fixture();
    f.container.read(bookProvider.notifier).upsert(Character(id: 'lu', name: '陆祈'));
    final story = Chat(id: 'story', mode: 'rp', characterId: 'lu');
    f.container.read(chatsProvider.notifier).add(story);
    f.container.read(currentChatProvider.notifier).open(story.id);
    for (final scope in ['me', 'global']) {
      f.source.reply = '「记住了。」\n${card('memory', {'op': 'add', 'scope': scope, 'items': ['我叫小郭奉孝 $scope']})}';
      await f.gen.send('我叫小郭奉孝');
      final action = story.messages.last.v.actions.single;
      expect(action['status'], 'applied', reason: '${action['error']}');
    }
    expect(await f.memory.records(scopes: {MemScope.user}), isEmpty);
    expect(await f.memory.profile(MemScope.user), isNull);
    expect((await f.memory.records(scopes: {MemScope.character('lu')})).map((r) => r.text),
      ['我叫小郭奉孝 me', '我叫小郭奉孝 global']);
  });
}
