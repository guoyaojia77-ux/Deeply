/// 站点在线充值（套餐直充）的数据：档位、订单、订单状态。不含 HTTP，不含界面。
///
/// 链路（合作方的支付网关，挂在站点的 `/pay-api/` 下）：
///   1. `POST {站点}/pay-api/api/pay/package`，表单 `{tier, channel, token}`，
///      网关按**它自己的档位表**算价、落单，回 `{code, out_trade_no, payurl, money, credit_usd, tier}`；
///   2. 用系统浏览器打开 `payurl`（手机上会唤起微信 / 支付宝）；
///   3. 轮询 `GET {站点}/pay-api/api/pay/status?out_trade_no=…`，`status` 为 `paid` 即到账。
///
/// 价格只有网关说了算：下单只发 tier，客户端传的金额网关不认。
library;

/// 一个充值档位。
class PayTier {
  const PayTier(this.id, this.price, this.credit);

  /// 网关的档位标识，下单只发它。
  final String id;

  /// 实付（元）。
  final double price;

  /// 到账额度（含赠送）。
  final double credit;

  double get gift => credit - price;
}

/// 档位表。
///
/// 网关没有「列出档位」的接口（2026-12-12 实测 `/pay-api/api/pay/tiers`、`/packages` 都是 404），
/// 所以这张表只能放在客户端，和网关 `PACKAGE_TIERS` 手工对齐（来源：合作方 2.0.3 的同名表）。
/// 它只用来**下单前展示**；下单后一律以网关回的 [PayOrder.money] / [PayOrder.credit] 为准，
/// 两边不一致时界面显示网关的数，不显示这张表的。
const kPayTiers = <PayTier>[
  PayTier('t5', 5.00, 5.20),
  PayTier('t999', 9.99, 10.99),
  PayTier('t20', 20.00, 23.00),
  PayTier('t50', 50.00, 58.00),
];

/// 支付渠道。
class PayChannel {
  const PayChannel(this.id, this.label, {this.available = true});

  /// 网关认的值。
  final String id;
  final String label;

  /// 现在能不能在线付。不能的渠道照样列出来，选中后引导用户进交流群人工处理。
  final bool available;
}

/// 渠道表。微信在线支付目前走不通（作者 2026-12-12 确认），先标不可用，
/// 充值页选到它时引导进微信群；哪天网关的微信通了，把 available 改回 true 即可。
const kPayChannels = <PayChannel>[
  PayChannel('alipay', '支付宝'),
  PayChannel('wxpay', '微信', available: false),
];

/// 网关落好的一笔单。
class PayOrder {
  const PayOrder({
    required this.tradeNo,
    required this.payUrl,
    required this.tier,
    this.money,
    this.credit,
  });

  /// 网关订单号（形如 PKG…），轮询用。
  final String tradeNo;

  /// 收银台地址，直接打开。
  final String payUrl;

  /// 下单时选的档位（展示兜底用）。
  final PayTier tier;

  /// 网关算出的实付；网关没回就是 null。
  final double? money;

  /// 网关算出的到账额度；网关没回就是 null。
  final double? credit;

  /// 界面显示的实付 / 到账：网关说了就用网关的。
  double get shownMoney => money ?? tier.price;
  double get shownCredit => credit ?? tier.credit;

  /// 网关回的数和客户端档位表对不上（说明表该更新了）。
  bool get tableDrift =>
      (money != null && (money! - tier.price).abs() > .001) ||
      (credit != null && (credit! - tier.credit).abs() > .001);

  factory PayOrder.fromGateway(Map<String, dynamic> j, PayTier tier) {
    double? num_(Object? v) => v is num ? v.toDouble() : double.tryParse('${v ?? ''}');
    return PayOrder(
      tradeNo: '${j['out_trade_no'] ?? ''}'.trim(),
      payUrl: '${j['payurl'] ?? ''}'.trim(),
      tier: tier,
      money: num_(j['money']),
      credit: num_(j['credit_usd']),
    );
  }
}

/// 订单状态。网关只说 pending / paid / failed；查不到单（刚落单还没进库）当 pending。
enum PayStatus { pending, paid, failed }

PayStatus payStatusOf(Map<String, dynamic> j) {
  if (j['code'] is num && (j['code'] as num).toInt() != 1) return PayStatus.pending;
  return switch ('${j['status'] ?? ''}') {
    'paid' || 'success' => PayStatus.paid,
    'failed' => PayStatus.failed,
    _ => PayStatus.pending,
  };
}

/// 网关错误码 → 人话。未知码原样带上，别吞掉。
String payGatewayMessage(String code) => switch (code) {
      'invalid_tier' => '金额档位不对，请重新选一档',
      'invalid_channel' => '这个支付方式走不通，换微信或支付宝',
      'auth_failed' => '支付网关认不出当前登录',
      'create_failed' => '下单没成功，稍后再试一次',
      'order_already_paid' => '这笔订单已经付过了，余额稍后到账',
      'order_not_found' => '查不到这笔订单',
      '' => '支付网关拒绝了这次下单',
      _ => '下单失败：$code',
    };
