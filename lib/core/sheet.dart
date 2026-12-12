import 'package:material_ui/material_ui.dart';

import '../kernel/slots.dart';
import 'appearance.dart';
import 'page_backdrop.dart';
import 'settings.dart';
import 'surface.dart';
import 'tokens.dart';
import 'widgets.dart';

/// 底部卡片页的统一外壳：圆角、小把手、可拖动。
Future<T?> showAppSheet<T>(
  BuildContext context,
  Widget Function(BuildContext, ScrollController) body, {
  double size = .9,
  bool avoidKeyboard = false,
  bool dismissible = true,
}) => showModalBottomSheet<T>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  isDismissible: dismissible,
  enableDrag: dismissible,
  backgroundColor: Colors.transparent,
  sheetAnimationStyle: Tok.of(context).motion ? null : AnimationStyle.noAnimation,
  builder: (ctx) {
    final keyboard = avoidKeyboard ? MediaQuery.viewInsetsOf(ctx).bottom : 0.0;
    final sheet = DraggableScrollableSheet(
      initialChildSize: keyboard > 0 ? .9 : size,
      maxChildSize: .95,
      minChildSize: .4,
      shouldCloseOnMinExtent: dismissible,
      expand: false,
      builder: (ctx, scroll) => SheetSurface(child: body(ctx, scroll)),
    );
    return avoidKeyboard ? Padding(padding: EdgeInsets.only(bottom: keyboard), child: sheet) : sheet;
  },
);

class SheetSurface extends StatelessWidget {
  const SheetSurface({super.key, required this.child, this.inset = false, this.backdrop = false});
  final Widget child;
  final bool inset, backdrop;

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    return StyleBuilder(
      component: StyleComponent.sheet,
      builder: (context, style) {
        final radius = style?.radius ?? (inset ? BorderRadius.circular(t.cardCorner) : t.cardTopCorners);
        final bg = style?.bg ?? (t.finish == Finish.plain ? (inset ? t.card : t.bg) : null);
        final border = style != null && style.hasBorder ? style.border : (inset ? finishBorder(t) : null);
        final shadow = style != null && style.hasShadow
            ? style.shadow
            : (t.finish == Finish.plain && t.lightStrength == 0 ? t.floatingShadow : null);
        Widget content = child;
        if (style?.padding case final pad?) content = Padding(padding: pad, child: content);
        if (style?.textStyle case final ts?) content = DefaultTextStyle.merge(style: ts, child: content);
        Widget surface = DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: radius,
            color: bg,
            border: border,
          ),
          child: backdrop ? PageBackdrop(tokens: t, overlay: t.finish != Finish.plain, child: content) : content,
        );
        surface = applyComponentBlur(child: surface, blur: style?.blur, borderRadius: radius);
        return DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: radius,
            boxShadow: shadow,
          ),
          child: FinishBox(
            borderRadius: radius,
            child: ClipRRect(
              borderRadius: radius,
              child: surface,
            ),
          ),
        );
      },
    );
  }
}

/// 弹出菜单的面板：有 `menu` 样式时换底/描边/圆角/阴影，没有就还是原来的 [SheetSurface]。
class MenuSurface extends StatelessWidget {
  const MenuSurface({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    return StyleBuilder(
      component: StyleComponent.menu,
      builder: (context, style) {
        if (style == null) return SheetSurface(inset: true, child: child);
        final radius = style.radius ?? BorderRadius.circular(t.cardCorner);
        Widget content = child;
        if (style.padding case final pad?) content = Padding(padding: pad, child: content);
        if (style.textStyle case final ts?) content = DefaultTextStyle.merge(style: ts, child: content);
        if (style.fg case final fg?) {
          content = IconTheme.merge(data: IconThemeData(color: fg), child: content);
          content = ComponentFg(color: fg, child: content);
        }
        Widget panel = Container(
          decoration: BoxDecoration(
            color: style.bg ?? t.card,
            image: style.image,
            borderRadius: radius,
            border: style.hasBorder ? style.border : null,
            boxShadow: style.hasShadow ? style.shadow : null,
          ),
          child: content,
        );
        panel = applyComponentBlur(child: panel, blur: style.blur, borderRadius: radius);
        return panel;
      },
    );
  }
}

/// 卡片页顶部：把手 + 标题 + 右侧按钮。
class SheetHeader extends StatelessWidget {
  const SheetHeader({
    super.key,
    required this.title,
    this.trailing = const [],
    this.showHandle = true,
    this.horizontalPadding = Tok.pageInset,
  });
  final String title;
  final List<Widget> trailing;
  final bool showHandle;
  final double horizontalPadding;

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    return Column(
      children: [
        if (showHandle) const SheetHandle(),
        Padding(
          padding: EdgeInsets.fromLTRB(horizontalPadding, showHandle ? 16 : 4, horizontalPadding, 12),
          child: Row(
            children: [
              Expanded(child: Text(title, style: t.pageTitleStyle)),
              ...trailing,
            ],
          ),
        ),
      ],
    );
  }
}

