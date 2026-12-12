import '../../chat/context_budget.dart';
import '../../kernel/memory_api.dart';
import 'terms.dart';

/// 记忆目录的渲染与挑选（v1.4）。
///
/// 每轮只读预读的规则（不依赖 tools）：
/// 1. 目录必带：全部分支名 + 一行摘要，哪怕预算再紧。
/// 2. 常驻分支（pinned）必带全文。
/// 3. 其余分支按本轮焦点的词项重合度排序；预算够就带全文，不够就只剩目录里那行摘要。
/// 4. 模型在回复里用 `[[记忆分支:名字]]` 点名要的分支，下一轮无条件带全文。
final branchMarkerPattern = RegExp(r'\[\[记忆分支[:：]\s*([^\[\]\n]{1,40})\]\]');

Set<String> requestedBranchNames(String text) => {
  for (final match in branchMarkerPattern.allMatches(text))
    if (match[1]!.trim().isNotEmpty) match[1]!.trim(),
};

/// 给整理器 / 存储看的文字里去掉约定标记，标记是宿主之间的话，不是内容。
String stripBranchMarkers(String text) => text.replaceAll(branchMarkerPattern, '').trimRight();

MemoryBranch? findBranch(Profile profile, String ref) {
  final key = ref.trim();
  if (key.isEmpty) return null;
  for (final branch in profile.branches) {
    if (!branch.archived && (branch.id == key || branch.name == key)) return branch;
  }
  return null;
}

String branchDirectory(Profile profile) {
  final branches = profile.activeBranches;
  if (branches.isEmpty) return '（还没有分支）';
  return [
    '【记忆目录】',
    for (final branch in branches)
      '· ${branch.name}${branch.pinned ? '（常驻）' : ''}：'
          '${branch.summary.trim().isEmpty ? '（暂无摘要）' : branch.summary.trim()}',
  ].join('\n');
}

String pinnedBranchText(Profile profile) => [
  for (final branch in profile.activeBranches)
    if (branch.pinned) '## ${branch.name}（常驻）\n${branch.text}',
].join('\n\n');

int branchTokens(MemoryBranch branch) => estimateTokens('## ${branch.name}\n${branch.text}\n\n').ceil();

int profileFixedTokens(Profile profile) =>
    estimateTokens('${branchDirectory(profile)}\n\n${pinnedBranchText(profile)}').ceil();

/// 非常驻分支按相关度排，点名的排最前；同分按 order。
List<MemoryBranch> rankedBranches(Profile profile, {String focus = '', Set<String> requested = const {}}) {
  final wanted = {for (final name in requested) name.trim()}.where((name) => name.isNotEmpty).toSet();
  final terms = memoryTerms(focus).map((term) => term.word).toSet();
  final scored = <({MemoryBranch branch, int hits, bool asked})>[];
  for (final branch in profile.activeBranches) {
    if (branch.pinned) continue;
    final asked = wanted.contains(branch.id) || wanted.contains(branch.name);
    final haystack = '${branch.name}\n${branch.summary}\n${branch.text}'.toLowerCase();
    final hits = terms.where(haystack.contains).length;
    scored.add((branch: branch, hits: hits, asked: asked));
  }
  scored.sort((a, b) {
    if (a.asked != b.asked) return a.asked ? -1 : 1;
    if (a.hits != b.hits) return b.hits.compareTo(a.hits);
    final byOrder = a.branch.order.compareTo(b.branch.order);
    return byOrder != 0 ? byOrder : a.branch.id.compareTo(b.branch.id);
  });
  return [for (final entry in scored) entry.branch];
}

/// 目录 + 常驻全文 + 这一轮选中的分支全文。`fullBranchIds` 由预算器给。
String renderProfile(Profile profile, {Set<String> fullBranchIds = const {}}) {
  final branches = profile.activeBranches;
  if (branches.isEmpty) return '';
  final parts = <String>[branchDirectory(profile)];
  for (final branch in branches) {
    if (!branch.pinned && !fullBranchIds.contains(branch.id)) continue;
    parts.add('## ${branch.name}${branch.pinned ? '（常驻）' : ''}\n${branch.text}');
  }
  return parts.join('\n\n');
}

/// 打开分支（工具 / 点名请求）要返回的全文。
String branchFullText(MemoryBranch branch) =>
    '${branch.name}${branch.pinned ? '（常驻）' : ''}\n${branch.summary.trim().isEmpty ? '' : '${branch.summary}\n'}${branch.text}'.trim();
