import 'dart:async';
import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';
import 'package:archive/archive.dart';
import 'dart:math';

import '../../kernel/memory_api.dart';
import 'codec.dart';
import 'messages.dart';
import 'terms.dart';

typedef _Edit = ({String table, String id, Json? before, Json? after, int group});
const _tables = ['records', 'episodes', 'profiles', 'libraries', 'cursors', 'commits', 'quarantine', 'chat_scopes', 'metadata', 'action_receipts', 'episode_sources', 'attachments'];
const _fts = {'records': 'fts_records', 'episodes': 'fts_episodes', 'messages': 'fts_messages'};

class SqliteMemoryStore extends MemoryStore implements MemoryActionJournal, LegacyMemoryImport {
  SqliteMemoryStore(this._db) {
    _db.execute('PRAGMA journal_mode=WAL');
    _db.execute('PRAGMA synchronous=FULL');
    for (final table in _tables) {
      _db.execute('CREATE TABLE IF NOT EXISTS $table (id TEXT PRIMARY KEY, data TEXT NOT NULL)');
    }
    for (final table in _fts.values) {
      _db.execute("CREATE VIRTUAL TABLE IF NOT EXISTS $table USING fts5(id UNINDEXED, scope UNINDEXED, terms, tokenize='unicode61')");
    }
    _db.execute('CREATE TABLE IF NOT EXISTS messages (id TEXT PRIMARY KEY, data TEXT NOT NULL)');
  }

  final Database _db;
  final _changes = StreamController<MemoryChange>.broadcast();
  @override
  bool legacyImported = false;
  static final _random = Random.secure();
  static String newId() => base64Url.encode(List.generate(18, (_) => _random.nextInt(256)));
  int _transactionDepth = 0;
  bool _quarantineChanged = false;

  @override
  Stream<MemoryChange> get changes => _changes.stream;

  void close() {
    unawaited(_changes.close());
    _db.close();
  }

  T _transaction<T>(T Function() body) {
    if (_transactionDepth != 0) return body();
    _db.execute('BEGIN IMMEDIATE');
    _transactionDepth++;
    try {
      final result = body();
      _db.execute('COMMIT');
      if (_quarantineChanged) _changes.add(const MemoryChange(scopes: {}, origin: 'quarantine'));
      return result;
    } catch (_) {
      _db.execute('ROLLBACK');
      rethrow;
    } finally {
      _transactionDepth--;
      _quarantineChanged = false;
    }
  }

  T? _read<T>(String table, Row row, T Function(Json) decode) {
    try {
      return decode(object(jsonDecode(row['data'] as String)));
    } catch (error) {
      _transaction(() {
        _put('quarantine', '$table:${row['id']}', {
          'table': table, 'id': row['id'], 'data': row['data'], 'error': error.toString(),
        });
        _put(table, row['id'] as String, null);
        _quarantineChanged = true;
      });
      return null;
    }
  }

  T? _get<T>(String table, String id, T Function(Json) decode) {
    final row = _db.select('SELECT * FROM $table WHERE id=?', [id]).firstOrNull;
    return row == null ? null : _read(table, row, decode);
  }

  List<T> _all<T>(String table, T Function(Json) decode) => [
    for (final row in _db.select('SELECT * FROM $table ORDER BY rowid'))
      if (_read(table, row, decode) case final T value) value,
  ];

  void _put(String table, String id, Json? value) {
    if (value == null) {
      _db.execute('DELETE FROM $table WHERE id=?', [id]);
    } else {
      _db.execute('INSERT INTO $table (id,data) VALUES (?,?) ON CONFLICT(id) DO UPDATE SET data=excluded.data', [id, jsonEncode(value)]);
    }
    final fts = _fts[table];
    if (fts == null) return;
    _db.execute('DELETE FROM $fts WHERE id=?', [id]);
    if (value != null) {
      final scope = value['scope'] ?? MemScope.chat(value['chatId'] as String);
      _db.execute('INSERT INTO $fts(id,scope,terms) VALUES (?,?,?)', [
        id, scope, indexedTerms('${value['title'] ?? ''} ${value['text']}'),
      ]);
    }
  }

  @override
  Future<List<MemoryRecord>> records({Set<String>? scopes, String status = 'active', Set<String>? kinds}) async => [
    for (final record in _all('records', _checkedRecord))
      if ((status == 'all' || record.status == status) &&
          (scopes == null || scopes.contains(record.scope)) &&
          (kinds == null || kinds.contains(record.kind))) record,
  ];

