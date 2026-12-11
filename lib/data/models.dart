import '../core/settings.dart';
import '../llm/model_source.dart';
import '../llm/request_usage.dart';
import '../llm/web_search.dart';

/// 回答的一个版本（重新回答会多出一个版本，左右切换）。
class MsgVersion {
  MsgVersion({
    this.content = '',
    this.reasoning = '',
    this.thinkMs,
    this.serverToolCalls,
    this.annotations,
    this.rawToolReply,
    this.pluginSources,
    List<Map<String, dynamic>>? actions,
    this.agentCardsManaged = false,
    List<RequestUsage>? usage,
  }) : actions = actions ?? [],
       usage = usage ?? [];
  String content;
  String reasoning;
  int? thinkMs;
  List<dynamic>? serverToolCalls;
  List<dynamic>? annotations;
  String? rawToolReply;

  /// 插件交回来的参考网页（形状同原生联网的 call：type/status/sources），只用来展示，不回传模型。
  List<dynamic>? pluginSources;

  /// 插件正在做什么（deeply.ui.progress / 调工具），不保存。
  String? pluginProgress;
  WebSearchProgress? webSearchProgress;
  final List<Map<String, dynamic>> actions;
  bool agentCardsManaged;
  final List<RequestUsage> usage;

  Map<String, dynamic> toJson() => {
    'content': content,
    if (reasoning.isNotEmpty) 'reasoning': reasoning,
    if (thinkMs != null) 'thinkMs': thinkMs,
    'server_tool_calls': ?serverToolCalls,
    'annotations': ?annotations,
    'rawToolReply': ?rawToolReply,
    'pluginSources': ?pluginSources,
    if (actions.isNotEmpty) 'actions': actions,
    if (agentCardsManaged) 'agentCardsManaged': true,
    if (usage.isNotEmpty) 'usage': [for (final item in usage) item.toJson()],
  };
  factory MsgVersion.fromJson(Map<String, dynamic> j) => MsgVersion(
    content: j['content'] as String? ?? '',
    reasoning: j['reasoning'] as String? ?? '',
    thinkMs: j['thinkMs'] as int?,
    serverToolCalls: j['server_tool_calls'] as List?,
    annotations: j['annotations'] as List?,
    rawToolReply: j['rawToolReply'] as String?,
    pluginSources: j['pluginSources'] as List?,
    agentCardsManaged: j['agentCardsManaged'] == true,
    usage: [
      for (final item in j['usage'] as List? ?? const [])
        if (item is Map && item['input'] is int) RequestUsage.fromJson(Map<String, dynamic>.from(item)),
    ],
    actions: [
      for (final item in j['actions'] as List? ?? const [])
        if (item is Map) Map<String, dynamic>.from(item),
    ],
  );
}

/// 用户发的文件：在手机上就把文字取出来，发给模型的是文字。
class Attachment {
  const Attachment({required this.name, required this.text, this.truncated = false});
  final String name;
  final String text;
  final bool truncated; // 太长只留了前面一部分

  Map<String, dynamic> toJson() => {'name': name, 'text': text, if (truncated) 'truncated': true};
  factory Attachment.fromJson(Map<String, dynamic> j) =>
      Attachment(name: '${j['name'] ?? '文件'}', text: '${j['text'] ?? ''}', truncated: j['truncated'] == true);
}

/// 一条消息。助手消息可能带思考过程，也可能有多个版本。
class Msg {
  Msg({
    required this.id,
    required this.role,
    String content = '',
    String reasoning = '',
    int? thinkMs,
    List<dynamic>? serverToolCalls,
    List<dynamic>? annotations,
    String? rawToolReply,
    List<MsgVersion>? versions,
    this.cur = 0,
    this.error,
    this.errorHint,
    this.canRecharge = false,
    DateTime? at,
    List<String>? images,
    List<Attachment>? files,
  }) : images = images ?? [],
       files = files ?? [],
       versions =
           versions ??
           [
             MsgVersion(
               content: content,
               reasoning: reasoning,
               thinkMs: thinkMs,
               serverToolCalls: serverToolCalls,
               annotations: annotations,
               rawToolReply: rawToolReply,
             ),
           ],
       at = at ?? DateTime.now();

