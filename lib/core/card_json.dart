import '../agent/card_parser.dart';

typedef CardParts = ({
  String before,
  Map<String, dynamic>? card,
  bool writing,
  String after,
});

bool hasActionCard(String text) => parseActionCards(text).isNotEmpty;

CardParts? splitCard(
  String text,
  RegExp fence,
  bool Function(Map<String, dynamic>) isValid,
) {
  final match = fence.firstMatch(text);
  if (match == null) return null;
  final closed = match.group(2) == '\x60\x60\x60';
  final json = closed ? repairCardJson(match.group(1)!) : null;
  return (
    before: text.substring(0, match.start).trim(),
    card: json != null && isValid(json) ? json : null,
    writing: !closed,
    after: closed ? text.substring(match.end).trim() : '',
  );
}

RegExp cardFence(String language) => RegExp(
  '\x60\x60\x60$language'
  r'[ \t]*\r?\n([\s\S]*?)(\x60{3}|$)',
);
