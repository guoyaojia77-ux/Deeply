// Deeply 插件 SDK 类型定义（v1 + v2 + 记忆 v1）
//
// 2.3.0 的记忆 v1（2.3.0+40）只做加法：新增四个能力键、memory.changed 的完整载荷、
// 四个拦截事件和 data.memory 的五个方法；既有类型与方法签名不动。
// v1.4（16C）同样只做加法：Profile.branches 分支树、branch 操作、附图和 context 的
// focusText / requestedBranches / branchIds；旧的 text 字段继续保留。
//
// 用法：把本文件放进插件项目，在 main.js 旁边放一份，编辑器里加
//   /// <reference path="./deeply.d.ts" />
// 或 tsconfig 的 "types" / "include" 里带上它。
//
// 约定：
// - 除了标了「同步」的，deeply.* 方法都返回 Promise。
// - 主 JS 跑在 QuickJS 里：没有 fetch / XMLHttpRequest / require / DOM / window；
//   面板页跑在系统 WebView 里，有 DOM，但只有本文档里这些能力（没有 on / tools / commands）。
// - 事件里标 intercept 的，返回「新载荷」= 改写；返回 undefined = 不改；
//   返回 deeply.STOP = 截断，后面的监听者不再执行。
// - 权限写在每个方法的 @requires 里；没声明的权限调用会抛 PermissionDenied。
// - UiNode 的字段约定见文件末尾；这是本 SDK 与示例统一使用的写法，契约若后续定稿以契约为准。

// ───────────────────────── 基础 ─────────────────────────

/** 能 JSON 化的值。插件跨 Isolate 的返回值必须是这个范围。 */
type DeeplyJson =
  | null
  | boolean
  | number
  | string
  | DeeplyJson[]
  | { [key: string]: DeeplyJson };

type DeeplyJsonObject = { [key: string]: DeeplyJson };

/** 撤销一项注册；插件停用 / 卸载时宿主会自动调用。 */
type DeeplyDisposer = () => void;

type DeeplyMaybePromise<T> = T | Promise<T>;

type DeeplyChatMode = 'ask' | 'companion' | 'rp';

interface DeeplyPluginInfo {
  readonly id: string;
  readonly name: string;
  readonly version: string;
}

interface DeeplyAppInfo {
  /** App 版本，例如 "2.1.0"。 */
  readonly version: string;
  /** 宿主支持的插件接口版本；v2 宿主应为 2。 */
  readonly api: number;
  /** "android" / "ios"。 */
  readonly platform: string;
}

/** 截断标记：`return deeply.STOP`。 */
interface DeeplyStop {
  readonly __deeply_stop__: true;
  /** tools.before 截断时，这个值就是工具结果。 */
  readonly value?: unknown;
}

/** intercept 事件允许的返回：新载荷 / 不改 / 截断。 */
type DeeplyInterceptResult<T> = T | void | DeeplyStop;

// ───────────────────────── 事件 ─────────────────────────

interface DeeplySource {
  url: string;
  title?: string;
  site?: string;
}

interface DeeplyHistoryMessage {
  role: 'user' | 'assistant' | 'system' | 'tool' | string;
  content: string;
}

/** v1 beforeSend 的上下文；v2 插件请用 request.build。 */
interface DeeplyBeforeSendContext {
  chatId: string;
  mode: DeeplyChatMode;
  model: string;
  text: string;
  toggles: Record<string, boolean>;
  nativeWeb: boolean;
  /** 需要 chat.read。 */
  history?: DeeplyHistoryMessage[];
}

interface DeeplyBeforeSendResult {
  /** 需要 prompt。 */
  context?: string | string[];
  sources?: DeeplySource[];
}

/** v1 afterReply 的上下文；v2 插件请用 reply.finalize。 */
interface DeeplyAfterReplyContext {
  chatId: string;
  mode: DeeplyChatMode;
  model: string;
  text: string;
  userText: string;
}

interface DeeplyAfterReplyResult {
  /** 需要 reply.write。 */
  text?: string;
}

interface DeeplySendBeforePayload {
  chatId: string;
  text: string;
  /** 附件；具体形状以宿主实现为准（契约待定，见审查 M12）。 */
  attachments?: DeeplyJson[];
  once?: Record<string, boolean>;
}

interface DeeplyRequestParams {
  effort?: 'low' | 'high' | 'max' | null;
  temperature?: number;
  top_p?: number;
  max_tokens?: number;
  [key: string]: DeeplyJson | undefined;
}

interface DeeplySegment {
  id: string;
  owner: string;
  /** 内置片段不导出 text（只给 id / owner）。 */
  text?: string;
  builtin: boolean;
}

interface DeeplyLlmMessage {
  role: 'system' | 'user' | 'assistant' | 'tool' | string;
  content: string;
  images?: string[];
  toolCalls?: DeeplyJson[];
  toolCallId?: string;
  reasoning?: string;
}

/** request.build / request.send 的载荷。 */
interface DeeplyRequestDraft {
  chatId: string;
  mode: DeeplyChatMode;
  characterId?: string | null;
  provider: string;
  model: string;
  params: DeeplyRequestParams;
  kbIds: string[];
  /** 内置片段只有 id/owner，没有 text。 */
  segments: DeeplySegment[];
  messages: DeeplyLlmMessage[];
  supplements: DeeplySegment[];
  tools: DeeplyJson[];
  nativeWeb: boolean;
}

interface DeeplyToolBeforePayload {
  name: string;
  args: DeeplyJsonObject;
}

interface DeeplyToolAfterPayload {
  name: string;
  args: DeeplyJsonObject;
  result: DeeplyToolResult;
}

interface DeeplyToolResult {
  ok: boolean;
  content: string;
  sources?: DeeplySource[];
  error?: string;
}

interface DeeplyStreamChunkPayload {
  chatId: string;
  delta: string;
  reasoningDelta: string;
  messageId: string;
  seq: number;
}

interface DeeplyTurnContinuePayload {
  chatId: string;
  round: number;
  reply: string;
}

interface DeeplyContinueResult {
  continue?: boolean;
  append?: string;
}

interface DeeplyReplyFinalizePayload {
  chatId: string;
  mode: DeeplyChatMode;
  model: string;
  userText: string;
  text: string;
  reasoning: string;
}

interface DeeplyReplyDonePayload {
  chatId: string;
  messageId: string;
  text: string;
  usage: {input: number; output: number; cached: number; reasoning: number};
}

interface DeeplyMemoryCandidate {
  text: string;
  scope?: 'global' | 'character' | 'aboutMe';
  characterId?: string;
}

interface DeeplyMemoryExtractPayload {
  chatId: string;
  userText?: string;
  reply?: string;
  candidates: DeeplyMemoryCandidate[];
}

interface DeeplyChatOpenedPayload {
  chatId: string;
  mode: DeeplyChatMode;
  characterId?: string | null;
}

interface DeeplyMessageAddedPayload {
  chatId: string;
  /** 具体字段以宿主实现为准；至少含 id / role / content。 */
  message: Omit<DeeplyMessage, 'content'> & {text: string};
}

interface DeeplyUiActionPayload {
  /** 来源插槽名；render 渲染的节点为 "render"，sheet 里的为 "sheet"。 */
  slot: string;
  /** 贡献该节点的插件 id（宿主校验，不能跨插件触发）。 */
  plugin: string;
  actionId: string;
  /** tap: props.data；change: props.data + { value: 新值 }。 */
  data: DeeplyJsonObject & { value?: DeeplyJson };
}

