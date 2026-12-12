import 'dart:async';

import 'package:pocket_tavern/data/models.dart';
import 'package:pocket_tavern/kernel/api.dart';
import 'package:pocket_tavern/kernel/builtin/common.dart';
import 'package:pocket_tavern/llm/model_source.dart';

class CommittedEntry {
  const CommittedEntry({
    required this.ops,
    required this.origin,
    required this.chatId,
    required this.undoToken,
  });
  final List<MemoryOp> ops;
  final String origin;
  final String? chatId;
  final String? undoToken;
}

class _Snapshot {
  _Snapshot({
    required this.records,
    required this.episodes,
    required this.profiles,
    required this.cursors,
  });
  final Map<String, MemoryRecord> records;
  final Map<String, List<Episode>> episodes;
  final Map<String, List<Profile>> profiles;
  final Map<String, String> cursors;
}

/// 内存版 FakeMemoryStore，完整实现 MemoryStore 契约（版本链、原子 commit、undo、档案历史、知识库）。
class FakeMemoryStore implements MemoryStore {
  FakeMemoryStore({this.eventBus});

  final EventBus? eventBus;

  final _records = <String, MemoryRecord>{};
  final _episodes = <String, List<Episode>>{};
  final _profiles = <String, List<Profile>>{};
  final _libraries = <String, Library>{};
  final _archivedLibraries = <String>{};
  final _cursors = <String, String>{};
  final _scopes = <String, Set<String>>{};
  final _receipts = <String, Map<String, Object?>>{};
  final _quarantine = <({String table, String id, String raw, String error})>[];
  final _messages = <String, List<({String chatId, String msgId, String scope, String text})>>{};
  final _attachments = <String, List<int>>{};
  final _undoSnapshots = <String, _Snapshot>{};
  final _changes = StreamController<MemoryChange>.broadcast();

  final commitLog = <CommittedEntry>[];
  final undoLog = <String>[];
  final archivedLibraryLog = <String>[];

  int _seq = 0;

  String _nextId(String prefix) => '${prefix}_${++_seq}';

  void seedRecord(MemoryRecord r) => _records[r.id] = r;

  void seedEpisode(Episode ep) => (_episodes[ep.chatId] ??= []).add(ep);

  void seedProfile(Profile p) {
    final list = _profiles[p.scope] ??= [];
    list.add(p);
    list.sort((a, b) => b.version.compareTo(a.version));
  }

  void seedLibrary(Library lib) => _libraries[lib.id] = lib;

  void dispose() {
    _changes.close();
  }

  _Snapshot _takeSnapshot() => _Snapshot(
    records: Map.of(_records),
    episodes: {for (final e in _episodes.entries) e.key: [...e.value]},
    profiles: {for (final e in _profiles.entries) e.key: [...e.value]},
    cursors: Map.of(_cursors),
  );

  void _emit(MemoryChange change) {
    if (!_changes.isClosed) _changes.add(change);
    eventBus?.emit(MemEv.changed, change.toJson());
  }

  @override
  Stream<MemoryChange> get changes => _changes.stream;

  @override
  Future<List<MemoryRecord>> records({Set<String>? scopes, String status = 'active', Set<String>? kinds}) async => [
    for (final r in _records.values)
      if ((status == 'all' || r.status == status) &&
          (scopes == null || scopes.contains(r.scope)) &&
          (kinds == null || kinds.contains(r.kind)))
        r,
  ];

  @override
  Future<MemoryRecord?> record(String id) async => _records[id];

  @override
  Future<List<MemoryRecord>> history(String id) async {
    final out = <MemoryRecord>[];
    String? cur = id;
    final seen = <String>{};
    while (cur != null && seen.add(cur)) {
      final rec = _records[cur];
      if (rec == null) break;
      out.add(rec);
      cur = rec.supersedes;
    }
    return out;
  }

  @override
  Future<List<Episode>> episodes(String chatId) async => List.unmodifiable(_episodes[chatId] ?? const []);

  @override
  Future<Profile?> profile(String scope) async {
    final list = _profiles[scope];
    if (list == null || list.isEmpty) return null;
    return list.first;
  }

  @override
  Future<List<Profile>> profileHistory(String scope) async => List.unmodifiable(_profiles[scope] ?? const []);

  @override
  Future<List<Library>> libraries() async => [
    for (final lib in _libraries.values)
      if (!_archivedLibraries.contains(lib.id)) lib,
  ];

  @override
  Future<Library> saveLibrary(Library library) async {
    _archivedLibraries.remove(library.id);
    _libraries[library.id] = library;
    _emit(MemoryChange(scopes: {MemScope.library(library.id)}, origin: 'user'));
    return library;
  }

