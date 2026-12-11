// 插件宿主端到端：装包 → 开关 → beforeSend 注入 → 工具 → 权限 → 存储。需要 QuickJS 动态库（tools/test_plugins.ps1）。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_tavern/llm/model_source.dart';
import 'package:pocket_tavern/plugins/host.dart';
import 'package:pocket_tavern/plugins/store.dart';
import 'package:pocket_tavern/plugins/worker.dart';

Uint8List _zip(Map<String, String> files) {
  final a = Archive();
  for (final e in files.entries) {
    final b = utf8.encode(e.value);
    a.addFile(ArchiveFile('pkg/${e.key}', b.length, b));
  }
  return Uint8List.fromList(ZipEncoder().encode(a));
}

String _manifest(List<String> perms) => jsonEncode({
  'api': 1,
  'id': 'probe',
  'name': '探针',
  'version': '1.0.0',
  'main': 'main.js',
  'permissions': perms,
  'toggles': [
    {'id': 'on', 'label': '开', 'place': 'topbar'},
  ],
  'settings': [
    {'key': 'n', 'label': '次数', 'type': 'number', 'default': 2},
  ],
});

const _code = r'''
deeply.on('beforeSend', async (ctx) => {
  if (!ctx.toggles.on) return null;
  const n = await deeply.settings.get('n');
  const hits = (await deeply.storage.get('hits')) || 0;
  await deeply.storage.set('hits', hits + 1);
  return { context: '注入:' + ctx.text + ':' + n, sources: [{ url: 'https://ex.com/a', title: 'A' }, { url: 'javascript:alert(1)' }] };
});
deeply.on('afterReply', (ctx) => ({ text: ctx.reply + '!' }));
deeply.tools.register({ name: 'echo', description: '回声', parameters: { type: 'object', properties: { s: { type: 'string' } } } },
  async ({ s }) => ({ content: 'echo:' + s, sources: [{ url: 'https://ex.com/b' }] }));
deeply.commands.handle('net', async () => {
  try { await deeply.http.fetch('https://not-declared.com'); return { toast: 'leak' }; } catch (e) { return { toast: String(e.message) }; }
});
''';

void main() {
  Directory? dir;
  late ProviderContainer c;

  Future<PluginHost> setUp0(List<String> perms) async {
    final d = dir = await Directory.systemTemp.createTemp('plugin_host_test');
    final store = await PluginStore.open(d.path);
    c = ProviderContainer(overrides: [pluginStoreProvider.overrideWithValue(store)]);
    final host = c.read(pluginHostProvider.notifier);
    c.read(pluginHostProvider);
    await host.install(readPluginPackage(_zip({'plugin.json': _manifest(perms), 'main.js': _code})));
    return host;
  }

  tearDown(() async {
    final d = dir;
    if (d == null) return;
    dir = null;
    c.dispose();
    await d.delete(recursive: true);
  });

  test('有 prompt 权限：开关打开才注入，来源过滤非法链接，存储可读写', () async {
    final host = await setUp0(['prompt', 'tools', 'storage', 'reply.write']);
    void noop(String a, String b) {}

    var r = await host.beforeSend({'text': '你好'}, once: const {}, onProgress: noop);
    expect(r.isEmpty, isTrue, reason: '开关默认关');

    r = await host.beforeSend({'text': '你好'}, once: const {'probe': {'on': true}}, onProgress: noop);
    expect(r.context.single, '注入:你好:2');
    expect(r.sources.map((s) => s['url']), ['https://ex.com/a']);

    await host.setToggle('probe', 'on', true);
    await host.setSetting('probe', 'n', 5);
    r = await host.beforeSend({'text': 'x'}, once: const {}, onProgress: noop);
    expect(r.context.single, '注入:x:5');
    expect(await c.read(pluginStoreProvider).storageGet('probe', 'hits'), 2);

    expect(await host.afterReply({'reply': '好'}), '好!');

    final schema = host.toolSchemas.single['function'] as Map;
    expect(schema['name'], 'probe__echo');
    final into = PluginContribution();
    expect(await host.runTool('probe__echo', '{"s":"hi"}', into: into, onProgress: noop), 'echo:hi');
    expect(into.sources.single['url'], 'https://ex.com/b');
    expect(await host.runTool('probe__echo', '{坏', into: into, onProgress: noop), contains('JSON'));
  });

  test('没声明的权限一律拒绝：prompt / reply.write / 联网 / 工具', () async {
    final host = await setUp0(['storage']);
    void noop(String a, String b) {}
    final r = await host.beforeSend({'text': '你好'}, once: const {'probe': {'on': true}}, onProgress: noop);
    expect(r.context, isEmpty, reason: '没 prompt 权限不能往提示词里塞东西');
    expect(r.sources, isNotEmpty, reason: '来源只是展示，不需要 prompt');
    expect(await host.afterReply({'reply': '好'}), isNull);
    expect(host.toolSchemas, isEmpty, reason: '没 tools 权限不给模型看工具');
    expect((await host.runCommand('probe', 'net', {}))!['toast'], contains('PermissionDenied'));
  });

  test('联网只能访问声明过的网站', () async {
    final host = await setUp0(['network:example.com']);
    expect((await host.runCommand('probe', 'net', {}))!['toast'], contains('PermissionDenied'));
    await expectLater(
      host.callHost('probe', 'http.fetch', {'url': 'http://127.0.0.1:1/x'}),
      throwsA(isA<PluginError>()),
    );
  });

  test('ToolCallAccumulator 拼接流式分片', () {
    final acc = ToolCallAccumulator()
      ..add([
        {'index': 0, 'id': 'c1', 'function': {'name': 'probe__echo', 'arguments': '{"s":'}},
      ])
      ..add([
        {'index': 0, 'function': {'arguments': '"hi"}'}},
        {'index': 1, 'id': 'c2', 'function': {'name': 'b', 'arguments': '{}'}},
      ]);
    expect(acc.calls.map((c) => (c.id, c.name, c.arguments)), [('c1', 'probe__echo', '{"s":"hi"}'), ('c2', 'b', '{}')]);
  });
}
