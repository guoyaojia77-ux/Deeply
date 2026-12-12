import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../kernel/icons.dart';
import '../kernel/slots.dart';
import 'appearance.dart';
import 'settings.dart';
import 'surface.dart';
import 'tokens.dart';

/// 按下微缩 + 轻震，所有可点的东西都用它，手感统一。
class Pressable extends StatefulWidget {
  const Pressable({
    super.key,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.haptic = true,
    this.trackChildPress = false,
  });
  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final bool haptic;
  final bool trackChildPress;

  @override
  State<Pressable> createState() => _PressableState();
}

class _PressableState extends State<Pressable> {
  bool _down = false;
  void _set(bool v) {
    if (_down != v) setState(() => _down = v);
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null || widget.onLongPress != null;
    final motion = Theme.of(context).extension<Tok>()?.motion ?? true;
    final body = AnimatedScale(
      scale: _down && motion ? .97 : 1,
      duration: motion ? Duration(milliseconds: _down ? 90 : 220) : Duration.zero,
      curve: _down ? Curves.easeOut : Curves.easeOutBack,
      child: enabled || widget.trackChildPress ? PressLight(child: widget.child) : widget.child,
    );
    if (widget.trackChildPress) {
      return Listener(
        onPointerDown: (_) => _set(true),
        onPointerUp: (_) => _set(false),
        onPointerCancel: (_) => _set(false),
        child: body,
      );
    }
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: enabled ? (_) => _set(true) : null,
      onTapUp: enabled ? (_) => _set(false) : null,
      onTapCancel: () => _set(false),
      onTap: widget.onTap == null
          ? null
          : () {
              if (widget.haptic) HapticFeedback.selectionClick();
              widget.onTap!();
            },
      onLongPress: widget.onLongPress == null
          ? null
          : () {
              _set(false);
              HapticFeedback.mediumImpact();
              widget.onLongPress!();
            },
      child: body,
    );
  }
}

/// 组件样式里的 `fg` 通过它传给自带颜色的子控件（列表行、菜单项等）。
/// [DefaultTextStyle] / [IconTheme] 只能影响没写死颜色的子控件，列表行会读这个继承值。
class ComponentFg extends InheritedWidget {
  const ComponentFg({super.key, required this.color, required super.child});
  final Color? color;

  static Color? of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<ComponentFg>()?.color;

  @override
  bool updateShouldNotify(ComponentFg oldWidget) => oldWidget.color != color;
}

class PrimaryButton extends StatelessWidget {
  const PrimaryButton({super.key, required this.label, this.onTap, this.icon});
  final String label;
  final VoidCallback? onTap;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final enabled = onTap != null;
    return StyleBuilder(
      component: StyleComponent.buttonPrimary,
      builder: (context, style) {
        final radius = style?.radius ?? BorderRadius.circular(t.controlCorner);
        final bg = enabled ? (style?.bg ?? t.accent) : t.fill2;
        final fg = enabled ? (style?.fg ?? Tok.white) : t.label3;
        final padding = style?.padding ?? EdgeInsets.symmetric(horizontal: Tok.roundedInset(t.controlCorner));
        final border = style != null && style.hasBorder ? style.border : null;
        final shadow = style != null && style.hasShadow ? style.shadow : null;
        Widget box = Container(
          height: 48,
          padding: padding,
          decoration: BoxDecoration(
            color: bg,
            borderRadius: radius,
            border: border,
            boxShadow: shadow,
          ),
          child: _ButtonLabel(label, icon, fg, FontWeight.w600, font: style?.font),
        );
        box = applyComponentBlur(child: box, blur: style?.blur, borderRadius: radius);
        return Semantics(
          button: true,
          enabled: enabled,
          child: Pressable(
            onTap: onTap,
            child: FinishBox(
              borderRadius: radius,
              opaque: true,
              control: FinishControl.chip,
              child: box,
            ),
          ),
        );
      },
    );
  }
}

class SecondaryButton extends StatelessWidget {
  const SecondaryButton({super.key, required this.label, this.onTap, this.icon, this.neutral = false});
  final String label;
  final VoidCallback? onTap;
  final IconData? icon;
  final bool neutral;

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    return Semantics(
      button: true,
      enabled: onTap != null,
      child: Pressable(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
          child: _ButtonLabel(label, icon, onTap == null ? t.label3 : (neutral ? t.label2 : t.accent), FontWeight.w500),
        ),
      ),
    );
  }
}

