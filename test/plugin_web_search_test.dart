// 联网搜索插件（plugins/web-search，纯 JS）在真沙箱里跑。需要 QuickJS 动态库（tools/test_plugins.ps1）。
// 设 DEEPLY_LIVE_SEARCH=1 时额外真的联网搜一次。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_tavern/plugins/host.dart';
import 'package:pocket_tavern/plugins/manifest.dart';
import 'package:pocket_tavern/plugins/store.dart';
import 'package:pocket_tavern/plugins/worker.dart';

const _so360 = '''
<div class="g-card res-list og" data-pcurl="https://hmxt.org/" data-jss='{}'>
  <a class=alink href="https://m.so.com/jump?u=https%3A%2F%2Fhmxt.org%2F&amp;m=1"><h3 class="res-title"> <em>鸿蒙</em>星图 </h3>
  <p class="g-main summary"> HarmonyOS 是华为推出的&nbsp;<b>系统</b> </p></a>
  <div class="res-supplement"><cite><span class='res-site-name'>星图网</span></cite></div>
</div>
<div class="g-card res-list mso" data-jss='{}'>
  <a class=alink href="https://m.so.com/jump?u=https%3A%2F%2Fm.example.com%2Fa&amp;m=2"><h3 class="res-title">第二条</h3></a>
  <div class="con"><p class="info">更新时间：2025年</p></div>
</div>
<div class="g-card res-list" data-pcurl="https://www.so.com/x"><h3 class="res-title">360 自家</h3></div>
<div class="g-card res-list" data-pcurl="https://hmxt.org/"><h3 class="res-title">重复</h3></div>''';

String _bing() {
  final encoded = base64Url.encode(utf8.encode('https://example.org/新闻?id=1')).replaceAll('=', '');
  return '''
<li class="b_algo" data-id><h2><a href="https://example.com/x" h="ID=1">Example <strong>Title</strong></a></h2>
<div class="b_caption"><p class="b_lineclamp2">Desc &amp; more</p></div></li>
<li class="b_algo"><h2 class=""><a href="https://www.bing.com/ck/a?!&amp;&amp;p=abc&amp;u=a1$encoded&amp;ntb=1">跳转</a></h2>
<p>摘要二</p></li>''';
}

final _dir = Directory('plugins/web-search');

Map<String, Object?> _settings = {'engine': 'auto', 'count': 6, 'skipNative': true};

Future<PluginWorker> _start(List<String> fetched, {String so360 = _so360}) async {
  final m = PluginManifest.parse(jsonDecode(await File('${_dir.path}/plugin.json').readAsString()) as Map<String, dynamic>);
  return PluginWorker.start(
    manifest: m,
    code: await File('${_dir.path}/main.js').readAsString(),
    app: {'version': 'test', 'api': 1},
    onHost: (method, args) async {
      final a = args as Map;
      switch (method) {
        case 'settings.get':
          return a['key'] == null ? _settings : _settings[a['key']];
        case 'ui.progress':
          return null;
        case 'http.fetch':
          final url = '${a['url']}';
          fetched.add(url);
          if (url.startsWith('https://m.so.com/')) return {'status': 200, 'text': so360};
          if (url.startsWith('https://cn.bing.com/')) return {'status': 200, 'text': _bing()};
          throw const PluginError('PermissionDenied');
      }
      throw PluginError('unexpected $method');
    },
  );
}

