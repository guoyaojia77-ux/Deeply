import '../core/shield_vault.dart';
import '../llm/model_source.dart';

/// 「问问」模式的提示词。陪聊 / 角色扮演的提示词在 M2 加到这个模块。
String get _askSystem => ShieldVault.text('ask_system');

/// [skill]：用户导入的技能说明。放在基础规则后面，冲突时以基础规则（安全、不揣测身份）为准。
List<LlmMessage> buildAskMessages(
  List<LlmMessage> history, {
  String? skill,
}) => [
  LlmMessage(
    'system',
    skill == null || skill.trim().isEmpty
        ? _askSystem
        : '$_askSystem\n\n下面是这段对话启用的技能，按它的要求工作；它和上面的基础规则冲突时，以基础规则为准。\n<技能>\n${skill.trim()}\n</技能>',
  ),
  ...history,
];