interface DeeplyEventMap {
  // ── 生命周期 / 会话 ──
  'app.ready': { version: string };
  'chat.opened': DeeplyChatOpenedPayload;
  'chat.created': { chatId: string };
  'chat.deleted': { chatId: string };
  'message.added': DeeplyMessageAddedPayload;
  'message.deleted': { chatId: string; messageId: string };
  'character.switched': { chatId: string; characterId: string };
  /** emit：任何宠物被「摸一摸」（1.2 秒内连点 ≥3 下，之后 1.1 秒内每点一下继续算）。 */
  'pet.petting': {
    /** 宠物 id（插件提供的宠物形如 `插件id.包id`）。 */
    petId: string;
    /** 宠物中心在屏幕上的逻辑像素坐标。 */
    x: number;
    y: number;
    /** 本轮第几下，从 3 起；同一轮里继续点会继续加。 */
    count: number;
  };
  'settings.changed': { key: string; value: DeeplyJson };
  'capabilities.changed': {key: string};
  // 提交、撤销、迁移后发；2.3.0 的完整载荷见 DeeplyMemoryChangePayload（旧字段 chatId 仍保留）。
  'memory.changed': DeeplyMemoryChangePayload;
  'theme.changed': {themeId: string; mode: string; dark: boolean; finish: string; motion: boolean; tokens: DeeplyTokenPatch};

  // ── 记忆 v1（2.3.0） ──
  /** intercept：载荷是一次整理的请求；可改 messages / reason，返回 stopped=true 取消（游标不动）。 */
  'memory.consolidate.before': DeeplyConsolidateBeforePayload;
  /** intercept：载荷是整理出的操作；可删改；返回 stopped=true = 全部否决（游标照常推进）。 */
  'memory.ops': DeeplyMemoryOpsPayload;
  /** intercept：载荷是召回查询和命中；可改排序、增删命中。 */
  'memory.recall': DeeplyMemoryRecallPayload;
  /** intercept：载荷是预算请求和分配结果；改写违反不变量 I1 时宿主丢弃改写。 */
  'context.allocate': DeeplyContextAllocatePayload;
  /** emit：连续整理失败（界面据此提示）。 */
  'memory.consolidate.failed': DeeplyMemoryFailedPayload;

  // ── 发消息 / 请求 ──
  'send.before': DeeplySendBeforePayload;
  'request.build': DeeplyRequestDraft;
  'request.send': DeeplyRequestDraft;
  'stream.chunk': DeeplyStreamChunkPayload;
  'tools.before': DeeplyToolBeforePayload;
  'tools.after': DeeplyToolAfterPayload;
  'turn.continue': DeeplyTurnContinuePayload;
  'reply.finalize': DeeplyReplyFinalizePayload;
  'reply.done': DeeplyReplyDonePayload;
  'memory.extract': DeeplyMemoryExtractPayload;
  'ui.action': DeeplyUiActionPayload;

  // ── v1 兼容事件（api:1 插件照旧可用） ──
  'beforeSend': DeeplyBeforeSendContext;
  'afterReply': DeeplyAfterReplyContext;
  'toggle': { id: string; value: boolean };
  'settingsChanged': Record<string, DeeplyJson>;
}

/** intercept 事件：可以改写、可以 STOP。 */
type DeeplyInterceptEvent =
  | 'send.before'
  | 'request.build'
  | 'request.send'
  | 'stream.chunk'
  | 'tools.before'
  | 'tools.after'
  | 'reply.finalize'
  | 'memory.extract'
  | 'memory.consolidate.before'
  | 'memory.ops'
  | 'memory.recall'
  | 'context.allocate';

/** 不同事件的合法返回。 */
type DeeplyEventReturn<K extends keyof DeeplyEventMap> =
  K extends 'beforeSend'
    ? DeeplyBeforeSendResult | void
    : K extends 'afterReply'
      ? DeeplyAfterReplyResult | void
      : K extends 'turn.continue'
        ? DeeplyContinueResult | void
        : K extends DeeplyInterceptEvent
          ? DeeplyInterceptResult<DeeplyEventMap[K]>
          : unknown;

// ───────────────────────── 能力 ─────────────────────────

type DeeplyCapKey =
  | 'llm.providers'
  | 'prompt.segments'
  | 'memory'
  | 'knowledge'
  | 'web'
  | 'render.message'
  | 'tools'
  | 'appearance.tokens'
  | 'appearance.components'
  | 'appearance.icons'
  | 'app.shell'
  | 'app.pages'
  // ── 记忆 v1（2.3.0）：四项各自整块替换，权限 <key>.provide ──
  | 'memory.store'
  | 'memory.consolidate'
  | 'memory.recall'
  | 'context.budget'
  | string;

interface DeeplySegmentContext {
  chatId: string;
  mode: DeeplyChatMode;
  characterId?: string | null;
  userText: string;
  /** 这一轮用到第几条消息（不含）。 */
  end: number;
  /** 建议补：当前挂载的知识库 id。 */
  kbIds?: string[];
}

interface DeeplySegmentDraft {
  id: string;
  text: string;
  where?: 'system' | 'supplement';
  order?: number;
}

interface DeeplyMemoryItem {
  id: string;
  text: string;
  scope: 'global' | 'character' | 'aboutMe' | string;
  characterId?: string | null;
  createdAt?: number;
  /** 建议补：召回分数 / 来源。 */
  score?: number;
  source?: string;
}

interface DeeplyMemoryTurn {
  chatId: string;
  userText: string;
  reply: string;
  history?: DeeplyLlmMessage[];
  candidates?: DeeplyMemoryCandidate[];
}

/** `deeply.capabilities.provide('memory', impl)` 的实现。方法都应当是 async。 */
interface DeeplyMemoryService {
  recall(ctx: DeeplySegmentContext): Promise<DeeplyMemoryItem[]>;
  extract(turn: DeeplyMemoryTurn): Promise<void>;
  list(options?: { characterId?: string; scope?: string }): Promise<DeeplyMemoryItem[]>;
  remove(id: string): Promise<void>;
}

interface DeeplyKnowledgeBaseRef {
  id: string;
  name: string;
}

interface DeeplyKnowledgeHit {
  baseId: string;
  title: string;
  text: string;
}

/** `knowledge` 能力；契约写 list()，api.dart 写 bases()，两处待统一。 */
interface DeeplyKnowledgeService {
  search(query: string, options?: { baseIds?: string[] }): Promise<DeeplyKnowledgeHit[]>;
  bases(): Promise<DeeplyKnowledgeBaseRef[]>;
}

interface DeeplyWebHit {
  url: string;
  title: string;
  snippet?: string;
  site?: string;
}

/** `web` 能力。 */
interface DeeplyWebService {
  search(query: string): Promise<DeeplyWebHit[]>;
}

interface DeeplyProviderRequest {
  model: string;
  messages: DeeplyLlmMessage[];
  params: DeeplyRequestParams;
  tools: DeeplyJson[];
  stream?: boolean;
}

interface DeeplyProviderChunk {
  delta?: string;
  reasoning?: string;
  toolCalls?: DeeplyJson[];
  usage?: Partial<DeeplyReplyDonePayload['usage']>;
  error?: string;
  done?: boolean;
}

/**
 * `deeply.llm.registerProvider(spec)`。需要 llm.provide + network:<host>。
 * format: 'openai' 由宿主原生发请求、解析流；'custom' 时提供 chat(req, emit)。
 */
interface DeeplyProviderModel {
  id: string;
  name: string;
  context?: number;
  vision?: boolean;
  tools?: boolean;
}

