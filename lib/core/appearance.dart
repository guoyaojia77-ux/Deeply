import 'dart:convert';

import 'package:material_ui/material_ui.dart';

enum LightFeel {
  off('关'),
  soft('柔和'),
  bright('明亮');

  const LightFeel(this.title);
  final String title;
}

enum FinishControl {
  header('顶栏按钮'),
  composer('输入栏'),
  drawer('侧边栏'),
  sheet('面板'),
  chip('快捷标签');

  const FinishControl(this.title);
  final String title;
}

/// Opacity, blur, border and shadow use 0–1. Optics use reference lens dp.
/// Null inherits the global setting or selected material's default.
@immutable
class MaterialTuning {
  const MaterialTuning({
    this.opacity, this.blur, this.border, this.shadow,
    this.refraction, this.dispersion, this.bevel,
  });

  static const maxRefraction = 140.0;
  static const maxDispersion = 60.0;
  static const maxBevel = 60.0;

  final double? opacity, blur, border, shadow;
  final double? refraction, dispersion, bevel;

  factory MaterialTuning.fromJson(Object? value) {
    final j = appearanceMap(value);
    return MaterialTuning(
      opacity: appearanceUnit(j['opacity']),
      blur: appearanceUnit(j['blur']),
      border: appearanceUnit(j['border']),
      shadow: appearanceUnit(j['shadow']),
      refraction: _boundedNumber(j['refraction'], maxRefraction),
      dispersion: _boundedNumber(j['dispersion'], maxDispersion),
      bevel: _boundedNumber(j['bevel'], maxBevel),
    );
  }

  MaterialTuning copyWith({
    double? opacity, double? blur, double? border, double? shadow,
    double? refraction, double? dispersion, double? bevel,
  }) => MaterialTuning(
    opacity: opacity ?? this.opacity,
    blur: blur ?? this.blur,
    border: border ?? this.border,
    shadow: shadow ?? this.shadow,
    refraction: refraction ?? this.refraction,
    dispersion: dispersion ?? this.dispersion,
    bevel: bevel ?? this.bevel,
  );

  MaterialTuning over(MaterialTuning base) =>
      base.copyWith(
        opacity: opacity, blur: blur, border: border, shadow: shadow,
        refraction: refraction, dispersion: dispersion, bevel: bevel,
      );

  Map<String, Object?> toJson() => {
    'opacity': ?opacity, 'blur': ?blur, 'border': ?border, 'shadow': ?shadow,
    'refraction': ?refraction, 'dispersion': ?dispersion, 'bevel': ?bevel,
  };
}

Map<String, dynamic> appearanceMap(Object? value) => value is Map<String, dynamic> ? value : const {};

double? appearanceUnit(Object? value) => _boundedNumber(value, 1);
double? _boundedNumber(Object? value, double max) =>
    value is num && value.isFinite ? value.toDouble().clamp(0, max) : null;

int? _rgb(Object? value) => value is int && value >= 0 && value <= 0xffffff ? value : null;

@immutable
class Appearance {
  const Appearance({
    this.wash = .6,
    this.light = LightFeel.soft,
    this.material = const MaterialTuning(),
    this.controls = const {},
    this.wallpaper = '',
    this.wallpaperOn = true,
    this.wallpaperX = .5,
    this.wallpaperY = .5,
    this.wallpaperZoom = 1,
    this.wallpaperBlur = 0,
    this.wallpaperLight = .35,
    this.followWallpaper = false,
    this.accent,
    this.roundness = .5,
    this.icons = 'deeply',
    this.replyStyle = 'clean',
  });

  final double wash, wallpaperX, wallpaperY, wallpaperBlur, wallpaperLight, roundness;
  final LightFeel light;
  static const maxWallpaperZoom = 4.0;
  final double wallpaperZoom;
  final MaterialTuning material;
  final Map<FinishControl, MaterialTuning> controls;
  final String wallpaper;
  final bool wallpaperOn, followWallpaper;
  final int? accent;
  // 预留给后续阶段，二期随主题包存取。
  final String icons;
  final Object replyStyle;

