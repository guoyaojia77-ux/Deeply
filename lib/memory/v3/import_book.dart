import '../../kernel/memory_api.dart';
import 'branches.dart';

/// 分支模板（v1.4）：导入一本书、开一段剧情、陪聊的档案都先按目录建树，再逐章补。
///
/// 书 / 知识库 / 演故事：作者喜好、角色表、世界观、世界设定、剧情时间线、当前章节发展点。
/// 陪聊 / 问问：关于我、近况、偏好。
class BranchTemplate {
  const BranchTemplate(this.id, this.name, {this.pinned = false, this.summary = '（待整理）'});
  final String id, name, summary;
  final bool pinned;
}

const bookBranchTemplate = <BranchTemplate>[
  BranchTemplate('author', '作者喜好'),
  BranchTemplate('characters', '角色表', pinned: true),
  BranchTemplate('worldview', '世界观'),
  BranchTemplate('setting', '世界设定'),
  BranchTemplate('timeline', '剧情时间线'),
  BranchTemplate('current', '当前章节发展点', pinned: true),
];

const storyBranchTemplate = bookBranchTemplate;

const companionBranchTemplate = <BranchTemplate>[
  BranchTemplate('about', '关于我', pinned: true),
  BranchTemplate('recent', '近况'),
  BranchTemplate('prefs', '偏好'),
];

List<BranchTemplate> branchTemplateFor(String mode) => switch (mode) {
  'rp' => storyBranchTemplate,
  'companion' || 'ask' => companionBranchTemplate,
  _ => bookBranchTemplate,
};

/// 按模板补分支（已有的同名分支跳过），返回是否全部提交成功。origin=user，所以能设常驻。
Future<bool> seedBranches(MemoryStore store, {required String scope, required List<BranchTemplate> template}) async {
  var profile = await store.profile(scope);
  for (final (index, item) in template.indexed) {
    if (profile != null && findBranch(profile, item.name) != null) continue;
    final result = await store.commit([
      BranchOp(scope: scope, action: 'add', branch: item.id, name: item.name, summary: item.summary,
        text: '', pinned: item.pinned, order: index, basedOnVersion: profile?.version ?? 0),
    ], origin: 'user');
    if (result.rejected.isNotEmpty) return false;
    profile = await store.profile(scope);
  }
  return true;
}

/// 导入一本书：先按目录模板建分支，再逐章往「剧情时间线」补、把「当前章节发展点」换成这一章。
/// 原文仍由宿主写进 L0/L1，做可检索的底；这里不把整本书塞进档案。
Future<bool> importBook(MemoryStore store, {required String scope, required List<({String title, String summary})> chapters}) async {
  if (!await seedBranches(store, scope: scope, template: bookBranchTemplate)) return false;
  for (final chapter in chapters) {
    if (!await appendChapter(store, scope: scope, chapter: chapter)) return false;
  }
  return true;
}

/// 补一章：时间线追加一行，当前章节发展点换成这一章的摘要。
Future<bool> appendChapter(MemoryStore store, {required String scope, required ({String title, String summary}) chapter}) async {
  var profile = await store.profile(scope);
  final timeline = profile == null ? null : findBranch(profile, '剧情时间线');
  final current = profile == null ? null : findBranch(profile, '当前章节发展点');
  final line = '· ${chapter.title}：${chapter.summary}'.trim();
  final timelineText = [if (timeline != null && timeline.text.trim().isNotEmpty) timeline.text.trim(), line].join('\n');
  final ops = <MemoryOp>[
    BranchOp(scope: scope, action: 'edit', branch: '剧情时间线', text: timelineText,
      basedOnVersion: profile?.version ?? 0),
  ];
  final added = await store.commit(ops, origin: 'user');
  if (added.rejected.isNotEmpty) return false;
  profile = await store.profile(scope);
  final updated = await store.commit([
    BranchOp(scope: scope, action: 'edit', branch: '当前章节发展点',
      text: '${chapter.title}\n${chapter.summary}'.trim(), basedOnVersion: profile?.version ?? 0),
  ], origin: 'user');
  return updated.rejected.isEmpty && current != null;
}
