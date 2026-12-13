import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../chat/markdown_lite.dart';
import '../../core/settings.dart';
import '../../llm/model_catalog.dart';
import '../../llm/model_source.dart';
import '../../llm/providers.dart';
import '../../llm/web_search.dart';
import '../api.dart';
import '../kernel.dart';
import 'actions.dart';
import 'common.dart';
import 'context_budget.dart';
import 'memory_compat.dart';
import 'memory_consolidate.dart';
import 'memory_pipeline.dart';
import 'memory_recall.dart';
import 'memory_store.dart';
import 'models.dart';
import 'prompt.dart';
import 'self_dev.dart';
import 'shell.dart';

final promptClockProvider = Provider<DateTime Function()>((ref) => DateTime.now);

void registerBuiltins(KernelImpl kernel, Ref ref) {
  for (final plugin in [
    modelPlugin(ref, 'deepseek', 'DeepSeek'),
    modelPlugin(ref, 'site', '站点账户'),
    promptCorePlugin(ref),
    skillsPlugin(ref),
    actionCardsPlugin(ref),
    selfDevPlugin(ref),
    MemoryStorePlugin(ref),
    memoryConsolidatePlugin(),
    memoryRecallPlugin(),
    contextBudgetPlugin(),
    memoryPipelinePlugin(ref),
    memoryCompatPlugin(),
    _nativeWebPlugin(ref),
    _todayPlugin(ref),
    builtinPagesPlugin(ref),
    builtinShellPlugin(ref),
    const KeyboardFollowPlugin(),
    BuiltinPlugin('builtin.markdown', 'Markdown 排版', (k) {
      k.caps.contribute(
        CapKey.renderMessage,
        MessageRenderer(
          owner: k.owner,
          order: 1000,
          build: (_, req) => MarkdownLite(req.text, fontSize: ref.read(settingsProvider).fontSize),
        ),
        owner: k.owner,
        order: 1000,
      );
    }),
  ]) {
    kernel.register(plugin);
  }
}

/// 打字时对话跟着上移：点输入框弹出键盘时，把正在看的内容和键盘一起平滑顶上去，收起键盘再落回来。
/// 关掉这个插件，列表就原地不动。
class KeyboardFollowPlugin implements KernelPlugin {
  const KeyboardFollowPlugin();
  @override
  String get id => 'builtin.keyboard.follow';
  @override
  String get name => '打字时对话跟着上移';
  @override
  String get description => '点输入框弹出键盘时，正在看的内容跟着一起往上挪，不被键盘挡住';
  @override
  void apply(Kernel k) => k.caps.provide<ChatViewportFollow>(CapKey.chatViewportFollow, const _KeepBottomInView(), owner: k.owner);
}

/// 让可视区底边对着的那一行留在原处：底边往上挪多少，列表就往上滚多少。
/// 键盘动画每帧报一次位移，逐帧跟随，所以和宠物一样是平滑的。
class _KeepBottomInView implements ChatViewportFollow {
  const _KeepBottomInView();
  @override
  double? follow({required double pixels, required double shift}) => shift.abs() < .5 ? null : pixels + shift;
}

bool nativeWebAvailable(Kernel k, Ref ref, String provider) =>
    provider == 'deepseek' &&
    k.caps.get<WebService>(CapKey.web) is NativeWeb &&
    ref.read(settingsProvider).webSearch &&
    ref.read(canSearchWebProvider);

KernelPlugin _nativeWebPlugin(Ref ref) => BuiltinPlugin('builtin.native-web', '原生联网', (k) {
  k.caps.provide(CapKey.web, NativeWeb(k), owner: k.owner, priority: -100);
  k.events.on(Ev.requestBuild, (payload) {
    if (payload is RequestDraft) payload.nativeWeb = nativeWebAvailable(k, ref, payload.provider);
    return null;
  }, owner: k.owner);
});

class NativeWeb implements WebService {
  NativeWeb(this.k);
  final Kernel k;

  @override
  Future<List<WebHit>> search(String query) async {
    final provider = findLlmProvider(k, 'deepseek');
    if (provider == null) return [];
    final model = fallbackModels.firstWhere(supportsWebSearch);
    final request = RequestDraft(chatId: '', mode: 'ask', provider: provider.id, model: model, nativeWeb: true);
    final progress = WebSearchProgress();
    List<dynamic>? steps;
    await for (final chunk in provider.chat(request, messages: [LlmMessage('user', query)], cancel: CancelToken())) {
      if (chunk.serverToolCalls != null) steps = chunk.serverToolCalls;
      if (chunk.webToolEvent case final event?) progress.apply(event);
    }
    return [
      for (final source in (steps == null ? progress.sources : WebSources.fromSteps(steps)).items)
        WebHit(url: source.url.toString(), title: source.title, site: source.site),
    ];
  }
}

KernelPlugin _todayPlugin(Ref ref) => BuiltinPlugin('builtin.today', '今天日期', (k) {
  addBuiltinSegments(
    k,
    'today',
    20,
    (_) => [builtinSegment(k.owner, 'today', todayContext(ref.read(promptClockProvider)()))],
    where: 'supplement',
  );
});

void addToday(Kernel k, RequestDraft draft) {
  if (draft.supplements.any((part) => part.id == 'builtin.today.today')) return;
  final producer = k.caps
      .all<SegmentProducer>(CapKey.promptSegments)
      .where((item) => item.owner == 'builtin.today')
      .firstOrNull;
  if (producer == null) return;
  final index = draft.supplements.indexWhere((part) => part.owner != 'builtin.knowledge');
  final parts = producer.produce(SegmentContext(chatId: draft.chatId, mode: draft.mode, userText: '', end: 0));
  if (parts is List<Segment>) draft.supplements.insertAll(index < 0 ? draft.supplements.length : index, parts);
}
