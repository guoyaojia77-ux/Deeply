import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:http/http.dart' as http;

/// 让异常自己声明「这次失败值不值得再试一次」。
///
/// 只有网络抖动和服务端临时繁忙才重试；钥匙错、参数错、额度不足这类
/// 重试一万次也不会好的错误必须立刻原样抛出去。
abstract class RetrySignal {
  bool get shouldRetry;
}

/// 指数退避策略。默认 3 次尝试：600ms → 1.2s → 2.4s，带 ±20% 抖动，封顶 4 秒。
class RetryPolicy {
  const RetryPolicy({
    this.maxAttempts = 3,
    this.baseDelay = const Duration(milliseconds: 600),
    this.maxDelay = const Duration(seconds: 4),
    this.multiplier = 2,
    this.jitter = true,
  });

  /// 含首次在内的总尝试次数。1 表示不重试。
  final int maxAttempts;
  final Duration baseDelay;
  final Duration maxDelay;
  final double multiplier;
  final bool jitter;

  Duration delayFor(int attempt) {
    final raw = baseDelay.inMilliseconds * math.pow(multiplier, attempt).toDouble();
    final capped = raw.clamp(0, maxDelay.inMilliseconds).toDouble();
    final ms = jitter ? capped * (0.8 + math.Random().nextDouble() * 0.4) : capped;
    return Duration(milliseconds: ms.round());
  }
}

const defaultRetryPolicy = RetryPolicy();

/// 一次请求结束后、下一次开始前调用的钩子。
typedef OnRetry = void Function(int attempt, Object error, Duration delay);

/// 哪些错误值得重试：异常自己说了算，没实现 [RetrySignal] 的按传输层错误认。
bool isTransientError(Object e) {
  if (e is RetrySignal) return e.shouldRetry;
  if (e is TimeoutException || e is SocketException || e is HandshakeException) return true;
  if (e is http.ClientException) return true;
  return false;
}

/// 给一次性请求包一层重试。
///
/// [retryIf] 覆盖默认判定；[onRetry] 用来打日志或给界面反馈。
/// 最后一次失败原样抛出，调用方看到的仍是已经翻成人话的错误。
Future<T> withRetry<T>(
  Future<T> Function() task, {
  RetryPolicy policy = defaultRetryPolicy,
  bool Function(Object error)? retryIf,
  OnRetry? onRetry,
}) async {
  final judge = retryIf ?? isTransientError;
  for (var attempt = 0; attempt < policy.maxAttempts; attempt++) {
    try {
      return await task();
    } catch (e) {
      final last = attempt == policy.maxAttempts - 1;
      if (last || !judge(e)) rethrow;
      final delay = policy.delayFor(attempt);
      onRetry?.call(attempt + 1, e, delay);
      await Future<void>.delayed(delay);
    }
  }
  // 上面每轮要么 return 要么 rethrow；走到这里只可能是 maxAttempts <= 0。
  throw StateError('RetryPolicy.maxAttempts 必须大于 0');
}
