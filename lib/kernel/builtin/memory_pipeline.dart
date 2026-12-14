import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart' show StateProvider;

import '../../diag/diag_log.dart';
import '../../chat/context_budget.dart';
import '../../core/settings.dart';
import '../../core/shield_vault.dart';
import '../../data/chat_store.dart';
import '../../data/models.dart';
import '../../llm/key_detect.dart' show redactKeys;
import '../../llm/model_source.dart';
import '../../llm/request_usage.dart';
import '../../memory/v3/attachments.dart';
import '../../memory/v3/branches.dart';
import '../../memory/v3/codec.dart';
import '../../memory/v3/consolidate.dart';
import '../../memory/v3/messages.dart';
import '../api.dart';
import 'common.dart';
import 'context_budget.dart' show memoryHitBudget;
import 'models.dart';

const _id = 'builtin.memory.pipeline';

final memoryDegradationProvider = StateProvider.family<int?, String>(
  (ref, chatId) => null,
);

KernelPlugin memoryPipelinePlugin(Ref ref) => BuiltinPlugin(_id, '记忆管线', (k) {
  final pipeline = MemoryPipeline(ref, k);
  ref.onDispose(pipeline.dispose);
  k.caps.provide(memoryPipelineKey, pipeline, owner: k.owner);
  k.events.on(Ev.uiAction, (payload) async {
    if (payload is! Map || !pipeline.active) return null;
    final data = payload['data'];
    final id = switch (payload) {
      {'actionId': 'memory.retry', 'plugin': 'builtin.memory.ui'}
          when data is Map =>
        data['chatId'],
      {'action': 'memory.retry'} => payload['chatId'],
      _ => null,
    };
    if (id is! String) return null;
    final chat = ref.read(chatsProvider.notifier).byId(id);
    if (chat != null) await pipeline._retry(chat);
    return null;
  }, owner: k.owner);
  k.events.on(Ev.replyDone, (payload) async {
    final turn = completedTurn(payload);
    if (turn == null) return null;
    await turn.settled;
    if (!pipeline.active || turn.cancel.cancelled) return null;
    pipeline._routes[turn.chat.id] = (
      provider: turn.provider,
      model: turn.model,
    );
    final user = turn.chat.messages.where((m) => m.role == 'user').lastOrNull;
    await pipeline._enqueue(
      turn.chat,
      turn.onLeave
          ? 'leave'
          : wantsRememberNow(user?.content ?? '')
          ? 'remember'
          : 'auto',
      end: turn.chat.messages.indexOf(turn.reply) + 1,
      source: turn.source,
      provider: turn.provider,
      model: turn.model,
      onUsage: turn.onUsage,
    );
    return null;
  }, owner: k.owner);
  for (final event in [
    Ev.messageAdded,
    Ev.messageDeleted,
    Ev.chatOpened,
    Ev.chatDeleted,
  ]) {
    k.events.on(event, (payload) async {
      if (payload is! Map || payload['chatId'] is! String || !pipeline.active) {
        return null;
      }
      final id = payload['chatId'] as String;
      final chat = ref.read(chatsProvider.notifier).byId(id);
      final store = pipeline.store;
      if (event == Ev.chatDeleted || chat == null) {
        pipeline._routes.remove(id);
        pipeline._attempts.remove(id);
        pipeline._failures.remove(id);
        pipeline._injectionBudgets.remove(id);
        ref.invalidate(memoryDegradationProvider(id));
        pipeline._timers.remove(id)?.cancel();
        await store?.unindexChat(id);
      } else if (store != null) {
        await pipeline._index(store, chat);
      }
      return null;
    }, owner: k.owner);
  }
  // 设置里关了记忆 / 知识库：对应的工具也不交给模型（工具说明本身也占输入）。
  // history_search 只搜这段对话自己的原文，记忆关掉、只发最近一段时正好靠它按需翻旧话，保留。
  k.events.on(Ev.requestBuild, (payload) {
    if (payload is! RequestDraft) return null;
    final settings = ref.read(settingsProvider);
    final off = {
      if (!settings.memoryOn) ...['memory_search', 'memory_branch'],
      if (!settings.knowledgeOn) 'knowledge_search',
    };
    if (off.isNotEmpty) {
      payload.tools.removeWhere((t) => t['function'] is Map && off.contains((t['function'] as Map)['name']));
    }
    return null;
  }, owner: k.owner);
  for (final name in ['memory_search', 'history_search', 'knowledge_search', 'memory_branch']) {
    k.caps.contribute(CapKey.tools, <String, dynamic>{
      'type': 'function',
      'function': {
        'name': name,
        'description': ShieldVault.text('mem_tool_$name'),
        'parameters': {
          'type': 'object',
          'required': [name == 'memory_branch' ? 'name' : 'query'],
          'properties': {
            if (name == 'memory_branch') 'name': {'type': 'string'} else 'query': {'type': 'string'},
            if (name == 'knowledge_search') 'library': {'type': 'string'},
          },
        },
      },
    }, owner: k.owner);
  }
});

