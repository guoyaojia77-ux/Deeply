import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import 'pack_files.dart';

const _promptLimit = 30000;

/// 技能 / 插件包。纯文字，不含代码。
///
/// - **技能**：一段说明（prompt），用它开一段专门的对话，比如「小红书文案」「英语陪练」。
/// - **插件**：一组快捷指令（actions），出现在输入框 ＋ 菜单里，任何对话都能一键用，比如「润色」「翻译」。
///   指令里可以写 `{{input}}`（输入框里的字）和 `{{last}}`（上一条回复）。
///
/// 一个包可以只有技能、只有插件，或两样都有。可以导入：
/// - `skill.json`（或 `plugin.json`）；
/// - `SKILL.md`：开头 `---` 之间写 `name:`、`description:`，正文就是说明；
/// - 装着以上文件的 zip（json 里可以用 `"promptFile": "SKILL.md"` 引用同目录的长说明）。
///
/// ```json
/// { "type": "skill", "id": "xhs", "name": "小红书文案", "author": "…", "description": "一句话介绍",
///   "prompt": "你是……", "greeting": "发我主题，我来写标题和正文",
///   "actions": [ { "name": "润色", "sub": "把输入框里的话改顺", "prompt": "帮我润色：\n{{input}}" } ] }
/// ```
class SkillPack {
  const SkillPack({
    required this.id,
    required this.name,
    this.author = '',
    this.description = '',
    this.prompt = '',
    this.greeting = '',
    this.actions = const [],
    this.enabled = true,
    this.promptTruncated = false,
    this.global = false,
  });
  final String id, name, author, description, prompt, greeting;
  final List<SkillAction> actions;
  final bool enabled, promptTruncated, global;

  bool get isSkill => prompt.trim().isNotEmpty;
  bool get isPlugin => actions.isNotEmpty;

  SkillPack _withEnabled(bool value) => SkillPack(
    id: id,
    name: name,
    author: author,
    description: description,
    prompt: prompt,
    greeting: greeting,
    actions: actions,
    enabled: value,
    promptTruncated: promptTruncated,
    global: global,
  );

  SkillPack _withGlobal(bool value) => SkillPack(
    id: id,
    name: name,
    author: author,
    description: description,
    prompt: prompt,
    greeting: greeting,
    actions: actions,
    enabled: enabled,
    promptTruncated: promptTruncated,
    global: value,
  );

  Map<String, dynamic> toJson() => {
    'type': 'skill',
    'schema': 1,
    'id': id,
    'name': name,
    'author': author,
    'description': description,
    'prompt': prompt,
    'greeting': greeting,
    'enabled': enabled,
    'global': global,
    'actions': [for (final a in actions) a.toJson()],
  };

  factory SkillPack.fromJson(Map<String, dynamic> j, {required String id, String? promptOverride}) {
    final prompt = promptOverride ?? '${j['prompt'] ?? ''}';
    var end = prompt.length;
    if (end > _promptLimit) {
      end = 0;
      for (final rune in prompt.runes.take(_promptLimit)) {
        end += rune > 0xffff ? 2 : 1;
      }
    }
    return SkillPack(
      id: id,
      name: _clip('${j['name'] ?? '技能'}', 24),
      author: _clip('${j['author'] ?? ''}', 40),
      description: _clip('${j['description'] ?? ''}', 200),
      prompt: _clip(prompt, end),
      greeting: _clip('${j['greeting'] ?? ''}', 600),
      actions: [
        for (final a in (j['actions'] as List?) ?? const [])
          if (a is Map && '${a['prompt'] ?? ''}'.trim().isNotEmpty) SkillAction.fromJson(a.cast<String, dynamic>()),
      ].take(12).toList(),
      enabled: j['enabled'] != false,
      promptTruncated: end < prompt.length,
      global: j['global'] == true,
    );
  }
}

class SkillAction {
  const SkillAction({required this.name, this.sub = '', required this.prompt});
  final String name, sub, prompt;

  bool get needsInput => prompt.contains('{{input}}');
  bool get needsLast => prompt.contains('{{last}}');

  Map<String, dynamic> toJson() => {'name': name, 'sub': sub, 'prompt': prompt};
  factory SkillAction.fromJson(Map<String, dynamic> j) => SkillAction(
    name: _clip('${j['name'] ?? '指令'}', 12),
    sub: _clip('${j['sub'] ?? ''}', 40),
    prompt: _clip('${j['prompt']}', 4000),
  );

