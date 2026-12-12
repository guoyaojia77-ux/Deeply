import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pocket_tavern/agent/action_changes.dart';
import 'package:pocket_tavern/agent/action_log.dart';
import 'package:pocket_tavern/agent/action_settings.dart';
import 'package:pocket_tavern/agent/card_parser.dart';
import 'package:pocket_tavern/chat/chat_controller.dart';
import 'package:pocket_tavern/chat/chat_drawer.dart';
import 'package:pocket_tavern/core/settings.dart';
import 'package:pocket_tavern/core/tokens.dart';
import 'package:pocket_tavern/data/backup.dart';
import 'package:pocket_tavern/data/characters.dart';
import 'package:pocket_tavern/data/chat_store.dart';
import 'package:pocket_tavern/data/models.dart';
import 'package:pocket_tavern/ext/skill_pack.dart';
import 'package:pocket_tavern/ext/theme_pack.dart';
import 'package:pocket_tavern/kernel/builtin/memory_store.dart';
import 'package:pocket_tavern/memory/v3/store.dart';
import 'package:pocket_tavern/pets/pet_pack.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart';

class _MemChatFile extends ChatFile {
  _MemChatFile(Directory dir) : super(dir, File('${dir.path}/legacy.json'));

  @override
  Future<void> write(Chat c) async {}

  @override
  Future<void> delete(String id) async {}
}

class _TestSkillStore extends SkillStore {
  _TestSkillStore(Directory dir) : super(dir, {});

  @override
  Future<void> reload() async {}
}

class _FailablePrefs implements SharedPreferences {
  _FailablePrefs(this._inner);

  final SharedPreferences _inner;
  bool failWrites = false;

  @override
  Future<bool> setString(String key, String value) async {
    if (failWrites) return false;
    return _inner.setString(key, value);
  }

  @override
  Future<bool> remove(String key) async {
    if (failWrites) return false;
    return _inner.remove(key);
  }

  @override
  Future<bool> clear() => _inner.clear();
  @override
  Future<bool> commit() async => true;
  @override
  bool containsKey(String key) => _inner.containsKey(key);
  @override
  Object? get(String key) => _inner.get(key);
  @override
  bool? getBool(String key) => _inner.getBool(key);
  @override
  double? getDouble(String key) => _inner.getDouble(key);
  @override
  int? getInt(String key) => _inner.getInt(key);
  @override
  Set<String> getKeys() => _inner.getKeys();
  @override
  String? getString(String key) => _inner.getString(key);
  @override
  List<String>? getStringList(String key) => _inner.getStringList(key);
  @override
  Future<void> reload() => _inner.reload();
  @override
  Future<bool> setBool(String key, bool value) => _inner.setBool(key, value);
  @override
  Future<bool> setDouble(String key, double value) => _inner.setDouble(key, value);
  @override
  Future<bool> setInt(String key, int value) => _inner.setInt(key, value);
  @override
  Future<bool> setStringList(String key, List<String> value) => _inner.setStringList(key, value);
}


