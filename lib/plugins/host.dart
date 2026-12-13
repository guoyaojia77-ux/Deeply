import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder, ByteData;

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData, FontLoader;
import 'package:material_ui/material_ui.dart' show BuildContext, Center, CircularProgressIndicator, FutureBuilder, ListenableBuilder, SizedBox, State,
    StatefulWidget, ThemeMode, ValueKey, Widget;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import '../core/appearance.dart' show Appearance;
import '../core/config.dart';
import '../core/sheet.dart';
import '../core/settings.dart';
import '../ext/theme_pack.dart' show themeProblems, themeStoreProvider, themesProvider;
import '../pets/pet_pack.dart';
import '../core/tokens.dart';
import '../chat/chat_controller.dart' show currentChatProvider;
import '../data/characters.dart';
import '../data/chat_store.dart';
import '../data/models.dart';
import '../kernel/api.dart';
import '../kernel/builtin/builtins.dart';
import '../kernel/builtin/common.dart' show memoryChatLibraries, safeChatText, segmentKnowledgeIds, setMemoryChatLibrary;
import '../kernel/builtin/memory_compat.dart';
import '../kernel/builtin/models.dart' show PluginModelCatalog, PluginModelInfo;
import '../kernel/effects.dart';
import '../kernel/icons.dart';
import '../kernel/kernel.dart';
import '../kernel/message_render.dart';
import '../kernel/shell.dart';
import '../kernel/ui_schema.dart';
import '../kernel/ui_sheet.dart';
import '../kernel/slots.dart' show ExtraSlotId, Pinger, styleProblems, tokenProblems;
import '../llm/deepseek_source.dart';
import '../llm/model_source.dart';
import '../llm/model_catalog.dart';
import '../llm/request_usage.dart';
import '../memory/v3/codec.dart' as mem;
import '../memory/v3/consolidate.dart';
import '../memory/v3/js_store.dart';
import 'plugin_ui.dart' show PluginToggleButton, pluginIcon, runPluginCommand, showPluginPanel;
import 'manifest.dart';
import 'store.dart';
import 'worker.dart';

const _memoryIntercepts = {MemEv.consolidateBefore, MemEv.ops, MemEv.recalled, MemEv.allocate};
const _memoryEvents = {..._memoryIntercepts, MemEv.changed, MemEv.consolidateFailed, Ev.memoryExtract};

final pluginStoreProvider = Provider<PluginStore>((ref) => throw UnimplementedError());

/// 需要界面配合的插件请求（弹提示、开面板、开网页、改输入框）。由 PluginUiBridge 处理。
class PluginUiRequest {
  PluginUiRequest(this.kind, this.plugin, this.data);
  final String kind; // toast / openPanel / openUrl / setInput
  final InstalledPlugin plugin;
  final Map<String, dynamic> data;
  final done = Completer<Object?>();
}

/// 插件工具在模型那边的名字 → 哪个插件的哪个工具。
typedef PluginToolRef = ({String pluginId, String tool, Map<String, dynamic> spec});

/// 一次钩子 / 工具调用里，插件交回来的资料和来源。
class PluginContribution {
  final context = <String>[];
  final sources = <Map<String, dynamic>>[];
  bool get isEmpty => context.isEmpty && sources.isEmpty;
}

class PluginHostState {
  const PluginHostState({this.plugins = const {}, this.toggles = const {}, this.tools = const {}, this.revision = 0});
  final Map<String, InstalledPlugin> plugins;
  final Map<String, Map<String, bool>> toggles; // 插件 id → 开关 id → 开没开
  final Map<String, PluginToolRef> tools;
  final int revision;

  Iterable<InstalledPlugin> get active => plugins.values.where((p) => p.enabled && !p.needsConsent);
}

/// 宿主给插件的能力：对话、模型、界面。由聊天控制器在启动时接上，避免插件层反向依赖聊天层。
class PluginChatBridge {
  PluginChatBridge({required this.history, required this.send, required this.complete});
  final Future<List<Map<String, String>>> Function() history;
  final Future<void> Function(String text, Map<String, Map<String, bool>> once) send;
  final Future<String> Function(List<Map<String, dynamic>> messages, {String? model, int? maxTokens}) complete;
}

typedef PluginCallback = Future<Object?> Function(String kind, String id, Object? payload, {
  void Function(Object?)? onEmit, void Function(void Function())? onCancel,
});

class _ConsolidationRoute {
  _ConsolidationRoute(this.request);
  final ConsolidateRequest request;
  String? completedModel;
}

class PluginHost extends Notifier<PluginHostState> {
  final _scopes = <String, Kernel>{};
  final _consolidating = <String, _ConsolidationRoute>{};
  final _registered = <String, Map<String, Disposer>>{};
  final _legacy = Expando<_LegacyTurn>();
  final _sheet = <String, BuildContext>{};
  Future<void> ready = Future.value();
  bool _initializing = false;
  Future<void>? get pendingStartup => _initializing ? ready : null;
  KernelImpl get _kernel => ref.read(kernelProvider);

  final _workers = <String, PluginWorker>{};
  final _starting = <String, ({Kernel scope, Future<PluginWorker?> done})>{};
  final _errors = <String, int>{};
  final _progress = <String, void Function(String)>{};
  final logs = <String, List<String>>{};
  final _ui = StreamController<PluginUiRequest>.broadcast();
  Stream<PluginUiRequest> get uiRequests => _ui.stream;
  PluginChatBridge? chat;

  /// 改输入框文字（deeply.ui.setInput、命令返回 input）；输入框打开时接上。
  void Function(String text)? inputSink;

  /// 主题包落地方式：默认导入主题库并（apply 时）换上；测试可以换成自己的。
  /// 以前由界面层在运行时接上，测试环境没人接就报「外观还没就绪」，真机和测试走的不是同一套。
  Future<void> Function(Uint8List themeZip, {required bool apply})? themeSink;

  Future<void> _importThemeZip(Uint8List zip, {required bool apply}) async {
    final pack = await ref.read(themeStoreProvider).importZip(zip);
    ref.read(themesProvider.notifier).refresh();
    if (apply) ref.read(settingsProvider.notifier).update(pack.apply);
  }

  PluginStore get _store => ref.read(pluginStoreProvider);

  @override
  PluginHostState build() {
    ref.onDispose(() {
      for (final id in _scopes.keys.toList()) {
        _stopWorker(id);
      }
      _renderChanges.dispose();
      _pageChanges.dispose();
      unawaited(_ui.close());
    });
    final PluginStore store;
    try {
      store = ref.read(pluginStoreProvider);
    } catch (_) {
      return const PluginHostState(); // 测试里没装插件库
    }
    _initializing = store.plugins.isNotEmpty;
    ready = Future.microtask(() async {
      final toggles = <String, Map<String, bool>>{};
      for (final p in store.plugins.values) {
        toggles[p.id] = await store.toggles(p.id);
      }
      if (!ref.mounted) return;
      state = PluginHostState(plugins: Map.of(store.plugins), toggles: toggles, tools: state.tools, revision: state.revision + 1);
      for (final p in store.plugins.values.toList()) {
        if (!ref.mounted || !identical(store.plugins[p.id], p)) continue;
        try {
          await _registerPlugin(p);
        } catch (error) {
          _log(p.id, 'error', '$error');
        }
      }
    }).whenComplete(() {
      _initializing = false;
      for (final worker in _workers.values) {
        worker.releaseReady();
      }
    });
    return PluginHostState(plugins: Map.of(store.plugins));
  }

  void _refresh() {
    final tools = <String, PluginToolRef>{};
    for (final e in _workers.entries) {
      final p = _store.plugins[e.key];
      if (p == null || !p.enabled || !p.manifest.has('tools') || e.value.dead) continue;
      for (final t in e.value.tools.entries) {
        final name = toolName(p.id, t.key);
        if (name != null) tools[name] = (pluginId: p.id, tool: t.key, spec: t.value);
      }
    }
    state = PluginHostState(
      plugins: Map.of(_store.plugins),
      toggles: state.toggles,
      tools: tools,
      revision: state.revision + 1,
    );
  }

  /// 模型看到的工具名：`<插件id>__<工具名>`，只留字母数字下划线，最长 64。
  static String? toolName(String pluginId, String tool) {
    final name = '${pluginId.replaceAll(RegExp(r'[^A-Za-z0-9_]'), '_')}__$tool';
    return name.length > 64 ? null : name;
  }

  void _log(String id, String level, String text) {
    final list = logs.putIfAbsent(id, () => []);
    final now = DateTime.now();
    final hh = '${now.hour}'.padLeft(2, '0'), mm = '${now.minute}'.padLeft(2, '0'), ss = '${now.second}'.padLeft(2, '0');
    list.add('$hh:$mm:$ss ${level == 'log' ? '' : '[$level] '}$text');
    if (list.length > 200) list.removeRange(0, list.length - 200);
  }

  Future<PluginWorker?> _worker(String id) {
    final alive = _workers[id];
    if (alive != null && !alive.dead) return Future.value(alive);
    final p = _store.plugins[id];
    final scope = _scopes[id];
    if (p == null || scope == null || p.needsConsent || p.manifest.main == null) return Future.value();
    final pending = _starting[id];
    if (pending != null && identical(pending.scope, scope)) return pending.done;
    final starting = () async {
      try {
        final code = await _store.readText(id, p.manifest.main!);
        final w = await PluginWorker.start(
          manifest: p.manifest,
          code: code,
          app: {'version': kAppVersion, 'api': kPluginApi, 'platform': defaultTargetPlatform.name},
          onHost: (method, args) {
            if (!ref.mounted || !identical(_scopes[id], scope) || !identical(_store.plugins[id]?.manifest, p.manifest)) {
              throw const PluginError('插件已关闭');
            }
            return callHost(id, method, _map(args));
          },
          onLog: (level, text) => _log(id, level, text),
        );
        if (!ref.mounted || !identical(_scopes[id], scope)) {
          w.kill();
          return null;
        }
        _workers[id] = w;
        _registered.remove(id)?.values.toList().reversed.forEach((dispose) => dispose());
        _registrationIds.remove(id);
        void register(Map<String, dynamic> spec) {
          if (!ref.mounted || !identical(_scopes[id], scope) || w.dead) return;
          try {
            _registerJs(p, scope, spec);
          } catch (error) {
            _log(id, 'error', '$error');
          }
        }
        w.onRegistration = register;
        for (final spec in w.registrations) {
          register(spec);
        }
        if (!_initializing) w.releaseReady();
        _log(id, 'info', '已启动 ${p.manifest.version}');
        _refresh();
        return w;
      } catch (e) {
        _log(id, 'error', '$e');
        _failed(id, '$e');
        return null;
      } finally {
        if (identical(_starting[id]?.scope, scope)) _starting.remove(id);
      }
    }();
    _starting[id] = (scope: scope, done: starting);
    return starting;
  }

  /// 连续出错 3 次就停用，提示用户。
  void _failed(String id, String why) {
    final n = _errors[id] = (_errors[id] ?? 0) + 1;
    final p = _store.plugins[id];
    if (n < 3 || p == null) return;
    _errors.remove(id);
    unawaited(_kernel.setEnabled(id, false).then((_) {
      if (!ref.mounted) return;
      _ui.add(PluginUiRequest('toast', p, {'text': '插件「${p.manifest.name}」连续出错，已自动停用：$why'}));
    }));
  }

  void _ok(String id) => _errors.remove(id);

  // ───────────── 给界面用 ─────────────

  /// [granted] 默认是插件要的全部权限（用户在导入页看过并点了安装）；AI 代装时只给非重要权限。
  Future<InstalledPlugin> install(PluginPackage pkg, {List<String>? granted}) async {
    await ready;
    await _kernel.unregister(pkg.manifest.id);
    _stopWorker(pkg.manifest.id);
    final p = await _store.install(pkg, granted: granted ?? pkg.manifest.permissions);
    final toggles = Map.of(state.toggles)..[p.id] = await _store.toggles(p.id);
    state = PluginHostState(plugins: Map.of(_store.plugins), toggles: toggles, tools: state.tools, revision: state.revision + 1);
    if (pkg.manifest.theme case final theme?) await _installTheme(p, theme, apply: false);
    await _registerPlugin(p);
    _refresh();
    return p;
  }

  Future<void> setEnabled(String id, bool enabled) async {
    await ready;
    _errors.remove(id);
    await _kernel.setEnabled(id, enabled);
  }

  Future<void> grant(String id) async {
    await ready;
    await _kernel.unregister(id);
    _stopWorker(id);
    final plugin = await _store.grant(id);
    if (plugin != null) await _registerPlugin(plugin);
    _refresh();
  }

  Future<void> remove(String id) async {
    await ready;
    await _kernel.unregister(id);
    _stopWorker(id);
    await _store.remove(id);
    _refresh();
  }

  Future<void> undoRemove(InstalledPlugin p) async {
    final plugin = await _store.undoRemove(p);
    if (plugin != null) await _registerPlugin(plugin);
    _refresh();
  }

  Future<void> _registerPlugin(InstalledPlugin p) async {
    final kernel = _kernel;
    await kernel.register(_JsPlugin(p, (scope) async {
      if (_store.plugins[p.id]?.needsConsent != false) throw const PluginError('插件权限还没有确认');
      _scopes[p.id] = scope;
      _legacySlots(p, scope);
      if (p.manifest.main != null && await _worker(p.id) == null) {
        _stopWorker(p.id);
        throw const PluginError('插件启动失败');
      }
    }), enabled: p.enabled && !p.needsConsent, version: p.manifest.version,
       order: p.manifest.raw['order'] is int ? p.manifest.raw['order'] as int : 0,
       onRevoke: () => _stopWorker(p.id, plugin: p, shuttingDown: kernel.disposing), saveEnabled: (enabled) async {
      await _store.setEnabled(p.id, enabled);
      if (ref.mounted) _refresh();
    });
  }

  final _providerCalls = <String, Set<void Function()>>{};

  Disposer _trackProviderCall(String owner, void Function() stop) {
    final calls = _providerCalls.putIfAbsent(owner, () => {});
    calls.add(stop);
    return () {
      calls.remove(stop);
      if (calls.isEmpty && identical(_providerCalls[owner], calls)) _providerCalls.remove(owner);
    };
  }

