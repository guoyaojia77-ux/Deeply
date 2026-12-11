import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pocket_tavern/agent/action_log.dart';
import 'package:pocket_tavern/agent/chat_key_import.dart';
import 'package:pocket_tavern/chat/chat_controller.dart';
import 'package:pocket_tavern/core/settings.dart';
import 'package:pocket_tavern/data/chat_store.dart';
import 'package:pocket_tavern/data/models.dart';
import 'package:pocket_tavern/ext/skill_pack.dart';
import 'package:pocket_tavern/ext/theme_pack.dart';
import 'package:pocket_tavern/llm/deepseek_source.dart';
import 'package:pocket_tavern/llm/key_detect.dart';
import 'package:pocket_tavern/llm/model_catalog.dart';
import 'package:pocket_tavern/llm/model_source.dart';
import 'package:pocket_tavern/llm/providers.dart';
import 'package:pocket_tavern/llm/providers_table.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _turn = [LlmMessage('user', '你好')];
const _fakeOpenAi = 'sk-proj-fixture_abcdefghijklmnop';
const _fakeDeepSeek = 'sk-fixture1234567890';
const _sse =
    'data: {"choices":[{"delta":{"content":"你好"}}]}\n'
    'data: {"choices":[],"usage":{"prompt_tokens":100,"prompt_cache_hit_tokens":72}}\n'
    'data: [DONE]\n';

http.Response _streamReply() =>
    http.Response(_sse, 200, headers: const {'content-type': 'text/event-stream; charset=utf-8'});

http.Response _models(String model) => http.Response(
  jsonEncode({
    'data': [
      {'id': model},
    ],
  }),
  200,
);

class _File extends ChatFile {
  _File() : super(Directory('.'), File('unused'));

  @override
  Future<void> write(Chat chat) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('前缀、混合粘贴、网页凭证和无把握的钥匙', () {
    for (final (key, provider) in [
      ('sk-ant-fixture_abcdefghij', 'anthropic'),
      ('AIzaFixture_abcdefghi012', 'gemini'),
      ('sk-or-fixture_abcdefghijk', 'openrouter'),
      (_fakeOpenAi, 'openai'),
      ('sk-svcacct-fixture_abcdefg', 'openai'),
      ('1234567890abcdef.abcdef012345', 'zhipu'),
    ]) {
      final result = detectKey('请使用 $key')!;
      expect(result.provider, provider);
      expect(result.baseUrl, keyPlatforms[provider]?.baseUrl);
      expect(result.siteUrl, keyPlatforms[provider]?.rechargeUrl);
      expect(result.key == key, isTrue);
    }
    final proxy = detectKey('接口：https://router.example/api/chat/completions，钥匙：$_fakeOpenAi')!;
    expect(
      (proxy.provider, proxy.baseUrl, proxy.siteUrl, proxy.name),
      ('compatible', 'https://router.example/api/v1', 'https://router.example', 'router.example'),
    );
    expect(normalizeKeyBase('https://router.example/v1/'), 'https://router.example/v1');
    expect(normalizeKeyBase('https://router.example/v1?token=value'), isNull);
    expect(detectKey(_fakeDeepSeek)?.provider, isNull);
    expect(detectKey('eyJfixture.payload.signature')?.webCredential, isTrue);
    expect(detectKey('session_token = fixture-session-1')?.webCredential, isTrue);
    expect(detectKey('只是聊天'), isNull);
    expect(redactKeys('eyJfixture.payload.signature 和 $_fakeOpenAi'), '［已隐藏凭证］ 和 ［已隐藏凭证］');
  });

  test('普通 sk- 并发查询，第一个 200 胜出，全部失败无匹配', () async {
    final pending = {for (final name in ambiguousKeyPlatforms) name: Completer<http.Response>()};
    final visited = <String>{};
    final client = MockClient((request) async {
      final name = ambiguousKeyPlatforms.singleWhere(
        (name) => request.url.toString() == '${keyPlatforms[name]!.baseUrl}/models',
      );
      visited.add(name);
      expect(request.method, 'GET');
      expect(request.headers['authorization'] == 'Bearer $_fakeDeepSeek', isTrue);
      return pending[name]!.future;
    });
    final match = probeKey(_fakeDeepSeek, client);
    await Future<void>.delayed(Duration.zero);
    expect(visited, ambiguousKeyPlatforms.toSet());
    pending['moonshot']!.complete(_models('model'));
    expect(await match, 'moonshot');
    for (final entry in pending.entries) {
      if (!entry.value.isCompleted) entry.value.complete(http.Response('', 401));
    }
    client.close();
    final rejected = MockClient((_) async => http.Response('', 401));
    expect(await probeKey(_fakeDeepSeek, rejected), isNull);
    rejected.close();
  });

