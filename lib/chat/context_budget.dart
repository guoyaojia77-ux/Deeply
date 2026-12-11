const kSiteWindowTokens = 6000;

double estimateTokens(String text) {
  var tokens = 0.0;
  for (final rune in text.runes) {
    final wide =
        (rune >= 0x2E80 && rune <= 0x303F) ||
        (rune >= 0x3400 && rune <= 0x4DBF) ||
        (rune >= 0x4E00 && rune <= 0x9FFF) ||
        (rune >= 0xF900 && rune <= 0xFAFF) ||
        (rune >= 0xFF01 && rune <= 0xFF60) ||
        (rune >= 0xFFE0 && rune <= 0xFFE6) ||
        (rune >= 0x20000 && rune <= 0x323AF);
    tokens += wide ? 1 : .25;
  }
  return tokens;
}
