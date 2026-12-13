import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show FrameTiming, PlatformDispatcher;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener, WidgetsBinding;
import 'package:path_provider/path_provider.dart';

/// 报错检测的记录本：只记「App 自己出了什么状况」，不记任何内容。
///
/// 记什么：未捕获的异常（类型 + 一行说明 + 代码位置）、严重卡帧、每轮回复的耗时与结局
/// （正常 / 出错 / 卡住没字 / 中途断 / App 退出时还没结束）、前后台切换。
/// 不记什么：消息文字、角色设定、记忆、钥匙、账户——异常说明里万一带了长文本或钥匙样的串，
/// 由 [scrub] 抹掉；报告生成后用户能先全文预览再决定发不发。
///
/// 写在 App 支持目录的 diag/log.jsonl，最多留最近 [_keep] 条。出错那一条同步写盘并 flush，
/// 进程紧接着崩掉也留得下。
class DiagLog {
  DiagLog._(this._dir);

  static DiagLog? _instance;
  static DiagLog? get instance => _instance;

  static const _keep = 400;
  static final _startedAt = DateTime.now();

  final Directory _dir;
  File get _file => File('${_dir.path}/log.jsonl');
  File get _openTurnFile => File('${_dir.path}/turn_open.json');

  /// 本次运行的统计，生成报告时读。
  final stats = DiagStats();
  int? coldStartMs;

  /// main() 最先调：之后发生的异常都会记下来。装不上（比如存储坏了）就不记，App 照常跑——
  /// 记录本只是旁观者，不能反过来拖垮 App。装不上的原因留在 [installError]，报告里如实写。
  static String? installError;

  static Future<void> install() async {
    // Dart 的静态 final 是第一次读才初始化：这里先读一次，把「启动时刻」钉在 main() 开头，
    // 否则要等首帧回调才初始化，冷启动耗时永远显示 0 ms（第一份用户报告里就是这样）。
    _startedAt;
    try {
      final support = await getApplicationSupportDirectory();
      final dir = Directory('${support.path}/diag');
      await dir.create(recursive: true);
      final log = DiagLog._(dir);
      log._trim();
      log._checkUnfinishedTurn();
      _instance = log;
      log._hook();
      log.event('start', '启动');
    } catch (e) {
      installError = '${e.runtimeType}: ${scrub('$e')}';
    }
  }

  // ───────────── 记录 ─────────────

  /// 一般事件：kind 是机器可读的类别，text 已经是人话（调用方自己保证不含内容）。
  void event(String kind, String text, {bool flush = false}) =>
      _append({'t': DateTime.now().millisecondsSinceEpoch, 'k': kind, 'm': text}, flush: flush);

  /// 异常：只留类型、抹过的首行说明、前 20 帧代码位置。
  void error(String where, Object error, StackTrace? stack) {
    stats.errors++;
    _append({
      't': DateTime.now().millisecondsSinceEpoch,
      'k': 'error',
      'w': where,
      'type': error.runtimeType.toString(),
      'm': describe(error),
      if (stack != null) 's': _frames(stack),
    }, flush: true);
  }

  /// 已读出的全部记录（旧 → 新）。
  List<Map<String, Object?>> entries() {
    final f = _file;
    if (!f.existsSync()) return const [];
    final out = <Map<String, Object?>>[];
    for (final line in f.readAsLinesSync()) {
      if (line.trim().isEmpty) continue;
      try {
        out.add((jsonDecode(line) as Map).cast<String, Object?>());
      } catch (_) {
        // 断电写了半行：跳过这一行，其余照读
      }
    }
    return out;
  }

  /// 「清空记录」：用户发完报告想重新开始观察时用。
  void clear() {
    if (_file.existsSync()) _file.writeAsStringSync('');
    stats.reset();
    event('clear', '已清空之前的记录');
  }

  void _append(Map<String, Object?> entry, {bool flush = false}) {
    try {
      final raf = _file.openSync(mode: FileMode.append);
      try {
        raf.writeStringSync('${jsonEncode(entry)}\n');
        if (flush) raf.flushSync();
      } finally {
        raf.closeSync();
      }
      if (++_sinceTrim >= 100) _trim();
    } catch (_) {
      // 写不进去（存储满等）：记录本不能因为自己出错再抛异常，否则会和 onError 互相递归
    }
  }

  int _sinceTrim = 0;

  void _trim() {
    _sinceTrim = 0;
    final f = _file;
    if (!f.existsSync()) return;
    final lines = f.readAsLinesSync();
    if (lines.length <= _keep) return;
    f.writeAsStringSync('${lines.sublist(lines.length - _keep).join('\n')}\n');
  }

  // ───────────── 挂钩 ─────────────

