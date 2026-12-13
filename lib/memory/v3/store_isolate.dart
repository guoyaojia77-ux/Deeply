import 'dart:async';
import 'dart:isolate';

import 'package:sqlite3/sqlite3.dart';

import '../../kernel/memory_api.dart';
import 'codec.dart';
import 'store.dart';

/// 记忆库跑在自己的后台 isolate 里，界面线程只收发消息。
///
/// 为什么：sqlite3 是同步 FFI，在界面 isolate 上调用就是在 Android 主线程上读写磁盘
/// （Flutter 默认把界面线程和平台线程合一）。长对话一次索引/检索就是几秒，期间触摸事件
/// 派发不出去，超过 5 秒系统判 ANR 杀进程——用户看到的就是「卡住然后闪退」。
/// 报错检测里华为 PLR-AL30 的三次 ANR，主线程堆栈都停在 sqlite3_step 的 pread 上。
///
/// 做法：真正的 [SqliteMemoryStore] 原样不动，只是住进后台 isolate；这里每个接口方法把
/// 「对 store 做什么」打包成一个闭包发过去，排队逐个执行（同一时刻只有一个操作碰数据库，
/// 事务不会被交错），结果再发回来。闭包都在静态方法里生成，只捕获参数，不会把界面这边的
/// 对象（ReceivePort、Provider 等）带过去。
class IsolateMemoryStore extends MemoryStore implements MemoryActionJournal, LegacyMemoryImport {
  IsolateMemoryStore._(this._isolate, this._replies, this._commands);

  final Isolate _isolate;
  final ReceivePort _replies;
  final SendPort _commands;
  final _pending = <int, Completer<Object?>>{};
  final _changes = StreamController<MemoryChange>.broadcast();
  int _nextId = 0;
  bool _closed = false;
  String? _deadReason;

  /// 迁移旧数据时置 true（迁移本身在后台执行，标记留在这边给记忆插件读）。
  @override
  bool legacyImported = false;

  /// 在后台 isolate 里打开 [path] 的数据库。打开失败（库坏了、磁盘满）把原异常原样抛回来。
  static Future<IsolateMemoryStore> open(String path) async {
    final replies = ReceivePort();
    final exits = ReceivePort();
    final isolate = await Isolate.spawn(_worker, (replies.sendPort, path),
        debugName: 'memory-store', errorsAreFatal: false, onExit: exits.sendPort, onError: exits.sendPort);
    final first = Completer<SendPort>();
    IsolateMemoryStore? store;
    replies.listen((message) {
      if (store case final ready?) return ready._onReply(message);
      if (first.isCompleted) return;
      switch (message) {
        case ('ready', SendPort commands):
          first.complete(commands);
        case ('fail', Object error, String stack):
          first.completeError(error, StackTrace.fromString(stack));
        default:
          first.completeError(StateError('记忆存储线程启动时回了看不懂的消息：$message'));
      }
    });
    exits.listen((message) {
      // onError 发 [错误, 堆栈]（errorsAreFatal: false，线程还活着）；onExit 发 null（线程没了）
      if (message is List) {
        store?._lastError = '${message.first}';
        return;
      }
      exits.close();
      final reason = store?._lastError ?? '后台线程退出了';
      if (!first.isCompleted) first.completeError(StateError('记忆存储线程没启动起来：$reason'));
      store?._die(reason);
    });
    final SendPort commands;
    try {
      commands = await first.future;
    } catch (_) {
      replies.close();
      exits.close();
      isolate.kill();
      rethrow;
    }
    return store = IsolateMemoryStore._(isolate, replies, commands);
  }

  String? _lastError;

  // ───────────── 通讯 ─────────────

  void _onReply(Object? message) {
    switch (message) {
      case ('ok', int id, Object? result):
        _pending.remove(id)?.complete(result);
      case ('err', int id, Object error, String stack):
        _pending.remove(id)?.completeError(error, StackTrace.fromString(stack));
      case ('change', MemoryChange change):
        _changes.add(change);
    }
  }

  void _die(String reason) {
    if (_deadReason != null) return;
    _deadReason = reason;
    final error = StateError('记忆存储线程已退出：$reason');
    for (final completer in _pending.values) {
      completer.completeError(error);
    }
    _pending.clear();
  }

  /// 在后台对真正的 store 执行 [task]。[task] 必须由静态方法生成（只捕获参数）。
  Future<T> run<T>(FutureOr<T> Function(SqliteMemoryStore store) task) {
    if (_closed) return Future.error(StateError('记忆存储已关闭'));
    if (_deadReason case final reason?) return Future.error(StateError('记忆存储线程已退出：$reason'));
    final id = _nextId++;
    final completer = Completer<Object?>();
    _pending[id] = completer;
    _commands.send((id, task));
    return completer.future.then((value) => value as T);
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _commands.send('close');
    _replies.close();
    unawaited(_changes.close());
    // 留一点时间让后台把数据库关干净；关不干净也不影响下次打开（WAL 会自己恢复）
    Timer(const Duration(seconds: 2), () => _isolate.kill());
  }