class SheetHandle extends StatelessWidget {
  const SheetHandle({super.key});

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 12),
    child: Center(
      child: Container(
        width: 36,
        height: 5,
        decoration: BoxDecoration(color: Tok.of(context).label3, borderRadius: BorderRadius.circular(Tok.chipRadius)),
      ),
    ),
  );
}

/// 分组：小标题 + 白卡片 + 脚注。
class SheetSection extends StatelessWidget {
  const SheetSection({
    super.key,
    this.title,
    required this.children,
    this.foot,
    this.padding = Tok.rowInset,
    this.flat = false,
  });
  final String? title;
  final List<Widget> children;
  final String? foot;
  final double padding;
  final bool flat;

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    Widget buildCard(ComponentStyle? style) {
      final radius = style?.radius ?? BorderRadius.circular(t.cardCorner);
      final bg = style?.bg ?? t.card;
      final border = style != null && style.hasBorder
          ? style.border
          : (t.lightStrength == 0 ? Border.all(color: t.sep, width: .5) : null);
      final pad = style?.padding ?? EdgeInsets.all(padding);
      final shadow = style != null && style.hasShadow ? style.shadow : null;
      Widget inner = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children);
      if (style?.textStyle case final ts?) inner = DefaultTextStyle.merge(style: ts, child: inner);
      if (style?.fg case final fg?) {
        inner = IconTheme.merge(data: IconThemeData(color: fg), child: inner);
        inner = ComponentFg(color: fg, child: inner);
      }
      Widget box = Container(
        padding: pad,
        decoration: BoxDecoration(
          color: bg,
          borderRadius: radius,
          border: border,
          boxShadow: shadow,
          image: style?.image,
        ),
        child: inner,
      );
      box = applyComponentBlur(child: box, blur: style?.blur, borderRadius: radius);
      return FinishBox(
        borderRadius: radius,
        opaque: true,
        control: FinishControl.chip,
        child: box,
      );
    }

    return Padding(
      padding: EdgeInsets.only(bottom: flat ? 8 : 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (title != null)
            Padding(
              padding: const EdgeInsets.only(left: 4, bottom: 8),
              child: Text(title!, style: t.pageSectionStyle),
            ),
          if (flat)
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children)
          else
            StyleBuilder(
              component: StyleComponent.section,
              builder: (context, sectionStyle) {
                if (sectionStyle != null) return buildCard(sectionStyle);
                // 兼容旧主题：没有 section 样式时仍读 card 样式（原来设置页分组卡就是这么接的）。
                return StyleBuilder(
                  component: StyleComponent.card,
                  builder: (context, cardStyle) => buildCard(cardStyle),
                );
              },
            ),
          if (foot != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
              child: Text(
                foot!,
                style: TextStyle(fontSize: Tok.captionSize, color: t.label2, height: 1.5),
              ),
            ),
        ],
      ),
    );
  }
}

class SheetListRow extends StatelessWidget {
  const SheetListRow({
    super.key,
    required this.title,
    this.icon,
    this.leading,
    this.subtitle,
    this.value,
    this.trailing,
    this.onTap,
    this.onLongPress,
    this.selected = false,
    this.selectionPill = false,
    this.chevron = true,
    this.danger = false,
    this.enabled = true,
    this.horizontalPadding = Tok.rowInset,
    this.indent = 0,
  });
  final String title;
  final IconData? icon;
  final Widget? leading;
  final String? subtitle, value;
  final Widget? trailing;
  final VoidCallback? onTap, onLongPress;
  final bool selected, selectionPill, chevron, danger, enabled;
  final double horizontalPadding, indent;