  /// [shuttingDown]：整个 App 在关，不是用户停用插件。这时不还原用户的选择（宠物、主题）——
  /// 退出 App 不该改掉用户正在用的外观，而且销毁过程中也不能再改设置。
  void _stopWorker(String id, {InstalledPlugin? plugin, bool shuttingDown = false}) {
    _scopes.remove(id);
    _starting.remove(id);
    _workers.remove(id)?.kill();
    // 插件停用：它正在放的全屏特效立即撤掉（不用等动画播完）。
    EffectPlayer.clearOwner(id);
    _registered.remove(id);
    _registrationIds.remove(id);
    if (plugin != null) {
      if (_uiContext(plugin) case final context?) {
        for (final owner in (_openSheets.remove(id) ?? []).reversed) {
          closeUiSheet(context, null, owner);
        }
      }
    }
    _openSheets.remove(id);
    _sheet.remove(id);
    _slotVersions.removeWhere((key, _) => key.$1 == id);
    _renderVersions.removeWhere((key, _) => key.$1 == id);
    _pageVersions.removeWhere((key, _) => key.$1 == id);
    _styleDisposers.remove(id);
    // 插件提供的宠物：先把当前宠物还给用户原来那只，再撤回登记。
    final petUndos = _petDisposers.remove(id) ?? const <void Function()>[];
    if (!shuttingDown) {
      for (final undo in petUndos.reversed) {
        undo();
      }
    }
    _shellConfigs.remove(id);
    _shellDisposers.remove(id)?.call();
    _iconDisposers.remove(id)?.call();
    // 只有有 appearance 权限的插件才可能换过主题，才可能有要还原的记录。
    // 关机时什么都不读（销毁中不能用 ref），先判断再取插件信息。
    if (!shuttingDown && ref.mounted) {
      final installed = plugin ?? _store.plugins[id];
      if (installed != null && _allows(installed, 'appearance')) _restoreTheme(id);
    }
    for (final stop in _providerCalls.remove(id) ?? const <void Function()>{}) {
      stop();
    }
  }

  bool toggle(String pluginId, String toggleId) => state.toggles[pluginId]?[toggleId] ?? false;

  Future<void> setToggle(String pluginId, String toggleId, bool value) async {
    await _store.setToggle(pluginId, toggleId, value);
    final toggles = Map.of(state.toggles)..[pluginId] = {...?state.toggles[pluginId], toggleId: value};
    state = PluginHostState(plugins: state.plugins, toggles: toggles, tools: state.tools, revision: state.revision + 1);
    _kernel.refreshSlots();
    final w = await _worker(pluginId);
    if (w != null && _store.plugins[pluginId]?.manifest.api == 1) {
      unawaited(w.call('event', 'toggle', {'id': toggleId, 'value': value}).then<void>((_) {}, onError: (Object e) => _log(pluginId, 'error', '$e')));
    }
  }

  Future<Map<String, Object?>> settings(String id) => _store.settings(id);

  Future<void> setSetting(String id, String key, Object? value, {bool fromPlugin = false}) async {
    final values = await _store.setSetting(id, key, value, fromPlugin: fromPlugin);
    if (!values.containsKey(key)) return;
    final isSecret = _store.plugins[id]?.manifest.settings.any((spec) => spec.key == key && spec.type == 'secret') ?? false;
    if (_store.plugins[id]?.manifest.api == 2) {
      _kernel.events.emit(Ev.settingsChanged, {'key': key, 'value': isSecret ? null : values[key], _settingsOwner: id});
    }
    _slotVersions.update((id, SlotId.settingsSections, null), (value) => value + 1, ifAbsent: () => 1);
    _kernel.refreshSlots();
    final w = _workers[id];
    if (w != null && !w.dead && _store.plugins[id]?.manifest.api == 1) {
      final plugin = _store.plugins[id];
      if (plugin == null) return;
      unawaited(w.call('event', 'settingsChanged', _visibleSettings(plugin, values))
          .then<void>((_) {}, onError: (Object e) => _log(id, 'error', '$e')));
    }
  }

  /// 点命令。返回插件的结果（send / input / toast / openPanel / once），由调用的界面执行。
  Future<Map<String, dynamic>?> runCommand(String pluginId, String commandId, Map<String, dynamic> ctx) async {
    final w = await _worker(pluginId);
    if (w == null) throw const PluginError('插件没有在运行');
    try {
      final r = await w.call('command', commandId, ctx, timeout: const Duration(seconds: 60));
      _ok(pluginId);
      return r is Map ? Map<String, dynamic>.from(r) : null;
    } catch (e) {
      _log(pluginId, 'error', '命令 $commandId：$e');
      _failed(pluginId, '$e');
      rethrow;
    }
  }

  // ───────────── 给聊天用 ─────────────

  /// 发消息前：每个开着的插件跑一遍 beforeSend。出错的插件跳过，不挡发消息。
  Future<PluginContribution> beforeSend(
    Map<String, dynamic> base, {
    required Map<String, Map<String, bool>> once,
    List<Map<String, String>>? history,
    required void Function(String pluginName, String text) onProgress,
  }) async {
    final out = PluginContribution();
    for (final p in state.active.toList()) {
      if (p.manifest.main == null) continue;
      final w = await _worker(p.id);
      if (w == null) continue;
      final ctx = {
        ...base,
        'toggles': {...?state.toggles[p.id], ...?once[p.id]},
        if (p.manifest.has('chat.read') && history != null) 'history': history,
      };
      _progress[p.id] = (text) => onProgress(p.manifest.name, text);
      try {
        final r = await w.call('event', 'beforeSend', ctx);
        _ok(p.id);
        if (r is Map) _collect(p, r, out);
      } catch (e) {
        _log(p.id, 'error', 'beforeSend：$e');
        _failed(p.id, '$e');
      } finally {
        _progress.remove(p.id);
      }
    }
    return out;
  }

  void _collect(InstalledPlugin p, Map r, PluginContribution out) {
    final context = r['context'];
    if (p.manifest.has('prompt')) {
      if (context is String && context.trim().isNotEmpty) out.context.add(_clipText(context, 20000));
      if (context is List) out.context.addAll(context.whereType<String>().where((s) => s.trim().isNotEmpty).map((s) => _clipText(s, 20000)));
    } else if (context != null) {
      _log(p.id, 'warn', '没有 prompt 权限，context 被忽略');
    }
    for (final s in _list(r['sources'])) {
      if (s is! Map) continue;
      final url = Uri.tryParse('${s['url'] ?? ''}');
      if (url == null || !['http', 'https'].contains(url.scheme) || url.host.isEmpty) continue;
      out.sources.add({'url': '$url', 'title': '${s['title'] ?? ''}', 'site_name': '${s['site'] ?? url.host}'});
    }
  }

  /// 回答写完后：开着 reply.write 的插件可以改写正文。返回改写后的正文（没改返回 null）。
  Future<String?> afterReply(Map<String, dynamic> ctx) async {
    String? text;
    for (final p in state.active.toList()) {
      if (p.manifest.main == null) continue;
      final w = _workers[p.id];
      if (w == null || w.dead) continue;
      try {
        final r = await w.call('event', 'afterReply', {...ctx, 'text': ?text});
        _ok(p.id);
        if (r is Map && r['text'] is String && p.manifest.has('reply.write')) text = r['text'] as String;
      } catch (e) {
        _log(p.id, 'error', 'afterReply：$e');
        _failed(p.id, '$e');
      }
    }
    return text;
  }

  /// 发给模型的工具定义（OpenAI function calling 格式）。
  List<Map<String, dynamic>> get toolSchemas => [
    for (final e in state.tools.entries)
      {
        'type': 'function',
        'function': {
          'name': e.key,
          'description': _clipText('${e.value.spec['description'] ?? ''}', 1000),
          'parameters': e.value.spec['parameters'] is Map ? e.value.spec['parameters'] : {'type': 'object', 'properties': {}},
        },
      },
  ];

  String? toolLabel(String name) {
    final ref = state.tools[name];
    if (ref == null) return null;
    return '${state.plugins[ref.pluginId]?.manifest.name ?? ref.pluginId} · ${ref.tool}';
  }

  /// 旧调用继续取工具文字，事件链使用完整结果。
  Future<String> runTool(
    String name,
    String argsJson, {
    required PluginContribution into,
    required void Function(String pluginName, String text) onProgress,
  }) async => (await runToolResult(name, argsJson, into: into, onProgress: onProgress))['content'] as String;

  Future<Map<String, Object?>> runToolResult(
    String name,
    String argsJson, {
    required PluginContribution into,
    required void Function(String pluginName, String text) onProgress,
  }) async {
    Map<String, Object?> failure(String error) => {'ok': false, 'content': error, 'error': error};
    final ref = state.tools[name];
    if (ref == null) return failure('工具 $name 不存在或插件已关闭');
    final p = state.plugins[ref.pluginId];
    final w = await _worker(ref.pluginId);
    if (p == null || w == null) return failure('插件没有在运行');
    Object? args;
    try {
      args = argsJson.trim().isEmpty ? {} : jsonDecode(argsJson);
    } catch (_) {
      return failure('参数不是合法的 JSON');
    }
    _progress[p.id] = (text) => onProgress(p.manifest.name, text);
    try {
      final r = await w.call('tool', ref.tool, args, timeout: const Duration(seconds: 60));
      _ok(p.id);
      if (r is Map && r.containsKey('content')) {
        final start = into.sources.length;
        _collect(p, {'sources': r['sources']}, into);
        return {
          'ok': r['ok'] != false,
          'content': _clipText(r['content'] is String ? r['content'] as String : jsonEncode(r['content']), 30000),
          if (r['error'] is String) 'error': r['error'],
          if (start < into.sources.length) 'sources': into.sources.sublist(start),
        };
      }
      return {'ok': true, 'content': _clipText(r is String ? r : jsonEncode(r), 30000)};
    } catch (e) {
      _log(p.id, 'error', '工具 ${ref.tool}：$e');
      _failed(p.id, '$e');
      return failure('工具出错：$e');
    } finally {
      _progress.remove(p.id);
    }
  }

  // ───────────── 插件调宿主 ─────────────

  /// 插件（JS 或面板页面）调宿主能力。所有权限检查都在这里。
  Future<Object?> callHost(String id, String method, Map<String, dynamic> a) async {
    final p = _store.plugins[id];
    if (p == null || p.needsConsent || !_kernel.isEnabled(id)) throw const PluginError('插件已关闭');
    if (!bridgePermissions.containsKey(method)) throw PluginError('不认识的接口 $method');
    if (bridgePermissions[method] case final permission?) _need(p, permission);

    if (p.manifest.api >= 2 && (method.startsWith('data.') || method.startsWith('capabilities.') ||
        method.startsWith('shell.') || method.startsWith('pages.') || method.startsWith('pets.') ||
        method.startsWith('appearance.') && method != 'appearance.applyTheme' ||
        const {'ui.sheet', 'ui.closeSheet', 'ui.confirm', 'ui.copy', 'slots.refresh', 'render.refresh'}.contains(method))) {
      return _callV2(p, method, a);
    }
    switch (method) {
      case 'toggles.get':
        return state.toggles[id]?['${a['id']}'] ?? false;
      case 'toggles.set':
        if (!p.manifest.toggles.any((t) => t.id == a['id'])) throw PluginError('没有开关 ${a['id']}');
        await setToggle(id, '${a['id']}', a['value'] == true);
        return null;
      case 'settings.set':
        if (p.manifest.api < 2) break;
        await setSetting(id, '${a['key']}', a['value'], fromPlugin: true);
        return null;
      case 'settings.get':
        final values = await _store.settings(id);
        final visible = _visibleSettings(p, values);
        return a['key'] == null ? visible : visible['${a['key']}'];
      case 'storage.get':
        return _store.storageGet(id, '${a['key']}');
      case 'storage.set':
        await _store.storageSet(id, '${a['key']}', a['value']);
        return null;
      case 'storage.remove':
        await _store.storageSet(id, '${a['key']}', null);
        return null;
      case 'storage.keys':
        return _store.storageKeys(id);
      case 'http.fetch':
        return _fetch(p, a);
      case 'chat.history':
        return chat?.history() ?? <Object>[];
      case 'chat.send':
        final once = a['once'] is Map
            ? {id: {for (final e in (a['once'] as Map).entries) '${e.key}': e.value == true}}
            : <String, Map<String, bool>>{};
        await chat?.send('${a['text']}', once);
        return null;
      case 'llm.complete':
        final messages = [
          for (final m in (a['messages'] as List?) ?? const [])
            if (m is Map) {'role': '${m['role'] ?? 'user'}', 'content': '${m['content'] ?? ''}'},
        ];
        if (messages.isEmpty) throw const PluginError('messages 不能为空');
        final route = _consolidating[p.id];
        if (route != null) {
          final request = route.request;
          if (a['provider'] != null && a['provider'] != request.provider) {
            throw const PluginError('整理必须使用这轮对话的模型来源');
          }
          final model = a['model'] as String? ?? request.model;
          final cancel = CancelToken();
          final output = StringBuffer();
          await for (final chunk in trackUsage(request.source.chat(
            [for (final entry in messages) LlmMessage(entry['role']!, entry['content']!)],
            model: model, effort: null, cancel: cancel,
          ).timeout(const Duration(seconds: 90)), source: request.source, model: model,
            background: true, onUsage: request.onUsage)) {
            output.write(chunk.content);
          }
          route.completedModel = model;
          return output.toString();
        }
        final bridge = chat;
        if (bridge == null) throw const PluginError('模型还没就绪');
        return bridge.complete(messages, model: a['model'] as String?, maxTokens: a['maxTokens'] as int?);
      case 'ui.progress':
        _progress[id]?.call(_clipText('${a['text']}', 60));
        return null;
      case 'ui.effect':
        return _effect(p, a);
      case 'ui.toast':
      case 'ui.openPanel':
      case 'ui.openUrl':
      case 'ui.setInput':
        final kind = method.substring(3);
        if (kind == 'openPanel' && !p.manifest.panels.any((x) => x.id == a['id'])) throw PluginError('没有面板 ${a['id']}');
        if (kind == 'openUrl') {
          final u = Uri.tryParse('${a['url']}');
          if (u == null || !['http', 'https'].contains(u.scheme)) throw const PluginError('只能打开 http/https 网址');
        }
        final req = PluginUiRequest(kind, p, a);
        if (!_ui.hasListener) return null;
        _ui.add(req);
        return req.done.future;
      case 'appearance.applyTheme':
        final theme = a['theme'];
        if (theme is! Map) throw const PluginError('theme 要是对象');
        await _applyTheme(p, Map<String, dynamic>.from(theme));
        return null;
    }
    throw PluginError('不认识的接口 $method');
  }

  /// `deeply.ui.effect(spec)`：校验字段 → 查图 → 全屏放一段图片粒子特效。
  Future<Object?> _effect(InstalledPlugin p, Map<String, dynamic> args) async {
    final raw = args.cast<String, Object?>();
    final problems = effectProblems(raw);
    if (problems.isNotEmpty) throw PluginError(problems.join('；'));
    final spec = EffectSpec.parse(raw);
    if (!ref.read(settingsProvider).motion) {
      return <String, Object?>{'played': false, 'reason': '用户关闭了动效'};
    }
    final rel = safePath(spec.image)!;
    final file = File('${p.dir}/$rel');
    if (!await file.exists()) throw PluginError('特效图片不存在：${spec.image}');
    final context = _uiContext(p) ?? navigationContext?.call();
    if (context == null || !context.mounted) throw const PluginError('界面还没准备好');
    try {
      await EffectPlayer.play(context, owner: p.id, spec: spec, file: file);
    } on EffectError catch (error) {
      throw PluginError(error.message);
    } catch (error) {
      throw PluginError('特效没放出来：$error');
    }
    return const <String, Object?>{'played': true};
  }

