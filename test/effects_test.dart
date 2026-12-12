// v2.4：宠物连点事件 + 全屏特效。
//
// 跑法：flutter test test/effects_test.dart
// 宿主的 ui.effect 测试要解码真实 PNG；widget 测试里用 tester.runAsync 让引擎真解码。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pocket_tavern/core/settings.dart';
import 'package:pocket_tavern/core/tokens.dart';
import 'package:pocket_tavern/kernel/api.dart';
import 'package:pocket_tavern/kernel/effects.dart';
import 'package:pocket_tavern/kernel/kernel.dart';
import 'package:pocket_tavern/pets/pet_controller.dart';
import 'package:pocket_tavern/pets/pet_layer.dart';
import 'package:pocket_tavern/pets/pet_pack.dart';
import 'package:pocket_tavern/pets/pet_view.dart';
import 'package:pocket_tavern/pets/petting.dart';
import 'package:pocket_tavern/plugins/host.dart';
import 'package:pocket_tavern/plugins/store.dart';
import 'package:pocket_tavern/plugins/worker.dart';
import 'package:shared_preferences/shared_preferences.dart';

// 1×1 透明 PNG，够引擎解码就行。
const _png = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';

Uint8List _zip(Map<String, String> files) {
  final archive = Archive();
  for (final entry in files.entries) {
    final bytes = utf8.encode(entry.value);
    archive.addFile(ArchiveFile('pkg/${entry.key}', bytes.length, bytes));
  }
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

String _manifest(List<String> permissions) => jsonEncode({
  'api': 2,
  'id': 'fx',
  'name': '特效测试',
  'version': '1.0.0',
  'permissions': permissions,
});

class _EmptyPetStore extends PetStore {
  _EmptyPetStore() : super(Directory('.'));
  @override
  Future<PetPack?> load(String id) async => null;
}

class _QuietPet extends PetNotifier {
  @override
  PetMood build() => const PetMood();
  @override
  void poke({String? line}) {}
  @override
  void setRest(String act) {}
  @override
  void dragStart() {}
  @override
  void dragEnd() {}
}

void main() {
  group('effectProblems', () {
    test('合法 spec 无问题，默认字段都能省略', () {
      expect(effectProblems({'image': 'assets/fx/flying.png'}), isEmpty);
      expect(effectProblems({
        'image': 'assets/fx/flying.png',
        'frames': 2,
        'fps': 10,
        'filter': 'nearest',
        'count': 60,
        'size': 72,
        'sizeJitter': .2,
        'angle': 45,
        'from': 'point',
        'x': 100,
        'y': 200,
        'spread': 8,
        'speed': 900,
        'duration': 3500,
        'rotate': true,
      }), isEmpty);
    });

    test('未知字段点名报错', () {
      final problems = effectProblems({'image': 'a.png', 'colour': 'red'});
      expect(problems, hasLength(1));
      expect(problems.single, contains('colour'));
    });

    test('超出范围点名字段', () {
      expect(effectProblems({'image': 'a.png', 'count': 201}).single, contains('count'));
      expect(effectProblems({'image': 'a.png', 'frames': 0}).single, contains('frames'));
      expect(effectProblems({'image': 'a.png', 'duration': 100}).single, contains('duration'));
      expect(effectProblems({'image': 'a.png', 'size': 500}).single, contains('size'));
      expect(effectProblems({'image': 'a.png', 'speed': 10}).single, contains('speed'));
      expect(effectProblems({'image': 'a.png', 'from': 'moon'}).single, contains('from'));
      expect(effectProblems({'image': 'a.png', 'rotate': 'yes'}).single, contains('rotate'));
    });

    test('缺 image / 类型不对点名报错', () {
      expect(effectProblems({}).single, contains('image'));
      expect(effectProblems({'image': 42}).single, contains('image'));
      expect(effectProblems({'image': '../x.png'}).single, contains('image'));
      expect(effectProblems({'image': 'a.txt'}).single, contains('image'));
      expect(effectProblems({'image': 'a.png', 'fps': 'fast'}).single, contains('fps'));
      expect(effectProblems({'image': 'a.png', 'from': 'point'}).single, contains('x'));
    });
  });

  group('PettingDetector', () {
    test('1.2 秒内第 3 下触发，第 2 下不触发', () {
      final detector = PettingDetector();
      expect(detector.tap(0), 0);
      expect(detector.tap(200), 0);
      expect(detector.isPetting(300), isFalse);
      expect(detector.tap(400), 3);
      expect(detector.isPetting(401), isTrue);
      expect(detector.count, 3);
    });

    test('触发后 1.1 秒内每点一下继续算', () {
      final detector = PettingDetector();
      detector.tap(0);
      detector.tap(100);
      detector.tap(200);
      expect(detector.tap(1000), 4);
      expect(detector.tap(1900), 5);
    });

    test('间隔过长会重置：上一轮的点击数不带进新的一轮', () {
      final detector = PettingDetector();
      expect(detector.tap(0), 0);
      expect(detector.tap(100), 0);
      expect(detector.tap(2000), 0, reason: '2 秒后重新数');
      expect(detector.tap(2100), 0);
      expect(detector.tap(2200), 3);
    });

    test('超过 1.2 秒窗口的两下不算连点', () {
      final detector = PettingDetector();
      detector.tap(0);
      expect(detector.tap(1300), 0);
      expect(detector.tap(1400), 0);
    });
  });

  group('宿主 ui.effect', () {
    late Directory dir;
    late ProviderContainer container;
    late PluginHost host;

    Future<void> setup(WidgetTester tester, {bool motion = true, List<String> permissions = const ['ui']}) async {
      dir = Directory.systemTemp.createTempSync('effects_host_test');
      SharedPreferences.setMockInitialValues({'motion': motion, 'petOn': false});
      final prefs = await SharedPreferences.getInstance();
      final store = (await tester.runAsync(() => PluginStore.open(dir.path)))!;
      container = ProviderContainer(overrides: [
        prefsProvider.overrideWithValue(prefs),
        pluginStoreProvider.overrideWithValue(store),
      ]);
      host = container.read(pluginHostProvider.notifier);
      container.read(pluginHostProvider);
      await tester.runAsync(() => host.install(readPluginPackage(_zip({'plugin.json': _manifest(permissions)}))));
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: MaterialApp(navigatorKey: navigator, home: const Scaffold(body: SizedBox.expand())),
      ));
      // 和 main.dart 一模一样：给的是 Overlay 自己的 context。
      host.navigationContext = () => navigator.currentState?.overlay?.context;
      addTearDown(() {
        host.navigationContext = null;
        EffectPlayer.clearAll();
        container.dispose();
        dir.deleteSync(recursive: true);
      });
    }

    // tester.runAsync 会把闭包里的异常交给测试框架并返回 null，这里把异常带出来再抛。
    Future<Object?> callFx(WidgetTester tester, Map<String, Object?> args) async {
      Object? error;
      final result = await tester.runAsync<Object?>(() async {
        try {
          return await host.callHost('fx', 'ui.effect', args);
        } catch (e) {
          error = e;
          return null;
        }
      });
      if (error != null) throw error!;
      return result;
    }

    void writeImage() {
      final plugin = host.state.plugins['fx']!;
      File('${plugin.dir}/fx.png').writeAsBytesSync(base64Decode(_png));
    }

    testWidgets('没有 ui 权限拒绝', (tester) async {
      await setup(tester, permissions: const []);
      await expectLater(
        host.callHost('fx', 'ui.effect', {'image': 'fx.png'}),
        throwsA(isA<PluginError>()),
      );
    });

    testWidgets('图片不存在点名报错', (tester) async {
      await setup(tester);
      await expectLater(
        callFx(tester, {'image': 'not-there.png'}),
        throwsA(isA<PluginError>().having((e) => e.message, 'message', contains('不存在'))),
      );
    });

    testWidgets('未知字段 / 超范围直接拒绝，不会插特效层', (tester) async {
      await setup(tester);
      writeImage();
      await expectLater(
        host.callHost('fx', 'ui.effect', {'image': 'fx.png', 'sparkle': true}),
        throwsA(isA<PluginError>().having((e) => e.message, 'message', contains('sparkle'))),
      );
      await expectLater(
        host.callHost('fx', 'ui.effect', {'image': 'fx.png', 'count': 999}),
        throwsA(isA<PluginError>().having((e) => e.message, 'message', contains('count'))),
      );
      expect(find.byType(EffectCanvas), findsNothing);
    });

    testWidgets('合法时 Overlay 里出现特效层，duration 过后消失', (tester) async {
      await setup(tester);
      writeImage();
      final result = await callFx(tester, {
        'image': 'fx.png',
        'count': 3,
        'size': 8,
        'from': 'center',
        'duration': 400,
      });
      expect(result, isA<Map>());
      expect((result as Map)['played'], isTrue);
      await tester.pump();
      expect(find.byType(EffectCanvas), findsOneWidget);
      expect(EffectPlayer.activeCount, 1);

      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
      expect(find.byType(EffectCanvas), findsNothing);
      expect(EffectPlayer.activeCount, 0);
    });

    testWidgets('动效关闭返回 played:false，不插特效层', (tester) async {
      await setup(tester, motion: false);
      writeImage();
      final result = await host.callHost('fx', 'ui.effect', {'image': 'fx.png'});
      expect(result, isA<Map>());
      expect((result as Map)['played'], isFalse);
      expect(result['reason'], '用户关闭了动效');
      await tester.pump();
      expect(find.byType(EffectCanvas), findsNothing);
    });

    testWidgets('第 3 段报错「特效太多了」', (tester) async {
      await setup(tester);
      writeImage();
      Future<Object?> play() => callFx(tester, {
        'image': 'fx.png',
        'count': 2,
        'size': 8,
        'duration': 8000,
      });
      await play();
      await tester.pump();
      await play();
      await tester.pump();
      expect(EffectPlayer.activeCount, 2);

      Object? error;
      try {
        await play();
      } catch (e) {
        error = e;
      }
      expect(error, isA<PluginError>());
      expect('$error', contains('特效太多'));
      expect(EffectPlayer.activeCount, 2);
    });

    testWidgets('停用插件后它放的特效立即消失', (tester) async {
      await setup(tester);
      writeImage();
      await callFx(tester, {
        'image': 'fx.png',
        'count': 2,
        'size': 8,
        'duration': 8000,
      });
      await tester.pump();
      expect(find.byType(EffectCanvas), findsOneWidget);

      await tester.runAsync(() => host.setEnabled('fx', false));
      await tester.pump();
      expect(find.byType(EffectCanvas), findsNothing);
      expect(EffectPlayer.activeCount, 0);
    });
  });

  group('pet.petting 事件', () {
    testWidgets('连点插件宠物 3 下发出事件，petId 正确', (tester) async {
      SharedPreferences.setMockInitialValues({
        'petId': 'rainbow-cat.test',
        'petOn': true,
        'petPerch': false,
        'petX': .9,
        'petY': .5,
        'motion': false,
      });
      final prefs = await SharedPreferences.getInstance();
      final kernel = KernelImpl();
      final events = <Map<Object?, Object?>>[];
      final dispose = kernel.events.on(Ev.petting, (payload) {
        events.add(Map<Object?, Object?>.from(payload as Map));
        return null;
      }, owner: 'test');
      final container = ProviderContainer(overrides: [
        prefsProvider.overrideWithValue(prefs),
        kernelProvider.overrideWithValue(kernel),
        petProvider.overrideWith(_QuietPet.new),
        petStoreProvider.overrideWithValue(_EmptyPetStore()),
      ]);
      addTearDown(() {
        dispose();
        kernel.dispose();
        container.dispose();
      });

      await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: buildTheme(Tok.forSettings(container.read(settingsProvider), {}, dark: false), 16),
          home: const Scaffold(body: PetLayer(topLimit: 0, bottomLimit: 0)),
        ),
      ));
      await tester.pump();
      expect(find.byType(PetView), findsOneWidget);

      for (var i = 0; i < 3; i++) {
        await tester.tap(find.byType(PetView));
        await tester.pump(const Duration(milliseconds: 60));
      }

      expect(events, hasLength(1));
      expect(events.single['petId'], 'rainbow-cat.test');
      expect(events.single['count'], 3);
      expect(events.single['x'], isA<double>());
      expect(events.single['y'], isA<double>());
    });
  });
}
