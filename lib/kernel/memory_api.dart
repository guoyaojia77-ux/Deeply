// 记忆接口 v1 · 内核契约（主控定死，助手只实现不改签名）。说明见 docs/记忆接口v1.md。
//
// 一句话：「让 AI 记得」只有一套——一个记忆库（四层：原文 / 章节 / 记忆卡 / 档案）、
// 一条管线（捕获 → 整理 → 提交 → 召回 → 预算 → 注入）、一个召回入口。
// 每一环都是可替换的内核能力；内置实现也只走这里的接口。
import 'dart:async';

import '../llm/model_source.dart';
import '../llm/request_usage.dart';

// ───────────── 能力键与事件 ─────────────

abstract final class MemCap {
  /// 单个 MemoryStore。权限 memory.store.provide（导入页红字：可读写你的全部记忆）。
  static const store = 'memory.store';

  /// 单个 MemoryConsolidator。权限 memory.consolidate.provide。
  static const consolidate = 'memory.consolidate';

  /// 单个 MemoryRecall。权限 memory.recall.provide。
  static const recall = 'memory.recall';

  /// 单个 ContextBudget。权限 context.budget.provide。
  static const budget = 'context.budget';
}

abstract final class MemEv {
  /// intercept，载荷 ConsolidateRequest.toJson()。可改 messages/reason，或 stopped 取消这次整理（游标不动）。
  static const consolidateBefore = 'memory.consolidate.before';

  /// intercept，载荷 {chatId, ops: [MemoryOp.toJson()]}。可删改卡片 / 档案操作；stopped = 否决全部卡片与档案操作。
  /// 章节（episode）不可否决：它是原文覆盖的依据，照常提交并推进游标（v1.2 明确）。
  /// 取代 v2 的 memory.extract（兼容期内宿主同时发 memory.extract，见文档 §7）。
  static const ops = 'memory.ops';

  /// emit，载荷 MemoryChange.toJson()。提交、撤销、迁移后发。
  static const changed = 'memory.changed';

  /// intercept，载荷 {query: MemoryQuery.toJson(), hits: [MemoryHit.toJson()]}。可改 hits 排序/增删。
  static const recalled = 'memory.recall';

  /// intercept，载荷 {request: ContextRequest.toJson(), plan: ContextPlan.toJson()}。
  /// 可改 plan；宿主事后校验不变量 I1，违反则丢弃改写、用原 plan，并记日志。
  static const allocate = 'context.allocate';

  /// emit，{chatId, error, attempts}。整理连续失败时发（界面据此提示）。
  static const consolidateFailed = 'memory.consolidate.failed';
}

// ───────────── 作用域 ─────────────

/// 作用域字符串：`user` / `character:{id}` / `chat:{id}` / `library:{id}`。
/// 规则：演故事（rp）产生的整理结果只能落 character 或 chat 作用域，不能落 user（宿主在提交前强制，违者拒绝该操作）。
abstract final class MemScope {
  static const user = 'user';
  static String character(String id) => 'character:$id';
  static String chat(String id) => 'chat:$id';
  static String library(String id) => 'library:$id';
  static String kindOf(String scope) => scope.split(':').first;
  static String? idOf(String scope) => scope.contains(':') ? scope.substring(scope.indexOf(':') + 1) : null;
}

// ───────────── 数据 ─────────────

/// 记忆卡种类。profile 不用于卡片（档案走 Profile），这里列出是为了 JSON 校验时一并拒绝。
abstract final class MemKind {
  static const fact = 'fact'; // 事实（叫什么、做什么、住哪个城市）
  static const preference = 'preference'; // 偏好与禁忌
  static const event = 'event'; // 发生过的事（带 chatId 来源）
  static const relation = 'relation'; // 人物关系、两人的约定
  static const setting = 'setting'; // 世界观 / 资料 / 知识库条目
  static const all = {fact, preference, event, relation, setting};
}

class MemSource {
  const MemSource({required this.chatId, this.msgIds = const []});
  final String chatId;
  final List<String> msgIds;
  Map<String, Object?> toJson() => {'chatId': chatId, 'msgIds': msgIds};
  factory MemSource.fromJson(Map<String, Object?> j) =>
      MemSource(chatId: j['chatId'] as String, msgIds: [...(j['msgIds'] as List? ?? const []).cast<String>()]);
}

