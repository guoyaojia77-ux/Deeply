import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../characters/card_import.dart';
import '../core/settings.dart';
import '../data/characters.dart';
import '../data/chat_store.dart';
import '../data/models.dart';
import '../ext/skill_pack.dart';
import '../ext/theme_pack.dart';
import '../llm/key_detect.dart';
import '../llm/key_profiles.dart';
import '../llm/providers_table.dart';
import '../kernel/memory_api.dart';
import '../kernel/builtin/common.dart';
import '../kernel/kernel.dart';
import '../memory/v3/consolidate.dart';
import '../plugins/host.dart';
import '../plugins/manifest.dart';
import '../plugins/store.dart';
import 'action_changes.dart';
import 'action_context.dart';
import 'action_settings.dart';

typedef ActionBuilder = FutureOr<List<ActionChange>> Function(AgentContext context, String op, Json json);

class AgentAction {
  const AgentAction(this.fence, this.op, this.label, this.apply);

  final String fence, op, label;
  final ActionBuilder apply;

  String describe(Json json) {
    final manifest = json['manifest'];
    final name = json['kb'] ??
        json['newName'] ??
        json['name'] ??
        json['title'] ??
        (manifest is Map ? manifest['name'] ?? manifest['id'] : null) ??
        json['id'];
    if (fence == 'memory' && op == 'add') {
      return switch (json['scope']) {
        'me' => '已存进关于我',
        'global' => '已存进全局记忆',
        'character' => '已记进角色记忆',
        _ => label,
      };
    }
    return name is String && name.trim().isNotEmpty ? '$label「$name」' : label;
  }

  Future<void> undo(ActionChanges changes, ActionChange snapshot) => changes.write(snapshot, snapshot.before);

  bool get destructive => const {'delete', 'uninstall', 'forget', 'remove', 'remove_entry'}.contains(op);
}

final agentActions = <(String, String), AgentAction>{
  for (final (fence, handler, operations) in <(String, ActionBuilder, Map<String, String>)>[
    ('memory', _memory, {'add': '已存进记忆', 'edit': '已更新记忆', 'remove': '已删除记忆'}),
    (
      'kb',
      _knowledge,
      {
        'save': '已存进知识库',
        'load': '已调取知识库',
        'unload': '已卸下知识库',
        'follow': '已开启持续更新',
        'unfollow': '已停止持续更新',
        'rename': '已重命名知识库',
        'delete': '已删除知识库',
        'remove_entry': '已删除知识库条目',
      },
    ),
    (
      'skill',
      _skill,
      {
        'create': '已导入技能',
        'update': '已更新技能',
        'enable': '已启用技能',
        'disable': '已停用技能',
        'set_global': '已更新全局技能',
        'delete': '已删除技能',
      },
    ),
    (
      'plugin',
      _plugin,
      {
        'create': '已导入插件',
        'install': '已安装插件',
        'update': '已更新插件',
        'enable': '已启用插件',
        'disable': '已停用插件',
        'delete': '已删除插件',
        'uninstall': '已卸载插件',
      },
    ),
    ('character', _character, {'create': '已创建角色', 'update': '已更新角色', 'delete': '已删除角色', 'forget': '已清除角色过往'}),
    ('persona', _persona, {'create': '已创建人设', 'update': '已更新人设', 'use': '已切换人设'}),
    ('settings', _settings, {'set': '已更新设置'}),
    ('theme', _theme, {'create': '已创建并启用配色', 'use': '已切换配色'}),
    ('chat', _chat, {'rename': '已重命名对话', 'new': '已新建对话', 'set_model': '已切换对话模型'}),
    ('key', _key, {'add': '已添加钥匙配置', 'use': '已切换钥匙配置'}),
  ])
    for (final entry in operations.entries) (fence, entry.key): AgentAction(fence, entry.key, entry.value, handler),
};

class AgentContext {
  AgentContext(this.ref, this.chat, this.reply) : changes = ActionChanges(ref);

  final Ref ref;
  final Chat chat;
  final Msg reply;
  final ActionChanges changes;

  ActionChange field(String field, Object? value, {Chat? target}) =>
      changes.change('chatField', '${(target ?? chat).id}/$field', value);
}

