// 插件接口 v2 · 内核契约（主控定死，助手只实现不改签名）。说明见 docs/插件接口v2.md。
import 'dart:async';

import 'package:flutter/widgets.dart';

import '../llm/model_source.dart';

export 'memory_api.dart';

/// 撤销一项注册。插件停用 / 卸载时内核替它把所有 Disposer 调一遍。
typedef Disposer = void Function();

// ───────────── 能力 ─────────────

abstract final class CapKey {
  static const llmProviders = 'llm.providers'; // 列表 LlmProvider
  static const promptSegments = 'prompt.segments'; // 列表 SegmentProducer
  // 记忆接口 v1 起，记忆与知识库的真正能力是 MemCap.*（memory_api.dart）。
  // 下面两个是兼容门面：由 builtin.memory.compat 基于 MemCap 实现，api:2 插件照旧可用；api:3 废弃。
  static const memory = 'memory'; // 单个 MemoryService（兼容门面）
  static const knowledge = 'knowledge'; // 单个 KnowledgeService（兼容门面）
  static const web = 'web'; // 单个 WebService
  static const renderMessage = 'render.message'; // 列表 MessageRenderer
  static const tools = 'tools'; // 列表 ToolSpec
  static const toolRunners = 'tools.runners'; // 列表 BuiltinTool：内置模块自己执行的工具（JS 插件的工具走插件宿主）
  static const appearanceTokens = 'appearance.tokens'; // 单个 Map<String, Object?>
  static const appearanceComponents = 'appearance.components'; // 单个 StyleRegistry
  static const chatViewportFollow = 'chat.viewport.follow'; // 单个 ChatViewportFollow
}

/// 内置模块提供的模型工具：同时往 [CapKey.tools] 登记 [schema]，往 [CapKey.toolRunners] 登记自己，
/// 对话里模型调到 [name] 时由宿主交给 [run]。返回值是给模型看的结果（字符串或可转 JSON 的值）。
class BuiltinTool {
  const BuiltinTool(this.schema, this.run);
  final Map<String, dynamic> schema;
  final Future<Object?> Function(Map<String, Object?> args, String chatId) run;
  String get name => '${(schema['function'] as Map)['name']}';
}

/// 消息列表可视区的底边变了（键盘弹起 / 收起、输入框变高变矮）时，列表怎么挪。
/// 没有提供者时列表原地不动——这时原本看得见的最后几行会被键盘和输入框挡住。
abstract class ChatViewportFollow {
  /// [pixels] 现在的滚动位置；[shift] 可视区底边往上挪了多少像素（收起键盘时为负）。
  /// 返回新的滚动位置（宿主负责夹在可滚范围内），返回 null 表示不动。每帧都会调，跟着键盘动画走。
  double? follow({required double pixels, required double shift});
}

abstract class Capabilities {
  /// 单个型能力：同 key 多个提供者，priority 最高的生效；被撤销后自动退回下一个。
  Disposer provide<T extends Object>(String key, T impl, {required String owner, int priority = 0});

  /// 当前生效的实现；没有返回 null。
  T? get<T extends Object>(String key);

  /// 列表型能力：追加一项。
  Disposer contribute<T extends Object>(String key, T item, {required String owner, int order = 0});

  /// 列表型能力的全部项（按 order 排好，已停用插件的不在内）。
  List<T> all<T extends Object>(String key);

  /// 能力变化时通知（界面据此刷新）。
  Listenable get changes;
}

// ───────────── 事件 ─────────────

enum EventMode { emit, intercept, serial, parallel }

abstract final class Ev {
  static const appReady = 'app.ready';
  static const chatOpened = 'chat.opened';
  static const chatCreated = 'chat.created';
  static const chatDeleted = 'chat.deleted';
  static const messageAdded = 'message.added';
  static const messageDeleted = 'message.deleted';
  static const characterSwitched = 'character.switched';
  static const settingsChanged = 'settings.changed';
  static const sendBefore = 'send.before';
  static const requestBuild = 'request.build';
  static const requestSend = 'request.send';
  static const streamChunk = 'stream.chunk';
  static const toolsBefore = 'tools.before';
  static const toolsAfter = 'tools.after';
  static const turnContinue = 'turn.continue';
  static const replyFinalize = 'reply.finalize';
  static const replyDone = 'reply.done';
  static const memoryExtract = 'memory.extract';
  static const uiAction = 'ui.action';
  static const petting = 'pet.petting';

