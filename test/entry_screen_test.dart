// 新用户入口：不强制选；两个选项并排同分量；用自己的 API 进教程，教程右上角能跳过。
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pocket_tavern/auth/entry_screen.dart';
import 'package:pocket_tavern/core/settings.dart';
import 'package:pocket_tavern/core/tokens.dart';
import 'package:pocket_tavern/onboarding/onboarding.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<ProviderContainer> _pump(WidgetTester tester) async {
  tester.view.physicalSize = const Size(780, 1688);
  tester.view.devicePixelRatio = 2;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  SharedPreferences.setMockInitialValues({'motion': false});
  final prefs = await SharedPreferences.getInstance();
  final c = ProviderContainer(overrides: [prefsProvider.overrideWithValue(prefs)]);
  addTearDown(c.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: c,
      child: MaterialApp(theme: buildTheme(Tok.light, 16), home: const EntryScreen()),
    ),
  );
  await tester.pumpAndSettle();
  return c;
}

void main() {
  testWidgets('两个选项并排、一样大', (tester) async {
    await _pump(tester);
    final site = tester.getRect(find.widgetWithText(EntryOption, '用本站站点'));
    final own = tester.getRect(find.widgetWithText(EntryOption, '用自己的 API'));
    expect(site.top, own.top);
    expect(site.size, own.size);
    expect(site.right, lessThan(own.left));
  });

  testWidgets('右上角跳过：不选也能进聊天', (tester) async {
    final c = await _pump(tester);
    await tester.tap(find.text('跳过'));
    await tester.pumpAndSettle();
    expect(c.read(settingsProvider).guestMode, isTrue);
  });

  testWidgets('用自己的 API：进拿钥匙教程，教程每一页右上角都能跳过', (tester) async {
    final c = await _pump(tester);
    await tester.tap(find.text('用自己的 API'));
    await tester.pumpAndSettle();
    expect(find.byType(Onboarding), findsOneWidget);
    // 翻到最后一页（粘贴钥匙）也还有跳过
    for (var i = 0; i < 4; i++) {
      await tester.fling(find.byType(PageView), const Offset(-600, 0), 2000);
      await tester.pumpAndSettle();
    }
    await tester.tap(find.text('跳过'));
    await tester.pumpAndSettle();
    expect(find.byType(Onboarding), findsNothing);
    expect(c.read(settingsProvider).guestMode, isTrue);
    expect(c.read(settingsProvider).onboarded, isTrue);
  });
}