  // ───────────── 后台一侧 ─────────────

  static void _worker((SendPort, String) args) {
    final (out, path) = args;
    final SqliteMemoryStore store;
    try {
      store = SqliteMemoryStore(sqlite3.open(path));
    } catch (e, st) {
      _send(out, ('fail', e, '$st'), ('fail', StateError('${e.runtimeType}: $e'), '$st'));
      return;
    }
    final inbox = ReceivePort();
    store.changes.listen((change) => out.send(('change', change)));
    out.send(('ready', inbox.sendPort));
    var queue = Future<void>.value();
    inbox.listen((message) {
      if (message == 'close') {
        queue = queue.whenComplete(() {
          store.close();
          inbox.close();
        });
        return;
      }
      final (int id, Function task) = message as (int, Function);
      // 逐个执行：上一个完了才开始下一个，和以前在界面 isolate 上 await 链的语义一致
      queue = queue.whenComplete(() async {
        try {
          final result = await (task as dynamic)(store);
          _send(out, ('ok', id, result), ('err', id, StateError('结果发不回界面线程：${result.runtimeType}'), ''));
        } catch (e, st) {
          // 异常对象原样发回（FormatException 等界面要按类型处理）；发不了就退成文字，原话保留
          _send(out, ('err', id, e, '$st'), ('err', id, StateError('${e.runtimeType}: $e'), '$st'));
        }
      });
    });
  }

  static void _send(SendPort out, Object? message, Object? fallback) {
    try {
      out.send(message);
    } catch (_) {
      out.send(fallback);
    }
  }

  // ───────────── 接口转发 ─────────────

  @override
  Stream<MemoryChange> get changes => _changes.stream;

  @override
  Future<List<MemoryRecord>> records({Set<String>? scopes, String status = 'active', Set<String>? kinds}) =>
      run(_records(scopes, status, kinds));
  static Future<List<MemoryRecord>> Function(SqliteMemoryStore) _records(Set<String>? scopes, String status, Set<String>? kinds) =>
      (s) => s.records(scopes: scopes, status: status, kinds: kinds);

  @override
  Future<MemoryRecord?> record(String id) => run(_record(id));
  static Future<MemoryRecord?> Function(SqliteMemoryStore) _record(String id) => (s) => s.record(id);

  @override
  Future<List<MemoryRecord>> history(String id) => run(_history(id));
  static Future<List<MemoryRecord>> Function(SqliteMemoryStore) _history(String id) => (s) => s.history(id);

  @override
  Future<List<Episode>> episodes(String chatId) => run(_episodes(chatId));
  static Future<List<Episode>> Function(SqliteMemoryStore) _episodes(String chatId) => (s) => s.episodes(chatId);

  @override
  Future<Profile?> profile(String scope) => run(_profile(scope));
  static Future<Profile?> Function(SqliteMemoryStore) _profile(String scope) => (s) => s.profile(scope);

  @override
  Future<List<Profile>> profileHistory(String scope) => run(_profileHistory(scope));
  static Future<List<Profile>> Function(SqliteMemoryStore) _profileHistory(String scope) => (s) => s.profileHistory(scope);

  @override
  Future<List<Library>> libraries() => run(_libraries());
  static Future<List<Library>> Function(SqliteMemoryStore) _libraries() => (s) => s.libraries();

  @override
  Future<Library> saveLibrary(Library library) => run(_saveLibrary(library));
  static Future<Library> Function(SqliteMemoryStore) _saveLibrary(Library library) => (s) => s.saveLibrary(library);

  @override
  Future<void> archiveLibrary(String id) => run(_archiveLibrary(id));
  static Future<void> Function(SqliteMemoryStore) _archiveLibrary(String id) => (s) => s.archiveLibrary(id);

  @override
  Future<CommitResult> commit(List<MemoryOp> ops,
          {required String origin, String? chatId, String? advanceCursorTo, String? receiptKey, Map<String, Object?>? receipt}) =>
      run(_commit(ops, origin, chatId, advanceCursorTo, receiptKey, receipt));
  static Future<CommitResult> Function(SqliteMemoryStore) _commit(List<MemoryOp> ops, String origin, String? chatId,
          String? advanceCursorTo, String? receiptKey, Map<String, Object?>? receipt) =>
      (s) => s.commit(ops, origin: origin, chatId: chatId, advanceCursorTo: advanceCursorTo, receiptKey: receiptKey, receipt: receipt);

  @override
  Future<Map<String, Object?>?> receipt(String receiptKey) => run(_receipt(receiptKey));
  static Future<Map<String, Object?>?> Function(SqliteMemoryStore) _receipt(String key) => (s) => s.receipt(key);