final _remember = RegExp(r'记住|记得|别忘|不要忘|从今往后|从现在起|所有对话|每次对话|我叫|叫我|我的名字');
bool wantsRememberNow(String text) => _remember.hasMatch(text);

String _profileLabel(String scope) => switch (MemScope.kindOf(scope)) {
  'user' => '关于对方',
  'library' => '资料',
  _ => '角色记忆',
};

class MemoryPipeline implements ChatMemoryPipeline {
  MemoryPipeline(this.ref, this.kernel);

  final Ref ref;
  final Kernel kernel;
  Future<void> _queue = Future.value();
  final _attempts = <String, int>{};
  final _failures = <String, String>{};
  final _injectionBudgets = <String, int>{};
  final _routes = <String, ({String provider, String model})>{};
  final _timers = <String, Timer>{};

  void dispose() {
    for (final timer in _timers.values) {
      timer.cancel();
    }
    _timers.clear();
  }

  bool get active =>
      ref.mounted &&
      identical(kernel.caps.get<ChatMemoryPipeline>(memoryPipelineKey), this);
  MemoryStore? get store => kernel.caps.get<MemoryStore>(MemCap.store);

  Future<void> _index(MemoryStore store, Chat chat) =>
      store.indexMessages(chat.id, memoryIndex(chat));

  Future<Set<String>> _scopes(
    MemoryStore store,
    Chat chat, {
    bool writing = false,
  }) async {
    final character = chat.characterId;
    final settings = ref.read(settingsProvider);
    final linked = await memoryChatLibraries(kernel, chat.id);
    return {
      MemScope.chat(chat.id),
      if (character != null) MemScope.character(character),
      if (settings.globalMemory &&
          chat.includesGlobalMemory &&
          (!writing || chat.mode != 'rp'))
        MemScope.user,
      if (!writing || chat.mode != 'rp')
        for (final library in await store.libraries())
          if (library.isDefault ||
              (character != null && library.characterIds.contains(character)) ||
              linked.contains(library.id))
            MemScope.library(library.id),
    };
  }

  @override
  void leave(String chatId) {
    final chat = ref.read(chatsProvider.notifier).byId(chatId);
    if (chat != null) {
      final route = _routes[chatId];
      unawaited(
        _enqueue(chat, 'leave', provider: route?.provider, model: route?.model),
      );
    }
  }

  @override
  Future<bool> organize(Chat chat, {void Function(RequestUsage)? onUsage}) =>
      _manual(chat, onUsage: onUsage);

  Future<bool> _retry(Chat chat) => _manual(chat, route: _routes[chat.id]);

  Future<bool> _manual(
    Chat chat, {
    ({String provider, String model})? route,
    void Function(RequestUsage)? onUsage,
  }) {
    _attempts.remove(chat.id);
    _timers.remove(chat.id)?.cancel();
    return _enqueue(
      chat,
      'manual',
      provider: route?.provider,
      model: route?.model,
      onUsage: onUsage,
    );
  }

  @override
  ({ModelSource source, String provider, String model}) routeFor(Chat chat) {
    final last = _routes[chat.id];
    return _resolve(chat, provider: last?.provider, model: last?.model);
  }

  ({ModelSource source, String provider, String model}) _resolve(
    Chat chat, {
    String? provider,
    String? model,
  }) {
    final selectedId = provider ?? selectedProviderId(ref);
    final selected = findLlmProvider(kernel, selectedId);
    final source = switch (selected) {
      BuiltinLlmProvider() => selected.source,
      LlmProvider() => PluginModelSource(
        selected,
        chatId: chat.id,
        mode: chat.mode,
        characterId: chat.characterId,
      ),
      null => const UnavailableModelSource(),
    };
    return (source: source, provider: selectedId, model: model ?? chat.model);
  }

  Future<bool> _enqueue(
    Chat chat,
    String reason, {
    int? end,
    ModelSource? source,
    String? provider,
    String? model,
    void Function(RequestUsage)? onUsage,
  }) {
    final route = _resolve(chat, provider: provider, model: model);
    final selectedId = route.provider;
    final chosen = source ?? route.source;
    final chosenModel = route.model;
    final limit = end ?? chat.messages.length;
    final work = _queue.then(
      (_) => _consolidate(
        chat,
        reason,
        limit,
        chosen,
        selectedId,
        chosenModel,
        onUsage,
      ),
    );
    _queue = work.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return work;
  }

  List<Msg> _available(Chat chat, int end) => [
    for (final message in chat.messages.take(end))
      if (isMemoryMessage(message)) message,
  ];

