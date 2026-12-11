import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

class LightMotion extends StatefulWidget {
  const LightMotion({super.key, required this.enabled, required this.child});
  final bool enabled;
  final Widget child;

  static LightMotionState? of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<_LightScope>()?.state;

  @override
  State<LightMotion> createState() => LightMotionState();
}

class LightMotionState extends State<LightMotion> {
  static const _channel = EventChannel('deeply/light_motion');
  final tilt = ValueNotifier(0.0);
  final phase = ValueNotifier(0.0);
  StreamSubscription<dynamic>? _sensor;
  late final AppLifecycleListener _lifecycle;
  Timer? _ambient;
  final _ambientClock = Stopwatch();
  bool _saving = true;
  bool _foreground = true;
  bool _reduceMotion = false;

  bool get _enabled => widget.enabled && _foreground && !_reduceMotion;
  bool get active => _enabled && !_saving;

  @override
  void initState() {
    super.initState();
    final initialState = WidgetsBinding.instance.lifecycleState;
    _foreground = initialState == null || initialState == AppLifecycleState.resumed;
    _lifecycle = AppLifecycleListener(
      onStateChange: (state) {
        _foreground = state == AppLifecycleState.resumed;
        _sync();
      },
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = MediaQuery.disableAnimationsOf(context);
    _sync();
  }

  @override
  void didUpdateWidget(LightMotion oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.enabled != oldWidget.enabled) _sync();
  }

  void _sync() {
    if (!_enabled) {
      unawaited(_sensor?.cancel());
      _sensor = null;
      _saving = true;
      tilt.value = 0;
    } else if (defaultTargetPlatform != TargetPlatform.android) {
      _saving = false;
    } else {
      _sensor ??= _channel.receiveBroadcastStream().listen(
        (event) {
          if (event is bool) {
            _saving = event;
            if (_saving) tilt.value = 0;
            _syncAmbient();
          } else if (active && event is num && event.isFinite) {
            final target = event.toDouble().clamp(-1, 1) * pi / 12;
            final next = tilt.value + (target - tilt.value) * .18;
            if ((next - tilt.value).abs() > .0006) tilt.value = next;
          }
        },
        onError: (Object _) {
          _saving = true;
          tilt.value = 0;
          _syncAmbient();
        },
      );
    }
    _syncAmbient();
  }

  void _syncAmbient() {
    if (active) {
      _ambientClock.start();
      // 光团一圈要一分钟，降低重绘频率也能保持缓慢移动。
      _ambient ??= Timer.periodic(const Duration(milliseconds: 80), (_) {
        phase.value = (_ambientClock.elapsedMilliseconds % 60000) / 60000;
      });
    } else {
      _ambient?.cancel();
      _ambient = null;
      _ambientClock.stop();
    }
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    unawaited(_sensor?.cancel());
    _ambient?.cancel();
    tilt.dispose();
    phase.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _LightScope(state: this, child: widget.child);
}

class _LightScope extends InheritedWidget {
  const _LightScope({required this.state, required super.child});
  final LightMotionState state;

  @override
  bool updateShouldNotify(_LightScope oldWidget) => state != oldWidget.state;
}
