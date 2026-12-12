import 'package:material_ui/material_ui.dart';

import '../kernel/slots.dart';
import 'tokens.dart';
import 'widgets.dart';

/// 分段选择（苹果式滑块）。
class Seg<T> extends StatelessWidget {
  const Seg({
    super.key,
    required this.items,
    required this.value,
    required this.onChanged,
    this.enabled = true,
    this.height = 36,
  });
  final List<(T, String)> items;
  final T? value;
  final ValueChanged<T> onChanged;
  final bool enabled;
  final double height;

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final idx = items.indexWhere((e) => e.$1 == value);
    return StyleBuilder(
      component: StyleComponent.segmented,
      builder: (context, style) {
        final radius = style?.radius ?? BorderRadius.circular(t.controlCorner);
        final bg = style?.bg ?? t.fill;
        final border = style != null && style.hasBorder ? style.border : null;
        final selectedBg = style?.accent ?? (t.dark ? t.label2.withValues(alpha: .35) : t.card);
        final selectedFg = style?.fg ?? t.label;
        final unselectedFg = style?.fg ?? t.label2;
        Widget body = Opacity(
          opacity: enabled ? 1 : .35,
          child: IgnorePointer(
            ignoring: !enabled,
            child: Container(
              height: height,
              padding: const EdgeInsets.all(4),
              decoration: BoxDecoration(
                color: bg,
                borderRadius: radius,
                border: border,
                boxShadow: style != null && style.hasShadow ? style.shadow : null,
                image: style?.image,
              ),
              child: LayoutBuilder(
                builder: (context, c) {
                  final w = c.maxWidth / items.length;
                  return Stack(
                    children: [
                      if (idx >= 0)
                        AnimatedPositioned(
                          duration: t.motion ? const Duration(milliseconds: 280) : Duration.zero,
                          curve: Curves.easeOutCubic,
                          left: w * idx,
                          top: 0,
                          bottom: 0,
                          width: w,
                          child: Container(
                            decoration: BoxDecoration(color: selectedBg, borderRadius: radius),
                          ),
                        ),
                      Row(
                        children: [
                          for (final (v, label) in items)
                            Expanded(
                              child: Pressable(
                                onTap: () => onChanged(v),
                                child: Center(
                                  child: Text(
                                    label,
                                    style: TextStyle(
                                      fontSize: Tok.captionSize,
                                      color: v == value ? selectedFg : unselectedFg,
                                      fontWeight: v == value ? FontWeight.w500 : FontWeight.w400,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        );
        if (style?.textStyle case final ts?) body = DefaultTextStyle.merge(style: ts, child: body);
        if (style?.fg case final fg?) body = IconTheme.merge(data: IconThemeData(color: fg), child: body);
        return body;
      },
    );
  }
}
