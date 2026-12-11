import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pocket_tavern/auth/auth_store.dart';
import 'package:pocket_tavern/auth/login_screen.dart';
import 'package:pocket_tavern/auth/session.dart';
import 'package:pocket_tavern/core/config.dart';
import 'package:pocket_tavern/core/settings.dart';
import 'package:pocket_tavern/core/tokens.dart';
import 'package:pocket_tavern/image/image_store.dart';
import 'package:pocket_tavern/image/image_studio.dart';
import 'package:pocket_tavern/llm/deepseek_source.dart';
import 'package:pocket_tavern/llm/model_catalog.dart';
import 'package:pocket_tavern/llm/model_groups.dart';
import 'package:pocket_tavern/llm/model_source.dart';
import 'package:pocket_tavern/llm/providers.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _site = 'https://models.example';
const _base = '$_site/v1';
const _fixture = 'fixture';
const _model = 'deepseek-v4.1-flash';

Future<ProviderContainer> _providers({Session? session, String? official, String source = 'site'}) async {
  SharedPreferences.setMockInitialValues({'siteBaseUrl': _site, 'modelSource': source});
  final prefs = await SharedPreferences.getInstance();
  final container = ProviderContainer(
    overrides: [
      prefsProvider.overrideWithValue(prefs),
      initialSessionProvider.overrideWithValue(session),
      initialKeyProvider.overrideWithValue(official),
    ],
  );
  addTearDown(container.dispose);
  addTearDown(() => applySiteBase(null));
  return container;
}

http.Response _json(Object value, [int status = 200]) =>
    http.Response(jsonEncode(value), status, headers: const {'content-type': 'application/json; charset=utf-8'});

Stream<LlmChunk> _send(DeepSeekSource source) =>
    source.chat(const [LlmMessage('user', '你好')], model: _model, effort: null, cancel: CancelToken());