String normalizeKbName(String name) => name.replaceAll(RegExp(r'[《》〈〉\s\u3000]'), '').toLowerCase();

String _text(Json json, String key) {
  final value = json[key];
  if (value is String && value.trim().isNotEmpty) return value.trim();
  throw FormatException('缺少「$key」');
}

T _find<T>(Iterable<T> items, String query, String Function(T) name, {String Function(T)? id}) {
  final key = normalizeKbName(query);
  final exact = items.where((item) => id?.call(item) == query || normalizeKbName(name(item)) == key).firstOrNull;
  if (exact != null) return exact;
  final partial = items.where((item) {
    final candidate = normalizeKbName(name(item));
    return candidate.isNotEmpty && key.isNotEmpty && (candidate.contains(key) || key.contains(candidate));
  }).toList()..sort((a, b) => normalizeKbName(name(b)).length.compareTo(normalizeKbName(name(a)).length));
  if (partial.isNotEmpty) return partial.first;
  final names = items.map(name).take(20).join('、');
  throw FormatException('找不到「$query」。可选：${names.isEmpty ? '暂无' : names}');
}

List<String> _editMemory(List<String> before, String op, Json json) {
  final after = [...before];
  if (op == 'add') {
    final raw = json['items'] ?? [json['text']];
    if (raw is! List || raw.isEmpty || raw.length > 20 || raw.any((item) => item is! String || item.trim().isEmpty)) {
      throw const FormatException('请提供 1 至 20 条记忆');
    }
    for (final value in raw.cast<String>()) {
      final text = value.trim();
      if (!after.contains(text)) after.add(text);
    }
  } else {
    final target = _find(after, _text(json, 'target'), (item) => item);
    final index = after.indexOf(target);
    if (op == 'remove') {
      after.removeAt(index);
    } else {
      final next = _text(json, 'text');
      if (next != target && after.contains(next)) throw const FormatException('这条记忆已经存在');
      after[index] = next;
    }
  }
  return after;
}

Future<List<ActionChange>> _memory(AgentContext c, String op, Json j) async {
  var requested = _text(j, 'scope');
  if (c.chat.mode == 'rp' && (requested == 'me' || requested == 'global')) {
    requested = c.chat.characterId == null ? 'chat' : 'character';
    j['scope'] = requested;
    j.remove('name');
  }
  final store = c.changes.memory;
  if (requested == 'me') {
    final profile = await store.profile(MemScope.user);
    final lines = profile == null || profile.text.isEmpty ? <String>[] : profile.text.split('\n');
    final text = _editMemory(lines, op, j).join('\n');
    if (text.isNotEmpty && !validMemoryText(text)) throw const FormatException('这条有隐私信息，先不记');
    return [c.changes.memoryChange([ProfileOp(scope: MemScope.user, text: text, basedOnVersion: profile?.version ?? 0)])];
  }
  final scope = switch (requested) {
    'chat' => MemScope.chat(c.chat.id),
    'global' => MemScope.user,
    'character' => MemScope.character(_memoryCharacter(c, j)),
    _ => throw const FormatException('记忆范围可选：chat、global、character、me'),
  };
  final cards = await store.records(scopes: {scope});
  if (op == 'remove') {
    final target = _find(cards, _text(j, 'target'), (r) => r.text, id: (r) => r.id);
    return [c.changes.memoryChange([ArchiveOp(target: target.id)])];
  }
  final sources = [MemSource(chatId: c.chat.id, msgIds: [c.reply.id])];
  if (op == 'edit') {
    final target = _find(cards, _text(j, 'target'), (r) => r.text, id: (r) => r.id);
    final next = _text(j, 'text');
    if (!validMemoryText(next)) throw const FormatException('这条有隐私信息，先不记');
    return [c.changes.memoryChange([UpdateOp(target: target.id, text: next, sources: sources)])];
  }
  final existing = cards.map((r) => r.text).toList();
  final additions = _editMemory(existing, op, j).skip(existing.length).toList();
  if (additions.any((text) => !validMemoryText(text))) throw const FormatException('这条有隐私信息，先不记');
  return [c.changes.memoryChange([
    for (final text in additions) AddOp(scope: scope, kind: MemKind.fact, text: text, sources: sources),
  ])];
}