  Future<Map<String, Object?>> _fetch(InstalledPlugin p, Map<String, dynamic> a) async {
    final secrets = <String>{};
    final resolve = await _secretResolver(p, used: secrets);
    String redact(String value) {
      for (final secret in secrets) {
        value = value.replaceAll(secret, '••••');
      }
      return value;
    }
    final uri = Uri.tryParse(resolve('${a['url']}'));
    if (uri == null || !['http', 'https'].contains(uri.scheme) || uri.host.isEmpty || uri.userInfo.isNotEmpty) throw const PluginError('网址不对');
    if (!await _allowsRequestHost(p, uri.host)) {
      throw PluginError('PermissionDenied: 插件没有声明 network:${redact(uri.host)} 权限');
    }
    final method = '${a['method'] ?? 'GET'}'.toUpperCase();
    if (!const {'GET', 'POST', 'PUT', 'PATCH', 'DELETE', 'HEAD'}.contains(method)) throw PluginError('不支持 $method');
    final ms = (a['timeout'] is num ? (a['timeout'] as num).toInt() : 15000).clamp(1000, 30000);
    final client = http.Client();
    try {
      var current = uri;
      for (var hop = 0; hop < 5; hop++) {
        final req = http.Request(hop == 0 ? method : 'GET', current)..followRedirects = false;
        final headers = a['headers'];
        if (headers is Map) {
          for (final e in headers.entries) {
            if (hop == 0 || current.origin == uri.origin) req.headers['${e.key}'] = resolve('${e.value}');
          }
        }
        req.headers.putIfAbsent('User-Agent', () => 'Mozilla/5.0 (Linux; Android 14; Mobile) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36');
        if (hop == 0 && a['body'] is String) req.body = resolve(a['body'] as String);
        final resp = await client.send(req).timeout(Duration(milliseconds: ms));
        if (resp.isRedirect && resp.headers['location'] != null) {
          final next = current.resolve(resp.headers['location']!);
          if (!const {'http', 'https'}.contains(next.scheme) || !await _allowsRequestHost(p, next.host)) {
            throw PluginError('PermissionDenied: 跳转到了未声明的 ${redact(next.host)}');
          }
          current = next;
          continue;
        }
        final bytes = BytesBuilder(copy: false);
        await for (final chunk in resp.stream.timeout(Duration(milliseconds: ms))) {
          bytes.add(chunk);
          if (bytes.length > 5 * 1024 * 1024) throw const PluginError('响应超过 5 MB');
        }
        return {
          'status': resp.statusCode,
          'url': a['url'],
          'headers': {for (final entry in resp.headers.entries) redact(entry.key): redact(entry.value)},
          'text': redact(utf8.decode(bytes.takeBytes(), allowMalformed: true)),
        };
      }
      throw const PluginError('跳转次数太多');
    } on TimeoutException {
      throw const PluginError('请求超时');
    } on SocketException {
      throw const PluginError('网络不通');
    } on FormatException {
      throw const PluginError('请求格式不正确');
    } on http.ClientException {
      throw const PluginError('网络请求失败');
    } finally {
      client.close();
    }
  }

  Map<String, Object?> _visibleSettings(InstalledPlugin plugin, Map<String, Object?> values) => plugin.manifest.api == 1
      ? values
      : {...values, for (final field in plugin.manifest.settings) if (field.type == 'secret') field.key: null};

  bool get _mounted => ref.mounted;

  bool _allows(InstalledPlugin p, String permission) =>
      p.manifest.has(permission) && p.granted.contains(permission);

  void _need(InstalledPlugin p, String permission) {
    if (!_allows(p, permission)) throw PluginError('PermissionDenied: 插件没有声明 $permission 权限');
  }

  Future<Object?> _invokeJs(InstalledPlugin p, String id, Object? payload, {
    String kind = 'handler', Duration timeout = const Duration(seconds: 20),
  }) async {
    final worker = await _worker(p.id);
    if (worker == null) throw const PluginError('插件没有在运行');
    try {
      final result = await worker.call(kind, id, payload, timeout: timeout);
      _ok(p.id);
      return result;
    } catch (error) {
      if (ref.mounted && _scopes.containsKey(p.id)) {
        _log(p.id, 'error', '$error');
        _failed(p.id, '$error');
      }
      rethrow;
    }
  }

  Disposer registerPanel(InstalledPlugin p, Map<String, dynamic> spec, PluginCallback callback) {
    final scope = _scopes[p.id];
    if (scope == null || !identical(_store.plugins[p.id]?.manifest, p.manifest)) {
      throw const PluginError('插件已关闭');
    }
    try {
      return _registerJs(p, scope, spec, panel: callback);
    } catch (error) {
      _log(p.id, 'error', '$error');
      rethrow;
    }
  }

  Disposer _registerJs(InstalledPlugin p, Kernel k, Map<String, dynamic> spec, {PluginCallback? panel}) {
    final id = spec['id'] as String;
    final kind = spec['kind'];
    final name = spec['name'];
    if (p.manifest.api < 2 && kind != 'event' && kind != 'tool') return () {};
    Disposer disposeRegistration = () {};
    final registrations = _registrationIds.putIfAbsent(p.id, () => {});
    void track(String key, Disposer Function() register) {
      final entries = _registered.putIfAbsent(p.id, () => {});
      entries.remove(key)?.call();
      final dispose = entries[key] = register();
      disposeRegistration = () {
        registrations.remove((panel, id));
        if (identical(entries[key], dispose)) entries.remove(key)?.call();
      };
      registrations[(panel, id)] = disposeRegistration;
    }

    Future<Object?> callback(String id, Object? payload) =>
        panel == null ? _invokeJs(p, id, payload) : panel('handler', id, payload);
    Future<Object?> invoke(Object? payload) => callback(id, payload);
    final order = (spec['order'] is int ? spec['order'] as int : 0).clamp(-10000, 10000);
    switch (kind) {
      case 'event':
        if (name is! String) return () {};
        final event = switch (name) {
          'beforeSend' => Ev.requestBuild,
          'afterReply' => Ev.replyFinalize,
          _ => name,
        };
        if (p.manifest.api == 1 && !const {'beforeSend', 'afterReply'}.contains(name)) return () {};
        if (p.manifest.api == 2 && const {'beforeSend', 'afterReply', 'toggle', 'settingsChanged'}.contains(name)) return () {};
        if (!Ev.modes.containsKey(event) &&
            !_memoryEvents.contains(event) &&
            !const {'theme.changed', 'capabilities.changed'}.contains(event)) {
          return () {};
        }
        final permission = switch (name) {
          Ev.streamChunk => 'stream.read',
          Ev.toolsBefore || Ev.toolsAfter => 'tools',
          Ev.memoryExtract || MemEv.consolidateBefore || MemEv.ops || MemEv.recalled ||
              MemEv.allocate || MemEv.changed || MemEv.consolidateFailed => 'memory.read',
          Ev.sendBefore => 'chat.send',
          Ev.messageAdded || Ev.replyDone || Ev.turnContinue => 'chat.read',
          'afterReply' || Ev.replyFinalize => 'reply.write',
          _ => null,
        };
        if (permission != null) _need(p, permission);
        final priority = spec['priority'] is int ? spec['priority'] as int : 0;
        track('event.$id', () => k.events.on(event, (payload) async {
          if (_memoryEvents.contains(event) && !_allows(p, 'memory.read')) return null;
          if (name == 'beforeSend' && payload is RequestDraft) {
            final turn = _legacy[payload];
            if (turn == null) return null;
            return _legacyBefore(p, payload, turn, invoke);
          }
          if (name == 'afterReply') {
            final legacy = _stringKeys(payload)..remove('reasoning');
            final response = _map(await invoke(legacy));
            return response['text'] is String ? {..._stringKeys(payload), 'text': response['text']} : null;
          }
          if (payload is RequestDraft) {
            final visible = _draftJson(payload, includeMessages: _allows(p, 'chat.read'));
            final response = _map(await invoke(visible));
            return _editDraft(p, payload, response, event, currentModels[payload] ?? const []);
          }
          if (event == Ev.uiAction && (payload is! Map || payload['plugin'] != p.id)) return null;
          if (event == Ev.settingsChanged && payload is Map &&
              payload[_settingsOwner] != null && payload[_settingsOwner] != p.id) {
            return null;
          }
          final visible = _stringKeys(payload)..remove(_settingsOwner);
          if (event == Ev.memoryExtract && !_allows(p, 'chat.read')) {
            visible..remove('userText')..remove('reply');
          }
          final result = await invoke(visible);
          if (_memoryEvents.contains(event)) {
            final write = event == MemEv.allocate ? 'prompt' : 'memory.write';
            if (!_memoryIntercepts.contains(event) || !_allows(p, write) || result is! Map) return null;
          } else if (Ev.modes[event] != EventMode.intercept || result is! Map) {
            return result;
          }
          if (_isStop(result)) {
            if (event == Ev.toolsBefore && result.containsKey('value')) {
              return Intercepted<Object?>(result['value'], stopped: true);
            }
            return Intercepted(result['value'] is Map ? _map(result['value']) : _stringKeys(payload), stopped: true);
          }
          return _map(result);
        }, owner: p.id, priority: priority));
      case 'tool':
        _need(p, 'tools');
        if (name is! String || !RegExp(r'^[A-Za-z0-9_]{1,40}$').hasMatch(name)) return () {};
        final qualified = toolName(p.id, name);
        if (qualified == null) return () {};
        track('tool.$name', () => k.caps.contribute(CapKey.tools, <String, dynamic>{
          'type': 'function',
          'function': {
            'name': qualified,
            'description': _clipText('${spec['description'] ?? ''}', 1000),
            'parameters': spec['parameters'] is Map ? spec['parameters'] : {'type': 'object', 'properties': {}},
          },
        }, owner: p.id));
        _refresh();
      case 'segment':
        _need(p, 'prompt');
        if (name is! String || name.isEmpty) return () {};
        final segmentId = '${p.id}.$name';
        final where = spec['where'] == 'supplement' ? 'supplement' : 'system';
        track('segment.$name', () => k.caps.contribute(CapKey.promptSegments, SegmentProducer(
          id: segmentId, owner: p.id, where: where, order: order,
          produce: (ctx) async {
            final value = await invoke(_segmentContext(ctx, chatRead: _allows(p, 'chat.read')));
            final entries = value is List ? value : [value];
            return [
              for (final (index, entry) in entries.indexed)
                if ((entry is Map ? entry['text'] : entry) case final String text when text.trim().isNotEmpty)
                  Segment(id: entries.length == 1 ? segmentId : '$segmentId.$index',
                    owner: p.id, text: _clipText(text, 20000)),
            ];
          },
        ), owner: p.id, order: order));
      case 'slot':
        _need(p, 'slots');
        final slot = spec['slot'];
        if (slot is! String || !{...SlotId.all, ExtraSlotId.chatListRow, ExtraSlotId.modelPickerRow}.contains(slot)) return () {};
        final key = name is String ? name : id;
        track('slot.$slot.$key', () => k.slots.contribute(slot, _jsSlot(p, slot, key, order, invoke)));
      case 'page':
        if (!_allows(p, 'pages') && !_allows(p, 'shell')) _need(p, 'pages');
        final pageId = spec['pageId'];
        if (pageId is! String || !RegExp(r'^[A-Za-z0-9_.\-]{1,64}$').hasMatch(pageId)) return () {};
        final title = spec['title'] is String && (spec['title'] as String).trim().isNotEmpty
            ? (spec['title'] as String).trim()
            : pageId;
        final icon = spec['icon'] is String && (spec['icon'] as String).trim().isNotEmpty
            ? (spec['icon'] as String).trim()
            : null;
        final isDynamic = spec['dynamic'] == true;
        final staticNode = spec['node'] is Map ? _map(spec['node']) : null;
        track('page.$pageId', () => k.caps.contribute<ShellPage>(
          ShellCap.pages,
          ShellPage(
            id: pageId,
            owner: p.id,
            title: title,
            icon: icon,
            order: order,
            pluginName: p.manifest.name,
            pluginDir: p.dir,
            build: (context, pageCtx) {
              void handleAction(BuildContext ctx, String actionId, Object? payload) {
                _sheet[p.id] = ctx;
                if (ShellAction.all.contains(actionId)) {
                  unawaited(pageCtx.onAction(actionId, payload));
                }
                _uiAction(p, 'page:$pageId', actionId, _actionData(payload, pageCtx.params));
              }

              if (!isDynamic) {
                if (staticNode == null || staticNode['type'] is! String) {
                  return PluginPageErrorView(
                    pluginName: p.manifest.name,
                    pluginId: p.id,
                    error: '插件页面「$pageId」缺少有效的界面节点（type 字段无效或为空）',
                    onGoBuiltinHome: pageCtx.onFallbackHome,
                  );
                }
                final safe = _safeNode(p, staticNode);
                return UiNodeView(
                  node: safe,
                  baseDir: p.dir,
                  onAction: (actionId, payload) => handleAction(context, actionId, payload),
                );
              }
              return ListenableBuilder(
                listenable: _pageChanges,
                builder: (ctx, _) => _PluginPageNode(
                  key: ValueKey((p.id, pageId, id)),
                  pluginName: p.manifest.name,
                  pluginId: p.id,
                  pageId: pageId,
                  revision: _pageVersion(p.id, pageId),
                  load: () => invoke({'pageId': pageId, 'params': pageCtx.params}),
                  onFallbackHome: pageCtx.onFallbackHome,
                  buildNode: (nodeCtx, rawNode) => UiNodeView(
                    node: _safeNode(p, rawNode),
                    baseDir: p.dir,
                    onAction: (actionId, payload) => handleAction(nodeCtx, actionId, payload),
                  ),
                ),
              );
            },
          ),
          owner: p.id,
          order: order,
        ));
      case 'pageRemove':
        if (!_allows(p, 'pages') && !_allows(p, 'shell')) _need(p, 'pages');
        final pageId = spec['pageId'];
        if (pageId is! String || pageId.trim().isEmpty) return () {};
        track('pageRemove.$pageId', () => k.caps.contribute<ShellPageHide>(
          ShellCap.hiddenPages,
          ShellPageHide(pageId: pageId.trim(), owner: p.id),
          owner: p.id,
        ));
      case 'render':
        _need(p, 'render');
        final lang = spec['lang'] as String?;
        final match = _map(spec['match']);
        final regex = match['regex'] is String ? RegExp(match['regex'] as String) : null;
        bool matches(String text) => (match['contains'] is! String || text.contains(match['contains'] as String)) &&
            (regex == null || regex.hasMatch(text));
        track('render.$id', () => k.caps.contribute(CapKey.renderMessage, _JsRenderer(
          owner: p.id, lang: lang, order: order, matchMessage: lang == null ? matches : null,
          role: match['role'] as String?,
          renderNode: (context, request, fallback) {
            final message = _message(p, request.chatId, request.messageId);
            if (lang != null && match['role'] != null && match['role'] != 'assistant') return fallback();
            if (lang != null && !matches(request.text)) return fallback();
            final data = {'chatId': request.chatId, 'messageId': request.messageId};
            return ListenableBuilder(listenable: _renderChanges, builder: (context, _) =>
              _asyncNode(context, p, 'render', () => invoke({
                ...data, 'text': request.text, 'lang': request.lang, 'message': message,
              }), data: data, fallback: fallback, identity: (p.id, id, request.chatId, request.messageId, request.text),
                revision: _renderVersions[(p.id, request.messageId)] ?? 0));
          },
        ), owner: p.id, order: order));
      case 'capability':
        final key = spec['key'];
        final permission = capabilityPermissions[key];
        if (permission == null) return () {};
        _need(p, permission);
        final methods = _map(spec['methods']);
        Future<Object?> call(String method, List<Object?> args) {
          final handler = methods[method];
          if (handler is! String) return Future.value();
          return callback(handler, args);
        }
        final priority = (spec['priority'] is int ? spec['priority'] as int : 0).clamp(-99, 99);
        switch (key) {
          case MemCap.store:
            const requiredMethods = {'records', 'record', 'history', 'episodes', 'profile', 'profileHistory',
              'libraries', 'saveLibrary', 'archiveLibrary', 'commit', 'undo', 'cursor', 'indexMessages',
              'unindexChat', 'export', 'restore', 'receipt', 'searchText', 'chatScopes', 'setChatScopes',
              'quarantined', 'dropQuarantined'};
            if (!requiredMethods.every((method) => methods[method] is String)) {
              throw const PluginError('记忆存储能力缺少方法');
            }
            track('capability.memory.store', () {
              late final JsMemoryStore store;
              store = JsMemoryStore(call, (change) {
                if (identical(k.caps.get<MemoryStore>(MemCap.store), store)) k.events.emit(MemEv.changed, change.toJson());
              });
              final dispose = k.caps.provide(MemCap.store, store, owner: p.id, priority: priority);
              return () { dispose(); store.close(); };
            });
          case MemCap.consolidate:
            if (methods['consolidate'] is! String) throw const PluginError('缺少整理方法');
            track('capability.memory.consolidate', () => k.caps.provide(MemCap.consolidate,
              _JsMemoryConsolidator((request, payload) async {
                if (_consolidating.containsKey(p.id)) throw const PluginError('插件已经在整理记忆');
                final route = _ConsolidationRoute(request);
                _consolidating[p.id] = route;
                try {
                  final response = panel == null
                      ? await _invokeJs(p, methods['consolidate'] as String, [payload], timeout: const Duration(seconds: 100))
                      : await call('consolidate', [payload]);
                  return (response, route.completedModel);
                } finally {
                  _consolidating.remove(p.id);
                }
              }), owner: p.id, priority: priority));
          case MemCap.recall:
            if (methods['search'] is! String) throw const PluginError('缺少召回方法');
            track('capability.memory.recall', () => k.caps.provide(MemCap.recall,
              _JsMemoryRecall(call), owner: p.id, priority: priority));
          case MemCap.budget:
            if (methods['allocate'] is! String) throw const PluginError('缺少分配方法');
            track('capability.context.budget', () => k.caps.provide(MemCap.budget,
              _JsContextBudget(call), owner: p.id, priority: priority));
          case CapKey.web:
            track('capability.web', () => k.caps.provide(CapKey.web, _JsWeb(call), owner: p.id, priority: priority));
          case CapKey.memory:
            track('capability.memory', () => k.caps.provide(CapKey.memory,
              _JsMemory(call), owner: p.id, priority: priority));
          case CapKey.knowledge:
            track('capability.knowledge', () => k.caps.provide(CapKey.knowledge, _JsKnowledge(call), owner: p.id, priority: priority));
        }
      case 'dispose':
        final callbackId = spec['callbackId'];
        if (callbackId is String) registrations[(panel, callbackId)]?.call();
      case 'unregisterProvider':
        _need(p, 'llm.provide');
        _registered[p.id]?.remove('provider.${spec['providerId']}')?.call();
      case 'provider':
        _need(p, 'llm.provide');
        final providerId = spec['providerId'];
        if (providerId is! String || !RegExp(r'^[A-Za-z0-9_.-]{1,64}$').hasMatch(providerId) ||
            providerId == 'site' || providerId == 'deepseek') {
          return () {};
        }
        if (_kernel.caps.all<LlmProvider>(CapKey.llmProviders).any((provider) =>
            provider.id == providerId && provider.owner != p.id)) {
          throw PluginError('模型来源 $providerId 已存在');
        }
        final format = spec['format'];
        final uri = Uri.tryParse('${spec['baseUrl'] ?? ''}');
        if ((!_allows(p, 'network:user') && p.manifest.networkHosts.isEmpty) ||
            (format == 'openai' && (spec['baseUrl'] is! String || (uri == null &&
                !(spec['baseUrl'] as String).contains(r'${secret:')))) ||
            (format == 'custom' && spec['chatId'] is! String) ||
            (format != 'openai' && format != 'custom')) {
          throw const PluginError('模型来源需要有效的格式和对应的 network 权限');
        }
        track('provider.$providerId', () => k.caps.contribute(CapKey.llmProviders,
          _JsProvider(this, p, providerId, name is String ? name : providerId, spec, panel), owner: p.id));
    }
    return disposeRegistration;
  }

