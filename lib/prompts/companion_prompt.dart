import '../characters/card_import.dart';
import '../core/shield_vault.dart';
import '../data/characters.dart';
import '../llm/model_source.dart';

/// 陪聊的底层说话方式。用户看不到这段，只能在上面选风格、写喜好。
String get _howToTalk => ShieldVault.text('companion_how_to_talk');

String _styleText(CompanionStyle style) => switch (style) {
  CompanionStyle.gentle => ShieldVault.text('companion_style_gentle'),
  CompanionStyle.buddy => ShieldVault.text('companion_style_buddy'),
  CompanionStyle.cool => ShieldVault.text('companion_style_cool'),
  CompanionStyle.listener => ShieldVault.text('companion_style_listener'),
};

List<LlmMessage> buildCompanionMessages({
  required Character ch,
  required List<LlmMessage> history,
}) {
  String m(String s) => fillMacros(s, ch.name, '你').trim();
  final sys = StringBuffer()
    ..writeln('你的名字是「${ch.name}」。')
    ..writeln(_howToTalk.trim())
    ..writeln(_styleText(ch.style));
  if (ch.description.trim().isNotEmpty) sys.writeln('关于你：${m(ch.description)}');
  if (ch.personality.trim().isNotEmpty) sys.writeln('性格：${m(ch.personality)}');
  if (ch.chatWay.trim().isNotEmpty) sys.writeln('对方希望你这样跟他聊：${ch.chatWay.trim()}（优先照这个来）');
  return [
    LlmMessage(
      'system',
      sys.toString().trim(),
    ),
    ...history,
  ];
}
