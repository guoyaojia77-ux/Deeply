import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/settings.dart';
import '../../llm/deepseek_source.dart';
import '../../llm/demo_source.dart';
import '../../llm/model_source.dart';
import '../../llm/providers.dart';
import '../api.dart';
import 'common.dart';

typedef PluginModelInfo = ({
  String id, String name, int? context, bool? vision, bool? tools,
});

abstract interface class PluginModelCatalog {
  Future<List<PluginModelInfo>> modelDetails();
}

String defaultProviderId(Ref ref) => ref.read(usesSiteProvider) ? 'site' : 'deepseek';

class SelectedLlmProvider extends Notifier<String?> {
  @override
  String? build() {
    try {
      return ref.watch(prefsProvider).getString('kernel.llmProvider');
    } catch (_) {
      return null;
    }
  }

  Future<void> select(String? id) async {
    state = id;
    final prefs = ref.read(prefsProvider);
    if (id == null) {
      await prefs.remove('kernel.llmProvider');
    } else {
      await prefs.setString('kernel.llmProvider', id);
    }
  }
}

final selectedLlmProviderIdProvider = NotifierProvider<SelectedLlmProvider, String?>(SelectedLlmProvider.new);
List<String> cachedModelsFor(Ref ref, String provider, ModelSource source) =>
    provider != defaultProviderId(ref) || source is PluginModelSource
    ? const []
    : ref.read(modelListProvider).value ?? const [];

String selectedProviderId(Ref ref) => ref.read(selectedLlmProviderIdProvider) ?? defaultProviderId(ref);

LlmProvider? findLlmProvider(Kernel k, String id) =>
    k.caps.all<LlmProvider>(CapKey.llmProviders).where((provider) => provider.id == id).firstOrNull;

ModelSource activeModelSource(Kernel k, Ref ref) {
  final provider = findLlmProvider(k, selectedProviderId(ref));
  if (provider is BuiltinLlmProvider) return provider.source;
  return provider == null ? const UnavailableModelSource() : PluginModelSource(provider);
}

KernelPlugin modelPlugin(Ref ref, String id, String name) => BuiltinPlugin('builtin.$id', name, (k) {
  k.caps.contribute(CapKey.llmProviders, BuiltinLlmProvider(ref, id, name, k.owner), owner: k.owner);
});

class BuiltinLlmProvider implements LlmProvider {
  BuiltinLlmProvider(this.ref, this.id, this.name, this.owner);
  final Ref ref;
  @override
  final String id, name, owner;

  ModelSource get source {
    if (id == defaultProviderId(ref)) return ref.read(modelSourceProvider);
    if (id == 'site') return ref.read(siteModelSourceProvider) ?? const UnavailableModelSource();
    return ref.read(officialModelSourceProvider) ?? DemoSource();
  }

  @override
  Future<List<String>> models() =>
      id == defaultProviderId(ref) ? ref.read(modelListProvider.future) : source.listModels();

  @override
  Stream<LlmChunk> chat(RequestDraft request, {required List<LlmMessage> messages, required CancelToken cancel}) =>
      send(source, request, messages: messages, cancel: cancel);

  Stream<LlmChunk> send(
    ModelSource source,
    RequestDraft request, {
    required List<LlmMessage> messages,
    required CancelToken cancel,
  }) {
    final effort = request.params['effort'];
    final webSearch = id == 'deepseek' && request.nativeWeb;
    if (source is DeepSeekSource) {
      return source.chat(
        messages,
        model: request.model,
        effort: effort is String ? effort : null,
        cancel: cancel,
        webSearch: webSearch,
        tools: request.tools,
        params: request.params,
      );
    }
    return source.chat(
      messages,
      model: request.model,
      effort: effort is String ? effort : null,
      cancel: cancel,
      webSearch: webSearch,
      tools: request.tools,
    );
  }
}

class PluginModelSource implements ModelSource {
  PluginModelSource(this.provider, {this.chatId = '', this.mode = 'ask', this.characterId});
  final LlmProvider provider;
  final String chatId, mode;
  final String? characterId;

  @override
  bool get isDemo => false;
  @override
  String get label => provider.name;
  @override
  Future<List<String>> listModels() => provider.models();
  @override
  Stream<LlmChunk> chat(
    List<LlmMessage> messages, {
    required String model,
    required String? effort,
    required CancelToken cancel,
    bool webSearch = false,
    List<Map<String, dynamic>> tools = const [],
  }) => provider.chat(
    RequestDraft(
      chatId: chatId,
      mode: mode,
      characterId: characterId,
      provider: provider.id,
      model: model,
      params: {'effort': effort},
      tools: [...tools],
    ),
    messages: messages,
    cancel: cancel,
  );
}

class UnavailableModelSource implements ModelSource {
  const UnavailableModelSource();
  @override
  bool get isDemo => true;
  @override
  String get label => '模型来源已关闭';
  @override
  Future<List<String>> listModels() async => [];
  @override
  Stream<LlmChunk> chat(
    List<LlmMessage> messages, {
    required String model,
    required String? effort,
    required CancelToken cancel,
    bool webSearch = false,
    List<Map<String, dynamic>> tools = const [],
  }) => Stream.error(const LlmError('模型来源已关闭', fixHint: '请选择可用的模型来源'));
}
