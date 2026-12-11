import 'dart:async';

import 'package:flutter/foundation.dart';

import '../llm/model_source.dart';
import 'api.dart';

class EventBusImpl implements EventBus {
  final _listeners = <String, List<_Listener>>{};
  int _sequence = 0;

  @override
  Disposer on(String event, EventHandler handler, {required String owner, int priority = 0}) {
    final entry = _Listener(owner, priority, _sequence++, handler);
    final entries = _listeners.putIfAbsent(event, () => []);
    entries.add(entry);
    entries.sort((a, b) {
      final rank = b.priority.compareTo(a.priority);
      if (rank != 0) return rank;
      final aBuiltin = a.owner.startsWith('builtin.');
      final bBuiltin = b.owner.startsWith('builtin.');
      if (aBuiltin != bBuiltin) return aBuiltin ? -1 : 1;
      return a.sequence.compareTo(b.sequence);
    });
    return () {
      if (!entry.active) return;
      entry.active = false;
      entries.remove(entry);
      if (entries.isEmpty) _listeners.remove(event);
    };
  }

  @override
  bool hasListeners(String event) => _listeners.containsKey(event);

  List<_Listener> _snapshot(String event) => [...?_listeners[event]];

  Future<Object?> _invoke(String event, _Listener listener, Object? payload) async {
    if (!listener.active) return null;
    try {
      return await listener.handler(payload);
    } catch (error, stack) {
      _log(event, listener, error, stack);
      return null;
    }
  }

  void _log(String event, _Listener listener, Object error, StackTrace stack) {
    debugPrint('插件事件 $event（${listener.owner}）：$error\n${stack.toString().split('\n').first}');
  }

  void _checkMode(String event, EventMode mode) {
    final expected = Ev.modes[event];
    if (expected != null && expected != mode) {
      throw ArgumentError.value(event, 'event', '事件分发方式为 ${expected.name}');
    }
  }

  @override
  void emit(String event, Object? payload) {
    _checkMode(event, EventMode.emit);
    for (final listener in _snapshot(event)) {
      unawaited(_invoke(event, listener, payload));
    }
  }

  @override
  Future<Intercepted<T>> intercept<T>(String event, T payload) async {
    _checkMode(event, EventMode.intercept);
    var value = payload;
    for (final listener in _snapshot(event)) {
      final result = await _invoke(event, listener, value);
      if (result == null || !listener.active) continue;
      if (result is Intercepted) {
        // 截断 tools.before 时，结果可以与原载荷不同，调用方用 Object? 接收。
        if (result.value is T) {
          value = result.value as T;
          if (result.stopped) return Intercepted(value, stopped: true);
        } else {
          _log(event, listener, ArgumentError('返回值类型不符'), StackTrace.current);
        }
      } else if (result is T) {
        value = result as T;
      } else {
        _log(event, listener, ArgumentError('返回值类型不符'), StackTrace.current);
      }
    }
    return Intercepted(value);
  }

  @override
  Future<List<Object?>> serial(String event, Object? payload) async {
    _checkMode(event, EventMode.serial);
    return [for (final listener in _snapshot(event)) await _invoke(event, listener, payload)];
  }

  @override
  Future<List<Object?>> parallel(String event, Object? payload) {
    _checkMode(event, EventMode.parallel);
    return Future.wait(_snapshot(event).map((listener) => _invoke(event, listener, payload)));
  }
}

class _Listener {
  _Listener(this.owner, this.priority, this.sequence, this.handler);
  final String owner;
  final int priority, sequence;
  final EventHandler handler;
  bool active = true;
}

Stream<LlmChunk> interceptChunks(EventBus events, String chatId, Stream<LlmChunk> source,
  {String messageId = '', int Function()? nextSequence}) {
  var sequence = 0;
  if (!events.hasListeners(Ev.streamChunk)) return source;
  StreamSubscription<LlmChunk>? subscription;
  Timer? timer;
  final pending = <LlmChunk>[];
  late final StreamController<List<LlmChunk>> batches;

  void flush() {
    timer?.cancel();
    timer = null;
    if (pending.isEmpty) return;
    batches.add(List.of(pending));
    pending.clear();
  }

  batches = StreamController<List<LlmChunk>>(
    onListen: () {
      subscription = source.listen(
        (chunk) {
          pending.add(chunk);
          timer ??= Timer(const Duration(milliseconds: 100), flush);
        },
        onError: (Object error, StackTrace stack) {
          flush();
          batches.addError(error, stack);
        },
        onDone: () {
          flush();
          unawaited(batches.close());
        },
      );
    },
    onPause: () => subscription?.pause(),
    onResume: () => subscription?.resume(),
    onCancel: () {
      timer?.cancel();
      return subscription?.cancel();
    },
  );
  return batches.stream.asyncExpand((batch) async* {
    final text = batch.map((frame) => frame.content).join();
    final reasoning = batch.map((frame) => frame.reasoning).join();
    if ((text.isEmpty && reasoning.isEmpty) || !events.hasListeners(Ev.streamChunk)) {
      yield* Stream.fromIterable(batch);
      return;
    }
    final result = await events.intercept(Ev.streamChunk, <String, Object?>{
      'chatId': chatId,
      'messageId': messageId,
      'seq': nextSequence?.call() ?? sequence++,
      'delta': text,
      'reasoningDelta': reasoning,
    });
    for (final frame in batch) {
      if (frame.webToolEvent != null ||
          frame.serverToolCalls != null ||
          frame.annotations != null ||
          frame.toolCallDeltas != null ||
          frame.promptTokens != null ||
          frame.completionTokens != null ||
          frame.reasoningTokens != null || frame.cachedTokens != null) {
        yield LlmChunk(
          webToolEvent: frame.webToolEvent,
          serverToolCalls: frame.serverToolCalls,
          annotations: frame.annotations,
          toolCallDeltas: frame.toolCallDeltas,
          promptTokens: frame.promptTokens,
          completionTokens: frame.completionTokens,
          reasoningTokens: frame.reasoningTokens,
          cachedTokens: frame.cachedTokens,
        );
      }
    }
    final delta = result.value['delta'];
    final reasoningDelta = result.value['reasoningDelta'];
    yield LlmChunk(
      content: delta is String ? delta : text,
      reasoning: reasoningDelta is String ? reasoningDelta : reasoning,
    );
  });
}
