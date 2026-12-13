import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/settings.dart';
import '../../data/chat_store.dart';
import '../../memory/v3/legacy.dart';
import '../../memory/v3/messages.dart';
import '../../memory/v3/codec.dart';
import '../../memory/v3/store_isolate.dart';
import '../api.dart';

final memoryMigrationFailedProvider = Provider<bool>((ref) => ref.watch(nativeMemoryStoreProvider).hasError);
/// 内置记忆库。正式运行时是住在后台 isolate 里的 [IsolateMemoryStore]（不占界面线程）；
/// 测试可以直接塞一个同步的 SqliteMemoryStore 进来。
final nativeMemoryStoreProvider = FutureProvider<MemoryStore?>((ref) async {
  IsolateMemoryStore? store;
  File? file;
  var created = false;
  try {
    final prefs = ref.read(prefsProvider);
    final chats = ref.read(initialChatsProvider);
    final documents = await getApplicationDocumentsDirectory();
    if (!ref.mounted) return null;
    final directory = await Directory('${documents.path}/memory').create(recursive: true);
    file = File('${directory.path}/memory.db');
    created = !await file.exists();
    store = await IsolateMemoryStore.open(file.path);
    await migrateLegacy(store, directory, prefs, chats);
    for (final chat in chats) {
      await store.indexMessages(chat.id, memoryIndex(chat));
    }
    if (!ref.mounted) {
      store.close();
      return null;
    }
    ref.onDispose(store.close);
    return store;
  } catch (_) {
    store?.close();
    if (created && file != null) {
      for (final path in [file.path, '${file.path}-wal', '${file.path}-shm']) {
        final candidate = File(path);
        try {
          if (await candidate.exists()) await candidate.delete();
        } on FileSystemException catch (cleanupError) {
          debugPrint('清理迁移临时文件失败：${cleanupError.message}');
        }
      }
    }
    rethrow;
  }
}, retry: (_, _) => null);

class MemoryStorePlugin implements KernelPlugin {
  MemoryStorePlugin(this.ref);
  final Ref ref;
  StreamSubscription<MemoryChange>? _subscription;
  bool _reportedMigration = false;
  @override
  String get id => 'builtin.memory.store';
  @override
  String get name => '记忆存储';
  @override
  String get description => '';

  @override
  Future<void> apply(Kernel k) async {
    try {
      final store = await ref.read(nativeMemoryStoreProvider.future);
      if (store == null) return;
      k.caps.provide(MemCap.store, store, owner: k.owner, priority: -100);
      await _subscription?.cancel();
      _subscription = store.changes.listen((change) {
        if (identical(k.caps.get<MemoryStore>(MemCap.store), store)) k.events.emit(MemEv.changed, change.toJson());
      });
      if (store is LegacyMemoryImport && (store as LegacyMemoryImport).legacyImported && !_reportedMigration) {
        _reportedMigration = true;
        k.events.emit(MemEv.changed, const MemoryChange(scopes: {}, origin: 'migrate').toJson());
      }
    } catch (error) {
      if (ref.mounted) debugPrint('记忆升级没完成：${error.runtimeType}');
    }
  }
}