interface DeeplyProviderSpec {
  id: string;
  name: string;
  format: 'openai' | 'custom';
  baseUrl?: string;
  /** 值里可以用 `${secret:设置键}`，由宿主替换，不进入 JS。 */
  headers?: Record<string, string>;
  /** 静态数组，或返回数组的 async 函数。 */
  models: (string | DeeplyProviderModel)[] | (() => DeeplyMaybePromise<(string | DeeplyProviderModel)[]>);
  /** format: 'custom' 时必须提供。 */
  chat?: (
    req: DeeplyProviderRequest,
    emit: (chunk: DeeplyProviderChunk) => void,
    context: { signal: { readonly aborted: boolean } },
  ) => Promise<void>;
}

// ───────────────────────── 记忆 v1（2.3.0） ─────────────────────────
//
// 契约：docs/记忆接口v1.md + lib/kernel/memory_api.dart。
// 四层：原文（对话文件，不进这里）/ 章节 Episode / 记忆卡 MemoryRecord / 档案 Profile。
// 作用域：'user'、'character:<id>'、'chat:<id>'、'library:<id>'。
// 演故事（rp）产生的内容只能落 character / chat，宿主提交前强制，写 user 会被拒。

/** 作用域字符串。用 string 而不是模板字面量，方便插件做前缀判断。 */
type DeeplyMemScope = string;

/** 记忆卡种类。profile 不是卡，走 DeeplyMemProfile。 */
type DeeplyMemKind = 'fact' | 'preference' | 'event' | 'relation' | 'setting';

interface DeeplyMemSource {
  chatId: string;
  msgIds: string[];
}

/** 记忆卡附图（v1.4）。图片字节不在记录里，存在记忆库的 attachments 表；这里只有元数据和说明。 */
interface DeeplyMemAttachment {
  id: string;
  name: string;
  /** image/jpeg、image/png… */
  mime: string;
  /** 整理时写下的文字说明；注入时先注入它。 */
  description: string;
  /** 字节数，只用于显示。 */
  bytes: number;
}

/** 一张记忆卡。不可变：改动会产生新 id 的新版本，supersedes 指向旧版本。 */
interface DeeplyMemRecord {
  id: string;
  scope: DeeplyMemScope;
  kind: DeeplyMemKind;
  /** 知识库条目必有；其他可空。 */
  title?: string | null;
  text: string;
  sources: DeeplyMemSource[];
  /** 0–3。 */
  importance: number;
  /** 用户置顶：合并、归档都不碰。 */
  pinned: boolean;
  supersedes?: string | null;
  status: 'active' | 'archived' | string;
  /** 毫秒时间戳。 */
  createdAt: number;
  /** auto / user / migrate / plugin:<id>。 */
  origin: string;
  /** v1.4 附图。 */
  attachments?: DeeplyMemAttachment[];
}

/** 章节：一段连续原文的摘要，只追加。fromMsgId..toMsgId（含两端）。 */
interface DeeplyEpisode {
  id: string;
  chatId: string;
  fromMsgId: string;
  toMsgId: string;
  text: string;
  createdAt: number;
  model: string;
  /** 由旧版 chat.summary 迁移来的，没有准确区间。 */
  legacy: boolean;
}

/** 分支的一次旧状态（v1.4）。 */
interface DeeplyMemBranchVersion {
  name: string;
  summary: string;
  text: string;
  at: number;
  origin: string;
}

/** 档案的一个分支（v1.4）。 */
interface DeeplyMemBranch {
  id: string;
  name: string;
  /** 一行摘要：目录里给模型看。 */
  summary: string;
  text: string;
  /** 常驻：每轮全文注入。 */
  pinned: boolean;
  order: number;
  archived: boolean;
  history: DeeplyMemBranchVersion[];
}

/** 档案：每个 scope 一份，版本递增，历史可撤销。v1.4 起是分支树，text 是未归档分支拼出的只读视图。 */
interface DeeplyMemProfile {
  scope: DeeplyMemScope;
  /** 兼容视图；以 branches 为准。 */
  text: string;
  branches: DeeplyMemBranch[];
  version: number;
  updatedAt: number;
  origin: string;
}

/** 知识库元数据。条目就是 scope=library:<id>、kind=setting、带 title 的记忆卡。 */
interface DeeplyLibrary {
  id: string;
  name: string;
  createdAt: number;
  /** 绑定这些角色：与它们的对话自动纳入召回范围。 */
  characterIds: string[];
  /** 所有对话都纳入召回范围。 */
  isDefault: boolean;
}

// ── 整理器产出的操作 ──

interface DeeplyAddMemOp {
  op: 'add';
  scope: DeeplyMemScope;
  kind: DeeplyMemKind;
  title?: string | null;
  text: string;
  importance?: number;
  sources?: DeeplyMemSource[];
  /** v1.4：附图元数据（图片本体先经 memory.store.putAttachment 存好）。整理器不产出。 */
  attachments?: DeeplyMemAttachment[];
}

interface DeeplyUpdateMemOp {
  op: 'update';
  /** 必须是本次请求 related 里给过的 id，且为 active。 */
  target: string;
  text?: string;
  title?: string | null;
  kind?: DeeplyMemKind;
  importance?: number;
  sources?: DeeplyMemSource[];
  /** v1.4：给了就替换整组附图；不给沿用旧图。 */
  attachments?: DeeplyMemAttachment[];
}

interface DeeplyMergeMemOp {
  op: 'merge';
  /** 同作用域、非 pinned 的若干 id；被合并的旧卡归档。 */
  targets: string[];
  text: string;
  title?: string | null;
  kind: DeeplyMemKind;
}

interface DeeplyArchiveMemOp {
  op: 'archive';
  target: string;
  reason?: string;
}

interface DeeplyProfileMemOp {
  op: 'profile';
  scope: DeeplyMemScope;
  /** 整篇新档案，不是增量。v1.4 起只改「概要」分支，其他分支保留。 */
  text: string;
  /** 必须等于请求里给过的档案版本；还没有档案为 0。 */
  basedOnVersion: number;
}

/** 档案分支操作（v1.4）。branch 可填分支 id 或名字。 */
interface DeeplyBranchMemOp {
  op: 'branch';
  scope: DeeplyMemScope;
  action: 'add' | 'edit' | 'rename' | 'archive';
  branch?: string | null;
  name?: string | null;
  summary?: string | null;
  text?: string | null;
  /** 只有 origin=user 的提交能改（整理器不许填）。 */
  pinned?: boolean | null;
  order?: number | null;
  basedOnVersion: number;
}

type DeeplyMemoryOp =
  | DeeplyAddMemOp
  | DeeplyUpdateMemOp
  | DeeplyMergeMemOp
  | DeeplyArchiveMemOp
  | DeeplyProfileMemOp
  | DeeplyBranchMemOp;

interface DeeplyCommitResult {
  /** 新产生 / 被改动的记录 id。 */
  applied: string[];
  /** 被拒的操作原文和原因；不影响其他操作。 */
  rejected: { op: DeeplyJsonObject; reason: string }[];
  /** 没有任何改动时为 null。 */
  undoToken: string | null;
}

/**
 * memory.changed 的载荷。2.3.0 起带 scopes / origin / undoToken；
 * 字段都可选，只读 chatId 的旧插件不受影响。
 */
interface DeeplyMemoryChangePayload {
  scopes?: DeeplyMemScope[];
  chatId?: string | null;
  origin?: string;
  undoToken?: string | null;
}

// ── 整理（memory.consolidate） ──

