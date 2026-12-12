import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pocket_tavern/core/config.dart';
import 'package:pocket_tavern/core/settings.dart';
import 'package:pocket_tavern/core/tokens.dart';
import 'package:pocket_tavern/update/app_update.dart';
import 'package:pocket_tavern/update/update_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _platform = MethodChannel('deeply/incoming');
final _siteSource = kUpdateManifestUrls.first;
final _manifestUrl = Uri.parse(_siteSource);
const _backupSource = 'https://backup.example/update.json';
const _slowSource = 'https://slow.example/update.json';
const _redirectSource = 'https://redirect.example/update.json';
final _sha256 = List.filled(64, 'a').join();
const _mirror = 'https://mirror.example/Deeply-2.0.2.apk';

Map<String, Object?> _manifest({
  int versionCode = 35,
  int minVersionCode = 0,
  String apk = 'Deeply-2.0.2.apk',
  List<String> mirrors = const [],
}) => {
  'versionCode': versionCode,
  'versionName': '2.0.2',
  'notes': '第一行\n第二行',
  'apk': apk,
  'mirrors': mirrors,
  'sha256': _sha256,
  'size': 110 * 1024 * 1024,
  'minVersionCode': minVersionCode,
};

http.Response _manifestResponse({int versionCode = 35}) =>
    http.Response.bytes(utf8.encode(jsonEncode(_manifest(versionCode: versionCode))), 200);

