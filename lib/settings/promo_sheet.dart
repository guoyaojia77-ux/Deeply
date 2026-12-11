import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/settings.dart';
import '../core/sheet.dart';
import '../core/tokens.dart';
import '../core/widgets.dart';
import 'entry_rows.dart';
import 'recharge_sheet.dart';

/// 限时活动：12.7 之前充过值的账户，站内 DeepSeek 免费用。
///
/// 只给「还没看过」的用户弹一次，看过就落 promoSeen，不再打扰。
/// 入口另有一个常驻项在设置页，关掉弹窗的人回头还能找到。
const kPromoDeadline = '12.7';

/// 活动截止时间（本地时区 12.7 23:59:59）。
final DateTime kPromoEnd = DateTime(2026, 12, 7, 23, 59, 59);

/// 启动后自动检查要不要弹。调用方负责等一帧，别压在启动图上。
Future<void> maybeShowPromo(BuildContext context, WidgetRef ref) async {
  if (ref.read(settingsProvider).promoSeen || DateTime.now().isAfter(kPromoEnd)) {
    return;
  }
  if (ModalRoute.of(context)?.isCurrent != true) return;
  ref.read(settingsProvider.notifier).update((s) => s.copyWith(promoSeen: true));
  await showPromoSheet(context);
}

/// 弹活动窗口。关掉或点了按钮都算看过。
Future<void> showPromoSheet(BuildContext context) =>
    showAppSheet(context, (ctx, scroll) => _PromoSheet(scroll: scroll), size: .45);

class _PromoSheet extends ConsumerStatefulWidget {
  const _PromoSheet({required this.scroll});
  final ScrollController scroll;

  @override
  ConsumerState<_PromoSheet> createState() => _PromoSheetState();
}

class _PromoSheetState extends ConsumerState<_PromoSheet> {
  /// 剩余天数每分钟刷一次就够，不需要每秒重建。
  late final Timer _tick = Timer.periodic(const Duration(minutes: 1), (_) {
    if (mounted) setState(() {});
  });

  @override
  void dispose() {
    _tick.cancel();
    super.dispose();
  }

  int get _daysLeft {
    final d = kPromoEnd.difference(DateTime.now());
    if (d.isNegative) return 0;
    // 按自然日算：今天到截止还剩几个整天；不足一天也显示 1 天，不要提前说「已结束」
    final days = d.inDays;
    return days < 1 ? 1 : days;
  }

  void _markSeen() => ref.read(settingsProvider.notifier).update((s) => s.copyWith(promoSeen: true));

  void _close() {
    _markSeen();
    Navigator.pop(context);
  }

  Future<void> _goTopUp() async {
    _markSeen();
    final nav = Navigator.of(context);
    nav.pop();
    await showRechargeSheet(nav.context);
  }

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final days = _daysLeft;

    return Column(
      children: [
        Expanded(
          child: ListView(
            controller: widget.scroll,
            padding: const EdgeInsets.symmetric(horizontal: Tok.pageInset),
            children: [
              const SheetHeader(title: '限时活动', horizontalPadding: 0),
              const SizedBox(height: 8),
              Text('站内 DeepSeek 免费用', style: t.rowTitleStyle.copyWith(fontWeight: FontWeight.w500)),
              const SizedBox(height: 6),
              Text(days == 0 ? '活动已结束' : '截止 $kPromoDeadline · 还剩 $days 天', style: t.sectionLabelStyle),
              const SizedBox(height: 20),
              Text('$kPromoDeadline 前充过值（含兑换码），登录后就可以免费使用站内 DeepSeek。其他模型照常扣余额。', style: t.rowSubtitleStyle),
              const SizedBox(height: 10),
              Text('符合条件的账户会自动生效。', style: t.rowSubtitleStyle),
            ],
          ),
        ),
        SafeArea(
          top: false,
          minimum: const EdgeInsets.fromLTRB(Tok.pageInset, 8, Tok.pageInset, 16),
          child: Column(
            children: [
              SecondaryButton(label: '以后再说', neutral: true, onTap: _close),
              PrimaryPill(label: '去充值', onTap: _goTopUp),
            ],
          ),
        ),
      ],
    );
  }
}