String _memoryCharacter(AgentContext c, Json j) {
  final character = j['name'] == null ? c.changes.book.char(c.chat.characterId) :
      _find(c.ref.read(bookProvider).characters, _text(j, 'name'), (ch) => ch.name, id: (ch) => ch.id);
  if (character == null || (c.chat.mode == 'rp' && character.id != c.chat.characterId)) {
    throw const FormatException('请选择当前角色');
  }
  return character.id;
}

Future<List<ActionChange>> _knowledge(AgentContext c, String op, Json j) async {
  final store = c.changes.memory;
  final bases = await store.libraries();
  final attached = await memoryChatLibraries(c.ref.read(kernelProvider), c.chat.id);
  final name = j['kb'];
  if (op == 'save') {
    if (c.chat.mode == 'rp') throw const FormatException('演故事里的内容留在故事里');
    final title = _text(j, 'kb');
    final entries = j['entries'];
    if (entries is! List || entries.isEmpty) throw const FormatException('没有完整的知识库条目');
    final existing = bases.where((b) => normalizeKbName(b.name) == normalizeKbName(title)).firstOrNull;
    final base = existing ?? Library(id: newId(), name: title, createdAt: DateTime.now());
    final scope = MemScope.library(base.id);
    final cards = {for (final card in await store.records(scopes: {scope})) card.title: card};
    final drafts = <String, String>{};
    for (final entry in entries) {
      if (entry is! Map<String, dynamic>) throw const FormatException('没有完整的知识库条目');
      final title = _text(entry, 'title');
      final content = _text(entry, 'content');
      if (!validMemoryText(title) || !validMemoryText(content)) throw const FormatException('这条有隐私信息，先不记');
      drafts[title] = content;
    }
    final sources = [MemSource(chatId: c.chat.id, msgIds: [c.reply.id])];
    return [c.changes.memoryChange([
      for (final entry in drafts.entries)
        if (cards[entry.key] case final MemoryRecord old)
          UpdateOp(target: old.id, text: entry.value, sources: sources)
        else AddOp(scope: scope, kind: MemKind.setting, title: entry.key, text: entry.value, sources: sources),
    ], library: existing == null ? base : null)];
  }
  final base = name is String && name.trim().isNotEmpty ? _find(bases, name, (b) => b.name, id: (b) => b.id) :
    op == 'load' ? bases.lastOrNull : attached.length == 1 ? bases.where((b) => b.id == attached.single).firstOrNull : null;
  if (base == null) throw FormatException('请选择知识库：${bases.map((b) => b.name).join('、')}');
  j['kb'] = base.name;
  switch (op) {
    case 'rename':
      final name = _text(j, 'newName');
      if (bases.any((b) => b.id != base.id && normalizeKbName(b.name) == normalizeKbName(name))) {
        throw const FormatException('已有同名知识库');
      }
      return [c.changes.memoryChange([], library: Library(id: base.id, name: name, createdAt: base.createdAt,
        characterIds: base.characterIds, isDefault: base.isDefault))];
    case 'remove_entry':
      final cards = await store.records(scopes: {MemScope.library(base.id)});
      final card = _find(cards, _text(j, 'entry'), (r) => r.title ?? '', id: (r) => r.id);
      return [c.changes.memoryChange([ArchiveOp(target: card.id)])];
    case 'delete':
      return [c.changes.memoryChange([], archiveLibraryId: base.id)];
    case 'follow' || 'load':
      return [c.changes.memoryChange([], chatId: c.chat.id, libraryIds: {...attached, base.id}.toList())];
    case 'unload' || 'unfollow':
      return [c.changes.memoryChange([], chatId: c.chat.id, libraryIds: attached.where((id) => id != base.id).toList())];
    default:
      throw const FormatException('知识库操作无效');
  }
}

List<ActionChange> _skill(AgentContext c, String op, Json j) => _pack(c, op, j, plugin: false);

List<ActionChange> _plugin(AgentContext c, String op, Json j) {
  if (_isRuntimePluginCard(c, op, j)) return _runtimePlugin(c, op, j);
  return _pack(c, op, j, plugin: true);
}

