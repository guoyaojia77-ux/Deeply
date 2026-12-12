import 'dart:async';
import 'dart:convert';

import '../../core/shield_vault.dart';
import '../../kernel/memory_api.dart';
import '../../llm/deepseek_source.dart';
import '../../llm/model_source.dart';
import '../../llm/request_usage.dart';
import 'codec.dart';

final consolidateScopesContext = Object();
final consolidateSiteContext = Object();
final consolidateMaintenanceContext = Object();

Set<String> requestScopes(ConsolidateRequest request, [Set<String>? allowed]) => {
  MemScope.chat(request.chatId),
  if (request.characterId case final String id) MemScope.character(id),
  if (request.mode != 'rp' && (allowed == null || allowed.contains(MemScope.user))) MemScope.user,
  if (request.mode != 'rp')
    for (final scope in allowed ?? request.related.map((record) => record.scope).toSet())
      if (MemScope.kindOf(scope) == 'library' && validScope(scope)) scope,
};

/// 档案（L3）只落这三类作用域：user、当前角色、本对话召回范围内的知识库。
bool _profileScopeAllowed(String scope, ConsolidateRequest request) =>
    scope == MemScope.user ||
    scope == MemScope.character(request.characterId ?? '') ||
    MemScope.kindOf(scope) == 'library';

final _sensitive = RegExp(
  r'(?<!\d)(?:1[3-9]\d{9}|\d{17}[\dXx]|\d{16,19})(?!\d)|\b(?:sk-|AIza|gh[pousr]_|xox[baprs]-)[A-Za-z0-9_-]{8,}',
);

bool validMemoryText(String text, {int? maxLength}) =>
    text.trim().isNotEmpty && (maxLength == null || text.runes.length <= maxLength) && !_sensitive.hasMatch(text);

String? _firstObject(String output) {
  final start = output.indexOf('{');
  if (start < 0) return null;
  final buffer = StringBuffer();
  var depth = 0;
  var quoted = false;
  var escaped = false;
  for (var i = start; i < output.length; i++) {
    final ch = output[i];
    if (quoted) {
      buffer.write(ch);
      if (escaped) {
        escaped = false;
      } else if (ch == '\\') {
        escaped = true;
      } else if (ch == '"') {
        quoted = false;
      }
      continue;
    }
    if (ch == ',') {
      var next = i + 1;
      while (next < output.length && output[next].trim().isEmpty) {
        next++;
      }
      if (next < output.length && (output[next] == ']' || output[next] == '}')) continue;
    }
    buffer.write(ch);
    if (ch == '"') quoted = true;
    if (ch == '{') depth++;
    if (ch == '}' && --depth == 0) return buffer.toString();
  }
  return null;
}

MemoryOp decodeOp(Json j, {String? chatId}) {
  List<MemSource> sources() =>
      j['sources'] is List
          ? (j['sources'] as List).map((s) => MemSource.fromJson(object(s))).toList()
          : [if (chatId != null && j['msgs'] != null) MemSource(chatId: chatId, msgIds: strings(j['msgs']))];
  return switch (j['op']) {
    'add' => AddOp(scope: j['scope'] as String, kind: j['kind'] as String, text: j['text'] as String,
      title: j['title'] as String?, importance: j['importance'] as int? ?? 1, sources: sources(),
      attachments: [
        for (final raw in (j['attachments'] as List? ?? const []))
          MemAttachment.fromJson(object(raw)),
      ]),
    'update' => UpdateOp(target: j['target'] as String, text: j['text'] as String?, title: j['title'] as String?,
      kind: j['kind'] as String?, importance: j['importance'] as int?, pinned: j['pinned'] as bool?, sources: sources(),
      attachments: j['attachments'] is List
          ? [for (final raw in j['attachments'] as List) MemAttachment.fromJson(object(raw))]
          : null),
    'merge' => MergeOp(targets: strings(j['targets']), text: j['text'] as String, kind: j['kind'] as String, title: j['title'] as String?),
    'archive' => ArchiveOp(target: j['target'] as String, reason: j['reason'] as String? ?? ''),
    'profile' => ProfileOp(scope: j['scope'] as String, text: j['text'] as String, basedOnVersion: j['basedOnVersion'] as int),
    'branch' => BranchOp(scope: j['scope'] as String, action: j['action'] as String,
      branch: j['branch'] as String?, name: j['name'] as String?, summary: j['summary'] as String?,
      text: j['text'] as String?, pinned: j['pinned'] as bool?, order: j['order'] as int?,
      basedOnVersion: j['basedOnVersion'] as int? ?? 0),
    'episode' => EpisodeOp(chatId: j['chatId'] as String, fromMsgId: j['fromMsgId'] as String,
      toMsgId: j['toMsgId'] as String, text: j['text'] as String, model: j['model'] as String? ?? ''),
    _ => throw const FormatException('未知记忆操作'),
  };
}