  Future<bool> _consolidate(
    Chat chat,
    String reason,
    int end,
    ModelSource source,
    String provider,
    String model,
    void Function(RequestUsage)? onUsage,
  ) async {
    final store = this.store;
    final organizer = kernel.caps.get<MemoryConsolidator>(MemCap.consolidate);
    if (!active ||
        store == null ||
        organizer == null ||
        source.isDemo ||
        end <= 0) {
      return false;
    }
    // 用户在设置里关了记忆：不在后台调模型整理（这正是要省的那笔钱），手动点「整理」照做。
    if (!ref.read(settingsProvider).memoryOn && reason != 'manual') return true;
    if (!identical(ref.read(chatsProvider.notifier).byId(chat.id), chat)) {
      return false;
    }
    try {
      await _index(store, chat);
      var cursor = await store.cursor(chat.id);
      final list = _available(chat, end);
      var offset = list.indexWhere((m) => m.id == cursor) + 1;
      final pending = list.skip(offset).toList();
      if (pending.isEmpty) return true;
      final pendingMessages = [
        for (final m in pending)
          (id: m.id, role: m.role, text: memoryMessageText(m)),
      ];
      final threshold =
          ref
              .read(prefsProvider)
              .getInt(
                provider == 'site'
                    ? 'memory.siteThreshold'
                    : 'memory.threshold',
              ) ??
          (provider == 'site' ? 1500 : 3000);
      final scopes = await _scopes(store, chat, writing: true);
      final activeCards = await store.records(scopes: scopes);
      final injectionBudget =
          _injectionBudgets[chat.id] ?? memoryHitBudget(_totalTokens(provider));
      final cardCosts = <String, double>{};
      for (final card in activeCards) {
        final cost = estimateTokens(card.text);
        cardCosts.update(card.scope, (n) => n + cost, ifAbsent: () => cost);
      }
      final maintenanceScopes = cardCosts.keys
          .where((scope) => cardCosts[scope]! > injectionBudget)
          .toSet();
      if (reason == 'auto' &&
          (threshold <= 0 ||
              (maintenanceScopes.isEmpty &&
                  pendingMessages.fold<double>(
                        0,
                        (n, m) => n + estimateTokens(m.text),
                      ) <
                      threshold))) {
        return true;
      }
      if (_timers.containsKey(chat.id) &&
          reason != 'manual' &&
          reason != 'overflow') {
        return false;
      }
      final batchLimit = provider == 'site' ? 1500 : 3000;
      var batch = <({String id, String role, String text})>[];
      final batches = <List<({String id, String role, String text})>>[];
      var tokens = 0.0;
      for (final message in pendingMessages) {
        final cost = estimateTokens(message.text);
        if (batch.isNotEmpty && tokens + cost > batchLimit) {
          batches.add(batch);
          batch = [];
          tokens = 0;
        }
        batch.add(message);
        tokens += cost;
      }
      if (batch.isNotEmpty) batches.add(batch);
      for (final messages in batches) {
        final query = MemoryQuery(
          text: messages.map((m) => m.text).join('\n'),
          scopes: scopes,
          layers: const {'record'},
          chatId: chat.id,
          limit: 24,
        );
        final recall = kernel.caps.get<MemoryRecall>(MemCap.recall);
        final related = <MemoryRecord>[];
        final currentCards = maintenanceScopes.isEmpty
            ? const <MemoryRecord>[]
            : await store.records(scopes: maintenanceScopes);
        final maintenanceIds = <String>{};
        for (final scope in maintenanceScopes) {
          final scopedCards = currentCards.where((card) => card.scope == scope);
          if (scopedCards.fold<double>(
                0,
                (n, card) => n + estimateTokens(card.text),
              ) <=
              injectionBudget) {
            continue;
          }
          final eligible = scopedCards
              .where(
                (card) =>
                    !card.pinned &&
                    (card.kind != MemKind.event ||
                        card.sources.every(
                          (source) => source.chatId == chat.id,
                        )),
              )
              .take(12)
              .toList();
          if (eligible.length < 2) continue;
          related.addAll(eligible);
          maintenanceIds.addAll(eligible.map((card) => card.id));
        }
        for (final hit in await recall?.search(query) ?? const <MemoryHit>[]) {
          final record = await store.record(hit.id);
          if (record != null &&
              scopes.contains(record.scope) &&
              record.status == 'active' &&
              !maintenanceIds.contains(record.id)) {
            related.add(record);
          }
        }
        final profiles = <Profile>[
          for (final scope in scopes)
            if (scope == MemScope.user || MemScope.kindOf(scope) == 'character' || MemScope.kindOf(scope) == 'library')
              if (await store.profile(scope) case final Profile profile)
                profile,
        ];
        var request = ConsolidateRequest(
          chatId: chat.id,
          mode: chat.mode,
          characterId: chat.characterId,
          reason: reason == 'overflow' || reason == 'retry' ? 'auto' : reason,
          messages: messages,
          related: related,
          profiles: profiles,
          source: source,
          provider: provider,
          model: model,
          onUsage: onUsage,
        );
        final before = await kernel.events.intercept(
          MemEv.consolidateBefore,
          request.toJson(),
        );
        if (before.stopped) return false;
        final editedMessages = before.value['messages'];
        if (editedMessages is List &&
            editedMessages.length == messages.length) {
          final edited = <({String id, String role, String text})>[];
          for (var i = 0; i < messages.length; i++) {
            final row = editedMessages[i];
            final original = messages[i];
            edited.add((
              id: original.id,
              role: original.role,
              text:
                  row is Map &&
                      row['id'] == original.id &&
                      row['text'] is String
                  ? row['text'] as String
                  : original.text,
            ));
          }
          request = ConsolidateRequest(
            chatId: request.chatId,
            mode: request.mode,
            characterId: request.characterId,
            reason:
                const {
                  'auto',
                  'leave',
                  'remember',
                  'manual',
                  'profile',
                }.contains(before.value['reason'])
                ? before.value['reason'] as String
                : request.reason,
            messages: edited,
            related: related,
            profiles: profiles,
            source: source,
            provider: provider,
            model: model,
            onUsage: onUsage,
          );
        }
        final result = await runZoned(
          () => organizer.consolidate(request),
          zoneValues: {
            consolidateScopesContext: scopes,
            consolidateSiteContext: provider == 'site',
            consolidateMaintenanceContext: maintenanceIds,
          },
        );
        if (result.error case final String error) throw FormatException(error);
        final chapters = result.ops.whereType<EpisodeOp>().toList();
        if (chapters.length != 1 ||
            !validOp(chapters.single, request, scopes)) {
          throw const FormatException('整理结果缺少有效章节');
        }
        final checked = validateOperations(
          result.ops.where((op) => op is! EpisodeOp).map((op) => op.toJson()),
          request,
          scopes,
        );
        final original = checked.ops;
        if (kernel.isEnabled('builtin.memory.compat')) {
          await kernel.events.intercept(Ev.memoryExtract, <String, Object?>{
            'chatId': chat.id,
            'userText':
                request.messages
                    .where((m) => m.role == 'user')
                    .lastOrNull
                    ?.text ??
                '',
            'reply':
                request.messages
                    .where((m) => m.role == 'assistant')
                    .lastOrNull
                    ?.text ??
                '',
            'candidates': [
              for (final op in original.whereType<AddOp>())
                {
                  'text': op.text,
                  'scope': switch (MemScope.kindOf(op.scope)) {
                    'user' => 'global',
                    'chat' => 'local',
                    final kind => kind,
                  },
                },
            ],
          });
        }
        final intercepted = await kernel.events.intercept(
          MemEv.ops,
          <String, Object?>{
            'chatId': chat.id,
            'ops': [for (final op in original) op.toJson()],
          },
        );
        final patched = validateOperations(
          !intercepted.stopped && intercepted.value['ops'] is List
              ? intercepted.value['ops'] as List
              : const [],
          request,
          scopes,
        );
        final chapter = chapters.single;
        final operations = <MemoryOp>[
          EpisodeOp(
            chatId: chapter.chatId,
            fromMsgId: chapter.fromMsgId,
            toMsgId: chapter.toMsgId,
            text: chapter.text,
            model: chapter.model.isEmpty ? request.model : chapter.model,
          ),
          ...patched.ops,
        ];
        if (!active ||
            !identical(this.store, store) ||
            !identical(
              kernel.caps.get<MemoryConsolidator>(MemCap.consolidate),
              organizer,
            ) ||
            !identical(ref.read(chatsProvider.notifier).byId(chat.id), chat) ||
            cursor != await store.cursor(chat.id)) {
          return false;
        }
        final current = _available(
          chat,
          chat.messages.length,
        ).skip(offset).take(messages.length).toList();
        for (var i = 0; i < messages.length; i++) {
          if (current.length != messages.length ||
              current[i].id != messages[i].id ||
              memoryMessageText(current[i]) != messages[i].text) {
            return false;
          }
        }
        final provenance = MemSource(
          chatId: chat.id,
          msgIds: messages.map((message) => message.id).toList(),
        );
        final attributed = [
          for (final op in operations)
            switch (op) {
              AddOp(sources: []) => AddOp(
                scope: op.scope,
                kind: op.kind,
                title: op.title,
                text: op.text,
                importance: op.importance,
                sources: [provenance],
              ),
              UpdateOp(sources: []) => UpdateOp(
                target: op.target,
                text: op.text,
                title: op.title,
                kind: op.kind,
                importance: op.importance,
                sources: [provenance],
              ),
              _ => op,
            },
        ];
        final commit = await store.commit(
          await _attachImages(chat, attributed, store),
          origin: 'auto',
          chatId: chat.id,
          advanceCursorTo: messages.last.id,
        );
        final rejected = [
          ...result.rejected,
          ...checked.rejected,
          ...patched.rejected,
          ...commit.rejected,
        ];
        for (final entry in rejected) {
          final op = entry.op['op'];
          final label = redactKeys(op is String ? op : 'unknown');
          debugPrint('记忆整理拒绝 $label：${redactKeys(entry.reason)}');
        }
        if (commit.rejected.any((entry) => entry.op['op'] == 'episode')) {
          if (commit.undoToken case final String token) await store.undo(token);
          throw FormatException(
            commit.rejected
                .firstWhere((entry) => entry.op['op'] == 'episode')
                .reason,
          );
        }
        cursor = messages.last.id;
        offset += messages.length;
      }
      _attempts.remove(chat.id);
      _failures.remove(chat.id);
      ref.invalidate(memoryDegradationProvider(chat.id));
      _timers.remove(chat.id)?.cancel();
      return true;
    } catch (error) {
      if (!active) return false;
      final detail = redactKeys(
        error is LlmError ? error.message : error.toString(),
      );
      debugPrint('记忆整理失败：$detail');
      final count = (_attempts[chat.id] ?? 0) + 1;
      // 发布版看不到 debugPrint：记进报错检测（只有原因，不含对话）
      DiagLog.instance?.event('memory', '记忆整理失败（$reason，第 $count 次）：${DiagLog.scrub(detail, max: 160)}');
      _attempts[chat.id] = count;
      _failures[chat.id] = detail;
      if (count == 3 && reason != 'overflow') {
        kernel.events.emit(MemEv.consolidateFailed, {
          'chatId': chat.id,
          'error': detail,
          'attempts': count,
        });
      }
      if (count <= 3) {
        _timers.remove(chat.id)?.cancel();
        final delay = [
          const Duration(seconds: 30),
          const Duration(minutes: 2),
          const Duration(minutes: 10),
        ][count - 1];
        _timers[chat.id] = Timer(delay, () {
          _timers.remove(chat.id);
          if (active) {
            unawaited(
              _enqueue(
                chat,
                'retry',
                end: end,
                source: source,
                provider: provider,
                model: model,
                onUsage: onUsage,
              ),
            );
          }
        });
      }
      return false;
    }
  }

