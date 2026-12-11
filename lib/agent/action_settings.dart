import 'package:material_ui/material_ui.dart';

import '../core/settings.dart';
import '../ext/theme_pack.dart';

typedef ActionTheme = ({String name, String id, Palette? palette});

List<ActionTheme> actionThemeOptions(Iterable<ThemePack> packs) => [
  for (final palette in Palette.values) (name: palette.title, id: palette.name, palette: palette),
  for (final pack in packs) (name: pack.name, id: pack.id, palette: null),
];

Map<String, Object?> actionSettings(AppSettings s) => {
  'compressAt': s.compressAt,
  'globalMemory': s.globalMemory,
  'webSearch': s.webSearch,
  'think': s.think.name,
  'model': s.model,
  'themeMode': s.themeMode.name,
  'fontSize': s.fontSize,
  'motion': s.motion,
  'petOn': s.petOn,
  'themeId': s.themeId,
  'defaultChatId': s.defaultChatId,
};

String? validateActionSetting(String field, Object? value) {
  if (!actionSettings(const AppSettings()).containsKey(field)) return '这个我改不了，在设置里改';
  if (field == 'defaultChatId') {
    if (value == null) return null;
    if (value is String && value.trim().isNotEmpty) return null;
    return '需要填写对话 id 或 null';
  }
  final Iterable<Object>? allowed = switch (field) {
    'compressAt' => const [0, 40000, 60000, 100000],
    'think' => ThinkLevel.values.map((value) => value.name),
    'themeMode' => ThemeMode.values.map((value) => value.name),
    'fontSize' => const [15, 16, 18, 20],
    'model' || 'themeId' => null,
    _ => const [true, false],
  };
  if (field == 'compressAt' && value is! int) return '可以选：0、40000、60000、100000';
  if (allowed != null) return allowed.contains(value) ? null : '可以选：${allowed.join('、')}';
  if (value is! String || field == 'model' && value.trim().isEmpty) return '需要填写$field';
  return null;
}

AppSettings setActionSetting(AppSettings s, String field, Object? value) => switch (field) {
  'compressAt' => s.copyWith(compressAt: value as int),
  'globalMemory' => s.copyWith(globalMemory: value as bool),
  'webSearch' => s.copyWith(webSearch: value as bool),
  'think' => s.copyWith(think: ThinkLevel.values.byName(value as String)),
  'model' => s.copyWith(model: value as String),
  'themeMode' => s.copyWith(themeMode: ThemeMode.values.byName(value as String)),
  'fontSize' => s.copyWith(fontSize: (value as num).toDouble()),
  'motion' => s.copyWith(motion: value as bool),
  'petOn' => s.copyWith(petOn: value as bool),
  'themeId' => s.copyWith(themeId: value as String),
  'defaultChatId' => s.copyWith(defaultChatId: value as String?),
  _ => throw const FormatException('这个我改不了，在设置里改'),
};