/// 记忆卡附图（v1.4）：图片字节不进记录 JSON，存在记忆库的 attachments 表里，
/// 跟 memory.db 一起导出 / 恢复；记录里只留附件 id、名字、类型和整理时写下的文字说明。
/// 注入时先给说明，模型支持看图（vision）时再带图片本身。
class MemAttachment {
  const MemAttachment({required this.id, required this.name, required this.mime, this.description = '', this.bytes = 0});
  final String id;
  final String name;
  final String mime; // image/jpeg、image/png…
  final String description; // 整理时写的文字说明；注入先注入它
  final int bytes; // 字节数，只用于界面显示，不塞图片本体
  Map<String, Object?> toJson() => {'id': id, 'name': name, 'mime': mime, 'description': description, 'bytes': bytes};
  factory MemAttachment.fromJson(Map<String, Object?> j) => MemAttachment(
    id: j['id'] as String,
    name: j['name'] as String? ?? 'image',
    mime: j['mime'] as String? ?? 'image/jpeg',
    description: j['description'] as String? ?? '',
    bytes: j['bytes'] as int? ?? 0,
  );
}

/// L2 记忆卡。不可变：任何修改都生成新 id 的新版本，supersedes 指向旧版本，旧版本 status=archived。
class MemoryRecord {
  const MemoryRecord({
    required this.id,
    required this.scope,
    required this.kind,
    this.title,
    required this.text,
    this.sources = const [],
    this.importance = 1,
    this.pinned = false,
    this.supersedes,
    this.status = 'active',
    required this.createdAt,
    required this.origin,
    this.attachments = const [],
  });

  final String id;
  final String scope;
  final String kind; // MemKind
  final String? title; // 知识库条目必有；其他可空
  final String text; // 存储不设上限、不截断；注入时由预算器取片段
  final List<MemSource> sources;
  final int importance; // 0–3
  final bool pinned; // 用户置顶：合并/归档都不碰
  final String? supersedes;
  final String status; // active / archived
  final DateTime createdAt;
  final String origin; // auto / user / migrate / plugin:<id>
  final List<MemAttachment> attachments; // 附图（v1.4），字节在存储的 attachments 表

  Map<String, Object?> toJson() => {
    'id': id, 'scope': scope, 'kind': kind, 'title': title, 'text': text,
    'sources': [for (final s in sources) s.toJson()], 'importance': importance, 'pinned': pinned,
    'supersedes': supersedes, 'status': status, 'createdAt': createdAt.millisecondsSinceEpoch, 'origin': origin,
    'attachments': [for (final a in attachments) a.toJson()],
  };
}

/// L1 章节：一段连续原文的摘要。只追加，永不重写；fromMsgId..toMsgId（含两端）是它覆盖的原文。
class Episode {
  const Episode({
    required this.id,
    required this.chatId,
    required this.fromMsgId,
    required this.toMsgId,
    required this.text,
    required this.createdAt,
    this.model = '',
    this.legacy = false,
  });
  final String id;
  final String chatId;
  final String fromMsgId;
  final String toMsgId;
  final String text;
  final DateTime createdAt;
  final String model;
  final bool legacy; // 由旧版 chat.summary 迁移而来：没有准确区间，覆盖「对话开头 .. toMsgId」

  Map<String, Object?> toJson() => {
    'id': id, 'chatId': chatId, 'fromMsgId': fromMsgId, 'toMsgId': toMsgId, 'text': text,
    'createdAt': createdAt.millisecondsSinceEpoch, 'model': model, 'legacy': legacy,
  };
}

/// 档案分支的一次旧版本（v1.4）。分支被改名 / 改正文时，旧状态追加进 history，可回看。
class MemoryBranchVersion {
  const MemoryBranchVersion({required this.name, required this.summary, required this.text, required this.at, required this.origin});
  final String name, summary, text;
  final DateTime at;
  final String origin;
  Map<String, Object?> toJson() => {'name': name, 'summary': summary, 'text': text,
    'at': at.millisecondsSinceEpoch, 'origin': origin};
}