  /// 事件 → 分发方式（定死）。
  static const modes = <String, EventMode>{
    appReady: EventMode.emit,
    chatOpened: EventMode.emit,
    chatCreated: EventMode.emit,
    chatDeleted: EventMode.emit,
    messageAdded: EventMode.emit,
    messageDeleted: EventMode.emit,
    characterSwitched: EventMode.emit,
    settingsChanged: EventMode.emit,
    sendBefore: EventMode.intercept,
    requestBuild: EventMode.intercept,
    requestSend: EventMode.intercept,
    streamChunk: EventMode.intercept,
    toolsBefore: EventMode.intercept,
    toolsAfter: EventMode.intercept,
    turnContinue: EventMode.serial,
    replyFinalize: EventMode.intercept,
    replyDone: EventMode.emit,
    memoryExtract: EventMode.intercept,
    uiAction: EventMode.emit,
    petting: EventMode.emit,
  };
}

/// 拦截结果：value 是（可能改写过的）载荷；stopped 表示后面的监听者不再执行。
class Intercepted<T> {
  const Intercepted(this.value, {this.stopped = false});
  final T value;
  final bool stopped;
}

typedef EventHandler = FutureOr<Object?> Function(Object? payload);

abstract class EventBus {
  /// handler 返回值：emit 忽略；intercept 返回新载荷 / null（不改）/ [Intercepted]（stopped=true 截断）；serial/parallel 收集。
  Disposer on(String event, EventHandler handler, {required String owner, int priority = 0});

  void emit(String event, Object? payload);
  Future<Intercepted<T>> intercept<T>(String event, T payload);
  Future<List<Object?>> serial(String event, Object? payload);
  Future<List<Object?>> parallel(String event, Object? payload);

  /// 有没有人订阅（stream.chunk 没人订阅时零开销）。
  bool hasListeners(String event);
}

// ───────────── 请求草稿 ─────────────

class Segment {
  Segment({required this.id, required this.owner, this.text, this.builtin = false});
  final String id;
  final String owner;

  /// 内置片段对 JS 插件不导出 text（vault 里的提示词是产品资产）。
  String? text;
  final bool builtin;
}

class SegmentContext {
  const SegmentContext({required this.chatId, required this.mode, this.characterId, required this.userText, required this.end});
  final String chatId;
  final String mode;
  final String? characterId;
  final String userText;
  final int end; // 这一轮用到第几条消息（不含）
}

/// 片段生产者：where = system / supplement。
class SegmentProducer {
  const SegmentProducer({required this.id, required this.owner, required this.produce, this.where = 'system', this.order = 0});
  final String id;
  final String owner;
  final String where;
  final int order;
  final FutureOr<List<Segment>> Function(SegmentContext ctx) produce;
}

class RequestDraft {
  RequestDraft({
    required this.chatId,
    required this.mode,
    this.characterId,
    required this.provider,
    required this.model,
    Map<String, Object?>? params,
    List<Segment>? segments,
    List<LlmMessage>? messages,
    List<Segment>? supplements,
    List<Map<String, dynamic>>? tools,
    this.nativeWeb = false,
  }) : params = params ?? {},
       segments = segments ?? [],
       messages = messages ?? [],
       supplements = supplements ?? [],
       tools = tools ?? [];

  final String chatId;
  final String mode;
  final String? characterId;
  String provider;
  String model;
  final Map<String, Object?> params;
  final List<Segment> segments;
  final List<LlmMessage> messages;
  final List<Segment> supplements;
  final List<Map<String, dynamic>> tools;
  bool nativeWeb;
}

// ───────────── 能力接口 ─────────────

abstract class LlmProvider {
  String get id;
  String get name;
  String get owner;
  Future<List<String>> models();
  Stream<LlmChunk> chat(RequestDraft request, {required List<LlmMessage> messages, required CancelToken cancel});
}

class MemoryItem {
  const MemoryItem({required this.id, required this.text, this.scope = 'global', this.characterId});
  final String id;
  final String text;
  final String scope; // global / character / aboutMe
  final String? characterId;
}

abstract class MemoryService {
  Future<List<MemoryItem>> recall(SegmentContext ctx);
  Future<void> extract({required String chatId, required String userText, required String reply});
  Future<List<MemoryItem>> list({String? characterId});
  Future<void> remove(String id);
}

class KnowledgeHit {
  const KnowledgeHit({required this.baseId, required this.title, required this.text});
  final String baseId;
  final String title;
  final String text;
}

