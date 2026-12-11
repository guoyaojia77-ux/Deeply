import 'dart:async';

import 'model_catalog.dart';
import 'model_source.dart';

/// 没填钥匙时的演示：不联网，逐字吐一段固定回答，用来看手感。
class DemoSource implements ModelSource {
  @override
  String get label => '演示模式';
  @override
  bool get isDemo => true;

  @override
  Future<List<String>> listModels() async => fallbackModels;

  @override
  Stream<LlmChunk> chat(
    List<LlmMessage> messages, {
    required String model,
    required String? effort,
    required CancelToken cancel,
    bool webSearch = false,
    List<Map<String, dynamic>> tools = const [],
  }) async* {
    final think = effort != null;
    final q = messages.lastWhere((m) => m.role == 'user', orElse: () => const LlmMessage('user', '')).content;
    if (think) {
      final r =
          '用户问的是「${q.length > 20 ? '${q.substring(0, 20)}…' : q}」。这是演示模式，没有真的联网。我先假装想一想：先给结论，再分几点说清楚，最后提醒去设置里填钥匙。';
      for (final ch in r.split('')) {
        if (cancel.cancelled) return;
        await Future.delayed(const Duration(milliseconds: 18));
        yield LlmChunk(reasoning: ch);
      }
    }
    const a =
        '这是**演示模式**，现在没有联网，回答是写死的。\n\n'
        '想真的聊起来，只要两步：\n'
        '1. 打开左上角的菜单，点「设置」\n'
        '2. 把 DeepSeek 的钥匙粘贴进去，点「保存并检测」\n\n'
        '检测通过以后，你问的每个问题都会由 DeepSeek 一个字一个字地回答。';
    for (final ch in a.split('')) {
      if (cancel.cancelled) return;
      await Future.delayed(const Duration(milliseconds: 24));
      yield LlmChunk(content: ch);
    }
  }
}
