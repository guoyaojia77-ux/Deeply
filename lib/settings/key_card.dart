import 'package:material_ui/material_ui.dart';

import '../core/appearance.dart';
import '../core/surface.dart';
import '../core/tokens.dart';
import '../core/widgets.dart';
import '../kernel/slots.dart';
import '../llm/key_detect.dart';
import '../llm/key_profiles.dart';

/// 单张钥匙卡的配色：克制的低饱和平台底色、强调色与细描边。
@immutable
class KeyCardPalette {
  const KeyCardPalette({
    required this.surface,
    required this.accent,
    required this.border,
  });

  final Color surface;
  final Color accent;
  final Color border;
}

/// 按平台返回浅色 / 深色下的克制配色，第三方中转走主题中性色。
KeyCardPalette keyCardPalette(Tok t, String provider) {
  final pair = _platformColors[provider];
  if (pair == null) {
    return KeyCardPalette(
      surface: t.dark
          ? Color.lerp(t.card, t.fill, .55)!
          : Color.lerp(t.fill, t.card, .22)!,
      accent: t.label2,
      border: t.sep,
    );
  }
  final colors = t.dark ? pair.$2 : pair.$1;
  return KeyCardPalette(
    surface: colors.$1,
    accent: colors.$2,
    border: colors.$2.withValues(alpha: t.dark ? .26 : .16),
  );
}

const _platformColors = <String, ((Color, Color), (Color, Color))>{
  'deepseek': (
    (Color(0xFFE6ECF8), Color(0xFF3B5CCC)),
    (Color(0xFF1C2438), Color(0xFF7E9BFF)),
  ),
  'openai': (
    (Color(0xFFE4F0EC), Color(0xFF256F5D)),
    (Color(0xFF192A26), Color(0xFF64BFA8)),
  ),
  'anthropic': (
    (Color(0xFFF3EAE3), Color(0xFF9E563B)),
    (Color(0xFF2E221D), Color(0xFFD99477)),
  ),
  'gemini': (
    (Color(0xFFEAEBF8), Color(0xFF4B58B8)),
    (Color(0xFF202238), Color(0xFF909CF0)),
  ),
  'openrouter': (
    (Color(0xFFEFEBF6), Color(0xFF674FA3)),
    (Color(0xFF262034), Color(0xFFAE96E6)),
  ),
  'moonshot': (
    (Color(0xFFE8EDF2), Color(0xFF3C5068)),
    (Color(0xFF1D242C), Color(0xFF8BA3BE)),
  ),
  'zhipu': (
    (Color(0xFFE5EFF6), Color(0xFF2B6491)),
    (Color(0xFF1A2733), Color(0xFF74AFDC)),
  ),
  'qwen': (
    (Color(0xFFECEAF7), Color(0xFF584EB0)),
    (Color(0xFF232136), Color(0xFF9D95EB)),
  ),
  'siliconflow': (
    (Color(0xFFE5F0F2), Color(0xFF296B78)),
    (Color(0xFF19292D), Color(0xFF6EB6C4)),
  ),
};

/// 单张钥匙卡：支持钱包里的标准卡面与模型弹层用的 compact 小卡。
class KeyCard extends StatelessWidget {
  const KeyCard({
    super.key,
    required this.profile,
    this.active = false,
    this.compact = false,
    this.expanded = false,
    this.collapsible = false,
    this.elevated = false,
    this.detailProgress = 1,
    this.detail,
    this.balance,
    this.onTap,
  });

  static const double peekHeight = 56;
  static const double faceMinHeight = 132;

  final KeyProfile profile;
  final bool active;
  final bool compact;
  final bool expanded;
  final bool collapsible;
  final bool elevated;
  final double detailProgress;
  final Widget? detail;