  void _hook() {
    final previousFlutter = FlutterError.onError;
    FlutterError.onError = (details) {
      error(details.library ?? 'flutter', details.exception, details.stack);
      previousFlutter?.call(details);
    };
    final previousPlatform = PlatformDispatcher.instance.onError;
    PlatformDispatcher.instance.onError = (e, st) {
      error('未捕获', e, st);
      return previousPlatform?.call(e, st) ?? false;
    };
    SchedulerBinding.instance.addTimingsCallback(_onTimings);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      coldStartMs = DateTime.now().difference(_startedAt).inMilliseconds;
      event('ready', '首屏出来了，用时 $coldStartMs ms');
    });
    // 监听器构造时就挂到 WidgetsBinding 上，整个进程都在，不用另外存
    AppLifecycleListener(
      onPause: () {
        _flushJank();
        event('pause', '切到后台（${stats.foregroundLine()}）', flush: true);
        stats.resetForeground();
      },
      onResume: () => event('resume', '回到前台'),
      onDetach: () => event('detach', '界面被系统销毁', flush: true),
    );
  }

  // 卡帧：单帧超过 700ms 记一条（3 秒内连续的合并成一条），其余只计数。
  int _jankCount = 0, _jankMax = 0, _jankBuild = 0, _jankRaster = 0;
  Timer? _jankTimer;

  void _onTimings(List<FrameTiming> timings) {
    for (final t in timings) {
      final total = t.totalSpan.inMilliseconds;
      stats.frame(total);
      if (total < 700) continue;
      _jankCount++;
      if (total > _jankMax) {
        _jankMax = total;
        _jankBuild = t.buildDuration.inMilliseconds;
        _jankRaster = t.rasterDuration.inMilliseconds;
      }
      _jankTimer?.cancel();
      _jankTimer = Timer(const Duration(seconds: 3), _flushJank);
    }
  }

  void _flushJank() {
    _jankTimer?.cancel();
    if (_jankCount == 0) return;
    event('jank', '界面卡住：$_jankCount 帧超过 0.7 秒，最长 $_jankMax ms'
        '（排版 $_jankBuild ms / 绘制 $_jankRaster ms）');
    _jankCount = _jankMax = _jankBuild = _jankRaster = 0;
  }

  // ───────────── 回复 ─────────────

  /// 一轮回复开始。开始时在盘上留个记号，正常结束就擦掉；
  /// 下次启动还看得到记号 = 上次回复没结束 App 就没了（闪退或被杀）。
  DiagTurn turn(String mode) {
    final turn = DiagTurn._(this, mode);
    try {
      _openTurnFile.writeAsStringSync(jsonEncode({'t': turn._t0.millisecondsSinceEpoch, 'mode': mode}), flush: true);
    } catch (_) {}
    return turn;
  }

  void _checkUnfinishedTurn() {
    final f = _openTurnFile;
    if (!f.existsSync()) return;
    try {
      final m = jsonDecode(f.readAsStringSync()) as Map;
      final at = DateTime.fromMillisecondsSinceEpoch(m['t'] as int);
      event('turn.lost', '上次有一轮回复（${m['mode']}）在 ${fmtTime(at)} 开始，没结束 App 就退出了', flush: true);
    } catch (_) {}
    try {
      f.deleteSync();
    } catch (_) {}
  }

  // ───────────── 工具 ─────────────

  static List<String> _frames(StackTrace stack) => stack
      .toString()
      .split('\n')
      .where((l) => l.trim().isNotEmpty)
      .take(20)
      // 帧只有代码位置，不过 scrub（会误伤长路径），只截长度
      .map((l) => l.length > 200 ? '${l.substring(0, 200)}…' : l)
      .toList();

  /// 异常的一行说明。FormatException 的 source 往往是整段模型回复，丢掉只留说明。
  static String describe(Object error) {
    final raw = error is FormatException ? error.message : '$error';
    return scrub(raw.split('\n').first);
  }

  /// 抹掉可能是用户内容或凭据的部分：钥匙样的长串、Bearer、邮箱、手机号、网址参数、
  /// 引号里的长文本、成段的中文。宁可多抹，看报告的是开发者，只需要「是什么错、在哪」。
  static String scrub(String s, {int max = 240}) {
    var out = s
        .replaceAll(RegExp(r'sk-[A-Za-z0-9_\-]{6,}'), 'sk-***')
        .replaceAll(RegExp(r'bearer\s+\S+', caseSensitive: false), 'Bearer ***')
        .replaceAll(RegExp(r'[A-Za-z0-9_\-]{32,}'), '***')
        .replaceAll(RegExp(r'[\w.+-]+@[\w-]+\.[\w.-]+'), '***@***')
        .replaceAll(RegExp(r'(?<!\d)1[3-9]\d{9}(?!\d)'), '***')
        .replaceAllMapped(RegExp(r'(https?://[^\s?#]+)[?#]\S*'), (m) => '${m[1]}?***')
        .replaceAllMapped(RegExp(r'"([^"]{24,})"|' "'([^']{24,})'" r'|「([^」]{24,})」|“([^”]{24,})”'),
            (m) => '‹已省略 ${(m[1] ?? m[2] ?? m[3] ?? m[4])!.length} 字›')
        .replaceAllMapped(RegExp(r'[^\x00-\x7F]{40,}'), (m) => '‹已省略 ${m[0]!.length} 字›');
    if (out.length > max) out = '${out.substring(0, max)}…';
    return out;
  }

  static String fmtTime(DateTime d) =>
      '${d.month}-${d.day} ${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}:${d.second.toString().padLeft(2, '0')}';

  static Duration get uptime => DateTime.now().difference(_startedAt);
}

