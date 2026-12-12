import 'package:material_ui/material_ui.dart';

import '../ext/theme_pack.dart';
import 'appearance.dart';
import 'settings.dart';

/// 外观令牌：所有颜色从这里取，页面里不写死色值。
/// 「一厘米」记号：朱砂红、诗句用宋体。配色是整套主题，见 _sets。
@immutable
class Tok extends ThemeExtension<Tok> {
  static const captionSize = 13.0;
  static const smallIconSize = 18.0;
  static const titleSize = 28.0;
  static const groupSize = 20.0;
  static const bodySize = 17.0;
  static const actionSize = 15.0;
  static const rowIconSize = 20.0;
  static const rowInset = 16.0;
  static const rowIconGap = 12.0;
  static const rowTextInset = rowInset + rowIconSize + rowIconGap;
  static const rowTitleHeight = 1.4;
  static const pageInset = 20.0;
  static const touchSize = 44.0;
  static const backIconSize = 24.0;
  static const cardRadius = 20.0;
  static const controlRadius = 12.0;
  static const chipRadius = 100.0;
  static const composerOpenRadius = 26.0;
  static const composerClosedRadius = 31.0;
  static const modelPillHeight = 52.0;
  static const modelPillRadius = modelPillHeight / 2;
  static const roundedInsetRatio = .75;
  static const modelPillInset = modelPillRadius * roundedInsetRatio;
  static const composerInset = 8.0;
  static const composerFieldInset = composerOpenRadius * roundedInsetRatio - composerInset;
  static const chipHeight = 36.0;
  static const textChipRadius = chipHeight / 2;
  static const chipInset = textChipRadius * roundedInsetRatio;

  static double roundedInset(double radius) => (radius * roundedInsetRatio).clamp(rowInset, double.infinity);

  TextStyle get pageTitleStyle => TextStyle(fontSize: titleSize, fontWeight: FontWeight.w500, color: pageLabel);
  TextStyle get compactTitleStyle => TextStyle(fontSize: bodyFontSize, fontWeight: FontWeight.w600, color: label);
  TextStyle get dialogTitleStyle => TextStyle(fontSize: groupSize, fontWeight: FontWeight.w600, color: label);
  TextStyle get fieldStyle => TextStyle(fontSize: actionSize, fontWeight: FontWeight.w400, color: label);
  TextStyle get sectionLabelStyle => TextStyle(fontSize: captionSize, fontWeight: FontWeight.w400, color: label2);
  TextStyle get rowSubtitleStyle => sectionLabelStyle.copyWith(height: 1.4);
  /// 直接压在背景面（页面 / 抽屉 / 面板底）上的分组标题；卡片里面的字不用它。
  TextStyle get pageSectionStyle => sectionLabelStyle.copyWith(color: pageLabel2);
  TextStyle get rowTitleStyle =>
      TextStyle(fontSize: bodySize, fontWeight: FontWeight.w400, color: label, height: rowTitleHeight);
  TextStyle get rowValueStyle => TextStyle(fontSize: actionSize, fontWeight: FontWeight.w400, color: label2);
  static const white = Color(0xFFFFFFFF);
  static const black = Color(0xFF000000);
  static const spectrum = [
    Color(0xFFFF0000),
    Color(0xFFFFFF00),
    Color(0xFF00FF00),
    Color(0xFF00FFFF),
    Color(0xFF0000FF),
    Color(0xFFFF00FF),
    Color(0xFFFF0000),
  ];
  static const success = Color(0xFF2F8A5A);
  static const toastAction = Color(0xFFF0C36A);
  static const avatarTints = [
    Color(0xFFE9D8C8),
    Color(0xFFD6E2D3),
    Color(0xFFD5DDEA),
    Color(0xFFEAD5DC),
    Color(0xFFE6E0C9),
    Color(0xFFDCD5EA),
  ];

  Color get toastColor => dark ? const Color(0xFF2E2E33) : const Color(0xF21C1B1F);
  List<BoxShadow> get floatingShadow => [BoxShadow(color: shadow, blurRadius: 20, offset: const Offset(0, 8))];
  BoxShadow finishShadow(FinishControl control, double strength) => BoxShadow(
    color: shadow.withValues(alpha: shadow.a * strength * (control == FinishControl.chip ? .02 : .45)),
    blurRadius: 32,
    blurStyle: BlurStyle.outer,
  );

