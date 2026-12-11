import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pocket_tavern/chat/chat_controller.dart';
import 'package:pocket_tavern/chat/chat_screen.dart';
import 'package:pocket_tavern/chat/composer.dart';
import 'package:pocket_tavern/chat/message_view.dart';
import 'package:pocket_tavern/chat/model_popover.dart';
import 'package:pocket_tavern/core/settings.dart';
import 'package:pocket_tavern/core/tokens.dart';
import 'package:pocket_tavern/data/chat_store.dart';
import 'package:pocket_tavern/data/models.dart';
import 'package:pocket_tavern/ext/skill_pack.dart';
import 'package:pocket_tavern/ext/theme_pack.dart';
import 'package:pocket_tavern/llm/demo_source.dart';
import 'package:pocket_tavern/llm/model_source.dart';
import 'package:pocket_tavern/llm/providers.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MemoryChatFile extends ChatFile {
  _MemoryChatFile() : super(Directory('.'), File('unused'));
  @override
  Future<void> write(Chat chat) async {}
  @override
  Future<void> delete(String id) async {}
}

class _StreamingSource extends DemoSource {
  final started = Completer<CancelToken>();
  final chunks = StreamController<LlmChunk>();

  @override
  Stream<LlmChunk> chat(
    List<LlmMessage> messages, {
    required String model,
    required String? effort,
    required CancelToken cancel,
    bool webSearch = false,
    List<Map<String, dynamic>> tools = const [],
  }) {
    started.complete(cancel);
    return chunks.stream;
  }
}

Future<ProviderContainer> _providers(Chat chat, {ModelSource? source}) async {
  SharedPreferences.setMockInitialValues({'petOn': false, 'motion': false, 'promoSeen': true});
  final prefs = await SharedPreferences.getInstance();
  final providers = ProviderContainer(
    overrides: [
      prefsProvider.overrideWithValue(prefs),
      initialChatsProvider.overrideWithValue([chat]),
      chatFileProvider.overrideWithValue(_MemoryChatFile()),
      skillStoreProvider.overrideWithValue(SkillStore(Directory('.'), {})),
      themeStoreProvider.overrideWithValue(ThemeStore(Directory('.'), {})),
      modelSourceProvider.overrideWithValue(source ?? DemoSource()),
    ],
  );
  providers.read(currentChatProvider.notifier).open(chat.id);
  addTearDown(providers.dispose);
  return providers;
}

