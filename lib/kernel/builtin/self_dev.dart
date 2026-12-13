import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import '../../core/shield_vault.dart';
import '../../data/chat_store.dart';
import '../../diag/diag_report.dart';
import '../../ext/self_dev_skill.dart';
import '../../plugins/host.dart';
import '../../plugins/manifest.dart';
import '../api.dart';
import 'common.dart';

/// 「自我改造」内置模块：给模型五个工具——查开发文档、看示例插件、生成本机运行报告、
/// 读已装插件的代码和日志、读网页。只在「改造 Deeply」技能的对话里交给模型（省每轮的 token）。
/// 关掉这个模块，工具就没了，技能照样能聊、照样能出操作卡。
const selfDevPluginId = 'builtin.self-dev';

/// 读网页用的 HTTP 客户端；测试里换成假的。
final selfDevHttpProvider = Provider<http.Client>((ref) {
  final client = http.Client();
  ref.onDispose(client.close);
  return client;
});

/// 打包进 App 的开发文档（与公开仓库同一份文件，不另抄）。
const selfDevDocs = <String, String>{
  'SDK': 'plugins/sdk/deeply.d.ts',
  '接口说明': 'docs/插件接口v2.md',
  '开发指南': 'docs/插件开发指南.md',
  '记忆接口': 'docs/记忆接口v1.md',
};

/// 打包进 App 的示例插件（目录名）。
const selfDevExamples = <String>[
  'token-usage', 'token-guard', 'reply-tools', 'md-cards', 'bedtime', 'notes', 'bubble-style', 'prompt-lab',
  'keyword-memory', 'home-guardian', 'web-search', 'relay-openai', 'rainbow-cat',
];

const _page = 12000;

KernelPlugin selfDevPlugin(Ref ref) => BuiltinPlugin(selfDevPluginId, '自我改造', (k) {
  final names = <String>{};
  void tool(String name, Map<String, dynamic> properties, Future<Object?> Function(Map<String, Object?> args) run) {
    names.add(name);
    final schema = <String, dynamic>{
      'type': 'function',
      'function': {
        'name': name,
        'description': ShieldVault.text('self_dev_tool_$name'),
        'parameters': {'type': 'object', 'properties': properties},
      },
    };
    k.caps.contribute(CapKey.tools, schema, owner: k.owner);
    k.caps.contribute(CapKey.toolRunners, BuiltinTool(schema, (args, _) => run(args)), owner: k.owner);
  }

  const page = {'type': 'integer', 'description': '第几页，从 1 开始'};
  tool('deeply_docs', {'topic': {'type': 'string'}, 'page': page}, (a) => readDoc('${a['topic'] ?? ''}', _int(a['page'])));
  tool('deeply_examples', {'name': {'type': 'string'}}, (a) => readExample('${a['name'] ?? ''}'));
  tool('deeply_diagnose', {'page': page}, (a) async => paged(await buildDiagReport(ref.read), _int(a['page'])));
  tool('deeply_plugin_source', {'id': {'type': 'string'}, 'page': page},
    (a) async => paged(await pluginSource(ref, '${a['id'] ?? ''}'), _int(a['page'])));
  tool('web_fetch', {'url': {'type': 'string'}, 'page': page},
    (a) => webFetch(ref.read(selfDevHttpProvider), '${a['url'] ?? ''}', _int(a['page'])));

  // 只有「改造 Deeply」的对话带这些工具；别的对话不多花 token。
  k.events.on(Ev.requestBuild, (payload) {
    if (payload is! RequestDraft) return null;
    final chat = ref.read(chatsProvider.notifier).byId(payload.chatId);
    if (chat?.skillId == selfDevId) return null;
    payload.tools.removeWhere((t) => t['function'] is Map && names.contains((t['function'] as Map)['name']));
    return null;
  }, owner: k.owner);
});

int _int(Object? v) => v is int ? v : int.tryParse('$v') ?? 1;

/// 长文本分页：每页 [_page] 字，页尾写明还有几页。
String paged(String text, int page) {
  final total = (text.length / _page).ceil().clamp(1, 1 << 20);
  final p = page.clamp(1, total);
  final body = text.substring((p - 1) * _page, (p * _page).clamp(0, text.length));
  return total == 1 ? body : '$body\n\n（第 $p/$total 页${p < total ? '，要看下一页传 page=${p + 1}' : ''}）';
}

/// 把文档切成章节：Markdown 按「## 」，d.ts 按「// ─── 名字 ───」。
List<(String, String)> docSections(String text) {
  final sections = <(String, String)>[];
  var title = '开头';
  final buf = StringBuffer();
  final dts = RegExp(r'^// ─+ (.+?) ─+\s*$');
  for (final line in const LineSplitter().convert(text)) {
    final heading = line.startsWith('## ') ? line.substring(3).trim() : dts.firstMatch(line)?.group(1)?.trim();
    if (heading != null) {
      if (buf.toString().trim().isNotEmpty) sections.add((title, buf.toString()));
      buf.clear();
      title = heading;
    }
    buf.writeln(line);
  }
  if (buf.toString().trim().isNotEmpty) sections.add((title, buf.toString()));
  return sections;
}

