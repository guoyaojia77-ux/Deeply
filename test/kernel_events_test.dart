import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_tavern/kernel/api.dart';
import 'package:pocket_tavern/kernel/events.dart';
import 'package:pocket_tavern/kernel/kernel.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('emit 通知监听者，调用端继续执行', () async {
    final bus = EventBusImpl();
    final gate = Completer<void>();
    final marks = <String>[];
    final dispose = bus.on(Ev.appReady, (_) async {
      await gate.future;
      marks.add('监听结束');
      return null;
    }, owner: 'example');
    expect(bus.hasListeners(Ev.appReady), isTrue);
    bus.emit(Ev.appReady, {'version': '2'});
    expect(marks, isEmpty);
    gate.complete();
    await Future<void>.delayed(Duration.zero);
    expect(marks, ['监听结束']);
    dispose();
    dispose();
    expect(bus.hasListeners(Ev.appReady), isFalse);
  });

  test('intercept 按优先级串改，内置同级靠前，出错继续，STOP 截断', () async {
    final bus = EventBusImpl();
    bus.on(Ev.sendBefore, (_) => throw StateError('用来验证异常隔离'), owner: 'throwing', priority: 9);
    bus.on(Ev.sendBefore, (value) => '${value}1', owner: 'first', priority: 8);
    bus.on(Ev.sendBefore, (value) => Intercepted('${value}3', stopped: true), owner: 'later');
    bus.on(Ev.sendBefore, (value) => '${value}2', owner: 'builtin.first');
    bus.on(Ev.sendBefore, (_) => fail('截断后的监听不应执行'), owner: 'last', priority: -1);
    final result = await bus.intercept(Ev.sendBefore, '起点');
    expect(result.value, '起点123');
    expect(result.stopped, isTrue);
  });

  test('serial 等待上一项结束并收集原顺序结果', () async {
    final bus = EventBusImpl();
    final gate = Completer<void>();
    final marks = <int>[];
    bus.on(Ev.turnContinue, (_) async {
      marks.add(1);
      await gate.future;
      return '先';
    }, owner: 'first');
    bus.on(Ev.turnContinue, (_) {
      marks.add(2);
      return '后';
    }, owner: 'second');
    final results = bus.serial(Ev.turnContinue, null);
    expect(marks, [1]);
    gate.complete();
    expect(await results, ['先', '后']);
    expect(marks, [1, 2]);
  });

  test('parallel 并发执行，按注册顺序收集', () async {
    final bus = EventBusImpl();
    final gate = Completer<void>();
    bus.on('test.parallel', (_) async {
      await gate.future;
      return 1;
    }, owner: 'first');
    bus.on('test.parallel', (_) {
      gate.complete();
      return 2;
    }, owner: 'second');
    expect(await bus.parallel('test.parallel', null), [1, 2]);
  });

  test('停用统一撤销能力、监听、插槽和样式，并持久化内置开关', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final kernel = KernelImpl(prefs: prefs);
    addTearDown(kernel.dispose);
    kernel.caps.provide(CapKey.web, '默认', owner: 'fallback', priority: -1);

    await kernel.register(_ProbePlugin());
    expect(kernel.caps.get<String>(CapKey.web), '探针');
    expect(kernel.caps.all<int>(CapKey.tools), [1, 2]);
    expect(kernel.events.hasListeners(Ev.appReady), isTrue);
    expect(kernel.slots.of(SlotId.homeCards).single.owner, 'builtin.probe');
    expect(kernel.styles.styleOf('card'), {'radius': 12});

    await kernel.setEnabled('builtin.probe', false);
    expect(kernel.caps.get<String>(CapKey.web), '默认');
    expect(kernel.caps.all<int>(CapKey.tools), isEmpty);
    expect(kernel.events.hasListeners(Ev.appReady), isFalse);
    expect(kernel.slots.of(SlotId.homeCards), isEmpty);
    expect(kernel.styles.styleOf('card'), isNull);
    expect(prefs.getStringList('kernel.disabled'), ['builtin.probe']);

    final reopened = KernelImpl(prefs: prefs);
    addTearDown(reopened.dispose);
    await reopened.register(_ProbePlugin());
    expect(reopened.plugins.single.enabled, isFalse);
    await reopened.setEnabled('builtin.probe', true);
    expect(reopened.caps.all<int>(CapKey.tools), [1, 2]);
    expect(prefs.getStringList('kernel.disabled'), isEmpty);
  });
}

class _ProbePlugin implements KernelPlugin {
  @override
  String get id => 'builtin.probe';
  @override
  String get name => '探针';
  @override
  String get description => '';
  @override
  void apply(Kernel k) {
    k.caps.provide(CapKey.web, name, owner: k.owner);
    k.caps.contribute(CapKey.tools, 2, owner: k.owner, order: 10);
    k.caps.contribute(CapKey.tools, 1, owner: k.owner);
    k.events.on(Ev.appReady, (_) => null, owner: k.owner);
    k.slots.contribute(SlotId.homeCards, const SlotContribution(id: 'card', owner: 'different-owner'));
    k.styles.setStyle('card', {'radius': 12}, owner: k.owner);
  }
}
