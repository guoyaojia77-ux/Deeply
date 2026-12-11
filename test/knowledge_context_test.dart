import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_tavern/kernel/memory_api.dart';
import 'package:pocket_tavern/memory/v3/recall.dart';
import 'package:pocket_tavern/memory/v3/store.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  test('知识库检索只返回挂载范围内的匹配项，归档条目可另行查询', () async {
    final store = SqliteMemoryStore(sqlite3.openInMemory());
    addTearDown(store.close);
    final created = DateTime.utc(2026);
    for (final id in ['mounted', 'other']) {
      await store.saveLibrary(Library(id: id, name: id, createdAt: created));
    }
    await store.setChatScopes('chat', {'library:mounted'});
    final initial = await store.commit(const [
      AddOp(
        scope: 'library:mounted',
        kind: MemKind.setting,
        title: '开场',
        text: '戏班在城南',
      ),
      AddOp(
        scope: 'library:other',
        kind: MemKind.setting,
        title: '开场',
        text: '戏班在城北',
      ),
    ], origin: 'user');
    final scopes = await store.chatScopes('chat');
    final query = MemoryQuery(
      text: '戏班',
      scopes: scopes,
      layers: const {'record'},
      limit: 1,
    );
    expect((await searchMemoryStore(store, query)).single.text, '戏班在城南');
    await store.commit([
      ArchiveOp(target: initial.applied.first),
    ], origin: 'user');
    expect(await searchMemoryStore(store, query), isEmpty);
    final history = await searchMemoryStore(
      store,
      MemoryQuery(text: '戏班', scopes: scopes, includeArchived: true),
    );
    expect(history.single.id, initial.applied.first);
  });
}