  MemoryRecord _checkedRecord(Json j) {
    final record = decodeRecord(j);
    if (!validScope(record.scope) || !MemKind.all.contains(record.kind) ||
        !const {'active', 'archived'}.contains(record.status) ||
        record.importance < 0 || record.importance > 3) {
      throw const FormatException('record');
    }
    return record;
  }

  @override
  Future<MemoryRecord?> record(String id) async => _get('records', id, _checkedRecord);

  @override
  Future<List<MemoryRecord>> history(String id) async {
    final versions = <MemoryRecord>[];
    final visited = <String>{};
    String? next = id;
    while (next != null && visited.add(next)) {
      final record = _get('records', next, _checkedRecord);
      if (record == null) break;
      versions.add(record);
      next = record.supersedes;
    }
    return versions;
  }

  @override
  Future<List<Episode>> episodes(String chatId) async =>
      _currentEpisodes(chatId);

  List<Episode> _currentEpisodes(String chatId) => [
    for (final episode in _all('episodes', decodeEpisode))
      if (episode.chatId == chatId && _get('episode_sources', episode.id, (j) => j['valid'] as bool) != false)
        episode,
  ];

  List<Json> _chatMessages(String chatId) => [
    for (final row in _db.select('SELECT m.* FROM messages m JOIN fts_messages f ON f.id=m.id WHERE f.scope=? ORDER BY m.rowid',
      [MemScope.chat(chatId)]))
      if (_read('messages', row, (j) => j) case final Json value) value,
  ];

  static List<Object?> _signature(Json message) => [
    message['id'], message['role'], getCrc32(utf8.encode(message['text'] as String)),
  ];

  List<Json> _range(List<Json> messages, String from, String to) {
    final start = messages.indexWhere((m) => m['id'] == from);
    final end = messages.indexWhere((m) => m['id'] == to);
    return start >= 0 && end >= start ? messages.sublist(start, end + 1) : const [];
  }


  @override
  Future<Profile?> profile(String scope) async => _profile(scope);

  Profile? _profile(String scope) => _profiles(scope).firstOrNull;

  List<Profile> _profiles(String scope) => _all('profiles', decodeProfile)
      .where((profile) => profile.scope == scope).toList()
      ..sort((a, b) => b.version.compareTo(a.version));

  @override
  Future<List<Profile>> profileHistory(String scope) async => _profiles(scope);

  @override
  Future<List<Library>> libraries() async => [
    for (final row in _db.select('SELECT * FROM libraries ORDER BY rowid'))
      if (_read('libraries', row, (j) => (library: decodeLibrary(j), archived: j['archived'] == true))
          case (library: final library, archived: false)) library,
  ];

  @override
  Future<Library> saveLibrary(Library library) async {
    _transaction(() => _put('libraries', library.id, library.toJson()));
    _changes.add(MemoryChange(scopes: {MemScope.library(library.id)}, origin: 'user'));
    return library;
  }

  @override
  Future<void> archiveLibrary(String id) async {
    final scope = MemScope.library(id);
    _transaction(() {
      final library = _get('libraries', id, decodeLibrary);
      if (library == null) return;
      _put('libraries', id, {...library.toJson(), 'archived': true});
      for (final record in _all('records', _checkedRecord)) {
        if (record.scope == scope && record.status == 'active') {
          _put('records', record.id, {...record.toJson(), 'status': 'archived'});
        }
      }
    });
    _changes.add(MemoryChange(scopes: {scope}, origin: 'user'));
  }

  String? _cursor(String chatId) => _get('cursors', chatId, (j) => j['msgId'] as String);
  @override
  Future<String?> cursor(String chatId) async => _cursor(chatId);

  @override
  Future<CommitResult> commit(List<MemoryOp> ops, {required String origin, String? chatId, String? advanceCursorTo,
      String? receiptKey, Json? receipt}) => _commit(ops, origin: origin, chatId: chatId,
        advanceCursorTo: advanceCursorTo, actionId: receiptKey, receiptData: receipt);

  @override
  Future<Json?> receipt(String receiptKey) async => _get('action_receipts', receiptKey, (j) => j);

