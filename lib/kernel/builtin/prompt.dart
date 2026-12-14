import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../characters/char_wizard.dart';
import '../../core/settings.dart';
import '../../core/shield_vault.dart';
import '../../data/characters.dart';
import '../../data/models.dart';
import '../../ext/skill_pack.dart';
import '../../ext/skill_wizard.dart';
import '../../llm/model_source.dart';
import '../../prompts/ask_prompt.dart';
import '../../prompts/companion_prompt.dart';
import '../../prompts/context_blocks.dart';
import '../../prompts/rp_prompt.dart';
import '../api.dart';
import '../../ext/self_dev_skill.dart';
import 'common.dart';
import 'memory_compat.dart';
import 'models.dart';

export '../../prompts/rp_prompt.dart' show splitMood;

bool isWizardChat(Chat chat) => chat.skillId == charWizardId || chat.skillId == skillWizardId || chat.skillId == selfDevId;

KernelPlugin promptCorePlugin(Ref ref) => BuiltinPlugin('builtin.prompt-core', '基础提示词', (k) {
  List<LlmMessage> base(Chat chat) {
    final book = ref.read(bookProvider.notifier);
    final ch = book.char(chat.characterId);
    final skill = switch (chat.skillId) {
      charWizardId => charWizard,
      skillWizardId => skillWizard,
      selfDevId => selfDevSkill,
      _ => ref.read(skillsProvider)[chat.skillId],
    };
    return switch (chat.mode) {
      'rp' when ch != null => buildRpMessages(
        ch: ch,
        persona: book.persona(chat.personaId),
        history: [],
        withMood: true,
      ),
      'companion' when ch != null => buildCompanionMessages(ch: ch, history: []),
      _ => buildAskMessages([], skill: skill?.prompt),
    };
  }

  addBuiltinSegments(k, 'core', 10, (ctx) {
    final chat = chatFor(ref, ctx);
    return chat == null ? [] : [builtinSegment(k.owner, 'base.${chat.mode}', base(chat).first.content)];
  });
  addBuiltinSegments(k, 'post-history', 60, (ctx) {
    final chat = chatFor(ref, ctx);
    if (chat == null || chat.mode != 'rp') return [];
    final parts = base(chat).skip(1).toList();
    return [if (parts.isNotEmpty) builtinSegment(k.owner, 'base.rp', parts.map((part) => part.content).join('\n\n'))];
  }, where: 'supplement');
});

KernelPlugin skillsPlugin(Ref ref) => BuiltinPlugin('builtin.skills', '全局技能', (k) {
  addBuiltinSegments(k, 'global-skills', 20, (ctx) {
    final chat = chatFor(ref, ctx);
    if (chat == null) return [];
    final extras = [
      for (final pack in ref.read(skillsProvider).values)
        if (pack.enabled && pack.global && pack.isSkill && pack.id != chat.skillId && pack.prompt.trim().isNotEmpty)
          pack.prompt.trim(),
    ];
    if (extras.isEmpty) return [];
    return [
      builtinSegment(
        k.owner,
        'skills.global',
        ShieldVault.text('action_global_skills')
            .replaceAll('{skills}', extras.map((s) => '<全局设定>\n$s\n</全局设定>').join('\n\n')),
      ),
    ];
  });
});