/// 档案的一个分支（v1.4）。名字、一行摘要、正文、是否常驻、排序；archived 的分支留在树里可撤销。
class MemoryBranch {
  const MemoryBranch({required this.id, required this.name, required this.summary, required this.text,
    this.pinned = false, this.order = 0, this.archived = false, this.history = const []});
  /// 迁移出来的单分支固定用这个 id，回退时认它。
  static const overviewId = 'overview';

  final String id;
  final String name;
  final String summary; // 一行摘要：目录里给模型看的
  final String text;
  final bool pinned; // 常驻：每轮全文注入
  final int order;
  final bool archived;
  final List<MemoryBranchVersion> history;

  MemoryBranch copyWith({String? name, String? summary, String? text, bool? pinned, int? order, bool? archived,
    List<MemoryBranchVersion>? history}) => MemoryBranch(
    id: id,
    name: name ?? this.name,
    summary: summary ?? this.summary,
    text: text ?? this.text,
    pinned: pinned ?? this.pinned,
    order: order ?? this.order,
    archived: archived ?? this.archived,
    history: history ?? this.history,
  );

  Map<String, Object?> toJson() => {'id': id, 'name': name, 'summary': summary, 'text': text,
    'pinned': pinned, 'order': order, 'archived': archived,
    'history': [for (final v in history) v.toJson()]};
}

String _branchSummary(String text) {
  final line = text.trim().split('\n').first.trim();
  final runes = line.runes.toList();
  return runes.length <= 40 ? line : String.fromCharCodes(runes.take(40));
}

/// L3 档案：scope 为 `user`、`character:{id}` 或 `library:{id}`（一本书 / 一个知识库的目录树）。
/// 每个 scope 一份，版本递增，历史全留可撤销到任意版本。
///
/// v1.4 起档案是一棵**分支树**：`branches` 是唯一内容来源，`text` 由未归档分支拼出来
/// （只有一个分支时就是它的正文，保证旧调用与旧测试逐字不变）。
/// 兼容旧写法 `Profile(text: '整段档案')`：自动变成一个常驻的「概要」分支；旧档案迁移即走这条。
class Profile {
  Profile({
    required this.scope,
    List<MemoryBranch>? branches,
    String? text,
    required this.version,
    required this.updatedAt,
    required this.origin,
  }) : branches = List.unmodifiable(branches ??
            (text == null || text.trim().isEmpty
                ? const <MemoryBranch>[]
                : [MemoryBranch(id: MemoryBranch.overviewId, name: '概要', summary: _branchSummary(text),
                    text: text, pinned: true, order: 0)]));

  final String scope;
  final List<MemoryBranch> branches;
  final int version;
  final DateTime updatedAt;
  final String origin;

  /// 未归档分支，按 order 再按 id 排。目录、注入、整理都用这个顺序。
  List<MemoryBranch> get activeBranches {
    final active = [for (final branch in branches) if (!branch.archived) branch];
    active.sort((a, b) {
      final byOrder = a.order.compareTo(b.order);
      return byOrder != 0 ? byOrder : a.id.compareTo(b.id);
    });
    return active;
  }

  /// 兼容旧调用：整篇档案的视图。
  /// 有「概要」分支时就是概要的正文（旧版整篇档案的位置，改它不会碰其他分支）；
  /// 没有概要时把未归档分支拼起来（中间的分支才用得上）。
  String get text {
    final active = activeBranches;
    if (active.isEmpty) return '';
    final overview = active.where((branch) => branch.id == MemoryBranch.overviewId).firstOrNull;
    if (overview != null) return overview.text;
    if (active.length == 1) return active.single.text;
    return active.map((branch) => '${branch.name}\n${branch.text}').join('\n\n');
  }

  Map<String, Object?> toJson() => {
    'scope': scope, 'text': text, 'version': version, 'updatedAt': updatedAt.millisecondsSinceEpoch,
    'origin': origin, 'branches': [for (final branch in branches) branch.toJson()],
  };
}

/// 知识库（library 作用域）的元数据。条目就是 `scope=library:{id}`、kind=setting、带 title 的记忆卡。
class Library {
  const Library({required this.id, required this.name, required this.createdAt, this.characterIds = const [], this.isDefault = false});
  final String id;
  final String name;
  final DateTime createdAt;
  final List<String> characterIds; // 绑定到这些角色：与该角色的对话自动纳入召回范围
  final bool isDefault; // 所有对话都纳入召回范围
  Map<String, Object?> toJson() => {
    'id': id, 'name': name, 'createdAt': createdAt.millisecondsSinceEpoch,
    'characterIds': characterIds, 'isDefault': isDefault,
  };
}