  @override
  Future<void> archiveLibrary(String id) async {
    _archivedLibraries.add(id);
    archivedLibraryLog.add(id);
    final scope = MemScope.library(id);
    for (final entry in _records.entries.toList()) {
      if (entry.value.scope == scope && entry.value.status == 'active') {
        final r = entry.value;
        _records[r.id] = MemoryRecord(
          id: r.id,
          scope: r.scope,
          kind: r.kind,
          title: r.title,
          text: r.text,
          sources: r.sources,
          importance: r.importance,
          pinned: r.pinned,
          supersedes: r.supersedes,
          status: 'archived',
          createdAt: r.createdAt,
          origin: r.origin,
        );
      }
    }
    _emit(MemoryChange(scopes: {scope}, origin: 'user'));
  }

  @override
  Future<CommitResult> commit(
    List<MemoryOp> ops, {
    required String origin,
    String? chatId,
    String? advanceCursorTo,
    String? receiptKey,
    Map<String, Object?>? receipt,
  }) async {
    final saved = _receipts[receiptKey];
    if (saved != null) return CommitResult(applied: [], rejected: [], undoToken: saved['token'] as String?);
    final snapshot = _takeSnapshot();
    final applied = <String>[];
    final rejected = <({Map<String, Object?> op, String reason})>[];
    final touchedScopes = <String>{};
    final now = DateTime.now();

    for (final op in ops) {
      switch (op) {
        case AddOp():
          final id = _nextId('rec');
          _records[id] = MemoryRecord(
            id: id,
            scope: op.scope,
            kind: op.kind,
            title: op.title,
            text: op.text,
            sources: op.sources,
            importance: op.importance,
            createdAt: now,
            origin: origin,
          );
          applied.add(id);
          touchedScopes.add(op.scope);
        case UpdateOp():
          final old = _records[op.target];
          if (old == null || old.status != 'active') {
            rejected.add((op: op.toJson(), reason: '目标不存在或已归档'));
            continue;
          }
          if (op.pinned != null && origin != 'user') {
            rejected.add((op: op.toJson(), reason: '仅用户提交允许修改置顶状态'));
            continue;
          }
          _records[old.id] = MemoryRecord(
            id: old.id,
            scope: old.scope,
            kind: old.kind,
            title: old.title,
            text: old.text,
            sources: old.sources,
            importance: old.importance,
            pinned: old.pinned,
            supersedes: old.supersedes,
            status: 'archived',
            createdAt: old.createdAt,
            origin: old.origin,
          );
          final id = _nextId('rec');
          _records[id] = MemoryRecord(
            id: id,
            scope: old.scope,
            kind: op.kind ?? old.kind,
            title: op.title ?? old.title,
            text: op.text ?? old.text,
            sources: op.sources.isEmpty ? old.sources : op.sources,
            importance: op.importance ?? old.importance,
            pinned: op.pinned ?? old.pinned,
            supersedes: old.id,
            status: 'active',
            createdAt: now,
            origin: origin,
          );
          applied.add(id);
          touchedScopes.add(old.scope);
        case MergeOp():
          final valid = [
            for (final tid in op.targets)
              if (_records[tid] != null && _records[tid]!.status == 'active' && !_records[tid]!.pinned)
                _records[tid]!,
          ];
          if (valid.isEmpty) {
            rejected.add((op: op.toJson(), reason: '没有可合并的目标'));
            continue;
          }
          for (final old in valid) {
            _records[old.id] = MemoryRecord(
              id: old.id,
              scope: old.scope,
              kind: old.kind,
              title: old.title,
              text: old.text,
              sources: old.sources,
              importance: old.importance,
              pinned: old.pinned,
              supersedes: old.supersedes,
              status: 'archived',
              createdAt: old.createdAt,
              origin: old.origin,
            );
          }
          final id = _nextId('rec');
          _records[id] = MemoryRecord(
            id: id,
            scope: valid.first.scope,
            kind: op.kind,
            title: op.title,
            text: op.text,
            supersedes: valid.first.id,
            status: 'active',
            createdAt: now,
            origin: origin,
          );
          applied.add(id);
          touchedScopes.add(valid.first.scope);
        case ArchiveOp():
          final old = _records[op.target];
          if (old == null || old.status != 'active') {
            rejected.add((op: op.toJson(), reason: '目标不存在或已归档'));
            continue;
          }
          _records[old.id] = MemoryRecord(
            id: old.id,
            scope: old.scope,
            kind: old.kind,
            title: old.title,
            text: old.text,
            sources: old.sources,
            importance: old.importance,
            pinned: old.pinned,
            supersedes: old.supersedes,
            status: 'archived',
            createdAt: old.createdAt,
            origin: old.origin,
          );
          applied.add(old.id);
          touchedScopes.add(old.scope);
        case ProfileOp():
          final cur = _profiles[op.scope]?.firstOrNull;
          final curVer = cur?.version ?? 0;
          if (op.basedOnVersion != curVer) {
            rejected.add((op: op.toJson(), reason: '版本冲突'));
            continue;
          }
          final next = Profile(
            scope: op.scope,
            text: op.text,
            version: curVer + 1,
            updatedAt: now,
            origin: origin,
          );
          (_profiles[op.scope] ??= []).insert(0, next);
          applied.add('${op.scope}@v${next.version}');
          touchedScopes.add(op.scope);
        case EpisodeOp():
          final id = _nextId('ep');
          (_episodes[op.chatId] ??= []).add(
            Episode(
              id: id,
              chatId: op.chatId,
              fromMsgId: op.fromMsgId,
              toMsgId: op.toMsgId,
              text: op.text,
              createdAt: now,
              model: op.model,
            ),
          );
          applied.add(id);
          touchedScopes.add(MemScope.chat(op.chatId));
        case BranchOp():
          // 界面测试替身不模拟分支树：明确拒绝，不假装成功。
          rejected.add((op: op.toJson(), reason: '测试替身未实现分支操作'));
      }
    }

    if (advanceCursorTo != null && chatId != null) {
      _cursors[chatId] = advanceCursorTo;
    }

    final token = applied.isEmpty && advanceCursorTo == null ? null : _nextId('undo');
    if (receiptKey != null) _receipts[receiptKey] = {...?receipt, 'token': token};
    if (token != null) {
      _undoSnapshots[token] = snapshot;
    }
    commitLog.add(CommittedEntry(ops: ops, origin: origin, chatId: chatId, undoToken: token));
    if (touchedScopes.isNotEmpty || token != null) {
      _emit(MemoryChange(scopes: touchedScopes, chatId: chatId, origin: origin, undoToken: token));
    }
    return CommitResult(applied: applied, rejected: rejected, undoToken: token);
  }