  double get lightStrength => switch (appearance.light) {
    LightFeel.off => 0,
    LightFeel.soft => .78,
    LightFeel.bright => 1,
  };
  Color get rimLight => white.withValues(alpha: dark ? .35 : .9);
  Color get rimSide => white.withValues(alpha: .08);
  Color get rimBounce => white.withValues(alpha: .25);
  Color get volumeLight => white.withValues(alpha: dark ? .07 : .28);
  Color get volumeShade => black.withValues(alpha: .04);
  Color get refractionLight => Color.lerp(white, accent, dark ? .3 : .22)!.withValues(alpha: dark ? .035 : .09);
  Color get pressLight => white.withValues(alpha: dark ? .23 : .48);

  /// 光感开时，气泡、小胶囊不再用实心灰，改成透出底色的白玻璃（实心灰压在冷色光底上发脏）。
  Color get bubbleFill => lightStrength == 0
      ? userBubble
      : dark
      ? userBubble.withValues(alpha: .82)
      : Color.lerp(white, userBubble, .45)!.withValues(alpha: .8);
  Color get chipFill => lightStrength == 0
      ? fill2
      : dark
      ? fill2.withValues(alpha: .72)
      : white.withValues(alpha: .62);
  List<BoxShadow>? selectionGlow(bool selected) => selected && lightStrength > 0
      ? [BoxShadow(color: accent.withValues(alpha: .25), blurRadius: 12, blurStyle: BlurStyle.outer)]
      : null;

  Color finishTint(FinishControl control, double opacity) =>
      (dark ? black : white).withValues(alpha: control == FinishControl.sheet && opacity < .96 ? .96 : opacity);

  Color get glassRim => white.withValues(alpha: dark ? .5 : .92);

  Color liquidGlassTint(double opacity) =>
      (dark ? black : white).withValues(
        alpha: opacity * opacity * (dark ? 1 : opacity * (.8 + .2 * opacity)),
      );

  const Tok({
    this.controlCornerOverride,
    this.bodySizeOverride,
    this.cardCornerOverride,
    this.pageLabelOverride,
    this.pageLabel2Override,
    required this.bg,
    required this.card,
    required this.label,
    required this.label2,
    required this.label3,
    required this.fill,
    required this.fill2,
    required this.sep,
    required this.accent,
    required this.onAccent,
    required this.seal,
    required this.userBubble,
    required this.shadow,
    required this.dark,
    this.finish = Finish.plain,
    this.palette = Palette.ink,
    this.motion = true,
    this.ambientRich = false,
    this.auroraColors,
    this.bgImage,
    this.bgDim,
    this.washColors,
    this.appearance = const Appearance(),
  });

  final Color bg, card, label, label2, label3, fill, fill2, sep;
  final Color accent, onAccent, seal, userBubble, shadow;
  final bool dark, motion;
  final bool ambientRich;
  final Finish finish; // 控件质感：纯净 / 玻璃 / 亚克力
  final Palette palette;
  final List<Color>? auroraColors; // 主题包自带的彩带颜色
  final String? bgImage; // 当前壁纸的完整路径
  final double? bgDim;
  final List<Color>? washColors;
  final Appearance appearance;
  double get cardCorner => cardCornerOverride ?? cardRadius + (appearance.roundness - .5) * 24;
  double get controlCorner => controlCornerOverride ?? controlRadius + (appearance.roundness - .5) * 16;
  final double? controlCornerOverride, cardCornerOverride, bodySizeOverride;

