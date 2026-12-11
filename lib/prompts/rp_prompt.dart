import '../characters/card_import.dart';
import '../core/shield_vault.dart';
import '../data/characters.dart';
import '../llm/model_source.dart';

/// 让模型在回复开头标出角色心情，App 取出来驱动 Q 版形象，不显示给用户。
String get moodRule => ShieldVault.text('rp_mood_rule');

final _moodRe = RegExp(r'^\s*【心情[：:]\s*([^】\n]{1,6})】\s*');

/// 从回复里取出心情标记。正文还在流式到达、标记没写完时，先把半截藏起来。
({String text, String? mood}) splitMood(String raw) {
  final m = _moodRe.firstMatch(raw);
  if (m != null) return (text: raw.substring(m.end), mood: m.group(1)!.trim());
  final t = raw.trimLeft();
  if (t.startsWith('【') && !t.contains('】') && t.length < 12) return (text: '', mood: null);
  return (text: raw, mood: null);
}

/// 角色扮演：我们的底层规则 + 角色卡 + 我的人设 + 示例对话 + 历史 + 卡里的「历史后指令」。
List<LlmMessage> buildRpMessages({
  required Character ch,
  required Persona? persona,
  required List<LlmMessage> history,
  bool withMood = false,
}) {
  final user = persona?.name.trim().isNotEmpty == true ? persona!.name.trim() : '你';
  String m(String s) => fillMacros(s, ch.name, user).trim();

  final base = StringBuffer()
    ..writeln(ShieldVault.text('rp_rules_template').replaceAll('{{char}}', ch.name).replaceAll('{{user}}', user));

  final card = StringBuffer();
  if (ch.systemPrompt.trim().isNotEmpty) card.writeln(m(ch.systemPrompt));
  if (ch.description.trim().isNotEmpty) card.writeln('【${ch.name}的设定】\n${m(ch.description)}');
  if (ch.personality.trim().isNotEmpty) card.writeln('【性格】\n${m(ch.personality)}');
  if (ch.scenario.trim().isNotEmpty) card.writeln('【场景】\n${m(ch.scenario)}');
  if (persona != null && persona.description.trim().isNotEmpty) {
    card.writeln('【$user是谁】\n${m(persona.description)}');
  }
  if (ch.mesExample.trim().isNotEmpty) {
    card.writeln('【说话示例（只学语气，不要照抄内容）】\n${m(ch.mesExample.replaceAll('<START>', '---'))}');
  }

  return [
    LlmMessage(
      'system',
      '$base\n$card'.trim(),
    ),
    ...history,
    if (ch.postHistory.trim().isNotEmpty) LlmMessage('system', m(ch.postHistory)),
    if (withMood) LlmMessage('system', moodRule),
  ];
}