  /// 档案整篇改写（ProfileOp）只换「概要」分支，其他分支保留，不会一存就把分支树压平。
  Json _profileWithOverview(Profile? current, String scope, String text, int version, String origin) {
    final branches = <MemoryBranch>[];
    if (text.trim().isNotEmpty) {
      branches.add(MemoryBranch(id: MemoryBranch.overviewId, name: '概要', summary: _branchSummary(text),
        text: text, pinned: true, order: 0));
      branches.addAll((current?.branches ?? const <MemoryBranch>[])
          .where((branch) => branch.id != MemoryBranch.overviewId));
    }
    return Profile(scope: scope, branches: branches, version: version, updatedAt: DateTime.now(), origin: origin).toJson();
  }

  static String _branchSummary(String text) {
    final line = text.trim().split('\n').first.trim();
    final runes = line.runes.toList();
    return runes.length <= 40 ? line : String.fromCharCodes(runes.take(40));
  }

  static List<MemoryBranchVersion> _pushHistory(MemoryBranch branch, MemoryBranchVersion entry) {
    final history = [...branch.history, entry];
    return history.length <= 50 ? history : history.sublist(history.length - 50);
  }

  List<MemoryBranch> _applyBranch(List<MemoryBranch> branches, BranchOp op) {
    MemoryBranch? find() {
      final ref = (op.branch ?? '').trim();
      if (ref.isEmpty) return null;
      for (final branch in branches) {
        if (!branch.archived && (branch.id == ref || branch.name == ref)) return branch;
      }
      return null;
    }

    final now = DateTime.now();
    switch (op.action) {
      case 'add':
        final name = (op.name ?? op.branch ?? '').trim();
        if (name.isEmpty) throw const FormatException('分支没有名字');
        if (branches.any((branch) => !branch.archived && (branch.name == name ||
            (op.branch?.trim().isNotEmpty == true && branch.id == op.branch!.trim())))) {
          throw const FormatException('分支已存在');
        }
        final custom = op.branch?.trim() ?? '';
        final order = op.order ?? (branches.isEmpty ? 0 : branches.map((b) => b.order).reduce((a, b) => a > b ? a : b) + 1);
        branches.add(MemoryBranch(
          id: custom.isNotEmpty && !branches.any((branch) => branch.id == custom) ? custom : newId(),
          name: name,
          summary: (op.summary ?? '').trim().isEmpty ? _branchSummary(op.text ?? '') : op.summary!.trim(),
          text: op.text ?? '',
          pinned: op.pinned ?? false,
          order: order,
        ));
        return branches;
      case 'edit':
      case 'rename':
        final target = find();
        if (target == null) throw const FormatException('找不到分支');
        final name = (op.name ?? target.name).trim();
        if (name.isEmpty) throw const FormatException('分支没有名字');
        if (branches.any((branch) => branch.id != target.id && !branch.archived && branch.name == name)) {
          throw const FormatException('分支重名');
        }
        branches[branches.indexOf(target)] = target.copyWith(
          name: name,
          summary: op.summary ?? target.summary,
          text: op.text ?? target.text,
          pinned: op.pinned ?? target.pinned,
          order: op.order ?? target.order,
          history: _pushHistory(target, MemoryBranchVersion(name: target.name, summary: target.summary,
            text: target.text, at: now, origin: op.action)),
        );
        return branches;
      case 'archive':
        final target = find();
        if (target == null) throw const FormatException('找不到分支');
        if (target.id == MemoryBranch.overviewId || target.pinned) throw const FormatException('常驻分支不能归档');
        branches[branches.indexOf(target)] = target.copyWith(archived: true,
          history: _pushHistory(target, MemoryBranchVersion(name: target.name, summary: target.summary,
            text: target.text, at: now, origin: 'archive')));
        return branches;
    }
    throw const FormatException('未知分支操作');
  }

  @override
  Future<String> putAttachment(List<int> bytes, {required String name, required String mime, String description = ''}) async {
    final id = newId();
    _transaction(() => _put('attachments', id, {'name': name, 'mime': mime, 'description': description,
      'bytes': base64Encode(bytes)}));
    return id;
  }

  @override
  Future<List<int>?> attachmentBytes(String id) async {
    final row = _get('attachments', id, (j) => j);
    final encoded = row?['bytes'];
    if (encoded is! String) return null;
    try {
      return base64Decode(encoded);
    } on FormatException {
      return null;
    }
  }