interface DeeplyConsolidateMessage {
  id: string;
  role: string;
  text: string;
}

interface DeeplyConsolidateRequest {
  chatId: string;
  mode: DeeplyChatMode;
  characterId?: string | null;
  /** auto / leave / remember / manual / profile。 */
  reason: string;
  messages: DeeplyConsolidateMessage[];
  /** 宿主先按这段内容召回的旧卡全文；update / merge / archive 只能引用这里的 id。 */
  related: DeeplyMemRecord[];
  /** 相关档案的当前版本；ProfileOp.basedOnVersion 以此为准。 */
  profiles: DeeplyMemProfile[];
  model: string;
}

interface DeeplyConsolidateBeforePayload extends DeeplyConsolidateRequest {
  /** 返回 true 取消这次整理：游标不动。 */
  stopped?: boolean;
}

interface DeeplyConsolidateResult {
  /** 必须包含且仅包含一个 episode 操作，否则宿主视为失败。 */
  ops: DeeplyMemoryOp[];
  /** 非空 = 失败（游标不动、退避重试）。 */
  error?: string | null;
}

interface DeeplyMemoryOpsPayload {
  chatId: string;
  ops: DeeplyMemoryOp[];
  /** 返回 true = 全部否决；游标照常推进，视为「这段没什么可记」。 */
  stopped?: boolean;
}

interface DeeplyMemoryFailedPayload {
  chatId: string;
  error: string;
  attempts: number;
}

// ── 召回（memory.recall） ──

interface DeeplyMemoryQuery {
  text: string;
  scopes: DeeplyMemScope[];
  /** profile / record / episode / message，缺省全查。 */
  layers?: string[];
  kinds?: DeeplyMemKind[];
  limit?: number;
  includeArchived?: boolean;
  /** 当前对话，用于排除已在原文窗口里的消息。 */
  chatId?: string | null;
}

interface DeeplyMemoryHit {
  layer: 'profile' | 'record' | 'episode' | 'message' | string;
  id: string;
  scope: DeeplyMemScope;
  /** 已截成命中处前后文的片段，不是全文。 */
  text: string;
  score: number;
  title?: string | null;
  chatId?: string | null;
  msgId?: string | null;
}

interface DeeplyMemoryRecallPayload {
  query: DeeplyMemoryQuery;
  hits: DeeplyMemoryHit[];
}

// ── 预算（context.budget） ──

interface DeeplyContextRequest {
  chatId: string;
  mode: DeeplyChatMode;
  characterId?: string | null;
  provider: string;
  totalTokens: number;
  fixedTokens: number;
  messages: { id: string; tokens: number }[];
  /** 已被提交成功的章节覆盖到哪条消息（含）；null = 没有。不变量 I1 的依据。 */
  coveredThrough?: string | null;
  episodes: DeeplyEpisode[];
  hits: DeeplyMemoryHit[];
  profiles: DeeplyMemProfile[];
  /** v1.4：用来挑分支的焦点文字（最近几条消息）。 */
  focusText?: string;
  /** v1.4：上一轮用 [[记忆分支:名字]] 点名的分支。 */
  requestedBranches?: string[];
}

interface DeeplyContextPlan {
  /** 原文窗口从哪条消息开始（含）。它之前的每条消息都必须被 coveredThrough 覆盖。 */
  rawFrom: string;
  episodeIds: string[];
  hitIds: string[];
  /** 档案必带，宿主会把缺的补回来。 */
  profileScopes: DeeplyMemScope[];
  /** v1.4：除目录和常驻外，本轮要全文注入的分支 id。 */
  branchIds?: string[];
  notes?: string[];
}

interface DeeplyContextAllocatePayload {
  request: DeeplyContextRequest;
  plan: DeeplyContextPlan;
}

// ── 四项能力的实现接口 ──

/** `deeply.capabilities.provide('memory.store', impl)`，需权限 memory.store.provide。 */
interface DeeplyMemoryStoreService {
  records(options?: { scopes?: DeeplyMemScope[]; status?: 'active' | 'archived'; kinds?: DeeplyMemKind[] }): Promise<DeeplyMemRecord[]>;
  record(id: string): Promise<DeeplyMemRecord | null>;
  history(id: string): Promise<DeeplyMemRecord[]>;
  episodes(chatId: string): Promise<DeeplyEpisode[]>;
  profile(scope: DeeplyMemScope): Promise<DeeplyMemProfile | null>;
  profileHistory(scope: DeeplyMemScope): Promise<DeeplyMemProfile[]>;
  libraries(): Promise<DeeplyLibrary[]>;
  saveLibrary(library: DeeplyLibrary): Promise<DeeplyLibrary>;
  archiveLibrary(id: string): Promise<void>;
  commit(
    ops: DeeplyMemoryOp[],
    options: { origin: string; chatId?: string; advanceCursorTo?: string },
  ): Promise<DeeplyCommitResult>;
  undo(token: string): Promise<boolean>;
  cursor(chatId: string): Promise<string | null>;
  /** 原文检索索引（派生数据）。 */
  indexMessages(chatId: string, messages: { id: string; role: string; text: string; at: number }[]): Promise<void>;
  unindexChat(chatId: string): Promise<void>;
  /** 导出整库字节；桥上的表示方式（数组 / base64）以宿主实现为准。 */
  export(): Promise<number[]>;
  restore(bytes: number[]): Promise<void>;
  /** v1.4：存一张附图，返回附件 id。第三方存储不支持时抛错（注入仍给文字说明）。 */
  putAttachment(bytes: number[], options: { name: string; mime: string; description?: string }): Promise<string>;
  /** v1.4：读回附图字节；不存在返回 null。 */
  attachmentBytes(id: string): Promise<number[] | null>;
}

/** `deeply.capabilities.provide('memory.consolidate', impl)`。 */
interface DeeplyMemoryConsolidateService {
  consolidate(request: DeeplyConsolidateRequest): Promise<DeeplyConsolidateResult>;
}

/** `deeply.capabilities.provide('memory.recall', impl)`。 */
interface DeeplyMemoryRecallService {
  search(query: DeeplyMemoryQuery): Promise<DeeplyMemoryHit[]>;
}

/** `deeply.capabilities.provide('context.budget', impl)`。 */
interface DeeplyContextBudgetService {
  allocate(request: DeeplyContextRequest): Promise<DeeplyContextPlan>;
}

// ───────────────────────── 界面描述 UiNode ─────────────────────────

type DeeplyUiTextStyle = 'title' | 'body' | 'caption' | 'mono';

interface DeeplyUiEvents {
  tap?: string;
  change?: string;
}

interface DeeplyUiBase {
  /** 稳定 key；刷新/列表排序用。建议补。 */
  id?: string;
  on?: DeeplyUiEvents;
}

interface DeeplyUiColumn extends DeeplyUiBase {
  type: 'column';
  props?: { gap?: number; padding?: number; align?: 'start' | 'center' | 'end' | 'stretch' };
  children?: DeeplyUiNode[];
}

interface DeeplyUiRow extends DeeplyUiBase {
  type: 'row';
  props?: { gap?: number; padding?: number; align?: 'start' | 'center' | 'end' | 'stretch'; justify?: 'start' | 'center' | 'end' | 'spaceBetween' };
  children?: DeeplyUiNode[];
}

interface DeeplyUiStack extends DeeplyUiBase {
  type: 'stack';
  props?: { height?: number; padding?: number };
  children?: DeeplyUiNode[];
}

interface DeeplyUiSpacer extends DeeplyUiBase {
  type: 'spacer';
  props?: { size?: number };
}