  @override
  Widget build(BuildContext context) {
    return StyleBuilder(
      component: StyleComponent.listRow,
      builder: (context, style) {
        final t = Tok.of(context);
        // 外层（抽屉 / 菜单）给了 fg 时，没有自己样式的列表行也跟着变色。
        final fg = style?.fg ?? ComponentFg.of(context);
        final titleColor = danger ? t.seal : (enabled ? (fg ?? t.label) : t.label3);
        final iconColor = danger ? t.seal : (enabled ? (fg ?? t.label2) : t.label3);
        final firstLineHeight = MediaQuery.textScalerOf(context).scale(Tok.bodySize) * Tok.rowTitleHeight;
        final row = Padding(
          padding: style?.padding ??
              EdgeInsets.fromLTRB(horizontalPadding + indent, 12, horizontalPadding, 12),
          child: LayoutBuilder(
            builder: (context, box) => Row(
              crossAxisAlignment: subtitle == null ? CrossAxisAlignment.center : CrossAxisAlignment.start,
              children: [
                if (icon != null || leading != null) ...[
                  ConstrainedBox(
                    constraints: BoxConstraints(minWidth: Tok.rowIconSize, minHeight: firstLineHeight),
                    child: Center(
                      widthFactor: 1,
                      heightFactor: 1,
                      child: leading ?? Icon(icon, size: Tok.rowIconSize, color: iconColor),
                    ),
                  ),
                  const SizedBox(width: Tok.rowIconGap),
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: t.rowTitleStyle.copyWith(color: titleColor),
                      ),
                      if (subtitle != null)
                        Text(
                          subtitle!,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: enabled
                              ? t.rowSubtitleStyle.copyWith(color: fg)
                              : t.rowSubtitleStyle.copyWith(color: t.label3),
                        ),
                    ],
                  ),
                ),
                if (value != null)
                  ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: box.maxWidth * .65),
                    child: Padding(
                      padding: const EdgeInsets.only(left: 8),
                      child: Text(
                        value!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.end,
                        style: t.rowValueStyle.copyWith(color: fg),
                      ),
                    ),
                  ),
                if (trailing != null)
                  trailing!
                else if (selected && selectionPill)
                  Container(
                    margin: const EdgeInsets.only(left: 8),
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: t.fill2,
                      borderRadius: BorderRadius.circular(Tok.chipRadius),
                    ),
                    child: Icon(Icons.check_rounded, size: Tok.smallIconSize, color: t.accent),
                  )
                else if (selected)
                  Icon(Icons.check_rounded, size: Tok.rowIconSize, color: t.accent)
                else if (onTap != null && chevron)
                  Icon(Icons.chevron_right_rounded, size: Tok.rowIconSize, color: t.label3),
              ],
            ),
          ),
        );
        Widget body = row;
        if (style != null) {
          body = Container(
            decoration: BoxDecoration(
              color: style.bg,
              image: style.image,
              borderRadius: style.radius,
              border: style.hasBorder ? style.border : null,
              boxShadow: style.hasShadow ? style.shadow : null,
            ),
            child: body,
          );
          if (style.textStyle case final ts?) body = DefaultTextStyle.merge(style: ts, child: body);
          if (style.fg case final fg?) {
            body = IconTheme.merge(data: IconThemeData(color: fg), child: body);
            body = ComponentFg(color: fg, child: body);
          }
          body = applyComponentBlur(child: body, blur: style.blur, borderRadius: style.radius);
        }
        return onTap == null && onLongPress == null ? body : Pressable(onTap: onTap, onLongPress: onLongPress, child: body);
      },
    );
  }
}

/// 输入框的统一样式。
InputDecoration fieldDeco(BuildContext context, String hint) {
  final t = Tok.of(context);
  return InputDecoration(
    hintText: hint,
    hintStyle: TextStyle(color: t.label3),
    filled: true,
    fillColor: t.fill2,
    isDense: true,
    contentPadding: EdgeInsets.symmetric(horizontal: Tok.roundedInset(t.controlCorner), vertical: 12),
    border: OutlineInputBorder(
      borderRadius: BorderRadius.all(Radius.circular(t.controlCorner)),
      borderSide: BorderSide.none,
    ),
  );
}

/// 带标题的输入框。
class LabeledField extends StatelessWidget {
  const LabeledField({
    super.key,
    required this.label,
    required this.controller,
    this.hint = '',
    this.minLines = 1,
    this.maxLines = 1,
    this.note,
  });
  final String label, hint;
  final String? note;
  final TextEditingController controller;
  final int minLines, maxLines;

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Text(
              label,
              style: TextStyle(fontSize: Tok.actionSize, color: t.label, fontWeight: FontWeight.w500),
            ),
          ),
          TextField(
            controller: controller,
            minLines: minLines,
            maxLines: maxLines,
            style: t.fieldStyle.copyWith(height: 1.5),
            decoration: fieldDeco(context, hint),
          ),
          if (note != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                note!,
                style: TextStyle(fontSize: Tok.captionSize, color: t.label2, height: 1.4),
              ),
            ),
        ],
      ),
    );
  }
}