  /// 把指令里的占位换成真实内容。
  String fill({required String input, required String last}) =>
      prompt.replaceAll('{{input}}', input).replaceAll('{{last}}', last).trim();
}

String _clip(String s, int n) => s.length > n ? s.substring(0, n) : s;

/// 解析 SKILL.md：开头 --- 之间是 key: value，后面是正文。
({Map<String, dynamic> meta, String body}) parseSkillMd(String text) {
  final m = RegExp(r'^﻿?---\s*\n([\s\S]*?)\n---\s*\n?').firstMatch(text);
  if (m == null) return (meta: <String, dynamic>{}, body: text.trim());
  final meta = <String, dynamic>{};
  for (final line in m.group(1)!.split('\n')) {
    final i = line.indexOf(':');
    if (i <= 0) continue;
    var v = line.substring(i + 1).trim();
    if (v.length >= 2 && (v.startsWith('"') && v.endsWith('"') || v.startsWith("'") && v.endsWith("'"))) {
      v = v.substring(1, v.length - 1);
    }
    meta[line.substring(0, i).trim()] = v;
  }
  return (meta: meta, body: text.substring(m.end).trim());
}

class SkillStore {
  SkillStore(this.dir, this.packs, {Map<String, String>? unreadable}) : unreadable = unreadable ?? {};
  final Directory dir;
  final Map<String, SkillPack> packs;

  /// 启动时读不了的技能文件：文件名 → 原因。文件原样留着不删，列表里照实显示
  /// （不能悄悄跳过：更新后格式校验变严时，用户会以为技能丢了）。
  final Map<String, String> unreadable;
  int _lastAddedTimestamp = 0;
  final _actionCards = <String, String>{};

  static Future<SkillStore> open({Directory? directory}) async {
    final dir = directory ?? Directory('${(await getApplicationSupportDirectory()).path}/skills');
    final packs = <String, SkillPack>{};
    final unreadable = <String, String>{};
    if (await dir.exists()) {
      await for (final f in dir.list()) {
        if (f is! File || !f.path.endsWith('.json')) continue;
        final id = f.uri.pathSegments.last.replaceAll('.json', '');
        try {
          packs[id] = SkillPack.fromJson(jsonDecode(await f.readAsString()) as Map<String, dynamic>, id: id);
        } catch (e) {
          unreadable['$id.json'] = '$e';
        }
      }
    }
    return SkillStore(dir, packs, unreadable: unreadable);
  }

  /// 保存聊天里做好的技能。同名技能各存一份。
  Future<SkillPack> add(Map<String, dynamic> j) async {
    final pack = _newPack(j);
    await dir.create(recursive: true);
    await File('${dir.path}/${pack.id}.json').writeAsString(jsonEncode(pack.toJson()));
    packs[pack.id] = pack;
    return pack;
  }

  SkillPack? savedCard(String cardKey, SkillPack preview) {
    // 纯插件的正文在快捷指令里，包级 prompt 可以为空。
    String promptOf(SkillPack pack) => pack.isPlugin && !pack.isSkill
        ? jsonEncode([for (final action in pack.actions) action.prompt])
        : pack.prompt;
    final prompt = promptOf(preview);
    bool matches(SkillPack pack) =>
        pack.isPlugin == preview.isPlugin &&
        pack.isSkill == preview.isSkill &&
        pack.name == preview.name &&
        promptOf(pack) == prompt;
    final known = packs[_actionCards[cardKey]];
    if (known != null && matches(known)) return known;
    for (final pack in packs.values) {
      if (matches(pack)) return pack;
    }
    return null;
  }

  /// 卡片用新的本地 ID，避免覆盖已经导入的同名包。
  SkillPack? addFromCard(String cardKey, SkillPack preview) {
    if (savedCard(cardKey, preview) != null) return null;
    final pack = _newPack(preview.toJson());
    _save(pack);
    _actionCards[cardKey] = pack.id;
    return pack;
  }

  SkillPack _newPack(Map<String, dynamic> j) {
    final name = safeId(_clip('${j['name'] ?? ''}', 24), 'new');
    var timestamp = DateTime.now().microsecondsSinceEpoch;
    if (timestamp <= _lastAddedTimestamp) timestamp = _lastAddedTimestamp + 1;
    String id;
    do {
      id = 'skill_${name}_$timestamp';
      timestamp++;
    } while (packs.containsKey(id));
    _lastAddedTimestamp = timestamp - 1;
    return SkillPack.fromJson(j, id: id);
  }

