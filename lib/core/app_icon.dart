import 'package:flutter/services.dart';

/// 桌面图标的 7 个版本。颜色和 规划/工具/make_app_icons.py 的 VERSIONS 一一对应；
/// 加一个版本：脚本加一行、AndroidManifest 加一个 activity-alias、这里加一项。
class AppIconStyle {
  const AppIconStyle(
    this.id,
    this.name,
    this.bg,
    this.whale,
    this.star,
    this.line, {
    required this.light,
    required this.dark,
  });
  final String id, name;
  final List<Color> bg; // 一个色是纯色，两个色是斜向渐变
  final Color whale, star;
  final double line; // 鲸背细线透明度
  /// 没有底板时（首页、侧边栏）在浅色 / 深色背景上用的 (鲸, 星)：
  /// 白鲸、墨鲸这类版本直接放在同色背景上会看不见，所以单独配一套。
  final (Color, Color) light, dark;
}

const _ds = Color(0xFF4D6BFE);
const _dsDark = Color(0xFF6F88FF);
const _starL = Color(0xFF96AAFF);
const _starD = Color(0xFFB4C2FF);

const appIcons = <AppIconStyle>[
  AppIconStyle('a', '白底蓝鲸', [Color(0xFFFFFFFF)], _ds, _starL, .85, light: (_ds, _starL), dark: (_dsDark, _starD)),
  AppIconStyle(
    'b',
    '蓝底白鲸',
    [_ds],
    Color(0xFFFFFFFF),
    Color(0xFFC8D4FF),
    .85,
    light: (_ds, _starL),
    dark: (_dsDark, _starD),
  ),
  AppIconStyle(
    'c',
    '浅蓝',
    [Color(0xFFE2E8FF)],
    _ds,
    Color(0xFF344EDE),
    .85,
    light: (_ds, Color(0xFF344EDE)),
    dark: (_dsDark, _starL),
  ),
  AppIconStyle(
    'd',
    '蓝渐变',
    [Color(0xFF6884FF), Color(0xFF344EDE)],
    Color(0xFFFFFFFF),
    Color(0xFFC8D4FF),
    .85,
    light: (Color(0xFF5570FF), _starL),
    dark: (_dsDark, _starD),
  ),
  AppIconStyle(
    'e',
    '墨鲸朱星',
    [Color(0xFFF7F3EC)],
    Color(0xFF1D1C1F),
    Color(0xFFC8463D),
    .85,
    light: (Color(0xFF1D1C1F), Color(0xFFC8463D)),
    dark: (Color(0xFFF3EFE6), Color(0xFFE0675D)),
  ),
  AppIconStyle(
    'f',
    '夜色',
    [Color(0xFF17161A)],
    Color(0xFFF3EFE6),
    Color(0xFFF0C36A),
    .8,
    light: (Color(0xFF17161A), Color(0xFFD9A53F)),
    dark: (Color(0xFFF3EFE6), Color(0xFFF0C36A)),
  ),
  AppIconStyle(
    'g',
    '晨雾',
    [Color(0xFFF7E4DC), Color(0xFFE7E0F3)],
    Color(0xFFFFFFFF),
    Color(0xFF1D1C1F),
    1,
    light: (Color(0xFFA996C8), Color(0xFF1D1C1F)),
    dark: (Color(0xFFE7E0F3), Color(0xFFF2C9BA)),
  ),
];

AppIconStyle appIconOf(String id) => appIcons.firstWhere((s) => s.id == id, orElse: () => appIcons.first);

const _ch = MethodChannel('deeply/incoming');

/// 系统里现在启用的是哪个（换过图标、或从备份恢复后，以系统为准）。
Future<String?> currentAppIcon() async {
  try {
    return await _ch.invokeMethod<String>('getAppIcon');
  } catch (_) {
    return null;
  }
}

/// 换桌面图标，返回换完后系统里的版本；失败返回 null。
Future<String?> setAppIcon(String id) async {
  try {
    return await _ch.invokeMethod<String>('setAppIcon', {'id': id});
  } catch (_) {
    return null;
  }
}
