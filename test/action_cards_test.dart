import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pocket_tavern/chat/message_view.dart';
import 'package:pocket_tavern/core/settings.dart';
import 'package:pocket_tavern/core/tokens.dart';
import 'package:pocket_tavern/data/chat_store.dart';
import 'package:pocket_tavern/data/models.dart';
import 'package:pocket_tavern/ext/pack_card_view.dart';
import 'package:pocket_tavern/ext/skill_pack.dart';
import 'package:pocket_tavern/ext/skill_wizard.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _ChatFile extends ChatFile {
  _ChatFile() : super(Directory('.'), File('unused'));

  @override
  Future<void> write(Chat chat) async {}
}

String _fence(String language, String body, {bool closed = true}) =>
    '```deeply-$language\n$body${closed ? '\n```' : ''}';

final _skill = _fence(
  'skill',
  '{"name":"整理待办","greeting":"贴上笔记","prompt":"提取待办\n按负责人分组"}',
);
final _plugin = _fence(
  'plugin',
  '{"name":"写作小工具","description":"保留原意","actions":[{"name":"润色","sub":"改顺一点","prompt":"润色这段\n{{input}}"}]}',
);

Future<ProviderContainer> _container(
  Chat chat, {
  Directory? directory,
  Map<String, SkillPack>? packs,
}) async {
  SharedPreferences.setMockInitialValues({'globalMemory': false});
  final prefs = await SharedPreferences.getInstance();
  return ProviderContainer(
    overrides: [
      prefsProvider.overrideWithValue(prefs),
      initialChatsProvider.overrideWithValue([chat]),
      chatFileProvider.overrideWithValue(_ChatFile()),
      skillStoreProvider.overrideWithValue(
        SkillStore(directory ?? Directory('.'), packs ?? {}),
      ),
    ],
  );
}

Widget _screen(
  ProviderContainer container,
  Chat chat,
  String text, {
  bool streaming = false,
}) => UncontrolledProviderScope(
  container: container,
  child: MaterialApp(
    theme: buildTheme(Tok.light, 16),
    home: Scaffold(
      body: SingleChildScrollView(
        child: AssistantMessage(
          msg: Msg(id: 'reply', role: 'assistant', content: text),
          chatId: chat.id,
          mode: chat.mode,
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

void main() {
  for (final (language, split, body, expected) in [
    (
      'skill',
      splitSkillCard,
      '{"name":"会议待办","prompt":"第一行\n第二行"}',
      {'name': '会议待办', 'prompt': '第一行\n第二行'},
    ),
    (
      'plugin',
      splitPluginCard,
      '{"name":"写作","actions":[{"name":"整理","prompt":"第一行\n第二行"}]}',
      {
        'name': '写作',
        'actions': [
          {'name': '整理', 'prompt': '第一行\n第二行'},
        ],
      },
    ),
  ]) {
    test('$language 兼容直接换行，区分未闭合和坏 JSON', () {
      final parts = split('前文\n${_fence(language, body)}\n后文')!;
      expect(parts.before, '前文');
      expect(parts.card, expected);
      expect(parts.after, '后文');
      expect(parts.writing, isFalse);
      expect(split(_fence(language, body, closed: false))?.writing, isTrue);
      final broken = split(_fence(language, '{坏掉了}'))!;
      expect(broken.writing, isFalse);
      expect(broken.card, isNull);
    });

    testWidgets('$language 显示整理中和重新生成提示', (tester) async {
      final chat = Chat(id: 'chat');
      final container = await _container(chat);
      addTearDown(container.dispose);
      await tester.pumpWidget(
        _screen(
          container,
          chat,
          _fence(language, body, closed: false),
          streaming: true,
        ),
      );
      expect(find.textContaining('正在整理'), findsOneWidget);
      expect(find.textContaining('"prompt"'), findsNothing);
      await tester.pumpWidget(
        _screen(container, chat, _fence(language, '{坏掉了}')),
      );
      expect(
        find.text('（没整理成功，跟我说『重新生成』就好）', findRichText: true),
        findsOneWidget,
      );
    });
  }

  test('插件卡须有带正文的快捷指令', () {
    expect(
      splitPluginCard(
        _fence('plugin', '{"name":"写作","actions":[{"name":"空指令"}]}'),
      )!.card,
      isNull,
    );
  });

  for (final (kind, text) in [('技能', _skill), ('插件', _plugin)]) {
    testWidgets('$kind 显示全文，确认后落盘，重启按内容判重并可撤销', (tester) async {
      final dir = Directory.systemTemp.createTempSync('deeply-card-test-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final chat = Chat(id: 'chat');
      final container = await _container(chat, directory: dir);
      addTearDown(container.dispose);
      await tester.pumpWidget(_screen(container, chat, text));
      expect(dir.listSync(), isEmpty);
      expect(container.read(skillsProvider), isEmpty);
      if (kind == '技能') {
        expect(find.text('提取待办\n按负责人分组'), findsOneWidget);
        expect(find.text('开场白：贴上笔记'), findsOneWidget);
      } else {
        expect(find.text('润色这段\n{{input}}'), findsOneWidget);
      }

      await tester.tap(find.text('添加到$kind'));
      await tester.pumpAndSettle();
      final pack = container.read(skillsProvider).values.single;
      final file = dir.listSync().whereType<File>().single;
      final restored = SkillPack.fromJson(
        jsonDecode(file.readAsStringSync()) as Map<String, dynamic>,
        id: pack.id,
      );
      expect(restored.toJson(), pack.toJson());
      expect(restored.isPlugin, kind == '插件');
      if (restored.isPlugin) {
        expect(
          restored.actions.single.fill(input: '我的文字', last: ''),
          '润色这段\n我的文字',
        );
        expect(find.text('已添加，在输入框 ＋ 里'), findsOneWidget);
      }
      expect(find.text('已存入'), findsOneWidget);
      expect(
        SkillStore(dir, {pack.id: restored}).addFromCard('另一张卡', pack),
        isNull,
      );

      await tester.tap(find.text('撤销'));
      await tester.pumpAndSettle();
      expect(dir.listSync(), isEmpty);
      expect(container.read(skillsProvider), isEmpty);
      expect(find.text('添加到$kind'), findsOneWidget);
    });
  }
}
