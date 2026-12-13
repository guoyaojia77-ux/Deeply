import 'dart:async';
import '../../kernel/memory_api.dart';

typedef Json = Map<String, Object?>;

Json object(Object? value) => Map<String, Object?>.from(value as Map);
List<String> strings(Object? value) => (value as List? ?? const []).cast<String>().toList();
DateTime time(Json j, String key) => DateTime.fromMillisecondsSinceEpoch(j[key] as int);

MemoryRecord decodeRecord(Json j) => MemoryRecord(
  id: j['id'] as String, scope: j['scope'] as String, kind: j['kind'] as String,
  title: j['title'] as String?, text: j['text'] as String,
  sources: (j['sources'] as List).map((s) => MemSource.fromJson(object(s))).toList(),
  importance: j['importance'] as int, pinned: j['pinned'] as bool,
  supersedes: j['supersedes'] as String?, status: j['status'] as String,
  createdAt: time(j, 'createdAt'), origin: j['origin'] as String,
  attachments: [for (final raw in (j['attachments'] as List? ?? const [])) MemAttachment.fromJson(object(raw))],
);

Episode decodeEpisode(Json j) => Episode(
  id: j['id'] as String, chatId: j['chatId'] as String, fromMsgId: j['fromMsgId'] as String,
  toMsgId: j['toMsgId'] as String, text: j['text'] as String,
  createdAt: time(j, 'createdAt'), model: j['model'] as String? ?? '', legacy: j['legacy'] as bool? ?? false,
);

MemoryBranch decodeBranch(Json j) => MemoryBranch(
  id: j['id'] as String, name: j['name'] as String, summary: j['summary'] as String? ?? '',
  text: j['text'] as String? ?? '', pinned: j['pinned'] as bool? ?? false, order: j['order'] as int? ?? 0,
  archived: j['archived'] as bool? ?? false,
  history: [
    for (final raw in (j['history'] as List? ?? const []))
      MemoryBranchVersion(name: object(raw)['name'] as String? ?? '', summary: object(raw)['summary'] as String? ?? '',
        text: object(raw)['text'] as String? ?? '', at: time(object(raw), 'at'), origin: object(raw)['origin'] as String? ?? ''),
  ],
);

Profile decodeProfile(Json j) => Profile(
  scope: j['scope'] as String,
  text: j['text'] as String?,
  branches: j['branches'] is List ? [for (final raw in j['branches'] as List) decodeBranch(object(raw))] : null,
  version: j['version'] as int,
  updatedAt: time(j, 'updatedAt'), origin: j['origin'] as String,
);

Library decodeLibrary(Json j) => Library(
  id: j['id'] as String, name: j['name'] as String, createdAt: time(j, 'createdAt'),
  characterIds: strings(j['characterIds']), isDefault: j['isDefault'] as bool? ?? false,
);

MemoryHit decodeHit(Json j) => MemoryHit(
  layer: j['layer'] as String, id: j['id'] as String, scope: j['scope'] as String, text: j['text'] as String,
  score: (j['score'] as num).toDouble(), title: j['title'] as String?,
  chatId: j['chatId'] as String?, msgId: j['msgId'] as String?,
);

MemoryQuery decodeQuery(Json j) => MemoryQuery(
  text: j['text'] as String, scopes: strings(j['scopes']).toSet(),
  layers: j['layers'] == null ? const {'profile', 'record', 'episode', 'message'} : strings(j['layers']).toSet(),
  kinds: j['kinds'] == null ? null : strings(j['kinds']).toSet(),
  limit: j['limit'] as int? ?? 12, includeArchived: j['includeArchived'] as bool? ?? false,
  chatId: j['chatId'] as String?,
);

ContextPlan decodePlan(Json j) => ContextPlan(
  degradedReason: j['degradedReason'] as String?,
  rawFrom: j['rawFrom'] as String, episodeIds: strings(j['episodeIds']), hitIds: strings(j['hitIds']),
  profileScopes: strings(j['profileScopes']), notes: strings(j['notes']), branchIds: strings(j['branchIds']),
);

bool validScope(String scope) =>
    scope == MemScope.user ||
    (const {'chat', 'character', 'library'}.contains(MemScope.kindOf(scope)) &&
        (MemScope.idOf(scope)?.trim().isNotEmpty ?? false));


/// 操作卡回执与记忆修改同时持久化。
/// 旧数据迁移 / 旧备份导入要用的口子：内置 sqlite 存储（直接用或住在后台 isolate 里）都实现它。
abstract interface class LegacyMemoryImport {
  bool get legacyImported;
  FutureOr<Json?> metadata(String id);
  FutureOr<void> importLegacy(Map<String, Map<String, Json>> tables, {required bool firstRun});
}

abstract interface class MemoryActionJournal {
  Future<CommitResult> commitAction(String id, List<MemoryOp> ops, {Library? library,
    String? archiveLibraryId, String? chatId, List<String>? libraryIds});
  Future<bool> undoAction(String id);
}
