// 消息代码块与整条消息渲染（契约 §3、§9 M8）。负责人：反重力。
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'api.dart';

/// 消息渲染器列表（对应能力 `render.message`）。默认空列表，内核在 main.dart 里 override（GPT 接线）。
final renderersProvider = Provider<List<MessageRenderer>>((ref) => const []);

/// 监听 [renderersProvider]；测试里没有 ProviderScope 时安全退回空列表。
class MessageRenderScope extends StatelessWidget {
  const MessageRenderScope({super.key, required this.builder});
  final Widget Function(BuildContext context, List<MessageRenderer> renderers) builder;

  @override
  Widget build(BuildContext context) {
    ProviderContainer? container;
    try {
      container = ProviderScope.containerOf(context, listen: false);
    } catch (_) {}
    if (container == null) return builder(context, const []);
    return Consumer(builder: (ctx, ref, _) => builder(ctx, ref.watch(renderersProvider)));
  }
}

/// 找出匹配代码块语言 [lang] 的渲染器，按 `order` 升序、再按插件 `owner` 升序排列（M8）。
List<MessageRenderer> matchCodeBlockRenderers(List<MessageRenderer> renderers, String lang) {
  final target = lang.trim().toLowerCase();
  if (target.isEmpty || renderers.isEmpty) return const [];
  final matched = [
    for (final r in renderers)
      if (r.lang != null && r.lang!.trim().toLowerCase() == target) r,
  ];
  matched.sort(_compareRenderer);
  return matched;
}

/// 找出匹配整条消息的渲染器（未限定 lang 且 `matchMessage(text)` 返回 true）。
List<MessageRenderer> matchWholeMessageRenderers(List<MessageRenderer> renderers, String text,
  {String role = 'assistant'}
) {
  if (text.isEmpty || renderers.isEmpty) return const [];
  final matched = <MessageRenderer>[];
  for (final r in renderers) {
    if (r.lang != null && r.lang!.trim().isNotEmpty) continue;
    if (r is AsyncMessageRenderer && !(r as AsyncMessageRenderer).matchesRole(role)) continue;
    final matcher = r.matchMessage;
    if (matcher == null) continue;
    try {
      if (matcher(text)) matched.add(r);
    } catch (e, st) {
      debugPrint('MessageRenderer matchMessage error (${r.owner}): $e\n$st');
    }
  }
  matched.sort(_compareRenderer);
  return matched;
}

/// 尝试渲染代码块（```` ```lang ````）：
/// - 流式输出中或代码块尚未闭合：一律返回 null（按 markdown 显示）；
/// - 命中渲染器：按顺序尝试构建，抛错自动回退下一个或回退 markdown。
Widget? tryRenderCodeBlock(
  BuildContext context, {
  required List<MessageRenderer> renderers,
  required String lang,
  required String code,
  Widget Function()? fallback,
  String chatId = '',
  String messageId = '',
  bool streaming = false,
  bool closed = true,
}) {
  if (streaming || !closed) return null;
  final candidates = matchCodeBlockRenderers(renderers, lang);
  if (candidates.isEmpty) return null;
  final req = RenderRequest(text: code, lang: lang, chatId: chatId, messageId: messageId);
  return _render(context, candidates, req, fallback ?? () => const SizedBox.shrink());
}

/// 尝试用整条消息渲染器渲染消息：流式输出中一律返回 null，抛错自动回退。
Widget? tryRenderMessage(
  BuildContext context, {
  required List<MessageRenderer> renderers,
  required String text,
  String role = 'assistant',
  Widget Function()? fallback,
  String chatId = '',
  String messageId = '',
  bool streaming = false,
}) {
  if (streaming) return null;
  final candidates = matchWholeMessageRenderers(renderers, text, role: role);
  if (candidates.isEmpty) return null;
  final req = RenderRequest(text: text, chatId: chatId, messageId: messageId);
  return _render(context, candidates, req, fallback ?? () => const SizedBox.shrink());
}

int _compareRenderer(MessageRenderer a, MessageRenderer b) {
  final cmp = a.order.compareTo(b.order);
  return cmp != 0 ? cmp : a.owner.compareTo(b.owner);
}

abstract interface class AsyncMessageRenderer {
  bool matchesRole(String role);
  Widget render(BuildContext context, RenderRequest request, Widget Function() fallback);
}

Widget? _render(BuildContext context, List<MessageRenderer> renderers, RenderRequest request,
  Widget Function() fallback, [int start = 0]
) {
  for (var index = start; index < renderers.length; index++) {
    final renderer = renderers[index];
    try {
      if (renderer is AsyncMessageRenderer) {
        final next = index + 1;
        return (renderer as AsyncMessageRenderer).render(context, request,
          () => _render(context, renderers, request, fallback, next) ?? fallback());
      }
      return renderer.build(context, request);
    } catch (error) {
      debugPrint('MessageRenderer build error (${renderer.owner}): $error');
    }
  }
  return null;
}
