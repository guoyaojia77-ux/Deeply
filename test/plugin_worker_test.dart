// 需要 QuickJS 动态库：flutter test 时把 flutter_js 的 windows/shared 目录放进 PATH（tools/test_plugins.ps1 会做）。
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_tavern/plugins/manifest.dart';
import 'package:pocket_tavern/plugins/worker.dart';

final _m = PluginManifest.parse({'api': 1, 'id': 'demo', 'name': '演示'});

Future<PluginWorker> _start(String code, {List<(String, Object?)>? calls}) => PluginWorker.start(
  manifest: _m,
  code: code,
  app: {'version': 'test', 'api': 1},
  onHost: (method, args) async {
    calls?.add((method, args));
    if (method == 'settings.get') return {'count': 3};
    if (method == 'http.fetch') throw const PluginError('PermissionDenied: network');
    return null;
  },
);

void main() {
  test('事件钩子：多个处理函数结果合并，宿主调用能拿到返回值', () async {
    final calls = <(String, Object?)>[];
    final w = await _start(r'''
      deeply.on('beforeSend', async (ctx) => {
        const s = await deeply.settings.get();
        await deeply.ui.progress('搜：' + ctx.text);
        return { context: ctx.text + ':' + s.count };
      });
      deeply.on('beforeSend', () => ({ sources: [{ url: 'https://a.com' }] }));
    ''', calls: calls);
    final r = await w.call('event', 'beforeSend', {'text': '你好'}) as Map;
    expect(r['context'], '你好:3');
    expect((r['sources'] as List).single['url'], 'https://a.com');
    expect(calls.map((c) => c.$1), ['settings.get', 'ui.progress']);
    expect((calls[1].$2 as Map)['text'], '搜：你好');
    w.kill();
  });

  test('工具登记和调用；宿主拒绝时插件拿到错误', () async {
    final w = await _start(r'''
      deeply.tools.register({ name: 'add', description: '加法', parameters: { type: 'object' } }, ({ a, b }) => a + b);
      deeply.commands.handle('go', async () => {
        try { await deeply.http.fetch('https://x.com'); return 'no'; } catch (e) { return 'denied:' + e.message; }
      });
    ''');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(w.tools['add']?['description'], '加法');
    expect(await w.call('tool', 'add', {'a': 2, 'b': 3}), 5);
    expect(await w.call('command', 'go', {}), 'denied:PermissionDenied: network');
    expect(await w.call('event', 'nobody', {}), isNull);
    w.kill();
  });

  test('死循环：超时杀掉，不拖住主线程', () async {
    final w = await _start(r'''deeply.commands.handle('spin', () => { while (true) {} });''');
    final sw = Stopwatch()..start();
    await expectLater(
      w.call('command', 'spin', {}, timeout: const Duration(milliseconds: 500)),
      throwsA(isA<PluginError>()),
    );
    expect(sw.elapsedMilliseconds, lessThan(2000));
    expect(w.dead, isTrue);
  });

  test('代码写错：启动失败并给出原因', () async {
    await expectLater(_start('this is not js ('), throwsA(isA<PluginError>()));
  });

  test('沙箱里没有 fetch / XMLHttpRequest', () async {
    final w = await _start(r'''
      deeply.commands.handle('probe', () => [typeof fetch, typeof XMLHttpRequest, typeof require, typeof deeply.http.fetch].join(','));
    ''');
    expect(await w.call('command', 'probe', {}), 'undefined,undefined,undefined,function');
    w.kill();
  });

  test('清单：权限、网络域名、路径校验', () {
    final m = PluginManifest.parse({
      'api': 1,
      'id': 'web-search',
      'main': 'src/main.js',
      'permissions': ['network:m.so.com', 'network:*.bing.com', 'prompt', 'bogus', 'network:http://x'],
      'settings': [
        {'key': 'count', 'type': 'number', 'min': 1, 'max': 10, 'default': 6},
        {'key': 'bad key', 'type': 'text'},
      ],
      'contributes': {
        'toggles': [
          {'id': 'web', 'label': '联网', 'place': 'topbar'},
        ],
        'panels': [
          {'id': 'p', 'page': '../evil.html'},
          {'id': 'q', 'page': 'ui/index.html'},
        ],
      },
    });
    expect(m.permissions, ['network:m.so.com', 'network:*.bing.com', 'prompt']);
    expect(m.allowsHost('m.so.com'), isTrue);
    expect(m.allowsHost('cn.bing.com'), isTrue);
    expect(m.allowsHost('evil.com'), isFalse);
    expect(m.allowsHost('127.0.0.1'), isFalse);
    expect(m.settings.single.normalize(99), 10);
    expect(m.panels.single.page, 'ui/index.html');
    expect(m.main, 'src/main.js');
    expect(m.permissionLines, ['联网访问 m.so.com、*.bing.com', '往发给模型的内容里补充资料']);
    expect(() => PluginManifest.parse({'api': 9, 'id': 'x'}), throwsFormatException);
    expect(() => PluginManifest.parse({'api': 1, 'id': 'Bad Id'}), throwsFormatException);
  });
}