  final currentModels = Expando<List<String>>();

  void bindLegacyDraft(RequestDraft draft, {required String userText, required List<Map<String, String>> history,
    required Map<String, Map<String, bool>> once, required PluginContribution into,
    required void Function(String, String) onProgress,
  }) {
    _legacy[draft] = _LegacyTurn(userText, history, once, into, onProgress);
  }

  Future<Object?> _legacyBefore(InstalledPlugin p, RequestDraft draft, _LegacyTurn turn,
    Future<Object?> Function(Object?) invoke,
  ) async {
    _progress[p.id] = (text) => turn.onProgress(p.manifest.name, text);
    try {
      final response = _map(await invoke({
        'chatId': draft.chatId, 'mode': draft.mode, 'model': draft.model, 'text': turn.userText,
        'nativeWeb': draft.nativeWeb && supportsWebSearch(draft.model),
        'toggles': {...?state.toggles[p.id], ...?turn.once[p.id]},
        if (_allows(p, 'chat.read')) 'history': turn.history,
      }));
      final collected = PluginContribution();
      _collect(p, response, collected);
      turn.into.sources.addAll(collected.sources);
      if (collected.context.isNotEmpty) {
        addToday(_kernel, draft);
        _insertLegacy(draft, p.id, collected.context);
      }
      return null;
    } finally {
      _progress.remove(p.id);
    }
  }

  void addWebHits(RequestDraft draft, List<WebHit> hits, PluginContribution contribution) {
    final lines = <String>[];
    for (final hit in hits.take(20)) {
      final uri = Uri.tryParse(hit.url);
      if (uri == null || !const {'http', 'https'}.contains(uri.scheme) || uri.host.isEmpty) continue;
      contribution.sources.add({'url': hit.url, 'title': hit.title, 'site_name': hit.site.isEmpty ? uri.host : hit.site});
      lines.add('${hit.title}\n${hit.url}\n${hit.snippet}');
    }
    if (lines.isNotEmpty) _insertLegacy(draft, 'web', [_clipText(lines.join('\n\n'), 20000)]);
  }

  void _insertLegacy(RequestDraft draft, String owner, List<String> context) {
    final index = draft.supplements.indexWhere((part) => part.builtin &&
        part.owner != 'builtin.knowledge' && part.owner != 'builtin.today');
    final id = owner == 'web' ? 'web' : 'plugin.$owner';
    final existing = draft.supplements.indexWhere((part) => part.id == id && part.owner == owner);
    final text = context.join('\n\n');
    if (existing >= 0) {
      final previous = draft.supplements[existing];
      draft.supplements[existing] = Segment(id: id, owner: owner, text: '${previous.text}\n\n$text');
    } else {
      draft.supplements.insert(index < 0 ? draft.supplements.length : index, Segment(id: id, owner: owner, text: text));
    }
  }

  BuildContext? Function()? navigationContext;
  String? _lastAppearance;

  Map<String, Object?> _appearance(Tok? theme, AppSettings app) => {
    'dark': theme?.dark ?? app.themeMode.name == 'dark',
    'themeId': app.themeId, 'mode': app.themeMode.name, 'finish': app.finish.name, 'motion': app.motion,
    'tokens': {
      if (theme != null) ...{
        'bg': theme.bg.toARGB32(), 'card': theme.card.toARGB32(),
        'fill': theme.fill.toARGB32(), 'fill2': theme.fill2.toARGB32(),
        'label': theme.label.toARGB32(), 'label2': theme.label2.toARGB32(), 'label3': theme.label3.toARGB32(),
        'accent': theme.accent.toARGB32(), 'onAccent': theme.onAccent.toARGB32(),
        'sep': theme.sep.toARGB32(), 'seal': theme.seal.toARGB32(), 'shadow': theme.shadow.toARGB32(),
        'userBubble': theme.userBubble.toARGB32(),
        'cardCorner': theme.cardCorner, 'controlCorner': theme.controlCorner, 'bodySize': theme.bodyFontSize,
      },
    },
  };

  void themeChanged(Tok theme, AppSettings settings) {
    final payload = _appearance(theme, settings);
    final signature = jsonEncode(payload);
    if (_lastAppearance == signature) return;
    _lastAppearance = signature;
    _kernel.events.emit('theme.changed', payload);
  }
  final _openSheets = <String, List<Object>>{};

  BuildContext? _uiContext(InstalledPlugin p) {
    final origin = _sheet[p.id];
    final context = origin?.mounted == true ? origin : navigationContext?.call();
    return context?.mounted == true ? context : null;
  }
  final _slotVersions = <(String, String, String?), int>{};
  final _renderVersions = <(String, String), int>{};
  final _renderChanges = _RenderChanges();
  final _pageVersions = <(String, String?), int>{};
  final _pageChanges = Pinger();
  final _shellConfigs = <String, _PluginShellConfig>{};
  final _shellDisposers = <String, Disposer>{};
  final _iconDisposers = <String, Disposer>{};
  int _slotVersion(String plugin, String slot, String id) =>
      (_slotVersions[(plugin, slot, null)] ?? 0) + (_slotVersions[(plugin, slot, id)] ?? 0);
  int _pageVersion(String plugin, String pageId) =>
      (_pageVersions[(plugin, null)] ?? 0) + (_pageVersions[(plugin, pageId)] ?? 0);
  final _registrationIds = <String, Map<(PluginCallback?, String), Disposer>>{};
  final _styleDisposers = <String, Map<String, Disposer>>{};
  final _petDisposers = <String, List<void Function()>>{};
  // 插件换上的主题：记下第一次换之前用户的外观，和最后一次换上的主题 id。
  // 停用时如果用户还在用插件的主题，就把外观整套还回去（用户中途自己换了别的，就不动）。
  // 存进本机设置而不是内存：插件每次启动都会重新换主题，App 重启后内存里的记录就成了插件主题本身。
  String _themeBeforeKey(String id) => 'plugin.themeBefore.$id';

  Map<String, dynamic>? _themeBefore(String id) {
    final raw = ref.read(prefsProvider).getString(_themeBeforeKey(id));
    if (raw == null) return null;
    final j = jsonDecode(raw);
    return j is Map<String, dynamic> ? j : null;
  }

  Future<void> _rememberTheme(String id, AppSettings before, String applied) async {
    final first = _themeBefore(id) ??
        {
          'themeId': before.themeId,
          'finish': before.finish.name,
          'palette': before.palette.name,
          'themeMode': before.themeMode.name,
          'fontSize': before.fontSize,
          'motion': before.motion,
          'aurora': before.aurora,
          'appearance': before.appearance.toJson(),
        };
    await ref.read(prefsProvider).setString(_themeBeforeKey(id), jsonEncode({...first, 'applied': applied}));
  }

  void _restoreTheme(String id) {
    final j = _themeBefore(id);
    if (j == null) return;
    unawaited(ref.read(prefsProvider).remove(_themeBeforeKey(id)));
    T pick<T extends Enum>(List<T> values, Object? name, T fallback) =>
        values.where((v) => v.name == name).firstOrNull ?? fallback;
    ref.read(settingsProvider.notifier).update((s) => s.themeId != j['applied']
        ? s
        : s.copyWith(
            themeId: '${j['themeId'] ?? ''}',
            finish: pick(Finish.values, j['finish'], s.finish),
            palette: pick(Palette.values, j['palette'], s.palette),
            themeMode: pick(ThemeMode.values, j['themeMode'], s.themeMode),
            fontSize: j['fontSize'] is num ? (j['fontSize'] as num).toDouble() : s.fontSize,
            motion: j['motion'] is bool ? j['motion'] as bool : s.motion,
            aurora: j['aurora'] is bool ? j['aurora'] as bool : s.aurora,
            appearance: Appearance.fromJson(j['appearance']),
          ));
  }

  SlotContribution _jsSlot(InstalledPlugin p, String slot, String id, int order,
    Future<Object?> Function(Object?) invoke,
  ) {
    Map<String, dynamic> visible(Map<String, Object?> ctx) => {
      for (final entry in ctx.entries)
        if (entry.key != 'text' && entry.key != 'input' || _allows(p, 'chat.read')) entry.key: entry.value,
    };
    return SlotContribution(id: id, owner: p.id, order: order,
      build: (context, ctx) {
        final data = visible(ctx);
        return _asyncNode(context, p, slot, () => invoke(data),
          identity: (p.id, id, jsonEncode(data)), data: ctx,
          revision: _slotVersion(p.id, slot, id));
      },
      menuItems: slot == SlotId.composerPlus || slot == SlotId.messageActions ? (ctx) async {
        final node = _map(await invoke(visible(ctx)));
        final children = const {'list', 'column'}.contains(node['type']) ? _list(node['children']) : [node];
        return [
          for (final raw in children)
            ?_menuItem(p, slot, _map(raw), ctx),
        ];
      } : null,
    );
  }

  SlotMenuItem? _menuItem(InstalledPlugin p, String slot, Map<String, dynamic> node, Map<String, Object?> ctx) {
    final props = _map(node['props']);
    final label = props['label'] ?? props['title'] ?? props['text'];
    if (label is! String || label.isEmpty) return null;
    return SlotMenuItem(label: label, sub: '${props['subtitle'] ?? props['sub'] ?? ''}', onTap: (context) {
      _sheet[p.id] = context;
      if (_map(node['on'])['tap'] case final String action) _uiAction(p, slot, action, _actionData(props['data'], ctx));
    });
  }

  Widget _asyncNode(BuildContext context, InstalledPlugin p, String slot, Future<Object?> Function() load,
    {required Object identity, required int revision, Map<String, Object?> data = const {}, Widget Function()? fallback}
  ) => _PluginNode(key: ValueKey(identity), revision: revision, fallback: fallback,
    load: () async {
      final Object? node;
      try {
        node = await load();
      } catch (error) {
        // 插槽出错时界面上留空（不挡对话），但原话记进插件日志，不能悄悄吞掉。
        _log(p.id, 'error', '插槽 $slot 出错：$error');
        rethrow;
      }
      final settings = slot == SlotId.settingsSections && p.manifest.settings.isNotEmpty
          ? _visibleSettings(p, await _store.settings(p.id)) : null;
      return (node: node, settings: settings);
    },
    buildNode: (ctx, node, settings) => UiNodeView(
      node: _safeNode(p, node), baseDir: p.dir,
      settingsValue: settings == null ? null : (key) => settings[key],
      onSettingChanged: settings == null ? null : (key, value) {
        if (p.manifest.settings.any((field) => field.key == key && field.type != 'secret')) {
          unawaited(setSetting(p.id, key, value));
        }
      },
      onAction: (id, payload) {
        _sheet[p.id] = ctx;
        if (ShellAction.all.contains(id)) {
          final handler = _kernel.caps.get<ShellActionHandler>(ShellCap.actions);
          if (handler != null) {
            unawaited(handler.handle(ctx, id, _map(payload).cast<String, Object?>()));
          }
        }
        _uiAction(p, slot, id, _actionData(payload, data));
      },
    ),
  );