  @override
  Future<void> prepare(
    RequestDraft draft,
    Chat chat,
    int end, {
    required bool includeKnowledge,
  }) async {
    final store = this.store;
    if (store == null) return;
    final messages = _available(chat, end);
    if (messages.isEmpty || messages.length != draft.messages.length) return;
    // 设置里的两个开关：记忆关掉 = 不带档案、记忆卡、前情摘要；知识库关掉 = 不带任何库。
    final settings = ref.read(settingsProvider);
    final memoryOn = settings.memoryOn;
    try {
      final scopes = await _scopes(store, chat);
      if (!includeKnowledge || !settings.knowledgeOn) {
        scopes.removeWhere((scope) => MemScope.kindOf(scope) == 'library');
      }
      if (!memoryOn) {
        scopes.removeWhere((scope) => MemScope.kindOf(scope) != 'library');
      }
      final profiles = <Profile>[
        for (final scope in {
          if (memoryOn && (chat.mode != 'rp' || chat.includesGlobalMemory)) MemScope.user,
          if (memoryOn) if (chat.characterId case final String id) MemScope.character(id),
          for (final scope in scopes)
            if (MemScope.kindOf(scope) == 'library') scope,
        })
          if (await store.profile(scope) case final Profile profile)
            if (profile.text.isNotEmpty) profile,
      ];
      final recall = kernel.caps.get<MemoryRecall>(MemCap.recall);
      final focus = messages.reversed.take(3).map(memoryMessageText).join('\n');
      final hits =
          await recall?.search(
            MemoryQuery(
              text: focus,
              scopes: scopes,
              layers: const {'record', 'episode'},
              chatId: chat.id,
            ),
          ) ??
          const <MemoryHit>[];
      // 上一轮模型用约定标记点名要的分支，这一轮补全文（不依赖 tools 的降级路径）。
      final requested = _requestedBranches(chat, end);
      final total = _totalTokens(draft.provider);
      final fixed = [
        ...draft.segments,
        ...draft.supplements,
      ].fold<int>(0, (n, s) => n + estimateTokens(s.text ?? '').ceil());
      final costs = [
        for (final m in messages)
          (
            id: m.id,
            tokens: estimateTokens(m.toPromptMessage().content).ceil(),
          ),
      ];
      var episodes = memoryOn ? await store.episodes(chat.id) : <Episode>[];
      var covered = coveredThrough(costs.map((m) => m.id).toList(), episodes);
      final mandatory =
          fixed +
          profiles.fold<int>(0, (n, p) => n + profileFixedTokens(p));
      int uncoveredCost() => costs
          .skip(costs.indexWhere((m) => m.id == covered) + 1)
          .fold<int>(0, (n, m) => n + m.tokens);
      _injectionBudgets[chat.id] = memoryHitBudget(
        total - mandatory - uncoveredCost(),
      );
      String? degradation;
      // 记忆关掉时放不下就只发最近放得下的部分（不整理、不报失败，这是用户自己选的）
      var windowed = false;
      if (!memoryOn) {
        windowed = mandatory + uncoveredCost() > total;
      } else if (mandatory + uncoveredCost() > total) {
        _routes[chat.id] = (provider: draft.provider, model: draft.model);
        _failures.remove(chat.id);
        final overflowAt = DateTime.now();
        final organized = await _enqueue(
          chat,
          'overflow',
          end: end,
          provider: draft.provider,
          model: draft.model,
        );
        // 这次整理是同步的：用户在等回复。超过 5 秒记一条，排查「发出去一直转圈」用
        final waited = DateTime.now().difference(overflowAt).inMilliseconds;
        if (waited > 5000) {
          DiagLog.instance?.event('memory', '发送前先整理前文（上下文放不下），让回复多等了 ${(waited / 1000).toStringAsFixed(1)} s，${organized ? '整理成功' : '整理失败'}');
        }
        episodes = await store.episodes(chat.id);
        covered = coveredThrough(costs.map((m) => m.id).toList(), episodes);
        if (!organized && mandatory + uncoveredCost() > total) {
          degradation = _failures[chat.id] ?? '这段对话还没整理好';
        }
      }
      _injectionBudgets[chat.id] = memoryHitBudget(
        total - mandatory - uncoveredCost(),
      );
      final budget = kernel.caps.get<ContextBudget>(MemCap.budget);
      final request = ContextRequest(
        chatId: chat.id,
        mode: chat.mode,
        characterId: chat.characterId,
        provider: draft.provider,
        totalTokens: total,
        fixedTokens: fixed,
        messages: costs,
        coveredThrough: covered,
        episodes: episodes,
        hits: hits.where((hit) => scopes.contains(hit.scope)).toList(),
        profiles: profiles,
        focusText: focus,
        requestedBranches: requested,
      );
      final baseline = ContextPlan(
        rawFrom: messages.first.id,
        episodeIds: const [],
        hitIds: const [],
        profileScopes: [],
      );
      var plan = await budget?.allocate(request) ?? baseline;
      if (!validContextPlan(request, plan)) plan = baseline;
      if (degradation != null || windowed) {
        final through = costs.indexWhere((m) => m.id == covered);
        var start = costs.length - 1;
        var remaining = total - mandatory - costs.last.tokens;
        while (start > 0 && costs[start - 1].tokens <= remaining) {
          remaining -= costs[--start].tokens;
        }
        if (start > through + 1) {
          plan = ContextPlan(
            rawFrom: costs[start].id,
            episodeIds: const [],
            hitIds: const [],
            profileScopes: plan.profileScopes,
            degradedReason: degradation,
          );
        }
      }
      final fixedPlan = degradation != null || windowed;
      final edited = await kernel.events.intercept(
        MemEv.allocate,
        <String, Object?>{'request': request.toJson(), 'plan': plan.toJson()},
      );
      if (!edited.stopped) {
        try {
          final proposed = decodePlan(object(edited.value['plan']));
          if (!fixedPlan && validContextPlan(request, proposed)) {
            plan = proposed;
          } else if (!fixedPlan) {
            debugPrint('忽略违反原文覆盖范围的分配方案');
          }
        } catch (_) {
          debugPrint('忽略无法解析的分配方案');
        }
      }
      if (!active || !identical(this.store, store)) return;
      if (plan.degradedReason case final String reason) {
        final attempts = _attempts[chat.id] ?? 0;
        ref.read(memoryDegradationProvider(chat.id).notifier).state = attempts;
        kernel.events.emit(MemEv.consolidateFailed, {
          'chatId': chat.id,
          'error': reason,
          'attempts': attempts,
        });
      } else if (degradation != null && _attempts[chat.id] == 3) {
        kernel.events.emit(MemEv.consolidateFailed, {
          'chatId': chat.id,
          'error': degradation,
          'attempts': 3,
        });
      }
      final start = messages.indexWhere((m) => m.id == plan.rawFrom);
      final selectedEpisodes = episodes.where(
        (item) => plan.episodeIds.contains(item.id),
      );
      final selectedHits = request.hits.where(
        (item) => plan.hitIds.contains(item.id),
      );
      if (start > 0) draft.messages.removeRange(0, start);
      void insert(
        List<Segment> into,
        String id,
        Iterable<String> lines,
        int order,
      ) {
        final text = lines.join('\n\n');
        if (text.isEmpty) return;
        final segment = builtinSegment(_id, id, text);
        segmentOrders[segment] = order;
        final index = into.indexWhere(
          (part) => (segmentOrders[part] ?? 0) > order,
        );
        into.insert(index < 0 ? into.length : index, segment);
      }

      final profileText = profiles.isEmpty ? '' : [
        ShieldVault.text('mem_branch_inject_header'),
        for (final profile in profiles)
          '【${_profileLabel(profile.scope)}】\n'
              '${renderProfile(profile, fullBranchIds: plan.branchIds.toSet())}',
      ].where((text) => text.trim().isNotEmpty).join('\n\n');
      insert(draft.segments, 'memory.profile', [profileText], 40);
      insert(
        draft.segments,
        'memory.episodes',
        selectedEpisodes.map((e) => e.text),
        60,
      );
      final attachmentNotes = <String, String>{};
      for (final hit in selectedHits) {
        if (hit.layer != 'record') continue;
        final record = await store.record(hit.id);
        final notes = [
          for (final attachment in record?.attachments ?? const <MemAttachment>[])
            if (attachment.description.trim().isNotEmpty) '［图片：${attachment.description.trim()}］',
        ];
        if (notes.isNotEmpty) attachmentNotes[hit.id] = notes.join('\n');
      }
      insert(draft.supplements, 'memory.recall', [
        if (selectedHits.isNotEmpty) ShieldVault.text('mem_inject_header'),
        for (final hit in selectedHits)
          '${hit.title ?? ''}\n${hit.text}\n${attachmentNotes[hit.id] ?? ''}'.trim(),
      ], 10);
      await _injectMemoryImages(draft, selectedHits, store);
    } catch (error) {
      debugPrint('记忆上下文不可用：${error.runtimeType}');
    }
  }

