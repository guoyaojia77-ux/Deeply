import '../llm/model_source.dart';

/// Keep all earlier messages byte-for-byte stable. Merging into the final user
/// turn also works with platforms that require alternating roles.
List<LlmMessage> withTurnSupplement(List<LlmMessage> messages, Iterable<String> blocks) {
  final content = blocks.where((block) => block.trim().isNotEmpty).join('\n\n');
  if (content.isEmpty) return messages;
  final index = messages.lastIndexWhere((message) => message.role == 'user');
  if (index < 0) return messages;
  final user = messages[index];
  return [...messages]
    ..[index] = LlmMessage(
      'user',
      '<场外补充>\n$content\n</场外补充>\n\n${user.content}',
      images: user.images,
      serverToolCalls: user.serverToolCalls,
    );
}
