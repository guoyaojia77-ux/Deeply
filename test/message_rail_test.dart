import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pocket_tavern/chat/chat_controller.dart';
import 'package:pocket_tavern/chat/chat_screen.dart';
import 'package:pocket_tavern/chat/jump.dart';
import 'package:pocket_tavern/chat/message_rail.dart';
import 'package:pocket_tavern/core/settings.dart';
import 'package:pocket_tavern/core/tokens.dart';
import 'package:pocket_tavern/data/chat_store.dart';
import 'package:pocket_tavern/data/models.dart';
import 'package:pocket_tavern/llm/demo_source.dart';
import 'package:pocket_tavern/llm/providers.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('刻度只对应用户消息，并能查找可见范围的边界', () {
    final messages = [
      for (final (i, role) in ['assistant', 'user', 'assistant', 'user', 'user'].indexed) Msg(id: '$i', role: role),
    ];
    final indices = userMessageIndices(messages);
    expect(indices, [1, 3, 4]);
    expect(railTickAtOrAfter(indices, 0), 0);
    expect(railTickAtOrAfter(indices, 2), 1);
    expect(railTickAtOrAfter(indices, 3), 1);
    expect(railTickAtOrAfter(indices, 5), 3);
    expect(railTickAtOrAfter([], 0), 0);
  });

  test('刻度窗口向当前位置居中，并在两端停止', () {
    expect(railWindow(0, 10, 0), (start: 0, count: 0));
    expect(railWindow(5, 10, 4), (start: 0, count: 5));
    expect(railWindow(100, 10, 3), (start: 0, count: 10));
    expect(railWindow(100, 10, 50), (start: 45, count: 10));
    expect(railWindow(100, 10, 99), (start: 90, count: 10));
  });

  test('波峰左右对称，长度随小数距离连续递减，五根处回到普通长度', () {
    for (final visible in [false, true]) {
      double width(double distance) => railTickWidth(visible: visible, distance: distance);
      expect(width(0), 28);
      for (var i = 1; i <= 20; i++) {
        final distance = i / 4;
        expect(width(-distance), closeTo(width(distance), .001));
        expect(width(distance), lessThan(width(distance - .25)));
      }
      for (final distance in [0.5, 1.0, 1.5, 4.5, 5.0]) {
        expect(width(distance - .0001), closeTo(width(distance + .0001), .002));
      }
      expect(width(5), 8);
      expect(width(8), visible ? 12 : 8);
      expect(railTickWidth(visible: visible), visible ? 12 : 8);
    }
  });

  test('预览卡片按实际高度居中，触及上下边缘时夹回可见区域', () {
    expect(railPreviewTop(80, 60, 200), 50);
    expect(railPreviewTop(80.5, 60, 200), 50.5);
    expect(railPreviewTop(10, 60, 200), 0);
    expect(railPreviewTop(190, 60, 200), 140);
    expect(railPreviewTop(10, 60, 40), 0);
  });

  test('远处消息从实测边缘估算，遇到高消息仍沿正确方向探测', () {
    const first = (index: 10, top: 1000.0, bottom: 1100.0);
    const last = (index: 13, top: 1300.0, bottom: 1400.0);
    double estimate(int target, {double pixels = 1050}) =>
        estimateMessageOffset(target: target, first: first, last: last, pixels: pixels, viewport: 400, alignment: 100);

    expect(estimate(5), 400);
    expect(estimate(20), 1900);
    expect(estimate(9), 800);
    expect(estimate(14, pixels: 1200), 1400);
    expect(messageAlignmentOffset(600, 100, 120), 176);
    expect(messageAlignmentOffset(200, 100, 120), 100);
  });

  testWidgets('滚动后可拖动刻度预览问答，松手才跳转并淡出', (tester) async {
    final messages = [
      for (var i = 0; i < 20; i++) ...[
        Msg(id: '$i', role: 'user', content: '第$i条消息'),
        if (i == 11) Msg(id: 'reply', role: 'assistant', content: '回复第一行\n回复第二行'),
      ],
    ];
    final location = ValueNotifier<RailLocation>((first: 10, last: 12, center: 11));
    final scrolling = ValueNotifier(false);
    final selected = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Tok.light, 16),
        home: Center(
          child: SizedBox(
            width: 300,
            height: 90,
            child: MessageRail(
              messages: messages,
              userIndices: userMessageIndices(messages),
              location: location,
              userScrolling: scrolling,
              onSelect: selected.add,
            ),
          ),
        ),
      ),
    );
    final origin = tester.getTopLeft(find.byType(MessageRail));
    final point = origin + const Offset(285, 49.5);

    // 没滑的时候刻度条藏着，点那里不会误触
    await tester.tapAt(point);
    await tester.pump(const Duration(milliseconds: 300));
    expect(selected, isEmpty);
    scrolling.value = true;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    final gesture = await tester.startGesture(point);
    await tester.pump();
    final fade = find.byWidgetPredicate((widget) => widget is FadeTransition && widget.child is ScaleTransition);
    expect(tester.widget<FadeTransition>(fade).opacity.value, 0);
    await tester.pump(const Duration(milliseconds: 120));
    expect(tester.widget<FadeTransition>(fade).opacity.value, 1);
    expect(selected, isEmpty);
    expect(find.text('第11条消息'), findsOneWidget);
    expect(find.text('回复第一行 回复第二行'), findsOneWidget);
    expect(tester.getSize(fade).width, closeTo(186, .001));
    await gesture.moveBy(const Offset(0, 9));
    await tester.pump();
    expect(find.text('第12条消息'), findsOneWidget);
    expect(tester.getCenter(fade).dy, closeTo(point.dy, .001));
    await tester.pump(const Duration(milliseconds: 60));
    expect(tester.getCenter(fade).dy, inExclusiveRange(point.dy, point.dy + 9));
    scrolling.value = false;
    await tester.pump(const Duration(seconds: 2));
    expect(selected, isEmpty);
    expect(find.text('回复第一行 回复第二行'), findsNothing);
    expect(tester.getCenter(fade).dy, closeTo(point.dy + 9, .001));
    await gesture.moveTo(origin + const Offset(285, 87));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(selected, isEmpty);
    expect(tester.getBottomLeft(fade).dy, closeTo(origin.dy + 90, .001));
    await gesture.up();
    await tester.pump();
    expect(selected, ['16']);
    expect(find.text('第16条消息'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 60));
    expect(tester.widget<FadeTransition>(fade).opacity.value, closeTo(.5, .001));
    await tester.pump(const Duration(milliseconds: 60));
    expect(tester.widget<FadeTransition>(fade).opacity.value, 0);
    await tester.pump(const Duration(milliseconds: 16));
    expect(find.text('第16条消息'), findsNothing);

    final cancelled = await tester.startGesture(origin + const Offset(285, 4.5));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(tester.getTopLeft(fade).dy, closeTo(origin.dy, .001));
    await cancelled.cancel();
    await tester.pump();
    expect(selected, ['16']);
    await tester.pump(const Duration(milliseconds: 1500));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tapAt(point);
    expect(selected, ['16']); // 渐隐以后不再接点按
    scrolling.value = true;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    scrolling.value = false;
    await tester.pump(const Duration(milliseconds: 1000)); // 停下后还留着一会儿
    await tester.tapAt(point);
    await tester.pump(const Duration(milliseconds: 300));
    expect(selected, ['16', '11']);
    await tester.pumpWidget(const SizedBox.shrink());
    location.dispose();
    scrolling.dispose();
  });

  testWidgets('打开对话前和布局后都能跳到未构建的消息，定位后清除搜索目标', (tester) async {
    SharedPreferences.setMockInitialValues({'petOn': false, 'motion': false});
    final prefs = await SharedPreferences.getInstance();
    final chat = Chat(
      id: 'chat',
      messages: [
        for (var i = 0; i < 100; i++)
          Msg(
            id: 'message-$i',
            role: i.isEven ? 'user' : 'assistant',
            content: i == 24 || i == 85 ? '目标$i' : '消息$i${'\n这是一段回复。' * (i % 13)}',
          ),
      ],
    );
    final providers = ProviderContainer(
      overrides: [
        prefsProvider.overrideWithValue(prefs),
        initialChatsProvider.overrideWithValue([chat]),
        modelSourceProvider.overrideWithValue(DemoSource()),
      ],
    );
    addTearDown(providers.dispose);
    providers.read(currentChatProvider.notifier).open(chat.id);
    providers.read(jumpTargetProvider.notifier).jump('message-85');
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: providers,
        child: MaterialApp(theme: buildTheme(Tok.light, 16), home: const ChatScreen()),
      ),
    );

    Future<void> expectJump(int index) async {
      for (var i = 0; i < 50 && providers.read(jumpTargetProvider) != null; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(providers.read(jumpTargetProvider), isNull);
      await tester.pump();
      final row = find.byKey(ValueKey('message-$index'));
      expect(tester.getTopLeft(row).dy, closeTo(167.6, 1));
      expect(find.descendant(of: row, matching: find.byType(MessageJumpFlash)), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 1200));
      await tester.pump();
      expect(find.byType(MessageJumpFlash), findsNothing);
    }

    await expectJump(85);
    expect(find.byKey(const ValueKey('message-24')), findsNothing);
    providers.read(jumpTargetProvider.notifier).jump('message-24');
    await expectJump(24);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
