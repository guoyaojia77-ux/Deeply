import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../auth/auth_store.dart';
import '../auth/login_screen.dart';
import '../core/config.dart';
import '../core/seg.dart';
import '../core/sheet.dart';
import '../core/tokens.dart';
import '../core/widgets.dart';
import '../pay/pay_api.dart';
import 'community_sheet.dart';
import 'entry_rows.dart';

/// 充值窗口：余额 → 在线支付（四档 + 微信/支付宝，付完自动到账）→ 去商店买码 → 兑换码，
/// 最底下一枚鲸鱼蓝大按钮是「兑换」。
///
/// 在线支付走站点的支付网关（lib/pay/pay_api.dart）：下单只发档位，价格以网关为准；
/// 下单后显示的是网关回的金额，不是客户端档位表的。
Future<void> showRechargeSheet(BuildContext context) {
  final session = ProviderScope.containerOf(context, listen: false).read(authProvider);
  if (session?.hasCredential != true) {
    return Navigator.of(context)
        .push<void>(MaterialPageRoute(fullscreenDialog: true, builder: (_) => const LoginScreen()));
  }
  return showAppSheet(context, (ctx, scroll) => _RechargeSheet(scroll: scroll), avoidKeyboard: true);
}

class _RechargeSheet extends ConsumerStatefulWidget {
  const _RechargeSheet({required this.scroll});
  final ScrollController scroll;

  @override
  ConsumerState<_RechargeSheet> createState() => _RechargeSheetState();
}

class _RechargeSheetState extends ConsumerState<_RechargeSheet> with WidgetsBindingObserver {
  final _code = TextEditingController();

  // ── 在线支付 ──
  static const _pollEvery = Duration(seconds: 2);
  static const _pollFor = Duration(minutes: 3);
  String _tierId = 't20';
  String _channel = kPayChannels.firstWhere((c) => c.available).id;
  bool _ordering = false;
  PayOrder? _order;
  PayStatus _payStatus = PayStatus.pending;
  Timer? _poll;
  DateTime? _pollUntil;
  bool _polling = false;
  String? _payMsg; // 下单 / 打开支付页的报错，原话显示
  String? _pollErr; // 最近一次查到账状态失败的原因；下一次查成功就清掉
  bool _pollTimedOut = false;