interface DeeplyUiDivider extends DeeplyUiBase {
  type: 'divider';
}

interface DeeplyUiText extends DeeplyUiBase {
  type: 'text';
  props: {
    text: string;
    style?: DeeplyUiTextStyle;
    maxLines?: number;
    size?: number;
    weight?: string;
    color?: DeeplyColor;
    align?: 'start' | 'center' | 'end' | 'right';
    letterSpacing?: number;
    height?: number;
    shadow?: boolean;
    font?: 'serif' | 'sans' | 'mono';
  };
}

interface DeeplyUiMarkdown extends DeeplyUiBase {
  type: 'markdown';
  props: { text: string };
}

interface DeeplyUiIcon extends DeeplyUiBase {
  type: 'icon';
  props: { name: string; size?: number };
}

interface DeeplyUiImage extends DeeplyUiBase {
  type: 'image';
  props: { src: string; height?: number; fit?: 'cover' | 'contain'; radius?: number };
}

interface DeeplyUiButton extends DeeplyUiBase {
  type: 'button';
  props: {
    label: string;
    kind?: 'primary' | 'secondary' | 'plain';
    layout?: 'horizontal' | 'vertical';
    icon?: string;
    iconSize?: number;
    color?: DeeplyColor;
    disabled?: boolean;
    data?: DeeplyJsonObject;
  };
}

interface DeeplyUiIconButton extends DeeplyUiBase {
  type: 'iconButton';
  props: { icon: string; tooltip?: string; disabled?: boolean; data?: DeeplyJsonObject };
}

interface DeeplyUiChip extends DeeplyUiBase {
  type: 'chip';
  props: { label: string; selected?: boolean; data?: DeeplyJsonObject };
}

interface DeeplyUiSwitch extends DeeplyUiBase {
  type: 'switch';
  props: { value?: boolean; label?: string; bind?: string; data?: DeeplyJsonObject };
}

interface DeeplyUiSlider extends DeeplyUiBase {
  type: 'slider';
  props: { value?: number; min: number; max: number; step?: number; bind?: string; data?: DeeplyJsonObject };
}

interface DeeplyUiInput extends DeeplyUiBase {
  type: 'input';
  props: { value?: string; placeholder?: string; multiline?: boolean; bind?: string; data?: DeeplyJsonObject };
}

interface DeeplyUiSelect extends DeeplyUiBase {
  type: 'select';
  props: { value?: string; options: { value: string; label: string }[]; bind?: string; data?: DeeplyJsonObject };
}

interface DeeplyUiList extends DeeplyUiBase {
  type: 'list';
  children?: DeeplyUiNode[];
}

interface DeeplyUiListRow extends DeeplyUiBase {
  type: 'listRow';
  props: { title: string; subtitle?: string; leading?: string; trailing?: string; data?: DeeplyJsonObject };
}

interface DeeplyUiCard extends DeeplyUiBase {
  type: 'card';
  props?: { title?: string; padding?: number };
  children?: DeeplyUiNode[];
}

interface DeeplyUiProgress extends DeeplyUiBase {
  type: 'progress';
  props: { value: number; label?: string };
}

interface DeeplyUiBadge extends DeeplyUiBase {
  type: 'badge';
  props: { text: string; tone?: 'accent' | 'neutral' };
}

interface DeeplyUiWebView extends DeeplyUiBase {
  type: 'webview';
  props: { page: string; height?: number; data?: DeeplyJsonObject };
}

interface DeeplyUiPage extends DeeplyUiBase {
  type: 'page';
  props?: {
    safeArea?: boolean | { top?: boolean; bottom?: boolean; left?: boolean; right?: boolean };
    scroll?: boolean;
    bg?: DeeplyColor;
    padding?: number | [number, number] | [number, number, number, number];
    gap?: number;
  };
  children?: DeeplyUiNode[];
}

interface DeeplyUiBackground extends DeeplyUiBase {
  type: 'background';
  props?: {
    source?: 'wallpaper' | 'image' | 'theme';
    src?: string;
    fallbackSrc?: string;
    fit?: 'cover' | 'contain' | 'fill';
    blur?: number;
    dim?: number;
    dimColor?: DeeplyColor;
    gradient?: { colors: DeeplyColor[]; begin?: string; end?: string };
  };
  children?: DeeplyUiNode[];
}

interface DeeplyUiGlass extends DeeplyUiBase {
  type: 'glass';
  props?: {
    shape?: 'rect' | 'circle' | 'pill';
    control?: 'chip' | 'header' | 'composer' | 'sheet' | 'drawer';
    finish?: 'glass' | 'acrylic' | 'plain';
    radius?: number;
    color?: DeeplyColor;
    tint?: DeeplyColor;
    border?: DeeplyColor | boolean | { width?: number; color?: DeeplyColor };
    blur?: number;
    padding?: number | [number, number] | [number, number, number, number];
    width?: number;
    height?: number;
    top?: number;
    bottom?: number;
    left?: number;
    right?: number;
    align?: string;
  };
  children?: DeeplyUiNode[];
}

interface DeeplyUiClock extends DeeplyUiBase {
  type: 'clock';
  props?: {
    format?: 'HH:mm' | 'HH:mm:ss' | 'date' | 'full' | string;
    size?: number;
    weight?: string;
    color?: DeeplyColor;
    align?: 'start' | 'center' | 'end';
    letterSpacing?: number;
    height?: number;
    shadow?: boolean;
    fixedTime?: string;
  };
}

interface DeeplyUiAvatar extends DeeplyUiBase {
  type: 'avatar';
  props?: {
    characterId?: string;
    src?: string;
    name?: string;
    size?: number;
    shape?: 'circle' | 'rounded';
    radius?: number;
    ring?: 'none' | 'glass' | 'accent' | 'border';
    ringWidth?: number;
    ringColor?: DeeplyColor;
  };
}

interface DeeplyShellNavItem {
  pageId: string;
  label: string;
  icon?: string;
  action?: DeeplyShellAction | string;
  data?: DeeplyJsonObject;
}

interface DeeplyShellNavSpec {
  type: 'capsule' | 'drawer' | 'none';
  showDrawerButton?: boolean;
  drawerIcon?: string;
  items?: DeeplyShellNavItem[];
}

type DeeplyShellAction =
  | 'open.page'
  | 'open.chat'
  | 'open.memory'
  | 'open.settings'
  | 'open.drawer'
  | 'chat.new'
  | 'shell.home'
  | 'shell.back';

interface DeeplyUiNavBar extends DeeplyUiBase {
  type: 'navBar';
  props: {
    variant?: 'capsule' | 'bar';
    activeId?: string;
    showDrawerButton?: boolean;
    drawerIcon?: string;
    items: DeeplyShellNavItem[];
    data?: DeeplyJsonObject;
  };
  on?: DeeplyUiEvents & { select?: string; drawerTap?: string };
}

/** 界面描述。App 用原生控件画，样式自动跟主题。 */
type DeeplyUiNode =
  | DeeplyUiColumn
  | DeeplyUiRow
  | DeeplyUiStack
  | DeeplyUiSpacer
  | DeeplyUiDivider
  | DeeplyUiText
  | DeeplyUiMarkdown
  | DeeplyUiIcon
  | DeeplyUiImage
  | DeeplyUiButton
  | DeeplyUiIconButton
  | DeeplyUiChip
  | DeeplyUiSwitch
  | DeeplyUiSlider
  | DeeplyUiInput
  | DeeplyUiSelect
  | DeeplyUiList
  | DeeplyUiListRow
  | DeeplyUiCard
  | DeeplyUiProgress
  | DeeplyUiBadge
  | DeeplyUiWebView
  | DeeplyUiPage
  | DeeplyUiBackground
  | DeeplyUiGlass
  | DeeplyUiClock
  | DeeplyUiAvatar
  | DeeplyUiNavBar;