  Object? _actionData(Object? data, Map<String, Object?> context) => {
    ..._map(data),
    if (context['chatId'] case final String id) 'chatId': id,
    if (context['messageId'] case final String id) 'messageId': id,
  };

  Map<String, dynamic> _safeNode(InstalledPlugin p, Map<String, dynamic> node, [int depth = 0]) {
    if (node.isEmpty || depth >= 20) return {'type': 'spacer'};
    final props = _map(node['props']);
    final type = node['type'];
    if (const {'image', 'icon', 'webview', 'background', 'avatar'}.contains(type)) {
      for (final key in ['src', 'fallbackSrc', 'path', 'url', 'asset', 'name', 'page', 'file']) {
        final value = props[key];
        if (value is! String || value.trim().isEmpty) continue;
        if (type == 'background' && value.trim() == 'wallpaper') continue;
        if (type == 'avatar' && key == 'name') continue;
        final uri = Uri.tryParse(value);
        if (uri != null && uri.hasScheme) {
          if (type == 'webview' || uri.scheme != 'https' || !_allowsNetworkHost(p, uri.host)) {
            if (type == 'background' || type == 'avatar') {
              props.remove(key);
              continue;
            }
            return {'type': 'spacer'};
          }
        } else if (safePath(value) != value) {
          if (type == 'background' || type == 'avatar') {
            props.remove(key);
            continue;
          }
          return {'type': 'spacer'};
        }
      }
    }
    return {
      'id': node['id'], 'type': type, 'props': props, 'on': _map(node['on']),
      'children': [for (final child in _list(node['children']).take(100)) _safeNode(p, _map(child), depth + 1)],
    };
  }

  void _uiAction(InstalledPlugin p, String slot, String id, Object? data) {
    _kernel.events.emit(Ev.uiAction, {'slot': slot, 'plugin': p.id, 'actionId': id, 'data': data});
  }

  void _legacySlots(InstalledPlugin p, Kernel k) {
    for (final toggle in p.manifest.toggles) {
      if (toggle.place == 'topbar') {
        k.slots.contribute(SlotId.chatHeaderActions, SlotContribution(
          id: 'toggle.${toggle.id}', owner: p.id,
          build: (_, _) => PluginToggleButton(plugin: p, toggle: toggle),
        ));
      } else {
        k.slots.contribute(SlotId.composerPlus, SlotContribution(id: 'toggle.${toggle.id}', owner: p.id, menuItems: (_) => [
          SlotMenuItem(label: toggle.label, icon: pluginIcon(p, toggle.icon),
            sub: this.toggle(p.id, toggle.id) ? '已开启' : '已关闭',
            onTap: (_) => setToggle(p.id, toggle.id, !this.toggle(p.id, toggle.id))),
        ]));
      }
    }
    for (final command in p.manifest.commands) {
      final slot = command.place == 'message' ? SlotId.messageActions : SlotId.composerPlus;
      k.slots.contribute(slot, SlotContribution(id: 'command.${command.id}', owner: p.id, menuItems: (ctx) => [
        SlotMenuItem(label: command.name, sub: command.sub, icon: pluginIcon(p, command.icon), onTap: (context) {
          final message = ctx['text'];
          final chatId = ctx['chatId'];
          final chat = chatId is String ? ref.read(chatsProvider.notifier).byId(chatId) : null;
          final last = chat?.messages.where((m) => m.role == 'assistant' && m.content.isNotEmpty).lastOrNull;
          final legacy = slot == SlotId.messageActions
              ? {'messageText': message ?? '', 'input': '', 'last': message ?? ''}
              : {'input': '${ctx['input'] ?? ''}'.trim(), 'last': last?.content ?? '', 'chatId': chatId};
          return runPluginCommand(context, p, command, {...ctx, ...legacy});
        }),
      ]));
    }
    for (final panel in p.manifest.panels) {
      final id = 'panel.${panel.id}';
      if (panel.place == 'settings') {
        k.slots.contribute(SlotId.settingsSections, SlotContribution(id: id, owner: p.id,
          build: (context, _) => SheetListRow(title: panel.title, leading: pluginIcon(p, panel.icon),
            onTap: () => showPluginPanel(context, p, panel))));
      } else if (panel.place == 'plus') {
        k.slots.contribute(SlotId.composerPlus, SlotContribution(id: id, owner: p.id, menuItems: (_) => [
          SlotMenuItem(label: panel.title, icon: pluginIcon(p, panel.icon), onTap: (context) async {
            await showPluginPanel(context, p, panel);
          }),
        ]));
      }
    }
  }

  Map<String, dynamic>? _message(InstalledPlugin p, String chatId, String messageId) {
    if (!_allows(p, 'chat.read')) return null;
    final message = ref.read(chatsProvider.notifier).byId(chatId)?.messages.where((message) => message.id == messageId)
        .firstOrNull;
    return message == null ? null : _chatMessage(message);
  }

  bool _allowsNetworkHost(InstalledPlugin p, String host) =>
      p.manifest.allowsHost(host) && p.granted.any((permission) =>
          permission.startsWith('network:') && p.manifest.networkHosts.contains(permission.substring(8)));

  Future<String Function(String)> _secretResolver(InstalledPlugin p, {Set<String>? used}) async {
    final settings = await _store.settings(p.id);
    final keys = p.manifest.settings.where((field) => field.type == 'secret').map((field) => field.key).toSet();
    return (String value) => value.replaceAllMapped(RegExp(r'\$\{secret:([A-Za-z0-9_]{1,40})\}'), (match) {
      final key = match.group(1);
      if (!keys.contains(key) || settings[key] is! String || settings[key] == '') {
        throw const PluginError('请先填写插件的密钥设置');
      }
      final secret = settings[key] as String;
      used?.add(secret);
      return secret;
    });
  }

  Future<bool> _allowsRequestHost(InstalledPlugin p, String host) async {
    if (_allowsNetworkHost(p, host)) return true;
    if (!_allows(p, 'network:user') || isPrivateHost(host) || host.isEmpty) return false;
    return (await _store.authorizedUrlHosts(p.id)).contains(host);
  }

  Future<bool> _allowsProviderUri(InstalledPlugin p, Uri uri) async {
    if (uri.host.isEmpty || uri.userInfo.isNotEmpty || uri.hasQuery || uri.hasFragment) return false;
    if (ref.read(pluginProviderAllowsLoopbackProvider) && uri.scheme == 'http' &&
        const {'127.0.0.1', 'localhost'}.contains(uri.host)) {
      return p.granted.contains('network:${uri.host}') && p.manifest.declaresHost(uri.host);
    }
    return const {'http', 'https'}.contains(uri.scheme) && await _allowsRequestHost(p, uri.host);
  }

