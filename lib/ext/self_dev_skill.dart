import '../core/shield_vault.dart';
import 'skill_pack.dart';

/// 内置技能「改造 Deeply」：教接进来的 AI 读懂这个壳子、自己查问题、自己写插件改软件。
/// 工具由内置模块 builtin.self-dev 提供（lib/kernel/builtin/self_dev.dart），只在这个技能的对话里出现。
const selfDevId = 'builtin_self_dev';

SkillPack get selfDevSkill => SkillPack(
  id: selfDevId,
  name: '改造 Deeply',
  description: '让 AI 帮你查问题、写插件、改界面',
  greeting:
      '想把 Deeply 改成什么样？比如「每条回答下面显示用了多少 token」「记忆页换成时间线」「主页到聊天变慢了，帮我查查」。\n\n'
      '我能看开发文档和示例插件，也能生成这台手机的运行报告（不含聊天内容和钥匙），查清楚再动手。',
  prompt: ShieldVault.text('self_dev_prompt'),
);
