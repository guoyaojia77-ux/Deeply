import 'package:material_ui/material_ui.dart';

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
    return Opacity(
      opacity: enabled ? 1 : .35,
      child: IgnorePointer(
        ignoring: !enabled,
        child: Container(
          height: height,
          padding: const EdgeInsets.all(4),
          decoration: BoxDecoration(color: t.fill, borderRadius: BorderRadius.circular(t.controlCorner)),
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
                        decoration: BoxDecoration(
                          color: t.dark ? t.label2.withValues(alpha: .35) : t.card,
                          borderRadius: BorderRadius.circular(t.controlCorner),
                        ),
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
                                  color: v == value ? t.label : t.label2,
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
  }
}
