import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../auth/auth_store.dart';
import '../auth/login_screen.dart';
import '../core/config.dart';
import '../core/sheet.dart';
import '../core/tokens.dart';
import '../core/widgets.dart';
import 'entry_rows.dart';

/// 充值窗口：上面是余额，中间去商店买码，下面填兑换码，最底下一枚鲸鱼蓝大按钮。
///
/// 站点没有可拉的套餐表，档位只写在说明里（选了也不影响兑换），付完款拿到兑换码回来兑，
/// 所以这里不编造价格接口，也不做营销样式。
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

class _RechargeSheetState extends ConsumerState<_RechargeSheet> {
  final _code = TextEditingController();
  bool _busy = false;
  bool _syncing = false;
  bool _stale = false;
  String? _msg;
  bool _ok = false;

  @override
  void initState() {
    super.initState();
    _refreshQuota();
  }

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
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
              SheetSection(
                padding: 0,
                children: [
                  SheetListRow(
                    icon: Icons.storefront_outlined,
                    title: '去商店买兑换码',
                    subtitle: '有 5 / 20 / 50 / 100 额度几档，价格以商店为准',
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
}
