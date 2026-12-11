import 'package:flutter/foundation.dart';

import 'api.dart';

class CapabilitiesImpl implements Capabilities {
  final _singles = <String, List<_Registration>>{};
  final _lists = <String, List<_Registration>>{};
  final _changes = _CapabilityChanges();
  int _sequence = 0;
  void Function(String key)? onChange;

  @override
  Listenable get changes => _changes;

  @override
  Disposer provide<T extends Object>(String key, T impl, {required String owner, int priority = 0}) =>
      _register(_singles, key, impl, -priority);

  @override
  Disposer contribute<T extends Object>(String key, T item, {required String owner, int order = 0}) =>
      _register(_lists, key, item, order);

  Disposer _register(Map<String, List<_Registration>> table, String key, Object value, int order) {
    final entry = _Registration(value, order, _sequence++);
    final entries = table.putIfAbsent(key, () => []);
    entries.add(entry);
    entries.sort((a, b) {
      final rank = a.order.compareTo(b.order);
      return rank == 0 ? a.sequence.compareTo(b.sequence) : rank;
    });
    _changes.ping();
    onChange?.call(key);
    return () {
      if (!entries.remove(entry)) return;
      if (entries.isEmpty) table.remove(key);
      _changes.ping();
      onChange?.call(key);
    };
  }

  @override
  T? get<T extends Object>(String key) => _singles[key]?.firstOrNull?.value as T?;

  @override
  List<T> all<T extends Object>(String key) =>
      List.unmodifiable(_lists[key]?.map((entry) => entry.value as T) ?? <T>[]);
}

class _Registration {
  const _Registration(this.value, this.order, this.sequence);
  final Object value;
  final int order, sequence;
}

class _CapabilityChanges extends ChangeNotifier {
  void ping() => notifyListeners();
}