bool _isRuntimePluginCard(AgentContext c, String op, Json j) {
  if (op == 'install' || op == 'uninstall') return true;
  if (j['manifest'] is Map ||
      j['main'] is String ||
      j['mainJs'] is String ||
      j['code'] is String ||
      j['files'] is Map ||
      j['api'] is int) {
    return true;
  }
  final query = j['id'] ?? j['name'];
  if (query is String && query.trim().isNotEmpty) {
    try {
      final installed = c.ref.read(pluginHostProvider).plugins.values;
      final q = query.trim();
      final key = normalizeKbName(q);
      return installed.any((p) => p.id == q || normalizeKbName(p.manifest.name) == key);
    } catch (_) {
      return false;
    }
  }
  return false;
}

List<ActionChange> _runtimePlugin(AgentContext c, String op, Json j) {
  final Map<String, InstalledPlugin> installedMap;
  try {
    installedMap = c.ref.read(pluginHostProvider).plugins;
  } catch (_) {
    throw const FormatException('插件宿主暂不可用');
  }

  InstalledPlugin? findInstalled() {
    final rawId = j['id'] ?? (j['manifest'] is Map ? (j['manifest'] as Map)['id'] : null);
    if (rawId is String && rawId.trim().isNotEmpty && installedMap.containsKey(rawId.trim())) {
      return installedMap[rawId.trim()];
    }
    final query = rawId ?? j['name'] ?? (j['manifest'] is Map ? (j['manifest'] as Map)['name'] : null);
    if (query is! String || query.trim().isEmpty) return null;
    if (installedMap.isEmpty) return null;
    try {
      return _find<InstalledPlugin>(installedMap.values, query.trim(), (p) => p.manifest.name, id: (p) => p.id);
    } on FormatException {
      return null;
    }
  }

  if (op == 'delete' || op == 'uninstall') {
    final target = findInstalled();
    if (target == null) throw FormatException('找不到插件「${j['id'] ?? j['name'] ?? ''}」');
    return [c.changes.change('runtimePlugin', target.id, null)];
  }

  if (op == 'enable' || op == 'disable') {
    final target = findInstalled();
    if (target == null) throw FormatException('找不到插件「${j['id'] ?? j['name'] ?? ''}」');
    final before = c.changes.read('runtimePlugin', target.id);
    if (before is! Map<String, dynamic>) throw const FormatException('无法读取插件信息');
    return [c.changes.change('runtimePlugin', target.id, {...before, 'enabled': op == 'enable'})];
  }

  final existing = op == 'update' ? findInstalled() : null;
  if (op == 'update' && existing == null && j['manifest'] is! Map) {
    throw FormatException('找不到要更新的插件「${j['id'] ?? j['name'] ?? ''}」');
  }

  final manifestMap = <String, dynamic>{
    if (existing != null) ...existing.manifest.raw,
    if (j['manifest'] is Map) ...Map<String, dynamic>.from(j['manifest'] as Map),
  };
  for (final field in const ['api', 'id', 'name', 'version', 'author', 'description', 'permissions', 'settings']) {
    if (j.containsKey(field) && !manifestMap.containsKey(field)) {
      manifestMap[field] = j[field];
    }
  }
  manifestMap.putIfAbsent('api', () => 2);
  final mainCode = switch (j['main'] ?? j['mainJs'] ?? j['code']) {
    final String s when s.trim().isNotEmpty => s,
    _ => null,
  };
  if (mainCode != null && (manifestMap['main'] is! String || (manifestMap['main'] as String).trim().isEmpty)) {
    manifestMap['main'] = 'main.js';
  }
  if (manifestMap['id'] is! String || (manifestMap['id'] as String).trim().isEmpty) {
    manifestMap['id'] = existing?.id ?? 'ai-${newId().toLowerCase()}';
  }
  final manifest = PluginManifest.parse(manifestMap);

  final files = <String, String>{};
  if (existing != null) {
    final snap = c.changes.read('runtimePlugin', existing.id);
    if (snap is Map && snap['files'] is Map) {
      for (final entry in (snap['files'] as Map).entries) {
        if (entry.key is String && entry.value is String) {
          files[entry.key as String] = entry.value as String;
        }
      }
    }
  }

  files['plugin.json'] = base64Encode(utf8.encode(jsonEncode(manifestMap)));
  if (mainCode != null) {
    final mainPath = manifest.main ?? 'main.js';
    files[mainPath] = base64Encode(utf8.encode(mainCode));
  }

  final rawFiles = j['files'];
  if (rawFiles is Map) {
    for (final entry in rawFiles.entries) {
      final rel = safePath('${entry.key}');
      if (rel == null) throw FormatException('插件文件路径不合法：${entry.key}');
      files[rel] = _encodePluginFileValue(entry.value);
    }
  }

  if (manifest.main != null && !files.containsKey(manifest.main)) {
    throw FormatException('插件包缺少入口文件 ${manifest.main}');
  }

  // 重要权限（联网、花额度、替你发消息、改记忆/角色/知识库）不替用户做主：只保留用户以前同意过的。
  final before = c.changes.read('runtimePlugin', manifest.id);
  final agreed = before is Map && before['granted'] is List ? (before['granted'] as List).cast<String>() : const <String>[];
  return [
    c.changes.change('runtimePlugin', manifest.id, {
      'id': manifest.id,
      'enabled': true,
      'granted': [
        for (final p in manifest.permissions)
          if (!isSensitivePermission(p) || agreed.contains(p)) p,
      ],
      'files': files,
    }),
  ];
}

