import '../../chat/context_budget.dart';
import '../../memory/v3/branches.dart';
import '../api.dart';
import 'common.dart';

KernelPlugin contextBudgetPlugin() => BuiltinPlugin('builtin.context.budget', '上下文分配', (k) {
  k.caps.provide(MemCap.budget, DefaultContextBudget(), owner: k.owner, priority: -100);
});

int memoryHitBudget(int remaining) => remaining <= 0 ? 0 : remaining - remaining ~/ 2;

class DefaultContextBudget extends ContextBudget {
  @override
  Future<ContextPlan> allocate(ContextRequest request) async {
    final messages = request.messages;
    final covered = messages.indexWhere((m) => m.id == request.coveredThrough);
    var start = (covered + 1).clamp(0, messages.isEmpty ? 0 : messages.length - 1);
    var remaining = request.totalTokens - request.fixedTokens;
    // 档案的目录 + 常驻分支是必带项（v1.4），先扣掉，预算再紧也不退。
    for (final profile in request.profiles) {
      remaining -= profileFixedTokens(profile);
    }
    for (final message in messages.skip(start)) {
      remaining -= message.tokens;
    }
    final hits = <String>[];
    final episodes = <String>[];
    var hitBudget = memoryHitBudget(remaining);
    for (final hit in request.hits) {
      final cost = estimateTokens(hit.text).ceil();
      if (cost > hitBudget) continue;
      hits.add(hit.id);
      hitBudget -= cost;
      remaining -= cost;
    }
    for (final episode in request.episodes.reversed) {
      final cost = estimateTokens(episode.text).ceil();
      if (cost > remaining || hits.contains(episode.id)) continue;
      episodes.add(episode.id);
      remaining -= cost;
    }
    // 非常驻分支：点名的无条件给全文，其余按相关度在额度里挑；挑不中就只剩目录摘要。
    final branchIds = <String>[];
    final asked = request.requestedBranches;
    final picks = <({MemoryBranch branch, bool asked})>[];
    for (final profile in request.profiles) {
      for (final branch in rankedBranches(profile, focus: request.focusText, requested: asked)) {
        picks.add((branch: branch, asked: asked.contains(branch.id) || asked.contains(branch.name)));
      }
    }
    var branchBudget = remaining <= 0 ? 0 : memoryHitBudget(remaining);
    for (final pick in picks) {
      final cost = branchTokens(pick.branch);
      if (!pick.asked && cost > branchBudget) continue;
      branchIds.add(pick.branch.id);
      branchBudget -= cost;
      remaining -= cost;
    }
    while (start > 0 && messages[start - 1].tokens <= remaining) {
      remaining -= messages[--start].tokens;
    }
    return ContextPlan(rawFrom: messages.isEmpty ? '' : messages[start].id,
      episodeIds: episodes.reversed.toList(), hitIds: hits, profileScopes: request.profiles.map((p) => p.scope).toList(),
      branchIds: branchIds);
  }
}

