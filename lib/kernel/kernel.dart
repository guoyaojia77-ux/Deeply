import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/settings.dart';
import 'api.dart';
import 'builtin/builtins.dart';
import 'capabilities.dart';
import 'events.dart';
import 'slots.dart';

final kernelProvider = Provider<KernelImpl>((ref) {
  SharedPreferences? prefs;
  try {
    prefs = ref.read(prefsProvider);
  } catch (_) {
    // 单元测试可以不接持久存储。
  }
  final kernel = KernelImpl(prefs: prefs, slots: ref.read(slotsProvider), styles: ref.read(stylesProvider));
  registerBuiltins(kernel, ref);
  ref.onDispose(kernel.dispose);
  return kernel;
});

class KernelImpl implements Kernel {
  KernelImpl({SharedPreferences? prefs, Slots? slots, StyleRegistry? styles})
    : _prefs = prefs,
      _disabled = {...?prefs?.getStringList(_disabledKey)},
      slots = slots ?? SlotRegistry(),
      styles = styles ?? StyleSheet() {
    (caps as CapabilitiesImpl).onChange = (key) => events.emit('capabilities.changed', {'key': key});
  }

  static const _disabledKey = 'kernel.disabled';
  final SharedPreferences? _prefs;
  final Set<String> _disabled;
  final _entries = <String, _PluginEntry>{};
  final _changes = _KernelChanges();
  Future<void>? _queue;
  bool _disposed = false;

  @override
  final Capabilities caps = CapabilitiesImpl();
  @override
  final EventBus events = EventBusImpl();
  @override
  final Slots slots;
  @override
  final StyleRegistry styles;
  @override
  String get owner => '';

  @override
  Listenable get pluginsChanged => _changes;

  @override
  List<PluginInfo> get plugins => List.unmodifiable([
    for (final builtin in [true, false])
      for (final entry in _entries.values)
        if (entry.builtin == builtin)
          PluginInfo(
            id: entry.plugin.id,
            name: entry.plugin.name,
            description: entry.plugin.description,
            builtin: builtin,
            enabled: entry.scope != null,
            version: entry.version, order: entry.order ?? 0,
          ),
  ]);

  @override
  bool isEnabled(String pluginId) => _entries[pluginId]?.scope != null;

  Future<void>? register(KernelPlugin plugin, {bool enabled = true, Future<void> Function(bool)? saveEnabled,
    String? version, int? order, void Function()? onRevoke,
  }) {
    if (_disposed || _entries.containsKey(plugin.id)) return null;
    final entry = _entries[plugin.id] = _PluginEntry(plugin, saveEnabled, version, order, onRevoke);
    if (enabled && (!entry.builtin || !_disabled.contains(plugin.id))) return _apply(entry);
    _changes.ping();
    return null;
  }

  Future<void>? _apply(_PluginEntry entry) {
    final scope = entry.scope = _PluginScope(this, entry.plugin.id);
    try {
      final applied = entry.plugin.apply(scope);
      if (applied is Future<void>) {
        return applied.then<void>(
          (_) {
            if (!_disposed) _changes.ping();
          },
          onError: (Object error, StackTrace stack) {
            _revoke(entry);
            if (!_disposed) _changes.ping();
            Error.throwWithStackTrace(error, stack);
          },
        );
      }
      _changes.ping();
      return null;
    } catch (_) {
      _revoke(entry);
      _changes.ping();
      rethrow;
    }
  }

  void _revoke(_PluginEntry entry) {
    final scope = entry.scope;
    entry.scope = null;
    scope?.revoke();
    if (scope != null) entry.onRevoke?.call();
  }

  Future<void> _enqueue(Future<void> Function() action) {
    Future<void> run() async {
      if (!_disposed) await action();
    }
    final prev = _queue;
    final next = prev == null ? run() : prev.then((_) => run());
    late final Future<void> tail;
    tail = next.then<void>((_) {}, onError: (Object _, StackTrace _) {}).whenComplete(() {
      if (identical(_queue, tail)) _queue = null;
    });
    _queue = tail;
    return next;
  }

  @override
  Future<void> setEnabled(String pluginId, bool enabled) => _enqueue(() async {
    final entry = _entries[pluginId];
    if (entry == null || (entry.scope != null) == enabled) return;
    try {
      if (enabled) await _apply(entry);
      if (entry.builtin) {
        final updated = {..._disabled};
        enabled ? updated.remove(pluginId) : updated.add(pluginId);
        if (await _prefs?.setStringList(_disabledKey, updated.toList()) == false) {
          await _prefs?.setStringList(_disabledKey, _disabled.toList());
          throw StateError('插件开关保存失败');
        }
        _disabled..clear()..addAll(updated);
      } else {
        await entry.saveEnabled?.call(enabled);
      }
      if (!enabled) _revoke(entry);
    } catch (error) {
      if (enabled) _revoke(entry);
      debugPrint('插件开关 $pluginId 保存或启动失败：$error');
      rethrow;
    } finally {
      if (!_disposed) _changes.ping();
    }
  });