String _encodePluginFileValue(Object? value) {
  if (value is Map) {
    if (value['base64'] is String) {
      // 校验 base64 合法性
      base64Decode(value['base64'] as String);
      return value['base64'] as String;
    }
    if (value['text'] is String) {
      return base64Encode(utf8.encode(value['text'] as String));
    }
    throw const FormatException('插件文件内容须为文本或 base64');
  }
  if (value is! String) throw const FormatException('插件文件内容须为文本或 base64');
  if (value.startsWith('data:')) {
    final marker = value.indexOf(';base64,');
    if (marker > 0) {
      final b64 = value.substring(marker + 8).trim();
      base64Decode(b64);
      return b64;
    }
  }
  if (value.startsWith('base64:')) {
    final b64 = value.substring(7).trim();
    base64Decode(b64);
    return b64;
  }
  return base64Encode(utf8.encode(value));
}

List<ActionChange> _pack(AgentContext c, String op, Json j, {required bool plugin}) {
  final name = _text(j, 'name');
  final packs = c.ref.read(skillsProvider).values.where((p) => plugin ? p.isPlugin : p.isSkill);
  final previous = op == 'create' ? null : _find(packs, name, (p) => p.name, id: (p) => p.id);
  final id = previous?.id ?? 'agent_${newId()}';
  if (op == 'delete') return [c.changes.change('pack', id, null)];
  final data = <String, dynamic>{...?previous?.toJson(), 'name': previous?.name ?? name};
  if (op == 'create' || op == 'update') {
    for (final field in ['description', 'author', 'greeting', 'prompt', 'actions']) {
      if (j.containsKey(field)) data[field] = j[field];
    }
    if (j.containsKey('newName')) data['name'] = _text(j, 'newName');
    final raw = data['actions'];
    if (raw != null &&
        (raw is! List ||
            raw.any((a) => a is! Map || a['prompt'] is! String || (a['prompt'] as String).trim().isEmpty))) {
      throw const FormatException('每条插件指令都需要完整的说明');
    }
    if (data.containsKey('prompt') && data['prompt'] is! String) throw const FormatException('技能说明须为文字');
  } else if (op == 'set_global') {
    final global = j['global'];
    if (global is! bool) throw const FormatException('全局技能可选：开、关');
    data['global'] = global;
  } else {
    data['enabled'] = op == 'enable';
  }
  final pack = SkillPack.fromJson(data, id: id);
  if (plugin ? !pack.isPlugin : !pack.isSkill) throw FormatException(plugin ? '缺少插件指令' : '缺少技能说明');
  return [c.changes.change('pack', id, pack.toJson())];
}

