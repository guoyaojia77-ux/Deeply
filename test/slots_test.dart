import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pocket_tavern/characters/character_editor.dart';
import 'package:pocket_tavern/characters/companion_page.dart';
import 'package:pocket_tavern/chat/chat_controller.dart';
import 'package:pocket_tavern/chat/chat_drawer.dart';
import 'package:pocket_tavern/chat/chat_screen.dart';
import 'package:pocket_tavern/chat/composer.dart';
import 'package:pocket_tavern/chat/message_view.dart';
import 'package:pocket_tavern/chat/model_popover.dart';
import 'package:pocket_tavern/core/edge.dart';
import 'package:pocket_tavern/core/settings.dart';
import 'package:pocket_tavern/core/sheet.dart';
import 'package:pocket_tavern/core/tokens.dart';
import 'package:pocket_tavern/core/widgets.dart';
import 'package:pocket_tavern/data/characters.dart';
import 'package:pocket_tavern/data/chat_store.dart';
import 'package:pocket_tavern/data/models.dart';
import 'package:pocket_tavern/ext/skill_pack.dart';
import 'package:pocket_tavern/ext/theme_pack.dart';
import 'package:pocket_tavern/kernel/api.dart';
import 'package:pocket_tavern/kernel/message_render.dart';
import 'package:pocket_tavern/kernel/slots.dart';
import 'package:pocket_tavern/kernel/ui_schema.dart';
import 'package:pocket_tavern/kernel/ui_sheet.dart';
import 'package:pocket_tavern/llm/demo_source.dart';
import 'package:pocket_tavern/llm/providers.dart';
import 'package:pocket_tavern/pets/pet_pack.dart';
import 'package:pocket_tavern/plugins/plugin_ui.dart';
import 'package:pocket_tavern/settings/settings_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _font = 'V2 Chinese';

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

Future<void> _loadFonts() async {
  final font = File(
    Platform.environment['M3_FONT'] ??
        (Platform.isWindows
            ? r'C:\Windows\Fonts\msyh.ttc'
            : '/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc'),
  );
  if (font.existsSync()) {
    final bytes = ByteData.sublistView(font.readAsBytesSync());
    final loader = FontLoader(_font)..addFont(Future.value(bytes));
    await loader.load();
    final monoFile = File(Platform.isWindows ? r'C:\Windows\Fonts\consola.ttf' : '');
    final monoBytes = monoFile.existsSync() ? ByteData.sublistView(monoFile.readAsBytesSync()) : bytes;
    final mono = FontLoader('monospace')
      ..addFont(Future.value(monoBytes))
      ..addFont(Future.value(bytes));
    await mono.load();
  }
  final serif = FontLoader(serifFamily)..addFont(rootBundle.load('assets/fonts/PoemSerif.otf'));
  await serif.load();
  final icons = FontLoader('MaterialIcons')..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
  await icons.load();
}

Future<ProviderContainer> _makeContainer({
  List<Chat> chats = const [],
  String? openChatId,
  SlotRegistry? slots,
  StyleSheet? styles,
  List<MessageRenderer>? renderers,
}) async {
  SharedPreferences.setMockInitialValues({'petOn': false, 'motion': false, 'promoSeen': true});
  final prefs = await SharedPreferences.getInstance();
  final container = ProviderContainer(
    overrides: [
      prefsProvider.overrideWithValue(prefs),
      initialChatsProvider.overrideWithValue(chats),
      chatFileProvider.overrideWithValue(_MemChatFile()),
      characterFileProvider.overrideWithValue(_MemCharFile()),
      skillStoreProvider.overrideWithValue(SkillStore(Directory('.'), {})),
      themeStoreProvider.overrideWithValue(ThemeStore(Directory('.'), {})),
      petListProvider.overrideWith((_) async => const <PetInfo>[]),
      modelSourceProvider.overrideWithValue(DemoSource()),
      if (slots != null) slotsProvider.overrideWithValue(slots),
      if (styles != null) stylesProvider.overrideWithValue(styles),
      if (renderers != null) renderersProvider.overrideWithValue(renderers),
    ],
  );
  if (openChatId != null) {
    container.read(currentChatProvider.notifier).open(openChatId);
  }
  return container;
}

Future<void> _saveShot(WidgetTester tester, GlobalKey key, String filename) async {
  final outDir = Directory('docs/整合/截图-v2')..createSync(recursive: true);
  await tester.pumpAndSettle();
  expect(tester.takeException(), isNull);
  await tester.runAsync(() async {
    final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final img = await boundary.toImage(pixelRatio: 2);
    try {
      final png = (await img.toByteData(format: ui.ImageByteFormat.png))!;
      File('${outDir.path}/$filename').writeAsBytesSync(png.buffer.asUint8List());
    } finally {
      img.dispose();
    }
  });
}

