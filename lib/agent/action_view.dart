import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../chat/chat_controller.dart';
import '../core/action_card_surface.dart';
import '../core/sheet.dart';
import '../core/tokens.dart';
import '../core/widgets.dart';
import '../data/chat_store.dart';
import '../data/models.dart';
import 'action_log.dart';
import 'card_parser.dart';

IconData actionIcon(String fence) => switch (fence) {
  'memory' => Icons.bookmark_border_rounded,
  'kb' => Icons.menu_book_outlined,
  'plugin' => Icons.extension_outlined,
  'skill' => Icons.auto_awesome_outlined,
  'character' => Icons.auto_stories_outlined,
  'persona' => Icons.person_outline_rounded,
  'settings' => Icons.tune_rounded,
  'theme' => Icons.palette_outlined,
  'chat' => Icons.chat_bubble_outline_rounded,
  'key' => Icons.key_outlined,
  _ => Icons.check_rounded,
};

Future<void> undoAgentAction(BuildContext context, ActionLog log, String id) async {
  final failure = await log.undo(id);
  if (context.mounted && failure != null) showToast(context, failure);
}

class AgentReceiptView extends ConsumerWidget {
  const AgentReceiptView({
    super.key,
    required this.reply,
    required this.chatId,
    required this.ordinal,
    required this.card,
    required this.record,
    this.legacy,
  });

  final Msg reply;
  final String chatId;
  final int ordinal;
  final ActionCard card;
  final Map<String, dynamic> record;
  final Widget? Function(VoidCallback? confirm)? legacy;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final id = record['cardHash'] as String;
    ref.watch(actionLogProvider);
    final log = ref.read(actionLogProvider.notifier);
    final receipt = log.receipt(id);
    final status = switch (receipt?.status) {
      'applied' || 'undoing' || 'expired' => 'applied',
      'undone' => 'undone',
      'failed' || 'rollback' => 'failed',
      _ => record['status'],
    };
    final busy = ref.watch(genProvider).busy;
    final t = Tok.of(context);
    Future<void> retry() async {
      final chat = ref.read(chatsProvider.notifier).byId(chatId);
      if (chat != null) await ref.read(genProvider.notifier).retryAction(chat, reply, ordinal);
    }

    if (status == 'pending' && !busy) {
      final preview = legacy?.call(retry);
      if (preview != null) return preview;
    }
    final error = record['error'] as String?;
    final description = receipt?.description ?? record['description'] as String?;
    final title = switch (status) {
      'failed' => '没能导入：${error ?? '卡片有误'}',
      'pending' => '等待确认',
      'waiting' => '等待操作',
      _ => description ?? '操作回执',
    };
    final canUndo = status == 'applied' && receipt?.canUndo == true;
    final details = legacy?.call(null);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ActionCardSurface(
          title: title,
          icon: actionIcon(card.fence),
          saveLabel: switch (status) {
            'failed' || 'waiting' => '重试',
            'pending' => '确认',
            'undone' => '已撤销',
            _ => canUndo ? '撤销' : '已完成',
          },
          saveIcon: canUndo ? Icons.undo_rounded : null,
          prominent: canUndo && receipt!.destructive,
          onSave: switch (status) {
            'failed' || 'pending' || 'waiting' when !busy => retry,
            'applied' when canUndo && !busy => () => undoAgentAction(context, log, id),
            _ => null,
          },
          children: [
            if (status == 'applied' && receipt?.destructive == true && receipt?.canUndo == false)
              Text('撤销期限已过', style: t.rowSubtitleStyle),
          ],
        ),
        if (details != null) _ReceiptDetails(details: details),
      ],
    );
  }
}

class _ReceiptDetails extends StatefulWidget {
  const _ReceiptDetails({required this.details});
  final Widget details;

  @override
  State<_ReceiptDetails> createState() => _ReceiptDetailsState();
}

class _ReceiptDetailsState extends State<_ReceiptDetails> {
  bool _open = false;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Align(
        alignment: Alignment.centerLeft,
        child: SecondaryButton(
          label: _open ? '收起详情' : '查看详情',
          icon: _open ? Icons.expand_less_rounded : Icons.expand_more_rounded,
          onTap: () => setState(() => _open = !_open),
          neutral: true,
        ),
      ),
      if (_open) widget.details,
    ],
  );
}

Future<void> showAgentHistory(BuildContext context) =>
    showAppSheet<void>(context, (context, scroll) => _AgentHistory(scroll: scroll));

class _AgentHistory extends ConsumerWidget {
  const _AgentHistory({required this.scroll});
  final ScrollController scroll;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final entries = ref
        .watch(actionLogProvider)
        .where((entry) => const {'applied', 'undone', 'expired', 'undoing'}.contains(entry.status))
        .take(100);
    final log = ref.read(actionLogProvider.notifier);
    final local = MaterialLocalizations.of(context);
    return ListView(
      controller: scroll,
      padding: const EdgeInsets.fromLTRB(Tok.pageInset, 0, Tok.pageInset, 24),
      children: [
        const SheetHandle(),
        SheetSection(
          title: 'AI 做过的事',
          padding: 0,
          children: [
            if (entries.isEmpty) const SheetListRow(title: '还没有操作记录', chevron: false),
            for (final entry in entries)
              SheetListRow(
                icon: actionIcon(entry.fence),
                title: entry.description,
                chevron: false,
                subtitle:
                    '${local.formatShortDate(entry.at)} · ${local.formatTimeOfDay(TimeOfDay.fromDateTime(entry.at))}',
                enabled: entry.status != 'undone',
                value: entry.status == 'undone'
                    ? '已撤销'
                    : entry.canUndo
                    ? '撤销'
                    : '撤销期限已过',
                onTap: entry.canUndo ? () => undoAgentAction(context, log, entry.id) : null,
              ),
          ],
        ),
      ],
    );
  }
}
