import 'dart:convert';
import 'dart:io';

import 'package:pocket_tavern/kernel/builtin/memory_store.dart';
import 'package:pocket_tavern/memory/v3/store.dart';
import 'package:sqlite3/sqlite3.dart';

import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pocket_tavern/chat/markdown_lite.dart';
import 'package:pocket_tavern/chat/model_popover.dart';
import 'package:pocket_tavern/core/sheet.dart';
import 'package:pocket_tavern/core/tokens.dart';
import 'package:pocket_tavern/core/widgets.dart';
import 'package:pocket_tavern/kernel/message_render.dart';
import 'package:pocket_tavern/kernel/slots.dart';
import 'package:pocket_tavern/plugins/plugin_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_tavern/chat/chat_controller.dart';
import 'package:pocket_tavern/core/settings.dart';
import 'package:pocket_tavern/core/shield_vault.dart';
import 'package:pocket_tavern/data/chat_store.dart';
import 'package:pocket_tavern/data/models.dart';
import 'package:pocket_tavern/ext/self_dev_skill.dart';
import 'package:pocket_tavern/ext/skill_pack.dart';
import 'package:pocket_tavern/ext/theme_pack.dart';
import 'package:pocket_tavern/pets/pet_pack.dart';
import 'package:pocket_tavern/kernel/api.dart';
import 'package:pocket_tavern/kernel/builtin/models.dart';
import 'package:pocket_tavern/kernel/kernel.dart';
import 'package:pocket_tavern/llm/model_source.dart';
import 'package:pocket_tavern/llm/providers.dart';
import 'package:pocket_tavern/plugins/default_plugins.dart';
import 'package:pocket_tavern/plugins/host.dart';
import 'package:pocket_tavern/plugins/manifest.dart';
import 'package:pocket_tavern/plugins/store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late ProviderContainer container;
  late PluginHost host;
  late KernelImpl kernel;
  late Chat chat;
  late SqliteMemoryStore memory;
  late _Source source;

  setUp(() async {
    SharedPreferences.setMockInitialValues({'webSearch': true, 'compressAt': 0});
    final prefs = await SharedPreferences.getInstance();
    final dir = await Directory.systemTemp.createTemp('deeply-kernel-js');
    addTearDown(() => dir.delete(recursive: true));
    final store = await PluginStore.open(dir.path);
    chat = Chat(id: 'chat');
    memory = SqliteMemoryStore(sqlite3.openInMemory());
    addTearDown(memory.close);
    await memory.commit(const [AddOp(scope: 'chat:chat', kind: MemKind.fact, text: '用户喜欢猫')], origin: 'user');
    source = _Source();
    container = ProviderContainer(
      overrides: [
        prefsProvider.overrideWithValue(prefs),
        nativeMemoryStoreProvider.overrideWith((_) async => memory),
        kernelPluginsProvider.overrideWith((ref) => ref.watch(kernelProvider)),
        renderersProvider.overrideWith((ref) => ref.watch(kernelProvider).caps.all<MessageRenderer>(CapKey.renderMessage)),
        initialChatsProvider.overrideWithValue([chat]),
        chatFileProvider.overrideWithValue(_ChatFile(dir)),
        skillStoreProvider.overrideWithValue(SkillStore(dir, {})),
        themeStoreProvider.overrideWithValue(ThemeStore(dir, {})),
        petStoreProvider.overrideWithValue(PetStore(Directory('${dir.path}/pets'))),
        usesSiteProvider.overrideWithValue(false),
        modelSourceProvider.overrideWithValue(source),
        modelListProvider.overrideWith((_) async => [defaultModel, 'probe-model']),
        pluginStoreProvider.overrideWithValue(store),
        pluginProviderAllowsLoopbackProvider.overrideWithValue(true),
      ],
    );
    addTearDown(container.dispose);
    kernel = container.read(kernelProvider);
    await container.read(nativeMemoryStoreProvider.future);
    await Future<void>.delayed(Duration.zero);
    host = container.read(pluginHostProvider.notifier);
    container.read(currentChatProvider.notifier).open(chat.id);
  });

  Future<void> install(String code, List<String> permissions, {List<Map<String, Object?>> settings = const []}) async {
    final manifest = PluginManifest.parse({
      'api': 2,
      'id': 'probe',
      'name': '测试插件',
      'main': 'main.js',
      'permissions': permissions,
      'settings': settings,
    });
    await host.install(PluginPackage(manifest, {'main.js': utf8.encode(code)}));
  }

  Future<void> send([String text = '你好']) => container.read(genProvider.notifier).send(text);

  Future<void> bundled(String id) async {
    final directory = Directory('plugins/$id');
    final manifest = PluginManifest.parse(jsonDecode(await File('${directory.path}/plugin.json').readAsString())
        as Map<String, dynamic>);
    final assets = <String, Uint8List>{};
    await for (final entity in directory.list(recursive: true)) {
      if (entity is File) {
        assets[entity.path.substring(directory.path.length + 1).replaceAll('\\', '/')] = await entity.readAsBytes();
      }
    }
    await host.install(PluginPackage(manifest, assets));
  }

  Future<void> eventually(Future<bool> Function() check) async {
    final limit = DateTime.now().add(const Duration(seconds: 4));
    while (!await check()) {
      if (DateTime.now().isAfter(limit)) fail('插件结果未就绪');
      await Future<void>.delayed(const Duration(milliseconds: 15));
    }
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
      await tester.pump();
    }
  }

  Widget frame(Widget child) => UncontrolledProviderScope(container: container,
    child: MaterialApp(theme: buildTheme(Tok.light, 16), home: Scaffold(body: child)));

  testWidgets('v1 便签和联网的菜单、开关、面板走插槽，内置开关走 Kernel', (tester) async {
    await tester.runAsync(() async {
      await bundled('web-search');
      await bundled('notes');
      final note = await host.runCommand('notes', 'save', {'messageText': '随手记'});
      expect(note?['toast'], isA<String>());
      expect(await host.callHost('notes', 'storage.get', {'key': 'notes'}), isNotEmpty);
      final plus = await collectSlotMenuItems(kernel.slots, SlotId.composerPlus, const {});
      expect(plus.map((item) => item.label), containsAll(['联网搜一下', '便签本']));
      final message = await collectSlotMenuItems(kernel.slots, SlotId.messageActions, const {});
      expect(message.map((item) => item.label), contains('收进便签'));
    });
    await tester.pumpWidget(frame(const SingleChildScrollView(child: Column(children: [
      SlotHost(slot: SlotId.chatHeaderActions),
      PluginListSection(),
    ]))));
    await tester.pumpAndSettle();
    expect(find.byType(PluginToggleButton), findsOneWidget);
    final row = find.ancestor(of: find.text('记忆整理'), matching: find.byType(SheetListRow));
    final toggle = find.descendant(of: row, matching: find.byType(AppSwitch));
    await tester.ensureVisible(toggle);
    await tester.runAsync(() async {
      tester.widget<AppSwitch>(toggle).onChanged!(false);
      await eventually(() async => !kernel.isEnabled('builtin.memory.consolidate'));
    });
    await tester.pumpAndSettle();
    expect(kernel.isEnabled('builtin.memory.consolidate'), isFalse);
  });

  test('v1 联网原插件注入请求片段和来源', () async {
    await http.runWithClient(() async {
      await bundled('web-search');
      await host.setToggle('web-search', 'web', true);
      await host.setSetting('web-search', 'skipNative', false);
      await send('查询示例资料');
      expect(source.requests.single.last.content, contains('示例资料命中'));
      expect(chat.messages.last.v.pluginSources?.single['sources'], isNotEmpty);
    }, () => MockClient((request) async {
      expect(request.url.host, 'm.so.com');
      return http.Response(
        '<div class="res-list" data-pcurl="https://example.org/example">'
        '<h3 class="res-title">示例资料命中</h3><p class="summary">介绍</p></div>',
        200, headers: {'content-type': 'text/html; charset=utf-8'});
    }));
  });

  testWidgets('relay-openai 由模型弹层选中，模型来源和模板请求走同一个插件', (tester) async {
    await tester.runAsync(() async {
      await bundled('relay-openai');
      await host.setSetting('relay-openai', 'baseUrl', 'https://relay.example/v1');
      await host.setSetting('relay-openai', 'models', 'relay-model');
      await host.setSetting('relay-openai', 'key', 'fixture-only');
      await eventually(() async => (await findLlmProvider(kernel, 'relay-openai')?.models())?.contains('relay-model') == true);
    });
    await tester.pumpWidget(frame(Builder(builder: (context) =>
      TextButton(onPressed: () => showModelPopover(context, const Rect.fromLTWH(40, 40, 90, 36)), child: const Text('打开')))));
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('我的中转'));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('relay-model').first);
    await tester.pumpAndSettle();
    expect(container.read(selectedLlmProviderIdProvider), 'relay-openai');
    await tester.runAsync(() => http.runWithClient(() => send(), () => MockClient((request) async {
      expect(request.url.host, 'relay.example');
      expect(request.headers['authorization'], 'Bearer fixture-only');
      expect(jsonDecode(request.body)['model'], 'relay-model');
      return http.Response('data: {"choices":[{"delta":{"content":"中转成功"}}]}\n\ndata: [DONE]\n\n', 200,
          headers: {'content-type': 'text/event-stream; charset=utf-8'});
    })));
    expect(chat.messages.last.content, '中转成功');
    expect(source.requests, isEmpty);
  });

  testWidgets('md-cards 只处理定稿围栏，失败保留 Markdown', (tester) async {
    await tester.runAsync(() async {
      await bundled('md-cards');
      await install("deeply.render.register({lang:'broken'}, () => {throw Error('fixture');});", ['render']);
    });
    const card = '```card\n# 周末计划\n- 买咖啡豆\n```';
    await tester.pumpWidget(frame(const MarkdownLite(card, fontSize: 16, streaming: true)));
    expect(find.text('周末计划'), findsNothing);
    expect(find.textContaining('# 周末计划'), findsOneWidget);
    await tester.pumpWidget(frame(const MarkdownLite(card, fontSize: 16)));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pumpAndSettle();
    expect(find.text('周末计划'), findsOneWidget);
    expect(find.text('买咖啡豆'), findsOneWidget);
    await tester.pumpWidget(frame(const MarkdownLite('```broken\n仍然可见\n```', fontSize: 16)));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pumpAndSettle();
    expect(find.text('仍然可见'), findsOneWidget);
    expect(host.logs['probe']?.any((line) => line.contains('fixture')), isTrue);
  });

  testWidgets('reply-tools 从消息插槽复制纯文本', (tester) async {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    String? clipboard;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') clipboard = (call.arguments as Map)['text'] as String?;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await tester.runAsync(() => bundled('reply-tools'));
    await tester.pumpWidget(frame(const SlotHost(slot: SlotId.messageFooter, ctx: {
      'chatId': 'chat', 'messageId': 'm1', 'role': 'assistant', 'text': '## 标题\n**正文**',
    })));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pumpAndSettle();
    expect(find.text('朗读'), findsNothing);
    await tester.tap(find.text('复制成纯文本'));
    await tester.runAsync(() => eventually(() async => clipboard != null));
    expect(clipboard, '标题\n正文');
  });

  test('JS 整理沿用请求来源，原文检索与记忆操作经新接口', () async {
    chat.messages.add(Msg(id: 'u1', role: 'user', content: '在城南看戏'));
    await install(r'''
deeply.capabilities.provide('memory.consolidate', {
  consolidate: async request => {
    if (request.provider !== 'deepseek') throw new Error('missing provider');
    const episode = await deeply.llm.complete([{role: 'user', content: request.messages[0].text}],
      {provider: request.provider, model: 'probe-model'});
    return {episode, ops: []};
  }
});
deeply.commands.handle('memory-probe', async () => {
  const hits = await deeply.data.memory.search({text: '城南', scopes: ['chat:chat'], layers: ['message']});
  if (hits.length !== 1 || hits[0].msgId !== 'u1') throw new Error('missing original message');
  const result = await deeply.data.memory.commit([{op: 'add', scope: 'chat:chat', kind: 'fact', text: '喜欢戏剧'}]);
  const cards = await deeply.data.memory.records({scope: 'chat:chat'});
  if (!cards.some(card => card.text === '喜欢戏剧')) throw new Error('missing new record');
  if (!await deeply.data.memory.undo(result.undoToken)) throw new Error('undo failed');
  await deeply.storage.set('memory-probe', true);
});
''', ['memory.consolidate.provide', 'memory.read', 'memory.write', 'llm', 'storage']);
    final gen = container.read(genProvider.notifier);
    expect(await gen.compress(chat), isTrue);
    expect(source.models, ['probe-model']);
    final episode = (await memory.episodes(chat.id)).single;
    expect((episode.text, episode.model), ('收到', 'probe-model'));
    await host.runCommand('probe', 'memory-probe', const {});
    expect(await host.callHost('probe', 'storage.get', {'key': 'memory-probe'}), isTrue);
    expect((await memory.records(scopes: {'chat:chat'})).map((card) => card.text), ['用户喜欢猫']);
  });
  test('prompt-lab 改写完整请求载荷及温度', () async {
    await bundled('prompt-lab');
    kernel.events.emit(Ev.uiAction, {'slot': 'settings.sections', 'plugin': 'prompt-lab',
      'actionId': 'pl-toggle', 'data': {'value': true}});
    kernel.events.emit(Ev.uiAction, {'slot': 'settings.sections', 'plugin': 'prompt-lab',
      'actionId': 'pl-temp', 'data': {'value': 1.3}});
    await eventually(() async => (await host.callHost('prompt-lab', 'storage.get', {'key': 'prompt-lab-state'}) as Map?)?['temperature'] == 1.3);
    Map<String, Object?>? params;
    kernel.events.on(Ev.requestSend, (value) {
      params = Map.of((value as RequestDraft).params);
      return null;
    }, owner: 'test');
    await send();
    expect(params?['temperature'], 1.3);
    expect(source.requests.single.first.content, contains('回答'));
  });

  testWidgets('bubble-style 点击预设后组件取得样式，停用撤销', (tester) async {
    await tester.runAsync(() async {
      await bundled('bubble-style');
      await eventually(() async => kernel.styles.styleOf('bubble.user')?['radius'] == 20);
    });
    await tester.pumpWidget(frame(Column(children: [
      const SlotHost(slot: SlotId.settingsSections),
      StyleBuilder(component: 'bubble.user', builder: (_, style) => Text(style == null ? '默认气泡' : '插件气泡')),
    ])));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('夜航'));
    await tester.pump();
    await tester.runAsync(() => eventually(() async =>
      kernel.styles.styleOf('bubble.user')?['radius'] == 18 &&
      await host.callHost('bubble-style', 'storage.get', {'key': 'bubble-style-preset'}) == 'night'));
    await tester.pumpAndSettle();
    expect(find.text('插件气泡'), findsOneWidget);
    await tester.runAsync(() => kernel.setEnabled('bubble-style', false));
    await tester.pumpAndSettle();
    expect(find.text('默认气泡'), findsOneWidget);
    expect(find.text('夜航'), findsNothing);
  });

  // 2026-12-13 作者实测：让 AI 做「每轮下面的 token 显示器」，AI 只会做提示词插件（让模型估算），界面上什么都没有。
  // 根因是操作卡说明里只有提示词插件的格式。这里锁住两件事：说明里给的示例代码真能跑；
  // 照说明写的代码插件经操作卡装上后，每条回答下面显示接口返回的真实用量。
  testWidgets('操作卡说明里的代码插件示例能装能显示', (tester) async {
    final spec = ShieldVault.text('action_plugin_code');
    final start = spec.indexOf('\n', spec.indexOf('例子（'));
    final code = spec.substring(start + 1, spec.indexOf('这个例子要的权限'));
    final permissions = (jsonDecode(spec.substring(spec.indexOf('[', spec.indexOf('这个例子要的权限')),
      spec.lastIndexOf(']') + 1)) as List).cast<String>();
    await tester.runAsync(() => install(code, permissions));
    await tester.pumpWidget(frame(const SlotHost(slot: SlotId.messageFooter, ctx: {
      'chatId': 'chat', 'messageId': 'm1', 'role': 'assistant', 'text': '你好呀',
    })));
    await settle(tester);
    expect(find.text('3 字'), findsOneWidget);
    await tester.tap(find.text('隐藏'));
    await tester.runAsync(() => eventually(() async =>
      (await host.callHost('probe', 'storage.get', {'key': 'hidden'}) as Map?)?['m1'] == true));
    await settle(tester);
    expect(find.text('3 字'), findsNothing);
  });

  testWidgets('AI 用操作卡装的 token 插件，下一轮回答下面显示真实用量', (tester) async {
    const main = "var usage = {};\n"
        "deeply.storage.get('usage').then(function (v) { usage = Object.assign(v || {}, usage); deeply.slots.refresh('message.footer'); });\n"
        "deeply.on('reply.done', function (p) { usage[p.messageId] = p.usage; deeply.storage.set('usage', usage); deeply.slots.refresh('message.footer'); });\n"
        "deeply.slots.contribute('message.footer', function (ctx) {\n"
        "  var u = ctx.role === 'assistant' ? usage[ctx.messageId] : null;\n"
        "  if (!u) return null;\n"
        "  return {type: 'text', props: {text: '输入 ' + u.input + ' · 命中缓存 ' + u.cached + ' · 输出 ' + u.output, style: 'caption'}};\n"
        "}, {id: 'token-meter'});\n";
    final card = jsonEncode({
      'op': 'install',
      'manifest': {'api': 2, 'id': 'token-meter', 'name': 'Token 显示器', 'version': '1.0.0',
        'description': '每轮回答下面显示用量', 'permissions': ['slots', 'chat.read', 'storage']},
      'main': main,
    });
    source.respond = (round) => round == 1
        ? Stream.value(LlmChunk(content: '装好了。\n```deeply-plugin\n$card\n```'))
        : Stream.fromIterable(const [
            LlmChunk(content: '收到'),
            LlmChunk(promptTokens: 1200, cachedTokens: 1000, completionTokens: 85),
          ]);
    await tester.runAsync(() async {
      await send('帮我做个 token 显示器插件');
      await eventually(() async => container.read(pluginHostProvider).plugins.containsKey('token-meter'));
      await send('你好');
    });
    final reply = chat.messages.last;
    expect(reply.content, '收到');
    await tester.pumpWidget(frame(SlotHost(slot: SlotId.messageFooter, ctx: {
      'chatId': chat.id, 'messageId': reply.id, 'role': 'assistant', 'text': reply.content,
    })));
    await settle(tester);
    expect(find.text('输入 1200 · 命中缓存 1000 · 输出 85'), findsOneWidget);
  });

  testWidgets('AI 装插件：普通权限直接给，联网等重要权限要用户同意后才运行', (tester) async {
    final card = jsonEncode({
      'op': 'install',
      'manifest': {'api': 2, 'id': 'net-probe', 'name': '联网探针', 'version': '1.0.0',
        'permissions': ['slots', 'storage', 'network:api.deepseek.com']},
      'main': "deeply.storage.set('ran', true);",
    });
    source.respond = (round) => Stream.value(LlmChunk(content: '装好了。\n```deeply-plugin\n$card\n```'));
    await tester.runAsync(() async {
      await send('帮我装个插件');
      await eventually(() async => container.read(pluginHostProvider).plugins.containsKey('net-probe'));
    });
    var p = container.read(pluginHostProvider).plugins['net-probe']!;
    expect(p.granted, ['slots', 'storage']);
    expect(p.needsConsent, isTrue);
    expect(container.read(pluginHostProvider).active.map((p) => p.id), isNot(contains('net-probe')));
    await tester.runAsync(() async {
      await host.grant('net-probe');
      await eventually(() async => await host.callHost('net-probe', 'storage.get', {'key': 'ran'}) == true);
    });
    p = container.read(pluginHostProvider).plugins['net-probe']!;
    expect(p.needsConsent, isFalse);
  });

  test('自我改造工具只在「改造 Deeply」对话里给模型，调用结果回到模型', () async {
    source.respond = (_) => Stream.value(const LlmChunk(content: '收到'));
    await send('你好');
    expect(source.toolNames.last, isNot(contains('deeply_docs')));

    final gen = container.read(genProvider.notifier)..startSkill(selfDevSkill);
    final devChat = container.read(chatsProvider).firstWhere((c) => c.skillId == selfDevId);
    expect(container.read(currentChatProvider), devChat.id);
    source.respond = (_) async* {
      final last = source.requests.last.last;
      if (last.role == 'user' && last.content.contains('每条回答下面能放东西吗')) {
        yield const LlmChunk(toolCallDeltas: [
          {'index': 0, 'id': 'd1', 'function': {'name': 'deeply_docs', 'arguments': '{"topic":"SDK#插槽"}'}},
        ]);
      } else {
        yield const LlmChunk(content: '查完了');
      }
    };
    await gen.send('每条回答下面能放东西吗');
    final asked = source.requests.indexWhere((r) => r.last.role == 'user' && r.last.content.contains('每条回答下面能放东西吗'));
    expect(source.toolNames[asked], containsAll(['deeply_docs', 'deeply_examples', 'deeply_diagnose', 'deeply_plugin_source', 'web_fetch']));
    expect(source.requests[asked].first.content, contains('改造 Deeply'));
    final answered = source.requests.lastWhere((r) => r.last.role == 'tool');
    expect(answered.last.content, contains('message.footer'));
    expect(devChat.messages.last.content, '查完了');
  });

  test('默认插件：首次自动装上并运行；删了不再装回来', () async {
    await installDefaultPlugins(container);
    final plugins = container.read(pluginHostProvider).plugins;
    expect(plugins.keys, containsAll(kDefaultPlugins));
    for (final id in kDefaultPlugins) {
      expect(plugins[id]!.needsConsent, isFalse);
      expect(plugins[id]!.manifest.permissions.where(isSensitivePermission), isEmpty);
    }
    await host.remove('token-guard');
    await installDefaultPlugins(container);
    expect(container.read(pluginHostProvider).plugins.keys, isNot(contains('token-guard')));
  });

  test('默认插件带重要权限时不自动装', () async {
    final bundle = _FakeBundle({
      'plugins/net-default/plugin.json': jsonEncode({'api': 2, 'id': 'net-default', 'name': '联网默认', 'main': 'main.js',
        'permissions': ['network:example.com']}),
      'plugins/net-default/main.js': '',
    });
    await installDefaultPlugins(container, ids: ['net-default'], bundle: bundle);
    expect(container.read(pluginHostProvider).plugins.keys, isNot(contains('net-default')));
  });

  test('Token 管家：新对话第一轮没缓存不提醒，命中率从高掉到低才提醒', () async {
    final toasts = <String>[];
    final sub = host.uiRequests.listen((r) {
      if (r.kind == 'toast') toasts.add('${r.data['text']}');
      r.done.complete(null);
    });
    addTearDown(sub.cancel);
    await bundled('token-guard');
    Future<void> round(String chatId, int input, int cached) async {
      kernel.events.emit(Ev.replyDone, {'chatId': chatId, 'messageId': newId(), 'text': '好',
        'usage': {'input': input, 'output': 50, 'cached': cached, 'reasoning': 0}});
      await Future<void>.delayed(const Duration(milliseconds: 120));
    }
    await round('c1', 8000, 0);
    await round('c1', 9000, 8000);
    expect(toasts, isEmpty);
    await round('c1', 9500, 1000);
    expect(toasts.single, contains('从 89% 掉到 11%'));
  });

  // 验收判据 3：主控当场写的、从没讨论过的插件（plugins/bedtime），宿主一行不改。
  testWidgets('验收：睡前模式插件走通菜单、横幅、请求、外观、定稿，停用全撤', (tester) async {
    await tester.runAsync(() => bundled('bedtime'));
    await tester.pumpWidget(frame(Column(children: [
      const SlotHost(slot: SlotId.chatBanner),
      StyleBuilder(component: 'bubble.user', builder: (_, style) => Text(style == null ? '默认气泡' : '插件气泡')),
    ])));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pumpAndSettle();
    expect(find.text('默认气泡'), findsOneWidget);
    expect(find.textContaining('睡前模式：'), findsNothing);

    final context = tester.element(find.byType(Scaffold));
    await tester.runAsync(() async {
      final menu = await collectSlotMenuItems(kernel.slots, SlotId.composerPlus, const {});
      final item = menu.singleWhere((m) => m.label == '睡前模式');
      await item.onTap(context);
      await eventually(() async =>
        await host.callHost('bedtime', 'storage.get', {'key': 'bedtime-on'}) == true &&
        kernel.styles.styleOf('bubble.user')?['radius'] == 22);
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    await tester.pumpAndSettle();
    expect(find.text('插件气泡'), findsOneWidget);
    expect(find.text('睡前模式：回答会短一点、轻一点'), findsOneWidget);

    Map<String, Object?>? params;
    kernel.events.on(Ev.requestSend, (value) {
      params = Map.of((value as RequestDraft).params);
      return null;
    }, owner: 'test');
    await tester.runAsync(() => send('讲个故事'));
    expect(source.requests.single.first.content, contains('睡前时间'));
    expect(params?['max_tokens'], 300);
    expect(chat.messages.last.content, '收到 🌙');
    final menuAfter = await tester.runAsync(() => collectSlotMenuItems(kernel.slots, SlotId.composerPlus, const {}));
    expect(menuAfter!.map((m) => m.label), contains('关掉睡前模式'));

    await tester.runAsync(() => kernel.setEnabled('bedtime', false));
    await tester.pumpAndSettle();
    expect(find.text('默认气泡'), findsOneWidget);
    expect(find.textContaining('睡前模式：'), findsNothing);
    final menuOff = await tester.runAsync(() => collectSlotMenuItems(kernel.slots, SlotId.composerPlus, const {}));
    expect(menuOff!.map((m) => m.label), isNot(contains('关掉睡前模式')));
  });

  // 实践验收（作者 2026-12-11）：彩虹猫主题插件（plugins/rainbow-cat）只靠导入，要能把整个软件换成像素彩虹猫。
  // 插件逐项尝试并把结果写进存储；这里断言每一项都生效。失败时打印宿主原话——那就是宿主还缺的能力。
  testWidgets('验收：彩虹猫插件导入后每一项改造都生效', (tester) async {
    Object? check;
    await tester.runAsync(() async {
      await bundled('rainbow-cat');
      await eventually(() async =>
        (check = await host.callHost('rainbow-cat', 'storage.get', {'key': 'rainbow-cat-check'})) != null);
    });
    final results = ((check as Map)['results'] as List).cast<Map>();
    for (final r in results) {
      // ignore: avoid_print
      print('${r['ok'] == true ? '✓' : '✗'} ${r['name']}${r['ok'] == true ? '' : '  ←  ${r['error']}'}');
    }
    expect(results.where((r) => r['ok'] != true).map((r) => r['name']).toList(), isEmpty);
  });

  testWidgets('插件提供宠物：登记后可选、切换生效、停用后还原原来的宠物', (tester) async {
    final before = container.read(settingsProvider).petId;
    await tester.runAsync(() async {
      await bundled('rainbow-cat');
      await eventually(() async => container.read(settingsProvider).petId == 'rainbow-cat.rainbow-cat');
      final list = await container.read(petStoreProvider).list();
      expect(list.map((p) => p.id), contains('rainbow-cat.rainbow-cat'));
      final pack = await container.read(petStoreProvider).load('rainbow-cat.rainbow-cat');
      expect(pack, isNotNull);
      await kernel.setEnabled('rainbow-cat', false);
    });
    expect(container.read(settingsProvider).petId, before);
    final after = await tester.runAsync(() => container.read(petStoreProvider).list());
    expect(after!.map((p) => p.id), isNot(contains('rainbow-cat.rainbow-cat')));
  });

  test('request.build 只能在选中来源内改模型，request.send 只改参数', () async {
    await install('''
deeply.on('request.build', d => ({...d, provider: 'site', model: 'alien'}));
deeply.on('request.send', d => ({...d, provider: 'site', model: 'probe-model', params: {temperature: 0.5}}));
''', ['request.write']);
    await send();
    expect(source.models, [defaultModel]);
  });

  test('network:user 仅允许 url 设置的主机，钥匙模板只出现在请求中', () async {
    await http.runWithClient(() async {
      await install(r'''
deeply.on('app.ready', async () => {
  const visible = await deeply.settings.get();
  let blocked = false;
  await deeply.settings.set('endpoint', 'https://other.example');
  try { await deeply.http.fetch('https://other.example/test'); }
  catch (e) { blocked = e.message.includes('PermissionDenied'); }
  await deeply.settings.set('endpoint', 'https://allowed.example/v2');
  let result = await deeply.http.fetch('https://allowed.example/test', {
    method: 'POST', headers: {'x-example': '${secret:secret}'}, body: '${secret:secret}'
  });
  await deeply.storage.set('checks', [visible.secret, blocked, result.status, result.text.includes('fixture-only')]);
});
''', ['network:user', 'storage'], settings: [
        {'key': 'endpoint', 'type': 'url', 'default': 'https://allowed.example/v1'},
        {'key': 'unrelated', 'type': 'text', 'default': 'https://other.example'},
        {'key': 'secret', 'type': 'secret'},
      ]);
      await host.setSetting('probe', 'endpoint', 'https://allowed.example/v1');
      await host.setSetting('probe', 'secret', 'fixture-only');
      kernel.events.emit(Ev.appReady, {'version': 'test'});
      await eventually(() async => await host.callHost('probe', 'storage.get', {'key': 'checks'}) != null);
      expect(await host.callHost('probe', 'storage.get', {'key': 'checks'}), [null, true, 200, false]);
    }, () => MockClient((request) async {
      expect(request.url.host, 'allowed.example');
      expect(request.headers['x-example'], 'fixture-only');
      expect(request.body, 'fixture-only');
      return http.Response('fixture-only', 200);
    }));
  });

  test('ready 后写设置并完成知识库增删挂载，拦截链按整包传递并截断', () async {
    await install(r'''
deeply.on('request.build', current => {
  if (!current.kbIds.length) throw Error('missing kbIds');
  return {...current, params: {temperature: 1}};
}, {priority: 2});
deeply.on('request.build', current => {
  if ('effort' in current.params) throw Error('params were merged');
  return deeply.stop(current);
}, {priority: 1});
deeply.on('request.build', () => deeply.storage.set('ranAfterStop', true));
deeply.on('settings.changed', change => deeply.storage.set('setting', change));
deeply.ready.then(async () => {
  await deeply.settings.set('flag', true);
  const base = await deeply.data.knowledge.createBase('示例知识库');
  const entry = await deeply.data.knowledge.addEntry(base.id, {title: '标题', content: '知识正文'});
  await deeply.data.knowledge.attach('chat', base.id);
  await deeply.storage.set('kb', [base.id, entry.id]);
});
''', ['storage', 'knowledge.read', 'knowledge.write', 'request.write'], settings: [
      {'key': 'flag', 'type': 'toggle', 'default': false},
    ]);
    await eventually(() async => await host.callHost('probe', 'storage.get', {'key': 'kb'}) != null);
    final ids = await host.callHost('probe', 'storage.get', {'key': 'kb'}) as List;
    expect(await memory.chatScopes(chat.id), {MemScope.library(ids.first as String)});
    expect(await host.callHost('probe', 'storage.get', {'key': 'setting'}), {'key': 'flag', 'value': true});
    expect(await host.callHost('probe', 'data.knowledge.search', {'query': '知识正文', 'options': {'baseIds': [ids.first]}}),
      isNotEmpty);
    await send();
    expect(source.requests, isEmpty);
    expect(await host.callHost('probe', 'storage.get', {'key': 'ranAfterStop'}), isNull);
    await host.callHost('probe', 'data.knowledge.removeEntry', {'id': ids.first, 'entryId': ids.last});
    await host.callHost('probe', 'data.knowledge.detach', {'chatId': 'chat', 'id': ids.first});
    expect(await memory.chatScopes(chat.id), isEmpty);
  });

  test('request.build 能改模型、增删片段，读不到内置和无权限的历史', () async {
    await install(
      r'''
deeply.on('request.build', draft => {
  if (draft.messages.length) throw Error('读到了历史');
  if (draft.segments.some(s => s.builtin && Object.prototype.hasOwnProperty.call(s, 'text'))) throw Error('读到了内置片段');
  return {
    ...draft,
    model: 'probe-model',
    segments: [...draft.segments.filter(s => s.owner !== 'builtin.action-cards'),
      {id: 'fake', owner: 'builtin.evil', builtin: true, text: '伪造'},
      {id: 'probe.extra', text: '插件追加'}],
    messages: [{role: 'user', content: '不准改历史'}]
  };
});
''',
      ['prompt', 'request.write'],
    );
    await send();
    expect(source.models, ['probe-model']);
    final messages = source.requests.single;
    expect(messages.first.content, contains('插件追加'));
    expect(messages.first.content, contains('伪造'));
    final actionText = ShieldVault.text('action_cards_core');
    expect(actionText, isNotEmpty);
    expect(messages.first.content, isNot(contains(actionText)));
    expect(messages.last.content, contains('你好'));
    expect(messages.last.content, isNot(contains('不准改历史')));
  });

  test('停用记忆管线后既不注入也不整理', () async {
    await kernel.setEnabled('builtin.memory.pipeline', false);
    await send('记住以后我每天都会看书');
    await Future<void>.delayed(Duration.zero);
    expect(source.requests, hasLength(1));
    expect(source.requests.single.last.content, isNot(contains('用户喜欢猫')));
    expect(await memory.cursor(chat.id), isNull);
  });

  test('JS web 能力接管联网并保留来源', () async {
    await kernel.setEnabled('builtin.native-web', false);
    await install(
      r'''
deeply.capabilities.provide('web', {
  search: async q => [{url: 'https://example.com/web', title: '参考', snippet: '找到：' + q}]
});
''',
      ['web.provide', 'network:example.com'],
    );
    expect(kernel.caps.get<WebService>(CapKey.web), isNotNull);
    await send('今天的消息');
    expect(source.nativeWeb, [false]);
    expect(source.requests.single.last.content, contains('找到：今天的消息'));
    expect(chat.messages.last.v.pluginSources?.single['sources'], [
      {'url': 'https://example.com/web', 'title': '参考', 'site_name': 'example.com'},
    ]);
    await kernel.setEnabled('probe', false);
    expect(kernel.caps.get<WebService>(CapKey.web), isNull);
  });

  test('OpenAI 插件来源原生发请求、解出 SSE 流并写入回答', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    String? path;
    Map<String, dynamic>? body;
    server.listen((request) async {
      path = request.uri.path;
      body = jsonDecode(await utf8.decoder.bind(request).join()) as Map<String, dynamic>;
      request.response.headers.contentType = ContentType('text', 'event-stream');
      request.response.add(utf8.encode('data: {"choices":[{"delta":{"content":"插件回答"}}]}\n\ndata: [DONE]\n\n'));
      await request.response.close();
    });
    await install(
      '''
deeply.llm.registerProvider({
  id: 'relay', name: '测试来源', format: 'openai',
  baseUrl: 'http://127.0.0.1:${server.port}/v1', models: ['relay-model']
});
''',
      ['llm.provide', 'network:127.0.0.1'],
    );

    await container.read(selectedLlmProviderIdProvider.notifier).select('relay');
    await HttpOverrides.runWithHttpOverrides(() => send(), _RealHttp());
    expect(path, '/v1/chat/completions');
    expect(body?['model'], 'relay-model');
    expect(body?['stream'], isTrue);
    expect(body?['messages'], isNotEmpty);
    expect(chat.messages.last.content, '插件回答');
    expect(source.requests, isEmpty);
  });

  test('custom 来源通过 emit 返回正文、思考和用量', () async {
    await install(
      r'''
deeply.llm.registerProvider({
  id: 'custom', name: '自定义来源', format: 'custom', models: async () => ['custom-model'],
  chat: async (req, emit) => {
    if (req.segments.some(s => s.builtin && Object.prototype.hasOwnProperty.call(s, 'text'))) throw Error('读到了内置片段');
    emit({reasoning: '思考'});
    emit({delta: '自定义回答', usage: {prompt_tokens: 5, completion_tokens: 2}, done: true});
  }
});
''',
      ['llm.provide', 'network:example.com'],
    );
    await container.read(selectedLlmProviderIdProvider.notifier).select('custom');
    await send();
    expect(chat.messages.last.reasoning, '思考');
    expect(chat.messages.last.content, '自定义回答');
    expect(chat.messages.last.v.usage.single.input, 5);
    expect(source.requests, isEmpty);
  });

  test('stream.chunk 在窗口内合批，并保留收尾', () async {
    await install(
      r'''
deeply.on('stream.chunk', ctx => ({delta: '[' + ctx.delta + ']'}));
''',
      ['stream.read'],
    );
    source.respond = (_) async* {
      yield const LlmChunk(content: '甲');
      yield const LlmChunk(content: '乙');
      await Future<void>.delayed(const Duration(milliseconds: 150));
      yield const LlmChunk(content: '丙');
    };
    await send();
    expect(chat.messages.last.content, '[甲乙][丙]');
  });

  test('tools.before 直接给工具结果，tools.after 可改结果', () async {
    await install(
      r'''
deeply.tools.register({name: 'echo'}, () => '不应执行');
deeply.on('tools.before', () => deeply.stop({ok: true, content: '直接结果'}));
deeply.on('tools.after', ctx => ({...ctx, result: {...ctx.result, content: ctx.result.content + '（改写）'}}));
''',
      ['tools'],
    );
    source.respond = (round) async* {
      if (round == 1) {
        yield const LlmChunk(
          toolCallDeltas: [
            {
              'index': 0,
              'id': 'echo',
              'function': {'name': 'probe__echo', 'arguments': '{}'},
            },
          ],
        );
      } else {
        yield const LlmChunk(content: '工具轮结束');
      }
    };
    await send();
    expect(source.requests, hasLength(2));
    expect(source.requests.last.last.role, 'tool');
    expect(source.requests.last.last.content, '直接结果（改写）');
    expect(chat.messages.last.content, '工具轮结束');
  });

  test('turn.continue 带前一轮回答和 append 再发一次', () async {
    await install(
      r'''
deeply.on('turn.continue', ctx => ctx.round === 0 ? {continue: true, append: '请继续'} : null);
''',
      ['chat.read'],
    );
    source.respond = (round) async* {
      yield LlmChunk(content: round == 1 ? '甲' : '乙');
    };
    await send();
    expect(source.requests, hasLength(2));
    expect(source.requests.last[source.requests.last.length - 2].content, '甲');
    expect(source.requests.last.last.content, '请继续');
    expect(chat.messages.last.content, '甲乙');
  });

  test('send.before 和 request.send 支持 deeply.STOP', () async {
    await install(
      r'''
deeply.on('send.before', ctx => ctx.text === '丢弃' ? deeply.STOP : {text: '改写'});
deeply.on('request.send', () => deeply.STOP);
''',
      ['chat.send'],
    );
    await send('丢弃');
    expect(chat.messages, isEmpty);
    await send('本来');
    expect(chat.messages.single.content, '改写');
    expect(source.requests, isEmpty);
  });
}

class _RealHttp extends HttpOverrides {}

class _ChatFile extends ChatFile {
  _ChatFile(Directory dir) : super(dir, File('${dir.path}/unused'));
  @override
  Future<void> write(Chat chat) async {}
}

class _Source implements ModelSource {
  final requests = <List<LlmMessage>>[];
  final models = <String>[];
  final nativeWeb = <bool>[];
  final toolNames = <List<String>>[];
  Stream<LlmChunk> Function(int round) respond = (_) => Stream.value(const LlmChunk(content: '收到'));

  @override
  bool get isDemo => false;
  @override
  String get label => '测试';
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
  }) {
    models.add(model);
    nativeWeb.add(webSearch);
    toolNames.add([for (final t in tools) '${(t['function'] as Map)['name']}']);
    requests.add([...messages]);
    return respond(requests.length);
  }
}

class _FakeBundle extends CachingAssetBundle {
  _FakeBundle(this.files);
  final Map<String, String> files;
  @override
  Future<ByteData> load(String key) async {
    final text = files[key];
    if (text == null) throw FlutterError('没有资源 $key');
    final bytes = utf8.encode(text);
    return ByteData.sublistView(Uint8List.fromList(bytes));
  }
}
