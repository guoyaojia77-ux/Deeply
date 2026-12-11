import '../data/models.dart';

/// 在一段对话里找关键词：先看标题，再从最新的消息往回翻。
/// 没找到返回 null；在消息里找到时带一小段上下文和那条消息的 id，点了能直接跳过去。
({String? snippet, String? msgId})? matchChat(Chat c, String title, String query) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return (snippet: null, msgId: null);
  if (title.toLowerCase().contains(q)) return (snippet: null, msgId: null);
  for (final m in c.messages.reversed) {
    final text = m.content.replaceAll(RegExp(r'\s+'), ' ');
    final i = text.toLowerCase().indexOf(q);
    if (i < 0) continue;
    final from = i > 12 ? i - 12 : 0;
    final to = (i + q.length + 40).clamp(0, text.length);
    return (snippet: '${from > 0 ? '…' : ''}${text.substring(from, to).trim()}', msgId: m.id);
  }
  return null;
}