  /// 背景面上的字色（页面标题、分组标题、首页诗句、侧边栏「最近」）。
  /// 默认就是 label / label2；插件把背景换深、卡片仍浅时单独设它，两边都看得清。
  final Color? pageLabelOverride, pageLabel2Override;
  Color get pageLabel => pageLabelOverride ?? label;
  Color get pageLabel2 => pageLabel2Override ?? label2;
  double get bodyFontSize => bodySizeOverride ?? bodySize;
  BorderRadius get cardTopCorners => BorderRadius.vertical(top: Radius.circular(cardCorner));
  Alignment get wallpaperAlignment => Alignment(appearance.wallpaperX * 2 - 1, appearance.wallpaperY * 2 - 1);
  /// 壁纸上那层「提亮/压暗」蒙版的强度，0–1，直接由滑块决定。
  /// 滑块最左 = 0 = 照片原样，不加任何蒙版、底色或光晕；默认位置（.35）保持老版本的观感。
  /// 以前这里用 clamp 给了浅色 .48、深色 .55 的下限，滑到最左照样蒙一层——那是本次反馈的根因。
  double get wallpaperVeil {
    final v = appearance.wallpaperLight.clamp(0.0, 1.0);
    return v <= .35 ? v / .35 : 1 + (v - .35) / .65 * .38;
  }

  Color get wallpaperTint {
    final veil = wallpaperVeil;
    if (veil <= 0) return const Color(0x00000000);
    // veil 0–1：从 0 线性到老版本默认强度；1–1.38：往上加到最强。
    if (dark) {
      final base = (bgDim ?? .68).clamp(.55, .9);
      return black.withValues(alpha: (veil <= 1 ? base * veil : base + (veil - 1) / .38 * (.9 - base)).clamp(0.0, .9));
    }
    final base = bgDim?.clamp(.52, .8) ?? .653;
    final alpha = veil <= 1 ? base * veil : base + (veil - 1) / .38 * (.9 - base);
    final tint = bgDim == null ? white : Color.lerp(bg, white, .6)!;
    return tint.withValues(alpha: alpha.clamp(0.0, .9));
  }

  List<Color> get wash {
    if (washColors case final colors?) return colors;
    if (palette == Palette.titanium && accent == Color((dark ? _sets[palette]!.$2 : _sets[palette]!.$1)[7])) {
      return dark ? const [Color(0xFF171E34), Color(0xFF18202A)] : const [Color(0xFFE8EEFF), Color(0xFFEEF2F6)];
    }
    final hsl = HSLColor.fromColor(accent).withAlpha(1);
    return [
      hsl.withLightness(dark ? .16 : .95).withSaturation(hsl.saturation * (dark ? .42 : .48)).toColor(),
      hsl.withLightness(dark ? .12 : .97).withSaturation(hsl.saturation * .26).toColor(),
    ];
  }

  List<Color> get ambientLights => [
    accent.withValues(alpha: (dark ? .07 : .12) * lightStrength),
    Color.lerp(accent, aurora[1], ambientRich ? .35 : .65)!.withValues(alpha: (dark ? .045 : .08) * lightStrength),
  ];

  /// 底部彩带的三团色光，跟着配色（或主题包）走。
  List<Color> get aurora =>
      auroraColors ??
      switch (palette) {
        Palette.titanium => const [Color(0xFFA9B8FF), Color(0xFFB9D6F2), Color(0xFFD5D9E3)],
        Palette.ink => const [Color(0xFFFFB08A), Color(0xFF93ADFF), Color(0xFFD6A6FF)],
        Palette.celadon => const [Color(0xFF8FD4C1), Color(0xFFA9C8F0), Color(0xFFCFE7A8)],
        Palette.sakura => const [Color(0xFFFFB3C7), Color(0xFFF7C6A8), Color(0xFFD9B3FF)],
        Palette.dusk => const [Color(0xFFB3A8FF), Color(0xFF93ADFF), Color(0xFFF0B3E6)],
        Palette.tangerine => const [Color(0xFFFFC97A), Color(0xFFFFE0A0), Color(0xFFF5C48A)],
      };

