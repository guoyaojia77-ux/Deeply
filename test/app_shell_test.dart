import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pocket_tavern/agent/action_log.dart';
import 'package:pocket_tavern/agent/card_parser.dart';
import 'package:pocket_tavern/chat/chat_controller.dart';
import 'package:pocket_tavern/core/settings.dart';
import 'package:pocket_tavern/core/tokens.dart';
import 'package:pocket_tavern/data/characters.dart';
import 'package:pocket_tavern/data/chat_store.dart';
import 'package:pocket_tavern/data/models.dart';
import 'package:pocket_tavern/ext/skill_pack.dart';
import 'package:pocket_tavern/ext/theme_pack.dart';
import 'package:pocket_tavern/kernel/api.dart';
import 'package:pocket_tavern/kernel/builtin/memory_store.dart';
import 'package:pocket_tavern/kernel/icons.dart';
import 'package:pocket_tavern/kernel/kernel.dart';
import 'package:pocket_tavern/kernel/message_render.dart';
import 'package:pocket_tavern/kernel/shell.dart';
import 'package:pocket_tavern/kernel/slots.dart';
import 'package:pocket_tavern/llm/model_source.dart';
import 'package:pocket_tavern/llm/providers.dart';
import 'package:pocket_tavern/memory/v3/store.dart';
import 'package:pocket_tavern/pets/pet_pack.dart';
import 'package:pocket_tavern/plugins/host.dart';
import 'package:pocket_tavern/plugins/manifest.dart';
import 'package:pocket_tavern/plugins/plugin_ui.dart';
import 'package:pocket_tavern/plugins/store.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart';

const _fontFamily = 'TestChineseFont';

