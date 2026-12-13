import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/settings.dart';
import '../core/shield_vault.dart';
import '../data/characters.dart';
import '../data/models.dart';
import '../ext/skill_pack.dart';
import '../ext/theme_pack.dart';
import '../image/image_store.dart';
import '../llm/key_profiles.dart';
import '../kernel/memory_api.dart';
import '../plugins/host.dart';
import '../plugins/manifest.dart';
import 'action_settings.dart';

String actionState(Ref ref, Chat chat, {List<({Library library, int count})> libraries = const [], List<String> attached = const []}) {
  final packs = ref.read(skillsProvider).values;
  final book = ref.read(bookProvider);
  return ShieldVault.text('action_state').replaceAll(
    '{state}',
    jsonEncode({
      '配色': [
        for (final theme in actionThemeOptions(ref.read(themesProvider).values)) theme.name,
      ],
      '当前配色': _currentTheme(ref),
      '技能': [
        for (final pack in packs)
          if (pack.isSkill) pack.name,
      ],
      '插件': [
        for (final pack in packs)
          if (pack.isPlugin) pack.name,
      ],
      '运行插件': _runtimePlugins(ref),
      '知识库': [for (final item in libraries) {'名称': item.library.name, '条数': item.count}],
      '当前知识库': [for (final item in libraries) if (attached.contains(item.library.id)) item.library.name],
      '角色': [for (final character in book.characters) character.name],
      '人设': [for (final persona in book.personas) persona.name],
      '钥匙配置': [for (final profile in ref.read(keyProfilesProvider).profiles) profile.name],
      '设置': actionSettings(ref.read(settingsProvider)),
      if (actionImages(ref, chat) case final images when images.isNotEmpty)
        '可用图片': [for (final e in images.entries) {'名称': e.key, '说明': e.value.note}],
    }),
  );
}

/// AI 能引用的图片（目前给主题背景用）：用户最新一条消息里发的图叫「@图1」「@图2」…，
/// 最近 3 张站内画图叫「@画图1」…（最新的是 1）。状态里列名字给模型看，出卡时按同一张表换成本机文件。
/// 只收本机还在的文件；网络地址、已删掉的图不列。
Map<String, ({String path, String note})> actionImages(Ref ref, Chat chat) {
  final out = <String, ({String path, String note})>{};
  final user = chat.messages.lastWhere((m) => m.role == 'user', orElse: () => Msg(id: '', role: 'user'));
  var n = 0;
  for (final path in user.images) {
    if (path.startsWith('http') || !File(path).existsSync()) continue;
    n++;
    out['@图$n'] = (path: path, note: '用户这条消息发的第 $n 张图');
  }
  var g = 0;
  for (final item in ref.read(imageStudioProvider).history) {
    if (g >= 3) break;
    if (item.path.startsWith('http') || !File(item.path).existsSync()) continue;
    g++;
    final prompt = item.prompt.length > 30 ? '${item.prompt.substring(0, 30)}…' : item.prompt;
    out['@画图$g'] = (path: item.path, note: '站内画图：$prompt');
  }
  return out;
}

List<String> actionFailures(Iterable<Map<String, dynamic>> actions) => [
  for (final item in actions)
    if (item['status'] == 'failed' && item['error'] is String)
      '${item['fence']} / ${item['op'] ?? '未知'}：${item['error']}',
];

String _currentTheme(Ref ref) {
  final s = ref.read(settingsProvider);
  final options = actionThemeOptions(ref.read(themesProvider).values);
  if (s.themeId.isNotEmpty) {
    for (final o in options) {
      if (o.id == s.themeId) return o.name;
    }
  }
  return s.palette.title;
}

List<Map<String, Object?>> _runtimePlugins(Ref ref) {
  try {
    return [
      for (final p in ref.read(pluginHostProvider).plugins.values)
        {
          'id': p.id, '名称': p.manifest.name, '启用': p.enabled,
          if (p.needsConsent) '等用户同意的权限': permissionLinesOf(p.manifest.permissions.where((x) => !p.granted.contains(x))),
        },
    ];
  } catch (_) {
    return const [];
  }
}