  /// 按文件名判断格式：zip / json / md。
  /// 粘贴进来的文字：大括号开头当 skill.json，其余当 SKILL.md。
  static String pastedFileName(String text) => text.trimLeft().startsWith('{') ? 'skill.json' : '粘贴的技能.md';

  /// 什么样的 JSON 都收：
  /// - zip 里有 skill.json / plugin.json / SKILL.md：按一个包导（带参考资料）；
  /// - 否则 zip 里有几个 JSON 就导几个，每个一个技能或插件；
  /// - 一个 JSON 里是数组的，拆开逐个导。
  /// 不是技能 / 插件的（比如主题）跳过，记在 skipped 里；一个都没导成才报错。
  Future<({List<SkillPack> packs, int skipped})> importAll(Uint8List bytes, String fileName) async {
    final isZip = bytes.length >= 4 && bytes[0] == 0x50 && bytes[1] == 0x4b;
    final parts = <(Uint8List, String)>[];
    if (isZip) {
      Archive zip;
      try {
        zip = ZipDecoder().decodeBytes(bytes);
      } catch (_) {
        throw const ExtError('这不是 zip 压缩包');
      }
      final files = zip.files.where((f) => f.isFile && !f.isSymbolicLink).toList();
      String base(ArchiveFile f) => f.name.split('/').last;
      const manifests = {'skill.json', 'plugin.json', 'skill.md'};
      if (files.any((f) => manifests.contains(base(f).toLowerCase()))) {
        return (packs: [await import(bytes, fileName)], skipped: 0);
      }
      final jsons = files.where((f) => base(f).toLowerCase().endsWith('.json')).toList()
        ..sort((a, b) => a.name.compareTo(b.name));
      if (jsons.isEmpty) return (packs: [await import(bytes, fileName)], skipped: 0); // 交给原来的报错
      var unpacked = 0;
      for (final f in jsons) {
        unpacked += f.size;
        if (unpacked > 40 * 1024 * 1024) throw const ExtError('解压后太大了');
        parts.add((Uint8List.fromList(f.content), base(f)));
      }
    } else {
      parts.add((bytes, fileName));
    }
    final packs = <SkillPack>[];
    var skipped = 0;
    ExtError? lastError;
    for (final (data, name) in parts) {
      final lower = name.toLowerCase();
      final looksJson = lower.endsWith('.json') || utf8.decode(data, allowMalformed: true).trimLeft().startsWith('[');
      Object? decoded;
      if (looksJson) {
        try {
          decoded = jsonDecode(utf8.decode(data, allowMalformed: true));
        } catch (_) {
          decoded = null;
        }
      }
      final items = decoded is List
          ? [
              for (final m in decoded)
                if (m is Map)
                  (Uint8List.fromList(utf8.encode(jsonEncode(m))), lower.endsWith('.json') ? name : '$name.json'),
            ]
          : [(data, looksJson && !lower.endsWith('.json') ? '$name.json' : name)];
      for (final (d, n) in items) {
        try {
          packs.add(await import(d, n));
        } on ExtError catch (e) {
          if (parts.length == 1 && items.length == 1) rethrow;
          skipped++;
          lastError = e;
        }
      }
    }
    if (packs.isEmpty) throw lastError ?? const ExtError('里面没有能用的技能或插件');
    return (packs: packs, skipped: skipped);
  }

