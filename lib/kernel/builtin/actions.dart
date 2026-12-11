import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agent/action_context.dart';
import '../../agent/action_hints.dart';
import '../../agent/action_log.dart';
import '../../agent/action_view.dart';
import '../../agent/card_parser.dart';
import '../../agent/chat_key_import.dart';
import '../../core/shield_vault.dart';
import '../../data/chat_store.dart';
import '../../data/models.dart';
import '../../llm/key_detect.dart';
import '../../prompts/action_cards_prompt.dart';
import '../api.dart';
import 'common.dart';
import 'prompt.dart';

const actionCardsKey = 'builtin.action-cards.service';

FutureOr<String> prepareChatText(Ref ref, String text) =>
    keyMatches(text).isEmpty ? safeChatText(ref, text) : importChatKeys(ref, text);

KernelPlugin actionCardsPlugin(Ref ref) => BuiltinPlugin('builtin.action-cards', '操作卡', (k) {
  final actions = BuiltinActions(ref);
  k.caps.provide(actionCardsKey, actions, owner: k.owner);
  for (final fence in actionFences) {
    k.caps.contribute(
      CapKey.renderMessage,
      MessageRenderer(
        owner: k.owner,
        lang: 'deeply-$fence',
        build: (_, request) => _renderReceipt(ref, request, fence),
      ),
      owner: k.owner,
    );
  }
  addBuiltinSegments(k, 'instructions', 30, (ctx) {
    final chat = chatFor(ref, ctx);
    if (chat == null) return [];
    final text = isWizardChat(chat)
        ? actionCardsPrompt(allowGlobalMemory: chat.characterId == null)
        : ShieldVault.text('action_cards_core');
    return [builtinSegment(k.owner, 'actions.core', text)];
  });
  addBuiltinSegments(k, 'hints', 50, (ctx) async {
    final chat = chatFor(ref, ctx);
    if (chat == null) return [];
    final end = ctx.end;
    final isWizard = isWizardChat(chat);
    final allowGlobalMemory = chat.characterId == null;
    final turns = chat.messages.reversed.skip(chat.messages.length - end);
    final previousReplies = turns.where((message) => message.role == 'assistant');
    final previousActions = previousReplies.firstOrNull?.v.actions ?? const <Map<String, dynamic>>[];
    final domains = isWizard
        ? const <String>{}
        : actionHintDomains(
            turns.where((message) => message.role == 'user').firstOrNull?.content ?? '',
            previousActions: previousActions,
            assistantRepliesNewestFirst: previousReplies.map((message) => message.content),
          );
    final failures = actionFailures(previousActions);

    final hints = domains.isEmpty ? const <String>[] : actionCardHints(domains, allowGlobalMemory: allowGlobalMemory);
    final store = k.caps.get<MemoryStore>(MemCap.store);
    final libraries = <({Library library, int count})>[];
    if (store != null && (isWizard || domains.isNotEmpty)) {
      for (final library in await store.libraries()) {
        final records = await store.records(scopes: {MemScope.library(library.id)});
        libraries.add((library: library, count: records.length));
      }
    }
    return [
      if (hints.isNotEmpty) builtinSegment(k.owner, 'actions.hints', hints.join('\n\n')),
      if (isWizard || domains.isNotEmpty) builtinSegment(k.owner, 'actions.state', actionState(ref, chat, libraries: libraries, attached: segmentKnowledgeIds[ctx] ?? const [])),
      if (failures.isNotEmpty) builtinSegment(k.owner, 'actions.retry',
        ShieldVault.text('action_retry_context').replaceAll('{failures}', failures.join('\n'))),
    ];
  }, where: 'supplement');
  k.events.on(
    Ev.replyDone,
    (payload) async {
      final turn = completedTurn(payload);
      if (turn == null) return;
      try {
        final log = ref.read(actionLogProvider.notifier);
        for (final card in parseActionCards(turn.reply.content)) {
          if (!ref.mounted ||
              turn.cancel.cancelled ||
              !k.isEnabled(k.owner) ||
              !identical(ref.read(chatsProvider.notifier).byId(turn.chat.id), turn.chat)) {
            break;
          }
          await log.execute(turn.chat, turn.reply, card);
        }
      } finally {
        actions.finish(turn.reply);
      }
      return null;
    },
    owner: k.owner,
    priority: 100,
  );
});

