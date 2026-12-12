import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:pocket_tavern/data/backup.dart';
import 'package:pocket_tavern/kernel/kernel.dart';
import 'package:pocket_tavern/kernel/builtin/memory_store.dart';
import 'package:pocket_tavern/memory/v3/store.dart';
import 'package:sqlite3/sqlite3.dart';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pocket_tavern/characters/char_wizard.dart';
import 'package:pocket_tavern/characters/library_sheet.dart';
import 'package:pocket_tavern/chat/chat_controller.dart';
import 'package:pocket_tavern/chat/message_view.dart';
import 'package:pocket_tavern/core/settings.dart';
import 'package:pocket_tavern/core/tokens.dart';
import 'package:pocket_tavern/data/characters.dart';
import 'package:pocket_tavern/data/chat_store.dart';
import 'package:pocket_tavern/data/models.dart';
import 'package:pocket_tavern/ext/skill_pack.dart';
import 'package:pocket_tavern/ext/skill_wizard.dart';
import 'package:pocket_tavern/ext/theme_pack.dart';
import 'package:pocket_tavern/llm/model_source.dart';
import 'package:pocket_tavern/llm/providers.dart';
import 'package:pocket_tavern/pets/pet_pack.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _ChatFile extends ChatFile {
  _ChatFile() : super(Directory('.'), File('unused'));

  final deleted = <String>[];

  @override
  Future<void> write(Chat chat) async {}

  @override
  Future<void> delete(String id) async {
    deleted.add(id);
  }
}

class _SkillStore extends SkillStore {
  _SkillStore(Directory dir) : super(dir, {});

  @override
  Future<void> reload() async {}
}

class _SiteSelection extends Notifier<bool> {
  @override
  bool build() => false;
  void selectSite(bool value) => state = value;
}

final _siteSelection = NotifierProvider<_SiteSelection, bool>(_SiteSelection.new);

class _Source implements ModelSource {
  final chatRequests = <List<LlmMessage>>[];
  Completer<void>? holdReply;
  String reply = '新的回答';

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
  }) async* {
    chatRequests.add(messages);
    if (holdReply != null) await holdReply!.future;
    yield LlmChunk(content: reply);
  }
}

List<Msg> _messages(int count, {int start = 0}) => [
  for (var i = start; i < start + count; i++)
    Msg(id: 'message-$i', role: i.isEven ? 'user' : 'assistant', content: '原文 #$i'),
];

Future<ProviderContainer> _container({
  Chat? chat,
  List<Chat> otherChats = const [],
  _Source? official,
  _Source? site,
  Directory? directory,
  Character? character,
  List<Character> otherCharacters = const [],
  int compressAt = 0,
  SqliteMemoryStore? memory,
}) async {
  SharedPreferences.setMockInitialValues({'compressAt': compressAt});
  final prefs = await SharedPreferences.getInstance();
  final file = _ChatFile();
  final ownSource = official ?? _Source();
  final container = ProviderContainer(
    overrides: [
      prefsProvider.overrideWithValue(prefs),
      if (memory != null) nativeMemoryStoreProvider.overrideWith((_) async => memory),
      initialChatsProvider.overrideWithValue([?chat, ...otherChats]),
      chatFileProvider.overrideWithValue(file),
      skillStoreProvider.overrideWithValue(_SkillStore(Directory('${directory?.path ?? '.'}/skills'))),
      themeStoreProvider.overrideWithValue(ThemeStore(Directory('${directory?.path ?? '.'}/themes'), {})),
      if (directory != null) ...[
        characterFileProvider.overrideWithValue(CharacterFile(directory)),
        petStoreProvider.overrideWithValue(PetStore(Directory('${directory.path}/pets'))),
      ],
      officialModelSourceProvider.overrideWithValue(official),
      if (character != null)
        initialBookProvider.overrideWithValue(
          CharacterBook(characters: [character, ...otherCharacters], personas: []),
        ),
      modelSourceProvider.overrideWith((ref) => ref.watch(_siteSelection) ? site ?? ownSource : ownSource),
      usesSiteProvider.overrideWith((ref) => ref.watch(_siteSelection)),
    ],
  );
  addTearDown(container.dispose);
  if (chat != null) container.read(currentChatProvider.notifier).open(chat.id);
  return container;
}

Future<void> _until(bool Function() condition) async {
  for (var i = 0; i < 100 && !condition(); i++) {
    await Future<void>.delayed(Duration.zero);
  }
  expect(condition(), isTrue);
}

