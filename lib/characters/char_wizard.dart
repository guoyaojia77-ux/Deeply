import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../chat/chat_controller.dart';
import '../chat/message_view.dart' show TypingDots;
import '../core/card_json.dart';
import '../core/shield_vault.dart';
import '../core/tokens.dart';
import '../core/widgets.dart';
import '../data/characters.dart';
import '../ext/skill_pack.dart';
import 'card_import.dart';

/// 「聊着建角色」：用户用大白话聊，AI 一步步问，最后在回复里附一张角色卡，
/// App 把它画成卡片，用户点一下就建好。用户全程看不到 JSON。
const charWizardId = 'builtin_char_wizard';

SkillPack get charWizard => SkillPack(
  id: charWizardId,
  name: '捏角色',
  description: '和 AI 聊着做一个演故事用的角色',
  greeting:
      '想做一个什么样的角色？随便说说就行，比如「嘴硬心软的剑客师兄」「咖啡店里话很少的店长」。\n\n'
      '我会一步步问你，最后帮你写好，点一下就能拿去演故事。',
  prompt: ShieldVault.text('char_wizard_prompt'),
);

final _cardRe = cardFence('deeply-character');

CardParts? splitCharCard(String text) => splitCard(
  text,
  _cardRe,
  (card) => '${card['name'] ?? ''}'.trim().isNotEmpty,
);

/// 这次打开 App 以来，哪张卡已经建成了哪个角色（卡片按钮变成「去演故事」）。
final _made = <String, String>{};

/// 回复里的角色卡：名字、简介、开场白，点「创建这个角色」就存进角色库。
class CharCardView extends ConsumerWidget {
  const CharCardView({super.key, required this.card, required this.cardKey, this.detailOnly = false, this.onConfirm});
  final Map<String, dynamic> card;
  final String cardKey;
  final bool detailOnly;
  final VoidCallback? onConfirm;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Tok.of(context);
    final book = ref.watch(bookProvider);
    final madeId = _made[cardKey];
    final made = madeId == null ? null : book.characters.where((c) => c.id == madeId).firstOrNull;
    String s(String k) =>
        '${card[k] ?? ''}'.replaceAll('{{user}}', '你').replaceAll('{{char}}', '${card['name']}').trim();
    final desc = s('description');
    final first = s('first_mes');

    void play(Character ch) {
      ref.read(genProvider.notifier).startRp(ch);
    }

    void create() {
      final ch = characterFromCardJson(card);
      ref.read(bookProvider.notifier).upsert(ch);
      _made[cardKey] = ch.id;
      HapticFeedback.lightImpact();
      showToast(context, '已创建「${ch.name}」，在「演故事」里能找到', action: '去演故事', onAction: () => play(ch));
    }

    return Container(
      margin: const EdgeInsets.symmetric(vertical: 8),
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
      decoration: BoxDecoration(color: t.card, borderRadius: BorderRadius.circular(t.cardCorner)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.auto_stories_outlined, size: 18, color: t.label2),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  s('name'),
                  style: TextStyle(fontSize: Tok.bodySize, color: t.label, fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
          if (desc.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              desc,
              maxLines: 4,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: Tok.actionSize, color: t.label2, height: 1.5),
            ),
          ],
          if (first.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              '开场：$first',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: Tok.captionSize, color: t.label3, height: 1.5),
            ),
          ],
          if (!detailOnly) const SizedBox(height: 12),
          if (!detailOnly) Align(
            alignment: Alignment.centerRight,
            child: made == null || onConfirm != null
                ? SecondaryButton(label: '创建这个角色', icon: Icons.add_rounded, onTap: onConfirm ?? create)
                : SecondaryButton(label: '去演故事', icon: Icons.play_arrow_outlined, onTap: () => play(made)),
          ),
        ],
      ),
    );
  }
}

/// 角色卡还在写的时候，先放一行字占位。
class CharCardWriting extends StatelessWidget {
  const CharCardWriting({super.key});

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Row(
        children: [
          const TypingDots(),
          const SizedBox(width: 8),
          Text(
            '正在写角色……',
            style: TextStyle(fontSize: Tok.actionSize, color: t.label2),
          ),
        ],
      ),
    );
  }
}
