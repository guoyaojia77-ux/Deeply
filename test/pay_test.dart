// 站点在线充值（套餐直充）：网关请求格式、报错原话、轮询到账、充值页流程。
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pocket_tavern/auth/auth_store.dart';
import 'package:pocket_tavern/auth/session.dart';
import 'package:pocket_tavern/auth/site_api.dart';
import 'package:pocket_tavern/core/settings.dart';
import 'package:pocket_tavern/core/tokens.dart';
import 'package:pocket_tavern/net/api_client.dart';
import 'package:pocket_tavern/pay/pay_api.dart';
import 'package:pocket_tavern/settings/community_sheet.dart';
import 'package:pocket_tavern/settings/recharge_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';

http.Response _json(Object body, [int status = 200]) =>
    http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json'});

void main() {
  group('SiteApi 支付网关', () {
    test('下单：只发档位、渠道和令牌，打到站点的 /pay-api/api/pay/package', () async {
      late http.Request seen;
      final api = SiteApi(inner: MockClient((req) async {
        seen = req;
        return _json({'code': 1, 'out_trade_no': 'PKG1', 'payurl': 'https://pay.test/x', 'money': 20, 'credit_usd': 23, 'tier': 't20'});
      }));
      final j = await api.createPackageOrder(bearer: 'tok', tier: 't20', channel: 'wxpay');
      expect(seen.method, 'POST');
      expect(seen.url.path, '/pay-api/api/pay/package');
      expect(seen.headers['Authorization'], 'Bearer tok');
      expect(seen.bodyFields, {'tier': 't20', 'channel': 'wxpay', 'token': 'tok'});
      final order = PayOrder.fromGateway(j, kPayTiers[2]);
      expect(order.tradeNo, 'PKG1');
      expect(order.payUrl, 'https://pay.test/x');
      expect(order.tableDrift, isFalse);
    });

    test('下单失败：给人话，网关原话留在 fixHint；auth_failed 标成 401 好续期', () async {
      final api = SiteApi(inner: MockClient((_) async => _json({'code': 0, 'msg': 'invalid_tier'})));
      final e = await api
          .createPackageOrder(bearer: 'tok', tier: 'tx', channel: 'wxpay')
          .then<Object?>((_) => null, onError: (Object e) => e);
      expect(e, isA<ApiException>());
      expect((e as ApiException).message, '金额档位不对，请重新选一档');
      expect(e.fixHint, contains('invalid_tier'));

      final auth = SiteApi(inner: MockClient((_) async => _json({'code': 0, 'msg': 'auth_failed'})));
      final e2 = await auth
          .createPackageOrder(bearer: 'tok', tier: 't5', channel: 'wxpay')
          .then<Object?>((_) => null, onError: (Object e) => e);
      expect((e2 as ApiException).status, 401);
    });

    test('下单不自动重试：网关 502 只发一次请求（重试会多出一笔待付单）', () async {
      var calls = 0;
      final api = SiteApi(inner: MockClient((_) async {
        calls++;
        return http.Response('<html><title>502 Bad Gateway</title></html>', 502);
      }));
      final e = await api
          .createPackageOrder(bearer: 'tok', tier: 't5', channel: 'alipay')
          .then<Object?>((_) => null, onError: (Object e) => e);
      expect(calls, 1);
      expect((e as ApiException).message, contains('502'));
      expect(e.message, contains('Bad Gateway'));
    });

    test('查单：查不到单算等待，paid 算到账，failed 算失败', () async {
      final replies = [
        {'code': 0, 'msg': 'order_not_found'},
        {'code': 1, 'status': 'pending'},
        {'code': 1, 'status': 'paid'},
        {'code': 1, 'status': 'failed'},
      ];
      var i = 0;
      late Uri seen;
      final api = SiteApi(inner: MockClient((req) async {
        seen = req.url;
        return _json(replies[i++]);
      }));
      final got = [for (var k = 0; k < 4; k++) payStatusOf(await api.packageOrderStatus('PKG 1'))];
      expect(got, [PayStatus.pending, PayStatus.pending, PayStatus.paid, PayStatus.failed]);
      expect(seen.path, '/pay-api/api/pay/status');
      expect(seen.queryParameters['out_trade_no'], 'PKG 1');
    });

    test('网关回的金额和客户端档位表不一致：以网关为准并标出来', () {
      final order = PayOrder.fromGateway(
        {'out_trade_no': 'PKG2', 'payurl': 'https://pay.test', 'money': '20', 'credit_usd': 22.5},
        kPayTiers[2],
      );
      expect(order.tableDrift, isTrue);
      expect(order.shownMoney, 20);
      expect(order.shownCredit, 22.5);
    });
  });

  testWidgets('充值页：选档位和渠道 → 下单 → 打不开支付页时如实给网址 → 到账后刷新余额', (tester) async {
    SharedPreferences.setMockInitialValues({'motion': false});
    final prefs = await SharedPreferences.getInstance();
    final auth = _FakePayAuth();
    final nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(ProviderScope(
      overrides: [
        prefsProvider.overrideWithValue(prefs),
        initialSessionProvider.overrideWithValue(const Session(cookie: '', accessToken: 'tok', name: '小海', quota: 500000)),
        authProvider.overrideWith(() => auth),
      ],
      child: MaterialApp(navigatorKey: nav, theme: buildTheme(Tok.light, 16), home: const Scaffold()),
    ));
    // url_launcher 在测试里没有平台实现，正好验证「打不开」时的说法
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/url_launcher'),
      (_) async => false,
    );
    showRechargeSheet(nav.currentContext!);
    await tester.pumpAndSettle();

    expect(find.text('在线支付'), findsOneWidget);
    await tester.tap(find.text('50元'));
    await tester.tap(find.text('支付宝'));
    await tester.pump();
    expect(find.text('在线支付 ¥50 · 到账 ¥58'), findsOneWidget);

    await tester.ensureVisible(find.text('在线支付 ¥50 · 到账 ¥58'));
    await tester.tap(find.text('在线支付 ¥50 · 到账 ¥58'));
    await tester.pump();
    await tester.pump();
    expect(auth.ordered, [('t50', 'alipay')]);
    expect(find.textContaining('没打开支付页'), findsOneWidget);
    expect(find.textContaining('https://pay.test/PKG9'), findsOneWidget);
    expect(find.text('等待付款…'), findsOneWidget);

    auth.status = PayStatus.paid;
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(find.text('已到账 ¥58，余额已刷新'), findsOneWidget);
    expect(auth.refreshed, greaterThan(1)); // 打开页面一次 + 到账一次
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('充值页：微信在线支付不可用时不给支付按钮，引导进交流群', (tester) async {
    SharedPreferences.setMockInitialValues({'motion': false});
    final prefs = await SharedPreferences.getInstance();
    final auth = _FakePayAuth();
    final nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(ProviderScope(
      overrides: [
        prefsProvider.overrideWithValue(prefs),
        initialSessionProvider.overrideWithValue(const Session(cookie: '', accessToken: 'tok', name: '小海', quota: 500000)),
        authProvider.overrideWith(() => auth),
      ],
      child: MaterialApp(navigatorKey: nav, theme: buildTheme(Tok.light, 16), home: const Scaffold()),
    ));
    showRechargeSheet(nav.currentContext!);
    await tester.pumpAndSettle();

    await tester.tap(find.text('微信（进群充）'));
    await tester.pump();
    expect(find.textContaining('在线支付 ¥'), findsNothing);
    expect(find.textContaining('微信在线支付暂时用不了'), findsOneWidget);
    await tester.ensureVisible(find.text('加入交流群'));
    await tester.tap(find.text('加入交流群'));
    await tester.pumpAndSettle();
    expect(find.text('Deeply 交流群'), findsOneWidget);
    expect(find.text('QQ 群'), findsOneWidget);
    expect(auth.ordered, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('渠道表：至少有一个能在线付的渠道，微信目前标不可用', () {
    expect(kPayChannels.where((c) => c.available), isNotEmpty);
    expect(kPayChannels.firstWhere((c) => c.id == 'wxpay').available, isFalse);
  });

  test('群二维码过期日：之前算有效，到那天就算过期', () {
    expect(wechatGroupQrValid(DateTime(2026, 12, 18, 23, 59)), isTrue);
    expect(wechatGroupQrValid(DateTime(2026, 12, 19)), isFalse);
    // 微信群过期后只剩 QQ 群
    expect(communityGroupsLabel(DateTime(2026, 12, 18)), 'QQ 群、微信群');
    expect(communityGroupsLabel(DateTime(2026, 12, 20)), 'QQ 群');
  });
}

class _FakePayAuth extends AuthNotifier {
  final ordered = <(String, String)>[];
  PayStatus status = PayStatus.pending;
  int refreshed = 0;

  @override
  Future<void> refreshQuota() async => refreshed++;

  @override
  Future<PayOrder> createPackageOrder(PayTier tier, String channel) async {
    ordered.add((tier.id, channel));
    return PayOrder(tradeNo: 'PKG9', payUrl: 'https://pay.test/PKG9', tier: tier, money: tier.price, credit: tier.credit);
  }

  @override
  Future<PayStatus> checkPackageOrder(String tradeNo) async => status;
}
