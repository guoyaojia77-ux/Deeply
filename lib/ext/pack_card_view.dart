import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/action_card_surface.dart';
import '../core/card_json.dart';
import '../core/tokens.dart';
import '../core/widgets.dart';
import 'skill_pack.dart';

final _pluginFence = cardFence('deeply-plugin');

CardParts? splitPluginCard(String text) =>
    splitCard(text, _pluginFence, (card) {
      final name = card['name'];
      final actions = card['actions'];
      return name is String &&
          name.trim().isNotEmpty &&
          actions is List &&
          actions.isNotEmpty &&
          actions.every(
            (action) =>
                action is Map &&
                action['prompt'] is String &&
                (action['prompt'] as String).trim().isNotEmpty,
          );
    });

class PluginCardView extends StatelessWidget {
  const PluginCardView({super.key, required this.card, required this.cardKey, this.detailOnly = false, this.onConfirm});

  final Map<String, dynamic> card;
  final String cardKey;
  final bool detailOnly;
  final VoidCallback? onConfirm;

  @override
  Widget build(BuildContext context) => PackCardView(
    cardKey: cardKey,
    detailOnly: detailOnly,
    onConfirm: onConfirm,
    pack: SkillPack.fromJson({
      'name': (card['name'] as String).trim(),
      for (final field in [
        'description',
        'author',
        'greeting',
        'prompt',
        'actions',
      ])
        if (card.containsKey(field)) field: card[field],
    }, id: ''),
  );
}

class PackCardView extends ConsumerWidget {
  const PackCardView({super.key, required this.pack, required this.cardKey, this.detailOnly = false, this.onConfirm});

  final SkillPack pack;
  final String cardKey;
  final bool detailOnly;
  final VoidCallback? onConfirm;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Tok.of(context);
    final store = ref.watch(skillStoreProvider);
    ref.watch(skillsProvider);
    final saved = store.savedCard(cardKey, pack) != null;
    final kind = pack.isPlugin ? '插件' : '技能';

    void save() {
      final skills = ref.read(skillsProvider.notifier);
      try {
        final added = store.addFromCard(cardKey, pack);
        if (added == null) return;
        skills.refresh();
        HapticFeedback.lightImpact();
        showToast(
          context,
          pack.isPlugin ? '已添加，在输入框 ＋ 里' : '已添加「${pack.name}」，在「技能与插件」里',
          action: '撤销',
          onAction: () async {
            try {
              await store.remove(added.id);
              skills.refresh();
            } catch (_) {
              if (context.mounted) showToast(context, '没撤销成功，再试一次');
            }
          },
        );
      } catch (_) {
        showToast(context, '$kind没存好，再试一次');
      }
    }

    Widget field(String text, {bool title = false}) => Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Text(
        text,
        style: TextStyle(
          fontSize: title ? Tok.actionSize : Tok.captionSize,
          color: title ? t.label : t.label2,
          fontWeight: title ? FontWeight.w500 : FontWeight.w400,
          height: 1.5,
        ),
      ),
    );

    return ActionCardSurface(
      title: pack.name,
      icon: pack.isPlugin
          ? Icons.extension_outlined
          : Icons.auto_awesome_outlined,
      saveLabel: saved && onConfirm == null ? '已存入' : '添加到$kind',
      hideSave: detailOnly,
      onSave: onConfirm ?? (saved ? null : save),
      children: [
        if (pack.description.isNotEmpty) field(pack.description),
        if (pack.author.isNotEmpty) field('作者：${pack.author}'),
        if (pack.greeting.isNotEmpty) field('开场白：${pack.greeting}'),
        if (pack.prompt.isNotEmpty) field(pack.prompt),
        for (final action in pack.actions) ...[
          field(action.name, title: true),
          if (action.sub.isNotEmpty) field(action.sub),
          field(action.prompt),
        ],
      ],
    );
  }
}