Future<void> _send(ProviderContainer container, String text) async {
  container.read(genProvider.notifier).send(text);
  await _until(() => !container.read(genProvider).busy);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final mode in ['ask', 'companion', 'rp']) {
    test('$mode 的实际请求带操作卡说明，演故事仍处理心情', () async {
      final character = Character(id: 'character', name: '阿圆', kind: mode);
      final chat = Chat(
        id: 'actions',
        mode: mode,
        characterId: character.id,
        messages: _messages(10),
      );
      final source = _Source()
        ..reply =
            '${mode == 'rp' ? '【心情：开心】\n' : ''}'
            '我整理好了。\n```deeply-memory\n{"scope":"global","items":["喜欢喝茶"]}\n```';
      final container = await _container(
        chat: chat,
        official: source,
        character: character,
      );
      await _send(container, '把这段对话的记忆整理到全局记忆');
      final system = source.chatRequests.single.first;
      expect(system.role, 'system');
      for (final text in [
        '<可用操作>',
        'deeply-memory',
        'deeply-skill',
        'deeply-plugin',
        'deeply-character',
        'deeply-kb',
        '</可用操作>',
      ]) {
        expect(system.content, contains(text));
      }
      if (mode == 'rp') {
        expect(chat.mood, '开心');
        expect(chat.messages.last.content, startsWith('我整理好了。'));
        expect(chat.messages.last.content, contains('```deeply-memory'));
      }
    });
  }

  testWidgets('问问里按原角色卡创建后，演故事列表中能找到它', (tester) async {
    final source = _Source()
      ..reply = '```deeply-character\n{"name":"陆小满","description":"戏班学徒",'
          '"personality":"机灵","scenario":"城南戏班","first_mes":"你来听戏？"}\n```';
    final chat = Chat(id: 'ask-character');
    final dir = Directory.systemTemp.createTempSync('deeply-character-card-');
    addTearDown(() {
      try {
        dir.deleteSync(recursive: true);
      } on FileSystemException {
        // Windows 上文件可能仍被占用，临时目录留给系统清理。
      }
    });
    final container = await _container(chat: chat, official: source, directory: dir);
    await tester.runAsync(() => _send(container, '生成这个角色'));
    final system = source.chatRequests.single.first.content;
    expect(system, allOf(contains('deeply-character'), contains('讨论功能、举例')));
    // 详细字段按需附在最后一条用户消息前的场外补充里，不进 system。
    final whole = source.chatRequests.single.map((m) => m.content).join(' ');
    expect(whole, contains('"first_mes"'));
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: buildTheme(Tok.light, 16),
          home: Scaffold(
            body: Builder(
              builder: (context) => Column(
                children: [
                  TextButton(onPressed: () => showLibrarySheet(context), child: const Text('打开演故事列表')),
                  AssistantMessage(
                    msg: chat.messages.last,
                    chatId: chat.id,
                    mode: chat.mode,
                    fontSize: 16,
                    streaming: false,
                    isLast: true,
                    onRetry: () {},
                    onSwitch: (_) {},
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    expect(find.text('已创建角色「陆小满」'), findsOneWidget);
    final created = container.read(bookProvider).characters.singleWhere((c) => c.name == '陆小满');
    expect((created.kind, created.firstMes, created.personality), ('rp', '你来听戏？', '机灵'));
    await tester.tap(find.text('打开演故事列表'));
    await tester.pumpAndSettle();
    expect(find.descendant(of: find.byType(Scrollable), matching: find.text('陆小满')), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 5));
  });

  for (final wizard in [charWizardId, skillWizardId]) {
    test('$wizard 的实际请求也带统一操作卡说明', () async {
      final source = _Source();
      final container = await _container(
        chat: Chat(id: 'wizard', skillId: wizard),
        official: source,
      );
      await _send(container, '帮我整理一下');
      expect(
        source.chatRequests.single.first.content,
        allOf(contains('<可用操作>'), contains('deeply-plugin：create / update')),
      );
    });
  }

  testWidgets('角色库续上最近的故事，长按新开，左滑不露失忆，右滑确认后才删除', (tester) async {
    final a = Character(id: 'a', name: '阿圆');
    final b = Character(id: 'b', name: '阿方');
    final older = Chat(id: 'older', mode: 'rp', characterId: a.id, updated: DateTime(2024));
    final recent = Chat(id: 'recent', mode: 'rp', characterId: a.id, updated: DateTime(2025));
    final companion = Chat(id: 'companion', mode: 'companion', characterId: a.id, updated: DateTime(2026));
    final container = await _container(
      otherChats: [older, recent, companion],
      character: a,
      otherCharacters: [b],
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: buildTheme(Tok.light, 16),
          home: Scaffold(
            body: Builder(
              builder: (context) =>
                  TextButton(onPressed: () => showLibrarySheet(context), child: const Text('打开角色库')),
            ),
          ),
        ),
      ),
    );
    Future<void> openLibrary() async {
      await tester.tap(find.text('打开角色库'));
      await tester.pumpAndSettle();
    }

    await openLibrary();
    await tester.tap(find.text(a.name));
    await tester.pumpAndSettle();
    expect(container.read(currentChatProvider), recent.id);
    expect(container.read(chatsProvider), hasLength(3));
    await openLibrary();
    await tester.tap(find.text(b.name));
    await tester.pumpAndSettle();
    expect(container.read(chatsProvider).first.characterId, b.id);
    expect(container.read(chatsProvider), hasLength(4));

    await openLibrary();
    await tester.longPress(find.text(a.name));
    await tester.pumpAndSettle();
    await tester.tap(find.text('新开一段'));
    await tester.pumpAndSettle();
    expect(container.read(chatsProvider), hasLength(5));
    final newStory = container.read(chatsProvider).first;
    expect((container.read(currentChatProvider), newStory.characterId), (newStory.id, a.id));

    await openLibrary();
    await tester.drag(find.text(a.name), const Offset(-100, 0));
    await tester.pumpAndSettle();
    expect(find.text('失忆'), findsNothing);
    Future<void> openConfirmation() async {
      await tester.drag(find.text(a.name), const Offset(100, 0));
      await tester.pumpAndSettle();
      await tester.tap(find.text('失忆'));
      await tester.pumpAndSettle();
    }

    await openConfirmation();
    expect(find.text('你真的要这么做吗？'), findsOneWidget);
    expect(find.text('TA会丧失和你所有的聊天内容，该过程不可逆。'), findsOneWidget);
    await tester.tap(find.text('算了'));
    await tester.pumpAndSettle();
    expect(container.read(chatsProvider), hasLength(5));
    await openConfirmation();
    await tester.tap(find.text('让TA失忆'));
    await tester.pumpAndSettle();
    expect(container.read(chatsProvider).single.characterId, b.id);
    expect(container.read(currentChatProvider), isNull);
    expect(find.text(a.name), findsOneWidget);
    expect(find.text('TA已经不记得了'), findsOneWidget);
    expect(find.text('撤销'), findsNothing);
    await tester.pump(const Duration(seconds: 3));
  });


  test('旧备份导入六套记忆中的已有文件，新备份恢复统一记忆库', () async {
    final dir = await Directory.systemTemp.createTemp('deeply-memory-backup');
    addTearDown(() => dir.delete(recursive: true));
    final memory = SqliteMemoryStore(sqlite3.openInMemory());
    addTearDown(memory.close);
    final providers = await _container(directory: dir, memory: memory);
    providers.read(kernelProvider);
    await providers.read(nativeMemoryStoreProvider.future);
    await Future<void>.delayed(Duration.zero);
    final archive = Archive();
    void add(String name, Object value) {
      final bytes = utf8.encode(jsonEncode(value));
      archive.addFile(ArchiveFile(name, bytes.length, bytes));
    }
    add('backup.json', {'app': 'pocket-tavern', 'version': 1});
    add('chats.json', [
      Chat(id: 'legacy', messages: [Msg(id: 'u1', role: 'user', content: '看海')],
        legacyMemory: {'summary': '一起看过海', 'summaryUpTo': 1, 'kbIds': ['b']}).toJson(),
    ]);
    add('character_memory.json', {'c': {'items': ['一起旅行']}});
    add('knowledge_bases.json', [
      {'id': 'b', 'name': '旧库', 'entries': [{'id': 'e', 'title': '地点', 'content': '海边'}]},
    ]);
    final backup = providers.read(backupProvider);
    await backup.restore(Uint8List.fromList(ZipEncoder().encode(archive)));
    expect((await memory.episodes('legacy')).single.text, '一起看过海');
    expect((await memory.records(scopes: {'character:c'})).single.text, '一起旅行');
    expect(await memory.chatScopes('legacy'), {'library:b'});
    final zipDir = await Directory.systemTemp.createTemp('deeply-memory-backup-');
    addTearDown(() => zipDir.delete(recursive: true));
    await backup.exportTo('${zipDir.path}/b.zip');
    final bytes = File('${zipDir.path}/b.zip').readAsBytesSync();
    expect(ZipDecoder().decodeBytes(bytes).findFile('memory.db'), isNotNull);
    await memory.archiveLibrary('b');
    expect(await memory.libraries(), isEmpty);
    await backup.restore(bytes);
    expect((await memory.libraries()).single.name, '旧库');
    expect((await memory.records(scopes: {'library:b'})).single.text, '海边');
    expect((await memory.episodes('legacy')).single.toMsgId, 'u1');
  });
}