  @override
  Future<CommitResult> commitAction(String id, List<MemoryOp> ops, {Library? library,
      String? archiveLibraryId, String? chatId, List<String>? libraryIds}) async {
    final previous = _get('action_receipts', id, (j) => j);
    if (previous != null) return CommitResult(applied: [], rejected: [], undoToken: previous['token'] as String?);
    return _commit(ops, origin: 'user', actionId: id, strictOperations: true, library: library,
      archiveLibraryId: archiveLibraryId, chatId: chatId, libraryIds: libraryIds);
  }

  @override
  Future<bool> undoAction(String id) async {
    final receipt = _get('action_receipts', id, (j) => j);
    if (receipt == null) return true;
    final token = receipt['token'] as String?;
    return token == null || await _undo(token, actionId: id);
  }

  Future<CommitResult> _commit(List<MemoryOp> ops, {required String origin, String? chatId, String? advanceCursorTo,
      String? actionId, Json? receiptData, bool strictOperations = false, Library? library, String? archiveLibraryId, List<String>? libraryIds}) async {
    if (advanceCursorTo != null) {
      final chapters = ops.whereType<EpisodeOp>().toList();
      if (chatId == null || chapters.length != 1 ||
          chapters.single.chatId != chatId || chapters.single.toMsgId != advanceCursorTo) {
        throw const FormatException('整理游标必须随覆盖到该位置的章节一起提交');
      }
    }
    final edits = <_Edit>[];
    final applied = <String>[];
    final rejected = <({Json op, String reason})>[];
    final scopes = <String>{};
    final now = DateTime.now();
    String? token;
    var group = 0;
    var changed = false;

    Json actionReceipt() => {...?receiptData, 'token': token,
      if (rejected.isNotEmpty) 'rejected': [for (final entry in rejected) {'op': entry.op, 'reason': entry.reason}],
    };

    void edit(String table, String id, Json? value) {
      final before = _get(table, id, (j) => j);
      _put(table, id, value);
      edits.add((table: table, id: id, before: before, after: value, group: group));
    }

    MemoryRecord target(String id) {
      final old = _get('records', id, _checkedRecord);
      if (old == null || old.status != 'active') throw const FormatException('找不到有效记忆');
      if (origin == 'auto' && old.pinned) throw const FormatException('记忆已置顶');
      return old;
    }

    String saveRecord(String scope, String kind, String? title, String text, int importance,
        List<MemSource> sources, {MemoryRecord? previous, bool? pinned, List<MemAttachment>? attachments}) {
      if (!validScope(scope) || !MemKind.all.contains(kind) || text.trim().isEmpty ||
          importance < 0 || importance > 3) {
        throw const FormatException('记忆字段无效');
      }
      if (MemScope.kindOf(scope) == 'library') {
        final library = _get('libraries', MemScope.idOf(scope)!, (j) => j);
        if (kind != MemKind.setting || title?.trim().isNotEmpty != true ||
            library == null || library['archived'] == true) {
          throw const FormatException('知识条目无效');
        }
      }
      final id = newId();
      final record = MemoryRecord(id: id, scope: scope, kind: kind, title: title, text: text, sources: sources,
        importance: importance, pinned: pinned ?? previous?.pinned ?? false, supersedes: previous?.id, createdAt: now, origin: origin,
        attachments: attachments ?? previous?.attachments ?? const []);
      edit('records', id, record.toJson());
      scopes.add(scope);
      return id;
    }

    void archive(MemoryRecord record) {
      edit('records', record.id, {...record.toJson(), 'status': 'archived'});
      scopes.add(record.scope);
    }

    _transaction(() {
      if ((actionId == null ? null : _get('action_receipts', actionId, (j) => j)) case final Json saved) {
        token = saved['token'] as String?;
        for (final row in (saved['rejected'] as List? ?? const []).map(object)) {
          rejected.add((op: object(row['op']), reason: row['reason'] as String));
        }
        return;
      }
      if (library != null) {
        edit('libraries', library.id, library.toJson());
        scopes.add(MemScope.library(library.id));
      }
      if (archiveLibraryId != null) {
        final current = _get('libraries', archiveLibraryId, decodeLibrary);
        if (current == null) throw const FormatException('找不到知识库');
        final scope = MemScope.library(archiveLibraryId);
        edit('libraries', current.id, {...current.toJson(), 'archived': true});
        for (final record in _all('records', _checkedRecord)) {
          if (record.scope == scope && record.status == 'active') archive(record);
        }
        scopes.add(scope);
      }
      if (libraryIds != null && chatId != null) {
        edit('chat_scopes', chatId, {'ids': libraryIds});
        scopes.add(MemScope.chat(chatId));
      }
      for (final op in ops) {
        group++;
        try {
          switch (op) {
            case AddOp():
              applied.add(saveRecord(op.scope, op.kind, op.title, op.text, op.importance, op.sources,
                attachments: op.attachments));
            case UpdateOp():
              final old = target(op.target);
              if (op.pinned != null && origin != 'user') throw const FormatException('只有用户可以置顶记忆');
              applied.add(saveRecord(old.scope, op.kind ?? old.kind, op.title ?? old.title, op.text ?? old.text,
                op.importance ?? old.importance, [...old.sources, ...op.sources], previous: old, pinned: op.pinned,
                attachments: op.attachments));
              archive(old);
            case MergeOp():
              final ids = op.targets.toSet();
              if (ids.length < 2 || ids.length != op.targets.length) throw const FormatException('合并目标无效');
              final cards = ids.map(target).toList();
              final first = cards.first;
              if (cards.any((card) => card.scope != first.scope || card.pinned)) throw const FormatException('不能合并这些记忆');
              final importance = cards.map((card) => card.importance).reduce((a, b) => a > b ? a : b);
              applied.add(saveRecord(first.scope, op.kind, op.title ?? first.title, op.text,
                importance, [for (final card in cards) ...card.sources], previous: first,
                attachments: [for (final card in cards) ...card.attachments]));
              for (final card in cards) {
                archive(card);
              }
            case ArchiveOp():
              final old = target(op.target);
              if (old.pinned) throw const FormatException('记忆已置顶');
              archive(old);
              applied.add(old.id);
            case ProfileOp():
              final current = _profile(op.scope);
              if (!validScope(op.scope) || !const {'user', 'character', 'library'}.contains(MemScope.kindOf(op.scope)) ||
                  op.basedOnVersion != (current?.version ?? 0)) {
                throw const FormatException('档案版本或范围无效');
              }
              final version = op.basedOnVersion + 1;
              final id = '${op.scope}:$version';
              edit('profiles', id, _profileWithOverview(current, op.scope, op.text, version, origin));
              scopes.add(op.scope);
              applied.add(id);
            case BranchOp():
              final current = _profile(op.scope);
              if (!validScope(op.scope) || !const {'user', 'character', 'library'}.contains(MemScope.kindOf(op.scope)) ||
                  op.basedOnVersion != (current?.version ?? 0)) {
                throw const FormatException('档案版本或范围无效');
              }
              if (op.pinned != null && origin != 'user') {
                throw const FormatException('只有用户可以调整常驻分支');
              }
              final version = op.basedOnVersion + 1;
              final id = '${op.scope}:$version';
              edit('profiles', id, Profile(scope: op.scope,
                branches: _applyBranch(List.of(current?.branches ?? const <MemoryBranch>[]), op),
                version: version, updatedAt: now, origin: origin).toJson());
              scopes.add(op.scope);
              applied.add(id);
            case EpisodeOp():
              if (op.chatId.isEmpty || op.fromMsgId.isEmpty || op.toMsgId.isEmpty ||
                  op.text.trim().isEmpty || (chatId != null && chatId != op.chatId)) {
                throw const FormatException('章节范围无效');
              }
              final indexed = _chatMessages(op.chatId);
              final range = _range(indexed, op.fromMsgId, op.toMsgId);
              if (indexed.isNotEmpty) {
                final previous = _cursor(op.chatId);
                final start = indexed.indexWhere((m) => m['id'] == previous) + 1;
                if (range.isEmpty || start >= indexed.length || indexed[start]['id'] != op.fromMsgId ||
                    (advanceCursorTo != null && advanceCursorTo != op.toMsgId)) {
                  throw const FormatException('章节原文已经变动');
                }
              }
              final id = newId();
              if (range.isNotEmpty) {
                edit('episode_sources', id, {'chatId': op.chatId, 'valid': true,
                  'range': range.map(_signature).toList()});
              }
              edit('episodes', id, Episode(id: id, chatId: op.chatId, fromMsgId: op.fromMsgId,
                toMsgId: op.toMsgId, text: op.text, createdAt: now, model: op.model).toJson());
              scopes.add(MemScope.chat(op.chatId));
              applied.add(id);
          }
        } on FormatException catch (error) {
          if (strictOperations || (op is EpisodeOp && advanceCursorTo != null)) rethrow;
          rejected.add((op: op.toJson(), reason: error.message));
        }
      }
      if (advanceCursorTo != null && _cursor(chatId!) != advanceCursorTo) {
        edit('cursors', chatId, {'msgId': advanceCursorTo});
        scopes.add(MemScope.chat(chatId));
      }
      if (edits.isEmpty) {
        if (actionId != null) _put('action_receipts', actionId, actionReceipt());
        return;
      }
      token = newId();
      changed = true;
      _put('commits', token!, {
        'chatId': chatId, 'receiptKey': actionId, 'scopes': scopes.toList(), 'ops': ops.map((op) => op.toJson()).toList(),
        'inverse': [for (final e in edits) {'table': e.table, 'id': e.id, 'before': e.before, 'after': e.after, 'group': e.group}],
      });
      if (actionId != null) _put('action_receipts', actionId, actionReceipt());
    });
    if (changed) _changes.add(MemoryChange(scopes: scopes, chatId: chatId, origin: origin, undoToken: token));
    return CommitResult(applied: applied, rejected: rejected, undoToken: token);
  }