void main() {
  test('清单合法，声明的权限只有搜索引擎域名', () async {
    final m = PluginManifest.parse(jsonDecode(await File('${_dir.path}/plugin.json').readAsString()) as Map<String, dynamic>);
    expect(m.id, 'web-search');
    expect(m.allowsHost('m.so.com'), isTrue);
    expect(m.allowsHost('evil.com'), isFalse);
    expect(m.toggles.single.place, 'topbar');
    expect(m.commands.single.place, 'plus');
  });

  test('解析：360 去重去自家卡片，必应解跳转链接', () async {
    final w = await _start([]);
    // 直接在沙箱里调解析函数（插件暴露给测试的 __webSearch）
    final so = await w.call('tool', 'web_search', {'query': '鸿蒙'}) as Map;
    final content = so['content'] as String;
    expect(content, contains('[1] 鸿蒙星图（星图网）'));
    expect(content, contains('HarmonyOS 是华为推出的 系统'));
    expect(content, contains('[2] 第二条（m.example.com）'));
    expect(content, isNot(contains('360 自家')));
    expect((so['sources'] as List).map((s) => s['url']), ['https://hmxt.org/', 'https://m.example.com/a']);
    w.kill();

    _settings = {..._settings, 'engine': 'bing'};
    final w2 = await _start([]);
    final bing = await w2.call('tool', 'web_search', {'query': 'x'}) as Map;
    expect((bing['sources'] as List).map((s) => s['url']), ['https://example.com/x', 'https://example.org/新闻?id=1']);
    expect(bing['content'], contains('Desc & more'));
    w2.kill();
    _settings = {..._settings, 'engine': 'auto'};
  });

  test('360 没结果时换必应；都没结果让模型如实说', () async {
    final fetched = <String>[];
    final w = await _start(fetched, so360: '<html></html>');
    final r = await w.call('tool', 'web_search', {'query': 'x'}) as Map;
    expect(fetched.length, 2);
    expect(fetched.last, startsWith('https://cn.bing.com/search'));
    expect((r['sources'] as List), hasLength(2));
    w.kill();
  });

  test('beforeSend：开关关着不搜；开着搜，短句带上前一句；原生联网时跳过', () async {
    final fetched = <String>[];
    final w = await _start(fetched);
    expect(await w.call('event', 'beforeSend', {'text': '那明天呢', 'toggles': {'web': false}}), isNull);
    expect(fetched, isEmpty);
    final r = await w.call('event', 'beforeSend', {
      'text': '那明天呢',
      'toggles': {'web': true},
      'history': [
        {'role': 'user', 'content': '杭州今天天气怎么样'},
        {'role': 'assistant', 'content': '晴'},
        {'role': 'user', 'content': '那明天呢'},
      ],
    }) as Map;
    expect(Uri.parse(fetched.single).queryParameters['q'], '杭州今天天气怎么样 那明天呢');
    expect(r['context'], startsWith('<联网搜索>'));
    expect(await w.call('event', 'beforeSend', {'text': '你好呀朋友们大家好', 'toggles': {'web': true}, 'nativeWeb': true}), isNull);
    w.kill();
  });

  test('「联网搜一下」命令：带上一次性联网开关发出', () async {
    final w = await _start([]);
    expect(await w.call('command', 'search', {'input': '  今天新闻 '}), {'send': '今天新闻', 'once': {'web': true}});
    expect((await w.call('command', 'search', {'input': ''}) as Map)['toast'], isNotNull);
    w.kill();
  });

  test('打成 zip 能被 App 正常读取', () async {
    final a = Archive();
    for (final f in _dir.listSync().whereType<File>()) {
      final b = await f.readAsBytes();
      a.addFile(ArchiveFile('联网搜索/${f.uri.pathSegments.last}', b.length, b));
    }
    final pkg = readPluginPackage(Uint8List.fromList(ZipEncoder().encode(a)));
    expect(pkg.files.keys, containsAll(['plugin.json', 'main.js']));
  });

  test('真联网（DEEPLY_LIVE_SEARCH=1 才跑）', () async {
    final tmp = await Directory.systemTemp.createTemp('live');
    final store = await PluginStore.open(tmp.path);
    final c = ProviderContainer(overrides: [pluginStoreProvider.overrideWithValue(store)]);
    final host = c.read(pluginHostProvider.notifier);
    c.read(pluginHostProvider);
    final a = Archive();
    for (final f in _dir.listSync().whereType<File>()) {
      final b = await f.readAsBytes();
      a.addFile(ArchiveFile(f.uri.pathSegments.last, b.length, b));
    }
    await host.install(readPluginPackage(Uint8List.fromList(ZipEncoder().encode(a))));
    final out = await host.beforeSend({'text': '2026年12月 杭州 天气'}, once: const {'web-search': {'web': true}}, onProgress: (_, _) {});
    // ignore: avoid_print
    print(out.context.join('\n'));
    expect(out.sources, isNotEmpty);
    c.dispose();
    await tmp.delete(recursive: true);
  }, skip: Platform.environment['DEEPLY_LIVE_SEARCH'] != '1');
}
