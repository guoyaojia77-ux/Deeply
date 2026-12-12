import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pocket_tavern/chat/chat_drawer.dart';
import 'package:pocket_tavern/core/page_backdrop.dart';
import 'package:pocket_tavern/core/seg.dart';
import 'package:pocket_tavern/core/settings.dart';
import 'package:pocket_tavern/core/sheet.dart';
import 'package:pocket_tavern/core/tokens.dart';
import 'package:pocket_tavern/core/widgets.dart';
import 'package:pocket_tavern/kernel/slots.dart';
import 'package:pocket_tavern/kernel/ui_schema.dart';
import 'package:pocket_tavern/kernel/ui_sheet.dart';
import 'package:pocket_tavern/llm/key_profiles.dart';
import 'package:pocket_tavern/settings/appearance_preview.dart';
import 'package:pocket_tavern/settings/key_card.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 组件样式接线测试：每个组件都必须真读到 StyleBuilder 给的值，撤销后回到默认。

Finder _boxWithColor(Color color) => find.byWidgetPredicate((w) {
  if (w is Container) {
    final d = w.decoration;
    return d is BoxDecoration && d.color == color;
  }
  if (w is AnimatedContainer) {
    final d = w.decoration;
    return d is BoxDecoration && d.color == color;
  }
  return false;
});

BoxDecoration _boxDecoration(WidgetTester tester, Finder finder) {
  final widget = tester.widget(finder);
  if (widget is Container) return widget.decoration! as BoxDecoration;
  return (widget as AnimatedContainer).decoration! as BoxDecoration;
}