  @override
  Future<bool> undo(String undoToken) => _undo(undoToken);

  Future<bool> _undo(String undoToken, {String? actionId}) async {
    final commit = _get('commits', undoToken, (j) => j);
    if (commit == null) return false;
    final edits = (commit['inverse'] as List).map(object).toList().reversed;
    var complete = true;
    _transaction(() {
      final conflicts = <String>{};
      final conflictedGroups = <int>{};
      for (final e in edits) {
        final table = e['table'] as String;
        final id = e['id'] as String;
        final current = _get(table, id, (j) => j);
        final after = e['after'];
        if (jsonEncode(current) != jsonEncode(after) ||
            (table == 'profiles' && current != null &&
                _profile(current['scope'] as String)?.version != current['version'])) {
          conflicts.add('$table:$id');
          if (e['group'] case final int group) conflictedGroups.add(group);
        }
      }
      for (final e in edits) {
        final table = e['table'] as String;
        final id = e['id'] as String;
        final before = e['before'];
        final after = e['after'];
        if (conflicts.contains('$table:$id') ||
            (e['group'] is int && conflictedGroups.contains(e['group'])) ||
            ((table == 'episodes' || table == 'cursors' || table == 'episode_sources') &&
                conflicts.any((key) => key.startsWith('cursors:') || key.startsWith('episodes:') || key.startsWith('episode_sources:')))) {
          complete = false;
          continue;
        }
        if (table == 'profiles' && after is Map && before == null) {
          final removed = decodeProfile(object(after));
          final prior = _profiles(removed.scope).where((p) => p.version < removed.version).firstOrNull;
          final version = removed.version + 1;
          _put('profiles', '${removed.scope}:$version', Profile(scope: removed.scope,
            branches: prior?.branches ?? const [], version: version, updatedAt: DateTime.now(), origin: 'undo').toJson());
        } else {
          _put(table, id, before == null ? null : object(before));
        }
      }
      _put('commits', undoToken, null);
      final receiptKey = actionId ?? commit['receiptKey'] as String?;
      if (receiptKey != null && complete) _put('action_receipts', receiptKey, null);
    });
    _changes.add(MemoryChange(scopes: strings(commit['scopes']).toSet(), chatId: commit['chatId'] as String?, origin: 'undo'));
    return complete;
  }

