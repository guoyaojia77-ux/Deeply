import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pocket_tavern/auth/auth_store.dart';
import 'package:pocket_tavern/auth/entry_screen.dart';
import 'package:pocket_tavern/auth/session.dart';
import 'package:pocket_tavern/chat/model_popover.dart';
import 'package:pocket_tavern/core/config.dart';
import 'package:pocket_tavern/core/settings.dart';
import 'package:pocket_tavern/core/tokens.dart';
import 'package:pocket_tavern/ext/theme_pack.dart';
import 'package:pocket_tavern/image/image_models.dart';
import 'package:pocket_tavern/image/image_studio.dart';
import 'package:pocket_tavern/llm/model_groups.dart';
import 'package:pocket_tavern/llm/providers.dart';
import 'package:pocket_tavern/pets/pet_pack.dart';
import 'package:pocket_tavern/settings/promo_sheet.dart';
import 'package:pocket_tavern/settings/recharge_sheet.dart';
import 'package:pocket_tavern/settings/server_sheet.dart';
import 'package:pocket_tavern/settings/settings_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _font = 'M3 Chinese';
const _size = Size(390, 844);
const _session = Session(
  cookie: 'offline',
  apiKey: 'offline',
  name: '小海',
  email: 'xiaohai@example.test',
  quota: 6170000,
);
const _prices = {
  ModelGroup.gpt: [ModelPrice(name: 'gpt-5', ratio: 1, completionRatio: 4)],
  ModelGroup.deepseek: [ModelPrice(name: 'deepseek-v4.1-flash', ratio: .15, completionRatio: 3)],
  ModelGroup.claude: [ModelPrice(name: 'claude-sonnet-4-6', ratio: 1.5, completionRatio: 5)],
};

class _OfflineAuth extends AuthNotifier {
  @override
  Future<void> refreshQuota() async {}

  @override
  Future<void> logout() async => state = null;
}

class _SyncError extends AuthSyncErrorNotifier {
  @override
  String? build() => '暂时连不上站点';
}