Widget _renderReceipt(Ref ref, RenderRequest request, String fence) {
  final chat = ref.read(chatsProvider.notifier).byId(request.chatId);
  final message = chat?.messages.where((m) => m.id == request.messageId).firstOrNull;
  if (chat == null || message == null) return const SizedBox.shrink();
  final text = request.text.trim();
  for (final (ordinal, card) in parseActionCards(message.content).indexed) {
    if (card.fence != fence) continue;
    final block = message.content.substring(card.start, card.end);
    final code = block.substring(block.indexOf('\n') + 1, card.closed ? block.lastIndexOf('```') : block.length).trim();
    if (text != code && text != block.trim()) continue;
    final id = actionCardId(message.id, message.cur, card, message.content);
    final record = message.v.actions.where((candidate) => candidate['cardHash'] == id).firstOrNull;
    if (record != null) return AgentReceiptView(reply: message, chatId: chat.id, ordinal: ordinal, card: card, record: record);
  }
  return const SizedBox.shrink();
}

class BuiltinActions {
  BuiltinActions(this.ref);
  final Ref ref;
  final _done = Expando<void Function()>();
  ChatsNotifier get _chats => ref.read(chatsProvider.notifier);

  void onExecuted(Msg reply, void Function() finish) => _done[reply] = finish;
  void finish(Msg reply) {
    final callback = _done[reply];
    _done[reply] = null;
    callback?.call();
  }

  bool confirms(String text) => isActionConfirmation(text);

  Future<bool> confirmLastCard(Chat chat, Msg reply) async {
    final cards = parseActionCards(reply.content);
    for (var i = cards.length - 1; i >= 0; i--) {
      final id = actionCardId(reply.id, reply.cur, cards[i], reply.content);
      final record = reply.v.actions.where((item) => item['cardHash'] == id).firstOrNull;
      if (record == null && reply.v.actions.isNotEmpty) continue;
      if (record != null && !const {'failed', 'pending', 'waiting'}.contains(record['status'])) continue;
      if (ref.read(actionLogProvider.notifier).receipt(id)?.status == 'applied') continue;
      // A legacy card may already have been handled by its old confirmation view.
      if (record == null) continue;
      return await retryAction(chat, reply, i) == 'applied';
    }
    return false;
  }

  Future<String> retryAction(Chat chat, Msg reply, int ordinal) async {
    if (!identical(_chats.byId(chat.id), chat) || !chat.messages.contains(reply)) return 'failed';
    final cards = parseActionCards(reply.content);
    if (ordinal < 0 || ordinal >= cards.length) return 'failed';
    final result = await ref.read(actionLogProvider.notifier).execute(chat, reply, cards[ordinal], confirmed: true);
    if (ref.mounted) persistActions(chat);
    return result;
  }

  void persistActions(Chat chat) {
    if (identical(_chats.byId(chat.id), chat)) {
      _chats.touch(chat, immediate: true);
    }
  }

  Future<bool> undoForRegenerate(Chat chat, Msg last) async {
    final log = ref.read(actionLogProvider.notifier);
    // Switching what is displayed does not change which version actually ran.
    for (final version in last.versions.reversed) {
      for (final action in version.actions.reversed) {
        final id = action['undoId'] ?? action['cardHash'];
        if (id is! String || (action['status'] != 'applied' && log.receipt(id)?.canUndo != true)) continue;
        final failure = await log.undo(id);
        if (failure != null) {
          last.errorHint = failure;
          _chats.touch(chat);
          return false;
        }
        action['status'] = 'undone';
      }
    }
    return true;
  }
}
