import '../../kernel/memory_api.dart';
Future<List<MemoryHit>> searchMemoryStore(MemoryStore store, MemoryQuery query) async {
  if (query.scopes.isEmpty || query.limit <= 0) return [];
  const weights = {'record': 1.3, 'episode': 1.0, 'message': 0.8};
  final hits = <MemoryHit>[];
  for (final layer in query.layers) {
    final weight = weights[layer];
    if (weight == null) continue;
    var limit = query.limit;
    var accepted = 0;
    var seen = <String>{};
    while (accepted < query.limit) {
      final matches = await store.searchText(query.text, scopes: query.scopes, layers: {layer},
        limit: limit, includeArchived: query.includeArchived);
      final ids = <String>{};
      for (final hit in matches) {
        if (hit.layer != layer || !query.scopes.contains(hit.scope) || !ids.add(hit.id) || seen.contains(hit.id)) continue;
        if (layer == 'record' && query.kinds != null && !query.kinds!.contains((await store.record(hit.id))?.kind)) continue;
        hits.add(MemoryHit(layer: hit.layer, id: hit.id, scope: hit.scope, text: hit.text,
          score: hit.score * weight, title: hit.title, chatId: hit.chatId, msgId: hit.msgId));
        if (++accepted == query.limit) break;
      }
      if (matches.length < limit || seen.containsAll(ids)) break;
      seen = ids;
      limit *= 2;
    }
  }
  hits.sort((a, b) {
    final rank = b.score.compareTo(a.score);
    return rank != 0 ? rank : a.id.compareTo(b.id);
  });
  return hits.take(query.limit).toList();
}