bool validOp(MemoryOp op, ConsolidateRequest request, Set<String> scopes) =>
    rejectionReason(op, request, scopes) == null;

String? rejectionReason(MemoryOp op, ConsolidateRequest request, Set<String> scopes) {
  final related = {for (final record in request.related) record.id: record};
  final messages = request.messages.map((m) => m.id).toSet();

  String? target(String id) {
    final record = related[id];
    if (record == null || record.status != 'active' || record.pinned ||
        (record.kind == MemKind.event && record.sources.any((s) => s.chatId != request.chatId))) {
      return 'target_unknown';
    }
    return scopes.contains(record.scope) ? null : 'scope_denied';
  }

  String? text(String? value, {int? maxLength}) {
    if (value == null) return null;
    if (value.trim().isEmpty) return 'op_invalid';
    if (_sensitive.hasMatch(value)) return 'privacy';
    if (maxLength != null && value.runes.length > maxLength) return 'text_too_long';
    return null;
  }

  String? card(String? kind, String? body, String? title, int? importance, List<MemSource> sources) {
    if (kind != null && !MemKind.all.contains(kind)) return 'kind_invalid';
    if (importance != null && (importance < 0 || importance > 3)) return 'op_invalid';
    if (sources.any((source) => source.chatId != request.chatId || !messages.containsAll(source.msgIds))) {
      return 'source_invalid';
    }
    return text(body, maxLength: 400) ?? text(title, maxLength: 400);
  }

  String? library(String scope, String kind, String? title) =>
      MemScope.kindOf(scope) == 'library' && (kind != MemKind.setting || title?.trim().isNotEmpty != true)
          ? 'op_invalid' : null;

  switch (op) {
    case AddOp():
      if (!scopes.contains(op.scope)) return 'scope_denied';
      // 附图只能由宿主 / 用户挂（图片本体在本地），整理器不许自己编附件 id。
      if (op.attachments.isNotEmpty) return 'op_invalid';
      return card(op.kind, op.text, op.title, op.importance, op.sources) ?? library(op.scope, op.kind, op.title);
    case UpdateOp():
      if (op.pinned != null) return 'op_invalid';
      if (op.attachments != null) return 'op_invalid';
      final problem = target(op.target);
      if (problem != null) return problem;
      final old = related[op.target]!;
      return card(op.kind, op.text, op.title, op.importance, op.sources) ??
          library(old.scope, op.kind ?? old.kind, op.title ?? old.title);
    case MergeOp():
      if (op.targets.length < 2 || op.targets.toSet().length != op.targets.length) return 'op_invalid';
      for (final id in op.targets) {
        if (target(id) case final String reason) return reason;
      }
      if (op.targets.map((id) => related[id]!.scope).toSet().length != 1) return 'merge_scope';
      final old = related[op.targets.first]!;
      return card(op.kind, op.text, op.title, null, const []) ?? library(old.scope, op.kind, op.title ?? old.title);
    case ArchiveOp():
      return target(op.target);
    case ProfileOp():
      if (!scopes.contains(op.scope) || !_profileScopeAllowed(op.scope, request)) return 'scope_denied';
      if ((request.profiles.where((p) => p.scope == op.scope).firstOrNull?.version ?? 0) != op.basedOnVersion) {
        return 'profile_version';
      }
      return text(op.text);
    case BranchOp():
      if (!_profileScopeAllowed(op.scope, request) || !scopes.contains(op.scope)) return 'scope_denied';
      if (!const {'add', 'edit', 'rename', 'archive'}.contains(op.action)) return 'op_invalid';
      // 常驻分支由人来定，整理器只能写正文（否则每轮预算会被偷偷涨上去）。
      if (op.pinned != null) return 'op_invalid';
      final profile = request.profiles.where((p) => p.scope == op.scope).firstOrNull;
      if ((profile?.version ?? 0) != op.basedOnVersion) return 'profile_version';
      final branches = profile?.branches ?? const <MemoryBranch>[];
      final ref = (op.branch ?? '').trim();
      MemoryBranch? lookup() {
        for (final branch in branches) {
          if (!branch.archived && ref.isNotEmpty && (branch.id == ref || branch.name == ref)) return branch;
        }
        return null;
      }
      final found = lookup();
      if (op.action == 'add') {
        final name = (op.name ?? ref).trim();
        if (name.isEmpty || name.runes.length > 24) return 'op_invalid';
        if (branches.any((branch) => !branch.archived && (branch.name == name || (ref.isNotEmpty && branch.id == ref)))) {
          return 'op_invalid';
        }
        final problem = text(op.text, maxLength: 4000) ?? text(op.summary, maxLength: 120);
        if (problem != null) return problem;
        return null;
      }
      if (found == null) return 'target_unknown';
      if (op.action == 'archive') {
        if (found.pinned || found.id == MemoryBranch.overviewId) return 'op_invalid';
        return null;
      }
      if (op.action == 'rename') {
        final name = (op.name ?? '').trim();
        if (name.isEmpty || name.runes.length > 24) return 'op_invalid';
        if (branches.any((branch) => branch.id != found.id && !branch.archived && branch.name == name)) return 'op_invalid';
        return null;
      }
      final problem = text(op.text, maxLength: 4000) ?? text(op.summary, maxLength: 120) ?? text(op.name, maxLength: 24);
      if (problem != null) return problem;
      if ((op.name ?? '').trim().isNotEmpty &&
          branches.any((branch) => branch.id != found.id && !branch.archived && branch.name == op.name!.trim())) {
        return 'op_invalid';
      }
      return null;
    case EpisodeOp():
      if (request.messages.isEmpty || op.chatId != request.chatId ||
          op.fromMsgId != request.messages.first.id || op.toMsgId != request.messages.last.id) {
        return 'episode_range';
      }
      return text(op.text);
  }
}