class _ButtonLabel extends StatelessWidget {
  const _ButtonLabel(this.label, this.icon, this.color, this.weight, {this.font});
  final String label;
  final IconData? icon;
  final Color color;
  final FontWeight weight;
  final TextStyle? font;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    mainAxisAlignment: MainAxisAlignment.center,
    children: [
      if (icon != null) ...[Icon(icon, size: Tok.smallIconSize, color: color), const SizedBox(width: 4)],
      Flexible(
        child: Text(
          label,
          style: TextStyle(color: color, fontSize: Tok.actionSize, fontWeight: weight).merge(font),
        ),
      ),
    ],
  );
}

/// 顶栏与壁纸预览共用的模型胶囊。
class ModelPill extends StatelessWidget {
  const ModelPill({super.key, required this.title, required this.subtitle, this.leading, this.trailing, this.onTap});

  final String title, subtitle;
  final Widget? leading, trailing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => StyleBuilder(
    component: StyleComponent.chip,
    builder: (context, style) => _build(context, style),
  );

  Widget _build(BuildContext context, ComponentStyle? style) {
    final t = Tok.of(context);
    final fg = style?.fg;
    final body = Container(
      constraints: const BoxConstraints(minHeight: Tok.modelPillHeight),
      padding: const EdgeInsets.symmetric(horizontal: Tok.modelPillInset, vertical: 4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (leading != null) ...[leading!, const SizedBox(width: Tok.rowIconGap)],
          Flexible(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: fg == null ? t.compactTitleStyle : t.compactTitleStyle.copyWith(color: fg),
                      ),
                    ),
                    Icon(Icons.expand_more_rounded, size: Tok.rowIconSize, color: fg ?? t.label2),
                    ?trailing,
                  ],
                ),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: t.sectionLabelStyle.copyWith(height: 1.2, color: fg?.withValues(alpha: .75)),
                ),
              ],
            ),
          ),
        ],
      ),
    );
    final tappable = onTap == null ? body : Pressable(onTap: onTap, child: body);
    if (style == null) {
      return FinishBox(radius: Tok.modelPillRadius, control: FinishControl.header, child: tappable);
    }
    // 插件给了 chip 样式：模型胶囊按它画，不再套系统质感。
    final radius = style.radius ?? BorderRadius.circular(Tok.modelPillRadius);
    return applyComponentBlur(
      blur: style.blur,
      borderRadius: radius,
      child: Container(
        decoration: BoxDecoration(
          color: style.bg,
          image: style.image,
          borderRadius: radius,
          border: style.hasBorder ? style.border : null,
          boxShadow: style.hasShadow ? style.shadow : null,
        ),
        child: style.textStyle == null ? tappable : DefaultTextStyle.merge(style: style.textStyle!, child: tappable),
      ),
    );
  }
}