Future<RequestDraft> buildDraft(
  Kernel k,
  Ref ref,
  Chat chat,
  int end, {
  required String provider,
  required String model,
  bool includeKnowledge = true,
  List<Map<String, dynamic>> tools = const [],
  String? effort,
}) async {
  final messages = [
    for (final m in chat.messages.take(end))
      if (m.error == null && (m.role == 'user' || m.content.isNotEmpty)) m.toPromptMessage(),
  ];
  final ctx = SegmentContext(
    chatId: chat.id,
    mode: chat.mode,
    characterId: chat.characterId,
    userText: chat.messages.take(end).where((m) => m.role == 'user').lastOrNull?.content ?? '',
    end: end,
  );
  final libraries = await memoryChatLibraries(k, chat.id);
  segmentKnowledgeIds[ctx] = libraries;
  final draft = RequestDraft(
    chatId: chat.id,
    mode: chat.mode,
    characterId: chat.characterId,
    provider: provider,
    model: model,
    messages: messages,
    tools: [...tools],
    params: {'effort': effort, 'kbIds': libraries},
  );
  for (final producer in k.caps.all<SegmentProducer>(CapKey.promptSegments)) {
    if (producer.owner == 'builtin.today') continue;
    final produced = producer.produce(ctx);
    final parts = produced is Future<List<Segment>> ? await produced : produced;
    for (final part in parts) {
      segmentOrders[part] = producer.order;
      (producer.where == 'supplement' ? draft.supplements : draft.segments).add(part);
    }
  }
  // 设置里的记忆 / 知识库开关对所有提供者都算数（内置记忆管线在 prepare 里按同一组开关处理）
  final settings = ref.read(settingsProvider);
  final memory = k.caps.get<MemoryService>(CapKey.memory);
  if (settings.memoryOn && memory != null && memory is! CompatMemory) {
    for (final item in await memory.recall(ctx)) {
      draft.segments.add(Segment(id: 'memory.${item.id}', owner: 'memory', text: item.text));
    }
  }
  final knowledge = k.caps.get<KnowledgeService>(CapKey.knowledge);
  if (includeKnowledge && settings.knowledgeOn && knowledge != null && knowledge is! CompatKnowledge && libraries.isNotEmpty) {
    for (final hit in await knowledge.search(ctx.userText, baseIds: libraries)) {
      draft.supplements.add(Segment(id: 'knowledge.${hit.baseId}', owner: 'knowledge', text: hit.text));
    }
  }
  await k.caps.get<ChatMemoryPipeline>(memoryPipelineKey)?.prepare(draft, chat, end, includeKnowledge: includeKnowledge);
  return draft;
}

extension DraftMessages on RequestDraft {
  List<LlmMessage> letMessages(Ref ref) =>
      withTurnSupplement([
        if (segments.isNotEmpty) LlmMessage('system', segments.map((part) => part.text ?? '').join('\n\n')),
        ...messages,
      ], supplements.map((part) => part.text ?? '')).map((message) {
        final safe = safeChatText(ref, message.content);
        return safe == message.content
            ? message
            : LlmMessage(
                message.role,
                safe,
                images: message.images,
                serverToolCalls: message.serverToolCalls,
                toolCalls: message.toolCalls,
                toolCallId: message.toolCallId,
                reasoning: message.reasoning,
              );
      }).toList();
}

/// 演故事：替你写下一句（以你的身份），返回文字放进输入框，不直接发。
Future<String?> suggestReplyWithPrompt(Ref ref, Kernel k, Chat chat) async {
  final book = ref.read(bookProvider.notifier);
  final ch = book.char(chat.characterId);
  if (ch == null) return null;
  final source = activeModelSource(k, ref);
  final persona = book.persona(chat.personaId);
  final me = persona?.name.trim().isNotEmpty == true ? persona!.name.trim() : '我';
  final draft = await buildDraft(k, ref, chat, chat.messages.length,
    provider: selectedProviderId(ref), model: chat.model);
  final prompt = [
    ...draft.letMessages(ref),
    LlmMessage(
      'user',
      '（场外：请以「$me」的身份，替我写下一句回应，接住${ch.name}刚才的话，推动一点情节。'
          '只写这一句的内容，可以带 *动作*，不超过 60 个字，不要加引号说明，也不要写${ch.name}的反应。）',
    ),
  ];
  final buf = StringBuffer();
  try {
    await for (final c in source.chat(prompt, model: chat.model, effort: null, cancel: CancelToken())) {
      buf.write(c.content);
    }
  } on LlmError catch (e) {
    return Future.error(e);
  }
  return splitMood(buf.toString()).text.trim();
}
