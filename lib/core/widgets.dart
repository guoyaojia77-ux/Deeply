import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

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
  Widget build(BuildContext context) {
    final t = Tok.of(context);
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
                      child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.compactTitleStyle),
                    ),
                    Icon(Icons.expand_more_rounded, size: Tok.rowIconSize, color: t.label2),
                    ?trailing,
                  ],
                ),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: t.sectionLabelStyle.copyWith(height: 1.2),
                ),
              ],
            ),
          ),
        ],
      ),
    );
    return FinishBox(
      radius: Tok.modelPillRadius,
      control: FinishControl.header,
      child: onTap == null ? body : Pressable(onTap: onTap, child: body),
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
  }
}

/// 紧凑的图标按钮。
class CircleBtn extends StatelessWidget {
  const CircleBtn({super.key, required this.icon, this.onTap, this.size = 40, this.filled = false, this.tooltip});
  final IconData icon;
  final VoidCallback? onTap;
  final double size;
  final bool filled;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    return Semantics(
      button: true,
      label: tooltip,
      child: Pressable(
        onTap: onTap,
        child: Container(
          width: size,
          height: size,
          decoration: BoxDecoration(shape: BoxShape.circle, color: filled ? t.accent : Colors.transparent),
          child: Icon(icon, size: size * .52, color: filled ? t.onAccent : t.label),
        ),
      ),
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
              child: Container(
                margin: const EdgeInsets.symmetric(horizontal: 20),
                padding: EdgeInsets.fromLTRB(
                  Tok.roundedInset(t.cardCorner),
                  12,
                  Tok.roundedInset(t.cardCorner) - (action == null && secondaryAction == null ? 0 : 10),
                  12,
                ),
                decoration: BoxDecoration(
                  color: t.toastColor,
                  borderRadius: BorderRadius.circular(t.cardCorner),
                  boxShadow: t.floatingShadow,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Text(
                        text,
                        style: const TextStyle(color: Tok.white, fontSize: Tok.actionSize),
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
                              style: const TextStyle(
                                color: Tok.toastAction,
                                fontSize: Tok.actionSize,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ),
                      ],
                  ],
                ),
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
