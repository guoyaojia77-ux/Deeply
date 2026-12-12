import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/settings.dart';
import '../data/chat_store.dart';
import '../data/models.dart';
import '../ext/pack_files.dart';
import '../llm/key_detect.dart';
import '../llm/key_profiles.dart';
import 'action_changes.dart';
import 'actions.dart';
import 'card_parser.dart';

const _logKey = 'agentActionsV1';

class ActionReceipt {
  const ActionReceipt({
    required this.id,
    required this.fence,
    required this.op,
    required this.description,
    required this.at,
    required this.status,
    this.changes = const [],
    this.keyImport,
  });

  final String id, fence, op, description, status;
  final DateTime at;
  final List<ActionChange> changes;
  final Json? keyImport;

  bool get destructive => agentActions[(fence, op)]?.destructive ?? false;
  bool get expired => DateTime.now().difference(at) >= const Duration(days: 7);
  bool get canUndo => (status == 'applied' || status == 'undoing') && (!destructive || !expired);

  Json toJson() => {
    'id': id,
    'fence': fence,
    'op': op,
    'description': description,
    'at': at.millisecondsSinceEpoch,
    'status': status,
    'changes': changes.map((change) => change.toJson()).toList(),
    'keyImport': ?keyImport,
  };

  factory ActionReceipt.fromJson(Json j) => ActionReceipt(
    id: j['id'] as String,
    fence: j['fence'] as String,
    op: j['op'] as String,
    description: j['description'] as String,
    at: DateTime.fromMillisecondsSinceEpoch(j['at'] as int),
    status: j['status'] as String,
    changes: [for (final change in j['changes'] as List? ?? const []) ActionChange.fromJson(change as Json)],
    keyImport: j['keyImport'] as Json?,
  );

  ActionReceipt withStatus(String value) => ActionReceipt(
    id: id,
    fence: fence,
    op: op,
    description: description,
    at: at,
    status: value,
    changes: value == 'undone' || value == 'expired' ? const [] : changes,
    keyImport: value == 'undone' || value == 'expired' ? null : keyImport,
  );
}

final actionNoticeProvider = NotifierProvider<ActionNotice, ActionReceipt?>(ActionNotice.new);

class ActionNotice extends Notifier<ActionReceipt?> {
  @override
  ActionReceipt? build() => null;
  void show(ActionReceipt receipt) => state = receipt;
}

final actionLogProvider = NotifierProvider<ActionLog, List<ActionReceipt>>(ActionLog.new);

class ActionLog extends Notifier<List<ActionReceipt>> {
  Future<void>? _pending;

  @override
  List<ActionReceipt> build() {
    try {
      final saved = ref.watch(prefsProvider).getString(_logKey);
      if (saved == null) return const [];
      return _retained((jsonDecode(saved) as List).cast<Json>().map(ActionReceipt.fromJson).toList());
    } catch (_) {
      return const [];
    }
  }

  List<ActionReceipt> _retained(List<ActionReceipt> records) => [
    for (var i = 0; i < records.length; i++)
      if (i < 100 ||
          records[i].destructive && !records[i].expired ||
          const {'applying', 'undoing', 'rollback'}.contains(records[i].status))
        if (records[i].destructive && records[i].expired && records[i].status == 'applied')
          records[i].withStatus('expired')
        else
          records[i],
  ];

  Future<T> _serialize<T>(Future<T> Function() task) {
    final prev = _pending;
    final next = prev == null ? Future<T>.sync(task) : prev.then((_) => task());
    late final Future<void> tail;
    tail = next.then<void>((_) {}, onError: (Object _, StackTrace _) {}).whenComplete(() {
      if (identical(_pending, tail)) _pending = null;
    });
    _pending = tail;
    return next;
  }

  Future<void> _save(ActionReceipt receipt) async {
    final index = state.indexWhere((item) => item.id == receipt.id);
    final next = [...state];
    if (index < 0) {
      next.insert(0, receipt);
    } else {
      next[index] = receipt;
    }
    await _writeLog(_retained(next));
  }

