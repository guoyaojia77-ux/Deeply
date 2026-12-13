import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_tavern/kernel/memory_api.dart';
import 'package:pocket_tavern/memory/v3/store.dart';
import 'package:pocket_tavern/memory/v3/store_isolate.dart';
import 'package:sqlite3/sqlite3.dart';

typedef M = ({String id, String role, String text, DateTime at});

M msg(int i, [String? text]) => (id: 'm$i', role: i.isEven ? 'user' : 'assistant', text: text ?? '第$i条 关键词$i', at: DateTime(2026, 1, 1, 0, 0, i));

void main() {
  group('增量索引', () {
    late Database db;
    late SqliteMemoryStore store;
    setUp(() {
      db = sqlite3.openInMemory();
      store = SqliteMemoryStore(db);
    });
    tearDown(() => store.close());

    // 增量写出来的索引，必须和「整段重建」的结果一模一样（内容 + 顺序）
    List<Object?> snapshot() => [
          for (final row in db.select("SELECT m.data FROM messages m JOIN fts_messages f ON f.id=m.id WHERE f.scope='chat:c' ORDER BY m.rowid"))
            row['data'],
        ];
    Future<List<Object?>> rebuilt(List<M> messages) async {
      final freshDb = sqlite3.openInMemory();
      final fresh = SqliteMemoryStore(freshDb);
      await fresh.indexMessages('c', messages);
      final rows = [
        for (final row in freshDb.select("SELECT m.data FROM messages m JOIN fts_messages f ON f.id=m.id WHERE f.scope='chat:c' ORDER BY m.rowid"))
          row['data'],
      ];
      fresh.close();
      return rows;
    }

    int changes() => db.select('SELECT total_changes() AS n').first['n'] as int;

    test('追加一条只写这一条；删最后一条、改中间一条、插到中间，结果都等于整段重建', () async {
      var list = [for (var i = 0; i < 300; i++) msg(i)];
      await store.indexMessages('c', list);
      expect(snapshot(), await rebuilt(list));

      final before = changes();
      list = [...list, msg(300)];
      await store.indexMessages('c', list);
      // 一条消息 = messages 一行 + fts 一行（各自删旧+插新）：远小于整段重写的 600+ 行
      expect(changes() - before, lessThan(10));
      expect(snapshot(), await rebuilt(list));

      list = list.sublist(0, list.length - 1);
      await store.indexMessages('c', list);
      expect(snapshot(), await rebuilt(list));

      list = [...list]..[150] = msg(150, '改过的内容');
      await store.indexMessages('c', list);
      expect(snapshot(), await rebuilt(list));

      list = [...list]..insert(10, msg(999));
      await store.indexMessages('c', list);
      expect(snapshot(), await rebuilt(list));

      final unchanged = changes();
      await store.indexMessages('c', list);
      expect(changes(), unchanged, reason: '没变化不该写库');

      final hits = await store.searchText('改过', scopes: {'chat:c'}, layers: {'message'});
      expect(hits.map((h) => h.id), contains(contains('m150')));
    });
  });

  group('后台 isolate 记忆库', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('mem-iso-'));
    tearDown(() async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      try {
        dir.deleteSync(recursive: true);
      } catch (_) {}
    });

    test('读写、检索、变化通知、异常原样传回', () async {
      final store = await IsolateMemoryStore.open('${dir.path}/memory.db');
      final changes = <MemoryChange>[];
      final sub = store.changes.listen(changes.add);

      await store.indexMessages('c', [for (var i = 0; i < 50; i++) msg(i)]);
      final result = await store.commit([
        const AddOp(scope: 'user', kind: 'fact', text: '喜欢喝乌龙茶'),
      ], origin: 'user');
      expect(result.rejected, isEmpty);
      final records = await store.records(scopes: {'user'});
      expect(records.single.text, '喜欢喝乌龙茶');
      final hits = await store.searchText('关键词7', scopes: {'chat:c'}, layers: {'message'});
      expect(hits, isNotEmpty);
      expect(await store.cursor('c'), isNull);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(changes, isNotEmpty);

      // 坏备份：restore 抛的异常类型要原样回到界面这边（界面按 FormatException 显示原因）
      await expectLater(store.restore([1, 2, 3]), throwsA(isA<FormatException>()));

      // 导出 → 新库恢复，数据一致
      final bytes = await store.export();
      await sub.cancel();
      store.close();
      final other = await IsolateMemoryStore.open('${dir.path}/other.db');
      await other.restore(bytes);
      expect((await other.records(scopes: {'user'})).single.text, '喜欢喝乌龙茶');
      other.close();
    });

    test('库文件打不开时把原因抛回来，不卡住', () async {
      final bad = File('${dir.path}/bad.db')..writeAsStringSync('这不是数据库' * 200);
      await expectLater(IsolateMemoryStore.open(bad.path), throwsA(anything));
    });
  });
}