  /// 把这一段里用户发过的图片挂到新卡上：文字说明先用整理器给这条卡的正文。
  /// 图片本体存进记忆库的 attachments 表；当前存储不支持图片时照常提交文字（不吞错，只是没有图）。
  Future<List<MemoryOp>> _attachImages(Chat chat, List<MemoryOp> ops, MemoryStore store) async {
    final result = <MemoryOp>[];
    for (final op in ops) {
      if (op is! AddOp || op.sources.isEmpty) {
        result.add(op);
        continue;
      }
      final ids = {for (final source in op.sources) ...source.msgIds};
      final paths = <String>[];
      for (final message in chat.messages) {
        if (!ids.contains(message.id) || message.images.isEmpty) continue;
        paths.addAll(message.images);
      }
      final attachments = <MemAttachment>[];
      var unsupported = false;
      for (final path in paths.take(2)) {
        try {
          final bytes = await File(path).readAsBytes();
          if (bytes.isEmpty) continue;
          final name = path.split(RegExp(r'[\\/]')).last;
          final mime = imageMime(name);
          final id = await store.putAttachment(bytes, name: name, mime: mime, description: op.text);
          attachments.add(MemAttachment(id: id, name: name, mime: mime, description: op.text, bytes: bytes.length));
        } on FileSystemException {
          continue;
        } on UnsupportedError {
          unsupported = true;
          break;
        }
      }
      result.add(unsupported || attachments.isEmpty
          ? op
          : AddOp(scope: op.scope, kind: op.kind, title: op.title, text: op.text, importance: op.importance,
              sources: op.sources, attachments: attachments));
    }
    return result;
  }

