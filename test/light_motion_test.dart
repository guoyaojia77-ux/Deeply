import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pocket_tavern/core/light_motion.dart';

void main() {
  testWidgets('倾斜平滑限幅，省电时固定光源，动效关掉时撤销监听', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    const channel = EventChannel('deeply/light_motion');
    var cancels = 0;
    late MockStreamHandlerEventSink sink;
    late LightMotionState motion;
    tester.binding.defaultBinaryMessenger.setMockStreamHandler(
      channel,
      MockStreamHandler.inline(
        onListen: (_, events) {
          sink = events;
        },
        onCancel: (_) {
          cancels++;
        },
      ),
    );
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockStreamHandler(channel, null));

    Widget app({required bool enabled}) => MaterialApp(
      home: LightMotion(
        enabled: enabled,
        child: Builder(
          builder: (context) {
            motion = LightMotion.of(context)!;
            return const SizedBox();
          },
        ),
      ),
    );
    await tester.pumpWidget(app(enabled: true));
    expect(motion.active, isFalse);
    sink.success(false);
    sink.success(5.0);
    await tester.pump();
    expect(motion.active, isTrue);
    expect(motion.tilt.value, closeTo(pi / 12 * .18, .0001));
    sink.success(true);
    await tester.pump();
    expect(motion.active, isFalse);
    expect(motion.tilt.value, 0);
    sink.success(1.0);
    await tester.pump(const Duration(milliseconds: 300));
    expect(motion.tilt.value, 0);
    await tester.pumpWidget(app(enabled: false));
    expect(cancels, 1);
  });
}