  test('只凭旧安全存储的 DeepSeek 钥匙迁移，原有来源仍能聊天', () async {
    FlutterSecureStorage.setMockInitialValues({'deepseek_api_key': _fakeDeepSeek});
    final loaded = await readKeyProfiles();
    expect(loaded.profiles.single.deepSeek, isTrue);
    expect(loaded.profiles.single.siteUrl, keyPlatforms['deepseek']!.rechargeUrl);
    expect(loaded.profiles.single.activeKey == _fakeDeepSeek, isTrue);
    expect((await readKeyProfiles()).active, loaded.active);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final container = ProviderContainer(
      overrides: [prefsProvider.overrideWithValue(prefs), initialKeyProfilesProvider.overrideWithValue(loaded)],
    );
    addTearDown(container.dispose);
    await http.runWithClient(
      () async {
        final source = container.read(modelSourceProvider);
        expect(await source.listModels(), [defaultModel]);
        final chunks = await source.chat(_turn, model: defaultModel, effort: null, cancel: CancelToken()).toList();
        expect(chunks.first.content, '你好');
      },
      () => MockClient((request) async {
        expect(request.url.host, 'api.deepseek.com');
        expect(request.headers['authorization'] == 'Bearer $_fakeDeepSeek', isTrue);
        return request.method == 'GET' ? _models(defaultModel) : _streamReply();
      }),
    );
  });

  test('对话里导入，HTTP 请求体与对话 JSON 都只有打码版，撤销移除配置', () async {
    SharedPreferences.setMockInitialValues({'compressAt': 0});
    final prefs = await SharedPreferences.getInstance();
    KeyProfiles? stored;
    final container = ProviderContainer(
      overrides: [
        prefsProvider.overrideWithValue(prefs),
        chatFileProvider.overrideWithValue(_File()),
        keyProfilesWriterProvider.overrideWithValue((data) async => stored = data),
        skillStoreProvider.overrideWithValue(SkillStore(Directory('.'), {})),
        themeStoreProvider.overrideWithValue(ThemeStore(Directory('.'), {})),
      ],
    );
    addTearDown(container.dispose);
    final captured = <String>[];
    await http.runWithClient(
      () async {
        await container.read(genProvider.notifier).send('这是我的钥匙：$_fakeOpenAi');
        for (var i = 0; i < 30 && container.read(keyImportNoticeProvider)?.profileId == null; i++) {
          await Future<void>.delayed(Duration.zero);
        }
        expect(captured, hasLength(1));
        expect(captured.single.contains(_fakeOpenAi), isFalse);
        expect(captured.single, contains('［已导入钥匙：OpenAI · ${maskKey(_fakeOpenAi)}］'));
        final chat = container.read(chatsProvider).single;
        expect(jsonEncode(chat.toJson()).contains(_fakeOpenAi), isFalse);
        expect(stored?.profiles.single.provider, 'openai');
        expect(stored?.profiles.single.siteUrl, keyPlatforms['openai']!.rechargeUrl);
        final receipt = container.read(actionLogProvider).single;
        expect(jsonEncode(receipt.toJson()).contains(_fakeOpenAi), isFalse);
        expect(await container.read(actionLogProvider.notifier).undo(receipt.id), isNull);
        expect(container.read(keyProfilesProvider).profiles, isEmpty);
        expect(stored?.profiles, isEmpty);
      },
      () => MockClient((request) async {
        expect(request.url.host, 'api.openai.com');
        if (request.method == 'GET') return _models('gpt-4o-mini');
        captured.add(request.body);
        return _streamReply();
      }),
    );
  });

  for (final (name, statuses, tried, switches) in [
    ('429 换钥匙', [429, 200], [1, 2], [1]),
    ('全失败', [401, 402], [1, 2], <int>[]),
    ('成功不换', [200], [1], <int>[]),
    ('额度类 403 换钥匙', [403, 200], [1, 2], [1]),
  ]) {
    test(name, () async {
      final requests = <int>[];
      final rotated = <int>[];
      final source = DeepSeekSource(
        'fixture-first',
        alternatives: const [(index: 1, key: 'fixture-second')],
        onRotation: (index) async {
          rotated.add(index);
        },
        clientFactory: () => MockClient((request) async {
          final status = statuses[requests.length];
          requests.add(request.headers['authorization'] == 'Bearer fixture-first' ? 1 : 2);
          return status == 200
              ? _streamReply()
              : http.Response('{"error":{"message":"quota exceeded"}}', status);
        }),
      );
      final response = source.chat(_turn, model: defaultModel, effort: null, cancel: CancelToken());
      if (statuses.last == 200) {
        final chunks = await response.toList();
        expect(chunks.first.content, '你好');
        expect((chunks.last.promptTokens, chunks.last.cachedTokens), (100, 72));
      } else {
        await expectLater(response, emitsError(isA<LlmError>()));
      }
      expect(requests, tried);
      expect(rotated, switches);
    });
  }

  test('各平台请求字段与非聊天模型过滤', () {
    for (final platform in ['openai', 'gemini', 'anthropic', 'compatible', 'zhipu']) {
      final body = buildChatRequest(_turn, model: defaultModel, effort: 'high', webSearch: true, platform: platform);
      for (final field in ['thinking', 'reasoning_effort', 'tools', 'stream_options']) {
        expect(body.containsKey(field), isFalse);
      }
    }
    final openai = buildChatRequest(_turn, model: 'o3-mini', effort: 'high', platform: 'openai', includeUsage: true);
    expect(openai['reasoning_effort'], 'high');
    expect(openai['stream_options'], {'include_usage': true});
    expect(chatModelsOf(['whisper-1', 'text-embedding-3', 'tts-1', 'image-1', 'omni-moderation', 'gpt-4o-mini']), [
      'gpt-4o-mini',
    ]);
  });
}