// ───────────── 操作（整理器只产出操作，宿主统一提交） ─────────────

/// JSON 形状见 docs/记忆接口v1.md §4（DeepSeek 写提示词、Codex 写解析器都以它为准）。
sealed class MemoryOp {
  const MemoryOp();
  Map<String, Object?> toJson();
}

class AddOp extends MemoryOp {
  const AddOp({required this.scope, required this.kind, this.title, required this.text, this.importance = 1, this.sources = const [],
    this.attachments = const []});
  final String scope, kind, text;
  final String? title;
  final int importance;
  final List<MemSource> sources;
  final List<MemAttachment> attachments;
  @override
  Map<String, Object?> toJson() => {'op': 'add', 'scope': scope, 'kind': kind, 'title': title, 'text': text,
    'importance': importance, 'sources': [for (final s in sources) s.toJson()],
    'attachments': [for (final a in attachments) a.toJson()]};
}

/// 生成 target 的新版本（新 id，supersedes=target）。未给的字段沿用旧值。target 必须是 active 且对整理器可见过的卡。
class UpdateOp extends MemoryOp {
  const UpdateOp({required this.target, this.text, this.title, this.kind, this.importance, this.pinned, this.sources = const [],
    this.attachments});
  final String target;
  final String? text, title, kind;
  final int? importance;
  /// 置顶 / 取消置顶（只允许 origin=user 的提交改；整理器给出的 pinned 一律拒绝）。
  final bool? pinned;
  final List<MemSource> sources;
  /// 给了就替换整组附图；null = 沿用旧附图（v1.4）。
  final List<MemAttachment>? attachments;
  @override
  Map<String, Object?> toJson() => {'op': 'update', 'target': target, 'text': text, 'title': title, 'kind': kind,
    'importance': importance, 'pinned': pinned, 'sources': [for (final s in sources) s.toJson()],
    'attachments': attachments == null ? null : [for (final a in attachments!) a.toJson()]};
}

/// 把若干同作用域的卡合成一张新卡；被合并的全部 archived，新卡 supersedes 取第一张。pinned 的卡不能被合并。
class MergeOp extends MemoryOp {
  const MergeOp({required this.targets, required this.text, this.title, required this.kind});
  final List<String> targets;
  final String text, kind;
  final String? title;
  @override
  Map<String, Object?> toJson() => {'op': 'merge', 'targets': targets, 'text': text, 'title': title, 'kind': kind};
}

class ArchiveOp extends MemoryOp {
  const ArchiveOp({required this.target, this.reason = ''});
  final String target, reason;
  @override
  Map<String, Object?> toJson() => {'op': 'archive', 'target': target, 'reason': reason};
}

/// 档案整篇改写成一个「概要」分支（生成新版本）。basedOnVersion 必须等于当前版本，否则拒绝。
/// v1.4：档案是分支树，这个操作只改「概要」分支（没有就新建），不动其他分支；旧写法靠它兼容。
class ProfileOp extends MemoryOp {
  const ProfileOp({required this.scope, required this.text, required this.basedOnVersion});
  final String scope, text;
  final int basedOnVersion; // 档案还不存在时为 0
  @override
  Map<String, Object?> toJson() => {'op': 'profile', 'scope': scope, 'text': text, 'basedOnVersion': basedOnVersion};
}

/// 档案分支操作（v1.4）：add / edit / rename / archive。
/// `branch` 填分支 id 或名字（模型只见过名字，两种都认）；basedOnVersion 必须等于当前档案版本。
class BranchOp extends MemoryOp {
  const BranchOp({
    required this.scope,
    required this.action,
    this.branch,
    this.name,
    this.summary,
    this.text,
    this.pinned,
    this.order,
    this.basedOnVersion = 0,
  });
  final String scope;
  final String action; // add / edit / rename / archive
  final String? branch; // 目标分支的 id 或名字；add 可空（用 name 当名字）
  final String? name; // add / rename 必填；edit 时给了就改名
  final String? summary;
  final String? text;
  final bool? pinned;
  final int? order;
  final int basedOnVersion;
  @override
  Map<String, Object?> toJson() => {'op': 'branch', 'scope': scope, 'action': action, 'branch': branch,
    'name': name, 'summary': summary, 'text': text, 'pinned': pinned, 'order': order,
    'basedOnVersion': basedOnVersion};
}

