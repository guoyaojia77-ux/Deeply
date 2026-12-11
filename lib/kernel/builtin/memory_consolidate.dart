import 'dart:async';

import '../../memory/v3/consolidate.dart';
import '../api.dart';
import 'common.dart';

KernelPlugin memoryConsolidatePlugin() => BuiltinPlugin('builtin.memory.consolidate', '记忆整理', (k) {
  k.caps.provide(MemCap.consolidate, _Consolidator(), owner: k.owner, priority: -100);
});

class _Consolidator extends ModelMemoryConsolidator {
  @override
  Future<ConsolidateResult> consolidate(ConsolidateRequest request) => run(
    request,
    scopes: Zone.current[consolidateScopesContext] as Set<String>?,
    usesSite: Zone.current[consolidateSiteContext] == true,
  );
}

