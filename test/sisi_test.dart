import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pocket_tavern/pets/sisi.dart';

void run(SisiSim s, double from, double ms) {
  for (var t = from; t < from + ms; t += 1000 / 120) {
    s.step(1 / 120, t);
  }
}

bool finite(SisiSim s) =>
    s.pts.every((p) => p.x.isFinite && p.y.isFinite) &&
    s.frX.isFinite &&
    s.frY.isFinite &&
    s.frA.isFinite &&
    s.frS.isFinite;

void main() {
  test('每种状态、每个贴边方向跑几秒都不会数值爆掉', () {
    for (final edge in [null, ...SisiEdge.values]) {
      for (final key in sisiStates.keys) {
        final s = SisiSim(random: Random(1), edge: edge)..setBase(key, 0);
        run(s, 0, 4000);
        expect(finite(s), isTrue, reason: '$key @ $edge');
        expect(s.pts.every((p) => p.x.abs() < 200 && p.y.abs() < 200), isTrue, reason: '$key @ $edge');
      }
    }
  });

  test('Deeply 动作名映射', () {
    expect(sisiStatusFor('typing'), 'writing');
    expect(sisiStatusFor('happy'), 'done');
    expect(sisiStatusFor('mood-angry'), 'grumpy');
    expect(sisiStatusFor('mood-sad'), 'sad');
    expect(sisiStatusFor('notification'), 'surprised');
    expect(sisiStatusFor('listening'), 'voice');
    expect(sisiStatusFor('没见过的动作'), 'idle');
  });

  test('戳一下：先惊讶，再开心，然后回到原样', () {
    final s = SisiSim(random: Random(2))..idleMoods = false;
    s.setBase('poke-left', 0);
    expect(s.status, 'surprised');
    run(s, 0, 400);
    expect(s.status, 'happy');
    s.setBase('idle', 700);
    run(s, 700, 1200);
    expect(s.status, 'idle');
  });

  test('工作时被摸也不打断工作', () {
    final s = SisiSim(random: Random(3))..setBase('typing', 0);
    for (var i = 0; i < 30; i++) {
      s.rubAt(Offset(i.isEven ? 30 : 10, 30), Offset(i.isEven ? 20 : -20, 0));
      run(s, i * 30.0, 30);
    }
    expect(s.status, 'writing');
    expect(s.toolK, greaterThan(.9));
  });

  test('闲着时来回揉会进入被摸状态并冒爱心', () {
    final s = SisiSim(random: Random(4))..idleMoods = false;
    var t = 0.0;
    for (var i = 0; i < 20; i++) {
      s.rubAt(Offset(i.isEven ? 40 : 24, 30), Offset(i.isEven ? 16 : -16, 0));
      run(s, t, 40);
      t += 40;
    }
    expect(s.status, 'petting');
    expect(s.hearts, isNotEmpty);
  });

  test('连点 3 下就是摸一摸：冒爱心，之后被戳也不再惊一跳', () {
    final s = SisiSim(random: Random(7))..idleMoods = false;
    var t = 0.0;
    for (var i = 0; i < 3; i++) {
      s.tap(const Offset(32, 30), t);
      s.setBase('poke-left', t + 1);
      run(s, t, 200);
      t += 200;
    }
    expect(s.status, 'petting');
    expect(s.hearts.length, greaterThanOrEqualTo(3));
    s.tap(const Offset(32, 30), t);
    s.setBase('poke-left', t + 1);
    run(s, t, 100);
    expect(s.status, 'petting');
    // 停手后回到平时
    s.setBase('idle', t + 800);
    run(s, t + 100, 2500);
    expect(s.status, 'idle');
  });

  test('点两下只是被逗，不算摸', () {
    final s = SisiSim(random: Random(8))..idleMoods = false;
    s.tap(const Offset(32, 30), 0);
    s.setBase('poke-left', 1);
    run(s, 0, 300);
    s.tap(const Offset(32, 30), 300);
    run(s, 300, 100);
    expect(s.status, isNot('petting'));
  });

  test('闲着一段时间会自己找事做，开了工作就停', () {
    final s = SisiSim(random: Random(5));
    run(s, 0, 30000);
    // 30 秒内至少换过一次心情或做过一个动作
    final seen = <String>{};
    for (var t = 30000.0; t < 60000; t += 250) {
      run(s, t, 250);
      seen.add(s.status);
    }
    expect(seen.length, greaterThan(1));
    s.setBase('thinking', 60000);
    run(s, 60000, 8000);
    expect(s.status, 'thinking');
  });

  test('拖完松手会落地回弹', () {
    final s = SisiSim(random: Random(6), edge: SisiEdge.right)..idleMoods = false;
    s.setBase('react-drag', 0);
    expect(s.attached, isFalse);
    run(s, 0, 500);
    s.setBase('idle', 500);
    expect(s.status, 'landing');
    expect(s.attached, isTrue);
  });

  testWidgets('组件能画出来，换动作、关动效都不报错', (tester) async {
    Widget app(String act, {bool motion = true, SisiEdge? edge}) => MaterialApp(
      home: Center(
        child: Sisi2(act: act, size: 80, motion: motion, edge: edge),
      ),
    );
    await tester.pumpWidget(app('idle'));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpWidget(app('typing'));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpWidget(app('mood-angry', edge: SisiEdge.left));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpWidget(app('sleeping', motion: false));
    await tester.pump();
    expect(find.byType(Sisi2), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
