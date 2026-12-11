import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_tavern/chat/chat_controller.dart';
import 'package:pocket_tavern/core/settings.dart';
import 'package:pocket_tavern/data/characters.dart';
import 'package:pocket_tavern/data/chat_store.dart';
import 'package:pocket_tavern/data/models.dart';
import 'package:pocket_tavern/kernel/builtin/prompt.dart';
import 'package:pocket_tavern/kernel/kernel.dart';
import 'package:pocket_tavern/llm/deepseek_source.dart';
import 'package:pocket_tavern/llm/key_detect.dart';
import 'package:pocket_tavern/llm/model_source.dart';
import 'package:pocket_tavern/llm/providers.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _ReplayFile extends ChatFile {
  _ReplayFile(Directory dir)
    : super(dir, File.fromUri(dir.uri.resolve('index.json')));

  @override
  Future<void> write(Chat chat) async {}
}

typedef ReplaySetup = Future<ProviderContainer> Function(
  SharedPreferences,
  Chat,
  Character,
  ModelSource,
);

void registerReplay({
  required String version,
  ReplaySetup? setup,
  Future<void> Function(ProviderContainer, Chat)? afterBatch,
}) {
  TestWidgetsFlutterBinding.ensureInitialized();
  final file = File(
    const String.fromEnvironment(
      'MEMORY_REPLAY_KEYS',
      defaultValue: r'E:\PocketTavernDev\compat\keys.local.json',
    ),
  );
  const model = String.fromEnvironment(
    'MEMORY_REPLAY_MODEL',
    defaultValue: defaultModel,
  );
  final skip = file.existsSync() ? false : '缺少 DeepSeek 回放凭证文件';
  for (final mode in ['companion', 'rp']) {
    test(
      '$version / $mode',
      () async {
        final contents = await file.readAsString();
        final Object? credentials;
        try {
          credentials = jsonDecode(contents);
        } on FormatException {
          throw const FormatException('DeepSeek 回放凭证文件不是有效 JSON');
        }
        final key = credentials is Map ? credentials['deepseek'] : null;
        if (key is! String || key.trim().isEmpty) {
          markTestSkipped('凭证文件缺少 deepseek 项');
          return;
        }
        final source = DeepSeekSource(key.trim());
        final fixture = jsonDecode(
          await File('test/fixtures/memory_v3/replay_$mode.json')
              .readAsString(),
        ) as Map;
        final person = fixture['character'] as Map;
        final character = Character(
          id: person['id'] as String,
          name: person['name'] as String,
          kind: mode,
        );
        final chat = Chat(
          id: 'replay-$mode',
          characterId: character.id,
          mode: mode,
          model: model,
        );
        SharedPreferences.setMockInitialValues({
          'globalMemory': true,
          'kernel.llmProvider': 'deepseek',
        });
        final prefs = await SharedPreferences.getInstance();
        final container = setup == null
            ? replayContainer(prefs, chat, character, source)
            : await setup(prefs, chat, character, source);
        addTearDown(container.dispose);
        final gen = container.read(genProvider.notifier);
        final rounds = fixture['rounds'] as List;
        final questions = (fixture['questions'] as List).cast<Map>();
        try {
          for (final (i, raw) in rounds.indexed) {
            final row = raw as Map;
            chat.messages.addAll([
              Msg(id: 'u$i', role: 'user', content: row['u'] as String),
              Msg(id: 'a$i', role: 'assistant', content: row['a'] as String),
            ]);
            if ((i + 1) % 6 != 0 && i != rounds.length - 1) continue;
            if (!await gen.compress(chat)) fail('第 ${i + 1} 轮整理没有提交');
            await afterBatch?.call(container, chat);
          }
          var found = 0;
          for (final (index, question) in questions.indexed) {
            chat.messages.add(
              Msg(
                id: 'question-$index',
                role: 'user',
                content: question['q'] as String,
              ),
            );
            final prompt = await container.read(
              Provider((ref) async {
                final draft = await buildDraft(
                  ref.read(kernelProvider),
                  ref,
                  chat,
                  chat.messages.length,
                  provider: 'deepseek',
                  model: model,
                );
                return draft.letMessages(ref);
              }),
            );
            chat.messages.removeLast();
            final answer = StringBuffer();
            await for (final chunk
                in source
                    .chat(
                      prompt,
                      model: model,
                      effort: null,
                      cancel: CancelToken(),
                    )
                    .timeout(const Duration(seconds: 90))) {
              answer.write(chunk.content);
            }
            final hit = (question['keywords'] as List).cast<String>().any(
              answer.toString().contains,
            );
            if (hit) found++;
            // 只记录结果和问题编号，避免打印模型回复或凭证。
            debugPrint('$version $mode ${index + 1}: ${hit ? '命中' : '未命中'}');
          }
          debugPrint(
            '$version $mode $found/${questions.length} (${(100 * found / questions.length).toStringAsFixed(1)}%)',
          );
        } on LlmError catch (error) {
          fail(redactKeys(error.message));
        }
      },
      tags: ['replay'],
      skip: skip,
      timeout: const Timeout(Duration(hours: 2)),
    );
  }
}

ProviderContainer replayContainer(
  SharedPreferences prefs,
  Chat chat,
  Character character,
  ModelSource source, {
  Iterable<Override> extra = const [],
}) {
  return ProviderContainer(
    overrides: [
      prefsProvider.overrideWithValue(prefs),
      initialChatsProvider.overrideWithValue([chat]),
      initialBookProvider.overrideWithValue(
        CharacterBook(characters: [character], personas: []),
      ),
      chatFileProvider.overrideWithValue(_ReplayFile(Directory('.'))),
      modelSourceProvider.overrideWithValue(source),
      officialModelSourceProvider.overrideWithValue(source),
      usesSiteProvider.overrideWithValue(false),
      ...extra,
    ],
  );
}