ProviderContainer _makeContainer({
  required SharedPreferences prefs,
  required List<Chat> chats,
  required Directory dir,
  SqliteMemoryStore? memory,
}) {
  return ProviderContainer(
    overrides: [
      prefsProvider.overrideWithValue(prefs),
      initialChatsProvider.overrideWithValue(chats),
      chatFileProvider.overrideWithValue(_MemChatFile(dir)),
      characterFileProvider.overrideWithValue(CharacterFile(dir)),
      petStoreProvider.overrideWithValue(PetStore(Directory('${dir.path}/pets'))),
      themeStoreProvider.overrideWithValue(ThemeStore(Directory('${dir.path}/themes'), {})),
      skillStoreProvider.overrideWithValue(_TestSkillStore(Directory('${dir.path}/skills'))),
      if (memory != null) nativeMemoryStoreProvider.overrideWith((_) async => memory),
    ],
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('设默认 → 重建 ProviderContainer 直接进该对话；设 B 后 A 自动解除', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final dir = await Directory.systemTemp.createTemp('deeply-default-chat-');
    addTearDown(() => dir.delete(recursive: true));

    final chatA = Chat(id: 'chat-a', title: '对话 A');
    final chatB = Chat(id: 'chat-b', title: '对话 B');

    final first = _makeContainer(prefs: prefs, chats: [chatA, chatB], dir: dir);
    addTearDown(first.dispose);
    expect(first.read(currentChatProvider), isNull);

    await first.read(settingsProvider.notifier).setDefaultChat(chatA.id);
    expect(first.read(settingsProvider).defaultChatId, chatA.id);
    expect(prefs.getString('defaultChatId'), chatA.id);

    // 模拟重启：重建 ProviderContainer
    final second = _makeContainer(prefs: prefs, chats: [chatA, chatB], dir: dir);
    addTearDown(second.dispose);
    expect(second.read(currentChatProvider), chatA.id);

    // 设 B 为默认：单个字段自然覆盖，A 自动不再是默认
    await second.read(settingsProvider.notifier).setDefaultChat(chatB.id);
    expect(second.read(settingsProvider).defaultChatId, chatB.id);
    expect(prefs.getString('defaultChatId'), chatB.id);

    final third = _makeContainer(prefs: prefs, chats: [chatA, chatB], dir: dir);
    addTearDown(third.dispose);
    expect(third.read(currentChatProvider), chatB.id);
  });

  test('默认对话被删 → 值清空；撤销 → 对话与默认标记一起恢复', () async {
    SharedPreferences.setMockInitialValues({'defaultChatId': 'chat-a'});
    final prefs = await SharedPreferences.getInstance();
    final dir = await Directory.systemTemp.createTemp('deeply-default-del-');
    addTearDown(() => dir.delete(recursive: true));

    final chatA = Chat(id: 'chat-a', title: '对话 A');
    final chatB = Chat(id: 'chat-b', title: '对话 B');
    final container = _makeContainer(prefs: prefs, chats: [chatA, chatB], dir: dir);
    addTearDown(container.dispose);

    expect(container.read(currentChatProvider), chatA.id);
    final undo = await deleteChat(container, chatA);

    expect(container.read(chatsProvider.notifier).byId(chatA.id), isNull);
    expect(container.read(currentChatProvider), isNull);
    expect(container.read(settingsProvider).defaultChatId, isNull);
    expect(prefs.getString('defaultChatId'), isNull);

    expect(await undo(), isTrue);
    expect(container.read(chatsProvider.notifier).byId(chatA.id), isNotNull);
    expect(container.read(settingsProvider).defaultChatId, chatA.id);
    expect(prefs.getString('defaultChatId'), chatA.id);
  });

  test('指向不存在的 id → 列表已就绪时清空 defaultChatId 并进新对话', () async {
    SharedPreferences.setMockInitialValues({'defaultChatId': 'chat-gone'});
    final prefs = await SharedPreferences.getInstance();
    final dir = await Directory.systemTemp.createTemp('deeply-default-missing-');
    addTearDown(() => dir.delete(recursive: true));

    final chatA = Chat(id: 'chat-a', title: '对话 A');
    final container = _makeContainer(prefs: prefs, chats: [chatA], dir: dir);
    addTearDown(container.dispose);

    expect(container.read(currentChatProvider), isNull);
    await Future<void>.delayed(Duration.zero);
    expect(container.read(settingsProvider).defaultChatId, isNull);
    expect(prefs.getString('defaultChatId'), isNull);
  });

  test('备份导出含 defaultChatId，恢复也能带回', () async {
    SharedPreferences.setMockInitialValues({'defaultChatId': 'chat-a', 'fontSize': 18.0});
    final prefs = await SharedPreferences.getInstance();
    final dir = await Directory.systemTemp.createTemp('deeply-default-backup-');
    addTearDown(() => dir.delete(recursive: true));

    final memory = SqliteMemoryStore(sqlite3.openInMemory());
    addTearDown(memory.close);
    final chatA = Chat(id: 'chat-a', title: '对话 A');
    final container = _makeContainer(prefs: prefs, chats: [chatA], dir: dir, memory: memory);
    addTearDown(container.dispose);
    await container.read(nativeMemoryStoreProvider.future);

    final zipPath = '${dir.path}/backup.zip';
    await container.read(backupProvider).exportTo(zipPath);
    final zipBytes = File(zipPath).readAsBytesSync();
    final archive = ZipDecoder().decodeBytes(zipBytes);
    final settingsFile = archive.files.firstWhere((f) => f.name == 'settings.json');
    final decoded = jsonDecode(utf8.decode(settingsFile.content as List<int>)) as Map<String, dynamic>;
    expect(decoded['defaultChatId'], 'chat-a');

    // 清空后从备份恢复
    await container.read(settingsProvider.notifier).setDefaultChat(null);
    expect(prefs.getString('defaultChatId'), isNull);
    await container.read(backupProvider).restore(zipBytes);
    expect(prefs.getString('defaultChatId'), 'chat-a');
    expect(container.read(settingsProvider).defaultChatId, 'chat-a');
  });

  test('备份带上对话图片和画图记录；恢复到另一个目录时路径换成新位置', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final oldDir = await Directory.systemTemp.createTemp('deeply-backup-old-');
    final newDir = await Directory.systemTemp.createTemp('deeply-backup-new-');
    final tmp = await Directory.systemTemp.createTemp('deeply-backup-zip-');
    addTearDown(() async {
      for (final d in [oldDir, newDir, tmp]) {
        await d.delete(recursive: true);
      }
    });

    final photo = File('${oldDir.path}/images/1702_0.jpg')..createSync(recursive: true);
    photo.writeAsBytesSync([1, 2, 3, 4]);
    final gen = File('${oldDir.path}/images/gen/g1.png')..createSync(recursive: true);
    gen.writeAsBytesSync([9, 8, 7]);
    await prefs.setString('imageHistory', jsonEncode([{'id': 'g1', 'prompt': '海', 'path': gen.path}]));
    await prefs.setStringList('imageRefs', [photo.path]);
    final chat = Chat(id: 'c', title: '有图', messages: [
      Msg(id: 'u', role: 'user', content: '看看', images: [photo.path, 'https://example.com/x.png']),
    ]);

    final memory = SqliteMemoryStore(sqlite3.openInMemory());
    addTearDown(memory.close);
    final from = _makeContainer(prefs: prefs, chats: [chat], dir: oldDir, memory: memory);
    addTearDown(from.dispose);
    await from.read(nativeMemoryStoreProvider.future);
    final zipPath = '${tmp.path}/b.zip';
    await from.read(backupProvider).exportTo(zipPath);

    final names = ZipDecoder().decodeBytes(File(zipPath).readAsBytesSync()).files.map((f) => f.name).toSet();
    expect(names, containsAll(['images/1702_0.jpg', 'images/gen/g1.png']));

    await prefs.remove('imageHistory');
    await prefs.remove('imageRefs');
    final to = _makeContainer(prefs: prefs, chats: const [], dir: newDir, memory: memory);
    addTearDown(to.dispose);
    await to.read(nativeMemoryStoreProvider.future);
    await to.read(backupProvider).restoreFile(zipPath);

    final restored = to.read(chatsProvider).single.messages.single.images;
    expect(restored, ['${newDir.path}/images/1702_0.jpg', 'https://example.com/x.png']);
    expect(File(restored.first).readAsBytesSync(), [1, 2, 3, 4]);
    final history = jsonDecode(prefs.getString('imageHistory')!) as List;
    expect((history.single as Map)['path'], '${newDir.path}/images/gen/g1.png');
    expect(File('${newDir.path}/images/gen/g1.png').readAsBytesSync(), [9, 8, 7]);
    expect(prefs.getStringList('imageRefs'), ['${newDir.path}/images/1702_0.jpg']);
  });

  test('AI 操作卡可读写 defaultChatId（含 null）并可撤销', () async {
    SharedPreferences.setMockInitialValues({'aiDirectActions': true});
    final prefs = await SharedPreferences.getInstance();
    final dir = await Directory.systemTemp.createTemp('deeply-default-agent-');
    addTearDown(() => dir.delete(recursive: true));

    expect(validateActionSetting('defaultChatId', 'chat-a'), isNull);
    expect(validateActionSetting('defaultChatId', null), isNull);
    expect(validateActionSetting('defaultChatId', ''), isNotNull);
    expect(validateActionSetting('defaultChatId', 123), isNotNull);

    final chatA = Chat(id: 'chat-a', title: '对话 A');
    final container = _makeContainer(prefs: prefs, chats: [chatA], dir: dir);
    addTearDown(container.dispose);

    final log = container.read(actionLogProvider.notifier);
    const fence = '\x60\x60\x60';
    final reply1 = Msg(
      id: 'm1',
      role: 'assistant',
      content: '${fence}deeply-settings\n{"op":"set","field":"defaultChatId","value":"chat-a"}\n$fence',
    );
    final cardSet = parseActionCards(reply1.content).single;
    expect(await log.execute(chatA, reply1, cardSet), 'applied');
    expect(container.read(settingsProvider).defaultChatId, 'chat-a');
    expect(prefs.getString('defaultChatId'), 'chat-a');

    // 撤销：从 'chat-a' 回到 null（不能因 value==null 报错）
    final undoId1 = reply1.v.actions.single['undoId'] as String;
    expect(await log.undo(undoId1), isNull);
    expect(container.read(settingsProvider).defaultChatId, isNull);
    expect(prefs.getString('defaultChatId'), isNull);

    // 再设一次然后用操作卡清空为 null，并撤销回 'chat-a'
    await container.read(settingsProvider.notifier).setDefaultChat('chat-a');
    final reply2 = Msg(
      id: 'm2',
      role: 'assistant',
      content: '${fence}deeply-settings\n{"op":"set","field":"defaultChatId","value":null}\n$fence',
    );
    final cardClear = parseActionCards(reply2.content).single;
    expect(await log.execute(chatA, reply2, cardClear), 'applied');
    expect(container.read(settingsProvider).defaultChatId, isNull);
    expect(prefs.getString('defaultChatId'), isNull);

    final undoId2 = reply2.v.actions.single['undoId'] as String;
    expect(await log.undo(undoId2), isNull);
    expect(container.read(settingsProvider).defaultChatId, 'chat-a');
    expect(prefs.getString('defaultChatId'), 'chat-a');
    expect(actionSettings(container.read(settingsProvider))['defaultChatId'], 'chat-a');
    expect(ActionChange('settings', 'defaultChatId', null, 'chat-a').after, 'chat-a');
  });

  test('prefs 写失败不吞错，抛错且不改内存状态', () async {
    SharedPreferences.setMockInitialValues({});
    final raw = await SharedPreferences.getInstance();
    final prefs = _FailablePrefs(raw)..failWrites = true;
    final dir = await Directory.systemTemp.createTemp('deeply-default-fail-');
    addTearDown(() => dir.delete(recursive: true));

    final chatA = Chat(id: 'chat-a', title: '对话 A');
    final container = _makeContainer(prefs: prefs, chats: [chatA], dir: dir);
    addTearDown(container.dispose);

    await expectLater(
      container.read(settingsProvider.notifier).setDefaultChat(chatA.id),
      throwsA(isA<FormatException>().having((e) => e.message, 'message', '设置没存好，再试一次')),
    );
    expect(container.read(settingsProvider).defaultChatId, isNull);
  });

  testWidgets('侧边栏左滑设为默认/取消默认、默认标记、删除与撤销联动、陪聊不可删、写失败提示', (tester) async {
    SharedPreferences.setMockInitialValues({'motion': false});
    final raw = await SharedPreferences.getInstance();
    final prefs = _FailablePrefs(raw);
    final dir = Directory.systemTemp.createTempSync('deeply-default-drawer-');
    addTearDown(() => dir.deleteSync(recursive: true));

    final companion = defaultCompanion();
    final chatA = Chat(id: 'chat-a', title: '工作讨论');
    final chatComp = Chat(id: 'chat-comp', mode: 'companion', characterId: companion.id, title: companion.name);
    final container = _makeContainer(prefs: prefs, chats: [chatA, chatComp], dir: dir);
    addTearDown(container.dispose);

    await tester.binding.setSurfaceSize(const Size(400, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: buildTheme(Tok.light, 16),
          home: const Scaffold(body: ChatDrawer()),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 左滑工作讨论：露出「设为默认」和「删除」
    await tester.drag(find.text('工作讨论'), const Offset(-160, 0));
    await tester.pumpAndSettle();
    expect(find.text('设为默认'), findsOneWidget);
    expect(find.text('删除'), findsOneWidget);

    // 点「设为默认」
    await tester.tap(find.text('设为默认'));
    await tester.pumpAndSettle();
    expect(container.read(settingsProvider).defaultChatId, 'chat-a');
    expect(find.text('默认'), findsOneWidget);
    expect(find.text('已设为默认，下次打开直接进这段对话'), findsOneWidget);

    // 再左滑工作讨论：按钮变成「取消默认」
    await tester.drag(find.text('工作讨论'), const Offset(-160, 0));
    await tester.pumpAndSettle();
    expect(find.text('取消默认'), findsOneWidget);

    // 点「删除」默认对话 → 清空默认并弹出撤销 toast
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    expect(container.read(chatsProvider.notifier).byId('chat-a'), isNull);
    expect(container.read(settingsProvider).defaultChatId, isNull);
    expect(find.text('已删除对话'), findsOneWidget);

    // 点「撤销」→ 恢复对话与默认标记
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    expect(container.read(chatsProvider.notifier).byId('chat-a'), isNotNull);
    expect(container.read(settingsProvider).defaultChatId, 'chat-a');
    expect(find.text('默认'), findsOneWidget);

    // 长按工作讨论 → 菜单里有「取消默认」，点击取消
    await tester.longPress(find.text('工作讨论'));
    await tester.pumpAndSettle();
    expect(find.text('取消默认'), findsOneWidget);
    await tester.tap(find.text('取消默认'));
    await tester.pumpAndSettle();
    expect(container.read(settingsProvider).defaultChatId, isNull);
    expect(find.text('默认'), findsNothing);
    expect(find.text('已取消默认'), findsOneWidget);

    // 陪聊对话左滑：只有「设为默认」，没有「删除」
    await tester.drag(find.text(companion.name), const Offset(-160, 0));
    await tester.pumpAndSettle();
    expect(find.text('设为默认'), findsOneWidget);
    expect(find.text('删除'), findsNothing);

    // 模拟 prefs 写失败 → 提示真实错误，不改默认状态
    prefs.failWrites = true;
    await tester.tap(find.text('设为默认'));
    await tester.pumpAndSettle();
    expect(container.read(settingsProvider).defaultChatId, isNull);
    expect(find.text('设置没存好，再试一次'), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
  });
}