/// Validate decoded operations and preserve the submitted JSON for each rejection.
ConsolidateResult validateOperations(Iterable<Object?> rows, ConsolidateRequest request, Set<String> scopes) {
  final ops = <MemoryOp>[];
  final rejected = <({Json op, String reason})>[];
  for (final raw in rows) {
    final rawOp = raw is Map ? object(raw) : <String, Object?>{'value': raw};
    try {
      final op = decodeOp(rawOp, chatId: request.chatId);
      final reason = op is EpisodeOp ? 'op_invalid' : rejectionReason(op, request, scopes);
      if (reason == null) {
        ops.add(op);
      } else {
        rejected.add((op: rawOp, reason: reason));
      }
    } on FormatException {
      rejected.add((op: rawOp, reason: 'op_invalid'));
    } on TypeError {
      rejected.add((op: rawOp, reason: 'op_invalid'));
    }
  }
  return ConsolidateResult(ops: ops, rejected: rejected);
}

Json decodeConsolidationObject(String output) {
  final first = _firstObject(output);
  if (first == null) throw const FormatException('找不到完整的整理结果');
  return object(jsonDecode(first));
}

ConsolidateResult parseConsolidation(String output, ConsolidateRequest request, {Set<String>? scopes, String? model}) {
  const failure = ConsolidateResult(ops: [], error: '整理结果缺少有效章节');
  if (request.messages.isEmpty) return failure;
  final allowed = requestScopes(request, scopes);
  try {
    final json = decodeConsolidationObject(output);
    final text = json['episode'];
    if (text is! String || !validMemoryText(text)) return failure;

    final checked = validateOperations(json['ops'] is List ? json['ops'] as List : const [], request, allowed);
    return ConsolidateResult(ops: [
      EpisodeOp(chatId: request.chatId, fromMsgId: request.messages.first.id,
        toMsgId: request.messages.last.id, text: text, model: model ?? request.model),
      ...checked.ops,
    ], rejected: checked.rejected);
  } on FormatException {
    return failure;
  } on TypeError {
    return failure;
  }
}