  final String id;
  final String role; // user / assistant
  final List<MsgVersion> versions;
  final List<String> images; // 用户发的图片（本地路径）
  final List<Attachment> files; // 用户发的文件（取出的文字）

  /// 发给模型的内容：文件正文放在前面，用户的话放在后面。
  String get promptContent {
    if (files.isEmpty) return content.isEmpty && images.isNotEmpty ? '（图片）' : content;
    final b = StringBuffer();
    for (final f in files) {
      b.writeln('【文件：${f.name}${f.truncated ? '（太长，只附了前面一部分）' : ''}】');
      b.writeln(f.text);
      b.writeln('【文件结束】');
      b.writeln();
    }
    b.write(content.isEmpty ? '请先读一下上面的文件，告诉我它讲了什么。' : content);
    return b.toString();
  }

  LlmMessage toPromptMessage() => LlmMessage(role, v.rawToolReply ?? promptContent, serverToolCalls: serverToolCalls);

  int cur;
  String? error;
  String? errorHint;
  bool canRecharge;
  final DateTime at;

  MsgVersion get v => versions[cur.clamp(0, versions.length - 1)];
  List<RequestUsage> get usage => v.usage;
  String get content => v.content;
  set content(String x) => v.content = x;
  String get reasoning => v.reasoning;
  set reasoning(String x) => v.reasoning = x;
  int? get thinkMs => v.thinkMs;
  set thinkMs(int? x) => v.thinkMs = x;
  List<dynamic>? get serverToolCalls => v.serverToolCalls;
  List<dynamic>? get annotations => v.annotations;

  /// 开一个新的空版本并切过去（重新回答用）。
  void newVersion() {
    versions.add(MsgVersion());
    cur = versions.length - 1;
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'role': role,
    ...v.toJson(),
    if (versions.length > 1) 'versions': versions.map((x) => x.toJson()).toList(),
    if (versions.length > 1) 'cur': cur,
    if (error != null) 'error': error,
    if (errorHint != null) 'errorHint': errorHint,
    if (canRecharge) 'canRecharge': true,
    'at': at.millisecondsSinceEpoch,
    if (images.isNotEmpty) 'images': images,
    if (files.isNotEmpty) 'files': [for (final f in files) f.toJson()],
  };

  factory Msg.fromJson(Map<String, dynamic> j) {
    final vs = (j['versions'] as List?)?.map((x) => MsgVersion.fromJson((x as Map).cast<String, dynamic>())).toList();
    return Msg(
      id: j['id'] as String,
      role: j['role'] as String,
      content: j['content'] as String? ?? '',
      reasoning: j['reasoning'] as String? ?? '',
      thinkMs: j['thinkMs'] as int?,
      serverToolCalls: j['server_tool_calls'] as List?,
      annotations: j['annotations'] as List?,
      rawToolReply: j['rawToolReply'] as String?,
      versions: (vs == null || vs.isEmpty) ? [MsgVersion.fromJson(j)] : vs,
      cur: j['cur'] as int? ?? 0,
      error: j['error'] as String?,
      errorHint: j['errorHint'] as String?,
      canRecharge: j['canRecharge'] == true || j['error'] == '余额不足',
      at: DateTime.fromMillisecondsSinceEpoch(j['at'] as int? ?? 0),
      images: ((j['images'] as List?) ?? const []).cast<String>().toList(),
      files: [
        for (final f in (j['files'] as List?) ?? const [])
          if (f is Map) Attachment.fromJson(f.cast<String, dynamic>()),
      ],
    );
  }
}