void main() {
  for (final mode in ['ask', 'companion', 'rp']) {
    test('从用户消息截断并完整恢复（$mode）', () async {
      final first = Msg(id: 'a', role: 'assistant', content: '开场');
      final user = Msg(
        id: 'u',
        role: 'user',
        content: '原文',
        images: ['photo.jpg'],
        files: [const Attachment(name: 'note.txt', text: '文件内容')],
      );
      final reply = Msg(
        id: 'r',
        role: 'assistant',
        versions: [
          MsgVersion(content: '第一版'),
          MsgVersion(content: '第二版', reasoning: '思考'),
        ],
        cur: 1,
      );
      final later = Msg(id: 'l', role: 'user', content: '后面的问题');
      final chat = Chat(id: 'chat', mode: mode, messages: [first, user, reply, later], legacyMemory: {'memory': ['记得的事']});
      final providers = await _providers(chat);
      final gen = providers.read(genProvider.notifier);
      final original = [for (final message in chat.messages) message.toJson()];

      expect(gen.withdraw(chat, first), isNull);
      final withdrawal = gen.withdraw(chat, user)!;
      expect(chat.messages, [first]);
      expect(withdrawal.messages, [user, reply, later]);
      expect(chat.legacyMemory['memory'], ['记得的事']);
      expect(gen.restoreWithdrawn(chat, withdrawal), isTrue);
      expect(gen.restoreWithdrawn(chat, withdrawal), isFalse);
      expect([for (final message in chat.messages) message.toJson()], original);
    });
  }

  test('撤回停止生成，迟到的片段不改写已经撤销恢复的消息', () async {
    final chat = Chat(id: 'chat');
    final source = _StreamingSource();
    final providers = await _providers(chat, source: source);
    final gen = providers.read(genProvider.notifier);
    gen.send('撤回这句');
    final token = await source.started.future;
    source.chunks.add(LlmChunk(content: '已经收到'));
    await Future<void>.delayed(Duration.zero);
    final reply = chat.messages.last;
    expect(reply.content, '已经收到');
    final withdrawal = gen.withdraw(chat, chat.messages.first)!;
    expect(token.cancelled, isTrue);
    expect(providers.read(genProvider).busy, isFalse);
    expect(chat.messages, isEmpty);
    expect(gen.restoreWithdrawn(chat, withdrawal), isTrue);
    source.chunks.add(LlmChunk(content: '迟到的片段'));
    await source.chunks.close();
    expect(reply.content, '已经收到');
  });

  testWidgets('模型菜单删除行对齐，二次确认后可在菜单关闭时撤销', (tester) async {
    final chat = Chat(id: 'chat', title: '测试对话');
    final providers = await _providers(chat);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: providers,
        child: MaterialApp(
          theme: buildTheme(Tok.light, 16),
          home: Builder(
            builder: (context) => GestureDetector(
              onTap: () => showModelPopover(context, const Rect.fromLTWH(20, 0, 100, 52)),
              child: const Text('打开模型菜单'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开模型菜单'));
    await tester.pumpAndSettle();
    final renameIcon = find.byIcon(Icons.edit_outlined);
    final deleteIcon = find.byIcon(Icons.delete_outline_rounded);
    expect(tester.getSize(renameIcon).width, Tok.rowIconSize);
    expect(tester.getSize(deleteIcon).width, Tok.rowIconSize);
    expect(tester.getTopLeft(renameIcon).dx, tester.getTopLeft(deleteIcon).dx);
    expect(find.text('压缩对话'), findsOneWidget);
    expect(find.text('记忆'), findsOneWidget);

    await tester.ensureVisible(find.text('删除这段对话'));
    await tester.tap(find.text('删除这段对话'));
    await tester.pumpAndSettle();
    expect(providers.read(chatsProvider), [chat]);
    await tester.tap(find.text('再点一次删除'));
    await tester.pumpAndSettle();
    expect(providers.read(chatsProvider), isEmpty);
    expect(find.text('选择模型'), findsNothing);
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    expect(providers.read(chatsProvider), [chat]);
    expect(providers.read(currentChatProvider), chat.id);
  });

  testWidgets('长按撤回将文字、图片和文件放回输入框，撤销恢复草稿', (tester) async {
    final dir = Directory.systemTemp.createTempSync('deeply-withdraw-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jV64AAAAASUVORK5CYII=',
    );
    final sentImage = File('${dir.path}/sent.png')..writeAsBytesSync(png);
    final draftImage = File('${dir.path}/draft.png')..writeAsBytesSync(png);
    final user = Msg(
      id: 'u',
      role: 'user',
      content: '发出去的话',
      images: [sentImage.path],
      files: [const Attachment(name: '发出的.txt', text: '文件内容')],
    );
    final reply = Msg(id: 'r', role: 'assistant', content: '回答');
    final chat = Chat(id: 'chat', messages: [user, reply]);
    final providers = await _providers(chat);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: providers,
        child: MaterialApp(theme: buildTheme(Tok.light, 16), home: const ChatScreen()),
      ),
    );
    await tester.pumpAndSettle();

    final composer = find.byType(Composer);
    final draft = Msg(
      id: 'draft',
      role: 'user',
      content: '原有草稿',
      images: [draftImage.path],
      files: [const Attachment(name: '草稿.txt', text: '草稿附件')],
    );
    tester.state<ComposerState>(composer).editWithdrawn(draft);
    await tester.pumpAndSettle();
    final field = find.descendant(of: composer, matching: find.byType(EditableText));
    EditableText input() => tester.widget<EditableText>(field);
    String attachedImage() {
      final image = tester.widget<Image>(find.descendant(of: composer, matching: find.byType(Image)));
      final provider = image.image as ResizeImage;
      return (provider.imageProvider as FileImage).file.path;
    }

    Finder attachment(String name) => find.descendant(
      of: composer,
      matching: find.byWidgetPredicate((widget) => widget is FileChip && widget.name == name),
    );

    await tester.longPress(find.text(user.content));
    await tester.pumpAndSettle();
    await tester.tap(find.text('撤回重新编辑'));
    await tester.pumpAndSettle();
    expect(chat.messages, isEmpty);
    expect(input().controller.text, user.content);
    expect(input().controller.selection, TextSelection.collapsed(offset: user.content.length));
    expect(input().focusNode.hasFocus, isTrue);
    expect(attachedImage(), sentImage.path);
    expect(attachment('发出的.txt'), findsOneWidget);

    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    expect(chat.messages, [user, reply]);
    expect(input().controller.text, draft.content);
    expect(attachedImage(), draftImage.path);
    expect(attachment('草稿.txt'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