void main() {
  testWidgets('有官方钥匙的访客也要登录站点才能画图', (tester) async {
    final container = await _providers(official: _fixture);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: buildTheme(Tok.light, 16),
          home: Builder(
            builder: (context) => TextButton(onPressed: () => openImageStudio(context), child: const Text('打开画图工作台')),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开画图工作台'));
    await tester.pumpAndSettle();
    expect(find.text('登录站点账户后就能画图'), findsOneWidget);
    expect(find.text('描述画面'), findsNothing);
    await tester.tap(find.text('去登录'));
    await tester.pumpAndSettle();
    expect(find.byType(LoginScreen), findsOneWidget);
  });

  test('源的列表保留仅图片时的兜底，聊天模型选择不会选到图片', () async {
    final container = await _providers(
      session: Session(cookie: '', apiKey: _fixture),
    );
    await http.runWithClient(
      () async {
        expect(await container.read(modelListProvider.future), ['gpt-image-2.6']);
        expect(resolveModel(_model, await container.read(modelListProvider.future)), _model);
      },
      () => MockClient(
        (_) async => _json({
          'models': ['gpt-image-2.6'],
        }),
      ),
    );
  });

  test('模型列表识别三种信封，接受字符串并保序去重', () async {
    const items = [
      ' b ',
      {'id': 'a'},
      {'id': 'b'},
      {'id': '  '},
      5,
    ];
    final envelopes = [
      {'data': items},
      {
        'data': {'items': items},
      },
      {
        'data': {'models': items},
      },
      {'models': items},
    ];
    for (final body in envelopes) {
      await http.runWithClient(
        () async {
          final source = DeepSeekSource('', base: _base);
          expect(await source.listModels(), ['b', 'a']);
          expect(await source.checkKey(), '可用，2 个模型');
          await expectLater(source.balance(), throwsA(isA<LlmError>()));
        },
        () => MockClient((req) async {
          expect(req.url.toString(), '$_base/models');
          return _json(body);
        }),
      );
    }
  });

  test('站点余额 403 修复后使用同一凭证和原请求重试一次', () async {
    final bodies = <String>[];
    var repairs = 0;
    await http.runWithClient(
      () async {
        final source = DeepSeekSource(
          _fixture,
          base: _base,
          repairApiKeyAfter403: () async {
            repairs++;
            return _fixture;
          },
        );
        expect((await _send(source).toList()).single.content, '你好');
      },
      () => MockClient((req) async {
        expect(req.url.toString(), '$_base/chat/completions');
        bodies.add(req.body);
        if (bodies.length == 1) {
          return _json({
            'error': {'message': '剩余额度为零'},
          }, 403);
        }
        return http.Response(
          'data: {"choices":[{"delta":{"content":"你好"}}]}\n\ndata: [DONE]\n',
          200,
          headers: {'content-type': 'text/event-stream; charset=utf-8'},
        );
      }),
    );
    expect(repairs, 1);
    expect(bodies, hasLength(2));
    expect(bodies.last, bodies.first);
  });

  test('再次 403 停止，权限 403 跳过修复', () async {
    for (final quota in [true, false]) {
      var requests = 0;
      var repairs = 0;
      await http.runWithClient(
        () async {
          final source = DeepSeekSource(
            '',
            base: _base,
            repairApiKeyAfter403: () async {
              repairs++;
              return _fixture;
            },
          );
          await expectLater(_send(source).toList(), throwsA(isA<LlmError>()));
        },
        () => MockClient((_) async {
          requests++;
          return _json({
            'error': {'message': quota ? '令牌额度不足' : '该模型无访问权限'},
          }, 403);
        }),
      );
      expect(requests, quota ? 2 : 1);
      expect(repairs, quota ? 1 : 0);
    }
  });

  test('已登录且选站点，模型列表过滤图片，异常价格使用两条兜底', () async {
    final container = await _providers(
      session: Session(cookie: '', apiKey: _fixture),
      official: 'official-fixture',
      source: 'site',
    );
    await http.runWithClient(
      () async {
        expect(await container.read(modelListProvider.future), [_model]);
        expect((await container.read(modelPricingProvider.future)).map((row) => row.name), fallbackModels);
      },
      () => MockClient((req) async {
        if (req.url.path == '/api/pricing') return http.Response('invalid json', 200);
        expect(req.url.toString(), '$_base/models');
        return _json({
          'models': ['gpt-image-2.6', _model],
        });
      }),
    );
    expect(container.read(groupedModelsProvider)[ModelGroup.deepseek], hasLength(2));
  });

  test('已登录但切回自己的钥匙时走官方接口，账户不退出', () async {
    final container = await _providers(
      session: Session(cookie: '', apiKey: _fixture),
      official: 'official-fixture',
      source: 'official',
    );
    expect(container.read(usesSiteProvider), isFalse);
    await http.runWithClient(
      () async {
        expect(await container.read(modelListProvider.future), [_model]);
      },
      () => MockClient((req) async {
        expect(req.url.toString(), '$kOfficialModelBase/models');
        return _json({
          'models': [_model],
        });
      }),
    );
    expect(container.read(authProvider), isNotNull);
  });

  test('没有站点会话时使用官方或演示模型，图片与价格服务不发请求', () async {
    final container = await _providers(official: _fixture);
    await http.runWithClient(
      () async {
        expect(await container.read(imageModelListProvider.future), isEmpty);
        expect(await container.read(modelPricingProvider.future), hasLength(2));
        expect(await container.read(modelListProvider.future), [_model]);
      },
      () => MockClient((req) async {
        expect(req.url.toString(), '$kOfficialModelBase/models');
        return _json({
          'models': [_model],
        });
      }),
    );
    final guest = await _providers();
    expect(guest.read(modelSourceProvider).isDemo, isTrue);
  });

  test('价格表拉不到时用上次拉到的价格，不退回只剩两条兜底', () async {
    final container = await _providers(session: Session(cookie: '', apiKey: _fixture));
    final row = {
      'model_name': 'gemini-3.8-flash',
      'enable_groups': [kDefaultGroupName],
      'model_ratio': 0.15,
      'completion_ratio': 4,
    };
    await http.runWithClient(
      () async => expect((await container.read(modelPricingProvider.future)).single.name, 'gemini-3.8-flash'),
      () => MockClient((_) async => _json({
        'data': [row],
      })),
    );
    container.invalidate(modelPricingProvider);
    await http.runWithClient(
      () async => expect((await container.read(modelPricingProvider.future)).single.name, 'gemini-3.8-flash'),
      () => MockClient((_) async => http.Response('bad gateway', 502)),
    );
  });
}
