import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

/// 输入框上沿在屏幕上的 y 坐标（宠物趴在这条线上）。输入框不在时为 null。
final composerTopProvider = Provider<ValueNotifier<double?>>((ref) {
  final n = ValueNotifier<double?>(null);
  ref.onDispose(n.dispose);
  return n;
});

/// 包住一个控件，每次绘制时把它顶边的屏幕坐标报给 [notifier]（跟着展开、收起动画实时变）。
class EdgeReporter extends SingleChildRenderObjectWidget {
  const EdgeReporter({super.key, required this.notifier, super.child});
  final ValueNotifier<double?> notifier;

  @override
  RenderObject createRenderObject(BuildContext context) => RenderEdge(notifier);

  @override
  void updateRenderObject(BuildContext context, RenderEdge renderObject) => renderObject.notifier = notifier;
}

class RenderEdge extends RenderProxyBox {
  RenderEdge(this.notifier);
  ValueNotifier<double?> notifier;

  void _report(double? y) {
    if (notifier.value == y) return;
    SchedulerBinding.instance.addPostFrameCallback((_) => notifier.value = y);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    super.paint(context, offset);
    _report(localToGlobal(Offset.zero).dy);
  }

  @override
  void detach() {
    _report(null);
    super.detach();
  }
}
