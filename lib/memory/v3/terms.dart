import 'stopwords.dart';

final _words = RegExp(r'[\u3400-\u9fff]+|[a-zA-Z0-9]+', unicode: true);
final _han = RegExp(r'^[\u3400-\u9fff]');

Iterable<({String word, int offset})> memoryTerms(String text) sync* {
  for (final match in _words.allMatches(text)) {
    final word = match[0]!.toLowerCase();
    if (!_han.hasMatch(word) || word.length == 1) {
      if (!kStopwords.contains(word)) yield (word: word, offset: match.start);
      continue;
    }
    for (var i = 0; i + 1 < word.length; i++) {
      final pair = word.substring(i, i + 2);
      if (!kStopwords.contains(pair)) yield (word: pair, offset: match.start + i);
    }
  }
}

String indexedTerms(String text) => memoryTerms(text).map((term) => term.word).join(' ');

String memorySnippet(String text, Set<String> terms) {
  final offset = memoryTerms(text).where((term) => terms.contains(term.word)).firstOrNull?.offset ?? 0;
  final runes = text.runes.toList();
  final character = text.substring(0, offset).runes.length;
  final from = (character - 80).clamp(0, runes.length);
  final to = (character + 80).clamp(from, runes.length);
  final selected = String.fromCharCodes(runes.getRange(from, to));
  return "${from > 0 ? '…' : ''}$selected${to < runes.length ? '…' : ''}";
}
