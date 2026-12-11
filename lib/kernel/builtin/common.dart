import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/chat_store.dart';
import '../../data/models.dart';
import '../../llm/key_detect.dart';
import '../../llm/model_source.dart';
import '../../llm/providers.dart';
import '../../llm/request_usage.dart';
import '../api.dart';

typedef UsageSink = void Function(RequestUsage);

const memoryPipelineKey = 'builtin.memory.pipeline.service';
abstract interface class ChatMemoryPipeline {
  void leave(String chatId);
  Future<bool> organize(Chat chat, {UsageSink? onUsage});
  Future<void> prepare(RequestDraft draft, Chat chat, int end, {required bool includeKnowledge});
  Future<Map<String, Object?>?> tool(String name, Object? args, String chatId);
  /// 这段对话整理时该走哪个来源、哪个模型。管线和界面（整理人设）共用这一处，
  /// 规则：优先用这段对话上一轮实际用的来源和模型，没有才用当前选中的来源（选哪个 API 就只走哪个）。
  ({ModelSource source, String provider, String model}) routeFor(Chat chat);
}

Future<List<String>> memoryChatLibraries(Kernel kernel, String chatId) async {
  final store = kernel.caps.get<MemoryStore>(MemCap.store);
  return [for (final scope in await store?.chatScopes(chatId) ?? const <String>{})
    if (MemScope.kindOf(scope) == 'library') MemScope.idOf(scope)!];
}

Future<void> setMemoryChatLibrary(Kernel kernel, String chatId, String id, bool attached) async {
  final store = kernel.caps.get<MemoryStore>(MemCap.store);
  if (store == null) return;
  final scopes = {...await store.chatScopes(chatId)};
  final scope = MemScope.library(id);
  if (attached ? scopes.add(scope) : scopes.remove(scope)) await store.setChatScopes(chatId, scopes);
}

class BuiltinPlugin implements KernelPlugin {
  BuiltinPlugin(this.id, this.name, this._apply);
  @override
  final String id, name;
  final void Function(Kernel) _apply;
  @override
  String get description => '';
  @override
  void apply(Kernel k) => _apply(k);
}

class CompletedTurn {
  const CompletedTurn(
    this.chat,
    this.reply,
    this.source,
    this.model,
    this.onUsage,
    this.onLeave,
    this.cancel,
    this.settled,
    this.provider,
  );
  final Chat chat;
  final Msg reply;
  final ModelSource source;
  final String model;
  final UsageSink onUsage;
  final bool onLeave;
  final CancelToken cancel;
  final Future<void> settled;
  final String provider;
}

CompletedTurn? completedTurn(Object? payload) =>
    payload is Map && payload[completedTurnKey] is CompletedTurn ? payload[completedTurnKey] as CompletedTurn : null;

final completedTurnKey = Object();
final segmentKnowledgeIds = Expando<List<String>>();
final segmentOrders = Expando<int>();

String safeChatText(Ref ref, String text) =>
    redactKeys(text, ref.read(keyProfilesProvider).profiles.expand((p) => p.keys));

Chat? chatFor(Ref ref, SegmentContext ctx) => ref.read(chatsProvider.notifier).byId(ctx.chatId);

void addBuiltinSegments(
  Kernel k,
  String id,
  int order,
  FutureOr<List<Segment>> Function(SegmentContext) produce, {
  String where = 'system',
}) {
  k.caps.contribute(
    CapKey.promptSegments,
    SegmentProducer(id: id, owner: k.owner, order: order, where: where, produce: produce),
    owner: k.owner,
    order: order,
  );
}

Segment builtinSegment(String owner, String id, String text) =>
    Segment(id: id, owner: owner, text: text, builtin: true);
