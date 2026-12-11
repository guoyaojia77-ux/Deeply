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
          : null;

  final UsageSummary latest, total;
  final int? legacyCachePercent;

  UsageSummary get reply =>
      UsageSummary(latest.requests.where((request) => !request.background));
  UsageSummary get background =>
      UsageSummary(latest.requests.where((request) => request.background));
}

String usageWords(int? count) {
  if (count == null) return '暂无';
  if (count < 10000) return '约 $count 字';
  return '约 ${(count / 10000).toStringAsFixed(1)} 万字';
}