  Future<Object?> _callV2(InstalledPlugin p, String method, Map<String, dynamic> args) async {
    final id = '${args['id'] ?? ''}';
    final scope = _scopes[p.id];
    if (scope == null) throw const PluginError('插件已关闭');
    switch (method) {
      case 'pets.register':
        return _registerPet(p, '${args['dir'] ?? ''}');
      case 'pets.use':
        final store = ref.read(petStoreProvider);
        final known = (await store.list()).any((pet) => pet.id == id);
        if (!known) throw PluginError('没有这只宠物：$id');
        final settings = ref.read(settingsProvider.notifier);
        final previous = ref.read(settingsProvider).petId;
        if (previous == id) return null;
        settings.update((s) => s.copyWith(petId: id));
        _petDisposers.putIfAbsent(p.id, () => []).add(() {
          if (ref.mounted && ref.read(settingsProvider).petId == id) {
            ref.read(settingsProvider.notifier).update((s) => s.copyWith(petId: previous));
          }
        });
        return null;
      case 'data.characters.list':
        return [for (final character in ref.read(bookProvider).characters) _characterJson(character)];
      case 'data.characters.get':
        final character = ref.read(bookProvider.notifier).char(id);
        return character == null ? null : _characterJson(character);
      case 'data.characters.update':
        final book = ref.read(bookProvider.notifier);
        final character = book.char(id);
        if (character == null) return null;
        final patch = _map(args['patch']);
        final editable = _characterJson(character);
        final next = Character.fromJson({
          ...character.toJson(),
          for (final entry in patch.entries)
            if (editable.containsKey(entry.key) && !const {'id', 'kind', 'builtin'}.contains(entry.key))
              entry.key: entry.value is String ? safeChatText(ref, entry.value as String) : entry.value,
        });
        book.upsert(next);
        return null;
      case 'data.memory.list':
        return _listMemory(_map(args['options']));
      case 'data.memory.search':
      case 'data.memory.records':
      case 'data.memory.profile':
      case 'data.memory.commit':
      case 'data.memory.undo':
        return _memoryData(p, method.substring('data.memory.'.length), args);
      case 'data.memory.add':
        final item = _map(args['item']);
        final text = safeChatText(ref, _clipText((item['text'] as String? ?? '').trim(), 10000));
        if (text.isEmpty) return null;
        final service = _kernel.caps.get<MemoryService>(CapKey.memory);
        final scope = item['scope'] as String? ?? 'global';
        final character = item['characterId'] as String?;
        if (scope == 'character' && (character == null || ref.read(bookProvider.notifier).char(character) == null)) {
          throw const PluginError('找不到角色');
        }
        if (service is CompatMemory) {
          await service.add(MemoryItem(id: '', text: text, scope: scope, characterId: character),
            origin: 'plugin:${p.id}');
        } else if (service != null) {
          final chatId = ref.read(currentChatProvider) ?? '';
          await service.extract(chatId: chatId, userText: text, reply: '');
        }
        return null;
      case 'data.memory.remove':
        await _kernel.caps.get<MemoryService>(CapKey.memory)?.remove(id);
        return null;
      case 'data.knowledge.bases':
        final service = _kernel.caps.get<KnowledgeService>(CapKey.knowledge);
        return [for (final base in await service?.bases() ?? const <({String id, String name})>[])
          {'id': base.id, 'name': base.name},
        ];
      case 'data.knowledge.search':
        final query = safeChatText(ref, args['query'] as String? ?? '');
        final ids = _list(_map(args['options'])['baseIds']).whereType<String>().toList();
        final service = _kernel.caps.get<KnowledgeService>(CapKey.knowledge);
        return [for (final hit in await service?.search(query, baseIds: ids) ?? const <KnowledgeHit>[]) _knowledgeHit(hit)];
      case 'data.knowledge.createBase':
        final service = _kernel.caps.get<KnowledgeService>(CapKey.knowledge);
        final name = safeChatText(ref, (args['name'] as String? ?? '').trim());
        if (name.isEmpty) throw const PluginError('请填写知识库名称');
        return service is CompatKnowledge ? (await service.create(name))?.toJson() : null;
      case 'data.knowledge.addEntry':
        final service = _kernel.caps.get<KnowledgeService>(CapKey.knowledge);
        final entry = _map(args['entry']);
        final title = safeChatText(ref, (entry['title'] as String? ?? '').trim());
        final content = safeChatText(ref, (entry['content'] as String? ?? '').trim());
        final record = service is CompatKnowledge
            ? await service.addEntry(id, title, content, origin: 'plugin:${p.id}') : null;
        return record == null ? null : {...record.toJson(), 'content': record.text,
          'updatedAt': record.createdAt.millisecondsSinceEpoch};
      case 'data.knowledge.removeEntry':
        final store = _kernel.caps.get<MemoryStore>(MemCap.store);
        final record = await store?.record(args['entryId'] as String? ?? '');
        if (record != null && record.scope == MemScope.library(id)) {
          await store?.commit([ArchiveOp(target: record.id)], origin: 'plugin:${p.id}');
        }
        return null;
      case 'data.knowledge.attach':
      case 'data.knowledge.detach':
        final chatId = args['chatId'];
        final service = _kernel.caps.get<KnowledgeService>(CapKey.knowledge);
        if (chatId is String && ref.read(chatsProvider.notifier).byId(chatId) != null &&
            (await service?.bases())?.any((base) => base.id == id) == true) {
          await setMemoryChatLibrary(_kernel, chatId, id, method.endsWith('.attach'));
        }
        return null;
      case 'data.chats.list':
        final options = _map(args['options']);
        final filterChar = options['characterId'] as String?;
        final offset = (options['offset'] is int ? options['offset'] as int : 0).clamp(0, 100000);
        final limit = options['limit'] is int ? (options['limit'] as int).clamp(1, 500) : null;
        final now = ref.read(promptClockProvider)();
        var chats = ref.read(chatsProvider);
        if (filterChar != null && filterChar.isNotEmpty) {
          chats = chats.where((c) => c.characterId == filterChar).toList();
        }
        final sliced = limit == null ? chats.skip(offset) : chats.skip(offset).take(limit);
        return [for (final chat in sliced) _chatSummary(chat, now)];
      case 'data.chats.stats':
        final options = _map(args['options']);
        final filterChar = options['characterId'] as String?;
        final now = ref.read(promptClockProvider)();
        final chats = [
          for (final chat in ref.read(chatsProvider))
            if (filterChar == null || filterChar.isEmpty || chat.characterId == filterChar) chat,
        ];
        DateTime? earliest;
        DateTime? latest;
        var msgCount = 0;
        for (final chat in chats) {
          msgCount += chat.messages.length;
          for (final m in chat.messages) {
            if (m.at.millisecondsSinceEpoch <= 0) continue;
            if (earliest == null || m.at.isBefore(earliest)) earliest = m.at;
            if (latest == null || m.at.isAfter(latest)) latest = m.at;
          }
        }
        final daysTogether = earliest == null ? 0 : _daysBetweenInclusive(earliest, now);
        return {
          'chatCount': chats.length,
          'messageCount': msgCount,
          'firstMessageAt': earliest?.millisecondsSinceEpoch,
          'lastMessageAt': latest?.millisecondsSinceEpoch,
          'daysTogether': daysTogether,
        };
      case 'data.chats.get':
        _need(p, id == ref.read(currentChatProvider) ? 'chat.read' : 'chats.read');
        final chat = ref.read(chatsProvider.notifier).byId(id);
        if (chat == null) return null;
        final now = ref.read(promptClockProvider)();
        return {
          ..._chatSummary(chat, now),
          'model': chat.model, 'kbIds': await memoryChatLibraries(_kernel, chat.id),
          'messages': [for (final message in chat.messages) _chatMessage(message)],
        };
      case 'capabilities.has':
        final key = args['key'];
        if (key is! String || !capabilityPermissions.containsKey(key)) return false;
        return _kernel.caps.get<Object>(key) != null || _kernel.caps.all<Object>(key).isNotEmpty;
      case 'capabilities.call':
        return _callCapability(p, args);
      case 'slots.refresh':
        final slot = args['slot'];
        if (slot is! String) return null;
        final key = (p.id, slot, args['id'] as String?);
        _slotVersions.update(key, (value) => value + 1, ifAbsent: () => 1);
        _kernel.refreshSlots();
        return null;
      case 'render.refresh':
        final messageId = args['messageId'];
        if (messageId is String) {
          _renderVersions.update((p.id, messageId), (value) => value + 1, ifAbsent: () => 1);
          _renderChanges.ping();
        }
        return null;
      case 'ui.sheet':
        final node = _map(args['node']);
        if (node['panel'] case final String panel) return callHost(p.id, 'ui.openPanel', {'id': panel, 'data': node['data']});
        final context = _uiContext(p);
        if (context == null) return null;
        final owner = Object();
        (_openSheets[p.id] ??= []).add(owner);
        try {
          return await showUiSheet(context, owner: owner, node: _safeNode(p, node), baseDir: p.dir,
            onAction: (id, data) => _uiAction(p, 'sheet', id, data));
        } finally {
          _openSheets[p.id]?.remove(owner);
        }
      case 'ui.closeSheet':
        if (_openSheets[p.id]?.lastOrNull case final owner?) {
          if (_uiContext(p) case final context?) closeUiSheet(context, args['result'], owner);
        }
        return null;
      case 'ui.confirm':
        final context = _uiContext(p);
        return context == null ? false : showUiConfirm(context, '${args['text'] ?? ''}');
      case 'ui.copy':
        await Clipboard.setData(ClipboardData(text: '${args['text'] ?? ''}'));
        return null;
      case 'appearance.get':
        final context = _uiContext(p);
        return _appearance(context == null ? null : Tok.of(context), ref.read(settingsProvider));
      case 'appearance.loadFont':
        final family = '${args['family'] ?? ''}'.trim();
        if (!RegExp(r'^[A-Za-z0-9_-]{1,40}$').hasMatch(family)) throw PluginError('字体名只能用英文、数字、- 和 _：$family');
        final rel = safePath('${args['path'] ?? ''}');
        final file = rel == null ? null : File('${p.dir}/$rel');
        if (file == null || !file.existsSync()) throw PluginError('找不到插件包里的字体：${args['path']}');
        if (!RegExp(r'\.(ttf|otf)$', caseSensitive: false).hasMatch(file.path)) throw PluginError('字体只支持 ttf / otf：${args['path']}');
        final bytes = await file.readAsBytes();
        try {
          await (FontLoader(family)..addFont(Future.value(ByteData.sublistView(bytes)))).load();
        } catch (e) {
          throw PluginError('字体加载失败：$e');
        }
        _loadedFonts.add(family);
        return null;
      case 'appearance.setTokens':
        final value = _map(args['value']).cast<String, Object?>();
        final problems = tokenProblems(value);
        if (value['fontFamily'] case final String family when !_loadedFonts.contains(family)) {
          problems.add('字体 $family 还没加载：先调用 deeply.appearance.loadFont(\'$family\', 包内路径)');
        }
        if (problems.isNotEmpty) throw PluginError(problems.join('；'));
        final disposers = _styleDisposers.putIfAbsent(p.id, () => {});
        final clear = disposers.remove('tokens');
        if (value.isNotEmpty) {
          disposers['tokens'] = scope.caps.provide(CapKey.appearanceTokens, value, owner: p.id, priority: ++_appearanceOrder);
        }
        clear?.call();
        return null;
      case 'appearance.setComponentStyle':
        final name = '${args['component'] ?? ''}';
        final style = _map(args['style']).cast<String, Object?>();
        final problems = styleProblems(name, style);
        if (problems.isNotEmpty) throw PluginError(problems.join('；'));
        if (style['bgImage'] case final Map<String, Object?> image) {
          final rel = safePath('${image['path']}');
          final file = rel == null ? null : File('${p.dir}/$rel');
          if (file == null || !file.existsSync()) throw PluginError('$name.bgImage 找不到插件包里的图：${image['path']}');
          style['bgImage'] = {...image, 'file': file.path};
        }
        final disposers = _styleDisposers.putIfAbsent(p.id, () => {});
        disposers.remove(name)?.call();
        if (style.isNotEmpty) disposers[name] = scope.styles.setStyle(name, style, owner: p.id);
        return null;
      case 'appearance.setIcons':
        final raw = _map(args['icons']);
        final sanitized = <String, String>{};
        for (final entry in raw.entries) {
          final value = entry.value;
          if (value is! String || value.trim().isEmpty) continue;
          final v = value.trim();
          if (resolveBuiltinIconData(v) != null || safePath(v) == v) {
            sanitized[entry.key.trim()] = v;
          }
        }
        _iconDisposers.remove(p.id)?.call();
        if (sanitized.isNotEmpty) {
          _iconDisposers[p.id] = ref.read(iconsProvider).setIcons(sanitized, owner: p.id, baseDir: p.dir);
        }
        return null;
      case 'appearance.getIcons':
        return ref.read(iconsProvider).snapshot();
      case 'shell.setHome':
        final pageId = args['pageId'];
        if (pageId is! String || pageId.trim().isEmpty) throw const PluginError('需要有效的 pageId');
        final cfg = _shellConfigs.putIfAbsent(p.id, () => _PluginShellConfig());
        cfg.homePageId = pageId.trim();
        if (args['priority'] is int) cfg.priority = (args['priority'] as int).clamp(-99, 99);
        _publishPluginShell(p, scope, cfg);
        return null;
      case 'shell.setNav':
        final cfg = _shellConfigs.putIfAbsent(p.id, () => _PluginShellConfig());
        cfg.nav = ShellNavSpec.parse(args['nav']);
        _publishPluginShell(p, scope, cfg);
        return null;
      case 'shell.openPage':
        if (!_allows(p, 'shell') && !_allows(p, 'pages') && !_allows(p, 'ui')) {
          throw const PluginError('PermissionDenied: 需要 shell、pages 或 ui 权限');
        }
        final pageId = '${args['pageId'] ?? ''}'.trim();
        if (pageId.isEmpty) throw const PluginError('需要有效的 pageId');
        final params = _map(args['params']).cast<String, Object?>();
        final ctx = _uiContext(p);
        final handler = _kernel.caps.get<ShellActionHandler>(ShellCap.actions);
        if (ctx != null && handler != null) {
          await handler.handle(ctx, ShellAction.openPage, {'pageId': pageId, ...params});
        } else {
          ref.read(shellControllerProvider.notifier).openPage(pageId, params: params);
        }
        return null;
      case 'shell.action':
        if (!_allows(p, 'shell') && !_allows(p, 'pages') && !_allows(p, 'ui')) {
          throw const PluginError('PermissionDenied: 需要 shell、pages 或 ui 权限');
        }
        final action = '${args['action'] ?? ''}'.trim();
        if (!ShellAction.all.contains(action)) throw PluginError('不支持的动作 $action');
        final data = _map(args['data']).cast<String, Object?>();
        final ctx = _uiContext(p);
        final handler = _kernel.caps.get<ShellActionHandler>(ShellCap.actions);
        if (ctx != null && handler != null) {
          return await handler.handle(ctx, action, data);
        }
        if (action == ShellAction.openPage) {
          final pageId = '${data['pageId'] ?? data['id'] ?? ''}'.trim();
          if (pageId.isNotEmpty) {
            ref.read(shellControllerProvider.notifier).openPage(pageId, params: data);
            return true;
          }
        } else if (action == ShellAction.shellHome || action == ShellAction.shellBack) {
          ref.read(shellControllerProvider.notifier).goHome();
          return true;
        }
        return false;
      case 'shell.current':
        final active = _kernel.caps.get<AppShellSpec>(ShellCap.shell);
        final shellState = ref.read(shellControllerProvider);
        return {
          'owner': active?.owner,
          'homePageId': active?.homePageId,
          'activePageId': shellState.activePageId ?? active?.homePageId,
          'nav': active?.nav?.toJson(),
          'pages': [for (final page in resolveShellPages(_kernel.caps)) page.toJson()],
        };
      case 'pages.refresh':
        final pageId = args['pageId'] as String?;
        _pageVersions.update((p.id, pageId), (v) => v + 1, ifAbsent: () => 1);
        _pageChanges.ping();
        return null;
      case 'pages.list':
        return [for (final page in resolveShellPages(_kernel.caps)) page.toJson()];
    }
    throw PluginError('不认识的接口 $method');
  }

  void _publishPluginShell(InstalledPlugin p, Kernel scope, _PluginShellConfig cfg) {
    final prev = _shellDisposers.remove(p.id);
    _shellDisposers[p.id] = scope.caps.provide<AppShellSpec>(
      ShellCap.shell,
      AppShellSpec(
        owner: p.id,
        homePageId: cfg.homePageId,
        nav: cfg.nav,
        isBuiltinDefault: false,
      ),
      owner: p.id,
      priority: cfg.priority,
    );
    prev?.call();
  }

  Map<String, Object?> _chatSummary(Chat chat, DateTime now) {
    DateTime? firstAt;
    for (final m in chat.messages) {
      if (m.at.millisecondsSinceEpoch <= 0) continue;
      if (firstAt == null || m.at.isBefore(firstAt)) firstAt = m.at;
    }
    return {
      'id': chat.id,
      'title': chat.title,
      'mode': chat.mode,
      'characterId': chat.characterId,
      'updated': chat.updated.millisecondsSinceEpoch,
      'messageCount': chat.messages.length,
      'firstMessageAt': firstAt?.millisecondsSinceEpoch,
      'daysSinceFirst': firstAt == null ? null : _daysBetweenInclusive(firstAt, now),
    };
  }

  static int _daysBetweenInclusive(DateTime from, DateTime to) {
    final start = DateTime(from.year, from.month, from.day);
    final end = DateTime(to.year, to.month, to.day);
    final diff = end.difference(start).inDays;
    return diff < 0 ? 1 : diff + 1;
  }

  int _appearanceOrder = 0;
  /// 已注册到引擎的插件字体（Flutter 不能卸载字体；停用插件时令牌撤回，字体就不再被用到）。
  final _loadedFonts = <String>{};

  /// 插件包里的一个宠物包目录 → 登记成可选宠物。包格式和导入的宠物包完全一样，校验不过就报具体原因。
  Future<String> _registerPet(InstalledPlugin p, String dir) async {
    final rel = dir.replaceAll('\\', '/').replaceAll(RegExp(r'/+$'), '');
    if (rel.isEmpty || rel.startsWith('/') || rel.split('/').contains('..')) {
      throw PluginError('宠物目录必须是插件包里的相对路径：$dir');
    }
    final root = '${p.dir}/$rel';
    final file = File('$root/pack.json');
    if (!await file.exists()) throw PluginError('宠物目录里没有 pack.json：$rel');
    final Map<String, dynamic> json;
    try {
      json = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    } catch (e) {
      throw PluginError('pack.json 读不出来：$e');
    }
    final PetPack pack;
    try {
      pack = PetPack.parse(json);
    } catch (e) {
      throw PluginError('宠物包格式不对：$e');
    }
    final missing = [
      for (final a in pack.anims.values)
        if (!await File('$root/${a.sheet}').exists()) a.sheet,
    ];
    if (missing.isNotEmpty) throw PluginError('宠物包缺图：${missing.toSet().join('、')}');
    final packId = '${json['id'] ?? 'pet'}';
    final id = '${p.id}.$packId';
    final store = ref.read(petStoreProvider);
    final undo = store.provide(id, '${json['name'] ?? packId}', root);
    ref.invalidate(petListProvider);
    ref.invalidate(petPackProvider(id));
    _petDisposers.putIfAbsent(p.id, () => []).add(() {
      undo();
      if (ref.mounted) {
        ref.invalidate(petListProvider);
        ref.invalidate(petPackProvider(id));
      }
    });
    return id;
  }

  Map<String, dynamic> _characterJson(Character character) => {
    ...(character.toJson()
      ..remove('avatar')
      ..remove('pet')
      ..removeWhere((key, _) => character.builtin && const {'systemPrompt', 'postHistory'}.contains(key))),
    'hasAvatar': character.avatar != null && character.avatar!.isNotEmpty,
  };

  Map<String, dynamic> _chatMessage(Msg message) => {
    'id': message.id, 'role': message.role, 'content': safeChatText(ref, message.content),
    'reasoning': safeChatText(ref, message.reasoning),
    'at': message.at.millisecondsSinceEpoch,
    if (message.images.isNotEmpty) 'images': message.images,
    if (message.files.isNotEmpty) 'files': [
      for (final file in message.files) {...file.toJson(), 'text': safeChatText(ref, file.text)},
    ],
  };

  Future<List<Map<String, Object?>>> _listMemory(Map<String, dynamic> options) async {
    final service = _kernel.caps.get<MemoryService>(CapKey.memory);
    final characterId = options['characterId'] as String?;
    final scope = options['scope'] as String?;
    final items = service is _JsMemory
        ? await service.listWithOptions(characterId: characterId, scope: scope)
        : await service?.list(characterId: characterId) ?? const [];
    return [for (final item in items) if (scope == null || item.scope == scope) _memoryItem(item)];
  }

