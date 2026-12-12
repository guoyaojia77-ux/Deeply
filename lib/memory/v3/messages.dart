import '../../agent/card_parser.dart';
import '../../data/models.dart';
import '../../kernel/memory_api.dart';
import 'branches.dart';

final _inlineKey = RegExp(r'\b(?:sk-|AIza|gh[pousr]_|xox[baprs]-)[A-Za-z0-9_-]{8,}');

bool isMemoryMessage(Msg message) =>
    message.error == null && (message.role == 'user' || message.content.isNotEmpty);

String memoryMessageText(Msg message) {
  final raw = message.toPromptMessage().content.replaceAll(_inlineKey, '［已隐藏］');
  if (message.role == 'assistant') {
    final text = StringBuffer();
    var start = 0;
    for (final card in parseActionCards(raw)) {
      text.write(raw.substring(start, card.start));
      start = card.end;
    }
    text.write(raw.substring(start));
    return stripBranchMarkers(text.toString()).trim();
  }
  final images = message.images.isEmpty ? '' : '\n［图片 ${message.images.length} 张］';
  return '$raw$images';
}

List<({String id, String role, String text, DateTime at})> memoryIndex(Chat chat) => [
  for (final message in chat.messages.where(isMemoryMessage))
    (id: message.id, role: message.role, text: memoryMessageText(message), at: message.at),
];

String? coveredThrough(List<String> messages, List<Episode> episodes) {
  final indexes = {for (var i = 0; i < messages.length; i++) messages[i]: i};
  final ranges = <({int from, int to})>[];
  for (final episode in episodes) {
    final from = indexes[episode.fromMsgId] ?? (episode.legacy ? 0 : -1);
    final to = indexes[episode.toMsgId] ?? -1;
    if (from >= 0 && to >= from) ranges.add((from: from, to: to));
  }
  ranges.sort((a, b) => a.from.compareTo(b.from));
  var end = -1;
  for (final range in ranges) {
    if (range.from > end + 1) break;
    if (range.to > end) end = range.to;
  }
  return end < 0 ? null : messages[end];
}