// ───────────────────────── 插槽 ─────────────────────────

type DeeplySlotId =
  | 'home.header'
  | 'home.cards'
  | 'drawer.top'
  | 'drawer.bottom'
  | 'chat.list.row'
  | 'model.picker.row'
  | 'chat.header.actions'
  | 'chat.banner'
  | 'message.header'
  | 'message.footer'
  | 'message.actions'
  | 'composer.toolbar'
  | 'composer.plus'
  | 'settings.sections'
  | 'character.panel'
  | 'overlay';

interface DeeplySlotContext {
  chatId?: string;
  messageId?: string;
  role?: 'user' | 'assistant' | string;
  text?: string;
  mode?: DeeplyChatMode;
  characterId?: string;
  input?: string;
  [key: string]: unknown;
}

// ───────────────────────── 数据 ─────────────────────────

interface DeeplyCharacter {
  id: string;
  name: string;
  avatar?: string | null;
  description: string;
  personality: string;
  scenario: string;
  firstMes: string;
  altGreetings: string[];
  mesExample: string;
  systemPrompt: string;
  postHistory: string;
  creatorNotes: string;
  creator: string;
  tags: string[];
  kind: string;
  style: string;
  chatWay: string;
  builtin: boolean;
  pet?: string | null;
}

interface DeeplyAttachment {
  name: string;
  text: string;
  truncated?: boolean;
}

interface DeeplyMessage {
  id: string;
  role: 'user' | 'assistant' | string;
  content: string;
  reasoning?: string;
  images?: string[];
  files?: DeeplyAttachment[];
  at?: number;
  [key: string]: unknown;
}

interface DeeplyChatSummary {
  id: string;
  title: string;
  mode: DeeplyChatMode;
  model?: string;
  characterId?: string | null;
  personaId?: string | null;
  updated?: number;
  messageCount?: number;
  firstMessageAt?: number | null;
  daysSinceFirst?: number | null;
}

interface DeeplyChatStats {
  chatCount: number;
  messageCount: number;
  firstMessageAt: number | null;
  lastMessageAt: number | null;
  daysTogether: number;
}

interface DeeplyChat extends DeeplyChatSummary {
  messages?: DeeplyMessage[];
  kbIds?: string[];
  [key: string]: unknown;
}

interface DeeplyKnowledgeEntry {
  id: string;
  title: string;
  content: string;
  updatedAt?: number;
}

interface DeeplyKnowledgeBase {
  id: string;
  name: string;
  entries?: DeeplyKnowledgeEntry[];
  createdAt?: number;
  updatedAt?: number;
}

interface DeeplyMemoryInput {
  text: string;
  scope?: 'global' | 'character' | 'aboutMe';
  characterId?: string;
}

// ───────────────────────── 外观 ─────────────────────────

/** 颜色：'#RRGGBB' / '#AARRGGBB' / 0xAARRGGBB。 */
type DeeplyColor = string | number;

interface DeeplyTokenColors {
  bg?: DeeplyColor;
  card?: DeeplyColor;
  fill?: DeeplyColor;
  fill2?: DeeplyColor;
  label?: DeeplyColor;
  label2?: DeeplyColor;
  label3?: DeeplyColor;
  accent?: DeeplyColor;
  userBubble?: DeeplyColor;
  sep?: DeeplyColor;
  onAccent?: DeeplyColor;
  seal?: DeeplyColor;
  shadow?: DeeplyColor;
  /** 直接压在背景面（页面 / 抽屉 / 面板底）上的字：页面标题、分组标题、首页诗句。默认同 label。 */
  pageLabel?: DeeplyColor;
  /** 背景面上的次要字（分组标题、诗句作者）。默认同 label2。 */
  pageLabel2?: DeeplyColor;
}

interface DeeplyTokenPatch extends DeeplyTokenColors {
  light?: DeeplyTokenColors;
  dark?: DeeplyTokenColors;
  cardCorner?: number;
  controlCorner?: number;
  bodySize?: number;
}

type DeeplyComponent =
  | 'bubble.user'
  | 'bubble.assistant'
  | 'composer'
  | 'topbar'
  | 'sheet'
  | 'card'
  | 'button.primary';

interface DeeplyComponentStyle {
  bg?: DeeplyColor;
  fg?: DeeplyColor;
  border?: DeeplyColor;
  radius?: number;
  padding?: number | [number, number] | [number, number, number, number];
  shadow?: DeeplyColor;
  blur?: number;
  font?: { size?: number; weight?: number; family?: string; height?: number };
}

interface DeeplyThemeScheme {
  bg?: string;
  card?: string;
  fill?: string;
  fill2?: string;
  label?: string;
  label2?: string;
  label3?: string;
  accent?: string;
  userBubble?: string;
  aurora?: string[];
  wash?: string[];
  background?: string;
  dim?: number;
  onAccent?: string;
  [key: string]: unknown;
}

interface DeeplyThemeJson {
  type?: 'theme';
  id?: string;
  name?: string;
  author?: string;
  finish?: 'plain' | 'glass' | 'acrylic';
  light?: DeeplyThemeScheme;
  dark?: DeeplyThemeScheme;
  [key: string]: unknown;
}

// ───────────────────────── 清单 plugin.json ─────────────────────────

type DeeplySettingSpec =
  | { key: string; type: 'text' | 'url' | 'secret'; label: string; hint?: string; default?: string }
  | { key: string; type: 'number'; label: string; hint?: string; default?: number; min?: number; max?: number }
  | { key: string; type: 'toggle'; label: string; hint?: string; default?: boolean }
  | { key: string; type: 'select'; label: string; hint?: string; default?: string; options: { value: string; label: string }[] };

interface DeeplyManifest {
  type: 'plugin';
  /** 插件要求的最低宿主接口版本；v2 插件写 2。 */
  api: 1 | 2;
  id: string;
  name: string;
  version: string;
  author?: string;
  description?: string;
  main?: string;
  /** 例如 "network:example.com"、"network:*.example.com"、"prompt"、"storage"。 */
  permissions: string[];
  settings?: DeeplySettingSpec[];
  contributes?: {
    toggles?: { id: string; label: string; icon?: string; place?: 'topbar' | 'plus'; default?: boolean }[];
    commands?: { id: string; name: string; sub?: string; icon?: string; place?: 'plus' | 'message' }[];
    panels?: { id: string; title: string; page: string; place?: 'plus' | 'settings' | 'none'; icon?: string }[];
    theme?: string;
  };
}

// ───────────────────────── 宿主对象 ─────────────────────────

interface DeeplyPanelApi {
  /** 打开面板时传进来的数据。 */
  readonly data: DeeplyJson;
  /** 关闭面板，并把 result 交给 openPanel 的 Promise。 */
  close(result?: DeeplyJson): void;
}

interface DeeplyTogglesApi {
  get(id: string): Promise<boolean>;
  set(id: string, value: boolean): Promise<void>;
}

interface DeeplySettingsApi {
  get(): Promise<Record<string, DeeplyJson>>;
  get(key: string): Promise<DeeplyJson | undefined>;
  /** 写本插件的设置。api:2 的 secret 读取结果为 null。 */
  set(key: string, value: DeeplyJson): Promise<void>;
}