  @override
  Future<void> indexMessages(String chatId, List<({String id, String role, String text, DateTime at})> messages) async {
    final scope = MemScope.chat(chatId);
    _transaction(() {
      final indexed = _chatMessages(chatId);
      bool same(Json old, ({String id, String role, String text, DateTime at}) message) =>
          old['id'] == message.id && old['role'] == message.role && old['text'] == message.text &&
          old['at'] == message.at.millisecondsSinceEpoch;
      // 只重写「从第一处不同开始」的尾巴：新加一条 = 插 1 行，删/改最后一条 = 动 1～2 行。
      // 以前任何变化都整段删光重插（2944 条的对话每来一条消息就重写近六千行 + 全文索引），
      // 又跑在界面线程上，点一下就卡死被系统判 ANR。顺序靠 rowid，尾巴整段按新顺序重插，顺序仍然对。
      var keep = 0;
      while (keep < indexed.length && keep < messages.length && same(indexed[keep], messages[keep])) {
        keep++;
      }
      if (keep == indexed.length && keep == messages.length) return;
      for (final old in indexed.skip(keep)) {
        _put('messages', jsonEncode([chatId, old['id']]), null);
      }
      for (final message in messages.skip(keep)) {
        _put('messages', jsonEncode([chatId, message.id]), {
          'scope': scope, 'chatId': chatId, 'id': message.id, 'role': message.role, 'text': message.text,
          'at': message.at.millisecondsSinceEpoch,
        });
      }
      _refreshCoverage(chatId);
    });
  }