/// 一轮回复的计时。看门狗：45 秒没收到第一个字、或中途 45 秒没新字，各记一次。
class DiagTurn {
  DiagTurn._(this._log, this.mode) {
    _watch = Timer.periodic(const Duration(seconds: 15), (_) => _check());
  }

  final DiagLog _log;
  final String mode;
  final _t0 = DateTime.now();
  DateTime? _first, _last;
  int _chunks = 0;
  bool _noFirstLogged = false, _gapLogged = false, _ended = false;
  Timer? _watch;
  String? model;

  void chunk() {
    final now = DateTime.now();
    _first ??= now;
    _last = now;
    _chunks++;
  }

  void _check() {
    final now = DateTime.now();
    if (_first == null) {
      if (!_noFirstLogged && now.difference(_t0).inSeconds >= 45) {
        _noFirstLogged = true;
        _log.event('turn.stall', '回复（$mode${_m()}）发出 45 秒还没收到第一个字');
      }
    } else if (!_gapLogged && now.difference(_last!).inSeconds >= 45) {
      _gapLogged = true;
      _log.event('turn.stall', '回复（$mode${_m()}）收到 $_chunks 段后停了 45 秒没有新字');
    }
  }

  String _m() => model == null ? '' : '，$model';

  /// [outcome]：ok / cancel / replaced / 出错说明（已是人话，会再抹一遍）。
  void end(String outcome) {
    if (_ended) return;
    _ended = true;
    _watch?.cancel();
    try {
      _log._openTurnFile.deleteSync();
    } catch (_) {}
    final total = DateTime.now().difference(_t0).inMilliseconds;
    final firstMs = _first?.difference(_t0).inMilliseconds;
    _log.stats.turn(outcome == 'ok', firstMs);
    // 正常且首字 15 秒内的不逐条记，只进统计；其余（出错、慢、被取消）都留一条
    if (outcome == 'ok' && firstMs != null && firstMs < 15000) return;
    final label = switch (outcome) {
      'ok' => firstMs == null ? '没收到任何字就结束' : '完成但很慢',
      'cancel' => '用户停止',
      'replaced' => '被新的请求替换',
      _ => '出错：${DiagLog.scrub(outcome, max: 160)}',
    };
    _log.event('turn', '回复（$mode${_m()}）$label；首字 ${firstMs == null ? '无' : '$firstMs ms'}，'
        '总 ${(total / 1000).toStringAsFixed(1)} s，$_chunks 段');
  }
}

/// 本次运行的计数：帧、回复、异常。
class DiagStats {
  int frames = 0, slowFrames = 0, frozenFrames = 0, worstFrameMs = 0;
  int turnsOk = 0, turnsBad = 0, firstTokenSum = 0, firstTokenCount = 0, worstFirstMs = 0;
  int errors = 0;
  // 本段前台
  int _fgFrames = 0, _fgSlow = 0, _fgWorst = 0;

  void frame(int ms) {
    frames++;
    _fgFrames++;
    if (ms >= 34) {
      slowFrames++;
      _fgSlow++;
    }
    if (ms >= 700) frozenFrames++;
    if (ms > worstFrameMs) worstFrameMs = ms;
    if (ms > _fgWorst) _fgWorst = ms;
  }

  void turn(bool ok, int? firstMs) {
    ok ? turnsOk++ : turnsBad++;
    if (firstMs != null) {
      firstTokenSum += firstMs;
      firstTokenCount++;
      if (firstMs > worstFirstMs) worstFirstMs = firstMs;
    }
  }

  String foregroundLine() {
    final pct = _fgFrames == 0 ? 0 : (_fgSlow * 100 / _fgFrames).round();
    return '这段前台 $_fgFrames 帧，慢帧 $pct%，最长 $_fgWorst ms';
  }

  void resetForeground() => _fgFrames = _fgSlow = _fgWorst = 0;

  void reset() {
    frames = slowFrames = frozenFrames = worstFrameMs = 0;
    turnsOk = turnsBad = firstTokenSum = firstTokenCount = worstFirstMs = 0;
    errors = 0;
    resetForeground();
  }
}