Future<void> _pump(
  WidgetTester tester,
  StyleSheet sheet,
  Widget body, {
  List<Override> overrides = const [],
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [stylesProvider.overrideWithValue(sheet), ...overrides],
      child: MaterialApp(
        theme: buildTheme(Tok.light, 16),
        home: Scaffold(body: body),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('drawer 样式接到侧边栏容器', (tester) async {
    SharedPreferences.setMockInitialValues({'motion': false});
    final prefs = await SharedPreferences.getInstance();
    final sheet = StyleSheet();
    await _pump(
      tester,
      sheet,
      const ChatDrawer(),
      overrides: [prefsProvider.overrideWithValue(prefs)],
    );
    expect(find.byType(PageBackdrop), findsOneWidget);

    const bg = Color(0xFF123456);
    final dispose = sheet.setStyle(StyleComponent.drawer, {
      'bg': '#123456',
      'fg': '#ABCDEF',
      'radius': 0,
      'border': {'width': 2, 'color': '#FF0000'},
      'shadow': {'blur': 8, 'color': '#000000'},
    }, owner: 't');
    await tester.pumpAndSettle();

    final panel = _boxWithColor(bg);
    expect(panel, findsOneWidget);
    final deco = _boxDecoration(tester, panel);
    expect(deco.borderRadius!.resolve(TextDirection.ltr).topLeft.x, 0);
    expect(deco.border!.top.width, 2);
    expect(deco.boxShadow, isNotNull);
    expect(tester.widget<Text>(find.text('新对话')).style!.color, const Color(0xFFABCDEF));
    expect(find.byType(PageBackdrop), findsNothing);

    dispose();
    await tester.pumpAndSettle();
    expect(find.byType(PageBackdrop), findsOneWidget);
    expect(_boxWithColor(bg), findsNothing);
  });

  testWidgets('section 样式接到设置分组卡片', (tester) async {
    final sheet = StyleSheet();
    await _pump(tester, sheet, const SheetSection(children: [Text('卡片内容')]));
    const bg = Color(0xFF224466);
    final dispose = sheet.setStyle(StyleComponent.section, {
      'bg': '#224466',
      'fg': '#ABCDEF',
      'border': {'width': 3, 'color': '#00FF00'},
      'radius': 10,
      'shadow': {'blur': 6, 'color': '#000000'},
      'padding': 7,
    }, owner: 't');
    await tester.pumpAndSettle();

    final box = _boxWithColor(bg);
    expect(box, findsOneWidget);
    final container = tester.widget<Container>(box);
    expect(container.padding, const EdgeInsets.all(7));
    final deco = _boxDecoration(tester, box);
    expect(deco.borderRadius!.resolve(TextDirection.ltr).topLeft.x, 10);
    expect(deco.border!.top.width, 3);
    expect(deco.boxShadow, isNotNull);
    expect(DefaultTextStyle.of(tester.element(find.text('卡片内容'))).style.color, const Color(0xFFABCDEF));

    dispose();
    await tester.pumpAndSettle();
    expect(_boxWithColor(bg), findsNothing);
    expect(_boxWithColor(Tok.light.card), findsWidgets);
  });

  testWidgets('listRow 样式的底色、文字色、描边、圆角、内边距都生效', (tester) async {
    final sheet = StyleSheet();
    await _pump(tester, sheet, const SheetListRow(title: '行', subtitle: '说明', value: '值', chevron: false));
    const bg = Color(0xFF335577);
    const fg = Color(0xFF00FFCC);
    final dispose = sheet.setStyle(StyleComponent.listRow, {
      'bg': '#335577',
      'fg': '#00FFCC',
      'border': {'width': 2, 'color': '#FF0000'},
      'radius': 12,
      'padding': 6,
    }, owner: 't');
    await tester.pumpAndSettle();

    final box = _boxWithColor(bg);
    expect(box, findsOneWidget);
    final pads = tester.widgetList<Padding>(find.descendant(of: box, matching: find.byType(Padding)));
    expect(pads.map((p) => p.padding), contains(const EdgeInsets.all(6)));
    final deco = _boxDecoration(tester, box);
    expect(deco.borderRadius!.resolve(TextDirection.ltr).topLeft.x, 12);
    expect(deco.border!.top.width, 2);
    expect(tester.widget<Text>(find.text('行')).style!.color, fg);
    expect(tester.widget<Text>(find.text('说明')).style!.color, fg);
    expect(tester.widget<Text>(find.text('值')).style!.color, fg);

    dispose();
    await tester.pumpAndSettle();
    expect(_boxWithColor(bg), findsNothing);
    expect(tester.widget<Text>(find.text('行')).style!.color, Tok.light.label);
  });

  testWidgets('switch 有样式时自绘轨道、滑块、描边和直角圆角', (tester) async {
    final sheet = StyleSheet();
    await _pump(tester, sheet, AppSwitch(value: true, onChanged: (_) {}));
    const accent = Color(0xFF112233);
    const bg = Color(0xFF445566);
    const fg = Color(0xFFABCDEF);
    final dispose = sheet.setStyle(StyleComponent.toggle, {
      'accent': '#112233',
      'bg': '#445566',
      'fg': '#ABCDEF',
      'radius': 0,
      'border': {'width': 2, 'color': '#FF0000'},
    }, owner: 't');
    await tester.pumpAndSettle();

    final trackFinder = find.byKey(const ValueKey('styled-switch-track'));
    expect(trackFinder, findsOneWidget);
    final track = _boxDecoration(tester, trackFinder);
    expect(track.color, accent);
    expect(track.borderRadius!.resolve(TextDirection.ltr).topLeft.x, 0);
    expect(track.border!.top.width, 2);
    final thumb = _boxDecoration(tester, find.byKey(const ValueKey('styled-switch-thumb')));
    expect(thumb.color, fg);
    expect(thumb.borderRadius!.resolve(TextDirection.ltr).topLeft.x, 0);

    await _pump(tester, sheet, AppSwitch(value: false, onChanged: (_) {}));
    await tester.pumpAndSettle();
    expect(_boxDecoration(tester, trackFinder).color, bg);

    dispose();
    await tester.pumpAndSettle();
    expect(trackFinder, findsNothing);
    expect(find.byType(Switch), findsOneWidget);
  });

  testWidgets('slider 用 SliderTheme 接管已走/未走轨道、滑块与方角', (tester) async {
    final sheet = StyleSheet();
    await _pump(tester, sheet, AppearanceSlider('透明度', .5, (_) {}));
    const accent = Color(0xFF112233);
    const bg = Color(0xFF445566);
    final dispose = sheet.setStyle(StyleComponent.slider, {
      'accent': '#112233',
      'bg': '#445566',
      'radius': 0,
    }, owner: 't');
    await tester.pumpAndSettle();

    final theme = tester.widget<SliderTheme>(find.byType(SliderTheme));
    expect(theme.data.activeTrackColor, accent);
    expect(theme.data.inactiveTrackColor, bg);
    expect(theme.data.thumbColor, accent);
    expect(theme.data.thumbShape, isA<SquareSliderThumbShape>());

    dispose();
    await tester.pumpAndSettle();
    expect(find.byType(SliderTheme), findsNothing);
  });

  testWidgets('segmented 分段条的底、选中块、文字色、描边、圆角', (tester) async {
    final sheet = StyleSheet();
    await _pump(
      tester,
      sheet,
      Seg<String>(items: const [('a', 'A'), ('b', 'B')], value: 'a', onChanged: (_) {}),
    );
    const bg = Color(0xFF101010);
    const accent = Color(0xFF202020);
    const fg = Color(0xFFABCDEF);
    final dispose = sheet.setStyle(StyleComponent.segmented, {
      'bg': '#101010',
      'accent': '#202020',
      'fg': '#ABCDEF',
      'radius': 6,
      'border': {'width': 2, 'color': '#FF0000'},
    }, owner: 't');
    await tester.pumpAndSettle();

    final outer = _boxWithColor(bg);
    expect(outer, findsOneWidget);
    final outerDeco = _boxDecoration(tester, outer);
    expect(outerDeco.borderRadius!.resolve(TextDirection.ltr).topLeft.x, 6);
    expect(outerDeco.border!.top.width, 2);
    final selected = _boxWithColor(accent);
    expect(selected, findsOneWidget);
    expect(_boxDecoration(tester, selected).borderRadius!.resolve(TextDirection.ltr).topLeft.x, 6);
    expect(tester.widget<Text>(find.text('A')).style!.color, fg);

    dispose();
    await tester.pumpAndSettle();
    expect(_boxWithColor(bg), findsNothing);
    expect(tester.widget<Text>(find.text('A')).style!.color, Tok.light.label);
  });

  testWidgets('chip 样式的底、文字色、描边、圆角接到 ui_schema 胶囊', (tester) async {
    final sheet = StyleSheet();
    await _pump(
      tester,
      sheet,
      UiNodeView(node: const {'type': 'chip', 'props': {'label': '胶囊'}}, onAction: (_, _) {}),
    );
    const bg = Color(0xFF556677);
    const fg = Color(0xFFABCDEF);
    final dispose = sheet.setStyle(StyleComponent.chip, {
      'bg': '#556677',
      'fg': '#ABCDEF',
      'border': {'width': 2, 'color': '#FF0000'},
      'radius': 5,
    }, owner: 't');
    await tester.pumpAndSettle();

    final box = _boxWithColor(bg);
    expect(box, findsOneWidget);
    final deco = _boxDecoration(tester, box);
    expect(deco.borderRadius!.resolve(TextDirection.ltr).topLeft.x, 5);
    expect(deco.border!.top.width, 2);
    expect(tester.widget<Text>(find.text('胶囊')).style!.color, fg);

    dispose();
    await tester.pumpAndSettle();
    expect(_boxWithColor(bg), findsNothing);
    expect(tester.widget<Text>(find.text('胶囊')).style!.color, Tok.light.label);
  });

  testWidgets('menu 样式接到菜单面板与列表行文字', (tester) async {
    final sheet = StyleSheet();
    await _pump(tester, sheet, const MenuSurface(child: SheetListRow(title: '复制', chevron: false)));
    const bg = Color(0xFF667788);
    const fg = Color(0xFFABCDEF);
    final dispose = sheet.setStyle(StyleComponent.menu, {
      'bg': '#667788',
      'fg': '#ABCDEF',
      'border': {'width': 2, 'color': '#FF0000'},
      'radius': 9,
      'shadow': {'blur': 10, 'color': '#000000'},
    }, owner: 't');
    await tester.pumpAndSettle();

    final panel = _boxWithColor(bg);
    expect(panel, findsOneWidget);
    final deco = _boxDecoration(tester, panel);
    expect(deco.borderRadius!.resolve(TextDirection.ltr).topLeft.x, 9);
    expect(deco.border!.top.width, 2);
    expect(deco.boxShadow, isNotNull);
    expect(tester.widget<Text>(find.text('复制')).style!.color, fg);
    expect(find.byType(SheetSurface), findsNothing);

    dispose();
    await tester.pumpAndSettle();
    expect(find.byType(SheetSurface), findsOneWidget);
    expect(_boxWithColor(bg), findsNothing);
  });

  testWidgets('toast 样式的底、文字色、描边、圆角、阴影', (tester) async {
    final sheet = StyleSheet();
    await _pump(
      tester,
      sheet,
      Builder(
        builder: (context) => TextButton(
          onPressed: () => showToast(context, '已保存'),
          child: const Text('弹一下'),
        ),
      ),
    );
    const bg = Color(0xFF778899);
    const fg = Color(0xFFABCDEF);
    final dispose = sheet.setStyle(StyleComponent.toast, {
      'bg': '#778899',
      'fg': '#ABCDEF',
      'border': {'width': 2, 'color': '#FF0000'},
      'radius': 11,
      'shadow': {'blur': 12, 'color': '#000000'},
    }, owner: 't');
    await tester.pumpAndSettle();

    await tester.tap(find.text('弹一下'));
    await tester.pumpAndSettle();
    final box = _boxWithColor(bg);
    expect(box, findsOneWidget);
    final deco = _boxDecoration(tester, box);
    expect(deco.borderRadius!.resolve(TextDirection.ltr).topLeft.x, 11);
    expect(deco.border!.top.width, 2);
    expect(deco.boxShadow, isNotNull);
    expect(tester.widget<Text>(find.text('已保存')).style!.color, fg);

    await tester.pump(const Duration(seconds: 3));
    dispose();
    await tester.pumpAndSettle();
    await tester.tap(find.text('弹一下'));
    await tester.pumpAndSettle();
    final fallback = _boxWithColor(Tok.light.toastColor);
    expect(fallback, findsOneWidget);
    expect(_boxDecoration(tester, fallback).border, isNull);
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('dialog 样式接到确认框面板', (tester) async {
    final sheet = StyleSheet();
    await _pump(
      tester,
      sheet,
      Builder(
        builder: (context) => TextButton(
          onPressed: () => unawaited(showUiConfirm(context, '确定要删除吗？')),
          child: const Text('打开确认'),
        ),
      ),
    );
    const bg = Color(0xFF8899AA);
    final dispose = sheet.setStyle(StyleComponent.dialog, {
      'bg': '#8899AA',
      'border': {'width': 2, 'color': '#FF0000'},
      'radius': 7,
      'shadow': {'blur': 14, 'color': '#000000'},
    }, owner: 't');
    await tester.pumpAndSettle();

    await tester.tap(find.text('打开确认'));
    await tester.pumpAndSettle();
    final panel = _boxWithColor(bg);
    expect(panel, findsOneWidget);
    final deco = _boxDecoration(tester, panel);
    expect(deco.borderRadius!.resolve(TextDirection.ltr).topLeft.x, 7);
    expect(deco.border!.top.width, 2);
    expect(deco.boxShadow, isNotNull);
    await tester.tap(find.text('取消').last);
    await tester.pumpAndSettle();

    dispose();
    await tester.pumpAndSettle();
    await tester.tap(find.text('打开确认'));
    await tester.pumpAndSettle();
    expect(_boxWithColor(bg), findsNothing);
    expect(find.byType(AlertDialog), findsOneWidget);
    await tester.tap(find.text('取消').last);
    await tester.pumpAndSettle();
  });

  testWidgets('iconButton 样式的底色、图标色、描边、圆角', (tester) async {
    final sheet = StyleSheet();
    await _pump(tester, sheet, CircleBtn(icon: Icons.add, tooltip: '加', onTap: () {}));
    const bg = Color(0xFF99AABB);
    const fg = Color(0xFFABCDEF);
    final dispose = sheet.setStyle(StyleComponent.iconButton, {
      'bg': '#99AABB',
      'fg': '#ABCDEF',
      'border': {'width': 2, 'color': '#FF0000'},
      'radius': 8,
    }, owner: 't');
    await tester.pumpAndSettle();

    final box = _boxWithColor(bg);
    expect(box, findsOneWidget);
    final deco = _boxDecoration(tester, box);
    expect(deco.borderRadius!.resolve(TextDirection.ltr).topLeft.x, 8);
    expect(deco.border!.top.width, 2);
    expect(tester.widget<Icon>(find.byIcon(Icons.add)).color, fg);

    dispose();
    await tester.pumpAndSettle();
    expect(_boxWithColor(bg), findsNothing);
    final fallback = _boxDecoration(
      tester,
      find.descendant(of: find.byType(CircleBtn), matching: find.byType(Container)),
    );
    expect(fallback.shape, BoxShape.circle);
  });

  testWidgets('chip 样式也接到顶栏的模型胶囊', (tester) async {
    final sheet = StyleSheet();
    await _pump(tester, sheet, const ModelPill(title: 'V4.1-Flash', subtitle: '思考 · 高'));
    const bg = Color(0xFF224466);
    const fg = Color(0xFFFFEE00);
    final dispose = sheet.setStyle(StyleComponent.chip, {
      'bg': '#224466',
      'fg': '#FFEE00',
      'border': {'width': 2, 'color': '#000000'},
      'radius': 0,
    }, owner: 't');
    await tester.pumpAndSettle();
    final box = _boxWithColor(bg);
    expect(box, findsOneWidget);
    final deco = _boxDecoration(tester, box);
    expect(deco.borderRadius!.resolve(TextDirection.ltr).topLeft.x, 0);
    expect(deco.border!.top.width, 2);
    expect(tester.widget<Text>(find.text('V4.1-Flash')).style!.color, fg);
    expect(tester.widget<Text>(find.text('思考 · 高')).style!.color, fg.withValues(alpha: .75));
    dispose();
    await tester.pumpAndSettle();
    expect(_boxWithColor(bg), findsNothing);
    expect(tester.widget<Text>(find.text('V4.1-Flash')).style!.color, isNot(fg));
  });

  testWidgets('chip 样式也接到模型弹层里的钥匙小卡', (tester) async {
    final sheet = StyleSheet();
    final profile = KeyProfile(
      id: 'k', name: '我的钥匙', provider: 'compatible', baseUrl: 'https://a.example/v1',
      createdAt: DateTime(2026), keys: const ['sk-test-1234567890'],
    );
    await _pump(tester, sheet, KeyCard(profile: profile, compact: true, active: false));
    const bg = Color(0xFF224466);
    const fg = Color(0xFFFFEE00);
    Finder card() => find.byWidgetPredicate((w) =>
        w is DecoratedBox && w.decoration is BoxDecoration && (w.decoration as BoxDecoration).color == bg);
    expect(card(), findsNothing);
    final dispose = sheet.setStyle(StyleComponent.chip, {
      'bg': '#224466',
      'fg': '#FFEE00',
      'border': {'width': 2, 'color': '#000000'},
      'radius': 0,
    }, owner: 't');
    await tester.pumpAndSettle();
    expect(card(), findsOneWidget);
    final deco = tester.widget<DecoratedBox>(card()).decoration as BoxDecoration;
    expect(deco.borderRadius!.resolve(TextDirection.ltr).topLeft.x, 0);
    expect(deco.border!.top.width, 2);
    final name = tester.widget<Text>(find.byWidgetPredicate((w) => w is Text && (w.textSpan?.toPlainText().contains('我的钥匙') ?? false)));
    expect((name.textSpan! as TextSpan).children!.first.style!.color, fg);
    dispose();
    await tester.pumpAndSettle();
    expect(card(), findsNothing);
  });
}