  /// 收起时卡面中间显示的余额（比如「¥13.94」）；没查到就留空。
  final String? balance;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final palette = keyCardPalette(t, profile.provider);
    // 模型弹层里的小卡跟随插件的 chip 样式（和模式胶囊、模型胶囊同一套）。
    if (compact) {
      return StyleBuilder(
        component: StyleComponent.chip,
        builder: (context, style) => _buildCompact(context, t, palette, style),
      );
    }
    return _buildStandard(context, t, palette);
  }

  Color _statusColor(Tok t, KeyCardPalette palette) {
    if (active && profile.activeKey != null) return Tok.success;
    if (profile.activeKey != null && profile.baseUrl.isNotEmpty) {
      return palette.accent.withValues(alpha: t.dark ? .65 : .5);
    }
    return t.label3.withValues(alpha: .55);
  }

  String _statusLabel() {
    if (active && profile.activeKey != null) return '当前使用';
    if (profile.activeKey != null && profile.baseUrl.isNotEmpty) return '备用';
    return '待完善';
  }

  Widget _buildCompact(BuildContext context, Tok t, KeyCardPalette palette, ComponentStyle? style) {
    final radius = style?.radius ?? BorderRadius.circular(t.controlCorner);
    final hasKey = profile.activeKey != null;
    final masked = hasKey ? maskKey(profile.activeKey!) : '待添加';
    final showPlatform = profile.name != profile.platform;
    final fg = style?.fg;
    // 有样式时：底色 / 描边 / 阴影按样式；「当前使用」用样式的 accent 加粗描边标出来（没 accent 就用卡面强调色）。
    final BoxBorder border = style != null && style.hasBorder && !active
        ? style.border!
        : Border.all(
            color: active
                ? (style?.accent ?? palette.accent.withValues(alpha: t.dark ? .7 : .55))
                : palette.border,
            width: active ? (style != null ? 2 : 1.2) : .5,
          );
    final card = DecoratedBox(
      decoration: BoxDecoration(
        color: style?.bg ?? palette.surface,
        image: style?.image,
        borderRadius: radius,
        border: border,
        boxShadow: style != null && style.hasShadow ? style.shadow : t.selectionGlow(active),
      ),
      child: Padding(
        padding: style?.padding ?? const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          children: [
            _StatusDot(
              color: _statusColor(t, palette),
              size: 7,
              label: _statusLabel(),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text.rich(
                TextSpan(
                  children: [
                    TextSpan(
                      text: profile.name,
                      style: TextStyle(
                        fontSize: Tok.actionSize,
                        fontWeight: FontWeight.w600,
                        color: fg ?? t.label,
                      ),
                    ),
                    if (showPlatform)
                      TextSpan(
                        text: '  ${profile.platform}',
                        style: TextStyle(
                          fontSize: Tok.captionSize,
                          fontWeight: FontWeight.w400,
                          color: palette.accent,
                        ),
                      ),
                  ],
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(width: 8),
            Text(
              masked,
              maxLines: 1,
              style: TextStyle(
                fontSize: Tok.captionSize,
                fontWeight: FontWeight.w500,
                color: fg?.withValues(alpha: hasKey ? .75 : .5) ?? (hasKey ? t.label2 : t.label3),
                letterSpacing: .4,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
      ),
    );
    return onTap == null ? card : Pressable(onTap: onTap, child: card);
  }

  Widget _buildStandard(BuildContext context, Tok t, KeyCardPalette palette) {
    final radius = BorderRadius.circular(t.cardCorner);
    final isActive = active && profile.activeKey != null;
    final showPlatformInline = profile.name != profile.platform;
    final keyCount = profile.keys.isEmpty ? '无钥匙' : '${profile.keys.length} 把';
    final activeTint = t.dark
        ? Color.lerp(Tok.success, Tok.white, .32)!
        : Tok.success;
    final progress = detailProgress.clamp(0.0, 1.0);
    final showDetail = detail != null && progress > 0;

    final face = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: faceMinHeight),
      child: ColoredBox(
        color: palette.surface,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            Tok.rowInset,
            14,
            Tok.rowInset,
            14,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 顶部 56px 露出区：状态点 + 名称/平台 + 在用/钥匙数
              Row(
                children: [
                  _StatusDot(
                    color: _statusColor(t, palette),
                    size: 8,
                    label: _statusLabel(),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(
                            text: profile.name,
                            style: t.compactTitleStyle,
                          ),
                          if (showPlatformInline)
                            TextSpan(
                              text: '  ${profile.platform}',
                              style: TextStyle(
                                fontSize: Tok.captionSize,
                                fontWeight: FontWeight.w500,
                                color: palette.accent,
                              ),
                            ),
                        ],
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (isActive) ...[
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: Tok.success.withValues(
                          alpha: t.dark ? .22 : .13,
                        ),
                        borderRadius: BorderRadius.circular(Tok.chipRadius),
                      ),
                      child: Text(
                        '在用',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                          color: activeTint,
                          height: 1.2,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                  ],
                  Text(
                    keyCount,
                    style: TextStyle(
                      fontSize: Tok.captionSize,
                      fontWeight: FontWeight.w500,
                      color: t.label2,
                    ),
                  ),
                ],
              ),
              SizedBox(
                height: 28,
                child: balance == null
                    ? null
                    : Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          '余额 $balance',
                          maxLines: 1,
                          style: TextStyle(
                            fontSize: Tok.captionSize,
                            fontWeight: FontWeight.w500,
                            color: t.label2,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
              ),
              // 底部卡面区：打码钥匙 + 可用模型数 / 平台名
              Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          profile.activeKey == null
                              ? '待添加钥匙'
                              : maskKey(profile.activeKey!),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: Tok.actionSize,
                            fontWeight: FontWeight.w500,
                            color: profile.activeKey == null
                                ? t.label3
                                : t.label,
                            letterSpacing: .6,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                        if (profile.models.isNotEmpty ||
                            profile.baseUrl.isEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Text(
                              profile.baseUrl.isEmpty
                                  ? '还差接口地址'
                                  : '${profile.models.length} 个可用模型',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: t.sectionLabelStyle,
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  Text(
                    expanded && collapsible ? '收起' : profile.platform,
                    style: TextStyle(
                      fontSize: Tok.captionSize,
                      fontWeight: FontWeight.w500,
                      color: palette.accent,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );

    final shadows = <BoxShadow>[
      BoxShadow(
        color: t.shadow.withValues(alpha: t.shadow.a * (elevated ? 1.15 : .8)),
        blurRadius: elevated ? 20 : 12,
        offset: Offset(0, elevated ? 7 : 3),
      ),
      if (!elevated)
        BoxShadow(
          color: t.shadow.withValues(alpha: t.shadow.a * .45),
          blurRadius: 6,
          offset: const Offset(0, -1.5),
        ),
    ];

    return DecoratedBox(
      decoration: BoxDecoration(borderRadius: radius, boxShadow: shadows),
      child: FinishBox(
        radius: t.cardCorner,
        opaque: true,
        control: FinishControl.chip,
        child: Container(
          decoration: BoxDecoration(color: t.card, borderRadius: radius),
          foregroundDecoration: t.lightStrength == 0
              ? BoxDecoration(
                  borderRadius: radius,
                  border: Border.all(color: palette.border, width: .5),
                )
              : null,
          clipBehavior: Clip.antiAlias,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (onTap != null) Pressable(onTap: onTap, child: face) else face,
              if (showDetail)
                ClipRect(
                  child: Align(
                    alignment: Alignment.topCenter,
                    heightFactor: progress,
                    child: Opacity(
                      opacity: (progress * 1.35).clamp(0.0, 1.0),
                      child: detail,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _StatusDot extends StatelessWidget {
  const _StatusDot({
    required this.color,
    required this.size,
    required this.label,
  });

  final Color color;
  final double size;
  final String label;

  @override
  Widget build(BuildContext context) => Semantics(
    label: label,
    child: Container(
      width: size,
      height: size,
      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
    ),
  );
}