// PowerShell: $env:M3_SHOTS='1'; flutter test test/screens_m3_test.dart
void main() {
  final enabled = Platform.environment['M3_SHOTS'] == '1';
  final output = Directory('docs/整合/截图-里程碑3');
  late Directory fixtures;
  late List<GenImage> history;

  setUpAll(() async {
    if (!enabled) return;
    final font = File(
      Platform.environment['M3_FONT'] ??
          (Platform.isWindows
              ? r'C:\Windows\Fonts\msyh.ttc'
              : '/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc'),
    );
    if (!font.existsSync()) throw StateError('请用 M3_FONT 指定一个可用的中文字体。');
    final loader = FontLoader(_font)..addFont(Future.value(ByteData.sublistView(font.readAsBytesSync())));
    await loader.load();
    final icons = FontLoader('MaterialIcons')..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    await icons.load();

    output.createSync(recursive: true);
    fixtures = Directory.systemTemp.createTempSync('deeply-m3-');
    history = [
      await _historyTile(fixtures, 0, '雨后的青石板巷子'),
      await _historyTile(fixtures, 1, '窗外的大海'),
      await _historyTile(fixtures, 2, '晚霞里的小山'),
      await _historyTile(fixtures, 3, '清晨的树林'),
    ];
  });
  tearDownAll(() {
    if (enabled) fixtures.deleteSync(recursive: true);
  });

  for (final dark in [false, true]) {
    final appearance = dark ? 'dark' : 'light';
    testWidgets('里程碑 3 · $appearance', (tester) async {
      tester.view.physicalSize = _size * 2;
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final key = GlobalKey();
      final nav = GlobalKey<NavigatorState>();
      final tokens = dark ? Tok.darkTok : Tok.light;
      final base = buildTheme(tokens, 17);
      final theme = base.copyWith(textTheme: base.textTheme.apply(fontFamily: _font));

      Future<void> save(String name) async {
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await tester.runAsync(() async {
          final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
          final image = await boundary.toImage(pixelRatio: 2);
          try {
            final png = (await image.toByteData(format: ui.ImageByteFormat.png))!;
            File('${output.path}/$name-$appearance.png').writeAsBytesSync(png.buffer.asUint8List());
          } finally {
            image.dispose();
          }
        });
      }

      Future<void> start({bool signedIn = true}) async {
        // Dispose old routes and timers before mounting the next scenario.
        await tester.pumpWidget(const SizedBox.shrink());
        SharedPreferences.setMockInitialValues({
          'motion': false,
          'imageDraft': '雨后的青石板巷子，一盏暖黄的灯笼。',
          'imageHistory': jsonEncode(history.map((item) => item.toJson()).toList()),
        });
        final prefs = await SharedPreferences.getInstance();
        await tester.pumpWidget(
          RepaintBoundary(
            key: key,
            child: ProviderScope(
              overrides: [
                prefsProvider.overrideWithValue(prefs),
                initialSessionProvider.overrideWithValue(signedIn ? _session : null),
                authProvider.overrideWith(_OfflineAuth.new),
                authSyncErrorProvider.overrideWith(_SyncError.new),
                themeStoreProvider.overrideWithValue(ThemeStore(fixtures, {})),
                petListProvider.overrideWith((_) async => const <PetInfo>[]),
                modelListProvider.overrideWith(
                  (_) async => [
                    for (final group in _prices.values)
                      for (final price in group) price.name,
                  ],
                ),
                groupedModelsProvider.overrideWithValue(_prices),
              ],
              child: MaterialApp(
                navigatorKey: nav,
                theme: theme,
                debugShowCheckedModeBanner: false,
                locale: zhLocale,
                supportedLocales: const [zhLocale],
                localizationsDelegates: GlobalMaterialLocalizations.delegates,
                home: const Scaffold(),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      BuildContext routeContext() => tester.element(find.byType(Scaffold).last);

      Future<void> push(Widget page) async {
        nav.currentState!.push<void>(MaterialPageRoute(builder: (_) => page, fullscreenDialog: true));
        await tester.pumpAndSettle();
      }

      await start(signedIn: false);
      await push(const EntryScreen());
      await save('01-entry');
      await tester.tap(find.text('用本站站点'));
      await save('02-login');
      await tester.tap(find.text('注册新账户'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('发验证码'));
      await save('02-register');

      await start();
      showSettings(routeContext());
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(find.text('余额与充值'), 160);
      await save('03-settings');
      await tester.tap(find.text('小海'));
      await save('03-account');
      await tester.tap(find.text('退出登录'));
      await tester.pump();
      await tester.tap(find.text('再点一次退出'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('撤销'));
      await tester.pump(const Duration(seconds: 4));
      expect(find.text('退出登录'), findsOneWidget);
      await tester.tap(find.text('退出登录'));
      await tester.pump();
      await tester.tap(find.text('再点一次退出'));
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      expect(find.text('登录账户'), findsOneWidget);

      await start();
      showRechargeSheet(routeContext());
      await save('04-recharge');

      await start(signedIn: false);
      showServerSheet(routeContext());
      await save('05-server');
      final container = ProviderScope.containerOf(routeContext(), listen: false);
      final previous = container.read(endpointProvider).siteBase;
      await tester.enterText(find.byType(TextField), 'https://example.test');
      tester.view.viewInsets = const FakeViewPadding(bottom: 560);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();
      expect(tester.getBottomLeft(find.byType(TextField)).dy, lessThan(_size.height - 280));
      tester.view.resetViewInsets();
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存并更换服务器'));
      await tester.pumpAndSettle();
      expect(container.read(endpointProvider).siteBase, previous);
      await tester.tap(find.text('再点一次更换'));
      await tester.pumpAndSettle();
      expect(container.read(endpointProvider).siteBase, 'https://example.test');
      await tester.tap(find.text('撤销'));
      await tester.pumpAndSettle();
      expect(container.read(endpointProvider).siteBase, previous);

      await start();
      showSettings(routeContext());
      await tester.pumpAndSettle();
      await tester.tap(find.text('模型来源'));
      await save('05-model-source');

      await start();
      showPromoSheet(routeContext());
      await save('06-promo');

      await start();
      showModelPopover(routeContext(), const Rect.fromLTWH(20, 24, 158, 52));
      await save('07-model-popover');

      await start();
      await tester.runAsync(() async {
        final context = routeContext();
        for (final item in history) {
          await precacheImage(ResizeImage(FileImage(File(item.path)), width: 360), context);
        }
        await precacheImage(FileImage(File(history.first.path)), context);
      });
      await push(const ImageStudioScreen());
      expect(tester.widgetList<RawImage>(find.byType(RawImage)).where((image) => image.image != null), hasLength(4));
      await save('08-image-studio');
      final tiles = find.byType(Dismissible);
      await tester.drag(tiles.first, const Offset(-240, 0));
      await tester.pumpAndSettle();
      expect(tiles, findsNWidgets(3));
      await tester.tap(find.text('撤销'));
      await tester.pumpAndSettle();
      expect(tiles, findsNWidgets(4));
      await tester.longPress(tiles.first);
      await tester.pumpAndSettle();
      expect(tiles, findsNWidgets(3));
      await tester.tap(find.text('撤销'));
      await tester.pumpAndSettle();
      expect(tiles, findsNWidgets(4));

      await tester.tap(tiles.first);
      await save('08-image-viewer');
      expect(find.text(history.first.prompt), findsOneWidget);

      await start(signedIn: false);
      await push(const ImageStudioScreen());
      await save('08-image-guest');
      await tester.pumpWidget(const SizedBox.shrink());
    }, skip: !enabled);
  }
}

/// 小幅离线风景占位，四张用同一套几何图形和不同配色。
Future<GenImage> _historyTile(Directory dir, int i, String prompt) async {
  const palettes = [
    [Color(0xffeee2d1), Color(0xffbba291), Color(0xff795b58)],
    [Color(0xffe0eced), Color(0xff8bb0b6), Color(0xff527c8a)],
    [Color(0xfff4dfcc), Color(0xffd3a194), Color(0xff95758b)],
    [Color(0xffe6ebe3), Color(0xffa1b6a2), Color(0xff647e72)],
  ];
  final colors = palettes[i];
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  final paint = Paint();
  canvas.drawColor(colors[0], BlendMode.src);
  canvas.drawCircle(Offset(233 - i * 36, 76 + i * 5), 30, paint..color = colors[1]);
  canvas.drawPath(
    Path()
      ..moveTo(0, 147)
      ..quadraticBezierTo(105, 55 + i * 14, 194, 140)
      ..quadraticBezierTo(276, 170, 360, 102)
      ..lineTo(360, 270)
      ..lineTo(0, 270)
      ..close(),
    paint..color = colors[1],
  );
  canvas.drawPath(
    Path()
      ..moveTo(0, 182)
      ..quadraticBezierTo(98, 133 + i * 8, 193, 195)
      ..quadraticBezierTo(285, 219, 360, 176 - i * 9)
      ..lineTo(360, 270)
      ..lineTo(0, 270)
      ..close(),
    paint..color = colors[2],
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(360, 270);
  final png = (await image.toByteData(format: ui.ImageByteFormat.png))!;
  final file = File('${dir.path}/m3-history-$i.png')..writeAsBytesSync(png.buffer.asUint8List());
  image.dispose();
  picture.dispose();
  return GenImage(
    id: 'offline-$i',
    prompt: prompt,
    model: kDefaultImageModel,
    path: file.path,
    at: DateTime(2026, 11, 30, 12 - i),
  );
}