  MaterialTuning tuning(FinishControl control) => controls[control]?.over(material) ?? material;

  Appearance copyWith({
    double? wash,
    LightFeel? light,
    MaterialTuning? material,
    Map<FinishControl, MaterialTuning>? controls,
    String? wallpaper,
    bool? wallpaperOn,
    double? wallpaperX,
    double? wallpaperY,
    double? wallpaperZoom,
    double? wallpaperBlur,
    double? wallpaperLight,
    bool? followWallpaper,
    int? accent,
    bool resetAccent = false,
    double? roundness,
  }) => Appearance(
    wash: wash ?? this.wash,
    light: light ?? this.light,
    material: material ?? this.material,
    controls: controls ?? this.controls,
    wallpaper: wallpaper ?? this.wallpaper,
    wallpaperOn: wallpaperOn ?? this.wallpaperOn,
    wallpaperX: wallpaperX ?? this.wallpaperX,
    wallpaperY: wallpaperY ?? this.wallpaperY,
    wallpaperZoom: wallpaperZoom ?? this.wallpaperZoom,
    wallpaperBlur: wallpaperBlur ?? this.wallpaperBlur,
    wallpaperLight: wallpaperLight ?? this.wallpaperLight,
    followWallpaper: followWallpaper ?? this.followWallpaper,
    accent: resetAccent ? null : accent ?? this.accent,
    roundness: roundness ?? this.roundness,
    icons: icons,
    replyStyle: replyStyle,
  );

  factory Appearance.fromJson(Object? value) {
    final j = appearanceMap(value);
    final controls = appearanceMap(j['controls']);
    final wallpaper = j['wallpaper'];
    final zoom = j['wallpaperZoom'];
    return Appearance(
      wash: appearanceUnit(j['washStrength']) ?? .6,
      light: LightFeel.values.where((level) => level.name == j['light']).firstOrNull ?? LightFeel.soft,
      material: MaterialTuning.fromJson(j['material']),
      controls: {
        for (final control in FinishControl.values)
          if (controls.containsKey(control.name)) control: MaterialTuning.fromJson(controls[control.name]),
      },
      wallpaper: wallpaper is String && RegExp(r'^[a-zA-Z0-9_-]+\.(png|jpg|webp)$').hasMatch(wallpaper)
          ? wallpaper
          : '',
      wallpaperOn: j['wallpaperOn'] != false,
      wallpaperX: appearanceUnit(j['wallpaperX']) ?? .5,
      wallpaperY: appearanceUnit(j['wallpaperY']) ?? .5,
      wallpaperZoom: zoom is num && zoom.isFinite ? zoom.toDouble().clamp(1, maxWallpaperZoom) : 1,
      wallpaperBlur: appearanceUnit(j['wallpaperBlur']) ?? 0,
      wallpaperLight: appearanceUnit(j['wallpaperLight']) ?? .35,
      followWallpaper: j['followWallpaper'] == true,
      accent: _rgb(j['accent']),
      roundness: appearanceUnit(j['roundness']) ?? .5,
      icons: j['icons'] is String ? j['icons'] : 'deeply',
      replyStyle: j['replyStyle'] ?? 'clean',
    );
  }

  static Appearance decode(String? text) {
    if (text == null) return const Appearance();
    try {
      return Appearance.fromJson(jsonDecode(text));
    } on FormatException {
      return const Appearance();
    }
  }

  Map<String, Object?> toJson() => {
    'washStrength': wash,
    'light': light.name,
    'material': material.toJson(),
    'controls': controls.map((key, value) => MapEntry(key.name, value.toJson())),
    'wallpaper': wallpaper,
    'wallpaperOn': wallpaperOn,
    'wallpaperX': wallpaperX,
    'wallpaperY': wallpaperY,
    'wallpaperZoom': wallpaperZoom,
    'wallpaperBlur': wallpaperBlur,
    'wallpaperLight': wallpaperLight,
    'followWallpaper': followWallpaper,
    'accent': ?accent,
    'roundness': roundness,
    'icons': icons,
    'replyStyle': replyStyle,
  };
}
