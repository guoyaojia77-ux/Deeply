/// 「模型来源」接口。今天有 DeepSeek 官方和演示两种实现；
/// 以后加中转站，就是多一种实现，对话页不用改。
library;

import 'web_search.dart';

class LlmMessage {
  const LlmMessage(
    this.role,
    this.content, {
    this.images = const [],
    this.serverToolCalls,
    this.toolCalls,
    this.toolCallId,
    this.reasoning,
  });
  final String role; // system / user / assistant / tool
  final String content;
  final List<String> images; // data:image/jpeg;base64,…
  final List<dynamic>? serverToolCalls;

  /// 插件工具：assistant 发起的调用（OpenAI tool_calls 格式）。
  final List<Map<String, dynamic>>? toolCalls;

  /// 插件工具：role=tool 时对应哪次调用。
  final String? toolCallId;

  /// 工具轮里 assistant 的思考过程（DeepSeek 思考模式下要原样带回）。
  final String? reasoning;
  LlmMessage withImages(List<String> imgs) => LlmMessage(
    role,
    content,
    images: imgs,
    serverToolCalls: serverToolCalls,
    toolCalls: toolCalls,
    toolCallId: toolCallId,
    reasoning: reasoning,
  );
  Map<String, dynamic> toJson() => images.isEmpty
      ? {
          'role': role,
          'content': content,
          if (role == 'assistant') 'server_tool_calls': ?serverToolCalls,
          if (role == 'assistant' && toolCalls != null) 'tool_calls': toolCalls,
          if (role == 'assistant' && toolCalls != null && reasoning != null) 'reasoning_content': reasoning,
          if (role == 'tool') 'tool_call_id': ?toolCallId,
        }
      : {
          'role': role,
          'content': [
            if (content.isNotEmpty) {'type': 'text', 'text': content},
            for (final u in images)
              {
                'type': 'image_url',
                'image_url': {'url': u},
              },
          ],
        };
}

/// 流里的一小段：思考过程或正文。
class LlmChunk {
  const LlmChunk({
    this.reasoning = '', this.content = '', this.webToolEvent, this.serverToolCalls, this.annotations,
    this.promptTokens, this.cachedTokens, this.completionTokens, this.reasoningTokens, this.toolCallDeltas,
  });

  /// 插件工具调用的增量（delta.tool_calls 原样），由调用方按 index 拼起来。
  final List<dynamic>? toolCallDeltas;
  final int? promptTokens, cachedTokens, completionTokens, reasoningTokens;
  final String reasoning;
  final String content;
  final WebToolEvent? webToolEvent;
  final List<dynamic>? serverToolCalls;
  final List<dynamic>? annotations;
}

/// 已经翻译成人话的错误。
class LlmError implements Exception {
  const LlmError(this.message, {this.fixHint, this.debugCause, this.canRecharge = false});
  final String message;
  final bool canRecharge;
  final String? fixHint; // 「去设置里检查钥匙」之类
  /// Original exception available in debug builds.
  final Object? debugCause;
  @override
  String toString() => message;
}

class ContentFilteredError extends LlmError {
  const ContentFilteredError() : super('这个问题没法回答');
}

/// 用来中途停下生成。
class CancelToken {
  bool _cancelled = false;
  final _listeners = <void Function()>[];
  bool get cancelled => _cancelled;
  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    final listeners = _listeners.toList();
    _listeners.clear();
    for (final listener in listeners) {
      listener();
    }
  }

  void Function() onCancel(void Function() listener) {
    if (_cancelled) {
      listener();
      return () {};
    }
    _listeners.add(listener);
    return () => _listeners.remove(listener);
  }
}

abstract class ModelSource {
  String get label; // 顶栏小字，比如「DeepSeek」「演示模式」
  bool get isDemo;

  /// 这把钥匙能用的模型名。
  Future<List<String>> listModels();

  /// effort 为 null 表示关掉思考；否则是 low / high / max。
  Stream<LlmChunk> chat(
    List<LlmMessage> messages, {
    required String model,
    required String? effort,
    required CancelToken cancel,
    bool webSearch = false,
    List<Map<String, dynamic>> tools = const [],
  });
}

/// 把流里零散的 tool_calls 增量按 index 拼成完整调用。
class ToolCallAccumulator {
  final _calls = <int, Map<String, dynamic>>{};

  bool get isEmpty => _calls.isEmpty;

  void add(List<dynamic> deltas) {
    for (final d in deltas) {
      if (d is! Map) continue;
      final index = d['index'] is int ? d['index'] as int : _calls.length;
      final call = _calls.putIfAbsent(index, () => {'id': '', 'type': 'function', 'name': '', 'arguments': ''});
      if (d['id'] is String && (d['id'] as String).isNotEmpty) call['id'] = d['id'];
      final fn = d['function'];
      if (fn is Map) {
        if (fn['name'] is String) call['name'] = '${call['name']}${fn['name']}';
        if (fn['arguments'] is String) call['arguments'] = '${call['arguments']}${fn['arguments']}';
      }
    }
  }

  /// [(id, name, arguments)]，按 index 排好；没有 id 的补一个。
  List<({String id, String name, String arguments})> get calls {
    final keys = _calls.keys.toList()..sort();
    return [
      for (final k in keys)
        if ('${_calls[k]!['name']}'.isNotEmpty)
          (
            id: '${_calls[k]!['id']}'.isEmpty ? 'call_$k' : '${_calls[k]!['id']}',
            name: '${_calls[k]!['name']}',
            arguments: '${_calls[k]!['arguments']}',
          ),
    ];
  }
}