Future<List<ActionChange>> _character(AgentContext c, String op, Json j) async {
  final chars = c.ref.read(bookProvider).characters;
  final name = _text(j, 'name');
  if (op == 'create') {
    final character = characterFromCardJson({...j, 'name': name});
    return [c.changes.change('character', character.id, character.toJson())];
  }
  final char = _find(chars, name, (ch) => ch.name, id: (ch) => ch.id);
  if (op == 'update') {
    final fields = {
      'description': 'description',
      'personality': 'personality',
      'scenario': 'scenario',
      'first_mes': 'firstMes',
      'alternate_greetings': 'altGreetings',
      'mes_example': 'mesExample',
      'system_prompt': 'systemPrompt',
      'post_history_instructions': 'postHistory',
      'creator_notes': 'creatorNotes',
      'creator': 'creator',
      'tags': 'tags',
    };
    final next = Character.fromJson({
      ...char.toJson(),
      for (final field in fields.entries)
        if (j.containsKey(field.key)) field.value: j[field.key],
      if (j.containsKey('newName')) 'name': _text(j, 'newName'),
    });
    return [c.changes.change('character', char.id, next.toJson())];
  }
  if (op == 'delete' && char.builtin) throw const FormatException('内置角色可以编辑');
  final scope = MemScope.character(char.id);
  final store = c.changes.memory;
  final records = await store.records(scopes: {scope});
  final profile = await store.profile(scope);
  return [
    if (op == 'delete') c.changes.change('character', char.id, null),
    c.changes.memoryChange([
      for (final record in records) ArchiveOp(target: record.id),
      if (profile != null) ProfileOp(scope: scope, text: '', basedOnVersion: profile.version),
    ]),
    for (final chat in c.ref.read(chatsProvider))
      if (chat.characterId == char.id) c.changes.change('chat', chat.id, null),
  ];
}

List<ActionChange> _persona(AgentContext c, String op, Json j) {
  final name = _text(j, 'name');
  final people = c.ref.read(bookProvider).personas;
  final old = op == 'create' ? null : _find(people, name, (p) => p.name, id: (p) => p.id);
  if (op == 'use') {
    final id = old!.id;
    return [c.changes.change('defaultPersona', '', id), if (c.chat.mode == 'rp') c.field('personaId', id)];
  }
  final persona = Persona(
    id: old?.id ?? newId(),
    name: j['newName'] == null ? old?.name ?? name : _text(j, 'newName'),
    description: j.containsKey('description') ? j['description'] as String : old?.description ?? '',
  );
  return [c.changes.change('persona', persona.id, persona.toJson())];
}

List<ActionChange> _settings(AgentContext c, String op, Json j) {
  final field = _text(j, 'field');
  final value = j['value'];
  final error = validateActionSetting(field, value);
  if (error != null) throw FormatException(error);
  if (field == 'themeId' && value != '' && !c.ref.read(themesProvider).containsKey(value)) {
    throw FormatException('请选择配色：${c.ref.read(themesProvider).values.map((p) => p.name).join('、')}');
  }
  return [c.changes.change('settings', field, field == 'fontSize' ? (value as num).toDouble() : value)];
}

List<ActionChange> _theme(AgentContext c, String op, Json j) {
  if (op == 'use') {
    final options = actionThemeOptions(c.ref.read(themesProvider).values);
    final theme = _find(options, _text(j, 'name'), (p) => p.name, id: (p) => p.id);
    final palette = theme.palette;
    return [
      if (palette != null) c.changes.change('palette', '', palette.name),
      c.changes.change('settings', 'themeId', palette == null ? theme.id : ''),
    ];
  }
  final id = 'agent_${newId()}';
  final raw = j['theme'] ?? j;
  if (raw is! Json) throw const FormatException('缺少配色内容');
  final manifest = <String, dynamic>{
    for (final field in ['name', 'author', 'light', 'dark', 'finish', 'wash'])
      if (raw.containsKey(field)) field: raw[field],
    'id': id,
    'version': 2,
  };
  _text(manifest, 'name');
  // 背景图：light / dark 里的 background 写「可用图片」的名字（@图1、@画图1…），这里换成包内文件名；
  // 原图按指纹存一份到 themeImageStage，改动里只记指纹（themeFilesKey），由写主题那一步打进主题包。
  final images = actionImages(c.ref, c.chat);
  final files = <String, String>{};
  for (final mode in ['light', 'dark']) {
    final scheme = manifest[mode];
    if (scheme is! Json || scheme['background'] is! String) continue;
    final name = (scheme['background'] as String).trim();
    final image = images[name];
    if (image == null) {
      throw FormatException(images.isEmpty
          ? '背景图「$name」找不到：这条消息没有图片，最近也没有站内画图'
          : '背景图「$name」找不到，可用的是：${images.keys.join('、')}');
    }
    final ext = image.path.split('.').last.toLowerCase();
    if (!RegExp(r'^(png|webp|jpe?g)$').hasMatch(ext)) throw FormatException('背景图只支持 png / jpg / webp：$name 是 .$ext');
    final file = 'background_$mode.$ext';
    final bytes = File(image.path).readAsBytesSync();
    final key = themeImageKey(bytes);
    final staged = File('${themeImageStage(c.ref).path}/$key.$ext');
    if (!staged.existsSync()) {
      staged.parent.createSync(recursive: true);
      staged.writeAsBytesSync(bytes);
    }
    manifest[mode] = {...scheme, 'background': file};
    files[file] = key;
  }
  parseTheme(manifest, id: 'theme_$id', dir: '');
  return [
    c.changes.change('theme', 'theme_$id', {...manifest, if (files.isNotEmpty) themeFilesKey: files}),
    c.changes.change('settings', 'themeId', 'theme_$id'),
  ];
}