Future<void> _loadRenderFonts() async {
  final font = File(
    Platform.environment['M3_FONT'] ??
        (Platform.isWindows
            ? r'C:\Windows\Fonts\msyh.ttc'
            : '/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc'),
  );
  if (font.existsSync()) {
    final bytes = ByteData.sublistView(font.readAsBytesSync());
    final loader = FontLoader(_fontFamily)..addFont(Future.value(bytes));
    await loader.load();
  }
  final icons = FontLoader('MaterialIcons')..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
  await icons.load();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late ProviderContainer container;
  late PluginHost host;
  late KernelImpl kernel;
  late SqliteMemoryStore memory;
  late IconRegistry icons;
  late Character guardian;
  late Chat guardianChat;
  var containerDisposed = false;

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'webSearch': true,
      'compressAt': 0,
      'aiDirectActions': true,
      'petOn': false,
      'motion': false,
    });
    final prefs = await SharedPreferences.getInstance();
    tempDir = await Directory.systemTemp.createTemp('deeply-app-shell-');
    addTearDown(() async {
      try {
        if (tempDir.existsSync()) await tempDir.delete(recursive: true);
      } catch (_) {}
    });
    final store = await PluginStore.open(tempDir.path);
    memory = SqliteMemoryStore(sqlite3.openInMemory());
    addTearDown(memory.close);

    guardian = Character(
      id: 'char-gushou',
      name: '顾守',
      kind: 'rp',
      description: '雪夜林间始终在等你归来的人',
      firstMes: '主人，你来了。',
    );
    guardianChat = Chat(
      id: 'chat-gushou',
      mode: 'rp',
      title: '顾守',
      characterId: guardian.id,
      messages: [
        Msg(
          id: 'm1',
          role: 'assistant',
          content: '主人，你来了。',
          at: DateTime(2026, 11, 10, 8, 30),
        ),
      ],
    );

    icons = IconRegistry();
    final slots = SlotRegistry();
    final styles = StyleSheet();

    container = ProviderContainer(
      overrides: [
        prefsProvider.overrideWithValue(prefs),
        slotsProvider.overrideWithValue(slots),
        stylesProvider.overrideWithValue(styles),
        iconsProvider.overrideWithValue(icons),
        shellChatActiveProvider.overrideWith((ref) => ref.watch(currentChatProvider) != null),
        promptClockProvider.overrideWithValue(() => DateTime(2026, 12, 9, 2, 41)),
        nativeMemoryStoreProvider.overrideWith((_) async => memory),
        kernelPluginsProvider.overrideWith((ref) => ref.watch(kernelProvider)),
        renderersProvider.overrideWith(
          (ref) => ref.watch(kernelProvider).caps.all<MessageRenderer>(CapKey.renderMessage),
        ),
        initialChatsProvider.overrideWithValue([guardianChat]),
        chatFileProvider.overrideWithValue(_ChatFile(tempDir)),
        characterFileProvider.overrideWithValue(_CharFile(tempDir)),
        initialBookProvider.overrideWithValue(CharacterBook(characters: [guardian], personas: const [])),
        skillStoreProvider.overrideWithValue(SkillStore(tempDir, {})),
        themeStoreProvider.overrideWithValue(ThemeStore(tempDir, {})),
        petStoreProvider.overrideWithValue(PetStore(tempDir)),
        usesSiteProvider.overrideWithValue(false),
        modelSourceProvider.overrideWithValue(_FakeSource()),
        modelListProvider.overrideWith((_) async => [defaultModel]),
        pluginStoreProvider.overrideWithValue(store),
      ],
    );
    containerDisposed = false;
    addTearDown(() {
      if (!containerDisposed) {
        containerDisposed = true;
        container.dispose();
      }
    });

    kernel = container.read(kernelProvider);
    await container.read(nativeMemoryStoreProvider.future);
    await Future<void>.delayed(Duration.zero);
    host = container.read(pluginHostProvider.notifier);
    await host.ready;
    container.read(genProvider);
  });

  Future<InstalledPlugin> installBundled(String id) async {
    final directory = Directory('plugins/$id');
    final manifest = PluginManifest.parse(
      jsonDecode(await File('${directory.path}/plugin.json').readAsString()) as Map<String, dynamic>,
    );
    final assets = <String, Uint8List>{};
    await for (final entity in directory.list(recursive: true)) {
      if (entity is File) {
        final rel = entity.path.substring(directory.path.length + 1).replaceAll('\\', '/');
        assets[rel] = await entity.readAsBytes();
      }
    }
    return host.install(PluginPackage(manifest, assets));
  }

  Future<InstalledPlugin> installInline(
    String id,
    String name,
    String code,
    List<String> permissions,
  ) async {
    final manifest = PluginManifest.parse({
      'api': 2,
      'id': id,
      'name': name,
      'version': '1.0.0',
      'main': 'main.js',
      'permissions': permissions,
    });
    return host.install(PluginPackage(manifest, {'main.js': Uint8List.fromList(utf8.encode(code))}));
  }

  Future<void> pumpUntil(WidgetTester tester, bool Function() check, {int maxTicks = 120}) async {
    for (var i = 0; i < maxTicks; i++) {
      if (check()) return;
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
      await tester.pump();
    }
    fail('等待条件超时');
  }

  Future<void> disposeTree(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    if (!containerDisposed) {
      containerDisposed = true;
      container.dispose();
    }
    await tester.pump(const Duration(seconds: 5));
  }

  Widget wrapShell({bool withFont = false, Tok? tok, Widget? child}) {
    final baseTheme = buildTheme(tok ?? Tok.light, 16);
    final theme = withFont
        ? baseTheme.copyWith(
            textTheme: baseTheme.textTheme.apply(fontFamily: _fontFamily),
          )
        : baseTheme;
    return UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: theme,
        home: PluginUiBridge(child: child ?? const AppShellHost()),
      ),
    );
  }

  testWidgets('外壳切换与恢复：默认外壳 -> 关闭内置外壳由插件接管 -> 双关显示恢复页 -> 停用插件回内置外壳', (tester) async {
    await tester.pumpWidget(wrapShell());
    await tester.pump();

    // 默认是内置外壳（原主页）
    expect(find.text('陪我聊'), findsOneWidget);
    expect(find.text('演故事'), findsOneWidget);
    expect(kernel.isEnabled('builtin.shell'), isTrue);

    // 安装判据插件：接管主页
    await tester.runAsync(() async {
      await installBundled('home-guardian');
      await host.setSetting('home-guardian', 'fixedTime', '2026-12-09T02:41:00');
    });
    await pumpUntil(tester, () => find.text('顾守').evaluate().isNotEmpty);
    expect(find.text('第 30 天'), findsOneWidget);
    expect(find.text('主人，你来了。'), findsOneWidget);
    expect(find.text('02:41'), findsOneWidget);
    expect(find.text('12月9日 星期三'), findsOneWidget);
    expect(find.text('陪我聊'), findsNothing);

    // 关闭内置外壳：插件外壳仍然正常工作
    await tester.runAsync(() => kernel.setEnabled('builtin.shell', false));
    await tester.pump();
    expect(kernel.isEnabled('builtin.shell'), isFalse);
    expect(find.text('顾守'), findsOneWidget);

    // 同时停用插件外壳：出现明确恢复页（不白屏/不崩溃）
    await tester.runAsync(() => kernel.setEnabled('home-guardian', false));
    await tester.pump();
    expect(find.text('当前没有启用应用外壳'), findsOneWidget);
    expect(find.text('恢复默认外壳'), findsOneWidget);

    // 点击恢复默认外壳：回到内置主页
    await tester.tap(find.text('恢复默认外壳'));
    await pumpUntil(tester, () => find.text('陪我聊').evaluate().isNotEmpty);
    expect(kernel.isEnabled('builtin.shell'), isTrue);
    expect(find.text('陪我聊'), findsOneWidget);

    // 重新启用插件再停用插件：自动退回内置外壳
    await tester.runAsync(() => kernel.setEnabled('home-guardian', true));
    await pumpUntil(tester, () => find.text('顾守').evaluate().isNotEmpty);
    await tester.runAsync(() => kernel.setEnabled('home-guardian', false));
    await pumpUntil(tester, () => find.text('陪我聊').evaluate().isNotEmpty);
    expect(find.text('陪我聊'), findsOneWidget);
    await disposeTree(tester);
  });

  testWidgets('判据插件页面渲染与真实跳转：胶囊切页、开记忆、开设置、开抽屉、进对话', (tester) async {
    tester.view.physicalSize = const Size(390 * 2, 844 * 2);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(wrapShell());
    await tester.runAsync(() async {
      await installBundled('home-guardian');
      await host.setSetting('home-guardian', 'fixedTime', '2026-12-09T02:41:00');
    });
    await pumpUntil(tester, () => find.text('顾守').evaluate().isNotEmpty);

    // 底部胶囊三项齐全
    expect(find.text('主页'), findsOneWidget);
    expect(find.text('卡片'), findsOneWidget);
    expect(find.text('图片'), findsOneWidget);

    // 点击「卡片」切到内置角色库页
    await tester.tap(find.text('卡片'));
    await pumpUntil(tester, () => find.text('和 AI 聊着建角色').evaluate().isNotEmpty);
    expect(find.text('和 AI 聊着建角色'), findsOneWidget);

    // 点击「主页」切回守望主页
    await tester.tap(find.text('主页'));
    await pumpUntil(tester, () => find.text('主人，你来了。').evaluate().isNotEmpty);
    expect(find.text('主人，你来了。'), findsOneWidget);

    // 点击「记忆」弹出记忆中心
    await tester.tap(find.text('记忆'));
    await pumpUntil(tester, () => find.text('记忆中心').evaluate().isNotEmpty);
    expect(find.text('记忆中心'), findsOneWidget);
    Navigator.of(tester.element(find.text('记忆中心'))).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    // 点击右上设置图标弹出设置页
    await tester.tap(find.byTooltip('设置'));
    await pumpUntil(tester, () => find.text('站点账户').evaluate().isNotEmpty);
    Navigator.of(tester.element(find.text('站点账户'))).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    // 点击「对话」打开左侧抽屉
    await tester.tap(find.text('对话'));
    await pumpUntil(tester, () => find.text('新对话').evaluate().isNotEmpty);
    expect(find.text('新对话'), findsOneWidget);
    Navigator.of(tester.element(find.text('新对话'))).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    // 点击「聊天」进入与顾守的对话
    expect(container.read(currentChatProvider), isNull);
    await tester.tap(find.text('聊天'));
    await pumpUntil(tester, () => container.read(currentChatProvider) == guardianChat.id);
    expect(container.read(currentChatProvider), guardianChat.id);
    await disposeTree(tester);
  });

  testWidgets('页面增删：deeply.pages.remove 隐藏页面，停用插件后自动恢复', (tester) async {
    await tester.pumpWidget(wrapShell());
    expect(findShellPage(kernel.caps, 'images'), isNotNull);

    await tester.runAsync(() async {
      await installInline(
        'page-editor',
        '页面裁剪',
        '''
deeply.pages.register({
  id: 'custom.note',
  title: '灵感墙',
  icon: 'sparkle',
  node: { type: 'page', children: [{ type: 'text', props: { text: '我的自定义页面' } }] }
});
deeply.pages.remove('images');
''',
        ['pages'],
      );
    });
    await pumpUntil(tester, () => findShellPage(kernel.caps, 'custom.note') != null);
    expect(findShellPage(kernel.caps, 'images'), isNull);

    // 停用后自定义页撤销、被隐藏页自动恢复
    await tester.runAsync(() => kernel.setEnabled('page-editor', false));
    await tester.pump();
    expect(findShellPage(kernel.caps, 'custom.note'), isNull);
    expect(findShellPage(kernel.caps, 'images'), isNotNull);
    await disposeTree(tester);
  });

  testWidgets('图标覆盖与撤销：setIcons 替换内置 AppIcon，停用或传空对象恢复默认', (tester) async {
    await tester.pumpWidget(
      wrapShell(
        child: const Scaffold(
          body: Center(
            child: AppIcon(AppIconKey.navMenu, size: 24),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byIcon(Icons.notes_rounded), findsOneWidget);

    await tester.runAsync(() async {
      await installInline(
        'icon-pack',
        '图标包',
        '''
deeply.appearance.setIcons({ 'nav.menu': 'sparkle', 'settings': 'tune' });
''',
        ['appearance'],
      );
    });
    await pumpUntil(tester, () => icons.resolve(AppIconKey.navMenu)?.value == 'sparkle');
    await tester.pump();
    expect(find.byIcon(Icons.auto_awesome_outlined), findsOneWidget);
    expect(icons.snapshot()['settings'], 'tune');

    // 停用插件后图标自动撤销恢复默认
    await tester.runAsync(() => kernel.setEnabled('icon-pack', false));
    await tester.pump();
    expect(icons.resolve(AppIconKey.navMenu), isNull);
    expect(find.byIcon(Icons.notes_rounded), findsOneWidget);
    await disposeTree(tester);
  });

  testWidgets('AI 操作卡 plugin 域：安装运行时插件、更新 home-guardian 去掉图片页、回执撤销全部还原', (tester) async {
    await tester.pumpWidget(wrapShell());
    await tester.pump(const Duration(milliseconds: 50));
    await tester.idle();
    final log = container.read(actionLogProvider.notifier);

    // 1. AI 生成全新插件并安装
    final createText = '''
```deeply-plugin
{
  "op": "create",
  "manifest": {
    "api": 2,
    "id": "ai-mini-home",
    "name": "AI 极简主页",
    "version": "1.0.0",
    "main": "main.js",
    "permissions": ["shell", "pages"]
  },
  "main": "deeply.pages.register({ id: 'ai.home', title: '极简', node: { type: 'page', children: [{ type: 'text', props: { text: '来自 AI 操作卡的主页' } }] } }); deeply.shell.setHome('ai.home');"
}
```
''';
    final createMsg = Msg(id: 'ai-m1', role: 'assistant', content: createText);
    final createCards = parseActionCards(createText);
    expect(createCards, hasLength(1));
    expect(createCards.single.fence, 'plugin');

    late String createStatus;
    await tester.runAsync(() async {
      createStatus = await log.execute(guardianChat, createMsg, createCards.single, confirmed: true);
    });
    expect(createStatus, 'applied');
    await pumpUntil(tester, () => find.text('来自 AI 操作卡的主页').evaluate().isNotEmpty);

    // 撤销安装 -> 插件被卸载，回到内置主页
    final createId = actionCardId(createMsg.id, createMsg.cur, createCards.single, createText);
    late String? undoErr;
    await tester.runAsync(() async {
      undoErr = await log.undo(createId);
    });
    expect(undoErr, isNull);
    await pumpUntil(tester, () => find.text('陪我聊').evaluate().isNotEmpty);
    expect(container.read(pluginHostProvider).plugins.containsKey('ai-mini-home'), isFalse);
    expect(find.text('陪我聊'), findsOneWidget);

    // 2. 安装 home-guardian 后，AI 用操作卡改它去掉「图片」标签，再撤销恢复「图片」标签
    await tester.runAsync(() async {
      await installBundled('home-guardian');
      await host.setSetting('home-guardian', 'fixedTime', '2026-12-09T02:41:00');
    });
    await pumpUntil(tester, () => find.text('图片').evaluate().isNotEmpty);

    final origMain = File('plugins/home-guardian/main.js').readAsStringSync().replaceAll('\r\n', '\n');
    final editedMain = origMain.replaceAll(
      "if (cfg.showImagesTab !== false) {\n    items.push({ pageId: 'images', label: '图片', icon: 'image' });\n  }",
      "// AI 已移除图片标签",
    );
    expect(editedMain, isNot(origMain));
    final updatePayload = jsonEncode({
      'op': 'update',
      'id': 'home-guardian',
      'main': editedMain,
    });
    final updateText = '```deeply-plugin\n$updatePayload\n```';
    final updateMsg = Msg(id: 'ai-m2', role: 'assistant', content: updateText);
    final updateCards = parseActionCards(updateText);
    expect(updateCards, hasLength(1));

    late String updateStatus;
    await tester.runAsync(() async {
      updateStatus = await log.execute(guardianChat, updateMsg, updateCards.single, confirmed: true);
    });
    expect(updateStatus, 'applied');
    await pumpUntil(tester, () => find.text('图片').evaluate().isEmpty && find.text('卡片').evaluate().isNotEmpty);
    expect(find.text('图片'), findsNothing);
    expect(find.text('卡片'), findsOneWidget);

    // 撤销更新 -> 恢复上一版，「图片」标签回来
    final updateId = actionCardId(updateMsg.id, updateMsg.cur, updateCards.single, updateText);
    await tester.runAsync(() async {
      undoErr = await log.undo(updateId);
    });
    expect(undoErr, isNull);
    await pumpUntil(tester, () => find.text('图片').evaluate().isNotEmpty);
    expect(find.text('图片'), findsOneWidget);
    await disposeTree(tester);
  });

  testWidgets('插件页报错回退：不吞错，展示错误原文与插件名，点击「回到内置主页」恢复', (tester) async {
    await tester.pumpWidget(wrapShell());
    await tester.runAsync(() async {
      await installInline(
        'broken-home',
        '故障测试插件',
        '''
deeply.pages.register({
  id: 'broken.home',
  title: '故障页',
  render: async function () {
    throw new Error('模拟渲染崩溃: boom-16A');
  }
});
deeply.shell.setHome('broken.home');
''',
        ['shell', 'pages'],
      );
    });

    await pumpUntil(tester, () => find.text('插件页面渲染失败').evaluate().isNotEmpty);
    expect(find.textContaining('故障测试插件'), findsOneWidget);
    expect(find.textContaining('模拟渲染崩溃: boom-16A'), findsOneWidget);
    expect(find.text('回到内置主页'), findsOneWidget);

    await tester.tap(find.text('回到内置主页'));
    await pumpUntil(tester, () => find.text('陪我聊').evaluate().isNotEmpty);
    expect(find.text('陪我聊'), findsOneWidget);
    await disposeTree(tester);
  });

  testWidgets('生成判据插件效果图截图到 docs/整合/截图-16A/home-guardian.png', (tester) async {
    await tester.runAsync(_loadRenderFonts);
    tester.view.physicalSize = const Size(390 * 2, 844 * 2);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);

    final boundaryKey = GlobalKey();
    await tester.pumpWidget(
      wrapShell(
        withFont: true,
        child: RepaintBoundary(
          key: boundaryKey,
          child: const AppShellHost(),
        ),
      ),
    );

    await tester.runAsync(() async {
      await installBundled('home-guardian');
      await host.setSetting('home-guardian', 'fixedTime', '2026-12-09T02:41:00');
    });
    await pumpUntil(tester, () => find.text('顾守').evaluate().isNotEmpty);
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.text('12月9日 星期三'), findsOneWidget);
    expect(find.text('02:41'), findsOneWidget);
    expect(find.text('顾守'), findsOneWidget);
    expect(find.text('第 30 天'), findsOneWidget);
    expect(find.text('主人，你来了。'), findsOneWidget);
    expect(find.text('记忆'), findsOneWidget);
    expect(find.text('对话'), findsOneWidget);
    expect(find.text('聊天'), findsOneWidget);
    expect(find.text('主页'), findsOneWidget);
    expect(find.text('卡片'), findsOneWidget);
    expect(find.text('图片'), findsOneWidget);

    await tester.runAsync(() async {
      final boundary = boundaryKey.currentContext!.findRenderObject() as RenderRepaintBoundary;
      final image = await boundary.toImage(pixelRatio: 2.0);
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      final outFile = File('docs/整合/截图-16A/home-guardian.png');
      await outFile.parent.create(recursive: true);
      await outFile.writeAsBytes(byteData!.buffer.asUint8List());
    });

    final outFile = File('docs/整合/截图-16A/home-guardian.png');
    expect(outFile.existsSync(), isTrue);
    expect(outFile.lengthSync(), greaterThan(5000));
    await disposeTree(tester);
  });

  testWidgets('判据插件多尺寸与 1.3 倍字号适配：800x600、360x640、390x844 均不溢出', (tester) async {
    await tester.runAsync(() async {
      await installBundled('home-guardian');
      await host.setSetting('home-guardian', 'fixedTime', '2026-12-09T02:41:00');
    });

    final sizes = <(String, Size)>[
      ('800x600', const Size(800, 600)),
      ('360x640', const Size(360, 640)),
      ('390x844', const Size(390, 844)),
    ];
    addTearDown(tester.view.reset);

    for (final (label, logicalSize) in sizes) {
      for (final scale in [1.0, 1.3]) {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = logicalSize;
        await tester.pumpWidget(
          wrapShell(
            child: MediaQuery(
              data: MediaQueryData(
                size: logicalSize,
                textScaler: TextScaler.linear(scale),
              ),
              child: const AppShellHost(),
            ),
          ),
        );
        await pumpUntil(tester, () => find.text('顾守').evaluate().isNotEmpty);
        await tester.pump();
        expect(tester.takeException(), isNull, reason: 'size=$label scale=$scale');
        expect(find.text('顾守'), findsOneWidget, reason: 'size=$label scale=$scale');
        expect(find.text('主页'), findsOneWidget, reason: 'size=$label scale=$scale');
      }
    }
    await disposeTree(tester);
  });
}

class _ChatFile extends ChatFile {
  _ChatFile(Directory dir) : super(dir, File('${dir.path}/unused'));
  @override
  Future<void> write(Chat chat) async {}
}

class _CharFile extends CharacterFile {
  _CharFile(super.dir);
  @override
  Future<void> save(CharacterBook book) async {}
}

class _FakeSource implements ModelSource {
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
  }) => Stream.value(const LlmChunk(content: '收到'));
}