  Future<void> unregister(String pluginId) => _enqueue(() async {
    final entry = _entries.remove(pluginId);
    if (entry == null) return;
    _revoke(entry);
    _changes.ping();
  });

  void refreshSlots() {
    final changes = slots.changes;
    if (changes is Pinger) changes.ping();
  }

  /// 整个内核在关（App 退出 / 容器销毁）。这时撤插件不等于用户停用它。
  bool get disposing => _disposed;

  void dispose() {
    _disposed = true;
    for (final entry in _entries.values.toList().reversed) {
      _revoke(entry);
    }
    _entries.clear();
    _changes.dispose();
  }
}

class _KernelChanges extends ChangeNotifier {
  void ping() => notifyListeners();
}

class _PluginEntry {
  _PluginEntry(this.plugin, this.saveEnabled, this.version, this.order, this.onRevoke);
  final String? version;
  final int? order;
  final void Function()? onRevoke;
  final KernelPlugin plugin;
  final Future<void> Function(bool)? saveEnabled;
  bool get builtin => plugin.id.startsWith('builtin.');
  _PluginScope? scope;
}

class _PluginScope implements Kernel, Capabilities, EventBus, StyleRegistry {
  _PluginScope(this._kernel, this.owner);
  final KernelImpl _kernel;
  final _disposers = <Disposer>[];
  bool _active = true;

  @override
  final String owner;
  @override
  Capabilities get caps => this;
  @override
  EventBus get events => this;
  @override
  late final Slots slots = _ScopedSlots(this);
  @override
  StyleRegistry get styles => this;

  Disposer _track(Disposer Function() register) {
    if (!_active) return () {};
    final undo = register();
    if (!_active) {
      undo();
      return () {};
    }
    late final Disposer dispose;
    dispose = () {
      if (_disposers.remove(dispose)) undo();
    };
    _disposers.add(dispose);
    return dispose;
  }

  void revoke() {
    _active = false;
    for (final dispose in _disposers.toList().reversed) {
      try {
        dispose();
      } catch (error, stack) {
        debugPrint('撤销插件 $owner：$error\n$stack');
      }
    }
  }

  @override
  Future<void> setEnabled(String pluginId, bool enabled) => _kernel.setEnabled(pluginId, enabled);
  @override
  bool isEnabled(String pluginId) => _kernel.isEnabled(pluginId);
  @override
  List<PluginInfo> get plugins => _kernel.plugins;
  @override
  Listenable get pluginsChanged => _kernel.pluginsChanged;

  @override
  Listenable get changes => Listenable.merge([_kernel.caps.changes, _kernel.styles.changes]);
  @override
  Disposer provide<T extends Object>(String key, T impl, {required String owner, int priority = 0}) =>
      _track(() => _kernel.caps.provide(key, impl, owner: this.owner, priority: priority));
  @override
  T? get<T extends Object>(String key) => _kernel.caps.get<T>(key);
  @override
  Disposer contribute<T extends Object>(String key, T item, {required String owner, int order = 0}) =>
      _track(() => _kernel.caps.contribute(key, item, owner: this.owner, order: order));

  @override
  List<T> all<T extends Object>(String key) => _kernel.caps.all<T>(key);
  @override
  Map<String, Object?>? styleOf(String component) => _kernel.styles.styleOf(component);
  @override
  Disposer setStyle(String component, Map<String, Object?> style, {required String owner}) =>
      _track(() => _kernel.styles.setStyle(component, style, owner: this.owner));
  @override
  Disposer on(String event, EventHandler handler, {required String owner, int priority = 0}) =>
      _track(() => _kernel.events.on(event, handler, owner: this.owner, priority: priority));
  @override
  void emit(String event, Object? payload) => _kernel.events.emit(event, payload);
  @override
  Future<Intercepted<T>> intercept<T>(String event, T payload) => _kernel.events.intercept<T>(event, payload);
  @override
  Future<List<Object?>> serial(String event, Object? payload) => _kernel.events.serial(event, payload);
  @override
  Future<List<Object?>> parallel(String event, Object? payload) => _kernel.events.parallel(event, payload);
  @override
  bool hasListeners(String event) => _kernel.events.hasListeners(event);
}

class _ScopedSlots implements Slots {
  _ScopedSlots(this.scope);
  final _PluginScope scope;

  @override
  Listenable get changes => scope._kernel.slots.changes;
  @override
  List<SlotContribution> of(String slot) => scope._kernel.slots.of(slot);
  @override
  Disposer contribute(String slot, SlotContribution c) => scope._track(
    () => scope._kernel.slots.contribute(
      slot,
      SlotContribution(id: c.id, owner: scope.owner, order: c.order, build: c.build, menuItems: c.menuItems),
    ),
  );
}
