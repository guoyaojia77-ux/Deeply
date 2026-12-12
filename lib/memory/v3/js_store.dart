import 'dart:async';

import '../../kernel/memory_api.dart';
import 'codec.dart';

typedef MemoryJsCall = Future<Object?> Function(String method, List<Object?> args);

CommitResult decodeCommit(Json j) => CommitResult(
  applied: strings(j['applied']),
  rejected: [
    for (final raw in (j['rejected'] as List? ?? const []))
      (op: object(object(raw)['op']), reason: object(raw)['reason'] as String),
  ],
  undoToken: j['undoToken'] as String?,
);

Json encodeCommit(CommitResult result) => {
  'applied': result.applied,
  'rejected': [for (final entry in result.rejected) {'op': entry.op, 'reason': entry.reason}],
  'undoToken': result.undoToken,
};

class JsMemoryStore extends MemoryStore {
  JsMemoryStore(this._call, this.onChange);
  final MemoryJsCall _call;
  final void Function(MemoryChange) onChange;
  final _changes = StreamController<MemoryChange>.broadcast();

  void close() => unawaited(_changes.close());

  void _notify(MemoryChange change) {
    if (_changes.isClosed) return;
    _changes.add(change);
    onChange(change);
  }

  Future<List<T>> _list<T>(String method, List<Object?> args, T Function(Json) decode) async =>
      [for (final raw in await _call(method, args) as List) decode(object(raw))];

  @override
  Stream<MemoryChange> get changes => _changes.stream;

  @override
  Future<List<MemoryRecord>> records({Set<String>? scopes, String status = 'active', Set<String>? kinds}) async =>
      (await _list('records', [{
        if (scopes != null) 'scopes': scopes.toList(), 'status': status, if (kinds != null) 'kinds': kinds.toList(),
      }], decodeRecord)).where((r) => (scopes == null || scopes.contains(r.scope)) &&
          (status == 'all' || r.status == status) && (kinds == null || kinds.contains(r.kind))).toList();

  @override
  Future<MemoryRecord?> record(String id) async {
    final result = await _call('record', [id]);
    if (result == null) return null;
    final record = decodeRecord(object(result));
    return record.id == id ? record : null;
  }

  @override
  Future<List<MemoryRecord>> history(String id) => _list('history', [id], decodeRecord);

  @override
  Future<List<Episode>> episodes(String chatId) async =>
      (await _list('episodes', [chatId], decodeEpisode)).where((episode) => episode.chatId == chatId).toList();

  @override
  Future<Profile?> profile(String scope) async {
    final result = await _call('profile', [scope]);
    if (result == null) return null;
    final profile = decodeProfile(object(result));
    return profile.scope == scope ? profile : null;
  }

  @override
  Future<List<Profile>> profileHistory(String scope) async =>
      (await _list('profileHistory', [scope], decodeProfile)).where((p) => p.scope == scope).toList();

  @override
  Future<List<Library>> libraries() => _list('libraries', [], decodeLibrary);

  @override
  Future<Library> saveLibrary(Library library) async {
    final saved = decodeLibrary(object(await _call('saveLibrary', [library.toJson()])));
    _notify(MemoryChange(scopes: {MemScope.library(saved.id)}, origin: 'user'));
    return saved;
  }

  @override
  Future<void> archiveLibrary(String id) async {
    await _call('archiveLibrary', [id]);
    _notify(MemoryChange(scopes: {MemScope.library(id)}, origin: 'user'));
  }

  @override
  Future<CommitResult> commit(List<MemoryOp> ops, {required String origin, String? chatId, String? advanceCursorTo,
      String? receiptKey, Json? receipt}) async {
    final scopes = <String>{
      if (chatId != null) MemScope.chat(chatId),
      for (final op in ops)
        if (op is AddOp)
          op.scope
        else if (op is ProfileOp)
          op.scope
        else if (op is BranchOp)
          op.scope
        else if (op is EpisodeOp)
          MemScope.chat(op.chatId),
    };
    final result = decodeCommit(object(await _call('commit', [
      [for (final op in ops) op.toJson()],
      {'origin': origin, 'chatId': chatId, 'advanceCursorTo': advanceCursorTo,
        'receiptKey': ?receiptKey, 'receipt': ?receipt},
    ])));
    if (result.applied.isNotEmpty || result.undoToken != null) {
      _notify(MemoryChange(scopes: scopes, chatId: chatId, origin: origin, undoToken: result.undoToken));
    }
    return result;
  }

  @override
  Future<Json?> receipt(String receiptKey) async {
    final result = await _call('receipt', [receiptKey]);
    return result == null ? null : object(result);
  }

  @override
  Future<List<MemoryHit>> searchText(String query, {required Set<String> scopes,
      Set<String> layers = const {'record', 'episode', 'message'}, int limit = 12, bool includeArchived = false}) async =>
      (await _list('searchText', [query, {'scopes': scopes.toList(), 'layers': layers.toList(),
        'limit': limit, 'includeArchived': includeArchived}], decodeHit))
        .where((h) => scopes.contains(h.scope) && layers.contains(h.layer)).take(limit).toList();

  @override
  Future<Set<String>> chatScopes(String chatId) async =>
      strings(await _call('chatScopes', [chatId])).where((s) =>
        validScope(s) && MemScope.kindOf(s) == 'library').toSet();

  @override
  Future<void> setChatScopes(String chatId, Set<String> libraryScopes) async {
    await _call('setChatScopes', [chatId, libraryScopes.toList()]);
    _notify(MemoryChange(scopes: libraryScopes, chatId: chatId, origin: 'user'));
  }

  @override
  Future<List<({String table, String id, String raw, String error})>> quarantined() =>
      _list('quarantined', [], (j) => (table: j['table'] as String, id: j['id'] as String,
        raw: j['raw'] as String, error: j['error'] as String));

  @override
  Future<void> dropQuarantined(String table, String id) async {
    await _call('dropQuarantined', [table, id]);
    _notify(const MemoryChange(scopes: {}, origin: 'user'));
  }

  @override
  Future<bool> undo(String undoToken) async {
    final result = await _call('undo', [undoToken]) as bool;
    _notify(const MemoryChange(scopes: {}, origin: 'undo'));
    return result;
  }

  @override
  Future<String?> cursor(String chatId) async => await _call('cursor', [chatId]) as String?;

  @override
  Future<void> indexMessages(String chatId, List<({String id, String role, String text, DateTime at})> messages) async {
    await _call('indexMessages', [chatId, [
      for (final m in messages) {'id': m.id, 'role': m.role, 'text': m.text, 'at': m.at.millisecondsSinceEpoch},
    ]]);
  }

  @override
  Future<void> unindexChat(String chatId) async {
    await _call('unindexChat', [chatId]);
  }

  @override
  Future<List<int>> export() async => (await _call('export', []) as List).cast<int>().toList();

  @override
  Future<void> restore(List<int> bytes) async {
    await _call('restore', [bytes]);
    _notify(const MemoryChange(scopes: {}, origin: 'restore'));
  }
}

