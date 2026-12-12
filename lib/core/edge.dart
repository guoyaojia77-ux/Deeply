import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

/// 可检测是否已销毁的坐标通知器，避免帧后回调在容器销毁后继续写值。
class EdgeNotifier extends ValueNotifier<double?> {
  EdgeNotifier(super.value);

  bool _disposed = false;
  bool get isDisposed => _disposed;

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

/// 输入框上沿在屏幕上的 y 坐标（宠物趴在这条线上）。输入框不在时为 null。
final composerTopProvider = Provider<ValueNotifier<double?>>((ref) {
  final n = EdgeNotifier(null);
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
  RenderEdge(this._notifier);
  ValueNotifier<double?> _notifier;
  ValueNotifier<double?> get notifier => _notifier;
  set notifier(ValueNotifier<double?> value) {
    if (identical(_notifier, value)) return;
    _notifier = value;
    _reportVersion++;
  }

  int _reportVersion = 0;

  bool _isDisposed(ValueNotifier<double?> target) => target is EdgeNotifier && target.isDisposed;

  void _report(double? y) {
    final target = _notifier;
    if (_isDisposed(target) || target.value == y) return;
    final version = ++_reportVersion;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (version != _reportVersion || _isDisposed(target)) return;
      if (target.value == y) return;
      target.value = y;
    });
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
