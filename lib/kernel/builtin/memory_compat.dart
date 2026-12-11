import '../../data/models.dart';
import '../../memory/v3/consolidate.dart';
import '../api.dart';
import 'common.dart';

KernelPlugin memoryCompatPlugin() => BuiltinPlugin('builtin.memory.compat', '旧版记忆接口', (k) {
  k.caps.provide(CapKey.memory, CompatMemory(k), owner: k.owner, priority: -100);
  k.caps.provide(CapKey.knowledge, CompatKnowledge(k), owner: k.owner, priority: -100);
});

class CompatMemory extends MemoryService {
  CompatMemory(this.kernel);
  final Kernel kernel;
  MemoryStore? get _store => kernel.caps.get<MemoryStore>(MemCap.store);

  MemoryItem _item(MemoryRecord record) {
    final kind = MemScope.kindOf(record.scope);
    return MemoryItem(id: record.id, text: record.text, scope: kind == 'user' ? 'global' : kind,
      characterId: kind == 'character' ? MemScope.idOf(record.scope) : null);
  }

  @override
  Future<List<MemoryItem>> list({String? characterId}) async {
    final store = _store;
    if (store == null) return [];
    final scopes = characterId == null ? null : {MemScope.character(characterId)};
    final profile = await store.profile(MemScope.user);
    return [
      for (final record in await store.records(scopes: scopes))
        if (record.scope == MemScope.user || MemScope.kindOf(record.scope) == 'character') _item(record),
      if (characterId == null && profile != null && profile.text.isNotEmpty)
        MemoryItem(id: 'profile:user', text: profile.text, scope: 'aboutMe'),
    ];
  }

  @override
  Future<List<MemoryItem>> recall(SegmentContext ctx) async {
    final recall = kernel.caps.get<MemoryRecall>(MemCap.recall);
    final store = _store;
    if (recall == null || store == null) return [];
    final hits = await recall.search(MemoryQuery(text: ctx.userText, layers: const {'record'}, scopes: {
      if (ctx.mode != 'rp') MemScope.user, MemScope.chat(ctx.chatId),
      if (ctx.characterId case final String id) MemScope.character(id),
    }));
    return [
      for (final hit in hits)
        if (await store.record(hit.id) case final MemoryRecord record) _item(record),
    ];
  }

  @override
  Future<void> extract({required String chatId, required String userText, required String reply}) async {
    // 旧提取触发器交给统一整理队列。
    kernel.caps.get<ChatMemoryPipeline>(memoryPipelineKey)?.leave(chatId);
  }

  Future<void> add(MemoryItem item, {required String origin}) async {
    final store = _store;
    if (store == null || !validMemoryText(item.text)) return;
    if (item.scope == 'aboutMe') {
      final old = await store.profile(MemScope.user);
      await store.commit([
        ProfileOp(scope: MemScope.user, text: [if (old != null && old.text.isNotEmpty) old.text, item.text].join('\n'),
          basedOnVersion: old?.version ?? 0),
      ], origin: origin);
      return;
    }
    final scope = item.scope == 'character' && item.characterId != null
        ? MemScope.character(item.characterId!) : MemScope.user;
    await store.commit([AddOp(scope: scope, kind: MemKind.fact, text: item.text)], origin: origin);
  }

  @override
  Future<void> remove(String id) async {
    final store = _store;
    if (store == null) return;
    if (id == 'profile:user') {
      final old = await store.profile(MemScope.user);
      if (old != null) {
        await store.commit([ProfileOp(scope: MemScope.user, text: '', basedOnVersion: old.version)], origin: 'user');
      }
    } else {
      await store.commit([ArchiveOp(target: id)], origin: 'user');
    }
  }
}

class CompatKnowledge extends KnowledgeService {
  CompatKnowledge(this.kernel);
  final Kernel kernel;
  MemoryStore? get _store => kernel.caps.get<MemoryStore>(MemCap.store);

  @override
  Future<List<({String id, String name})>> bases() async => [
    for (final library in await _store?.libraries() ?? const <Library>[]) (id: library.id, name: library.name),
  ];

  @override
  Future<List<KnowledgeHit>> search(String query, {List<String> baseIds = const []}) async {
    final recall = kernel.caps.get<MemoryRecall>(MemCap.recall);
    if (recall == null) return [];
    final scopes = {
      for (final base in await bases())
        if (baseIds.isEmpty || baseIds.contains(base.id)) MemScope.library(base.id),
    };
    return [
      for (final hit in await recall.search(MemoryQuery(text: query, scopes: scopes, layers: const {'record'})))
        if (scopes.contains(hit.scope)) KnowledgeHit(baseId: MemScope.idOf(hit.scope)!, title: hit.title ?? '', text: hit.text),
    ];
  }

  Future<Library?> create(String name) async {
    final store = _store;
    if (store == null || name.trim().isEmpty) return null;
    for (final library in await store.libraries()) {
      if (library.name == name) return library;
    }
    return store.saveLibrary(Library(id: newId(), name: name, createdAt: DateTime.now()));
  }

  Future<MemoryRecord?> addEntry(String id, String title, String text, {required String origin}) async {
    final store = _store;
    if (store == null || !validMemoryText(text) || !validMemoryText(title)) return null;
    final scope = MemScope.library(id);
    final existing = (await store.records(scopes: {scope})).where((r) => r.title == title).firstOrNull;
    final result = await store.commit([
      existing == null ? AddOp(scope: scope, kind: MemKind.setting, title: title, text: text)
          : UpdateOp(target: existing.id, text: text),
    ], origin: origin);
    final recordId = result.applied.firstOrNull;
    return recordId == null ? null : store.record(recordId);
  }
}