  Future<void> _writeLog(List<ActionReceipt> records) async {
    if (!await ref.read(prefsProvider).setString(_logKey, jsonEncode(records.map((r) => r.toJson()).toList()))) {
      throw const FormatException('操作记录没存好，再试一次');
    }
    state = records;
  }

  ActionReceipt? receipt(String id) => state.where((item) => item.id == id).firstOrNull;

  Future<String> execute(Chat chat, Msg reply, ActionCard card, {bool confirmed = false}) => _serialize(() async {
    final id = actionCardId(reply.id, reply.cur, card, reply.content);
    final records = reply.v.actions;
    var index = records.indexWhere((item) => item['cardHash'] == id);
    final existing = index < 0 ? null : records[index];
    if (existing?['status'] == 'applied' || existing?['status'] == 'undone') {
      return receipt(id)?.status ?? (existing!['status'] as String);
    }
    String storeResult(String status, {String? error, String? description}) {
      final item = {
        'cardHash': id,
        'fence': card.fence,
        'op': card.op,
        'status': status,
        if (status == 'applied') 'undoId': id,
        'error': ?error,
        'description': ?description,
      };
      if (index < 0) {
        index = records.length;
        records.add(item);
      } else {
        records[index] = item;
      }
      return status;
    }

    final ctx = AgentContext(ref, chat, reply);
    var pending = receipt(id);
    try {
      if (pending?.status == 'applied' || pending?.status == 'undone') {
        return storeResult(pending!.status, description: pending.description);
      }
      if (pending?.status == 'rollback') {
        await _restore(pending!, allowRestored: true);
        await _save(pending.withStatus('failed'));
        pending = null;
      }
      final json = card.json;
      if (json == null) throw const FormatException('卡片内容不完整或格式有误');
      if (keyMatches(jsonEncode(json)).isNotEmpty) throw const FormatException('卡片里含有凭证，请把钥匙直接粘贴到输入框');
      final action = agentActions[(card.fence, card.op)];
      if (action == null) {
        final options = agentActions.values.where((a) => a.fence == card.fence).map((a) => a.op).join('、');
        throw FormatException('操作可选：$options');
      }
      if (!confirmed && !ref.read(settingsProvider).aiDirectActions && pending?.status != 'applying') {
        return storeResult('pending');
      }
      if (pending?.status != 'applying') {
        storeResult('waiting');
        final spec = {...json};
        final plan = (await action.apply(ctx, action.op, spec))
            .where((change) => !sameActionValue(change.before, change.after))
            .toList();
        pending = ActionReceipt(
          id: id,
          fence: card.fence,
          op: action.op,
          description: action.describe(spec),
          at: DateTime.now(),
          status: 'applying',
          changes: plan,
        );
        ctx.changes.chats.save(chat);
        await ctx.changes.chats.checkpoint();
        await _save(pending);
      }
      final applying = pending!;
      try {
        await _apply(applying);
      } catch (_) {
        await _save(applying.withStatus('rollback'));
        await _restore(applying, allowRestored: true);
        await _save(applying.withStatus('failed'));
        rethrow;
      }
      final applied = applying.withStatus('applied');
      await _save(applied);
      ref.read(actionNoticeProvider.notifier).show(applied);
      return storeResult('applied', description: applied.description);
    } on FormatException catch (error) {
      return storeResult('failed', error: error.message.toString());
    } on ExtError catch (error) {
      return storeResult('failed', error: error.toString());
    } on TypeError {
      return storeResult('failed', error: '卡片里的字段格式有误');
    } catch (_) {
      return storeResult('failed', error: '这次没存好，再试一次');
    }
  });

  Future<void> _apply(ActionReceipt item) async {
    final changes = ActionChanges(ref);
    for (final change in item.changes) {
      if (change.domain == 'memoryCommit') {
        await changes.applyMemoryChange(change);
        continue;
      }
      final current = changes.read(change.domain, change.id);
      if (sameActionValue(current, change.after)) continue;
      if (!sameActionValue(current, change.before)) throw const FormatException('内容已变动，请重试');
      await changes.write(change, change.after);
    }
  }

