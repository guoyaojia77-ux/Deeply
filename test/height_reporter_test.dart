import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pocket_tavern/core/edge.dart';

void main() {
  testWidgets('HeightReporter：子树自己变高（外层不重建）也会报新高度，离开时报 0', (tester) async {
    final height = ValueNotifier<double>(0);
    final inner = ValueNotifier<double>(20);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Align(
          alignment: Alignment.topCenter,
          child: HeightReporter(
            notifier: height,
            child: ValueListenableBuilder<double>(
              valueListenable: inner,
              builder: (_, h, _) => SizedBox(width: 10, height: h),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(height.value, 20);
    inner.value = 64; // 好比插件异步加载完、横幅变高
    await tester.pump();
    await tester.pump();
    expect(height.value, 64);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(height.value, 0);
  });
}