  /// 每套配色是一整套主题：底色、卡片、文字、填充、点缀、气泡都跟着变，浅色深色各一套。
  /// 顺序：bg, card, fill, fill2, label, label2, label3, accent, userBubble
  static const _sets = <Palette, (List<int>, List<int>)>{
    Palette.titanium: (
      [0xFFF2F3F5, 0xFFFFFFFF, 0xFFE4E6EA, 0xFFECEEF1, 0xFF1C1D20, 0xFF63666D, 0xFFA0A3AA, 0xFF4D6BFE, 0xFFE6E8EC],
      [0xFF0F1012, 0xFF1A1B1E, 0xFF2A2C30, 0xFF222327, 0xFFECEDEF, 0xFF9A9DA4, 0xFF63666C, 0xFF7B93FF, 0xFF26282C],
    ),
    // 松烟：松烟墨，干净的中性白 / 黑，不偏黄
    Palette.ink: (
      [0xFFF6F6F7, 0xFFFFFFFF, 0xFFE8E8EB, 0xFFF0F0F2, 0xFF1A1A1C, 0xFF6B6B70, 0xFFA3A3A8, 0xFF1A1A1C, 0xFFECECEF],
      [0xFF111113, 0xFF1C1C1F, 0xFF2A2A2E, 0xFF222226, 0xFFEDEDF0, 0xFF9C9CA3, 0xFF66666C, 0xFFEDEDF0, 0xFF27272B],
    ),
    // 青瓷：带一点绿的灰白
    Palette.celadon: (
      [0xFFF1F6F4, 0xFFFFFFFF, 0xFFDFE9E5, 0xFFE9F1EE, 0xFF18241F, 0xFF5B6D67, 0xFF97AAA4, 0xFF3D7E70, 0xFFD9EAE4],
      [0xFF0E1513, 0xFF17201D, 0xFF24302C, 0xFF1C2724, 0xFFE5EFEB, 0xFF91A59F, 0xFF5D706A, 0xFF6CC2AF, 0xFF1E3430],
    ),
    // 落樱：带一点粉的白
    Palette.sakura: (
      [0xFFFBF4F6, 0xFFFFFFFF, 0xFFF1E2E6, 0xFFF6EBEE, 0xFF2A1D22, 0xFF7B636A, 0xFFB89EA5, 0xFFC85F7D, 0xFFF8DDE4],
      [0xFF161012, 0xFF211A1D, 0xFF33272B, 0xFF2A2024, 0xFFF4E7EB, 0xFFB19DA3, 0xFF76646A, 0xFFEF93AE, 0xFF3B2630],
    ),
    // 暮山：暮山紫，淡紫
    Palette.dusk: (
      [0xFFF5F4FA, 0xFFFFFFFF, 0xFFE5E3F2, 0xFFEEEDF7, 0xFF1D1C2A, 0xFF64627A, 0xFFA3A1B8, 0xFF6860C4, 0xFFE3E1F6],
      [0xFF111118, 0xFF1C1B26, 0xFF2B2A3A, 0xFF232230, 0xFFECEBF6, 0xFF9F9DB6, 0xFF676580, 0xFFA59DF3, 0xFF2D2A46],
    ),
    // 琥珀：偏金的暖黄，不偏红（作者 2026-11-23：原来的橘偏红）
    Palette.tangerine: (
      [0xFFFFF9F0, 0xFFFFFFFF, 0xFFF3E7D3, 0xFFF8EFE0, 0xFF2A2114, 0xFF735F45, 0xFFBBA88A, 0xFFC27F22, 0xFFFBEBCF],
      [0xFF15110B, 0xFF211A12, 0xFF33291C, 0xFF2A2218, 0xFFF6ECDD, 0xFFB3A188, 0xFF7A6B55, 0xFFF0B35A, 0xFF3D2E19],
    ),
  };

  static Tok build(
    Palette p,
    Finish f, {
    required bool dark,
    bool motion = true,
    bool ambientRich = false,
    Appearance appearance = const Appearance(),
    String? wallpaper,
    Color? wallpaperAccent,
  }) {
    final c = (dark ? _sets[p]!.$2 : _sets[p]!.$1).map(Color.new).toList();
    return Tok(
      bg: c[0],
      card: c[1],
      fill: c[2],
      fill2: c[3],
      label: c[4],
      label2: c[5],
      label3: c[6],
      accent: _accent(c[7], appearance, wallpaperAccent),
      userBubble: c[8],
      onAccent: _hasAccent(appearance, wallpaperAccent)
          ? _inkFor(_accent(c[7], appearance, wallpaperAccent))
          : (dark ? c[0] : white),
      sep: dark ? const Color(0x18FFFFFF) : const Color(0x14000000),
      seal: dark ? const Color(0xFFE0675D) : const Color(0xFFD2453B),
      shadow: dark ? const Color(0x66000000) : const Color(0x14000000),
      dark: dark,
      motion: motion,
      ambientRich: ambientRich,
      finish: f,
      palette: p,
      appearance: appearance,
      bgImage: appearance.wallpaperOn ? wallpaper : null,
    );
  }