String backgroundModel(ModelSource source, String current, {List<String> models = const [], bool usesSite = false}) {
  if (usesSite) return models.firstWhere((id) => id.toLowerCase().contains('flash'), orElse: () => current);
  return source is DeepSeekSource ? source.backgroundModel(current, models) : current;
}

class ModelMemoryConsolidator extends MemoryConsolidator {
  ModelMemoryConsolidator({this.prompt = ShieldVault.text});
  final String Function(String key) prompt;

  Future<ConsolidateResult> run(ConsolidateRequest request, {Set<String>? scopes, bool usesSite = false}) async {
    if (request.source.isDemo || request.messages.isEmpty) {
      return const ConsolidateResult(ops: [], error: '当前模型无法整理');
    }
    final allowed = requestScopes(request, scopes);
    final mode = const {'ask', 'rp', 'companion'}.contains(request.mode) ? request.mode : 'ask';
    final system = prompt('mem_consolidate_system');
    final input = prompt('mem_consolidate_input');
    if (system.isEmpty || input.isEmpty) {
      return const ConsolidateResult(ops: [], error: '缺少记忆整理模板');
    }
    var models = <String>[];
    try {
      models = await request.source.listModels().timeout(const Duration(seconds: 6));
    } catch (_) {
      // 模型列表不可用时沿用当前来源和型号。
    }
    final model = backgroundModel(request.source, request.model, models: models, usesSite: usesSite);
    final output = StringBuffer();
    final json = request.toJson();
    String fill(String template, Map<String, String> values) =>
        template.replaceAllMapped(RegExp(r'\{([a-z_]+)\}'), (match) => values[match[1]] ?? match[0]!);
    final messages = [
      LlmMessage('system', fill(system, {'scopes': allowed.join('、'), 'mode_rules': prompt('mem_consolidate_mode_$mode')})),
      LlmMessage('user', fill(input, {
        for (final key in ['profiles', 'related', 'messages']) key: jsonEncode(json[key]),
      }) + _maintenanceInstructions() + (request.reason == 'profile'
          ? '\n${prompt('mem_profile_review').replaceAll('{name}', request.characterId ?? '')}' : '')),
    ];
    final cancel = CancelToken();
    await for (final part in trackUsage(
      request.source.chat(messages, model: model, effort: null, cancel: cancel).timeout(const Duration(seconds: 90)),
      source: request.source, model: model, background: true, onUsage: request.onUsage,
    )) {
      output.write(part.content);
    }
    return parseConsolidation(output.toString(), request, scopes: allowed, model: model);
  }

  String _maintenanceInstructions() {
    final ids = Zone.current[consolidateMaintenanceContext] as Set<String>?;
    if (ids == null || ids.isEmpty) return '';
    return '\n这些旧卡所在的范围已超注入额度：${ids.join('、')}。仅把相似、同范围的旧卡用 merge 合成；保留事实，不能为了省空间而归档。';
  }

  @override
  Future<ConsolidateResult> consolidate(ConsolidateRequest request) => run(request);
}