  @override
  Future<bool> undo(String undoToken) async {
    undoLog.add(undoToken);
    final snap = _undoSnapshots.remove(undoToken);
    _receipts.removeWhere((_, r) => r['token'] == undoToken);
    if (snap == null) return false;
    final affected = <String>{
      for (final r in _records.values) r.scope,
      for (final r in snap.records.values) r.scope,
      ..._profiles.keys,
      ...snap.profiles.keys,
    };
    _records
      ..clear()
      ..addAll(snap.records);
    _episodes
      ..clear()
      ..addAll(snap.episodes);
    _profiles
      ..clear()
      ..addAll(snap.profiles);
    _cursors
      ..clear()
      ..addAll(snap.cursors);
    _emit(MemoryChange(scopes: affected, origin: 'undo'));
    return true;
  }

  @override
  Future<String?> cursor(String chatId) async => _cursors[chatId];

  @override
  Future<Map<String, Object?>?> receipt(String receiptKey) async => _receipts[receiptKey];

  @override
  Future<Set<String>> chatScopes(String chatId) async => {...?_scopes[chatId]};

  @override
  Future<void> setChatScopes(String chatId, Set<String> libraryScopes) async {
    _scopes[chatId] = {...libraryScopes};
    _emit(MemoryChange(scopes: libraryScopes, chatId: chatId, origin: 'user'));
  }

  @override
  Future<List<MemoryHit>> searchText(String query, {required Set<String> scopes,
    Set<String> layers = const {'record', 'episode', 'message'}, int limit = 12, bool includeArchived = false}) =>
    FakeMemoryRecall(this, messages: _messages.values.expand((m) => m).toList()).search(
      MemoryQuery(text: query, scopes: scopes, layers: layers, limit: limit, includeArchived: includeArchived));

  @override
  Future<List<({String table, String id, String raw, String error})>> quarantined() async => List.of(_quarantine);

  @override
  Future<void> dropQuarantined(String table, String id) async {
    _quarantine.removeWhere((row) => row.table == table && row.id == id);
    _emit(const MemoryChange(scopes: {}, origin: 'user'));
  }

  @override
  Future<void> indexMessages(String chatId, List<({String id, String role, String text, DateTime at})> messages) async {
    _messages[chatId] = [
      for (final message in messages)
        (chatId: chatId, msgId: message.id, scope: MemScope.chat(chatId), text: message.text),
    ];
  }