/// 追加一章。fromMsgId 必须是该对话游标之后的第一条消息，toMsgId 不早于 fromMsgId。
class EpisodeOp extends MemoryOp {
  const EpisodeOp({required this.chatId, required this.fromMsgId, required this.toMsgId, required this.text, this.model = ''});
  final String chatId, fromMsgId, toMsgId, text;
  final String model; // 写这一章用的模型（v1.2）
  @override
  Map<String, Object?> toJson() =>
      {'op': 'episode', 'chatId': chatId, 'fromMsgId': fromMsgId, 'toMsgId': toMsgId, 'text': text, 'model': model};
}

class CommitResult {
  const CommitResult({required this.applied, required this.rejected, required this.undoToken});
  final List<String> applied; // 新产生 / 被改动的记录 id
  final List<({Map<String, Object?> op, String reason})> rejected;
  final String? undoToken; // 没有任何改动时为 null
}

class MemoryChange {
  const MemoryChange({required this.scopes, this.chatId, required this.origin, this.undoToken});
  final Set<String> scopes;
  final String? chatId;
  final String origin;
  final String? undoToken;
  Map<String, Object?> toJson() => {'scopes': [...scopes], 'chatId': chatId, 'origin': origin, 'undoToken': undoToken};
}

// ───────────── 能力接口 ─────────────

/// L1–L3 的唯一存储（L0 原文仍在对话文件里，存储只维护其检索索引）。
/// 硬要求（docs §5 不变量）：commit 原子；落盘成功才返回；单条坏记录只隔离自己；
/// 任何接口都不提供「整体覆盖」——除了 restore()（备份恢复，原子替换整库）。
abstract class MemoryStore {
  Future<List<MemoryRecord>> records({Set<String>? scopes, String status = 'active', Set<String>? kinds});
  Future<MemoryRecord?> record(String id);

  /// 版本链：从 id 往前沿 supersedes 走到最初版本（新→旧）。
  Future<List<MemoryRecord>> history(String id);

  Future<List<Episode>> episodes(String chatId);
  Future<Profile?> profile(String scope);
  Future<List<Profile>> profileHistory(String scope);

  Future<List<Library>> libraries();
  Future<Library> saveLibrary(Library library); // 新建或改名 / 改绑定
  Future<void> archiveLibrary(String id); // 不物理删除；条目随之 archived

  /// 原子应用一组操作。advanceCursorTo 非空时，在同一事务里把 chatId 的整理游标推进到该消息。
  /// 被拒的操作写进 rejected，不影响其他操作；全部被拒也照样推进游标（见 MemEv.ops 的语义）。
  Future<CommitResult> commit(
    List<MemoryOp> ops, {
    required String origin,
    String? chatId,
    String? advanceCursorTo,
    String? receiptKey,
    Map<String, Object?>? receipt,
  });

  /// 与 commit 同一事务写入的回执（v1.2，供 AI 操作卡崩溃恢复去重）；没有返回 null。
  Future<Map<String, Object?>?> receipt(String receiptKey);

  /// 词项检索原语（v1.2）：在 scopes 内按 layers（record / episode / message）做全文匹配，返回带片段的命中。
  /// 召回能力负责合并、加权、发事件；第三方存储实现了这个，内置召回就能在它上面工作（含原文）。
  Future<List<MemoryHit>> searchText(String query, {required Set<String> scopes, Set<String> layers, int limit, bool includeArchived});

  /// 对话手动挂上的知识库作用域（`library:{id}` 集合，v1.2）。
  Future<Set<String>> chatScopes(String chatId);
  Future<void> setChatScopes(String chatId, Set<String> libraryScopes);

  /// 被隔离的坏记录（v1.2）：界面列出、可导出、可删除。
  Future<List<({String table, String id, String raw, String error})>> quarantined();
  Future<void> dropQuarantined(String table, String id);

  /// 撤销一次 commit（含游标回退）。之后又有人改过同一条记录时，只撤能撤的，返回 false 表示部分撤销。
  Future<bool> undo(String undoToken);

