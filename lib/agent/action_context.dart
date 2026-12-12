import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/settings.dart';
import '../core/shield_vault.dart';
import '../data/characters.dart';
import '../data/models.dart';
import '../ext/skill_pack.dart';
import '../ext/theme_pack.dart';
import '../llm/key_profiles.dart';
import '../kernel/memory_api.dart';
import '../plugins/host.dart';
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
    }),
  );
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
        {'id': p.id, '名称': p.manifest.name, '启用': p.enabled},
    ];
  } catch (_) {
    return const [];
  }
}