  Future<SkillPack> import(Uint8List bytes, String fileName) async {
    final lower = fileName.toLowerCase();
    Map<String, dynamic> j;
    String? prompt;
    if (lower.endsWith('.json')) {
      try {
        j = jsonDecode(utf8.decode(bytes, allowMalformed: true)) as Map<String, dynamic>;
      } catch (_) {
        throw const ExtError('这个 JSON 写坏了，读不出来');
      }
    } else if (lower.endsWith('.md') || lower.endsWith('.txt')) {
      final md = parseSkillMd(utf8.decode(bytes, allowMalformed: true));
      j = {
        ...md.meta,
        'name': _skillName(
          md.meta['name'],
          md.body,
          fileName.replaceFirst(RegExp(r'\.(md|txt)$', caseSensitive: false), ''),
        ),
      };
      prompt = md.body;
    } else {
      final r = readPackZip(
        bytes,
        manifests: const ['skill.json', 'plugin.json', 'SKILL.md'],
        includeReferences: true,
        anyJson: true,
      );
      final path = r.manifestPath.split('/');
      var source = path.last;
      if (r.manifest != null) {
        j = r.manifest!;
        final pf = j['promptFile'];
        if (pf is String && r.files[pf] != null) {
          source = pf;
          prompt = parseSkillMd(utf8.decode(r.files[pf]!, allowMalformed: true)).body;
        }
      } else {
        final md = parseSkillMd(r.text ?? '');
        final fallback = path.length > 1 && path[path.length - 2] != '.'
            ? path[path.length - 2]
            : fileName.replaceFirst(RegExp(r'\.zip$', caseSensitive: false), '');
        j = {...md.meta, 'name': _skillName(md.meta['name'], md.body, fallback)};
        prompt = md.body;
      }
      final body = prompt ?? '${j['prompt'] ?? ''}';
      if (body.trim().isNotEmpty) {
        final referenceRoot = source.substring(0, source.lastIndexOf('/') + 1);
        final paths =
            r.files.keys
                .where(
                  (p) =>
                      p != source &&
                      p.startsWith(referenceRoot) &&
                      RegExp(r'\.(md|txt)$', caseSensitive: false).hasMatch(p),
                )
                .toList()
              ..sort();
        final text = StringBuffer(body);
        for (final p in paths) {
          if (text.length > _promptLimit && text.toString().runes.take(_promptLimit + 1).length > _promptLimit) {
            break;
          }
          text.write('\n\n## 参考：${p.substring(referenceRoot.length)}\n');
          text.write(utf8.decode(r.files[p]!, allowMalformed: true));
        }
        prompt = text.toString();
      }
    }
    if (j['type'] == 'theme' || j.containsKey('light')) {
      throw const ExtError('这是主题包，请到「设置 › 外观 › 主题」里导入');
    }
    final id = 'skill_${safeId(j['id'] ?? j['name'], DateTime.now().millisecondsSinceEpoch.toString())}';
    final pack = SkillPack.fromJson(j, id: id, promptOverride: prompt);
    if (!pack.isSkill && !pack.isPlugin) {
      throw const ExtError('包里既没有技能说明（prompt），也没有快捷指令（actions）');
    }
    _save(pack);
    return pack;
  }

  Future<void> setEnabled(String id, bool enabled) async {
    final pack = packs[id];
    if (pack == null || pack.enabled == enabled) return;
    _save(pack._withEnabled(enabled));
  }

  /// 全局技能：它的说明会注入到每一段对话（不论问问 / 陪聊 / 角色扮演）。
  Future<void> setGlobal(String id, bool global) async {
    final pack = packs[id];
    if (pack == null || pack.global == global) return;
    _save(pack._withGlobal(global));
  }

  /// 先写临时文件，再替换旧文件。内存和文件在同一次操作中更新。
  void _save(SkillPack pack) {
    dir.createSync(recursive: true);
    final path = '${dir.path}/${pack.id}.json';
    final tmp = File('$path.tmp');
    tmp.writeAsStringSync(jsonEncode(pack.toJson()));
    tmp.renameSync(path);
    packs[pack.id] = pack;
  }

  Future<void> remove(String id) async {
    final f = File('${dir.path}/$id.json');
    if (f.existsSync()) f.deleteSync();
    packs.remove(id);
  }

  Future<void> undoRemove(SkillPack p) async {
    _save(p);
  }

  Future<void> reload() async {
    final fresh = await open(directory: dir);
    packs
      ..clear()
      ..addAll(fresh.packs);
    unreadable
      ..clear()
      ..addAll(fresh.unreadable);
  }
}

/// SKILL.md 的 name 常是给程序看的英文代号（如 my-writing-skill）。
/// 这时如果正文第一行是「# 标题」，用标题当显示名。
String _skillName(Object? name, String body, String fallback) {
  final n = _nameOr(name, fallback);
  if (!RegExp(r'^[a-z0-9_\-]+$').hasMatch(n)) return n;
  final h1 = RegExp(r'^#\s+(.+)$', multiLine: true).firstMatch(body)?.group(1)?.trim();
  return h1 == null || h1.isEmpty ? n : h1;
}

String _nameOr(Object? name, String fallback) => name is String && name.trim().isNotEmpty ? name : fallback;

final skillStoreProvider = Provider<SkillStore>((ref) => throw UnimplementedError());

class SkillsNotifier extends Notifier<Map<String, SkillPack>> {
  @override
  Map<String, SkillPack> build() => Map.of(ref.watch(skillStoreProvider).packs);
  void refresh() => state = Map.of(ref.read(skillStoreProvider).packs);
}

final skillsProvider = NotifierProvider<SkillsNotifier, Map<String, SkillPack>>(SkillsNotifier.new);