  /// 对话的整理游标：最后一条已被章节覆盖、且已整理过的消息 id；从未整理过为 null。
  Future<String?> cursor(String chatId);

  /// 原文检索索引：对话消息增删改时由宿主调用（派生数据，坏了可重建）。
  Future<void> indexMessages(String chatId, List<({String id, String role, String text, DateTime at})> messages);
  Future<void> unindexChat(String chatId);

  /// 存一张附图（v1.4），返回附件 id。字节与记录分开存，跟整库一起导出 / 恢复。
  /// 默认实现 = 这个存储不支持图片；注入仍会给出记录里的文字说明（降级可见，不吞错）。
  Future<String> putAttachment(List<int> bytes, {required String name, required String mime, String description = ''}) async =>
      throw UnsupportedError('当前记忆插件不支持图片记忆');

  /// 读回附图字节；附件不存在返回 null。
  Future<List<int>?> attachmentBytes(String id) async => null;

  /// 备份：导出 / 原子恢复整库（含游标、版本链、索引之外的全部数据）。
  Future<List<int>> export();
  Future<void> restore(List<int> bytes);

  Stream<MemoryChange> get changes;
}

class ConsolidateRequest {
  const ConsolidateRequest({
    required this.chatId,
    required this.mode,
    this.characterId,
    required this.reason,
    required this.messages,
    required this.related,
    required this.profiles,
    required this.source,
    required this.provider,
    required this.model,
    this.onUsage,
  });
  final String chatId;
  final String mode; // ask / companion / rp
  final String? characterId;
  final String reason; // auto / leave / remember / manual / profile
  /// 游标之后、本次要整理的消息（已去掉报错消息；操作卡只去掉卡体保留正文）。
  final List<({String id, String role, String text})> messages;
  /// 宿主先用 recall 按这段内容召回的相关旧卡（全文），update/merge 只能针对这里出现过的 id。
  final List<MemoryRecord> related;
  /// 相关档案（user、当前角色、本对话范围内的知识库）的当前版本，ProfileOp / BranchOp 的
  /// basedOnVersion 以此为准。
  final List<Profile> profiles;
  final ModelSource source; // 跟随这轮对话所选来源（作者原则：选哪个来源只走哪个来源）
  /// 来源 id（v1.2）。JS 整理器拿不到 ModelSource 对象，用它经 deeply.llm 走同一来源。
  final String provider;
  final String model;
  final void Function(RequestUsage)? onUsage;

  Map<String, Object?> toJson() => {
    'chatId': chatId, 'mode': mode, 'characterId': characterId, 'reason': reason,
    'messages': [for (final m in messages) {'id': m.id, 'role': m.role, 'text': m.text}],
    'related': [for (final r in related) r.toJson()], 'profiles': [for (final p in profiles) p.toJson()], 'provider': provider, 'model': model,
  };
}

class ConsolidateResult {
  const ConsolidateResult({required this.ops, this.rejected = const [], this.error});
  /// 解析或校验阶段被丢掉的条目及原因（v1.2），宿主合并进提交结果和日志。
  final List<({Map<String, Object?> op, String reason})> rejected;
  /// 必须包含且仅包含一个 EpisodeOp（覆盖 messages 的第一条到最后一条），否则宿主视为失败。
  final List<MemoryOp> ops;
  final String? error; // 非空 = 失败（游标不动、按退避重试）
}

/// 整理器：只读输入、只产出操作，不碰存储。
abstract class MemoryConsolidator {
  Future<ConsolidateResult> consolidate(ConsolidateRequest request);
}

class MemoryQuery {
  const MemoryQuery({
    required this.text,
    required this.scopes,
    this.layers = const {'profile', 'record', 'episode', 'message'},
    this.kinds,
    this.limit = 12,
    this.includeArchived = false,
    this.chatId,
  });
  final String text;
  final Set<String> scopes; // 只在这些作用域里找；message 层按 scopes 里的 chat:<id> 过滤
  final Set<String> layers;
  final Set<String>? kinds;
  final int limit;
  final bool includeArchived;
  final String? chatId; // 当前对话（用于排除已在原文窗口里的消息）
  Map<String, Object?> toJson() => {'text': text, 'scopes': [...scopes], 'layers': [...layers],
    'kinds': kinds == null ? null : [...kinds!], 'limit': limit, 'includeArchived': includeArchived, 'chatId': chatId};
}