  /// 用导入的主题包。
  static Tok fromPack(
    ThemePack pack,
    Finish f, {
    required bool dark,
    bool motion = true,
    bool ambientRich = false,
    Appearance appearance = const Appearance(),
    String? wallpaper,
    Color? wallpaperAccent,
  }) {
    final sc = pack.scheme(dark);
    final c = sc.colors;
    return Tok(
      bg: c[0],
      card: c[1],
      fill: c[2],
      fill2: c[3],
      label: c[4],
      label2: c[5],
      label3: c[6],
      accent: _accent(c[7], appearance, wallpaperAccent),
      userBubble: c[8],
      onAccent: _hasAccent(appearance, wallpaperAccent)
          ? _inkFor(_accent(c[7], appearance, wallpaperAccent))
          : (sc.onAccent ?? (c[7].computeLuminance() > .5 ? const Color(0xFF111111) : white)),
      sep: dark ? const Color(0x18FFFFFF) : const Color(0x14000000),
      seal: dark ? const Color(0xFFE0675D) : const Color(0xFFD2453B),
      shadow: dark ? const Color(0x66000000) : const Color(0x14000000),
      dark: dark,
      motion: motion,
      ambientRich: ambientRich,
      finish: f,
      palette: pack.look?.palette ?? Palette.ink,
      auroraColors: sc.aurora,
      appearance: appearance,
      washColors: sc.wash,
      bgImage: appearance.wallpaperOn ? wallpaper ?? sc.background : null,
      bgDim: wallpaper == null ? sc.dim : null,
    );
  }

  /// 按设置挑：选了主题包且还在，就用主题包；否则用内置配色。
  static Tok forSettings(
    AppSettings s,
    Map<String, ThemePack> packs, {
    required bool dark,
    String? wallpaper,
    Color? wallpaperAccent,
  }) {
    final pack = packs[s.themeId];
    return pack != null
        ? fromPack(
            pack,
            s.finish,
            dark: dark,
            motion: s.motion,
            ambientRich: s.aurora,
            appearance: s.appearance,
            wallpaper: wallpaper,
            wallpaperAccent: wallpaperAccent,
          )
        : build(
            s.palette,
            s.finish,
            dark: dark,
            motion: s.motion,
            ambientRich: s.aurora,
            appearance: s.appearance,
            wallpaper: wallpaper,
            wallpaperAccent: wallpaperAccent,
          );
  }

  static bool _hasAccent(Appearance look, Color? wallpaperColor) =>
      look.accent != null || (look.wallpaperOn && look.followWallpaper && wallpaperColor != null);

  static Color _accent(Color fallback, Appearance look, Color? wallpaperColor) =>
      (look.wallpaperOn && look.followWallpaper ? wallpaperColor : null) ??
      (look.accent == null ? fallback : Color(0xff000000 | look.accent!));

  static Color _inkFor(Color color) => color.computeLuminance() > .179 ? black : white;

  ThemeScheme asScheme() => ThemeScheme(
    colors: [bg, card, fill, fill2, label, label2, label3, accent, userBubble],
    aurora: aurora,
    wash: washColors,
    background: bgImage,
    dim: bgDim,
    onAccent: onAccent,
  );

  static final light = build(Palette.titanium, Finish.plain, dark: false);
  static final darkTok = build(Palette.titanium, Finish.plain, dark: true);

  static Tok of(BuildContext context) => Theme.of(context).extension<Tok>()!;