  /// 上一轮回复里点名的分支（没有 tools 时的降级路径）。
  Set<String> _requestedBranches(Chat chat, int end) {
    for (final message in chat.messages.take(end).toList().reversed) {
      if (message.role != 'assistant' || message.error != null) continue;
      return requestedBranchNames(message.content);
    }
    return const {};
  }

  /// 给记下的图片补上图片本体：只在当前模型真的能看图时，挂到最后一条用户消息上。
  /// 说明文字由 `prepare` 的 memory.recall 片段注入，这一步不替代它。
  Future<void> _injectMemoryImages(RequestDraft draft, Iterable<MemoryHit> hits, MemoryStore store) async {
    if (draft.messages.isEmpty) return;
    final attachments = <MemAttachment>[];
    for (final hit in hits) {
      if (hit.layer != 'record') continue;
      final record = await store.record(hit.id);
      attachments.addAll(record?.attachments ?? const <MemAttachment>[]);
      if (attachments.length >= 2) break;
    }
    if (attachments.isEmpty) return;
    final provider = findLlmProvider(kernel, draft.provider);
    final catalog = provider is PluginModelCatalog ? await (provider as PluginModelCatalog).modelDetails() : null;
    if (!modelSeesImages(model: draft.model, catalog: [for (final m in catalog ?? const <PluginModelInfo>[]) (id: m.id, vision: m.vision)])) return;
    final urls = <String>[];
    for (final attachment in attachments.take(2)) {
      final bytes = await store.attachmentBytes(attachment.id);
      if (bytes == null || bytes.isEmpty) continue;
      urls.add(imageDataUrl(mime: attachment.mime, bytes: bytes));
    }
    if (urls.isEmpty) return;
    final index = draft.messages.lastIndexWhere((message) => message.role == 'user');
    if (index < 0) return;
    draft.messages[index] = draft.messages[index].withImages([...draft.messages[index].images, ...urls]);
  }