void main() {
  test('下载进度文字：知道大小时带已下载 / 总共', () {
    expect(downloadProgressText(.5, 100 * 1024 * 1024), '下载中 50% · 50.0 / 100.0 MB');
    expect(downloadProgressText(.374, null), '下载中 37%');
  });

  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  group('parseUpdate', () {
    test('只有更大的整数版本号才提示更新', () {
      expect(parseUpdate(_manifest(), _manifestUrl, 34)?.versionCode, 35);
      expect(parseUpdate(_manifest(), _manifestUrl, 35), isNull);
      expect(parseUpdate(_manifest(), _manifestUrl, 36), isNull);
    });

    test('相对主地址按清单目录解析，HTTPS 镜像按顺序保留', () {
      final update = parseUpdate(
        _manifest(mirrors: ['http://mirror.example/apk', _mirror, 'https://backup.example/apk']),
        _manifestUrl,
        34,
      )!;
      expect(update.resolvedUrls, [
        _manifestUrl.resolve('Deeply-2.0.2.apk'),
        Uri.parse(_mirror),
        Uri.parse('https://backup.example/apk'),
      ]);
      expect(update.notes, '第一行\n第二行');
      expect(parseUpdate(_manifest(apk: 'http://example.com/apk'), _manifestUrl, 34), isNull);
    });

    test('缺少必填字段或校验值格式有误时忽略清单', () {
      for (final field in ['versionCode', 'versionName', 'apk', 'sha256']) {
        expect(parseUpdate(_manifest()..remove(field), _manifestUrl, 34), isNull);
      }
      expect(parseUpdate(_manifest()..['sha256'] = 'invalid', _manifestUrl, 34), isNull);
    });

    test('本机版本低于最低版本才要求更新', () {
      final data = _manifest(versionCode: 36, minVersionCode: 35);
      expect(parseUpdate(data, _manifestUrl, 34)?.force, isTrue);
      expect(parseUpdate(data, _manifestUrl, 35)?.force, isFalse);
    });
  });

  test('「本版本不再提示」只对这一版生效，更新的版本照常提示，必更始终提示', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final optional = parseUpdate(_manifest(), _manifestUrl, 34)!;
    final newer = parseUpdate(_manifest(versionCode: 36), _manifestUrl, 34)!;
    final forced = parseUpdate(_manifest(minVersionCode: 35), _manifestUrl, 34)!;

    await skipUpdate(prefs, forced);
    expect(prefs.containsKey('updateSkipVersion'), isFalse);
    expect(isUpdateSkipped(prefs, optional), isFalse);
    await skipUpdate(prefs, optional);
    expect(isUpdateSkipped(prefs, optional), isTrue);
    expect(isUpdateSkipped(prefs, newer), isFalse);
    expect(isUpdateSkipped(prefs, forced), isFalse);
  });

  testWidgets('不勾小对勾点「以后再说」不记；勾上再点就跳过这一版', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final update = parseUpdate(_manifest(), _manifestUrl, 34)!;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [prefsProvider.overrideWithValue(prefs)],
        child: MaterialApp(
          theme: buildTheme(Tok.light, 16),
          home: Builder(
            builder: (context) => TextButton(onPressed: () => showUpdateSheet(context, update), child: const Text('打开')),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('以后再说'));
    await tester.pumpAndSettle();
    expect(isUpdateSkipped(prefs, update), isFalse);

    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('本版本不再提示'));
    await tester.pump();
    await tester.tap(find.text('以后再说'));
    await tester.pumpAndSettle();
    expect(isUpdateSkipped(prefs, update), isTrue);
  });

  testWidgets('立即更新交给系统下载：显示进度、可收起；下好且校验过就拉起安装', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final update = parseUpdate(_manifest(), _manifestUrl, 34)!;
    final calls = <String>[];
    var status = <String, Object?>{'state': 'running', 'versionCode': update.versionCode, 'downloaded': 50 << 20, 'total': 100 << 20};
    messenger.setMockMethodCallHandler(_platform, (call) async {
      calls.add(call.method);
      return switch (call.method) {
        'canInstallApk' => true,
        'updateDownloadStatus' => status,
        'updateDownloadStart' => status,
        'updateDownloadInstall' => true,
        _ => null,
      };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(_platform, null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [prefsProvider.overrideWithValue(prefs)],
        child: MaterialApp(
          theme: buildTheme(Tok.light, 16),
          home: Builder(
            builder: (context) => TextButton(onPressed: () => showUpdateSheet(context, update), child: const Text('打开')),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    // 打开时先查状态：这一版已经在后台下了，直接接上进度
    expect(find.text('下载中 50% · 50.0 / 100.0 MB'), findsOneWidget);
    expect(find.text('在后台下载，好了通知我'), findsOneWidget);
    expect(calls, isNot(contains('updateDownloadStart')));

    status = {'state': 'verified', 'versionCode': update.versionCode};
    await tester.pump(const Duration(milliseconds: 800));
    await tester.pump();
    expect(calls, contains('updateDownloadInstall'));
    expect(find.text('下载好了 · 安装'), findsOneWidget);
    Navigator.of(tester.element(find.text('下载好了 · 安装'))).pop();
    await tester.pumpAndSettle();
  });

  test('后台下载状态：暂停说原因，校验中单独说', () {
    expect(
      backgroundProgressText(BackgroundDownload.fromMap({'state': 'paused', 'reason': '等网络连上'})),
      '暂停了：等网络连上',
    );
    expect(backgroundProgressText(BackgroundDownload.fromMap({'state': 'verifying'})), '下载完了，正在核对安装包…');
    expect(BackgroundDownload.fromMap({'state': 'running', 'downloaded': 1, 'total': 0}).progress, isNull);
  });

  testWidgets('更新内容长时，内容区一直延伸到按钮上方，中间不留空白', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final notes = [
      for (var i = 1; i <= 12; i++) '· 第$i条：更新改成后台下载，切到别的应用、收起弹窗都照常下，通知栏能看进度',
    ].join('\n');
    final update = parseUpdate({..._manifest(), 'notes': notes}, _manifestUrl, 34)!;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [prefsProvider.overrideWithValue(prefs)],
        child: MaterialApp(
          theme: buildTheme(Tok.light, 16),
          home: Builder(
            builder: (context) => TextButton(onPressed: () => showUpdateSheet(context, update), child: const Text('打开')),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    final notesRect = tester.getRect(find.text(notes));
    final viewport = tester.getRect(find.ancestor(of: find.text(notes), matching: find.byType(Scrollable)).first);
    final checkTop = tester.getRect(find.text('本版本不再提示')).top;
    expect(notesRect.bottom, greaterThan(viewport.bottom)); // 确实长到要滚
    expect(checkTop - viewport.bottom, lessThan(24)); // 可视区一直到按钮上方，没有空一大片
    await tester.tap(find.text('以后再说'));
    await tester.pumpAndSettle();
  });

  group('checkUpdate', () {
    setUp(() {
      messenger.setMockMethodCallHandler(_platform, (call) async {
        expect(call.method, 'appBuild');
        return 34;
      });
    });

    tearDown(() => messenger.setMockMethodCallHandler(_platform, null));

    test('使用默认站点并给请求带上时间戳', () async {
      final client = MockClient((request) async {
        expect(request.method, 'GET');
        expect(request.url.replace(query: ''), _manifestUrl.replace(query: ''));
        expect(int.tryParse(request.url.queryParameters['t'] ?? ''), isNotNull);
        return _manifestResponse();
      });
      addTearDown(client.close);
      final result = await checkUpdate(client: client);
      expect(result, isA<UpdateAvailable>());
      final available = result as UpdateAvailable;
      expect(available.info.versionCode, 35);
      expect(available.info.notes, '第一行\n第二行');
      expect(available.source, _siteSource);
    });

    test('第一个来源超时，第二个来源拿到更新', () async {
      final requests = <Uri>[];
      final pending = Completer<http.Response>();
      final client = MockClient((request) {
        requests.add(request.url);
        if (request.url.host == 'slow.example') return pending.future;
        return Future.value(_manifestResponse());
      });
      addTearDown(client.close);

      final result = await checkUpdate(
        client: client,
        timeout: const Duration(milliseconds: 200),
        totalTimeout: const Duration(seconds: 3),
        sources: [_slowSource, _backupSource],
      );
      expect(result, isA<UpdateAvailable>());
      expect((result as UpdateAvailable).source, _backupSource);
      expect(requests.map((url) => url.host), ['slow.example', 'backup.example']);
    });

    test('第一个来源 404，第二个来源已是最新', () async {
      final client = MockClient((request) async {
        if (request.url.host == 'missing.example') return http.Response('missing', 404);
        return _manifestResponse(versionCode: 34);
      });
      addTearDown(client.close);

      final result = await checkUpdate(
        client: client,
        sources: ['https://missing.example/update.json', _backupSource],
      );
      expect(result, isA<UpToDate>());
      expect((result as UpToDate).source, _backupSource);
    });

    test('全部来源失败时逐条保留真实原因', () async {
      final pending = Completer<http.Response>();
      final client = MockClient((request) {
        switch (request.url.host) {
          case 'missing.example':
            return Future.value(http.Response('missing', 404));
          case 'slow.example':
            return pending.future;
          default:
            return Future.value(http.Response('{', 200));
        }
      });
      addTearDown(client.close);

      final result = await checkUpdate(
        client: client,
        timeout: const Duration(milliseconds: 200),
        totalTimeout: const Duration(seconds: 3),
        sources: [
          'https://missing.example/update.json',
          _slowSource,
          'https://bad.example/update.json',
        ],
      );
      expect(result, isA<UpdateCheckFailed>());
      final failed = result as UpdateCheckFailed;
      expect(failed.failures, hasLength(3));
      expect(failed.failures[0].source, 'https://missing.example/update.json');
      expect(failed.failures[0].reason, contains('HTTP 404'));
      expect(failed.failures[1].source, _slowSource);
      expect(failed.failures[1].reason, contains('超时'));
      expect(failed.failures[2].reason, contains('清单不合法'));
      expect(failed.failures[2].reason, contains('不是合法 JSON'));
      expect(failed.detail, contains('missing.example'));
      expect(failed.detail, contains('slow.example'));
      expect(failed.detail, contains('bad.example'));
      expect(failed.firstReason, failed.failures.first.reason);
    });

    test('清单字段不合法报「清单不合法」，不冒充网络错误', () async {
      final client = MockClient((_) async {
        final manifest = _manifest()..['sha256'] = 'not-a-hash';
        return http.Response.bytes(utf8.encode(jsonEncode(manifest)), 200);
      });
      addTearDown(client.close);

      final result = await checkUpdate(client: client, sources: [_backupSource]);
      expect(result, isA<UpdateCheckFailed>());
      final failure = (result as UpdateCheckFailed).failures.single;
      expect(failure.reason, contains('清单不合法'));
      expect(failure.reason, contains('sha256'));
      expect(failure.reason, isNot(contains('请求失败')));
      expect(failure.reason, isNot(contains('异常')));
    });

    test('302 跳到 https 清单地址照常使用', () async {
      final requests = <Uri>[];
      final client = MockClient((request) async {
        requests.add(request.url);
        if (requests.length == 1) {
          return http.Response('', 302, headers: {'location': 'https://cdn.example/update.json'});
        }
        return _manifestResponse();
      });
      addTearDown(client.close);

      final result = await checkUpdate(client: client, sources: [_redirectSource]);
      expect(result, isA<UpdateAvailable>());
      expect(requests, hasLength(2));
      expect(requests.last, Uri.parse('https://cdn.example/update.json'));
    });

    test('302 跳到 http 被拒并说明原因', () async {
      final requests = <Uri>[];
      final client = MockClient((request) async {
        requests.add(request.url);
        return http.Response('', 302, headers: {'location': 'http://example.com/update.json'});
      });
      addTearDown(client.close);

      final result = await checkUpdate(client: client, sources: [_redirectSource]);
      expect(result, isA<UpdateCheckFailed>());
      final failure = (result as UpdateCheckFailed).failures.single;
      expect(requests, hasLength(1));
      expect(failure.reason, contains('https'));
      expect(failure.reason, contains('http://example.com/update.json'));
    });

    test('已是最新时不再请求后续来源', () async {
      final requests = <Uri>[];
      final client = MockClient((request) async {
        requests.add(request.url);
        return _manifestResponse(versionCode: 34);
      });
      addTearDown(client.close);

      final result = await checkUpdate(client: client, sources: [_siteSource, _backupSource]);
      expect(result, isA<UpToDate>());
      expect((result as UpToDate).source, _siteSource);
      expect(requests, hasLength(1));
    });

    test('拿不到本机版本号时报查不了，且不发请求', () async {
      messenger.setMockMethodCallHandler(_platform, null);
      var requests = 0;
      final client = MockClient((_) async {
        requests++;
        return http.Response('', 404);
      });
      addTearDown(client.close);

      final result = await checkUpdate(client: client);
      expect(result, isA<UpdateCheckFailed>());
      final failed = result as UpdateCheckFailed;
      expect(failed.failures.single.source, '本机版本号');
      expect(failed.failures.single.reason, contains('appBuild'));
      expect(requests, 0);
    });
  });

  group('downloadUpdate', () {
    late Directory temp;
    late UpdateInfo update;

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('deeply_update_test_');
      update = parseUpdate(_manifest(mirrors: [_mirror]), _manifestUrl, 34)!;
    });

    tearDown(() async => temp.delete(recursive: true));

    test('主地址返回 500 时尝试镜像，清理旧包并返回已校验的文件', () async {
      final old = File('${temp.path}/update/Deeply-34.apk');
      await old.create(recursive: true);
      final requests = <Uri>[];
      final progress = <double>[];
      final client = MockClient((request) async {
        requests.add(request.url);
        return request.url == Uri.parse(_mirror)
            ? http.Response('apk', 200, headers: {'content-length': '3'})
            : http.Response('', 500);
      });
      addTearDown(client.close);

      final file = await downloadUpdate(
        update,
        progress.add,
        client: client,
        temporaryDirectory: () async => temp,
        sha256File: (path) async {
          expect(await File(path).readAsString(), 'apk');
          return _sha256;
        },
      );
      expect(requests, update.resolvedUrls);
      expect(await old.exists(), isFalse);
      expect(file.uri.pathSegments.last, 'Deeply-35.apk');
      expect(await file.readAsString(), 'apk');
      expect(progress.last, 1);
    });

    test('校验不一致时提示错误并删除 APK', () async {
      final client = MockClient((_) async => http.Response('bad apk', 200));
      addTearDown(client.close);

      await expectLater(
        downloadUpdate(
          update,
          (_) {},
          client: client,
          temporaryDirectory: () async => temp,
          sha256File: (_) async => List.filled(64, 'b').join(),
        ),
        throwsA(isA<UpdateDownloadException>().having((error) => error.message, 'message', '安装包校验没通过，再试一次')),
      );
      expect(await Directory('${temp.path}/update').list().toList(), isEmpty);
    });

    test('校验期间取消会删除文件', () async {
      final hashing = Completer<void>();
      final digest = Completer<String>();
      final cancellation = UpdateDownloadCancellation();
      final client = MockClient((_) async => http.Response('apk', 200));
      addTearDown(client.close);
      final download = downloadUpdate(
        update,
        (_) {},
        client: client,
        temporaryDirectory: () async => temp,
        sha256File: (_) {
          hashing.complete();
          return digest.future;
        },
        cancellation: cancellation,
      );
      final cancelled = expectLater(download, throwsA(isA<UpdateDownloadCancelled>()));
      await hashing.future;
      cancellation.cancel();
      digest.complete(_sha256);
      await cancelled;
      expect(await Directory('${temp.path}/update').list().toList(), isEmpty);
    });
  });

  for (final force in [false, true]) {
    testWidgets('更新弹窗 force=$force 的关闭行为', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final update = parseUpdate(_manifest(minVersionCode: force ? 35 : 0), _manifestUrl, 34)!;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [prefsProvider.overrideWithValue(prefs)],
          child: MaterialApp(
            theme: buildTheme(Tok.light, 16),
            home: Builder(
              builder: (context) =>
                  TextButton(onPressed: () => showUpdateSheet(context, update), child: const Text('打开')),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      expect(find.text('有新版本 2.0.2'), findsOneWidget);
      expect(find.text('约 110 MB · 覆盖安装，数据不会丢'), findsOneWidget);
      expect(find.text('立即更新'), findsOneWidget);
      expect(find.text('以后再说'), force ? findsNothing : findsOneWidget);

      if (force) {
        await tester.tapAt(const Offset(10, 10));
        await tester.drag(find.text('有新版本 2.0.2'), const Offset(0, 400));
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.text('立即更新'), findsOneWidget);
        Navigator.of(tester.element(find.text('立即更新'))).pop();
      } else {
        // 「以后再说」不记任何东西：下次冷启动还会弹
        await tester.tap(find.text('以后再说'));
        expect(prefs.getKeys().where((k) => k.startsWith('update')), isEmpty);
      }
      await tester.pumpAndSettle();
      expect(find.text('立即更新'), findsNothing);
    });
  }
}