  void _refreshCoverage(String chatId) {
    final messages = _chatMessages(chatId);
    for (final episode in _all('episodes', decodeEpisode).where((episode) => episode.chatId == chatId)) {
      final coverage = _get('episode_sources', episode.id, (j) => j);
      if (coverage == null) continue;
      final actual = _range(messages, episode.fromMsgId, episode.toMsgId).map(_signature).toList();
      final valid = jsonEncode(actual) == jsonEncode(coverage['range']);
      if (coverage['valid'] != valid) _put('episode_sources', episode.id, {...coverage, 'valid': valid});
    }
    final cursor = _cursor(chatId);
    if (cursor == null) return;
    final ids = messages.map((m) => m['id'] as String).toList();
    final through = coveredThrough(ids, _currentEpisodes(chatId));
    if (!ids.contains(cursor) || ids.indexOf(cursor) > ids.indexOf(through ?? '')) {
      _put('cursors', chatId, through == null ? null : {'msgId': through});
    }
  }

  void _unindex(String chatId) {
    final scope = MemScope.chat(chatId);
    for (final row in _db.select('SELECT id FROM fts_messages WHERE scope=?', [scope])) {
      _put('messages', row['id'] as String, null);
    }
  }

  @override
  Future<void> unindexChat(String chatId) async => _transaction(() => _unindex(chatId));

  @override
  Future<List<MemoryHit>> searchText(String query, {required Set<String> scopes,
      Set<String> layers = const {'record', 'episode', 'message'}, int limit = 12, bool includeArchived = false}) async {
    final terms = memoryTerms(query).map((term) => term.word).toSet();
    if (terms.isEmpty || scopes.isEmpty || limit <= 0) return [];
    final expression = terms.take(128).map((term) => '"$term"').join(' OR ');
    final hits = <MemoryHit>[];
    for (final layer in layers) {
      for (final match in _match(layer, expression, scopes)) {
        final data = match.data;
        if (layer == 'record' && !includeArchived && data['status'] != 'active') continue;
      final sources = layer == 'record' ? decodeRecord(data).sources : const <MemSource>[];
      final chatId = data['chatId'] as String? ?? sources.firstOrNull?.chatId;
      final scope = data['scope'] as String? ?? MemScope.chat(chatId!);
      final id = data['id'] as String;
      hits.add(MemoryHit(layer: layer, id: id, scope: scope, score: match.rank,
        text: memorySnippet(data['text'] as String, terms), title: data['title'] as String?, chatId: chatId,
        msgId: layer == 'message' ? id : data['fromMsgId'] as String? ?? sources.firstOrNull?.msgIds.firstOrNull));
      }
    }
    hits.sort((a, b) {
      final rank = b.score.compareTo(a.score);
      return rank == 0 ? a.id.compareTo(b.id) : rank;
    });
    return hits.take(limit).toList();
  }

  List<({Json data, double rank})> _match(String layer, String query, Set<String> scopes) {
    if (scopes.isEmpty) return [];
    final table = switch (layer) {'record' => 'records', 'episode' => 'episodes', 'message' => 'messages', _ => null};
    if (table == null) return [];
    final fts = _fts[table]!;
    final placeholders = List.filled(scopes.length, '?').join(',');
    final rows = _db.select('SELECT d.id, d.data, bm25($fts) AS rank FROM $fts '
      'JOIN $table d ON d.id=$fts.id WHERE $fts MATCH ? AND $fts.scope IN ($placeholders)',
      [query, ...scopes]);
    return [
      for (final row in rows)
        if (_read(table, row, (j) {
          if (table == 'records') _checkedRecord(j);
          if (table == 'episodes') decodeEpisode(j);
          if (table == 'messages') {
            j['id'] as String;
            j['text'] as String;
          }
          return j;
        }) case final Json j when table != 'episodes' || _get('episode_sources', j['id'] as String, (j) => j['valid'] as bool) != false) (data: j, rank: -(row['rank'] as num).toDouble()),
    ];
  }

