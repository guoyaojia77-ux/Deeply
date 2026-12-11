import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pocket_tavern/core/appearance.dart';
import 'package:pocket_tavern/core/page_backdrop.dart';
import 'package:pocket_tavern/core/settings.dart';
import 'package:pocket_tavern/core/tokens.dart';
import 'package:pocket_tavern/ext/theme_pack.dart';
import 'package:pocket_tavern/settings/wallpaper_preview.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('壁纸单指平移、双指缩放，最后一指松开才保存，重置恢复居中', (tester) async {
    const name = 'test-wallpaper.png';
    final (container, store) = await _open(tester, adjust: true, wallpaper: name);
    final key = wallpaperImage(store.wallpaperFile(name).path);
    final recorder = ui.PictureRecorder();
    Canvas(recorder).drawRect(const Rect.fromLTWH(0, 0, 800, 400), Paint()..color = Tok.white);
    final picture = recorder.endRecording();
    final image = picture.toImageSync(800, 400);
    picture.dispose();
    PaintingBinding.instance.imageCache.putIfAbsent(
      key,
      () => OneFrameImageStreamCompleter(SynchronousFuture(ImageInfo(image: image))),
    );
    addTearDown(() => PaintingBinding.instance.imageCache.evict(key, includeLive: true));
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    Appearance look() => container.read(settingsProvider).appearance;

    final pan = await tester.startGesture(const Offset(160, 200));
    await pan.moveBy(const Offset(35, 0));
    await pan.moveBy(const Offset(40, 0));
    await tester.pump();
    expect(look().wallpaperX, .5);
    await pan.up();
    await tester.pumpAndSettle();
    expect(look().wallpaperX, lessThan(.5));
    expect(look().wallpaperZoom, 1);

    final left = await tester.startGesture(const Offset(125, 225));
    final right = await tester.startGesture(const Offset(235, 225));
    await left.moveBy(const Offset(-30, 0));
    await right.moveBy(const Offset(30, 0));
    await left.moveBy(const Offset(-20, 0));
    await tester.pump();
    final preview = tester.widget<PageBackdrop>(find.byType(PageBackdrop));
    expect(preview.tokens.appearance.wallpaperZoom, greaterThan(1));
    await left.up();
    await tester.pump();
    expect(look().wallpaperZoom, 1);
    await right.up();
    await tester.pumpAndSettle();
    expect(look().wallpaperZoom, preview.tokens.appearance.wallpaperZoom);

    await tester.tap(find.text('重置'));
    await tester.pumpAndSettle();
    expect((look().wallpaperX, look().wallpaperY, look().wallpaperZoom), (.5, .5, 1));
  });

  testWidgets('壁纸预览左右切换首页与对话页，点一下退出', (tester) async {
    await _open(tester, adjust: false);
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(find.text('陪我聊'), findsOneWidget);
    await tester.drag(find.byType(PageView), const Offset(-300, 0));
    await tester.pumpAndSettle();
    expect(find.text('周末想出去走走。'), findsOneWidget);
    await tester.drag(find.byType(PageView), const Offset(300, 0));
    await tester.pumpAndSettle();
    expect(find.text('陪我聊'), findsOneWidget);
    await tester.tapAt(const Offset(140, 190));
    await tester.pumpAndSettle();
    expect(find.text('打开'), findsOneWidget);
  });
}

Future<(ProviderContainer, ThemeStore)> _open(
  WidgetTester tester, {
  required bool adjust,
  String wallpaper = '',
}) async {
  SharedPreferences.setMockInitialValues({'motion': false, 'appearance': '{"wallpaper":"$wallpaper"}'});
  final prefs = await SharedPreferences.getInstance();
  final store = ThemeStore(Directory('.'), {});
  final container = ProviderContainer(
    overrides: [prefsProvider.overrideWithValue(prefs), themeStoreProvider.overrideWithValue(store)],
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
            builder: (context) => TextButton(
              onPressed: () =>
                  Navigator.of(context).push<void>(MaterialPageRoute(builder: (_) => WallpaperPreview(adjust: adjust))),
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    ),
  );
  return (container, store);
}