  Future<void> recover() async {
    await _serialize(() async {
      if (!ref.mounted) return;
      await _writeLog(_retained(state));
      for (final item in [...state].reversed) {
        if (item.status == 'applying' || item.status == 'rollback') {
          try {
            if (item.status == 'applying') {
              if (item.keyImport case final imported?) {
                final present = ref
                    .read(keyProfilesProvider)
                    .profiles
                    .any(
                      (p) =>
                          p.id == imported['profile'] &&
                          List.generate(p.keys.length, p.keyIdAt).contains(imported['keyId']),
                    );
                await _save(item.withStatus(present ? 'applied' : 'failed'));
              } else {
                await _apply(item);
                await _save(item.withStatus('applied'));
              }
            } else {
              await _restore(item, allowRestored: true);
              await _save(item.withStatus('failed'));
            }
          } catch (_) {
            // An interrupted operation remains available for review or retry.
          }
        }
      }
    });
    if (!ref.mounted) return;
    for (final item in state.where((entry) => entry.status == 'undoing').toList()) {
      await undo(item.id);
    }
  }

  Future<void> _restore(ActionReceipt item, {required bool allowRestored}) async {
    final store = ActionChanges(ref);
    final plans = <ActionChange>[];
    for (final change in item.changes.reversed) {
      if (change.domain == 'memoryCommit') {
        await store.undoMemoryChange(change);
        continue;
      }
      final current = store.read(change.domain, change.id);
      final restored = restoreActionValue(current, change.after, change.before, allowRestored: allowRestored);
      if (!sameActionValue(current, restored)) plans.add(ActionChange(change.domain, change.id, restored, change.after));
    }
    final handler = agentActions[(item.fence, item.op)];
    if (handler == null) return;
    for (final change in plans) {
      await handler.undo(store, change);
    }
  }

  Future<String?> undo(String id) => _serialize(() async {
    final item = receipt(id);
    if (item?.status == 'undone') return null;
    if (item == null || !item.canUndo) return '这条操作已过撤销期限';
    try {
      if (item.status != 'undoing') await _save(item.withStatus('undoing'));
      if (item.keyImport case final imported?) {
        await ref
            .read(keyProfilesProvider.notifier)
            .removeKey(
              imported['profile'] as String,
              imported['keyId'] as String,
              removeEmpty: imported['created'] == true,
              restoreActive: imported['activeBefore'] as String?,
            );
      } else {
        await _restore(item, allowRestored: true);
      }
      await _save(item.withStatus('undone'));
      final chatStore = ref.read(chatsProvider.notifier);
      for (final chat in ref.read(chatsProvider)) {
        var changed = false;
        for (final message in chat.messages) {
          for (final version in message.versions) {
            for (final record in version.actions.where((record) => record['cardHash'] == id)) {
              record['status'] = 'undone';
              changed = true;
            }
          }
        }
        if (changed) chatStore.save(chat);
      }
      return null;
    } on FormatException catch (error) {
      return error.message.toString();
    } catch (_) {
      return '没能撤销，再试一次';
    }
  });

  Future<({KeyProfile profile, ActionReceipt? receipt})> importKey(DetectedKey detected) => _serialize(() async {
    ActionReceipt? prepared;
    final result = await ref
        .read(keyProfilesProvider.notifier)
        .importKey(
          detected,
          beforeWrite: (result) async {
            final profile = result.profile;
            final receipt = ActionReceipt(
              id: 'key-${newId()}',
              fence: 'key',
              op: 'import',
              description: '已导入 ${profile.name} 钥匙',
              at: DateTime.now(),
              status: 'applying',
              keyImport: {
                'profile': profile.id,
                'keyId': profile.keyIdAt(profile.keys.indexOf(detected.key)),
                'created': result.before == null,
                'activeBefore': result.activeBefore,
              },
            );
            await _save(receipt);
            prepared = receipt;
          },
        );
    final applied = prepared?.withStatus('applied');
    if (applied != null) await _save(applied);
    return (profile: result.profile, receipt: applied);
  });
}