  @override
  Future<void> unindexChat(String chatId) async => _messages.remove(chatId);

  @override
  Future<String> putAttachment(List<int> bytes, {required String name, required String mime, String description = ''}) async {
    final id = _nextId('attachment');
    _attachments[id] = [...bytes];
    return id;
  }

  @override
  Future<List<int>?> attachmentBytes(String id) async => _attachments[id];

  @override
  Future<List<int>> export() async => const [];

  @override
  Future<void> restore(List<int> bytes) async {}
}

class FakeMemoryRecall implements MemoryRecall {
  FakeMemoryRecall(this.store, {this.messages = const []});

  final FakeMemoryStore store;
  final List<({String chatId, String msgId, String scope, String text})> messages;
  final queries = <MemoryQuery>[];

  @override
  Future<List<MemoryHit>> search(MemoryQuery query) async {
    queries.add(query);
    final q = query.text.trim().toLowerCase();
    if (q.isEmpty) return const [];
    final hits = <MemoryHit>[];

    if (query.layers.contains('profile')) {
      for (final scope in query.scopes) {
        final p = await store.profile(scope);
        if (p != null && p.text.toLowerCase().contains(q)) {
          hits.add(MemoryHit(layer: 'profile', id: '$scope@v${p.version}', scope: scope, text: p.text, score: 3.0));
        }
      }
    }

    if (query.layers.contains('record')) {
      final active = await store.records(scopes: query.scopes, status: 'active', kinds: query.kinds);
      final archived = query.includeArchived
          ? await store.records(scopes: query.scopes, status: 'archived', kinds: query.kinds)
          : const <MemoryRecord>[];
      for (final r in [...active, ...archived]) {
        final hay = '${r.title ?? ''} ${r.text}'.toLowerCase();
        if (hay.contains(q)) {
          hits.add(
            MemoryHit(
              layer: 'record',
              id: r.id,
              scope: r.scope,
              title: r.title,
              text: r.text,
              score: 2.0,
              chatId: r.sources.firstOrNull?.chatId,
              msgId: r.sources.firstOrNull?.msgIds.firstOrNull,
            ),
          );
        }
      }
    }

    if (query.layers.contains('episode')) {
      for (final sc in query.scopes) {
        if (MemScope.kindOf(sc) != 'chat') continue;
        final cid = MemScope.idOf(sc);
        if (cid == null) continue;
        for (final ep in await store.episodes(cid)) {
          if (ep.text.toLowerCase().contains(q)) {
            hits.add(
              MemoryHit(
                layer: 'episode',
                id: ep.id,
                scope: sc,
                text: ep.text,
                score: 1.5,
                chatId: ep.chatId,
                msgId: ep.fromMsgId,
              ),
            );
          }
        }
      }
    }

    if (query.layers.contains('message')) {
      for (final m in messages) {
        if (query.scopes.contains(m.scope) && m.text.toLowerCase().contains(q)) {
          hits.add(
            MemoryHit(
              layer: 'message',
              id: m.msgId,
              scope: m.scope,
              text: m.text,
              score: 1.0,
              chatId: m.chatId,
              msgId: m.msgId,
            ),
          );
        }
      }
    }

    return hits.take(query.limit).toList();
  }
}

class FakeMemoryConsolidator implements MemoryConsolidator {
  FakeMemoryConsolidator(this._handler);
  final Future<ConsolidateResult> Function(ConsolidateRequest req) _handler;
  final requests = <ConsolidateRequest>[];

  @override
  Future<ConsolidateResult> consolidate(ConsolidateRequest request) async {
    requests.add(request);
    return _handler(request);
  }
}


/// 只提供整理选路的管线替身：界面必须经 routeFor 选来源，不能自己挑。
class FakeChatMemoryPipeline implements ChatMemoryPipeline {
  FakeChatMemoryPipeline(this.source, {this.provider = 'test.provider', this.model = 'test-model'});
  final ModelSource source;
  final String provider, model;
  final routed = <String>[];

  @override
  ({ModelSource source, String provider, String model}) routeFor(Chat chat) {
    routed.add(chat.id);
    return (source: source, provider: provider, model: model);
  }

  @override
  void leave(String chatId) {}
  @override
  Future<bool> organize(Chat chat, {UsageSink? onUsage}) async => false;
  @override
  Future<void> prepare(RequestDraft draft, Chat chat, int end, {required bool includeKnowledge}) async {}
  @override
  Future<Map<String, Object?>?> tool(String name, Object? args, String chatId) async => null;
}
