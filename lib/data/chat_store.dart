import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import 'models.dart';

/// 对话存储：一段对话一个 JSON 文件（`chats/<id>.json`），只写改过的那段。
/// 导入几百段旧对话后，平时聊一句也只写一个小文件，不会卡。
/// 对外只暴露 ChatsNotifier，以后换 SQLite 只改这个文件。
class ChatFile {
  ChatFile(this.dir, this.legacy);
  final Directory dir;
  final File legacy; // 1.0 之前的单文件 chats.json，第一次启动时拆开

  static Future<ChatFile> open() async {
    final base = await getApplicationSupportDirectory();
    return ChatFile(Directory('${base.path}/chats'), File('${base.path}/chats.json'));
  }

  File _f(String id) => File('${dir.path}/${id.replaceAll(RegExp(r'[^\w\-]'), '_')}.json');

  Future<List<Chat>> load() async {
    await dir.create(recursive: true);
    if (await legacy.exists()) await _migrate();
    final path = dir.path;
    // 几百段对话解析放到后台，启动不卡界面
    return Isolate.run(() {
      final out = <Chat>[];
      for (final f in Directory(path).listSync().whereType<File>()) {
        if (!f.path.endsWith('.json')) continue;
        try {
          out.add(Chat.fromJson((jsonDecode(f.readAsStringSync()) as Map).cast<String, dynamic>()));
        } catch (_) {
          // 某个文件坏了不影响别的：改名留底
          try {
            f.renameSync('${f.path}.broken-${DateTime.now().millisecondsSinceEpoch}');
          } catch (_) {}
        }
      }
      return out;
    });
  }

  Future<void> _migrate() async {
    try {
      final list = jsonDecode(await legacy.readAsString()) as List;
      for (final j in list) {
        await write(Chat.fromJson((j as Map).cast<String, dynamic>()));
      }
      await legacy.rename('${legacy.path}.migrated');
    } catch (_) {
      try {
        await legacy.rename('${legacy.path}.broken-${DateTime.now().millisecondsSinceEpoch}');
      } catch (_) {}
    }
  }

  Future<void> write(Chat c) async {
    final f = _f(c.id);
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(jsonEncode(c.toJson()));
    await tmp.rename(f.path); // 先写临时文件再替换，写到一半关 App 也不会坏
  }

  Future<void> delete(String id) async {
    try {
      await _f(id).delete();
    } catch (_) {}
  }
}

final chatFileProvider = Provider<ChatFile>((ref) => throw UnimplementedError());
final initialChatsProvider = Provider<List<Chat>>((ref) => const []);

class ChatsNotifier extends Notifier<List<Chat>> {
  Timer? _saveTimer;
  final _dirty = <String>{};
  final _removed = <String>{};
  final _forgetRevisions = <String, Object>{};
  Future<void>? _writing;

  @override
  List<Chat> build() {
    ref.onDispose(() => _saveTimer?.cancel());
    final list = [...ref.watch(initialChatsProvider)];
    list.sort((a, b) => b.updated.compareTo(a.updated));
    return list;
  }

  Chat? byId(String? id) {
    if (id == null) return null;
    for (final c in state) {
      if (c.id == id) return c;
    }
    return null;
  }

  void _mark(String id) {
    _dirty.add(id);
    _removed.remove(id);
  }

  /// 从备份恢复：整批替换。
  void replaceAll(List<Chat> list) {
    final keep = {for (final c in list) c.id};
    for (final c in state) {
      if (!keep.contains(c.id)) _removed.add(c.id);
    }
    for (final c in list) {
      _mark(c.id);
    }
    state = [...list]..sort((a, b) => b.updated.compareTo(a.updated));
    persist(immediate: true);
  }

  /// 导入一批旧对话：保留它们原来的时间，按时间排进列表。
  void addAll(List<Chat> list) {
    for (final c in list) {
      _mark(c.id);
    }
    state = [...state, ...list]..sort((a, b) => b.updated.compareTo(a.updated));
    persist(immediate: true);
  }

  void add(Chat c) {
    _mark(c.id);
    state = [c, ...state];
    persist();
  }

  bool Function() remove(Chat chat) {
    final id = chat.id;
    final index = state.indexOf(chat);
    if (index < 0) return () => false;
    final revision = _forgetRevisions[chat.characterId];
    _dirty.remove(id);
    _removed.add(id);
    state = state.where((c) => c.id != id).toList();
    persist();
    return () {
      if (byId(id) != null || _forgetRevisions[chat.characterId] != revision) return false;
      _mark(id);
      state = [...state]..insert(index.clamp(0, state.length), chat);
      persist();
      return true;
    };
  }

  Future<void> removeForCharacter(String characterId) async {
    // 之前单删对话的撤销也不能带回这个角色的聊天。
    _forgetRevisions[characterId] = Object();
    final ids = {
      for (final chat in state)
        if (chat.characterId == characterId) chat.id,
    };
    if (ids.isNotEmpty) {
      _dirty.removeAll(ids);
      _removed.addAll(ids);
      state = [
        for (final chat in state)
          if (!ids.contains(chat.id)) chat,
      ];
    }
    _saveTimer?.cancel();
    await _flush();
  }

  /// 原地改了对话内容后调用：刷新界面；immediate=false 时合并写盘。
  void touch(Chat c, {bool save = true, bool immediate = false}) {
    c.updated = DateTime.now();
    _mark(c.id);
    final l = state.where((x) => x.id != c.id).toList()..insert(0, c);
    state = l;
    if (save) persist(immediate: immediate);
  }

  /// 改了名字、合集这类信息：存盘、刷新，但不改时间、不挪到最前。
  void save(Chat c) {
    _mark(c.id);
    state = [...state];
    persist();
  }

  /// 只刷新界面（流式时每帧用），不写盘。
  void ping() => state = [...state];

  void persist({bool immediate = false}) {
    _saveTimer?.cancel();
    if (immediate) {
      _flush();
    } else {
      _saveTimer = Timer(const Duration(milliseconds: 400), _flush);
    }
  }

  Future<void> checkpoint() {
    _saveTimer?.cancel();
    return _flush(reportErrors: true);
  }

  /// 按顺序写：上一批没写完，这一批排在后面，不会互相覆盖。
  Future<void> _flush({bool reportErrors = false}) {
    final file = ref.read(chatFileProvider);
    final dirty = [for (final id in _dirty) ?byId(id)];
    final removed = [..._removed];
    _dirty.clear();
    _removed.clear();
    Future<void> run() async {
      for (final c in dirty) {
        await file.write(c);
      }
      for (final id in removed) {
        await file.delete(id);
      }
    }
    final prev = _writing;
    final write = prev == null ? run() : prev.then((_) => run());
    late final Future<void> tail;
    tail = write.then<void>((_) {}, onError: (Object _, StackTrace _) {}).whenComplete(() {
      if (identical(_writing, tail)) _writing = null;
    });
    _writing = tail;
    return reportErrors ? write : tail;
  }
}

final chatsProvider = NotifierProvider<ChatsNotifier, List<Chat>>(ChatsNotifier.new);
