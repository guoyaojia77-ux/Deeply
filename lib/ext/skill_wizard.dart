import 'package:material_ui/material_ui.dart';

import '../chat/message_view.dart' show TypingDots;
import '../core/card_json.dart';
import '../core/shield_vault.dart';
import '../core/tokens.dart';
import 'pack_card_view.dart';
import 'skill_pack.dart';

const skillWizardId = 'builtin_skill_wizard';

SkillPack get skillWizard => SkillPack(
  id: skillWizardId,
  name: '做技能',
  description: '和 AI 聊着做技能',
  greeting:
      '想让我以后帮你做哪件事？比如「把会议记录整理成待办」「按我的口吻写朋友圈」。\n\n'
      '说说平时怎么做、想要什么样的结果，我帮你总结成一个技能，点一下就能存起来，以后随时用。',
  prompt: ShieldVault.text('skill_wizard_prompt'),
);

final _cardRe = cardFence('deeply-skill');

CardParts? splitSkillCard(String text) => splitCard(
  text,
  _cardRe,
  (card) => switch (card) {
    {'name': String name, 'prompt': String prompt} =>
      name.trim().isNotEmpty && prompt.trim().isNotEmpty,
    _ => false,
  },
);

class SkillCardView extends StatelessWidget {
  const SkillCardView({super.key, required this.card, required this.cardKey, this.detailOnly = false, this.onConfirm});
  final Map<String, dynamic> card;
  final String cardKey;
  final bool detailOnly;
  final VoidCallback? onConfirm;

  @override
  Widget build(BuildContext context) {
    String field(String key) => '${card[key] ?? ''}'.trim();
    return PackCardView(
      cardKey: cardKey,
      detailOnly: detailOnly,
      onConfirm: onConfirm,
      pack: SkillPack.fromJson({
        for (final key in ['name', 'description', 'greeting', 'prompt'])
          key: field(key),
      }, id: ''),
    );
  }
}

class SkillCardWriting extends StatelessWidget {
  const SkillCardWriting({super.key});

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
            '正在整理技能……',
            style: TextStyle(fontSize: Tok.actionSize, color: t.label2),
          ),
        ],
      ),
    );
  }
}
