// 「摸一摸」判定：1.2 秒内连点 ≥3 下算一轮，之后 1.1 秒内每点一下继续算。
//
// 思思（sisi.dart）和所有宠物（pet_layer.dart）共用同一套规则，避免两处阈值漂移。
class PettingDetector {
  PettingDetector({this.windowMs = 1200, this.holdMs = 1100});

  /// 连点窗口：这么多毫秒内点够 [threshold] 下才算「摸」。
  final int windowMs;

  /// 摸到之后，每点一下把这一轮延长这么多毫秒。
  final int holdMs;

  static const threshold = 3;

  final List<double> _taps = [];
  double _until = 0;
  int _count = 0;

  /// 本轮已经点到第几下（未触发时是窗口里的点击数，触发后从 3 起累加）。
  int get count => _count;

  /// 在 [nowMs] 这一刻算不算「正在被摸」。
  bool isPetting(double nowMs) => nowMs < _until;

  /// 记一次轻点。返回本轮第几下；还没到 3 下返回 0。
  int tap(double nowMs) {
    _taps.removeWhere((tap) => nowMs - tap > windowMs);
    _taps.add(nowMs);
    if (nowMs < _until) {
      // 上一轮还没结束：不管窗口里剩几下，这一下继续算。
      _count += 1;
    } else if (_taps.length >= threshold) {
      _count = _taps.length;
    } else {
      _count = _taps.length;
      return 0;
    }
    _until = nowMs + holdMs;
    return _count;
  }

  /// 清空（换宠物、重新开始一轮时用）。
  void reset() {
    _taps.clear();
    _until = 0;
    _count = 0;
  }
}
