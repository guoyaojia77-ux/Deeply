import 'dart:io';

import 'package:pocket_tavern/kernel/memory_api.dart';
import 'package:pocket_tavern/kernel/builtin/memory_store.dart';
import 'package:pocket_tavern/memory/v3/store.dart';
import 'package:sqlite3/sqlite3.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_tavern/core/settings.dart';
import 'package:pocket_tavern/data/characters.dart';
import 'package:pocket_tavern/data/chat_store.dart';
import 'package:pocket_tavern/data/models.dart';
import 'package:pocket_tavern/ext/skill_pack.dart';
import 'package:pocket_tavern/ext/theme_pack.dart';
import 'package:pocket_tavern/kernel/builtin/builtins.dart';
import 'package:pocket_tavern/kernel/builtin/prompt.dart';
import 'package:pocket_tavern/kernel/kernel.dart';
import 'package:pocket_tavern/llm/model_source.dart';
import 'package:pocket_tavern/llm/providers.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final mode in ['ask', 'companion', 'rp']) {
    test('新管线按模式拼接档案、章节、挂载知识与原文 · $mode', () async {
      SharedPreferences.setMockInitialValues({'guestMode': true, 'globalMemory': true});
      final prefs = await SharedPreferences.getInstance();
      final chat = Chat(
        id: 'chat',
        mode: mode,
        characterId: mode == 'ask' ? null : 'character',
        personaId: 'persona',
        skillId: mode == 'ask' ? 'local' : null,
        useGlobalMemory: true,
        messages: [
          Msg(id: 'zero', role: 'user', content: '已归档'),
          Msg(id: 'answer', role: 'assistant', content: '约在站台见面'),
          Msg(
            id: 'question',
            role: 'user',
            content: mode == 'ask' ? '记住我喜欢戏班' : '戏班今天去了哪里？',
            files: [Attachment(name: '行程.txt', text: '舞台排练')],
          ),
        ],
      );
      final at = DateTime(2026, 12, 4);
      final char = Character(id: 'character', name: '天天', description: '唱戏', postHistory: '写出下一步行动');
      final memory = SqliteMemoryStore(sqlite3.openInMemory());
      addTearDown(memory.close);
      final container = ProviderContainer(
        overrides: [
          prefsProvider.overrideWithValue(prefs),
          nativeMemoryStoreProvider.overrideWith((_) async => memory),
          initialChatsProvider.overrideWithValue([chat]),
          initialBookProvider.overrideWithValue(
            CharacterBook(
              characters: [char],
              personas: [Persona(id: 'persona', name: '阿云', description: '戏班成员')],
            ),
          ),
          skillStoreProvider.overrideWithValue(
            SkillStore(Directory('.'), {
              'local': const SkillPack(id: 'local', name: '专用技能', prompt: '先复述问题'),
              'global': const SkillPack(id: 'global', name: '全局技能', prompt: '结论放在开头', global: true),
            }),
          ),
          themeStoreProvider.overrideWithValue(ThemeStore(Directory('.'), {})),
          promptClockProvider.overrideWithValue(() => at),
          usesSiteProvider.overrideWithValue(mode == 'ask'),
        ],
      );
      addTearDown(container.dispose);
      final kernel = container.read(kernelProvider);
      await container.read(nativeMemoryStoreProvider.future);
      await Future<void>.delayed(Duration.zero);
      await memory.saveLibrary(Library(id: 'base', name: '路线', createdAt: at));
      await memory.setChatScopes(chat.id, {MemScope.library('base')});
      final scope = chat.characterId == null ? MemScope.user : MemScope.character(chat.characterId!);
      await memory.commit([
        EpisodeOp(chatId: chat.id, fromMsgId: 'zero', toMsgId: 'zero', text: '昨晚在车站碰面'),
        ProfileOp(scope: scope, text: '喜欢旅行', basedOnVersion: 0),
        const AddOp(scope: 'library:base', kind: 'setting', title: '戏班', text: '沿着海边演出'),
      ], origin: 'user');
      final actual = await container.read(_current)((chat, mode == 'ask' ? 'site' : 'deepseek'));
      expect(actual.first.content, contains('结论放在开头'));
      expect(actual.first.content, contains('喜欢旅行'));
      expect(actual.first.content, contains('昨晚在车站碰面'));
      final user = actual.where((item) => item.role == 'user').last;
      expect(user.content, contains('沿着海边演出'));
      expect(user.content, contains('舞台排练'));
      expect(actual.any((item) => item.content == '约在站台见面'), isTrue);
      await kernel.setEnabled('builtin.memory.pipeline', false);
      final withoutMemory = await container.read(_current)((chat, mode == 'ask' ? 'site' : 'deepseek'));
      expect(withoutMemory.first.content, isNot(contains('喜欢旅行')));
      expect(withoutMemory.where((item) => item.role == 'user').last.content, isNot(contains('沿着海边演出')));

    });
  }
}

final _current = Provider<Future<List<LlmMessage>> Function((Chat, String))>(
  (ref) => (input) async {
    final (chat, provider) = input;
    final k = ref.read(kernelProvider);
    final draft = await buildDraft(k, ref, chat, chat.messages.length, provider: provider, model: chat.model);
    addToday(k, draft);
    return draft.letMessages(ref);
  },
);

/// 迁移前的 _buildPrompt 和它依赖的本地取数方法，作为独立基线。
