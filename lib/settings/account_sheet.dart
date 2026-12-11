import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../auth/auth_store.dart';
import '../auth/login_screen.dart';
import '../core/config.dart';
import '../core/sheet.dart';
import '../core/tokens.dart';
import '../core/widgets.dart';

/// 已登录时的账户页：头像、昵称、邮箱，下面刷新资料 / 退出登录。
Future<void> showAccountSheet(BuildContext context) =>
    showAppSheet(context, (ctx, scroll) => _AccountSheet(scroll: scroll), size: .48);

class _AccountSheet extends ConsumerStatefulWidget {
  const _AccountSheet({required this.scroll});
  final ScrollController scroll;

  @override
  ConsumerState<_AccountSheet> createState() => _AccountSheetState();
}

class _AccountSheetState extends ConsumerState<_AccountSheet> {
  bool _busy = false;
  bool _leaving = false;

  Future<void> _refresh() async {
    if (_busy) return;
    setState(() => _busy = true);
    await ref.read(authProvider.notifier).refresh();
    if (!mounted) return;
    setState(() => _busy = false);
    final err = ref.read(authSyncErrorProvider);
    showToast(context, err == null ? '已刷新' : '没刷新上：$err');
  }

  void _confirmLogout() {
    final auth = ref.read(authProvider.notifier);
    final session = ref.read(authProvider);
    if (session == null || _leaving) return;
    final site = ref.read(endpointProvider).siteBase;
    final container = ProviderScope.containerOf(context, listen: false);
    final root = Navigator.of(context, rootNavigator: true);
    setState(() => _leaving = true);
    showToast(
      context,
      '即将退出登录',
      action: '撤销',
      onAction: () {
        if (mounted) setState(() => _leaving = false);
      },
      onExpire: () async {
        final current = container.read(authProvider);
        if (current == null ||
            current.userId != session.userId ||
            current.email != session.email ||
            container.read(endpointProvider).siteBase != site) {
          if (mounted) setState(() => _leaving = false);
          return;
        }
        await auth.logout();
        if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
        root
          ..pop()
          ..push(MaterialPageRoute(fullscreenDialog: true, builder: (_) => const LoginScreen()));
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final session = ref.watch(authProvider);
    final syncError = ref.watch(authSyncErrorProvider);

    return ListView(
      controller: widget.scroll,
      padding: const EdgeInsets.fromLTRB(Tok.pageInset, 0, Tok.pageInset, 24),
      children: [
        const SheetHeader(title: '账户', horizontalPadding: 0),
        SheetSection(
          padding: 0,
          children: [
            SheetListRow(
              icon: Icons.account_circle_outlined,
              title: session?.displayName ?? '还没登录',
              subtitle: session?.email.isNotEmpty == true ? session!.email : null,
            ),
            if (session != null) ...[
              SheetListRow(
                icon: Icons.account_balance_wallet_outlined,
                title: '余额',
                value: session.remainingUsd.toStringAsFixed(2),
                subtitle: syncError == null ? null : '余额没同步上，可以刷新再试。',
              ),
              SheetListRow(
                icon: Icons.refresh_rounded,
                title: _busy ? '刷新中…' : '刷新资料',
                onTap: _busy || _leaving ? null : _refresh,
              ),
            ],
          ],
        ),
        if (session != null) ...[
          Text('登录信息留在这台手机里，也不会写进备份。', style: t.rowSubtitleStyle),
          const SizedBox(height: 12),
          if (!_leaving && !_busy)
            ArmButton(label: '退出登录', armedLabel: '再点一次退出', icon: Icons.logout_rounded, onConfirm: _confirmLogout),
        ],
      ],
    );
  }
}
