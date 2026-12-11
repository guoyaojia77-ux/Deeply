import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pocket_tavern/core/appearance.dart';
import 'package:pocket_tavern/core/settings.dart';
import 'package:pocket_tavern/core/tokens.dart';
import 'package:pocket_tavern/ext/theme_pack.dart';
import 'package:pocket_tavern/pets/pet_pack.dart';
import 'package:pocket_tavern/settings/appearance_preview.dart';
import 'package:pocket_tavern/settings/appearance_studio.dart';
import 'package:pocket_tavern/settings/settings_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('玻璃效果在高级内独立展开，滑块保存到外观设置', (tester) async {
    SharedPreferences.setMockInitialValues({'finish': 'glass', 'motion': false});
    final prefs = await SharedPreferences.getInstance();
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    await tester.binding.setSurfaceSize(const Size(400, 850));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          prefsProvider.overrideWithValue(prefs),
          themeStoreProvider.overrideWithValue(ThemeStore(Directory('.'), {})),
        ],
        child: Consumer(builder: (context, ref, _) {
          final settings = ref.watch(settingsProvider);
          return MaterialApp(
            theme: buildTheme(Tok.forSettings(settings, {}, dark: false), 17),
            home: Scaffold(body: AppearanceStudio(scroll: scroll, heading: const SizedBox.shrink())),
          );
        }),
      ),
    );

    final advanced = find.text('高级');
    final effect = find.text('玻璃效果');
    await tester.scrollUntilVisible(advanced, 200, scrollable: find.byType(Scrollable).first);
    expect(effect, findsNothing);
    await tester.tap(advanced);
    await tester.pumpAndSettle();
    expect(effect, findsOneWidget);
    expect(find.byType(GlassTuningPreview), findsNothing);
    expect(find.text('透明度'), findsNothing);
    expect(find.text('顶栏按钮'), findsNothing);
    expect(find.text('输入栏'), findsNothing);
    expect(find.text('侧边栏'), findsNothing);
    await tester.ensureVisible(effect);
    await tester.tap(effect);
    await tester.pumpAndSettle();
    expect(find.byType(GlassTuningPreview), findsOneWidget);
    expect(find.text('透明度'), findsOneWidget);
    final refraction = find.descendant(
      of: find.widgetWithText(AppearanceSlider, '折射强度'),
      matching: find.byType(Slider),
    );
    expect(tester.widget<Slider>(refraction).value, 64);
    tester.widget<Slider>(refraction).onChanged!(110);
    await tester.pumpAndSettle();
    expect(tester.widget<Slider>(refraction).value, 110);
    expect(Appearance.decode(prefs.getString('appearance')).material.refraction, 110);
    expect(Appearance.decode(prefs.getString('appearance')).material.dispersion, isNull);
    await tester.tap(effect);
    await tester.pumpAndSettle();
    expect(find.byType(GlassTuningPreview), findsNothing);
    expect(find.text('透明度'), findsNothing);
    expect(find.text('折射强度'), findsNothing);
  });

  test('半透明面板的浅色和深色说明文字达到 4.5:1 对比度', () {
    for (final palette in Palette.values) {
      for (final dark in [false, true]) {
        final t = Tok.build(palette, Finish.acrylic, dark: dark);
        final background = dark ? Tok.white : Tok.black;
        final tint = t.finishTint(FinishControl.sheet, 0);
        final surface = Color.alphaBlend(background.withValues(alpha: .03), Color.alphaBlend(tint, background));
        final textLuminance = t.label2.computeLuminance() + .05;
        final surfaceLuminance = surface.computeLuminance() + .05;
        expect(
          dark ? textLuminance / surfaceLuminance : surfaceLuminance / textLuminance,
          greaterThanOrEqualTo(4.5),
          reason: '${palette.title}（${dark ? '深色' : '浅色'}）',
        );
      }
    }
  });

  testWidgets('设置推进外观二级页，光感默认柔和，安卓返回先回设置', (tester) async {
    SharedPreferences.setMockInitialValues({'model': defaultModel});
    final prefs = await SharedPreferences.getInstance();
    final container = ProviderContainer(
      overrides: [
        prefsProvider.overrideWithValue(prefs),
        themeStoreProvider.overrideWithValue(ThemeStore(Directory('.'), {})),
        petListProvider.overrideWith((_) async => const [PetInfo('fox', '狐', builtin: true)]),
      ],
    );
    addTearDown(container.dispose);
    await tester.binding.setSurfaceSize(const Size(360, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: buildTheme(Tok.light, 16),
          home: Scaffold(
            body: Builder(
              builder: (context) => GestureDetector(onTap: () => showSettings(context), child: const Text('打开设置')),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开设置'));
    await tester.pumpAndSettle();
    // 站点账户和钥匙排在最前，往下滑才到聊天和个性化。
    await tester.dragUntilVisible(
      find.text('钛白 · 纯净'),
      find.byKey(const PageStorageKey('settings-list')),
      const Offset(0, -120),
    );
    await tester.pumpAndSettle();
    expect(find.text('个性化'), findsOneWidget);
    expect(find.text('模型'), findsOneWidget);
    expect(find.text('V4.1-Flash · 思考高'), findsOneWidget);
    expect(tester.widget<Text>(find.text('模型')).maxLines, 1);
    expect(find.text('钛白 · 纯净'), findsOneWidget);
    expect(find.text('光感'), findsNothing);

    await tester.tap(find.text('钛白 · 纯净'));
    await tester.pumpAndSettle();
    expect(find.text('外观工作室'), findsOneWidget);
    expect(tester.widget<Text>(find.text('外观工作室')).style!.fontSize, Tok.titleSize);
    final back = find.byIcon(Icons.chevron_left_rounded);
    expect(tester.getSize(back).width, Tok.backIconSize);
    expect(tester.getTopLeft(back).dx, tester.getTopLeft(find.text('外观工作室')).dx);
    expect(tester.widget<Text>(find.text('设置')).style!.fontSize, Tok.bodySize);
    final list = find.byType(Scrollable);
    final position = tester.state<ScrollableState>(list).position;
    position.jumpTo(20);
    await tester.pump();
    final headingOpacity = find.ancestor(of: find.text('外观工作室'), matching: find.byType(Opacity)).first;
    expect(tester.widget<Opacity>(headingOpacity).opacity, inExclusiveRange(0, 1));
    position.jumpTo(0);
    await tester.pump();
    final bright = find.text('明亮');
    await tester.scrollUntilVisible(bright, 240, scrollable: list);
    await tester.pumpAndSettle();
    await tester.ensureVisible(bright);
    await tester.pumpAndSettle();
    final compact = tester.widget<Text>(find.text('外观工作室'));
    expect(compact.style!.fontSize, Tok.bodySize);
    expect(compact.style!.fontWeight, FontWeight.w600);
    expect(tester.getCenter(find.text('外观工作室')).dx, closeTo(180, .5));
    expect(container.read(settingsProvider).appearance.light, LightFeel.soft);
    await tester.tap(bright);
    await tester.pumpAndSettle();
    expect(Appearance.decode(prefs.getString('appearance')).light, LightFeel.bright);
    expect(container.read(settingsProvider).appearance.light, LightFeel.bright);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('钛白 · 纯净'), findsOneWidget);
    expect(find.text('光感'), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('设置'), findsNothing);
  });
}