class MemoryHit {
  const MemoryHit({required this.layer, required this.id, required this.scope, required this.text, required this.score, this.title, this.chatId, this.msgId});
  final String layer; // profile / record / episode / message
  final String id;
  final String scope;
  final String text; // 已截成片段（命中处前后文），不是全文
  final double score;
  final String? title;
  final String? chatId, msgId; // 可跳回原文
  Map<String, Object?> toJson() => {'layer': layer, 'id': id, 'scope': scope, 'text': text, 'score': score,
    'title': title, 'chatId': chatId, 'msgId': msgId};
}

/// 召回：唯一的检索入口。自动召回、模型工具（记忆.搜索 / 原文.搜索 / 知识库.搜索）、界面搜索都走它。
abstract class MemoryRecall {
  Future<List<MemoryHit>> search(MemoryQuery query);
}

class ContextRequest {
  const ContextRequest({
    required this.chatId,
    required this.mode,
    this.characterId,
    required this.provider,
    required this.totalTokens,
    required this.fixedTokens,
    required this.messages,
    required this.coveredThrough,
    required this.episodes,
    required this.hits,
    required this.profiles,
    this.focusText = '',
    this.requestedBranches = const {},
  });
  final String chatId, mode, provider;
  final String? characterId;
  final int totalTokens; // 这次请求给上下文的总额度（站点 / 自己钥匙不同，由宿主按来源给）
  final int fixedTokens; // 已被基础提示词、技能等占用的
  final List<({String id, int tokens})> messages; // 本轮可用的全部原文（从对话开头到本轮）
  /// 已被提交成功的章节覆盖到哪条消息（含）；null = 没有。不变量 I1 的依据。
  final String? coveredThrough;
  final List<Episode> episodes;
  final List<MemoryHit> hits;
  final List<Profile> profiles;
  /// 本轮用来挑分支的焦点文字（最近几条消息），v1.4。
  final String focusText;
  /// 模型上一轮在回复里点名要打开的分支（名字或 id），v1.4。预算再紧也要给全文。
  final Set<String> requestedBranches;
  Map<String, Object?> toJson() => {'chatId': chatId, 'mode': mode, 'characterId': characterId, 'provider': provider,
    'totalTokens': totalTokens, 'fixedTokens': fixedTokens,
    'messages': [for (final m in messages) {'id': m.id, 'tokens': m.tokens}], 'coveredThrough': coveredThrough,
    'episodes': [for (final e in episodes) e.toJson()], 'hits': [for (final h in hits) h.toJson()],
    'profiles': [for (final p in profiles) p.toJson()], 'focusText': focusText,
    'requestedBranches': [...requestedBranches]};
}

class ContextPlan {
  const ContextPlan({required this.rawFrom, required this.episodeIds, required this.hitIds, required this.profileScopes, this.notes = const [], this.degradedReason, this.branchIds = const []});
  /// 非空 = 可见降级（v1.2）：额度实在放不下且同步整理失败，原文窗口允许越过已覆盖区间。
  /// 这是 I1 唯一的例外；宿主必须同时发 memory.consolidate.failed，让界面显示「前面的内容还没整理好」。
  final String? degradedReason;
  /// 原文窗口从哪条消息开始（含）。
  /// 不变量 I1：rawFrom 之前的每一条消息都必须被 coveredThrough 覆盖；否则宿主拒绝这个 plan。
  final String rawFrom;
  final List<String> episodeIds;
  final List<String> hitIds;
  final List<String> profileScopes; // 档案必带：宿主会把缺的补回来
  /// 除了目录和常驻分支，这一轮还要注入全文的分支 id（v1.4）。
  final List<String> branchIds;
  final List<String> notes; // 调试用：为什么这样分
  Map<String, Object?> toJson() =>
      {'rawFrom': rawFrom, 'episodeIds': episodeIds, 'hitIds': hitIds, 'profileScopes': profileScopes, 'notes': notes,
        'degradedReason': degradedReason, 'branchIds': branchIds};
}

/// 预算分配：决定这一轮放哪些档案、章节、召回结果和多少原文。
abstract class ContextBudget {
  Future<ContextPlan> allocate(ContextRequest request);
}