  @override
  Future<Map<String, Object?>?> tool(
    String name,
    Object? args,
    String chatId,
  ) async {
    if (!const {
      'memory_search',
      'history_search',
      'knowledge_search',
      'memory_branch',
    }.contains(name)) {
      return null;
    }
    final store = this.store;
    final recall = kernel.caps.get<MemoryRecall>(MemCap.recall);
    final chat = ref.read(chatsProvider.notifier).byId(chatId);
    if (store == null || chat == null) {
      return {'ok': false, 'error': '记忆搜索暂不可用'};
    }
    if (name == 'memory_branch') {
      final query = args is Map && args['name'] is String ? (args['name'] as String).trim() : '';
      if (query.isEmpty) return {'ok': false, 'error': '请提供分支名'};
      final scopes = await _scopes(store, chat);
      final found = <Map<String, Object?>>[];
      for (final scope in scopes) {
        if (!const {'user', 'character', 'library'}.contains(MemScope.kindOf(scope))) continue;
        final profile = await store.profile(scope);
        if (profile == null) continue;
        for (final branch in profile.activeBranches) {
          if (branch.name == query || branch.id == query ||
              branch.name.contains(query) || query.contains(branch.name)) {
            found.add({'scope': scope, 'name': branch.name, 'summary': branch.summary,
              'text': branchFullText(branch)});
          }
        }
      }
      if (found.isEmpty) return {'ok': false, 'error': '没有这个分支'};
      return {'ok': true, 'content': found.take(3).toList()};
    }
    if (recall == null) return {'ok': false, 'error': '记忆搜索暂不可用'};
    if (args is! Map || args['query'] is! String) {
      return {'ok': false, 'error': '请提供搜索内容'};
    }
    final scopes = switch (name) {
      'history_search' => {
        for (final other in ref.read(chatsProvider))
          if (other.id == chat.id ||
              (chat.characterId != null &&
                  other.characterId == chat.characterId))
            MemScope.chat(other.id),
      },
      'knowledge_search' => {
        for (final library in await store.libraries())
          if (args['library'] == null ||
              args['library'] == library.id ||
              args['library'] == library.name)
            MemScope.library(library.id),
      },
      _ => await _scopes(store, chat),
    };
    final layers = switch (name) {
      'history_search' => const {'message'},
      'knowledge_search' => const {'record'},
      _ => const {'record', 'episode'},
    };
    final hits = await recall.search(
      MemoryQuery(
        text: args['query'] as String,
        scopes: scopes,
        layers: layers,
      ),
    );
    final chats = ref.read(chatsProvider.notifier);
    final result = <Map<String, Object?>>[];
    for (final hit in hits) {
      if (!scopes.contains(hit.scope) || !layers.contains(hit.layer)) continue;
      final origin = chats.byId(hit.chatId);
      final at =
          origin?.messages
              .where((msg) => msg.id == hit.msgId)
              .firstOrNull
              ?.at ??
          (hit.layer == 'record'
              ? (await store.record(hit.id))?.createdAt
              : null);
      final title = origin?.title ?? hit.title ?? hit.scope;
      final date = at?.toLocal().toIso8601String().split('T').first;
      result.add({
        ...hit.toJson(),
        '来源': date == null ? title : '$title · $date',
      });
    }
    return {'ok': true, 'content': result};
  }
}

int _totalTokens(String provider) =>
    provider == 'site' ? kSiteWindowTokens : 100000;

bool validContextPlan(ContextRequest request, ContextPlan plan) {
  final start = request.messages.indexWhere((m) => m.id == plan.rawFrom);
  final through = request.messages.indexWhere(
    (m) => m.id == request.coveredThrough,
  );
  final branchIds = {
    for (final profile in request.profiles)
      for (final branch in profile.branches) branch.id,
  };
  return plan.degradedReason == null &&
      (request.messages.isEmpty
          ? plan.rawFrom.isEmpty
          : start >= 0 && start <= through + 1) &&
      request.episodes.map((e) => e.id).toSet().containsAll(plan.episodeIds) &&
      request.hits.map((h) => h.id).toSet().containsAll(plan.hitIds) &&
      branchIds.containsAll(plan.branchIds) &&
      request.profiles
          .map((p) => p.scope)
          .toSet()
          .containsAll(plan.profileScopes);
}