  Future<Object?> _memoryData(InstalledPlugin p, String method, Map<String, dynamic> args) async {
    _need(p, method == 'commit' || method == 'undo' ? 'memory.write' : 'memory.read');
    final store = _kernel.caps.get<MemoryStore>(MemCap.store);
    switch (method) {
      case 'search':
        final recall = _kernel.caps.get<MemoryRecall>(MemCap.recall);
        if (recall == null) return [];
        final raw = args['query'];
        final query = raw is String
            ? MemoryQuery(text: raw, scopes: {
                for (final chat in ref.read(chatsProvider)) MemScope.chat(chat.id),
                for (final record in await store?.records() ?? const <MemoryRecord>[]) record.scope,
              })
            : mem.decodeQuery(mem.object(raw));
        return [for (final hit in await recall.search(query))
          if (query.scopes.contains(hit.scope) && query.layers.contains(hit.layer)) hit.toJson()];
      case 'records':
        final scope = _map(args['options'])['scope'] as String?;
        return [for (final record in await store?.records(scopes: scope == null ? null : {scope}) ?? const <MemoryRecord>[])
          record.toJson()];
      case 'profile':
        final scope = args['scope'] as String;
        return (await store?.profile(scope))?.toJson();
      case 'undo':
        final token = args['token'] as String;
        if (_memoryUndoOwners[token] != p.id || store == null) return false;
        if (!identical(store, _memoryUndoStores[token])) return false;
        final result = await store.undo(token);
        _memoryUndoOwners.remove(token);
        _memoryUndoStores.remove(token);
        return result;
      case 'commit':
        if (store == null) throw const PluginError('记忆存储暂不可用');
        final chat = ref.read(chatsProvider.notifier).byId(ref.read(currentChatProvider));
        final ops = <MemoryOp>[];
        final rejected = <({Map<String, Object?> op, String reason})>[];
        bool allowed(String scope) => mem.validScope(scope) && (chat?.mode != 'rp' ||
          scope == MemScope.chat(chat!.id) || scope == MemScope.character(chat.characterId ?? ''));
        for (final raw in _list(args['ops'])) {
          final row = _map(raw);
          try {
            final op = decodeOp(row);
            final ids = switch (op) {
              UpdateOp() => [op.target], ArchiveOp() => [op.target], MergeOp() => op.targets, _ => <String>[],
            };
            final scopes = [
              if (op is AddOp) op.scope,
              if (op is ProfileOp) op.scope,
              if (op is BranchOp) op.scope,
              for (final id in ids) (await store.record(id))?.scope ?? '',
            ];
            final text = switch (op) {
              AddOp() => op.text, UpdateOp() => op.text, MergeOp() => op.text, ProfileOp() => op.text,
              BranchOp() => op.text, _ => null,
            };
            final title = switch (op) {
              AddOp() => op.title, UpdateOp() => op.title, MergeOp() => op.title, _ => null,
            };
            final sources = switch (op) {
              AddOp() => op.sources, UpdateOp() => op.sources, _ => const <MemSource>[],
            };
            if (op is EpisodeOp || (op is UpdateOp && op.pinned != null) || !scopes.every(allowed) ||
                (text != null && !validMemoryText(text)) || (title != null && !validMemoryText(title)) ||
                sources.any((source) => source.chatId != chat?.id ||
                  !chat!.messages.map((message) => message.id).toSet().containsAll(source.msgIds))) {
              throw const FormatException('操作超出允许范围');
            }
            ops.add(op);
          } on FormatException catch (error) {
            rejected.add((op: row, reason: error.message));
          } on TypeError {
            rejected.add((op: row, reason: '操作字段无效'));
          }
        }
        final result = await store.commit(ops, origin: 'plugin:${p.id}');
        if (result.undoToken case final String token) {
          _memoryUndoOwners[token] = p.id;
          _memoryUndoStores[token] = store;
        }
        return encodeCommit(CommitResult(applied: result.applied,
          rejected: [...rejected, ...result.rejected], undoToken: result.undoToken));
    }
    throw const PluginError('不认识的记忆方法');
  }

  final _memoryUndoOwners = <String, String>{};
  final _memoryUndoStores = <String, MemoryStore>{};

  Future<Object?> _callCapability(InstalledPlugin p, Map<String, dynamic> call) async {
    final method = call['method'];
    final args = _list(call['args']);
    final first = args.firstOrNull;
    final text = first is String ? first : '';
    switch (call['key']) {
      case MemCap.recall:
        if (method == 'search') return _memoryData(p, 'search', {'query': first});
      case MemCap.store:
        if (method == 'records') return _memoryData(p, 'records', {'options': first});
        if (method == 'profile') return _memoryData(p, 'profile', {'scope': first});
        if (method == 'commit') return _memoryData(p, 'commit', {'ops': first});
        if (method == 'undo') return _memoryData(p, 'undo', {'token': first});
      case CapKey.web:
        if (method != 'search') break;
        if (p.manifest.networkHosts.isEmpty && !_allows(p, 'network:user')) {
          throw const PluginError('联网能力需要 network 权限');
        }
        final service = _kernel.caps.get<WebService>(CapKey.web);
        return [if (service != null) for (final hit in await service.search(text)) _webHit(hit)];
      case CapKey.knowledge:
        _need(p, 'knowledge.read');
        final service = _kernel.caps.get<KnowledgeService>(CapKey.knowledge);
        if (method == 'list' || method == 'bases') {
          return [if (service != null) for (final base in await service.bases()) {'id': base.id, 'name': base.name}];
        }
        if (method == 'search') {
          final ids = args.length > 1 ? _list(_map(args[1])['baseIds']).whereType<String>().toList() : <String>[];
          return [if (service != null) for (final hit in await service.search(text, baseIds: ids)) _knowledgeHit(hit)];
        }
      case CapKey.memory:
        final service = _kernel.caps.get<MemoryService>(CapKey.memory);
        if (method == 'remove') {
          _need(p, 'memory.write');
          await service?.remove(text);
          return null;
        }
        if (method == 'extract') {
          _need(p, 'memory.write');
          _need(p, 'chat.read');
          final turn = _map(first);
          await service?.extract(chatId: '${turn['chatId'] ?? ''}', userText: '${turn['userText'] ?? ''}',
            reply: '${turn['reply'] ?? ''}');
          return null;
        }
        _need(p, 'memory.read');
        if (method == 'list') {
          return _listMemory(_map(first));
        }
        if (method == 'recall') {
          final data = _map(first);
          final ctx = SegmentContext(chatId: '${data['chatId'] ?? ''}', mode: '${data['mode'] ?? 'ask'}',
            characterId: data['characterId'] is String ? data['characterId'] as String : null,
            userText: '${data['userText'] ?? ''}', end: data['end'] is int ? data['end'] as int : 0);
          return [if (service != null) for (final item in await service.recall(ctx)) _memoryItem(item)];
        }
    }
    throw const PluginError('不认识的能力或方法');
  }

  Future<void> _installTheme(InstalledPlugin p, String path, {required bool apply}) async {
    try {
      final j = jsonDecode(await _store.readText(p.id, path));
      if (j is Map<String, dynamic>) await _applyTheme(p, j, apply: apply, base: path.contains('/') ? path.substring(0, path.lastIndexOf('/') + 1) : '');
    } catch (e) {
      _log(p.id, 'error', '主题：$e');
    }
  }

  /// 把插件给的主题打成主题包导入（背景图从插件目录里取）。
  Future<void> _applyTheme(InstalledPlugin p, Map<String, dynamic> theme, {bool apply = true, String base = ''}) async {
    final problems = themeProblems(theme);
    if (problems.isNotEmpty) throw PluginError(problems.join('；'));
    final sink = themeSink ?? _importThemeZip;
    final j = <String, dynamic>{...theme, 'id': theme['id'] ?? 'plugin_${p.id}', 'name': theme['name'] ?? p.manifest.name};
    final archive = Archive();
    for (final mode in ['light', 'dark']) {
      if (j[mode] is! Map) continue;
      final colors = j[mode] = Map<String, dynamic>.from(j[mode] as Map);
      final bg = colors['background'];
      final rel = bg is String ? safePath('$base$bg') : null;
      if (rel != null) {
        final f = File('${p.dir}/$rel');
        // 主题包只收同层文件：图片改用文件名
        final name = rel.split('/').last;
        if (await f.exists() && archive.findFile(name) == null) {
          final bytes = await f.readAsBytes();
          archive.addFile(ArchiveFile(name, bytes.length, bytes));
        }
        colors['background'] = name;
      }
    }
    final manifest = utf8.encode(jsonEncode(j));
    archive.addFile(ArchiveFile('theme.json', manifest.length, manifest));
    final before = ref.read(settingsProvider);
    await sink(Uint8List.fromList(ZipEncoder().encode(archive)), apply: apply);
    if (apply) await _rememberTheme(p.id, before, ref.read(settingsProvider).themeId);
  }
}

String _clipText(String s, int n) => s.length > n ? '${s.substring(0, n)}…' : s;

final pluginHostProvider = NotifierProvider<PluginHost, PluginHostState>(PluginHost.new);

final pluginProviderAllowsLoopbackProvider = Provider<bool>((ref) => false);
final _settingsOwner = Object();

Map<String, dynamic> _map(Object? value) => _stringKeys(value);
Map<String, dynamic> _stringKeys(Object? value) => {
  if (value is Map)
    for (final entry in value.entries)
      if (entry.key is String) entry.key as String: entry.value,
};
List<dynamic> _list(Object? value) => value is List ? value : const [];

class _JsPlugin implements KernelPlugin {
  _JsPlugin(this.plugin, this.start);
  final InstalledPlugin plugin;
  final Future<void> Function(Kernel) start;
  @override
  String get id => plugin.id;
  @override
  String get name => plugin.manifest.name;
  @override
  String get description => plugin.manifest.description;
  @override
  Future<void> apply(Kernel k) => start(k);
}

class _LegacyTurn {
  _LegacyTurn(this.userText, this.history, this.once, this.into, this.onProgress);
  final String userText;
  final List<Map<String, String>> history;
  final Map<String, Map<String, bool>> once;
  final PluginContribution into;
  final void Function(String, String) onProgress;
}

Map<String, Object?> _segmentContext(SegmentContext ctx, {required bool chatRead}) => {
  'chatId': ctx.chatId, 'mode': ctx.mode, 'characterId': ctx.characterId,
  'userText': chatRead ? ctx.userText : '', 'end': ctx.end, 'kbIds': segmentKnowledgeIds[ctx] ?? const [],
};

Map<String, Object?> _segmentJson(Segment segment) => {
  'id': segment.id, 'owner': segment.owner, 'builtin': segment.builtin,
  if (!segment.builtin) 'text': segment.text,
};

Map<String, Object?> _llmMessage(LlmMessage message) => {
  'role': message.role, 'content': message.content,
  if (message.images.isNotEmpty) 'images': message.images,
  'toolCalls': ?message.toolCalls, 'toolCallId': ?message.toolCallId,
  'serverToolCalls': ?message.serverToolCalls, 'reasoning': ?message.reasoning,
};

Map<String, Object?> _draftJson(RequestDraft draft, {required bool includeMessages, List<LlmMessage>? messages}) => {
  'chatId': draft.chatId, 'mode': draft.mode, 'characterId': draft.characterId,
  'provider': draft.provider, 'model': draft.model, 'params': draft.params,
  'kbIds': draft.params['kbIds'] ?? const [],
  'segments': draft.segments.map(_segmentJson).toList(),
  'messages': includeMessages ? (messages ?? draft.messages).map(_llmMessage).toList() : [],
  'supplements': draft.supplements.map(_segmentJson).toList(), 'tools': draft.tools, 'nativeWeb': draft.nativeWeb,
};

Object? _resolveJsonTemplates(Object? value, String Function(String) resolve) => switch (value) {
  String text => resolve(text),
  List items => [for (final item in items) _resolveJsonTemplates(item, resolve)],
  Map entries => {for (final entry in entries.entries) entry.key: _resolveJsonTemplates(entry.value, resolve)},
  _ => value,
};

bool _isStop(Map result) => result['__deeply_stop__'] == true || result['stop'] == true;

Object? _editDraft(InstalledPlugin plugin, RequestDraft draft, Map<String, dynamic> response,
  String event, List<String> models,
) {
  if (response.isEmpty) return null;
  final stopped = _isStop(response);
  final edits = stopped ? _map(response['value']) : response;
  if (edits['params'] is! Map || edits['segments'] is! List || edits['supplements'] is! List ||
      edits['messages'] is! List || edits['tools'] is! List) {
    return stopped ? Intercepted(draft, stopped: true) : null;
  }
  if (plugin.granted.contains('request.write')) {
    if (event == Ev.requestBuild && edits['model'] is String && models.contains(edits['model'])) {
      draft.model = edits['model'] as String;
    }
    if (edits['params'] is Map) {
      final kbIds = draft.params['kbIds'];
      final params = _map(edits['params'])..remove('provider')..remove('model')..remove('kbIds');
      draft.params..clear()..addAll(params);
      if (kbIds != null) draft.params['kbIds'] = kbIds;
    }
  }
  if (event == Ev.requestSend) return stopped ? Intercepted(draft, stopped: true) : draft;
  if (plugin.granted.contains('prompt')) {
    final existing = [...draft.segments, ...draft.supplements];
    final used = <Segment>{};
    List<Segment> merge(List<Segment> original, Object? value) {
      if (value is! List) {
        used.addAll(original);
        return [...original];
      }
      final merged = <Segment>[];
      for (final item in value.whereType<Map>()) {
        final id = item['id'];
        if (id is! String || id.isEmpty) continue;
        final part = [...original, ...existing].where((segment) => segment.id == id && !used.contains(segment)).firstOrNull;
        if (part != null) {
          if (item['owner'] != null && item['owner'] != part.owner) continue;
          used.add(part);
          final text = item['text'];
          merged.add(part.builtin || part.owner != plugin.id || text is! String ? part :
            Segment(id: id, owner: plugin.id, text: _clipText(text, 20000)));
        } else {
          final text = item['text'];
          if (text is! String || existing.any((segment) => segment.id == id) || merged.any((part) => part.id == id)) continue;
          merged.add(Segment(id: id, owner: plugin.id, text: _clipText(text, 20000)));
        }
      }
      return merged;
    }

    // Unedited lists reserve their IDs before accepting moves from the other list.
    if (edits['segments'] is! List) used.addAll(draft.segments);
    if (edits['supplements'] is! List) used.addAll(draft.supplements);
    final system = merge(draft.segments, edits['segments']);
    final supplements = merge(draft.supplements, edits['supplements']);
    draft.segments..clear()..addAll(system);
    draft.supplements..clear()..addAll(supplements);
    if (plugin.granted.contains('chat.read') && edits['messages'] is List) {
      final entries = _list(edits['messages']);
      final messages = [
        for (final entry in entries.whereType<Map>())
          if (entry['content'] is String && const {'system', 'user', 'assistant', 'tool'}.contains(entry['role']))
            LlmMessage(entry['role'] as String, entry['content'] as String,
              images: _list(entry['images']).whereType<String>().toList(),
              toolCalls: entry['toolCalls'] is List ? _list(entry['toolCalls']).whereType<Map>().map(_map).toList() : null,
              toolCallId: entry['toolCallId'] is String ? entry['toolCallId'] as String : null,
              serverToolCalls: entry['serverToolCalls'] is List ? _list(entry['serverToolCalls']) : null,
              reasoning: entry['reasoning'] is String ? entry['reasoning'] as String : null),
      ];
      draft.messages..clear()..addAll(messages);
    }
  }
  if (plugin.granted.contains('tools') && edits['tools'] is List) {
    draft.tools..clear()..addAll([
      for (final entry in _list(edits['tools']).whereType<Map>())
        if (entry['type'] == 'function' && _map(entry['function'])['name'] is String) _map(entry),
    ]);
  }
  return stopped ? Intercepted(draft, stopped: true) : draft;
}

class _JsRenderer extends MessageRenderer implements AsyncMessageRenderer {
  _JsRenderer({required super.owner, super.lang, super.matchMessage, required super.order, this.role, required this.renderNode})
      : super(build: (context, request) => const SizedBox.shrink());

  final String? role;
  final Widget Function(BuildContext, RenderRequest, Widget Function()) renderNode;

  @override
  bool matchesRole(String value) => role == null || role == value;

  @override
  Widget render(BuildContext context, RenderRequest request, Widget Function() fallback) =>
      renderNode(context, request, fallback);
}

class _RenderChanges extends ChangeNotifier {
  void ping() => notifyListeners();
}

typedef _NodeResult = ({Object? node, Map<String, Object?>? settings});

class _PluginNode extends StatefulWidget {
  const _PluginNode({super.key, required this.load, required this.buildNode, required this.revision, this.fallback});
  final Future<_NodeResult> Function() load;
  final Widget Function(BuildContext, Map<String, dynamic>, Map<String, Object?>?) buildNode;
  final int revision;
  final Widget Function()? fallback;

  @override
  State<_PluginNode> createState() => _PluginNodeState();
}