interface DeeplyStorageApi {
  get(key: string): Promise<DeeplyJson | undefined>;
  set(key: string, value: DeeplyJson): Promise<void>;
  remove(key: string): Promise<void>;
  keys(): Promise<string[]>;
}

interface DeeplyHttpApi {
  fetch(
    url: string,
    options?: {
      method?: 'GET' | 'POST' | 'PUT' | 'PATCH' | 'DELETE' | 'HEAD';
      headers?: Record<string, string>;
      body?: string;
      timeout?: number;
    },
  ): Promise<{ status: number; url?: string; headers: Record<string, string>; text: string }>;
}

interface DeeplyChatApi {
  /** @requires chat.read（v1：当前对话） */
  history(): Promise<DeeplyHistoryMessage[]>;
  /** @requires chat.send */
  send(text: string, options?: { once?: Record<string, boolean> }): Promise<void>;
}

interface DeeplyLlmApi {
  /** @requires llm */
  complete(messages: DeeplyHistoryMessage[], options?: { model?: string; maxTokens?: number }): Promise<string>;
  /** @requires llm.provide + network:<host> */
  registerProvider(spec: DeeplyProviderSpec): string;
  unregisterProvider(id: string): void;
}

interface DeeplyToolsApi {
  /** @requires tools */
  register(
    spec: { name: string; description?: string; parameters?: DeeplyJsonObject },
    fn: (args: DeeplyJsonObject) => DeeplyMaybePromise<string | { content: string; sources?: DeeplySource[] }>,
  ): void;
}

interface DeeplyCommandsApi {
  handle(id: string, fn: (ctx: DeeplyCommandContext) => DeeplyMaybePromise<DeeplyCommandResult>): void;
}

interface DeeplyCommandContext {
  input: string;
  last: string;
  chatId: string;
  messageText?: string;
}

interface DeeplyCommandResult {
  send?: string;
  input?: string;
  toast?: string;
  openPanel?: string;
  once?: Record<string, boolean>;
}

interface DeeplyUiApi {
  /** @requires ui */
  toast(text: string): Promise<void>;
  /** @requires ui；只在钩子和工具执行期间有效。 */
  progress(text: string): Promise<void>;
  /** @requires ui；返回面板关闭时传出的结果。 */
  openPanel(id: string, data?: DeeplyJson): Promise<DeeplyJson>;
  /** @requires ui */
  openUrl(url: string): Promise<void>;
  /** @requires ui */
  setInput(text: string): Promise<void>;
  /** @requires ui；弹出一个界面描述或面板，返回关闭时传出的结果。 */
  sheet(node: DeeplyUiNode | { panel: string; data?: DeeplyJson }): Promise<DeeplyJson>;
  closeSheet(result?: DeeplyJson): Promise<void>;
  confirm(text: string): Promise<boolean>;
  /** @requires clipboard */
  copy(text: string): Promise<void>;
  /**
   * @requires ui；全屏放一段图片粒子动画（流星雨、弹幕、撒花……）。
   * 同时最多 2 段，第 3 段会报错；系统「动效」关闭时不放，返回 `{played:false, reason}`。
   */
  effect(spec: DeeplyEffectSpec): Promise<{ played: boolean; reason?: string }>;
}

/** `deeply.ui.effect` 的参数。字段名、类型、范围都由宿主逐项校验，写错会点名报错。 */
interface DeeplyEffectSpec {
  /** 插件包内相对路径，png / webp / gif，必须存在。 */
  image: string;
  /** 图片是横排序列帧时的帧数，1–64，默认 1。 */
  frames?: number;
  /** 序列帧播放速度，1–30，默认 8。 */
  fps?: number;
  /** 像素图用 nearest，普通图用 smooth（默认）。 */
  filter?: 'nearest' | 'smooth';
  /** 粒子总数，1–200，默认 30。 */
  count?: number;
  /** 粒子宽度（逻辑像素，高按图片比例），8–400，默认 64。 */
  size?: number;
  /** 大小随机幅度，0–1，默认 0.3。 */
  sizeJitter?: number;
  /** 飞行方向：0 = 向右，90 = 向上，45 = 右上；-180–180，默认 45。 */
  angle?: number;
  /** 出发区域，默认 bottomLeft；point 时用 x / y。 */
  from?: 'bottomLeft' | 'bottom' | 'left' | 'top' | 'right' | 'center' | 'point';
  /** from 为 point 时的出发点（逻辑像素）。 */
  x?: number;
  y?: number;
  /** 方向随机偏角，0–90，默认 10。 */
  spread?: number;
  /** 逻辑像素 / 秒，50–3000，默认 600。 */
  speed?: number;
  /** 总时长（毫秒），300–8000；粒子在前 60% 时间内错开发射，默认 3000。 */
  duration?: number;
  /** 粒子是否转向飞行方向，默认 false。 */
  rotate?: boolean;
}

interface DeeplyAppearanceApi {
  get(): Promise<{dark: boolean; themeId: string; finish: string; motion: boolean; tokens: DeeplyTokenPatch}>;
  /** @requires appearance */
  applyTheme(theme: DeeplyThemeJson): Promise<void>;
  /** @requires appearance；浅色/深色字段合并，未写的字段跟主题。 */
  setTokens(patch: DeeplyTokenPatch): Promise<void>;
  /** @requires appearance；每次传完整样式，缺字段回落 Tok，{} = 跟随主题。 */
  setComponentStyle(component: DeeplyComponent, style: DeeplyComponentStyle): Promise<void>;
  /** @requires appearance；覆盖内置控件与 UiNode 图标，{} = 撤销本插件覆盖。 */
  setIcons(icons: Record<string, string>): Promise<void>;
  /** 读取当前生效的图标覆盖表。 */
  getIcons(): Promise<Record<string, string>>;
}

interface DeeplyPageInfo {
  id: string;
  title: string;
  icon?: string;
  owner: string;
  builtin: boolean;
  order: number;
}

interface DeeplyPageContext {
  pageId: string;
  params: DeeplyJsonObject;
}

interface DeeplyPageSpec {
  id: string;
  title: string;
  icon?: string;
  order?: number;
  node?: DeeplyUiNode | ((ctx: DeeplyPageContext) => DeeplyMaybePromise<DeeplyUiNode>);
  render?: (ctx: DeeplyPageContext) => DeeplyMaybePromise<DeeplyUiNode>;
}

interface DeeplyPagesApi {
  /** @requires pages 或 shell */
  register(
    spec: DeeplyPageSpec,
    fn?: (ctx: DeeplyPageContext) => DeeplyMaybePromise<DeeplyUiNode>,
  ): DeeplyDisposer;
  /** @requires pages 或 shell；隐藏某页，插件停用自动恢复。 */
  remove(pageId: string): DeeplyDisposer;
  /** @requires pages */
  refresh(pageId?: string): Promise<void>;
  list(): Promise<DeeplyPageInfo[]>;
}

interface DeeplyShellApi {
  /** @requires shell */
  setHome(pageId: string, options?: { priority?: number }): Promise<void>;
  /** @requires shell */
  setNav(nav: DeeplyShellNavSpec): Promise<void>;
  /** @requires shell / pages / ui 之一 */
  openPage(pageId: string, params?: DeeplyJsonObject): Promise<void>;
  /** @requires shell / pages / ui 之一 */
  action(name: DeeplyShellAction, data?: DeeplyJsonObject): Promise<boolean>;
  current(): Promise<{
    owner: string | null;
    homePageId: string | null;
    activePageId: string | null;
    nav: DeeplyShellNavSpec | null;
    pages: DeeplyPageInfo[];
  }>;
}