abstract class KnowledgeService {
  Future<List<KnowledgeHit>> search(String query, {List<String> baseIds = const []});
  Future<List<({String id, String name})>> bases();
}

class WebHit {
  const WebHit({required this.url, required this.title, this.snippet = '', this.site = ''});
  final String url;
  final String title;
  final String snippet;
  final String site;
}

abstract class WebService {
  Future<List<WebHit>> search(String query);
}

/// 消息渲染：lang 匹配代码块语言，matchMessage 匹配整条消息。返回 Widget（内置）或 UiNode（JS）。
class MessageRenderer {
  const MessageRenderer({required this.owner, this.lang, this.matchMessage, required this.build, this.order = 0});
  final String owner;
  final String? lang;
  final bool Function(String text)? matchMessage;
  final int order;
  final Widget Function(BuildContext context, RenderRequest req) build;
}

class RenderRequest {
  const RenderRequest({required this.text, this.lang, required this.chatId, required this.messageId});
  final String text;
  final String? lang;
  final String chatId;
  final String messageId;
}

// ───────────── 界面插槽 ─────────────

abstract final class SlotId {
  static const homeHeader = 'home.header';
  static const homeCards = 'home.cards';
  static const drawerTop = 'drawer.top';
  static const drawerBottom = 'drawer.bottom';
  static const chatHeaderActions = 'chat.header.actions';
  static const chatBanner = 'chat.banner';
  static const messageHeader = 'message.header';
  static const messageFooter = 'message.footer';
  static const messageActions = 'message.actions';
  static const composerToolbar = 'composer.toolbar';
  static const composerPlus = 'composer.plus';
  static const settingsSections = 'settings.sections';
  static const characterPanel = 'character.panel';
  static const overlay = 'overlay';
  static const all = [
    homeHeader, homeCards, drawerTop, drawerBottom, chatHeaderActions, chatBanner, messageHeader, messageFooter,
    messageActions, composerToolbar, composerPlus, settingsSections, characterPanel, overlay,
  ];
}

/// 菜单型插槽（message.actions / composer.plus）的一项。
class SlotMenuItem {
  const SlotMenuItem({required this.label, this.sub = '', this.icon, required this.onTap});
  final String label;
  final String sub;
  final Widget? icon;
  final FutureOr<void> Function(BuildContext context) onTap;
}

/// 插槽贡献：普通插槽用 build，菜单型插槽用 menuItems。ctx 见契约 §5.1。
class SlotContribution {
  const SlotContribution({required this.id, required this.owner, this.order = 0, this.build, this.menuItems});
  final String id;
  final String owner;
  final int order;
  final Widget? Function(BuildContext context, Map<String, Object?> ctx)? build;
  final FutureOr<List<SlotMenuItem>> Function(Map<String, Object?> ctx)? menuItems;
}

abstract class Slots {
  Disposer contribute(String slot, SlotContribution c);
  List<SlotContribution> of(String slot);
  Listenable get changes;
}

/// 外观：组件样式表。组件名见契约 §6。
abstract class StyleRegistry {
  Map<String, Object?>? styleOf(String component);
  Disposer setStyle(String component, Map<String, Object?> style, {required String owner});
  Listenable get changes;
}

// ───────────── 插件 ─────────────

/// 内置插件（Dart）。JS 插件由宿主包成同一个接口。
abstract class KernelPlugin {
  String get id; // 内置以 builtin. 开头
  String get name;
  String get description;

  /// 注册能力、事件、插槽。返回的 Disposer 和通过 k 注册的一切在停用时撤销。
  FutureOr<void> apply(Kernel k);
}

abstract class Kernel {
  Capabilities get caps;
  EventBus get events;
  Slots get slots;
  StyleRegistry get styles;

  /// 当前正在 apply 的插件 id（注册时自动作为 owner）。
  String get owner;

  /// 关掉 / 打开一个插件（内置和 JS 都行），撤销或重新 apply。
  Future<void> setEnabled(String pluginId, bool enabled);
  bool isEnabled(String pluginId);

  /// 全部插件（内置在前），给「扩展 › 插件」列表用。
  List<PluginInfo> get plugins;
  Listenable get pluginsChanged;
}

class PluginInfo {
  const PluginInfo({required this.id, required this.name, this.description = '', required this.builtin, required this.enabled, this.version, this.order});
  final String id;
  final String name;
  final String description;
  final bool builtin;
  final bool enabled;
  final String? version;
  final int? order;
}
