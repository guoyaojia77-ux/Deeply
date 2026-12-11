import 'deepseek_source.dart';
import 'model_source.dart';
import 'providers_table.dart';

/// One reported request, priced when it ran so changing models does not reprice history.
class RequestUsage {
  const RequestUsage({
    required this.input,
    this.cachedInput,
    this.output,
    this.background = false,
    this.amount,
    this.currency,
  });

  final int input;
  final int? cachedInput, output;
  final bool background;
  final double? amount;
  final String? currency;

  static RequestUsage? fromChunk(
    LlmChunk chunk, {
    TokenPrice? price,
    bool background = false,
  }) {
    final input = chunk.promptTokens;
    if (input == null || input < 0) return null;
    final cached = chunk.cachedTokens?.clamp(0, input);
    final output = chunk.completionTokens;
    double? amount;
    if (price != null &&
        output != null &&
        output >= 0 &&
        (cached != null || input == 0)) {
      final hit = cached ?? 0;
      amount =
          ((input - hit) * price.input +
              hit * price.cachedInput +
              output * price.output) /
          1000000;
    }
    return RequestUsage(
      input: input,
      cachedInput: cached,
      output: output,
      background: background,
      amount: amount,
      currency: amount == null ? null : price?.currency,
    );
  }

  Map<String, dynamic> toJson() => {
    'input': input,
    'cachedInput': ?cachedInput,
    'output': ?output,
    if (background) 'background': true,
    'amount': ?amount,
    'currency': ?currency,
  };

  factory RequestUsage.fromJson(Map<String, dynamic> json) => RequestUsage(
    input: json['input'] as int,
    cachedInput: json['cachedInput'] as int?,
    output: json['output'] as int?,
    background: json['background'] == true,
    amount: (json['amount'] as num?)?.toDouble(),
    currency: json['currency'] as String?,
  );
}

/// A stream may repeat the totals. Save the last usage frame once per request.
Stream<LlmChunk> trackUsage(
  Stream<LlmChunk> chunks, {
  required ModelSource source,
  required String model,
  bool background = false,
  DateTime? startedAt,
  void Function(RequestUsage)? onUsage,
}) async* {
  final price = source is DeepSeekSource
      ? source.priceFor(model, at: startedAt)
      : null;
  RequestUsage? usage;
  try {
    await for (final chunk in chunks) {
      usage =
          RequestUsage.fromChunk(chunk, price: price, background: background) ??
          usage;
      yield chunk;
    }
  } finally {
    if (usage != null) onUsage?.call(usage);
  }
}