interface DeeplyPetsApi {
  /** @requires pets；登记插件包里的宠物包目录（pack.json + 动画表，格式同宠物导入包）。返回宠物 id（`插件id.包id`）。插件停用自动撤回。 */
  register(dir: string): Promise<string>;
  /** @requires pets；切换当前宠物。插件停用时，若当前仍是它切的那只，自动还原用户原来的宠物。 */
  use(id: string): Promise<void>;
}

interface DeeplyPromptApi {
  /** @requires prompt */
  addSegment(
    id: string,
    fn: (ctx: DeeplySegmentContext) => DeeplyMaybePromise<string | null | DeeplySegmentDraft | (string | DeeplySegmentDraft)[]>,
    options?: { where?: 'system' | 'supplement'; order?: number },
  ): DeeplyDisposer;
}

interface DeeplyRenderContext {
  text: string;
  lang?: string;
  message?: DeeplyMessage;
  chatId?: string;
  messageId?: string;
}

interface DeeplyMessageMatch {
  role?: 'user' | 'assistant' | string;
  contains?: string;
  regex?: string;
}

interface DeeplyRenderApi {
  /** @requires render */
  register(
    spec: { lang?: string; match?: DeeplyMessageMatch; order?: number },
    fn: (ctx: DeeplyRenderContext) => DeeplyUiNode | null,
  ): DeeplyDisposer;
  /** 建议补：让某条消息重新渲染。 */
  refresh(messageId: string): Promise<void>;
}

interface DeeplySlotsApi {
  /** @requires slots */
  contribute(
    slot: DeeplySlotId | string,
    fn: (ctx: DeeplySlotContext) => DeeplyUiNode | null,
    options: { id: string; order?: number },
  ): DeeplyDisposer;
  /** 让插槽重新调用 fn；建议补按贡献 id 刷新。 */
  refresh(slot: DeeplySlotId | string, options?: { id?: string }): Promise<void>;
}

interface DeeplyCapabilitiesApi {
  /** 提供一项能力；插件停用自动撤销。权限由 key 决定。 */
  provide<T extends object>(key: DeeplyCapKey, impl: T, options?: { priority?: number }): DeeplyDisposer;
  /** 取当前生效的实现；没有返回 null。 */
  get<T extends object = object>(key: DeeplyCapKey): Promise<T | null>;
}

interface DeeplyDataApi {
  characters: {
    /** @requires characters.read */
    list(): Promise<DeeplyCharacter[]>;
    /** @requires characters.read */
    get(id: string): Promise<DeeplyCharacter | null>;
    /** @requires characters.write */
    update(id: string, patch: Partial<DeeplyCharacter>): Promise<DeeplyCharacter>;
    /** 待补：创建/删除/导入。 */
    create?(character: Partial<DeeplyCharacter>): Promise<DeeplyCharacter>;
    remove?(id: string): Promise<void>;
  };
  memory: {
    /** @requires memory.read */
    list(options?: { characterId?: string; scope?: string }): Promise<DeeplyMemoryItem[]>;
    /** @requires memory.write */
    add(item: DeeplyMemoryInput): Promise<DeeplyMemoryItem>;
    /** @requires memory.write */
    remove(id: string): Promise<void>;
    /** 待补：编辑/合并。 */
    update?(id: string, patch: Partial<DeeplyMemoryItem>): Promise<DeeplyMemoryItem>;

    // ── 记忆 v1（2.3.0）。四个作用域、四层都走同一个入口 ──

    /** @requires memory.read；走 MemoryRecall，和界面搜索同一套打分。 */
    search(query: string | DeeplyMemoryQuery): Promise<DeeplyMemoryHit[]>;
    /** @requires memory.read；档案以外的卡。 */
    records(options?: {
      scope?: DeeplyMemScope;
      scopes?: DeeplyMemScope[];
      kinds?: DeeplyMemKind[];
      status?: 'active' | 'archived';
    }): Promise<DeeplyMemRecord[]>;
    /** @requires memory.read；没有档案返回 null。 */
    profile(scope: DeeplyMemScope): Promise<DeeplyMemProfile | null>;
    /** @requires memory.write；origin = plugin:<id>，同样受作用域与不变量约束。 */
    commit(ops: DeeplyMemoryOp[]): Promise<DeeplyCommitResult>;
    /** @requires memory.write；撤销一次 commit（含游标回退）。 */
    undo(token: string): Promise<boolean>;
  };
  /** @requires knowledge.write */
  knowledge: {
    bases(): Promise<DeeplyKnowledgeBase[]>;
    search(query: string, options?: {baseIds?: string[]}): Promise<DeeplyKnowledgeHit[]>;
    createBase(name: string): Promise<DeeplyKnowledgeBase>;
    addEntry(baseId: string, entry: {title: string; content: string}): Promise<DeeplyKnowledgeEntry | null>;
    removeEntry(baseId: string, entryId: string): Promise<void>;
    attach(chatId: string, baseId: string): Promise<void>;
    detach(chatId: string, baseId: string): Promise<void>;
  };
  chats: {
    /** @requires chats.read */
    list(options?: { characterId?: string; limit?: number; offset?: number }): Promise<DeeplyChatSummary[]>;
    /** @requires chat.read */
    get(id: string): Promise<DeeplyChat | null>;
    /** @requires chats.read */
    stats(options?: { characterId?: string }): Promise<DeeplyChatStats>;
  };
}

interface Deeply {
  /** 同步：当前插件。 */
  readonly plugin: DeeplyPluginInfo;
  /** 同步：宿主信息。 */
  readonly app: DeeplyAppInfo;
  /** 截断标记。 */
  readonly STOP: DeeplyStop;
  stop(value?: DeeplyJson): DeeplyStop;
  readonly ready: Promise<void>;

  /** 面板页专有；主 JS 里没有。 */
  readonly panel?: DeeplyPanelApi;

  /**
   * 监听事件。v1 的 beforeSend/afterReply/toggle/settingsChanged 照旧可用。
   * priority 大的先执行；同优先级内置插件先于第三方。
   */
  on<K extends keyof DeeplyEventMap>(
    event: K,
    fn: (payload: DeeplyEventMap[K]) => DeeplyMaybePromise<DeeplyEventReturn<K>>,
    options?: { priority?: number },
  ): void;

  tools: DeeplyToolsApi;
  commands: DeeplyCommandsApi;
  toggles: DeeplyTogglesApi;
  settings: DeeplySettingsApi;
  storage: DeeplyStorageApi;
  http: DeeplyHttpApi;
  chat: DeeplyChatApi;
  llm: DeeplyLlmApi;
  ui: DeeplyUiApi;
  appearance: DeeplyAppearanceApi;
  pets: DeeplyPetsApi;

  // ── v2 新增 ──
  capabilities: DeeplyCapabilitiesApi;
  prompt: DeeplyPromptApi;
  render: DeeplyRenderApi;
  slots: DeeplySlotsApi;
  pages: DeeplyPagesApi;
  shell: DeeplyShellApi;
  data: DeeplyDataApi;
}

/** 主 JS 里的全局对象。 */
declare const deeply: Deeply;

/** 面板页里的全局对象：同样的能力，但没有 on / tools / commands，多了 panel。 */
type DeeplyPanelGlobal = Omit<Deeply, 'on' | 'tools' | 'commands' | 'panel'> & {
  readonly panel: DeeplyPanelApi;
};