class _PluginNodeState extends State<_PluginNode> {
  late Future<_NodeResult> _node = widget.load();

  @override
  void didUpdateWidget(_PluginNode oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.revision != widget.revision) _node = widget.load();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<_NodeResult>(
    future: _node, builder: (context, snapshot) {
      final result = snapshot.data;
      final node = _map(result?.node);
      return node['type'] is! String ? widget.fallback?.call() ?? const SizedBox.shrink() :
          widget.buildNode(context, node, result?.settings);
    },
  );
}

class _PluginShellConfig {
  String? homePageId;
  ShellNavSpec? nav;
  int priority = 0;
}

/// 渲染 JS 动态注册的整页 UiNode：绝不吞错，出错或返回非法节点时展示错误原文、插件名与「回到内置主页」按钮。
class _PluginPageNode extends StatefulWidget {
  const _PluginPageNode({
    super.key,
    required this.pluginName,
    required this.pluginId,
    required this.pageId,
    required this.revision,
    required this.load,
    required this.buildNode,
    required this.onFallbackHome,
  });

  final String pluginName;
  final String pluginId;
  final String pageId;
  final int revision;
  final Future<Object?> Function() load;
  final Widget Function(BuildContext context, Map<String, dynamic> node) buildNode;
  final VoidCallback onFallbackHome;

  @override
  State<_PluginPageNode> createState() => _PluginPageNodeState();
}

class _PluginPageNodeState extends State<_PluginPageNode> {
  Map<String, dynamic>? _lastValidNode;
  Object? _error;
  bool _loading = true;
  int _reqSeq = 0;

  @override
  void initState() {
    super.initState();
    _fetch();
  }

  @override
  void didUpdateWidget(covariant _PluginPageNode oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.revision != widget.revision || oldWidget.pageId != widget.pageId) {
      _fetch();
    }
  }

  Future<void> _fetch() async {
    final seq = ++_reqSeq;
    if (_lastValidNode == null) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final raw = await widget.load();
      if (!mounted || seq != _reqSeq) return;
      final mapped = _map(raw);
      if (mapped['type'] is! String || (mapped['type'] as String).isEmpty) {
        setState(() {
          _loading = false;
          _error = '页面「${widget.pageId}」未返回有效的 UiNode（缺少字符串 type 字段，实际返回：$raw）';
        });
        return;
      }
      setState(() {
        _loading = false;
        _error = null;
        _lastValidNode = mapped;
      });
    } catch (e) {
      if (!mounted || seq != _reqSeq) return;
      setState(() {
        _loading = false;
        _error = e;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null) {
      return PluginPageErrorView(
        pluginName: widget.pluginName,
        pluginId: widget.pluginId,
        error: '$_error',
        onGoBuiltinHome: widget.onFallbackHome,
        onRetry: _fetch,
      );
    }
    final node = _lastValidNode;
    if (node == null) {
      return _loading
          ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
          : PluginPageErrorView(
              pluginName: widget.pluginName,
              pluginId: widget.pluginId,
              error: '页面「${widget.pageId}」返回为空',
              onGoBuiltinHome: widget.onFallbackHome,
              onRetry: _fetch,
            );
    }
    try {
      return widget.buildNode(context, node);
    } catch (e) {
      return PluginPageErrorView(
        pluginName: widget.pluginName,
        pluginId: widget.pluginId,
        error: '$e',
        onGoBuiltinHome: widget.onFallbackHome,
        onRetry: _fetch,
      );
    }
  }
}

typedef _CapabilityCall = Future<Object?> Function(String method, List<Object?> args);

Map<String, Object?> _webHit(WebHit hit) => {'url': hit.url, 'title': hit.title, 'snippet': hit.snippet, 'site': hit.site};
Map<String, Object?> _knowledgeHit(KnowledgeHit hit) => {'baseId': hit.baseId, 'title': hit.title, 'text': hit.text};
Map<String, Object?> _memoryItem(MemoryItem item) =>
    {'id': item.id, 'text': item.text, 'scope': item.scope, 'characterId': item.characterId};

class _JsWeb implements WebService {
  _JsWeb(this.call);
  final _CapabilityCall call;
  @override
  Future<List<WebHit>> search(String query) async => [
    for (final hit in _list(await call('search', [query])).whereType<Map>())
      if (hit['url'] is String)
        WebHit(url: hit['url'] as String, title: '${hit['title'] ?? ''}',
          snippet: '${hit['snippet'] ?? hit['text'] ?? ''}', site: '${hit['site'] ?? ''}'),
  ];
}

class _JsKnowledge implements KnowledgeService {
  _JsKnowledge(this.call);
  final _CapabilityCall call;
  @override
  Future<List<KnowledgeHit>> search(String query, {List<String> baseIds = const []}) async => [
    for (final hit in _list(await call('search', [query, {'baseIds': baseIds}])).whereType<Map>())
      KnowledgeHit(baseId: '${hit['baseId'] ?? ''}', title: '${hit['title'] ?? ''}', text: '${hit['text'] ?? hit['content'] ?? ''}'),
  ];
  @override
  Future<List<({String id, String name})>> bases() async => [
    for (final base in _list(await call('bases', []) ?? await call('list', [])).whereType<Map>())
      if (base['id'] is String) (id: base['id'] as String, name: '${base['name'] ?? base['id']}'),
  ];
}

class _JsMemory implements MemoryService {
  _JsMemory(this.call);
  final _CapabilityCall call;

  List<MemoryItem> _items(Object? value) => [
    for (final item in _list(value).whereType<Map>())
      if (item['text'] is String)
        MemoryItem(id: '${item['id'] ?? item['text']}', text: item['text'] as String, scope: '${item['scope'] ?? 'global'}',
          characterId: item['characterId'] is String ? item['characterId'] as String : null),
  ];

  @override
  Future<List<MemoryItem>> recall(SegmentContext ctx) async =>
      _items(await call('recall', [_segmentContext(ctx, chatRead: true)]));
  @override
  Future<void> extract({required String chatId, required String userText, required String reply}) async {
    await call('extract', [{'chatId': chatId, 'userText': userText, 'reply': reply,
    }]);
  }
  @override
  Future<List<MemoryItem>> list({String? characterId}) => listWithOptions(characterId: characterId);

  Future<List<MemoryItem>> listWithOptions({String? characterId, String? scope}) async =>
      _items(await call('list', [{'characterId': ?characterId, 'scope': ?scope}]));
  @override
  Future<void> remove(String id) async {
    await call('remove', [id]);
  }
}

class _JsProvider implements LlmProvider, PluginModelCatalog {
  _JsProvider(this.host, this.plugin, this.id, this.name, this.spec, this.panel);
  final PluginHost host;
  final InstalledPlugin plugin;
  final Map<String, dynamic> spec;
  final PluginCallback? panel;
  @override
  final String id, name;
  @override
  String get owner => plugin.id;

  @override
  Future<List<String>> models() async => [for (final model in await modelDetails()) model.id];

  @override
  Future<List<PluginModelInfo>> modelDetails() async {
    final handler = spec['modelId'];
    final models = handler is String ? await (panel?.call('handler', handler, null) ?? host._invokeJs(plugin, handler, null)) : spec['models'];
    final seen = <String>{};
    return [
      for (final item in _list(models))
        if ((item is Map ? item['id'] : item) case final String id when id.isNotEmpty && seen.add(id))
          (id: id, name: item is Map && item['name'] is String ? item['name'] as String : id,
            context: item is Map && item['context'] is int ? item['context'] as int : null,
            vision: item is Map && item['vision'] is bool ? item['vision'] as bool : null,
            tools: item is Map && item['tools'] is bool ? item['tools'] as bool : null),
    ];
  }

  @override
  Stream<LlmChunk> chat(RequestDraft request, {required List<LlmMessage> messages, required CancelToken cancel}) {
    if (spec['format'] == 'openai') return _openai(request, messages, cancel);
    return _custom(request, messages, cancel);
  }

  Stream<LlmChunk> _openai(RequestDraft draft, List<LlmMessage> messages, CancelToken cancel) async* {
    final resolve = await host._secretResolver(plugin);
    final root = Uri.tryParse(resolve('${spec['baseUrl']}'));
    if (root == null || !host._kernel.isEnabled(owner) || !await host._allowsProviderUri(plugin, root)) {
      throw const LlmError('插件模型来源已关闭或没有联网权限');
    }
    final headerSpec = _map(spec['headers']);
    if (cancel.cancelled || !host._kernel.isEnabled(owner)) return;
    final client = http.Client();
    final unregister = host._trackProviderCall(owner, client.close);
    final unlisten = cancel.onCancel(client.close);
    try {
      final uri = root.replace(path: '${root.path.replaceFirst(RegExp(r'/+$'), '')}/chat/completions');
      final req = http.Request('POST', uri)
        ..followRedirects = false
        ..headers.addAll({
          for (final header in headerSpec.entries)
            if (header.value is String && !const {'host', 'content-length', 'transfer-encoding'}.contains(header.key.toLowerCase()))
              header.key: resolve(header.value as String),
        })
        ..headers['content-type'] = 'application/json'
        ..headers['accept'] = 'text/event-stream'
        ..body = jsonEncode({
          for (final param in draft.params.entries)
            if (!const {'model', 'messages', 'stream', 'tools', 'effort', 'kbIds'}.contains(param.key)) param.key: _resolveJsonTemplates(param.value, resolve),
          ...buildChatRequest(messages, model: draft.model, effort: draft.params['effort'] is String
              ? draft.params['effort'] as String : null, tools: draft.tools, platform: 'openai'),
        });
      final response = await client.send(req).timeout(const Duration(seconds: 40));
      if (response.statusCode != 200) {
        throw LlmError('插件模型请求失败（${response.statusCode}）');
      }
      await for (final chunk in parseChatStream(response.stream.timeout(const Duration(seconds: 60)))) {
        if (cancel.cancelled) break;
        yield chunk;
      }
    } on LlmError {
      if (!cancel.cancelled) rethrow;
    } catch (_) {
      if (!cancel.cancelled) throw const LlmError('插件模型连接失败');
    } finally {
      unlisten();
      unregister();
      client.close();
    }
  }

  Stream<LlmChunk> _custom(RequestDraft draft, List<LlmMessage> messages, CancelToken cancel) async* {
    final worker = panel == null ? await host._worker(owner) : null;
    final PluginCallback? invoke = panel ?? worker?.call;
    if (invoke == null || cancel.cancelled) return;
    final controller = StreamController<LlmChunk>();
    void Function()? signal;
    final unlisten = cancel.onCancel(() {
      signal?.call();
      unawaited(controller.close());
    });
    final revoke = host._trackProviderCall(owner, cancel.cancel);
    try {
      // 完整组装后的 messages 带 vault 原文。只发送可见的历史和各片段元数据。
      final historyOffset = draft.segments.isEmpty ? 0 : 1;
      final history = [...draft.messages, ...messages.skip(historyOffset + draft.messages.length)];
      unawaited(invoke('custom', spec['chatId'] as String,
        _draftJson(draft, includeMessages: true, messages: history),
        onCancel: (abort) => signal = abort,
        onEmit: (raw) {
          if (controller.isClosed || cancel.cancelled) return;
          final chunk = _map(raw);
          if (chunk['error'] is String) {
            controller.addError(LlmError(chunk['error'] as String));
            unawaited(controller.close());
            return;
          }
          final usage = _map(chunk['usage']);
          int? count(String name) => usage[name] is num ? (usage[name] as num).toInt() : null;
          controller.add(LlmChunk(
            content: chunk['delta'] is String ? chunk['delta'] as String : '',
            reasoning: chunk['reasoning'] is String ? chunk['reasoning'] as String : '',
            toolCallDeltas: chunk['toolCalls'] is List ? _list(chunk['toolCalls']) : null,
            promptTokens: count('prompt_tokens') ?? count('input'),
            completionTokens: count('completion_tokens') ?? count('output'),
            reasoningTokens: count('reasoning'),
            cachedTokens: count('prompt_cache_hit_tokens') ?? count('cached') ?? count('cachedInput'),
          ));
          if (chunk['done'] == true) unawaited(controller.close());
        },
      ).then<void>((_) {
        host._ok(owner);
        unawaited(controller.close());
      }, onError: (Object error) {
        if (host._mounted && host._scopes.containsKey(owner)) host._failed(owner, '$error');
        if (!controller.isClosed) {
          controller.addError(const LlmError('插件模型没有完成回答'));
          unawaited(controller.close());
        }
      }));
      yield* controller.stream;
    } finally {
      revoke();
      unlisten();
      unawaited(controller.close());
    }
  }
}

class _JsMemoryConsolidator extends MemoryConsolidator {
  _JsMemoryConsolidator(this.call);
  final Future<(Object?, String?)> Function(ConsolidateRequest, mem.Json) call;
  @override
  Future<ConsolidateResult> consolidate(ConsolidateRequest request) async {
    final maintenance = Zone.current[consolidateMaintenanceContext] as Set<String>?;
    final (response, model) = await call(request, {...request.toJson(),
      if (maintenance != null && maintenance.isNotEmpty) 'maintenanceTargets': maintenance.toList(),
    });
    final result = mem.object(response);
    if (result['episode'] is String) {
      return parseConsolidation(jsonEncode(result), request,
        scopes: Zone.current[consolidateScopesContext] as Set<String>?, model: model);
    }
    final ops = <MemoryOp>[];
    final rejected = <({mem.Json op, String reason})>[
      for (final value in _list(result['rejected']))
        (op: mem.object(mem.object(value)['op']), reason: mem.object(value)['reason'] as String),
    ];
    for (final raw in _list(result['ops'])) {
      final row = raw is Map ? mem.object(raw) : <String, Object?>{'value': raw};
      try {
        final op = decodeOp(row, chatId: request.chatId);
        ops.add(op is EpisodeOp && op.model.isEmpty && model != null
            ? EpisodeOp(chatId: op.chatId, fromMsgId: op.fromMsgId, toMsgId: op.toMsgId, text: op.text, model: model)
            : op);
      } on FormatException catch (error) {
        rejected.add((op: row, reason: error.message));
      } on TypeError {
        rejected.add((op: row, reason: 'op_invalid'));
      }
    }
    return ConsolidateResult(ops: ops, rejected: rejected, error: result['error'] as String?);
  }
}

class _JsMemoryRecall extends MemoryRecall {
  _JsMemoryRecall(this.call);
  final MemoryJsCall call;
  @override
  Future<List<MemoryHit>> search(MemoryQuery query) async {
    if (query.limit <= 0) return [];
    final raw = await call('search', [query.toJson()]);
    final hits = <MemoryHit>[];
    for (final value in _list(raw)) {
      try {
        final hit = mem.decodeHit(mem.object(value));
        if (query.scopes.contains(hit.scope) && query.layers.contains(hit.layer)) hits.add(hit);
      } on TypeError {
        continue;
      }
    }
    return hits.take(query.limit).toList();
  }
}

class _JsContextBudget extends ContextBudget {
  _JsContextBudget(this.call);
  final MemoryJsCall call;
  @override
  Future<ContextPlan> allocate(ContextRequest request) async =>
      mem.decodePlan(mem.object(await call('allocate', [request.toJson()])));
}