List<ActionChange> _chat(AgentContext c, String op, Json j) {
  if (op == 'rename') return [c.field('alias', _text(j, 'title'))];
  if (op == 'set_model') return [c.field('model', _text(j, 'model'))];
  final mode = _text(j, 'mode');
  final text = _text(j, 'firstMessage');
  final s = c.ref.read(settingsProvider);
  final book = c.ref.read(bookProvider.notifier);
  final character = switch (mode) {
    'ask' => null,
    'companion' => book.companion,
    'rp' => _find(
      c.ref.read(bookProvider).characters.where((ch) => ch.kind == 'rp'),
      _text(j, 'character'),
      (ch) => ch.name,
      id: (ch) => ch.id,
    ),
    _ => throw const FormatException('模式可选：ask、companion、rp'),
  };
  final chat = Chat(
    id: newId(),
    mode: mode,
    title: j['title'] is String ? _text(j, 'title') : character?.name ?? '新对话',
    model: s.model,
    think: mode == 'ask' ? s.think : ThinkLevel.off,
    characterId: character?.id,
    personaId: mode == 'rp' ? c.ref.read(bookProvider).defaultPersona : null,
    useGlobalMemory: mode == 'rp' ? false : null,
    messages: [Msg(id: newId(), role: 'user', content: text)],
  );
  return [c.changes.change('chat', chat.id, chat.toJson())];
}

List<ActionChange> _key(AgentContext c, String op, Json j) {
  final profiles = c.ref.read(keyProfilesProvider).profiles;
  final name = _text(j, 'name');
  if (op == 'use') {
    final profile = _find(
      profiles.where((p) => p.activeKey != null && p.baseUrl.isNotEmpty),
      name,
      (p) => p.name,
      id: (p) => p.id,
    );
    return [c.changes.change('activeKey', '', profile.id), c.changes.change('modelSource', '', 'official')];
  }
  const fields = {'name', 'op', 'provider', 'baseUrl', 'siteUrl'};
  if (j.keys.any((field) => !fields.contains(field))) throw const FormatException('钥匙请在输入框粘贴，或到设置里添加');
  final platform = j['provider'] is String ? j['provider'] as String : 'compatible';
  final url = j['baseUrl'];
  final base = url is String ? normalizeKeyBase(url) : keyPlatforms[platform]?.baseUrl;
  final site = j['siteUrl'];
  if (base == null || site != null && (site is! String || keyEndpoint(site) == null)) {
    throw const FormatException('请填写有效的 HTTPS 地址');
  }
  final profile = KeyProfile(
    id: newId(),
    name: name,
    baseUrl: base,
    siteUrl: site as String? ?? defaultKeySite(platform, base),
    provider: keyPlatforms[platform]?.baseUrl == base ? platform : 'compatible',
    createdAt: DateTime.now(),
  );
  return [
    c.changes.change(
      'keyProfile',
      profile.id,
      profile.toJson()
        ..remove('keys')
        ..remove('keyIds')
        ..remove('models')
        ..remove('activeKeyIndex'),
    ),
  ];
}