  @override
  Future<List<MemoryHit>> searchText(String query,
          {required Set<String> scopes, Set<String> layers = const {'record', 'episode', 'message'}, int limit = 12, bool includeArchived = false}) =>
      run(_searchText(query, scopes, layers, limit, includeArchived));
  static Future<List<MemoryHit>> Function(SqliteMemoryStore) _searchText(
          String query, Set<String> scopes, Set<String> layers, int limit, bool includeArchived) =>
      (s) => s.searchText(query, scopes: scopes, layers: layers, limit: limit, includeArchived: includeArchived);

  @override
  Future<Set<String>> chatScopes(String chatId) => run(_chatScopes(chatId));
  static Future<Set<String>> Function(SqliteMemoryStore) _chatScopes(String chatId) => (s) => s.chatScopes(chatId);

  @override
  Future<void> setChatScopes(String chatId, Set<String> libraryScopes) => run(_setChatScopes(chatId, libraryScopes));
  static Future<void> Function(SqliteMemoryStore) _setChatScopes(String chatId, Set<String> scopes) =>
      (s) => s.setChatScopes(chatId, scopes);

  @override
  Future<List<({String table, String id, String raw, String error})>> quarantined() => run(_quarantined());
  static Future<List<({String table, String id, String raw, String error})>> Function(SqliteMemoryStore) _quarantined() =>
      (s) => s.quarantined();

  @override
  Future<void> dropQuarantined(String table, String id) => run(_dropQuarantined(table, id));
  static Future<void> Function(SqliteMemoryStore) _dropQuarantined(String table, String id) => (s) => s.dropQuarantined(table, id);

  @override
  Future<bool> undo(String undoToken) => run(_undo(undoToken));
  static Future<bool> Function(SqliteMemoryStore) _undo(String token) => (s) => s.undo(token);

  @override
  Future<String?> cursor(String chatId) => run(_cursor(chatId));
  static Future<String?> Function(SqliteMemoryStore) _cursor(String chatId) => (s) => s.cursor(chatId);

  @override
  Future<void> indexMessages(String chatId, List<({String id, String role, String text, DateTime at})> messages) =>
      run(_indexMessages(chatId, messages));
  static Future<void> Function(SqliteMemoryStore) _indexMessages(
          String chatId, List<({String id, String role, String text, DateTime at})> messages) =>
      (s) => s.indexMessages(chatId, messages);

  @override
  Future<void> unindexChat(String chatId) => run(_unindexChat(chatId));
  static Future<void> Function(SqliteMemoryStore) _unindexChat(String chatId) => (s) => s.unindexChat(chatId);

  @override
  Future<String> putAttachment(List<int> bytes, {required String name, required String mime, String description = ''}) =>
      run(_putAttachment(bytes, name, mime, description));
  static Future<String> Function(SqliteMemoryStore) _putAttachment(List<int> bytes, String name, String mime, String description) =>
      (s) => s.putAttachment(bytes, name: name, mime: mime, description: description);

  @override
  Future<List<int>?> attachmentBytes(String id) => run(_attachmentBytes(id));
  static Future<List<int>?> Function(SqliteMemoryStore) _attachmentBytes(String id) => (s) => s.attachmentBytes(id);

  @override
  Future<List<int>> export() => run(_export());
  static Future<List<int>> Function(SqliteMemoryStore) _export() => (s) => s.export();

  @override
  Future<void> restore(List<int> bytes) => run(_restore(bytes));
  static Future<void> Function(SqliteMemoryStore) _restore(List<int> bytes) => (s) => s.restore(bytes);

  @override
  Future<CommitResult> commitAction(String id, List<MemoryOp> ops,
          {Library? library, String? archiveLibraryId, String? chatId, List<String>? libraryIds}) =>
      run(_commitAction(id, ops, library, archiveLibraryId, chatId, libraryIds));
  static Future<CommitResult> Function(SqliteMemoryStore) _commitAction(String id, List<MemoryOp> ops, Library? library,
          String? archiveLibraryId, String? chatId, List<String>? libraryIds) =>
      (s) => s.commitAction(id, ops, library: library, archiveLibraryId: archiveLibraryId, chatId: chatId, libraryIds: libraryIds);

  @override
  Future<bool> undoAction(String id) => run(_undoAction(id));
  static Future<bool> Function(SqliteMemoryStore) _undoAction(String id) => (s) => s.undoAction(id);

  // 旧数据迁移 / 旧备份导入用到的两个 SqliteMemoryStore 专有方法

  @override
  Future<Json?> metadata(String id) => run(_metadata(id));
  static Json? Function(SqliteMemoryStore) _metadata(String id) => (s) => s.metadata(id);

  @override
  Future<void> importLegacy(Map<String, Map<String, Json>> tables, {required bool firstRun}) async {
    await run(_importLegacy(tables, firstRun));
    legacyImported = legacyImported || firstRun;
  }

  static void Function(SqliteMemoryStore) _importLegacy(Map<String, Map<String, Json>> tables, bool firstRun) =>
      (s) => s.importLegacy(tables, firstRun: firstRun);
}