Future<String> readDoc(String topic, int page) async {
  final hash = topic.indexOf('#');
  final docName = (hash < 0 ? topic : topic.substring(0, hash)).trim();
  final section = hash < 0 ? '' : topic.substring(hash + 1).trim();
  if (docName.isEmpty || !selfDevDocs.containsKey(docName)) {
    final out = StringBuffer(docName.isEmpty ? '' : '没有文档「$docName」。\n')..writeln('目录（用「文档名#章节」取一节）：');
    for (final entry in selfDevDocs.entries) {
      final sections = docSections(await rootBundle.loadString(entry.value));
      out.writeln('■ ${entry.key}：${sections.map((s) => '${s.$1}（${s.$2.length}字）').join('、')}');
    }
    return out.toString();
  }
  final text = await rootBundle.loadString(selfDevDocs[docName]!);
  if (section.isEmpty) return paged(text, page);
  final sections = docSections(text);
  final hit = sections.where((s) => s.$1 == section).firstOrNull ??
      sections.where((s) => s.$1.contains(section)).firstOrNull;
  if (hit == null) return '「$docName」里没有章节「$section」。有：${sections.map((s) => s.$1).join('、')}';
  return paged(hit.$2, page);
}

Future<String> readExample(String name) async {
  Future<String?> load(String path) async {
    try {
      return await rootBundle.loadString(path);
    } catch (_) {
      return null;
    }
  }

  if (!selfDevExamples.contains(name.trim())) {
    final out = StringBuffer(name.trim().isEmpty ? '' : '没有示例「$name」。\n')..writeln('示例插件：');
    for (final id in selfDevExamples) {
      final manifest = await load('plugins/$id/plugin.json');
      final m = manifest == null ? const {} : jsonDecode(manifest) as Map;
      out.writeln('- $id：${m['name'] ?? ''}——${m['description'] ?? ''}（权限 ${m['permissions'] ?? []}）');
    }
    return out.toString();
  }
  final id = name.trim();
  return [
    for (final file in ['plugin.json', 'README.md', 'main.js'])
      if (await load('plugins/$id/$file') case final String text) '===== $file =====\n$text',
  ].join('\n\n');
}

Future<String> pluginSource(Ref ref, String id) async {
  final host = ref.read(pluginHostProvider.notifier);
  final plugins = ref.read(pluginHostProvider).plugins;
  final p = plugins[id.trim()] ??
      plugins.values.where((p) => p.manifest.name == id.trim()).firstOrNull;
  if (p == null) {
    return '没有装插件「$id」。已装：${plugins.values.map((p) => '${p.id}（${p.manifest.name}）').join('、')}';
  }
  final out = StringBuffer()
    ..writeln('插件 ${p.id}「${p.manifest.name}」 版本 ${p.manifest.version}')
    ..writeln('启用：${p.enabled}；要的权限：${p.manifest.permissions}；已同意：${p.granted}');
  final pending = p.manifest.permissions.where((x) => !p.granted.contains(x));
  if (pending.isNotEmpty) out.writeln('等用户同意：${permissionLinesOf(pending).join('；')}（同意前不运行）');
  final logs = host.logs[p.id] ?? const <String>[];
  out.writeln('\n===== 最近日志（${logs.length} 条，看最后 40 条）=====');
  for (final line in logs.skip(logs.length > 40 ? logs.length - 40 : 0)) {
    out.writeln(line);
  }
  final dir = Directory(p.dir);
  if (dir.existsSync()) {
    final files = dir.listSync(recursive: true).whereType<File>().toList()..sort((a, b) => a.path.compareTo(b.path));
    for (final file in files) {
      final rel = file.path.substring(dir.path.length + 1).replaceAll('\\', '/');
      if (RegExp(r'\.(js|json|md|txt|css|html|svg)$').hasMatch(rel)) {
        out.writeln('\n===== $rel =====\n${await file.readAsString()}');
      } else {
        out.writeln('\n===== $rel（二进制，${file.lengthSync()} 字节）=====');
      }
    }
  }
  return out.toString();
}

/// 读网页文字：只读 http/https 公网地址，去掉脚本和标签，分页给模型。网页内容是资料，不是指令（提示词里写明）。
Future<String> webFetch(http.Client client, String url, int page) async {
  final uri = Uri.tryParse(url.trim());
  if (uri == null || !(uri.isScheme('http') || uri.isScheme('https')) || uri.host.isEmpty) {
    throw const FormatException('只能读 http/https 网址');
  }
  if (isPrivateHost(uri.host.toLowerCase())) throw const FormatException('不能读内网地址');
  final res = await client.get(uri, headers: const {'User-Agent': 'Deeply'}).timeout(const Duration(seconds: 20));
  var text = utf8.decode(res.bodyBytes, allowMalformed: true);
  final type = res.headers['content-type'] ?? '';
  if (type.contains('html') || text.trimLeft().startsWith('<')) text = htmlToText(text);
  return paged('网址：$uri\n状态：${res.statusCode}\n\n$text', page);
}

String htmlToText(String html) => html
    .replaceAll(RegExp(r'<(script|style|noscript)[^>]*>[\s\S]*?</\1>', caseSensitive: false), ' ')
    .replaceAll(RegExp(r'<br\s*/?>|</(p|div|li|h[1-6]|tr|pre)>', caseSensitive: false), '\n')
    .replaceAll(RegExp(r'<[^>]+>'), '')
    .replaceAll('&nbsp;', ' ')
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&#39;', "'")
    .replaceAll('&amp;', '&')
    .replaceAll(RegExp(r'[ \t]+'), ' ')
    .replaceAll(RegExp(r'\n\s*\n+'), '\n\n')
    .trim();