  @override
  Json? metadata(String id) => _get('metadata', id, (j) => j);
  @override
  Future<Set<String>> chatScopes(String id) async =>
      _get('chat_scopes', id, (j) => strings(j['ids']).map(MemScope.library).toSet()) ?? {};

  @override
  Future<void> setChatScopes(String id, Set<String> libraryScopes) async {
    if (libraryScopes.any((scope) => !validScope(scope) || MemScope.kindOf(scope) != 'library')) {
      throw ArgumentError('libraryScopes');
    }
    _transaction(() => _put('chat_scopes', id, {'ids': libraryScopes.map(MemScope.idOf).toList()}));
    _changes.add(MemoryChange(scopes: libraryScopes, chatId: id, origin: 'user'));
  }

  @override
  Future<List<({String table, String id, String raw, String error})>> quarantined() async => [
    for (final row in _db.select('SELECT id, data FROM quarantine ORDER BY rowid'))
      if (object(jsonDecode(row['data'] as String)) case final entry)
        (table: entry['table'] as String, id: entry['id'] as String? ?? row['id'] as String,
          raw: entry['data'] as String? ?? row['data'] as String, error: entry['error'] as String),
  ];

  @override
  Future<void> dropQuarantined(String table, String id) async {
    final key = table == 'legacy' ? id : '$table:$id';
    _transaction(() => _put('quarantine', key, null));
    _changes.add(const MemoryChange(scopes: {}, origin: 'user'));
  }

  @override
  Future<List<int>> export() async => _transaction(() => utf8.encode(jsonEncode({
    'version': 1,
    'tables': {
      for (final table in _tables)
        table: {
          for (final row in _db.select('SELECT * FROM $table'))
            if (_read(table, row, (j) => j) case final Json data) row['id'] as String: data,
        },
    },
  })));

  @override
  Future<void> restore(List<int> bytes) async {
    final snapshot = object(jsonDecode(utf8.decode(bytes)));
    if (snapshot['version'] != 1) throw const FormatException('不支持的记忆备份');
    final tables = object(snapshot['tables']);
    _transaction(() {
      for (final table in _tables) {
        final rows = object(tables[table]);
        _db.execute('DELETE FROM $table');
        if (_fts[table] case final String fts) _db.execute('DELETE FROM $fts');
        for (final entry in rows.entries) {
          _put(table, entry.key, object(entry.value));
        }
      }
      _db.execute('DELETE FROM messages');
      _db.execute('DELETE FROM fts_messages');
    });
    _changes.add(const MemoryChange(scopes: {}, origin: 'restore'));
  }

  @override
  void importLegacy(Map<String, Map<String, Json>> tables, {required bool firstRun}) {
    _transaction(() {
      for (final entry in tables.entries) {
        if (!_tables.contains(entry.key)) throw const FormatException('迁移表无效');
        for (final row in entry.value.entries) {
          final old = _get(entry.key, row.key, (j) => j);
          if (firstRun || old == null) {
            _put(entry.key, row.key, row.value);
          } else if (entry.key != 'records' && entry.key != 'episodes' && entry.key != 'profiles') {
            _put(entry.key, row.key, row.value);
          }
          if (!firstRun && entry.key == 'profiles' && old != null) {
            final imported = decodeProfile(row.value);
            final current = _profile(imported.scope);
            if (current != null && current.text != imported.text) {
              final version = current.version + 1;
              final next = Profile(scope: imported.scope, branches: imported.branches, version: version,
                updatedAt: DateTime.now(), origin: 'migrate');
              _put('profiles', '${imported.scope}:$version', next.toJson());
            }
          }
        }
      }
      if (firstRun) _put('metadata', 'legacy', {'done': true});
    });
    legacyImported = legacyImported || firstRun;
    _changes.add(const MemoryChange(scopes: {}, origin: 'migrate'));
  }
}