  PayTier get _tier => kPayTiers.firstWhere((e) => e.id == _tierId);
  PayChannel get _payChannel => kPayChannels.firstWhere((c) => c.id == _channel);
  bool _busy = false;
  bool _syncing = false;
  bool _stale = false;
  String? _msg;
  bool _ok = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refreshQuota();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _poll?.cancel();
    _code.dispose();
    super.dispose();
  }

  /// 从微信 / 支付宝付完切回来，马上查一次，不等下一个轮询点；超时了也重新等一轮。
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _order != null && _payStatus == PayStatus.pending) {
      _startPolling();
    }
  }

  Future<void> _onlinePay() async {
    if (_ordering) return;
    HapticFeedback.selectionClick();
    _poll?.cancel();
    setState(() {
      _ordering = true;
      _order = null;
      _payStatus = PayStatus.pending;
      _payMsg = null;
      _pollErr = null;
      _pollTimedOut = false;
    });
    try {
      final order = await ref.read(authProvider.notifier).createPackageOrder(_tier, _channel);
      if (!mounted) return;
      setState(() => _order = order);
      await _openCashier();
      _startPolling();
    } catch (e) {
      if (mounted) setState(() => _payMsg = authErrorText(e));
    } finally {
      if (mounted) setState(() => _ordering = false);
    }
  }

  /// 打开收银台。打不开就把网址原样告诉用户，订单照样在等。
  Future<void> _openCashier() async {
    final order = _order;
    if (order == null) return;
    final uri = Uri.tryParse(order.payUrl);
    var ok = false;
    String? why;
    if (uri != null) {
      try {
        ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
      } catch (e) {
        why = '$e';
      }
    }
    if (!ok && mounted) {
      setState(() => _payMsg = '没打开支付页${why == null ? '' : '（$why）'}。网址是 ${order.payUrl}');
    }
  }

  void _startPolling() {
    final order = _order;
    if (order == null) return;
    _pollUntil = DateTime.now().add(_pollFor);
    if (_pollTimedOut) setState(() => _pollTimedOut = false);
    _poll?.cancel();
    _poll = Timer.periodic(_pollEvery, (_) => _checkOrder(order.tradeNo));
    _checkOrder(order.tradeNo);
  }

  Future<void> _checkOrder(String tradeNo) async {
    if (_polling || !mounted || _order?.tradeNo != tradeNo) return;
    if (DateTime.now().isAfter(_pollUntil ?? DateTime.now())) {
      _poll?.cancel();
      setState(() => _pollTimedOut = true);
      return;
    }
    _polling = true;
    try {
      final status = await ref.read(authProvider.notifier).checkPackageOrder(tradeNo);
      if (!mounted || _order?.tradeNo != tradeNo) return;
      setState(() {
        _payStatus = status;
        _pollErr = null;
      });
      if (status != PayStatus.pending) {
        _poll?.cancel();
        if (status == PayStatus.paid) {
          HapticFeedback.selectionClick();
          await _refreshQuota();
        }
      }
    } catch (e) {
      // 单次查不到不停轮询（网络抖一下很常见），但原因留着，超时时一起告诉用户。
      if (mounted) setState(() => _pollErr = '查到账状态失败：${authErrorText(e)}');
    } finally {
      _polling = false;
    }
  }

  Future<void> _refreshQuota() async {
    if (ref.read(authProvider) == null || _syncing) return;
    setState(() => _syncing = true);
    try {
      await ref.read(authProvider.notifier).refreshQuota();
    } finally {
      if (mounted) {
        setState(() {
          _syncing = false;
          _stale = ref.read(authSyncErrorProvider) != null;
        });
      }
    }
  }

  Future<void> _paste() async {
    final d = await Clipboard.getData(Clipboard.kTextPlain);
    final text = (d?.text ?? '').trim();
    if (text.isEmpty) {
      if (!mounted) return;
      setState(() {
        _ok = false;
        _msg = '剪贴板是空的，先把买到的兑换码复制下来';
      });
      return;
    }
    _code.text = text.replaceAll(RegExp(r'\s+'), '');
    setState(() {
      _ok = false;
      _msg = null;
    });
  }

  Future<void> _redeem() async {
    if (_busy) return;
    final code = _code.text.replaceAll(RegExp(r'[\s\u3000]+'), '');
    FocusScope.of(context).unfocus();
    if (code.isEmpty) {
      setState(() {
        _ok = false;
        _msg = '先把兑换码粘进来';
      });
      return;
    }
    setState(() {
      _busy = true;
      _ok = false;
      _msg = null;
    });
    try {
      final usd = await ref.read(authProvider.notifier).redeemCode(code);
      if (!mounted) return;
      _code.clear();
      setState(() {
        _ok = true;
        _msg = usd > 0 ? '已兑换 ${usd.toStringAsFixed(usd >= 1 ? 2 : 4)}，余额已到账' : '兑换成功，余额已到账';
      });
      HapticFeedback.selectionClick();
      await _refreshQuota();
    } catch (e) {
      if (!mounted) return;
      final shown = code.length > 6 ? '${code.substring(0, 6)}…' : code;
      setState(() {
        _ok = false;
        _msg = '${authErrorText(e)}（你贴的码：$shown）';
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openShop() async {
    HapticFeedback.selectionClick();
    showToast(context, '商店是第三方平台，买完会给你一串兑换码，回来粘到下面', bottom: 24);
    final ok = await launchUrl(Uri.parse(kShopUrl), mode: LaunchMode.inAppBrowserView).catchError((_) => false);
    if (!ok && mounted) showToast(context, '没打开浏览器。网址是 $kShopUrl');
  }

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final session = ref.watch(authProvider);
    final remain = session?.remainingUsd ?? 0;
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;

    return Column(
      children: [
        Expanded(
          child: ListView(
            controller: widget.scroll,
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: const EdgeInsets.fromLTRB(Tok.pageInset, 0, Tok.pageInset, 8),
            children: [
              const SheetHeader(title: '充值', horizontalPadding: 0),
              SheetSection(
                padding: 0,
                children: [
                  SheetListRow(
                    icon: Icons.account_balance_wallet_outlined,
                    title: session == null ? '登录后可兑换' : '余额',
                    value: session == null ? null : remain.toStringAsFixed(2),
                    subtitle: _stale ? '余额没同步上，点这里重试。' : (session != null && remain <= .5 ? '余额快用完了。' : null),
                    trailing: Icon(Icons.refresh_rounded, color: t.label3, size: Tok.rowIconSize),
                    onTap: session == null || _syncing ? null : _refreshQuota,
                  ),
                ],
              ),
              _onlinePaySection(t),
              SheetSection(
                padding: 0,
                children: [
                  SheetListRow(
                    icon: Icons.storefront_outlined,
                    title: '去商店买兑换码',
                    // 商店是第三方，价目自己定；不在这里复述档位，免得和上面的在线支付混成一张价目表。
                    subtitle: '买完会给你一串兑换码，回来粘到下面；价格以商店为准',
                    onTap: _openShop,
                  ),
                ],
              ),
              SheetSection(
                title: '兑换码',
                children: [
                  TextField(
                    controller: _code,
                    autocorrect: false,
                    enableSuggestions: false,
                    style: t.fieldStyle,
                    decoration: fieldDeco(context, '输入兑换码').copyWith(
                      suffixIcon: SecondaryButton(label: '粘贴', neutral: true, onTap: _paste),
                    ),
                    onSubmitted: (_) => _redeem(),
                  ),
                  if (_msg case final message?) ...[
                    const SizedBox(height: 8),
                    Text(message, style: t.rowSubtitleStyle.copyWith(color: _ok ? t.label2 : t.seal)),
                  ],
                ],
              ),
            ],
          ),
        ),
        if (keyboard == 0)
          SafeArea(
            top: false,
            minimum: const EdgeInsets.fromLTRB(Tok.pageInset, 0, Tok.pageInset, 16),
            child: PrimaryPill(label: _busy ? '兑换中…' : '兑换', onTap: _redeem, busy: _busy),
          ),
      ],
    );
  }

  Widget _onlinePaySection(Tok t) {
    final order = _order;
    final waiting = order != null && _payStatus == PayStatus.pending;
    final locked = _ordering || waiting && !_pollTimedOut;
    final tier = _tier;
    return SheetSection(
      title: '在线支付',
      foot: '付完回到这里，余额自动到账，不用再换兑换码。金额与到账额度以支付网关为准。',
      children: [
        Seg<String>(
          items: [for (final e in kPayTiers) (e.id, '${_yuan(e.price)}元')],
          value: _tierId,
          enabled: !locked,
          onChanged: (v) => setState(() => _tierId = v),
        ),
        const SizedBox(height: 12),
        _TierValueCard(price: order?.shownMoney ?? tier.price, credit: order?.shownCredit ?? tier.credit),
        const SizedBox(height: 12),
        Seg<String>(
          items: [for (final c in kPayChannels) (c.id, c.available ? c.label : '${c.label}（进群充）')],
          value: _channel,
          enabled: !locked,
          onChanged: (v) => setState(() => _channel = v),
        ),
        const SizedBox(height: 12),
        if (!_payChannel.available)
          _ChannelUnavailable(label: _payChannel.label)
        else if (order != null && _payStatus == PayStatus.paid)
          _PayLine(icon: Icons.check_circle_rounded, color: t.accent, text: '已到账 ¥${_yuan(order.shownCredit)}，余额已刷新')
        else ...[
          PrimaryButton(
            label: _ordering
                ? '正在下单…'
                : waiting && !_pollTimedOut
                    ? '等待付款…'
                    : '在线支付 ¥${_yuan(tier.price)} · 到账 ¥${_yuan(tier.credit)}',
            icon: Icons.payments_outlined,
            onTap: locked ? null : _onlinePay,
          ),
          if (waiting) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: Text(
                    _pollTimedOut ? '还没查到这笔付款（订单 ${order.tradeNo}）。已付款就等一会儿再刷新余额；没付可以重新下单。' : '订单 ${order.tradeNo}，付完切回来就会到账',
                    style: t.rowSubtitleStyle.copyWith(color: t.label2),
                  ),
                ),
                SecondaryButton(label: _pollTimedOut ? '再查一次' : '重新打开支付页', neutral: true, onTap: _pollTimedOut ? _startPolling : _openCashier),
              ],
            ),
          ],
          if (order != null && _payStatus == PayStatus.failed) ...[
            const SizedBox(height: 8),
            Text('支付网关说这笔支付失败了（订单 ${order.tradeNo}），可以重新下单', style: t.rowSubtitleStyle.copyWith(color: t.seal)),
          ],
        ],
        if (order != null && order.tableDrift) ...[
          const SizedBox(height: 8),
          Text('这一档的金额以支付网关为准：付 ¥${_yuan(order.shownMoney)}，到账 ¥${_yuan(order.shownCredit)}',
              style: t.rowSubtitleStyle.copyWith(color: t.label2)),
        ],
        if (_pollErr case final m? when _payStatus == PayStatus.pending) ...[
          const SizedBox(height: 8),
          Text(m, style: t.rowSubtitleStyle.copyWith(color: t.seal)),
        ],
        if (_payMsg case final m?) ...[
          const SizedBox(height: 8),
          Text(m, style: t.rowSubtitleStyle.copyWith(color: t.seal)),
        ],
      ],
    );
  }
}