  MaterialTuning materialDefaults(Finish material) {
    final acrylic = material == Finish.acrylic;
    return MaterialTuning(
      opacity: dark ? (acrylic ? .45 : .38) : (acrylic ? .68 : .55),
      blur: acrylic ? .75 : .45,
      border: 1,
      shadow: .5,
      refraction: 64,
      dispersion: 17,
      bevel: 38,
    );
  }

  /// 纯净输入框用卡片色，其他质感由 FinishBox 着色。
  Color? get surface => finish == Finish.plain ? card : null;

  @override
  Tok copyWith() => this;

  @override
  Tok lerp(Tok? other, double t) => (other == null || t < .5) ? this : other;
}

/// 诗句用的宋体：随 App 打包的子集字体（只含诗句用到的字，见 tools/subset_serif.py）。
const serifFamily = 'PoemSerif';
const serifFallback = ['serif'];

ThemeData buildTheme(Tok t, double fontSize) {
  final base = t.dark ? ThemeData.dark() : ThemeData.light();
  return base.copyWith(
    scaffoldBackgroundColor: t.bg,
    canvasColor: t.bg,
    colorScheme: base.colorScheme.copyWith(
      primary: t.accent,
      onPrimary: t.onAccent,
      surface: t.bg,
      onSurface: t.label,
      error: t.seal,
    ),
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: t.accent,
      selectionColor: t.accent.withValues(alpha: .18),
      selectionHandleColor: t.accent,
    ),
    splashFactory: NoSplash.splashFactory,
    bottomSheetTheme: BottomSheetThemeData(dragHandleColor: t.label3),
    highlightColor: Colors.transparent,
    // 统一按简体中文选字形，避免汉字被渲染成日文字形
    textTheme: _zh(base.textTheme.apply(bodyColor: t.label, displayColor: t.label)),
    extensions: [t],
  );
}

const zhLocale = Locale('zh', 'CN');

TextTheme _zh(TextTheme x) => x.copyWith(
  displayLarge: x.displayLarge?.copyWith(locale: zhLocale, fontSize: Tok.titleSize, fontWeight: FontWeight.w400),
  displayMedium: x.displayMedium?.copyWith(locale: zhLocale, fontSize: Tok.titleSize, fontWeight: FontWeight.w400),
  displaySmall: x.displaySmall?.copyWith(locale: zhLocale, fontSize: Tok.titleSize, fontWeight: FontWeight.w400),
  headlineLarge: x.headlineLarge?.copyWith(locale: zhLocale, fontSize: Tok.titleSize, fontWeight: FontWeight.w400),
  headlineMedium: x.headlineMedium?.copyWith(locale: zhLocale, fontSize: Tok.groupSize, fontWeight: FontWeight.w400),
  headlineSmall: x.headlineSmall?.copyWith(locale: zhLocale, fontSize: Tok.groupSize, fontWeight: FontWeight.w400),
  titleLarge: x.titleLarge?.copyWith(locale: zhLocale, fontSize: Tok.groupSize, fontWeight: FontWeight.w500),
  titleMedium: x.titleMedium?.copyWith(locale: zhLocale, fontSize: Tok.bodySize, fontWeight: FontWeight.w500),
  titleSmall: x.titleSmall?.copyWith(locale: zhLocale, fontSize: Tok.actionSize, fontWeight: FontWeight.w500),
  bodyLarge: x.bodyLarge?.copyWith(locale: zhLocale, fontSize: Tok.bodySize, fontWeight: FontWeight.w400),
  bodyMedium: x.bodyMedium?.copyWith(locale: zhLocale, fontSize: Tok.actionSize, fontWeight: FontWeight.w400),
  bodySmall: x.bodySmall?.copyWith(locale: zhLocale, fontSize: Tok.captionSize, fontWeight: FontWeight.w400),
  labelLarge: x.labelLarge?.copyWith(locale: zhLocale, fontSize: Tok.actionSize, fontWeight: FontWeight.w500),
  labelMedium: x.labelMedium?.copyWith(locale: zhLocale, fontSize: Tok.actionSize, fontWeight: FontWeight.w500),
  labelSmall: x.labelSmall?.copyWith(locale: zhLocale, fontSize: Tok.captionSize, fontWeight: FontWeight.w500),
);
