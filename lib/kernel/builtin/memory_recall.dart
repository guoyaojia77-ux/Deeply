import '../../memory/v3/codec.dart';
import '../../memory/v3/recall.dart';
import '../api.dart';
import 'common.dart';

KernelPlugin memoryRecallPlugin() => BuiltinPlugin('builtin.memory.recall', '记忆召回', (k) {
  k.caps.provide(MemCap.recall, _Recall(k), owner: k.owner, priority: -100);
});

class _Recall extends MemoryRecall {
  _Recall(this.kernel);
  final Kernel kernel;

  @override
  Future<List<MemoryHit>> search(MemoryQuery query) async {
    final store = kernel.caps.get<MemoryStore>(MemCap.store);
    if (store == null || query.limit <= 0) return [];
    final hits = await searchMemoryStore(store, query);
    final result = await kernel.events.intercept(MemEv.recalled, <String, Object?>{
      'query': query.toJson(), 'hits': [for (final hit in hits) hit.toJson()],
    });
    if (result.stopped) return [];
    final raw = result.value['hits'];
    if (raw is! List) return hits;
    final edited = <MemoryHit>[];
    for (final value in raw) {
      try {
        final hit = decodeHit(object(value));
        if (query.scopes.contains(hit.scope) && query.layers.contains(hit.layer)) edited.add(hit);
      } on TypeError {
        continue;
      }
    }
    return edited.take(query.limit).toList();
  }
}