/// 金额文案：整数不带小数尾巴（5 / 20 / 50），9.99 保留两位。
String _yuan(double v) {
  final s = v.toStringAsFixed(2);
  return s.endsWith('.00') ? s.substring(0, s.length - 3) : s;
}

/// 当前档位：付多少、到账多少、多送多少，一眼看清。
class _TierValueCard extends StatelessWidget {
  const _TierValueCard({required this.price, required this.credit});
  final double price, credit;

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final gift = credit - price;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: t.accent.withValues(alpha: t.dark ? .16 : .08),
        borderRadius: BorderRadius.circular(t.controlCorner),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text('付 ¥${_yuan(price)}', style: t.rowTitleStyle.copyWith(fontWeight: FontWeight.w600)),
              const SizedBox(width: 6),
              Text('到账', style: t.rowSubtitleStyle),
              const SizedBox(width: 4),
              Expanded(
                child: Text('¥${_yuan(credit)}', style: t.rowTitleStyle.copyWith(fontWeight: FontWeight.w700, color: t.accent)),
              ),
              if (gift > .001) Text('多送 ¥${_yuan(gift)}', style: t.rowSubtitleStyle.copyWith(color: t.accent)),
            ],
          ),
          const SizedBox(height: 6),
          Text('多充多送 · 到账额度直接进账户，随时用来聊天、画图', style: t.rowSubtitleStyle.copyWith(color: t.label2)),
        ],
      ),
    );
  }
}

/// 选了暂时不能在线付的渠道：说清楚，给进群的入口，不给一个点了必失败的支付按钮。
class _ChannelUnavailable extends StatelessWidget {
  const _ChannelUnavailable({required this.label});
  final String label;

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('$label在线支付暂时用不了。想用$label付，进 Deeply 交流群找群主充值；也可以换支付宝在线付。',
            style: t.rowSubtitleStyle.copyWith(color: t.label2, height: 1.5)),
        const SizedBox(height: 10),
        PrimaryButton(
          label: '加入交流群',
          icon: Icons.forum_outlined,
          onTap: () => showWechatGroupSheet(context, reason: '$label充值请进群找群主，付完余额直接加到你的账号上。'),
        ),
      ],
    );
  }
}

class _PayLine extends StatelessWidget {
  const _PayLine({required this.icon, required this.color, required this.text});
  final IconData icon;
  final Color color;
  final String text;

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    return Row(
      children: [
        Icon(icon, color: color, size: Tok.rowIconSize),
        const SizedBox(width: 8),
        Expanded(child: Text(text, style: t.rowTitleStyle)),
      ],
    );
  }
}