/// 一段对话。mode：ask 问问 / rp 角色扮演 / companion 陪聊。
class Chat {
  Chat({
    required this.id,
    this.title = '',
    this.mode = 'ask',
    this.model = defaultModel,
    this.think = ThinkLevel.high,
    this.characterId,
    this.personaId,
    List<Msg>? messages,
    DateTime? updated,
    this.mood,
    this.skillId,
    this.alias,
    this.folder,
    this.useGlobalMemory,
    this.legacyMemory = const {},
    this.promptTokens = 0,
    this.cachedTokens = 0,
  }) : messages = messages ?? [],
       updated = updated ?? DateTime.now();

  final String id;
  String title;
  final String mode;
  String model; // 这段对话用的模型（DeepSeek 的真实模型名）
  ThinkLevel think;
  final String? characterId; // 角色扮演 / 陪聊的角色
  String? personaId; // 「我的人设」，空 = 不带
  /// 旧聊天文件的数据，供迁移及迁移前保存。
  final Map<String, Object?> legacyMemory;
  bool? useGlobalMemory;
  int promptTokens, cachedTokens;
  bool get includesGlobalMemory => useGlobalMemory ?? (mode != 'rp');
  final List<Msg> messages;
  DateTime updated;
  String? mood; // 角色扮演：角色此刻的心情（来自回复开头的【心情：X】）
  final String? skillId; // 用技能开的「问问」：技能包 id
  String? alias; // 用户在侧边栏改的名字，优先于标题和角色名
  String? folder; // 所在合集的名字，空 = 不在合集里

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'mode': mode,
    'model': model,
    'think': think.name,
    if (characterId != null) 'characterId': characterId,
    if (personaId != null) 'personaId': personaId,
    ...legacyMemory,
    'useGlobalMemory': ?useGlobalMemory,
    if (promptTokens > 0) 'promptTokens': promptTokens,
    if (promptTokens > 0) 'cachedTokens': cachedTokens,
    'updated': updated.millisecondsSinceEpoch,
    'mood': ?mood,
    'skillId': ?skillId,
    'alias': ?alias,
    'folder': ?folder,
    'messages': messages.map((m) => m.toJson()).toList(),
  };

  factory Chat.fromJson(Map<String, dynamic> j) => Chat(
    id: j['id'] as String,
    title: j['title'] as String? ?? '',
    mode: j['mode'] as String? ?? 'ask',
    // 旧版存的是档位（fast/deep），换算成真实模型名
    model: j['model'] as String? ?? (j['tier'] == 'deep' ? 'deepseek-reasoner' : defaultModel),
    think: ThinkLevel.values.firstWhere((v) => v.name == j['think'], orElse: () => ThinkLevel.high),
    characterId: j['characterId'] as String?,
    personaId: j['personaId'] as String?,
    legacyMemory: {
      for (final key in const ['memory', 'summary', 'summaryUpTo', 'summaryHistory',
        'kbIds', 'kbAutoSync', 'kbSyncedThrough', 'kbFollowFrom', 'rememberedThrough'])
        if (j.containsKey(key)) key: j[key],
    },
    useGlobalMemory: j['useGlobalMemory'] as bool?,
    promptTokens: j['promptTokens'] as int? ?? 0,
    cachedTokens: j['cachedTokens'] as int? ?? 0,
    updated: DateTime.fromMillisecondsSinceEpoch(j['updated'] as int? ?? 0),
    mood: j['mood'] as String?,
    skillId: j['skillId'] as String?,
    alias: j['alias'] as String?,
    folder: j['folder'] as String?,
    messages: ((j['messages'] as List?) ?? const [])
        .map((m) => Msg.fromJson((m as Map).cast<String, dynamic>()))
        .toList(),
  );
}

var _lastId = 0;

String newId() {
  final now = DateTime.now().microsecondsSinceEpoch;
  // 连续创建时，系统时钟可能两次返回同一个值。
  _lastId = now > _lastId ? now : _lastId + 1;
  return _lastId.toRadixString(36);
}
