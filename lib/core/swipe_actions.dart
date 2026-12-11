import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'tokens.dart';

/// 行上的一个滑出按钮。
class SwipeAction {
  const SwipeAction({required this.icon, required this.label, required this.color, required this.onTap});
  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;
}

/// 学 iOS 列表：往左或往右滑一下，露出几个按钮；再滑回去、点按钮或点行本身就收起。
/// 默认两个方向露出同一组按钮，也可限制为单个方向。
class SwipeActions extends StatefulWidget {
  const SwipeActions({
    super.key,
    required this.actions,
    required this.child,
    this.buttonWidth = 74,
    this.leftOnly = false,
    this.rightOnly = false,
    this.backgroundColor,
  }) : assert(!leftOnly || !rightOnly);
  final List<SwipeAction> actions;
  final Widget child;
  final double buttonWidth;
  final bool leftOnly;
  final bool rightOnly;
  final Color? backgroundColor;

  @override
  State<SwipeActions> createState() => _SwipeActionsState();
}

class _SwipeActionsState extends State<SwipeActions> with SingleTickerProviderStateMixin {
  late final _c = AnimationController.unbounded(vsync: this);
  double get _max => widget.buttonWidth * widget.actions.length;
  bool _opened = false;

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  void _snap(double target) {
    if ((widget.leftOnly && target > 0) || (widget.rightOnly && target < 0)) target = 0;
    final open = target != 0;
    if (open && !_opened) HapticFeedback.selectionClick();
    _opened = open;
    _c.animateTo(target, duration: const Duration(milliseconds: 220), curve: Curves.easeOutCubic);
  }

  void _close() => _snap(0);

  void _end(DragEndDetails d) {
    final v = d.primaryVelocity ?? 0;
    final x = _c.value;
    if (v.abs() > 500) {
      // 快速甩：往哪边甩就往哪边开；甩回中间就关
      final dir = v.sign;
      _snap(x == 0 || x.sign == dir ? dir * _max : 0);
    } else {
      _snap(x.abs() > _max * .4 ? x.sign * _max : 0);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onHorizontalDragUpdate: (d) => _c.value = (_c.value + d.delta.dx).clamp(
        widget.rightOnly ? 0.0 : -_max * 1.15,
        widget.leftOnly ? 0.0 : _max * 1.15,
      ),
      onHorizontalDragEnd: _end,
      child: AnimatedBuilder(
        animation: _c,
        builder: (context, child) {
          final x = _c.value;
          final buttons = Row(
            mainAxisAlignment: x > 0 ? MainAxisAlignment.start : MainAxisAlignment.end,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final a in widget.actions)
                GestureDetector(
                  onTap: () {
                    _close();
                    a.onTap();
                  },
                  child: Container(
                    width: x.abs() / widget.actions.length,
                    color: a.color,
                    alignment: Alignment.center,
                    child: x.abs() < 30
                        ? null
                        : FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(a.icon, color: Tok.white, size: 20),
                                const SizedBox(height: 3),
                                Text(
                                  a.label,
                                  style: const TextStyle(color: Tok.white, fontSize: Tok.captionSize),
                                ),
                              ],
                            ),
                          ),
                  ),
                ),
            ],
          );
          return Stack(
            children: [
              Positioned.fill(
                child: ColoredBox(color: widget.backgroundColor ?? t.card, child: buttons),
              ),
              Transform.translate(
                offset: Offset(x, 0),
                child: _opened || x != 0
                    // 打开时点行本身只收起，不触发行的点击
                    ? GestureDetector(
                        onTap: _close,
                        child: AbsorbPointer(child: child),
                      )
                    : child,
              ),
            ],
          );
        },
        child: widget.child,
      ),
    );
  }
}