void main() {
  testWidgets('SlotHost 动态刷新、按 order 排序、撤销恢复为空、异常隔离', (tester) async {
    final slots = SlotRegistry();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [slotsProvider.overrideWithValue(slots)],
        child: MaterialApp(
          theme: buildTheme(Tok.light, 16),
          home: const Scaffold(
            body: SlotHost(slot: SlotId.homeCards, padding: EdgeInsets.all(16)),
          ),
        ),
      ),
    );
    expect(tester.getSize(find.byType(SlotHost)), Size.zero);

    final d2 = slots.contribute(
      SlotId.homeCards,
      SlotContribution(id: 'b', owner: 'p2', order: 20, build: (_, _) => const Text('第二')),
    );
    final d1 = slots.contribute(
      SlotId.homeCards,
      SlotContribution(id: 'a', owner: 'p1', order: 10, build: (_, _) => const Text('第一')),
    );
    slots.contribute(
      SlotId.homeCards,
      SlotContribution(id: 'bad', owner: 'p3', order: 15, build: (_, _) => throw StateError('boom')),
    );
    await tester.pump();
    expect(find.text('第一'), findsOneWidget);
    expect(find.text('第二'), findsOneWidget);
    expect(tester.getTopLeft(find.text('第一')).dy, lessThan(tester.getTopLeft(find.text('第二')).dy));

    d1();
    await tester.pump();
    expect(find.text('第一'), findsNothing);
    expect(find.text('第二'), findsOneWidget);

    d2();
    await tester.pump();
    expect(find.text('第二'), findsNothing);
    expect(tester.getSize(find.byType(SlotHost)), Size.zero);
  });

  testWidgets('14 个插槽位置与 ctx 契约完整接入（含菜单插槽）', (tester) async {
    final slots = SlotRegistry();
    final capturedCtx = <String, Map<String, Object?>>{};
    var plusTapped = false;
    var msgActionTapped = false;

    void regWidget(String slot, String label) {
      slots.contribute(
        slot,
        SlotContribution(
          id: slot,
          owner: 'test',
          build: (_, ctx) {
            capturedCtx[slot] = Map.of(ctx);
            return Text(label);
          },
        ),
      );
    }

    regWidget(SlotId.homeHeader, 'S:home.header');
    regWidget(SlotId.homeCards, 'S:home.cards');
    regWidget(SlotId.drawerTop, 'S:drawer.top');
    regWidget(SlotId.drawerBottom, 'S:drawer.bottom');
    regWidget(SlotId.chatHeaderActions, 'S:chat.header');
    regWidget(SlotId.chatBanner, 'S:chat.banner');
    regWidget(SlotId.messageHeader, 'S:msg.header');
    regWidget(SlotId.messageFooter, 'S:msg.footer');
    regWidget(SlotId.composerToolbar, 'S:composer.toolbar');
    regWidget(SlotId.settingsSections, 'S:settings.sections');
    regWidget(SlotId.characterPanel, 'S:character.panel');
    slots.contribute(
      SlotId.overlay,
      SlotContribution(
        id: 'ov',
        owner: 'test',
        build: (_, ctx) {
          capturedCtx[SlotId.overlay] = Map.of(ctx);
          return const Positioned(right: 12, bottom: 160, child: Text('S:overlay'));
        },
      ),
    );
    slots.contribute(
      SlotId.messageActions,
      SlotContribution(
        id: 'ma',
        owner: 'test',
        menuItems: (ctx) {
          capturedCtx[SlotId.messageActions] = Map.of(ctx);
          return [
            SlotMenuItem(
              label: 'S:msg.action',
              sub: '插件消息菜单',
              onTap: (_) => msgActionTapped = true,
            ),
          ];
        },
      ),
    );
    slots.contribute(
      SlotId.composerPlus,
      SlotContribution(
        id: 'cp',
        owner: 'test',
        menuItems: (ctx) {
          capturedCtx[SlotId.composerPlus] = Map.of(ctx);
          return [
            SlotMenuItem(
              label: 'S:plus.item',
              sub: '插件加号项',
              onTap: (_) => plusTapped = true,
            ),
          ];
        },
      ),
    );

    // 1. 首页：home.header / home.cards / overlay / drawer.top / drawer.bottom
    final homeContainer = await _makeContainer(slots: slots);
    addTearDown(homeContainer.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: homeContainer,
        child: MaterialApp(theme: buildTheme(Tok.light, 16), home: const ChatScreen()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('S:home.header'), findsOneWidget);
    expect(find.text('S:home.cards'), findsOneWidget);
    expect(find.text('S:overlay'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.notes_rounded));
    await tester.pumpAndSettle();
    expect(find.byType(ChatDrawer), findsOneWidget);
    expect(find.text('S:drawer.top'), findsOneWidget);
    expect(find.text('S:drawer.bottom'), findsOneWidget);

    // 卸载首页（关闭抽屉和 EdgeReporter），再挂载对话页
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();

    // 2. 对话页：chat.header.actions / chat.banner / message.header / message.footer / message.actions / composer.toolbar / composer.plus
    final chat = Chat(
      id: 'c1',
      mode: 'ask',
      title: '插槽验证',
      messages: [
        Msg(id: 'm1', role: 'user', content: '你好'),
        Msg(id: 'm2', role: 'assistant', content: '世界'),
      ],
    );
    final chatContainer = await _makeContainer(chats: [chat], openChatId: 'c1', slots: slots);
    addTearDown(chatContainer.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: chatContainer,
        child: MaterialApp(theme: buildTheme(Tok.light, 16), home: const ChatScreen()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('S:chat.header'), findsOneWidget);
    expect(capturedCtx[SlotId.chatHeaderActions], {'chatId': 'c1', 'mode': 'ask'});
    expect(find.text('S:chat.banner'), findsOneWidget);
    expect(capturedCtx[SlotId.chatBanner], {'chatId': 'c1'});
    expect(find.text('S:msg.header'), findsNWidgets(2));
    expect(find.text('S:msg.footer'), findsNWidgets(2));
    expect(capturedCtx[SlotId.messageFooter]?['chatId'], 'c1');
    expect(find.text('S:composer.toolbar'), findsOneWidget);
    expect(capturedCtx[SlotId.composerToolbar], {'chatId': 'c1', 'input': ''});

    // 长按消息触发 message.actions
    await tester.longPress(find.text('你好'));
    await tester.pumpAndSettle();
    expect(find.text('S:msg.action'), findsOneWidget);
    expect(capturedCtx[SlotId.messageActions], {'chatId': 'c1', 'messageId': 'm1', 'role': 'user', 'text': '你好'});
    await tester.tap(find.text('S:msg.action'));
    await tester.pumpAndSettle();
    expect(msgActionTapped, isTrue);

    // 点 ＋ 触发 composer.plus
    await tester.tap(find.byIcon(Icons.attach_file_rounded));
    await tester.pumpAndSettle();
    expect(find.text('S:plus.item'), findsOneWidget);
    expect(capturedCtx[SlotId.composerPlus], {'chatId': 'c1', 'input': ''});
    await tester.tap(find.text('S:plus.item'));
    await tester.pumpAndSettle();
    expect(plusTapped, isTrue);

    // 3. 设置页：settings.sections
    showSettings(tester.element(find.byType(Scaffold).last));
    await tester.pumpAndSettle();
    await tester.dragUntilVisible(
      find.text('S:settings.sections'),
      find.byKey(const PageStorageKey('settings-list')),
      const Offset(0, -240),
    );
    expect(find.text('S:settings.sections'), findsOneWidget);

    // 4. 角色编辑页 & 陪聊伙伴页：character.panel
    final nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: chatContainer,
        child: MaterialApp(
          navigatorKey: nav,
          theme: buildTheme(Tok.light, 16),
          home: const Scaffold(body: SizedBox.shrink()),
        ),
      ),
    );
    openCharacterEditor(nav.currentContext!, ch: Character(id: 'char-42', name: '林清'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('S:character.panel'), 240, scrollable: find.byType(Scrollable).first);
    expect(find.text('S:character.panel'), findsOneWidget);
    expect(capturedCtx[SlotId.characterPanel], {'characterId': 'char-42'});

    nav.currentState!.pop();
    await tester.pumpAndSettle();
    openCompanionPage(nav.currentContext!);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('S:character.panel'), 240, scrollable: find.byType(Scrollable).first);
    expect(find.text('S:character.panel'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('7 个组件样式覆盖生效并在停用撤销后恢复默认', (tester) async {
    final styles = StyleSheet();
    final container = await _makeContainer(styles: styles);
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: buildTheme(Tok.light, 16),
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  UserBubble(msg: Msg(id: 'u1', role: 'user', content: '用户话'), chatId: 'c', fontSize: 16),
                  AssistantMessage(
                    msg: Msg(id: 'a1', role: 'assistant', content: '助手话'),
                    chatId: 'c',
                    fontSize: 16,
                    streaming: false,
                    isLast: true,
                    onRetry: () {},
                    onSwitch: (_) {},
                  ),
                  const SheetSection(children: [Text('卡片内容')]),
                  const SheetSurface(inset: true, child: Text('弹层内容')),
                  PrimaryButton(label: '主操作', onTap: () {}),
                  const Composer(),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final d1 = styles.setStyle(StyleComponent.buttonPrimary, {'bg': '#112233', 'radius': 24}, owner: 'theme-x');
    final d2 = styles.setStyle(StyleComponent.card, {'bg': '#FFF4E6', 'border': '#FFB74D', 'radius': 8}, owner: 'theme-x');
    final d3 = styles.setStyle(StyleComponent.bubbleUser, {'bg': '#DCEEFF', 'fg': '#0D2A4A', 'radius': 10}, owner: 'theme-x');
    final d4 = styles.setStyle(StyleComponent.bubbleAssistant, {'bg': '#F6F0FF', 'padding': 14}, owner: 'theme-x');
    final d5 = styles.setStyle(StyleComponent.sheet, {'bg': '#F0F7F4', 'radius': 18}, owner: 'theme-x');
    final d6 = styles.setStyle(StyleComponent.composer, {'bg': '#EEF2FF', 'radius': 14}, owner: 'theme-x');
    final d7 = styles.setStyle(StyleComponent.topbar, {'bg': '#FFF8E1'}, owner: 'theme-x');
    await tester.pumpAndSettle();

    bool hasContainerColor(Finder scope, Color expected) {
      final containers = tester.widgetList<Container>(find.descendant(of: scope, matching: find.byType(Container)));
      return containers.any((c) {
        final d = c.decoration;
        return d is BoxDecoration && d.color == expected;
      });
    }

    expect(hasContainerColor(find.byType(PrimaryButton), const Color(0xFF112233)), isTrue);
    expect(hasContainerColor(find.byType(SheetSection), const Color(0xFFFFF4E6)), isTrue);
    expect(hasContainerColor(find.byType(UserBubble), const Color(0xFFDCEEFF)), isTrue);
    expect(hasContainerColor(find.byType(AssistantMessage), const Color(0xFFF6F0FF)), isTrue);
    expect(styles.styleOf(StyleComponent.topbar)?['bg'], '#FFF8E1');

    // 停用撤销后全部恢复
    for (final d in [d1, d2, d3, d4, d5, d6, d7]) {
      d();
    }
    await tester.pumpAndSettle();
    expect(hasContainerColor(find.byType(PrimaryButton), const Color(0xFF112233)), isFalse);
    expect(hasContainerColor(find.byType(SheetSection), const Color(0xFFFFF4E6)), isFalse);
    expect(hasContainerColor(find.byType(UserBubble), const Color(0xFFDCEEFF)), isFalse);
    expect(styles.styleOf(StyleComponent.topbar), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('PluginListSection 合并显示内置（标内置、不可删）与 JS 插件，开关回调 onToggleEnabled', (tester) async {
    final toggled = <(String, bool)>[];
    final pinger = Pinger();
    var items = [
      const PluginInfo(id: 'builtin.memory', name: '记忆', description: '记住重要信息', builtin: true, enabled: true),
      const PluginInfo(id: 'builtin.native-web', name: '联网搜索', description: '官方模型实时检索', builtin: true, enabled: false),
      const PluginInfo(id: 'js.notes', name: '便签本', description: '随时记一笔', builtin: false, enabled: true),
    ];

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: buildTheme(Tok.light, 16),
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: ListenableBuilder(
                listenable: pinger,
                builder: (context, _) => PluginListSection(
                  plugins: items,
                  pluginsChanged: pinger,
                  onToggleEnabled: (id, on) async {
                    toggled.add((id, on));
                    items = [
                      for (final p in items)
                        p.id == id
                            ? PluginInfo(
                                id: p.id,
                                name: p.name,
                                description: p.description,
                                builtin: p.builtin,
                                enabled: on,
                              )
                            : p,
                    ];
                    pinger.ping();
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('记忆'), findsOneWidget);
    expect(find.text('联网搜索'), findsOneWidget);
    expect(find.text('便签本'), findsOneWidget);
    expect(find.text('内置'), findsNWidgets(2));
    // 内置插件排在前面
    expect(tester.getTopLeft(find.text('记忆')).dy, lessThan(tester.getTopLeft(find.text('便签本')).dy));

    // 点第一个开关（记忆：true → false）
    await tester.tap(find.byType(Switch).first);
    await tester.pumpAndSettle();
    expect(toggled.single, ('builtin.memory', false));

    // 点开内置插件详情：没有删除按钮
    await tester.tap(find.text('记忆'));
    await tester.pumpAndSettle();
    expect(find.text('删除插件'), findsNothing);
    expect(find.textContaining('内置插件不能删除'), findsOneWidget);
  });

  testWidgets('render.message 渲染器命中、按 order/owner 排序、抛错回退、流式与未闭合代码块不渲染', (tester) async {
    const sampleMd = '前面文字\n\n```card\n# 周末清单\n- 买花\n```\n\n后面文字';
    const unclosedMd = '输出中\n\n```card\n# 未闭合标题';

    Widget buildMsg({required String content, required bool streaming, required List<MessageRenderer> renderers}) {
      return ProviderScope(
        overrides: [renderersProvider.overrideWithValue(renderers)],
        child: MaterialApp(
          theme: buildTheme(Tok.light, 16),
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: AssistantMessage(
                msg: Msg(id: 'm1', role: 'assistant', content: content),
                chatId: 'c1',
                fontSize: 16,
                streaming: streaming,
                isLast: true,
                onRetry: () {},
                onSwitch: (_) {},
              ),
            ),
          ),
        ),
      );
    }

    // 1. 命中渲染器（同 lang 按 order 优先，再按 owner 排序）
    RenderRequest? seenReq;
    final hitRenderers = [
      MessageRenderer(
        owner: 'plugin.b',
        lang: 'card',
        order: 20,
        build: (_, _) => const Text('RENDER:B'),
      ),
      MessageRenderer(
        owner: 'plugin.a',
        lang: 'card',
        order: 10,
        build: (_, req) {
          seenReq = req;
          return UiNodeView(
            node: const {
              'type': 'card',
              'props': {'title': '卡片已渲染', 'padding': 12},
              'children': [
                {'type': 'text', 'props': {'text': '来自自定义渲染器'}},
              ],
            },
            onAction: (_, _) {},
          );
        },
      ),
    ];

    await tester.pumpWidget(buildMsg(content: sampleMd, streaming: false, renderers: hitRenderers));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('卡片已渲染'), findsOneWidget);
    expect(find.text('来自自定义渲染器'), findsOneWidget);
    expect(find.textContaining('# 周末清单'), findsNothing);
    expect(seenReq?.lang, 'card');
    expect(seenReq?.chatId, 'c1');
    expect(seenReq?.messageId, 'm1');
    expect(seenReq?.text, '# 周末清单\n- 买花');

    // 2. 流式输出中：一律按 markdown 显示，不调用渲染器
    var calledDuringStream = false;
    await tester.pumpWidget(
      buildMsg(
        content: sampleMd,
        streaming: true,
        renderers: [
          MessageRenderer(
            owner: 'plugin.a',
            lang: 'card',
            build: (_, _) {
              calledDuringStream = true;
              return const Text('SHOULD_NOT_SHOW');
            },
          ),
        ],
      ),
    );
    await tester.pump();
    expect(calledDuringStream, isFalse);
    expect(find.text('SHOULD_NOT_SHOW'), findsNothing);
    expect(find.textContaining('# 周末清单'), findsOneWidget);

    // 3. 未闭合代码块：即使非流式也不渲染
    await tester.pumpWidget(buildMsg(content: unclosedMd, streaming: false, renderers: hitRenderers));
    await tester.pumpAndSettle();
    expect(find.text('卡片已渲染'), findsNothing);
    expect(find.textContaining('# 未闭合标题'), findsOneWidget);

    // 4. 渲染器抛错：安全回退为 markdown 代码块
    await tester.pumpWidget(
      buildMsg(
        content: sampleMd,
        streaming: false,
        renderers: [
          MessageRenderer(
            owner: 'plugin.broken',
            lang: 'card',
            build: (_, _) => throw StateError('render boom'),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.textContaining('# 周末清单'), findsOneWidget);
  });

  testWidgets('新插槽 chat.list.row 与 model.picker.row 接线及 ctx 验证', (tester) async {
    final slots = SlotRegistry();
    final rowCtxs = <Map<String, Object?>>[];
    Map<String, Object?>? pickerCtx;

    slots.contribute(
      ExtraSlotId.chatListRow,
      SlotContribution(
        id: 'pin',
        owner: 'test',
        build: (_, ctx) {
          rowCtxs.add(Map.of(ctx));
          return Text('PIN:${ctx['chatId']}');
        },
      ),
    );
    slots.contribute(
      ExtraSlotId.modelPickerRow,
      SlotContribution(
        id: 'quota',
        owner: 'test',
        build: (_, ctx) {
          pickerCtx = Map.of(ctx);
          return const SheetListRow(title: '中转站额度', value: '充足', chevron: false);
        },
      ),
    );

    final chats = [
      Chat(id: 'chat-a', mode: 'ask', title: '第一段对话'),
      Chat(id: 'chat-b', mode: 'ask', title: '第二段对话'),
    ];
    final container = await _makeContainer(chats: chats, openChatId: 'chat-a', slots: slots);
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(theme: buildTheme(Tok.light, 16), home: const ChatScreen()),
      ),
    );
    await tester.pumpAndSettle();

    // 1. 侧边栏：chat.list.row
    await tester.tap(find.byIcon(Icons.notes_rounded));
    await tester.pumpAndSettle();
    expect(find.text('PIN:chat-a'), findsOneWidget);
    expect(find.text('PIN:chat-b'), findsOneWidget);
    expect(rowCtxs.any((c) => c['chatId'] == 'chat-a'), isTrue);
    expect(rowCtxs.any((c) => c['chatId'] == 'chat-b'), isTrue);

    // 关闭侧边栏并打开模型弹层：model.picker.row
    Navigator.of(tester.element(find.byType(ChatDrawer))).pop();
    await tester.pumpAndSettle();
    showModelPopover(tester.element(find.byType(Scaffold).last), const Rect.fromLTWH(60, 40, 120, 40));
    await tester.pumpAndSettle();
    expect(find.text('中转站额度'), findsOneWidget);
    expect(pickerCtx?['chatId'], 'chat-a');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('EdgeReporter 在 composerTopProvider 先销毁时不抛 ValueNotifier 已销毁异常，存活时卸载归零', (tester) async {
    // 1. 容器存活时：绘制上报 y 坐标，卸载后回写 null
    final liveContainer = ProviderContainer();
    addTearDown(liveContainer.dispose);
    final liveNotifier = liveContainer.read(composerTopProvider);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.only(top: 120),
            child: EdgeReporter(notifier: liveNotifier, child: const SizedBox(height: 40)),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(liveNotifier.value, 120.0);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(liveNotifier.value, isNull);

    // 2. 容器先 dispose、Widget 后卸载（detach 触发帧后回调）：绝不抛错
    final disposedContainer = ProviderContainer();
    final disposedNotifier = disposedContainer.read(composerTopProvider);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.only(top: 80),
            child: EdgeReporter(notifier: disposedNotifier, child: const SizedBox(height: 40)),
          ),
        ),
      ),
    );
    disposedContainer.dispose();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  // 视觉自查截图：运行 `$env:V2_SHOTS='1'; flutter test test/slots_test.dart test/ui_schema_test.dart` 生成 docs/整合/截图-v2/
  testWidgets('视觉自查截图（有插件贡献对话页、无插件对照页、插件列表）', (tester) async {
    final shots = Platform.environment['V2_SHOTS'] == '1';
    if (!shots) return;
    await _loadFonts();
    const size = Size(390, 844);
    tester.view.physicalSize = size * 2;
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    ThemeData themeFor(bool dark) {
      final base = buildTheme(dark ? Tok.darkTok : Tok.light, 17);
      return base.copyWith(textTheme: base.textTheme.apply(fontFamily: _font));
    }

    // 1. 有插件贡献的对话页（浅/深）
    for (final dark in [false, true]) {
      final mode = dark ? 'dark' : 'light';
      final slots = SlotRegistry();
      slots.contribute(
        SlotId.chatHeaderActions,
        SlotContribution(
          id: 'web',
          owner: 'p.web',
          build: (_, _) => UiNodeView(
            node: const {
              'type': 'row',
              'props': {'gap': 4},
              'children': [
                {'type': 'iconButton', 'props': {'icon': 'language', 'active': true, 'tooltip': '联网'}},
                {'type': 'iconButton', 'props': {'icon': 'note', 'tooltip': '便签'}},
              ],
            },
            onAction: (_, _) {},
          ),
        ),
      );
      slots.contribute(
        SlotId.chatBanner,
        SlotContribution(
          id: 'banner',
          owner: 'p.status',
          build: (_, _) => UiNodeView(
            node: const {
              'type': 'card',
              'props': {'padding': {'horizontal': 14, 'vertical': 10}},
              'children': [
                {
                  'type': 'row',
                  'props': {'gap': 8, 'align': 'center'},
                  'children': [
                    {'type': 'icon', 'props': {'name': 'sparkle', 'size': 18, 'color': 'accent'}},
                    {'type': 'text', 'props': {'text': '已开启翻译助手 · 中英双语模式', 'style': 'caption', 'flex': 1}},
                    {'type': 'badge', 'props': {'text': '运行中', 'tone': 'success'}},
                  ],
                },
              ],
            },
            onAction: (_, _) {},
          ),
        ),
      );
      slots.contribute(
        SlotId.messageFooter,
        SlotContribution(
          id: 'footer',
          owner: 'p.tools',
          build: (_, ctx) {
            if (ctx['role'] != 'assistant') return null;
            return UiNodeView(
              node: const {
                'type': 'row',
                'props': {'gap': 6, 'wrap': true},
                'children': [
                  {'type': 'chip', 'props': {'label': '存到便签', 'icon': 'note'}},
                  {'type': 'chip', 'props': {'label': '译成英文', 'icon': 'translate'}},
                ],
              },
              onAction: (_, _) {},
            );
          },
        ),
      );
      slots.contribute(
        SlotId.composerToolbar,
        SlotContribution(
          id: 'tb',
          owner: 'p.tb',
          build: (_, _) => UiNodeView(
            node: const {
              'type': 'row',
              'props': {'gap': 8, 'wrap': true},
              'children': [
                {'type': 'chip', 'props': {'label': '联网检索', 'icon': 'language', 'selected': true}},
                {'type': 'chip', 'props': {'label': '深度解析', 'icon': 'brain'}},
                {'type': 'chip', 'props': {'label': '便签本', 'icon': 'note'}},
              ],
            },
            onAction: (_, _) {},
          ),
        ),
      );

      final chat = Chat(
        id: 'demo-1',
        mode: 'ask',
        title: '周末短途计划',
        messages: [
          Msg(id: 'u1', role: 'user', content: '帮我安排一个杭州两天一夜的轻松行程，不要太赶。'),
          Msg(
            id: 'a1',
            role: 'assistant',
            content: '给你排一个慢节奏版本：\n\n**第一天 · 西湖西线**\n- 上午：茅家埠散步，避开人潮\n- 下午：浴鹄湾喝茶发呆\n\n**第二天 · 龙井与茶山**\n- 上午：满觉陇小路散步\n- 下午：买点伴手礼返程',
          ),
        ],
      );
      final container = await _makeContainer(chats: [chat], openChatId: chat.id, slots: slots);
      final key = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: key,
          child: UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: themeFor(dark),
              debugShowCheckedModeBanner: false,
              locale: zhLocale,
              supportedLocales: const [zhLocale],
              localizationsDelegates: GlobalMaterialLocalizations.delegates,
              home: const ChatScreen(),
            ),
          ),
        ),
      );
      await _saveShot(tester, key, '02-chat-with-plugins-$mode.png');
      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
    }

    // 2. 无插件对照：首页、对话页、设置页（浅色）
    {
      final homeContainer = await _makeContainer();
      final key = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: key,
          child: UncontrolledProviderScope(
            container: homeContainer,
            child: MaterialApp(
              theme: themeFor(false),
              debugShowCheckedModeBanner: false,
              locale: zhLocale,
              supportedLocales: const [zhLocale],
              localizationsDelegates: GlobalMaterialLocalizations.delegates,
              home: const ChatScreen(),
            ),
          ),
        ),
      );
      await _saveShot(tester, key, '03-home-no-plugins-light.png');

      showSettings(tester.element(find.byType(Scaffold).last));
      await _saveShot(tester, key, '05-settings-no-plugins-light.png');
      await tester.pumpWidget(const SizedBox.shrink());
      homeContainer.dispose();
    }
    {
      final chat = Chat(
        id: 'clean-1',
        mode: 'ask',
        title: '周末短途计划',
        messages: [
          Msg(id: 'u1', role: 'user', content: '帮我安排一个杭州两天一夜的轻松行程，不要太赶。'),
          Msg(id: 'a1', role: 'assistant', content: '给你排一个慢节奏版本：\n\n**第一天 · 西湖西线**\n- 上午：茅家埠散步\n- 下午：浴鹄湾喝茶'),
        ],
      );
      final chatContainer = await _makeContainer(chats: [chat], openChatId: chat.id);
      final key = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: key,
          child: UncontrolledProviderScope(
            container: chatContainer,
            child: MaterialApp(
              theme: themeFor(false),
              debugShowCheckedModeBanner: false,
              locale: zhLocale,
              supportedLocales: const [zhLocale],
              localizationsDelegates: GlobalMaterialLocalizations.delegates,
              home: const ChatScreen(),
            ),
          ),
        ),
      );
      await _saveShot(tester, key, '04-chat-no-plugins-light.png');
      await tester.pumpWidget(const SizedBox.shrink());
      chatContainer.dispose();
    }

    // 3. 统一插件列表（内置 + JS）浅/深
    for (final dark in [false, true]) {
      final mode = dark ? 'dark' : 'light';
      final key = GlobalKey();
      const samplePlugins = [
        PluginInfo(id: 'builtin.deepseek', name: 'DeepSeek 官方', description: '提供官方模型与原生联网', builtin: true, enabled: true),
        PluginInfo(id: 'builtin.memory', name: '长期记忆', description: '自动回忆与整理关于你的信息', builtin: true, enabled: true),
        PluginInfo(id: 'builtin.knowledge', name: '知识库', description: '对话时检索本地资料', builtin: true, enabled: true),
        PluginInfo(id: 'builtin.native-web', name: '原生联网搜索', description: '使用官方接口实时搜索', builtin: true, enabled: false),
        PluginInfo(id: 'web-search', name: '第三方联网搜索', description: '用自定义搜索引擎查资料', builtin: false, enabled: true),
        PluginInfo(id: 'notes', name: '便签本', description: '随时记录和查看灵感卡片', builtin: false, enabled: true),
      ];
      await tester.pumpWidget(
        RepaintBoundary(
          key: key,
          child: ProviderScope(
            child: MaterialApp(
              theme: themeFor(dark),
              debugShowCheckedModeBanner: false,
              locale: zhLocale,
              supportedLocales: const [zhLocale],
              localizationsDelegates: GlobalMaterialLocalizations.delegates,
              home: Scaffold(
                body: SafeArea(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
                    children: [
                      const SheetHeader(horizontalPadding: 0, showHandle: false, title: '插件'),
                      PluginListSection(
                        plugins: samplePlugins,
                        onToggleEnabled: (_, _) async {},
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await _saveShot(tester, key, '06-plugins-list-$mode.png');
    }

    // 4. v2.1 截图：render.message 渲染器卡片、showUiSheet 弹层、chat.list.row、model.picker.row
    {
      final renderers = [
        MessageRenderer(
          owner: 'md-cards',
          lang: 'card',
          order: 10,
          build: (_, req) => UiNodeView(
            node: const {
              'type': 'card',
              'props': {'padding': 16},
              'children': [
                {'type': 'text', 'props': {'text': '西湖慢走清单', 'style': 'title'}},
                {'type': 'markdown', 'props': {'text': '避开正午人流，沿湖岸**慢慢走**就好。'}},
                {
                  'type': 'list',
                  'children': [
                    {'type': 'listRow', 'props': {'leading': 'check', 'title': '茅家埠芦苇栈道', 'trailing': '上午'}},
                    {'type': 'listRow', 'props': {'leading': 'check', 'title': '浴鹄湾喝龙井', 'trailing': '下午'}},
                  ],
                },
              ],
            },
            onAction: (_, _) {},
          ),
        ),
      ];
      final chat = Chat(
        id: 'render-demo',
        mode: 'ask',
        title: '周末慢走清单',
        messages: [
          Msg(id: 'u1', role: 'user', content: '给我整理一张杭州西湖慢走卡片。'),
          Msg(
            id: 'a1',
            role: 'assistant',
            content: '整理好了，按这张卡片走就行：\n\n```card\n# 西湖慢走清单\n- 茅家埠\n- 浴鹄湾\n```\n\n需要再加吃饭推荐随时说。',
          ),
        ],
      );
      final container = await _makeContainer(chats: [chat], openChatId: chat.id, renderers: renderers);
      final key = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: key,
          child: UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: themeFor(false),
              debugShowCheckedModeBanner: false,
              locale: zhLocale,
              supportedLocales: const [zhLocale],
              localizationsDelegates: GlobalMaterialLocalizations.delegates,
              home: const ChatScreen(),
            ),
          ),
        ),
      );
      await _saveShot(tester, key, '07-message-render-light.png');

      // 5. showUiSheet 弹层截图
      showUiSheet(
        tester.element(find.byType(Scaffold).last),
        title: '提示词实验室',
        node: const {
          'type': 'column',
          'props': {'gap': 12},
          'children': [
            {'type': 'switch', 'props': {'label': '启用实验片段', 'value': true}},
            {'type': 'slider', 'props': {'label': '温度', 'value': 0.8, 'min': 0, 'max': 2, 'step': 0.1, 'showValue': true}},
            {'type': 'input', 'id': 'note', 'props': {'label': '自定义提醒', 'value': '先给结论再展开', 'placeholder': '输入提示'}},
            {
              'type': 'row',
              'props': {'gap': 8, 'justify': 'end'},
              'children': [
                {'type': 'button', 'props': {'label': '恢复默认', 'kind': 'plain'}},
                {'type': 'button', 'props': {'label': '保存', 'kind': 'primary'}},
              ],
            },
          ],
        },
        onAction: (_, _) {},
      );
      await _saveShot(tester, key, '08-ui-sheet-light.png');
      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
    }

    // 6. 新插槽 chat.list.row（侧边栏）与 model.picker.row（模型弹层）
    {
      final slots = SlotRegistry();
      slots.contribute(
        ExtraSlotId.chatListRow,
        SlotContribution(
          id: 'pin',
          owner: 'p.pin',
          build: (_, ctx) => ctx['chatId'] == 'slot-c1'
              ? UiNodeView(
                  node: const {'type': 'badge', 'props': {'text': '置顶', 'tone': 'accent'}},
                  onAction: (_, _) {},
                )
              : null,
        ),
      );
      slots.contribute(
        ExtraSlotId.modelPickerRow,
        SlotContribution(
          id: 'relay',
          owner: 'p.relay',
          build: (_, _) => UiNodeView(
            node: const {
              'type': 'listRow',
              'props': {'leading': 'bolt', 'title': '某中转站线路', 'subtitle': '延迟 120ms', 'trailing': '充足'},
            },
            onAction: (_, _) {},
          ),
        ),
      );
      final chats = [
        Chat(id: 'slot-c1', mode: 'ask', title: '杭州两天一夜行程'),
        Chat(id: 'slot-c2', mode: 'ask', title: '周末书单整理'),
      ];
      final container = await _makeContainer(chats: chats, openChatId: 'slot-c1', slots: slots);
      final key = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: key,
          child: UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: themeFor(false),
              debugShowCheckedModeBanner: false,
              locale: zhLocale,
              supportedLocales: const [zhLocale],
              localizationsDelegates: GlobalMaterialLocalizations.delegates,
              home: const ChatScreen(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.notes_rounded));
      await _saveShot(tester, key, '09-drawer-chat-list-row-light.png');

      Navigator.of(tester.element(find.byType(ChatDrawer))).pop();
      await tester.pumpAndSettle();
      showModelPopover(tester.element(find.byType(Scaffold).last), const Rect.fromLTWH(64, 56, 140, 40));
      await _saveShot(tester, key, '10-model-picker-row-light.png');
      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