class AppSwitch extends StatelessWidget {
  const AppSwitch({super.key, required this.value, required this.onChanged});
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final enabled = onChanged != null;
    return StyleBuilder(
      component: StyleComponent.toggle,
      builder: (context, style) {
        if (style != null) return _styledSwitch(t, style, enabled);
        return Pressable(
          trackChildPress: enabled,
          child: Stack(
            alignment: Alignment.center,
            children: [
              Switch(
                value: value,
                // 开关两种状态都用实心白圆点、无描边，关时轨道用 fill：去掉 Material 默认的灰紫描边
                thumbColor: WidgetStatePropertyAll(enabled ? Tok.white : t.label3),
                thumbIcon: const WidgetStatePropertyAll(Icon(null)),
                trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
                activeTrackColor: Tok.of(context).accent,
                inactiveTrackColor: Tok.of(context).fill,
                onChanged: enabled ? (value) {
                  HapticFeedback.selectionClick();
                  onChanged!(value);
                } : null,
              ),
              if (enabled && t.lightStrength > 0 && Theme.of(context).useMaterial3)
                Positioned(
                  width: 52,
                  height: 32,
                  child: IgnorePointer(
                    child: SurfaceLight(
                      corners: BorderRadius.circular(Tok.chipRadius),
                      strength: t.finish == Finish.plain ? .54 : 1,
                      child: const SizedBox.expand(),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  /// 有插件样式时自绘：轨道开 = accent、关 = bg，滑块 = fg，radius 为 0 就是直角。
  Widget _styledSwitch(Tok t, ComponentStyle style, bool enabled) {
    final radius = style.radius ?? BorderRadius.circular(16);
    final trackOn = style.accent ?? t.accent;
    final trackOff = style.bg ?? t.fill;
    final thumbColor = style.fg ?? Tok.white;
    final border = style.hasBorder ? style.border : null;
    final square = isZeroRadius(style.radius);
    final duration = t.motion ? const Duration(milliseconds: 180) : Duration.zero;
    return Semantics(
      toggled: value,
      enabled: enabled,
      child: Pressable(
        onTap: enabled
            ? () {
                onChanged!(!value);
              }
            : null,
        child: SizedBox(
          width: 52,
          height: 32,
          child: Stack(
            alignment: Alignment.center,
            children: [
              AnimatedContainer(
                key: const ValueKey('styled-switch-track'),
                duration: duration,
                width: 52,
                height: 32,
                decoration: BoxDecoration(
                  color: value ? trackOn : trackOff,
                  borderRadius: radius,
                  border: border,
                  image: style.image,
                  boxShadow: style.hasShadow ? style.shadow : null,
                ),
              ),
              AnimatedAlign(
                duration: duration,
                alignment: value ? Alignment.centerRight : Alignment.centerLeft,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 5),
                  child: AnimatedContainer(
                    key: const ValueKey('styled-switch-thumb'),
                    duration: duration,
                    width: 22,
                    height: 22,
                    decoration: BoxDecoration(
                      color: thumbColor,
                      borderRadius: BorderRadius.circular(square ? 0 : 11),
                    ),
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

/// 紧凑的图标按钮。
class CircleBtn extends StatelessWidget {
  const CircleBtn({
    super.key,
    required this.icon,
    this.iconKey,
    this.onTap,
    this.size = 40,
    this.filled = false,
    this.tooltip,
  });
  final IconData icon;
  final String? iconKey;
  final VoidCallback? onTap;
  final double size;
  final bool filled;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    return StyleBuilder(
      component: StyleComponent.iconButton,
      builder: (context, style) {
        final radius = style?.radius;
        final bg = style?.bg ?? (filled ? t.accent : Colors.transparent);
        final fg = style?.fg ?? (filled ? t.onAccent : t.label);
        final border = style != null && style.hasBorder ? style.border : null;
        final shadow = style != null && style.hasShadow ? style.shadow : null;
        return Semantics(
          button: true,
          label: tooltip,
          child: Pressable(
            onTap: onTap,
            child: Container(
              width: size,
              height: size,
              decoration: radius == null
                  ? BoxDecoration(shape: BoxShape.circle, color: bg, border: border)
                  : BoxDecoration(color: bg, borderRadius: radius, border: border, boxShadow: shadow),
              child: Center(
                child: iconKey != null
                    ? AppIcon(iconKey!, fallback: icon, size: size * .52, color: fg)
                    : Icon(icon, size: size * .52, color: fg),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 圆角是否为 0（插件写 `"radius": 0` 时，开关 / 滑块要变成直角）。
bool isZeroRadius(BorderRadius? radius) {
  if (radius == null) return false;
  return radius.topLeft.x == 0 && radius.topRight.x == 0 && radius.bottomLeft.x == 0 && radius.bottomRight.x == 0;
}

/// 直角滑块：`radius` 为 0 时替换 Material 的圆滑块。
class SquareSliderThumbShape extends SliderComponentShape {
  const SquareSliderThumbShape({this.size = 18});
  final double size;

  @override
  Size getPreferredSize(bool isEnabled, bool isDiscrete) => Size.square(size);

  @override
  void paint(
    PaintingContext context,
    Offset center, {
    required Animation<double> activationAnimation,
    required Animation<double> enableAnimation,
    required bool isDiscrete,
    required TextPainter labelPainter,
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required TextDirection textDirection,
    required double value,
    required double textScaleFactor,
    required Size sizeWithOverflow,
  }) {
    context.canvas.drawRect(
      Rect.fromCenter(center: center, width: size, height: size),
      Paint()..color = sliderTheme.thumbColor ?? Tok.white,
    );
  }
}

/// 把组件样式的 `accent` / `bg` / `radius` 叠到已有 SliderTheme 上。
SliderThemeData styledSliderTheme(BuildContext context, ComponentStyle style, SliderThemeData base) {
  final t = Tok.of(context);
  final accent = style.accent ?? base.activeTrackColor ?? t.accent;
  return base.copyWith(
    activeTrackColor: accent,
    inactiveTrackColor: style.bg ?? base.inactiveTrackColor,
    thumbColor: style.accent ?? base.thumbColor,
    overlayColor: accent.withValues(alpha: .14),
    thumbShape: isZeroRadius(style.radius) ? const SquareSliderThumbShape() : base.thumbShape,
  );
}

/// 统一样式的确认框。没样式时就是原来的 [AlertDialog]，一像素不变。
class AppDialog extends StatelessWidget {
  const AppDialog({super.key, this.title, this.content, required this.actions});
  final Widget? title;
  final Widget? content;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    return StyleBuilder(
      component: StyleComponent.dialog,
      builder: (context, style) {
        if (style == null) {
          return AlertDialog(
            backgroundColor: t.card,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(t.cardCorner)),
            title: title,
            content: content,
            actions: actions,
          );
        }
        final radius = style.radius ?? BorderRadius.circular(t.cardCorner);
        final border = style.hasBorder ? style.border : null;
        Widget body = Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (title != null)
              Padding(
                padding: EdgeInsets.fromLTRB(24, 24, 24, content == null ? 8 : 16),
                child: DefaultTextStyle.merge(
                  style: t.dialogTitleStyle.merge(style.font).copyWith(color: style.fg ?? t.label),
                  child: title!,
                ),
              ),
            if (content != null)
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * .55),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
                  child: DefaultTextStyle.merge(
                    style: t.rowSubtitleStyle.merge(style.font),
                    child: content!,
                  ),
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
              child: Align(
                alignment: Alignment.centerRight,
                child: Wrap(alignment: WrapAlignment.end, spacing: 8, runSpacing: 4, children: actions),
              ),
            ),
          ],
        );
        if (style.textStyle case final ts?) body = DefaultTextStyle.merge(style: ts, child: body);
        if (style.fg case final fg?) body = IconTheme.merge(data: IconThemeData(color: fg), child: body);
        Widget panel = Container(
          decoration: BoxDecoration(
            color: style.bg ?? t.card,
            image: style.image,
            borderRadius: radius,
            border: border,
            boxShadow: style.hasShadow ? style.shadow : null,
          ),
          child: body,
        );
        panel = applyComponentBlur(child: panel, blur: style.blur, borderRadius: radius);
        return Dialog(
          backgroundColor: Colors.transparent,
          elevation: 0,
          insetPadding: const EdgeInsets.symmetric(horizontal: 40, vertical: 24),
          child: ConstrainedBox(constraints: const BoxConstraints(minWidth: 280), child: panel),
        );
      },
    );
  }
}

/// 轻提示，可带「撤销」。不用弹窗，不打断。
OverlayEntry? _toastEntry;
Timer? _toastTimer;

void showToast(
  BuildContext context,
  String text, {
  String? action,
  VoidCallback? onAction,
  VoidCallback? onExpire,
  String? secondaryAction,
  VoidCallback? onSecondaryAction,
  double bottom = 120,
}) {
  _toastTimer?.cancel();
  _toastEntry?.remove();
  _toastEntry = null;
  final overlay = Overlay.of(context, rootOverlay: true);
  final t = Tok.of(context);
  final duration = Duration(milliseconds: action == null && secondaryAction == null ? 2200 : 4000);
  // A newer toast can replace this one without changing its undo deadline.
  final expire = onExpire == null ? null : Timer(duration, onExpire);
  late OverlayEntry entry;
  void close() {
    if (_toastEntry == entry) {
      _toastTimer?.cancel();
      _toastTimer = null;
      entry.remove();
      _toastEntry = null;
    }
  }

  entry = OverlayEntry(
    builder: (ctx) => Positioned(
      left: 0,
      right: 0,
      bottom: bottom + MediaQuery.of(ctx).viewInsets.bottom + MediaQuery.of(ctx).padding.bottom,
      child: Center(
        child: TweenAnimationBuilder<double>(
          tween: Tween(begin: 0, end: 1),
          duration: t.motion ? const Duration(milliseconds: 260) : Duration.zero,
          curve: Curves.easeOutBack,
          builder: (_, v, child) => Opacity(
            opacity: v.clamp(0, 1),
            child: Transform.translate(offset: Offset(0, 12 * (1 - v)), child: child),
          ),
          child: TextFieldTapRegion(
            child: Material(
              color: Colors.transparent,
              child: StyleBuilder(
                component: StyleComponent.toast,
                builder: (context, style) {
                  final radius = style?.radius ?? BorderRadius.circular(t.cardCorner);
                  final fg = style?.fg;
                  Widget row = Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          text,
                          style: TextStyle(color: fg ?? Tok.white, fontSize: Tok.actionSize),
                        ),
                      ),
                      for (final (label, callback) in [(action, onAction), (secondaryAction, onSecondaryAction)])
                        if (label != null) ...[
                          const SizedBox(width: 6),
                          Pressable(
                            onTap: () {
                              close();
                              expire?.cancel();
                              callback?.call();
                            },
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
                              child: Text(
                                label,
                                style: TextStyle(
                                  color: fg ?? Tok.toastAction,
                                  fontSize: Tok.actionSize,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                          ),
                        ],
                    ],
                  );
                  if (style?.textStyle case final ts?) row = DefaultTextStyle.merge(style: ts, child: row);
                  if (fg != null) row = IconTheme.merge(data: IconThemeData(color: fg), child: row);
                  Widget box = Container(
                    margin: const EdgeInsets.symmetric(horizontal: 20),
                    padding: style?.padding ??
                        EdgeInsets.fromLTRB(
                          Tok.roundedInset(t.cardCorner),
                          12,
                          Tok.roundedInset(t.cardCorner) - (action == null && secondaryAction == null ? 0 : 10),
                          12,
                        ),
                    decoration: BoxDecoration(
                      color: style?.bg ?? t.toastColor,
                      borderRadius: radius,
                      border: style != null && style.hasBorder ? style.border : null,
                      boxShadow: style != null && style.hasShadow ? style.shadow : t.floatingShadow,
                      image: style?.image,
                    ),
                    child: row,
                  );
                  box = applyComponentBlur(child: box, blur: style?.blur, borderRadius: radius);
                  return box;
                },
              ),
            ),
          ),
        ),
      ),
    ),
  );
  _toastEntry = entry;
  overlay.insert(entry);
  _toastTimer = Timer(duration, close);
}

/// 危险操作：第一次点变红「再点一次…」，2.6 秒内再点才执行。
class ArmButton extends StatefulWidget {
  const ArmButton({super.key, required this.label, required this.armedLabel, required this.onConfirm, this.icon})
    : rowBuilder = null;

  const ArmButton.row({
    super.key,
    required this.label,
    required this.armedLabel,
    required this.onConfirm,
    required this.rowBuilder,
  }) : icon = null;

  final String label, armedLabel;
  final IconData? icon;
  final VoidCallback onConfirm;
  final Widget Function(String label, VoidCallback onTap)? rowBuilder;

  @override
  State<ArmButton> createState() => _ArmButtonState();
}

class _ArmButtonState extends State<ArmButton> {
  bool _armed = false;
  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final label = _armed ? widget.armedLabel : widget.label;
    void tap() {
      if (_armed) {
        _timer?.cancel();
        setState(() => _armed = false);
        widget.onConfirm();
        return;
      }
      HapticFeedback.mediumImpact();
      setState(() => _armed = true);
      _timer = Timer(const Duration(milliseconds: 2600), () {
        if (mounted) setState(() => _armed = false);
      });
    }

    if (widget.rowBuilder case final rowBuilder?) return rowBuilder(label, tap);
    return Pressable(
      onTap: tap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.symmetric(vertical: 12),
        decoration: BoxDecoration(
          color: _armed ? t.seal.withValues(alpha: .12) : Colors.transparent,
          borderRadius: BorderRadius.circular(t.controlCorner),
        ),
        child: Row(
          children: [
            if (widget.icon != null) ...[
              Icon(widget.icon, size: Tok.rowIconSize, color: t.seal),
              const SizedBox(width: Tok.rowIconGap),
            ],
            Text(
              label,
              style: TextStyle(color: t.seal, fontSize: Tok.actionSize, fontWeight: FontWeight.w500),
            ),
          ],
        ),
      ),
    );
  }
}
