import '../data/models.dart';
import '../llm/request_usage.dart';

class UsageSummary {
  UsageSummary(Iterable<RequestUsage> requests) : requests = requests.toList();

  final List<RequestUsage> requests;

  int get input => requests.fold(0, (total, usage) => total + usage.input);
  int? get cachedInput => _knownSum((usage) => usage.cachedInput);
  int? get output => _knownSum((usage) => usage.output);

  int? get cachePercent {
    final cached = cachedInput;
    return cached == null || input == 0 ? null : (100 * cached / input).round();
  }

  int? _knownSum(int? Function(RequestUsage) read) {
    if (requests.isEmpty) return null;
    var total = 0;
    for (final usage in requests) {
      final value = read(usage);
      if (value == null) return null;
      total += value;
    }
    return total;
  }

  String? get estimatedCost {
    if (requests.isEmpty) return null;
    final amounts = <String, double>{};
    for (final usage in requests) {
      final amount = usage.amount;
      final currency = usage.currency;
      if (amount == null || currency == null) return null;
      amounts.update(
        currency,
        (total) => total + amount,
        ifAbsent: () => amount,
      );
    }
    return amounts.entries
        .map((item) {
          final symbol = item.key == 'CNY' ? '¥' : 'US\$';
          final value = item.value
              .toStringAsFixed(6)
              .replaceFirst(RegExp(r'\.?0+$'), '');
          return '约 $symbol$value';
        })
        .join(' + ');
  }
}

class ChatUsageSummary {
  ChatUsageSummary(Chat chat)
    : latest = UsageSummary(
        chat.messages.reversed
                .where((m) => m.role == 'assistant')
                .firstOrNull
                ?.versions
                .last
                .usage ??
            const [],
      ),
      total = UsageSummary(
        chat.messages
            .expand((m) => m.versions)
            .expand((version) => version.usage),
      ),
      legacyCachePercent = chat.promptTokens > 0
          ? (100 * chat.cachedTokens / chat.promptTokens).round()
          : null,
      hasReply = chat.messages.any((m) => m.role == 'assistant');

  final UsageSummary latest, total;
  final int? legacyCachePercent;

  /// 这段对话里有没有回复过。回复过但中转站没报用量时，用量那一行也要显示（写「未检测到」），不能整行消失。
  final bool hasReply;

  /// 「缓存命中」后面那段：中转站没报缓存就写未检测到。
  String get cacheHitText {
    final hit = reply.cachePercent ?? (total.requests.isEmpty ? legacyCachePercent : null);
    return hit == null ? kUsageUnknown : '$hit%';
  }

  /// 「本轮消耗」：能算出价钱（且 [showCost]）就写价钱，否则写字数；中转站什么都没报就写未检测到。
  String consumedText({required bool showCost}) {
    final r = reply;
    if (r.requests.isEmpty) return kUsageUnknown;
    final cost = showCost ? r.estimatedCost : null;
    if (cost != null) return cost;
    final out = r.output;
    if (out == null) return '输入${usageWords(r.input)}，输出$kUsageUnknown';
    return usageWords(r.input + out);
  }

  UsageSummary get reply =>
      UsageSummary(latest.requests.where((request) => !request.background));
  UsageSummary get background =>
      UsageSummary(latest.requests.where((request) => request.background));
}

/// 中转站没在回复里报用量（或没报某一项）时显示的字样。
const kUsageUnknown = '--（未检测到）';

String usageWords(int? count) {
  if (count == null) return kUsageUnknown;
  if (count < 10000) return '约 $count 字';
  return '约 ${(count / 10000).toStringAsFixed(1)} 万字';
}
