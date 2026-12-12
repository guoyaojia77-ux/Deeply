import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/sheet.dart';
import '../core/tokens.dart';
import '../core/widgets.dart';

/// Deeply 交流群：QQ 群长期有效，微信群二维码只有 7 天。
///
/// 微信群二维码过期后整段不再显示（扫不进的图不给人看），只留 QQ 群。
/// 换新的微信群二维码时，同时换掉 assets/community/wechat_group.png 和 [kWechatGroupQrExpires]。
const kQqGroupQrAsset = 'assets/community/qq_group.jpg';
const kQqGroupNumber = '1138093890';
const kWechatGroupQrAsset = 'assets/community/wechat_group.png';

/// 微信群二维码上写的「12月19日前有效」：到这一刻就算过期。
final kWechatGroupQrExpires = DateTime(2026, 12, 19);

/// 微信群二维码现在还能不能扫。[now] 只给测试用。
bool wechatGroupQrValid([DateTime? now]) => (now ?? DateTime.now()).isBefore(kWechatGroupQrExpires);

/// 关于页那一行的说明：现在有哪些群可加。
String communityGroupsLabel([DateTime? now]) => wechatGroupQrValid(now) ? 'QQ 群、微信群' : 'QQ 群';

Future<void> showWechatGroupSheet(BuildContext context, {String? reason}) =>
    showAppSheet<void>(context, (ctx, scroll) => _CommunitySheet(scroll: scroll, reason: reason));

class _CommunitySheet extends StatelessWidget {
  const _CommunitySheet({required this.scroll, this.reason});
  final ScrollController scroll;

  /// 从哪儿引过来的，一句话说明为什么要进群（比如充值页的微信支付）。
  final String? reason;

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final until = '${kWechatGroupQrExpires.month} 月 ${kWechatGroupQrExpires.day} 日';
    final hint = t.rowSubtitleStyle.copyWith(color: t.label2, height: 1.5);
    Widget qr(String asset) => ClipRRect(
          borderRadius: BorderRadius.circular(t.controlCorner),
          child: Image.asset(asset, fit: BoxFit.contain),
        );
    return ListView(
      controller: scroll,
      padding: const EdgeInsets.fromLTRB(Tok.pageInset, 0, Tok.pageInset, 24),
      children: [
        const SheetHeader(title: 'Deeply 交流群', horizontalPadding: 0),
        if (reason case final r?) ...[
          Text(r, style: t.rowTitleStyle),
          const SizedBox(height: 12),
        ],
        SheetSection(
          title: 'QQ 群',
          children: [
            qr(kQqGroupQrAsset),
            const SizedBox(height: 10),
            Text('截图后用 QQ「扫一扫」从相册选这张图，或者在 QQ 里搜群号 $kQqGroupNumber。', style: hint),
            const SizedBox(height: 10),
            Align(
              alignment: Alignment.centerLeft,
              child: SecondaryButton(
                label: '复制群号',
                onTap: () {
                  Clipboard.setData(const ClipboardData(text: kQqGroupNumber));
                  HapticFeedback.selectionClick();
                  showToast(context, '已复制群号 $kQqGroupNumber，去 QQ 里搜一搜');
                },
              ),
            ),
          ],
        ),
        if (wechatGroupQrValid())
          SheetSection(
            title: '微信群',
            children: [
              qr(kWechatGroupQrAsset),
              const SizedBox(height: 10),
              Text('截图后用微信「扫一扫」从相册选这张图。这张二维码 $until前有效，过期了就加上面的 QQ 群。', style: hint),
            ],
          ),
      ],
    );
  }
}
