import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:flutter_js/flutter_js.dart';

import 'manifest.dart';

/// 一个插件 = 一个后台 Isolate 里的一个 QuickJS。
///
/// 插件代码拿不到网络 / 文件，只有 prelude 注入的 `deeply` 对象；每个能力调用都经
/// `__host` 发回主 Isolate，由 [PluginWorker.onHost] 做权限检查后执行。
/// 卡死（死循环、超时）就直接杀掉 Isolate，不会拖住界面。
class PluginWorker {
  PluginWorker._(this.manifest, this._isolate, this._toWorker, this._fromWorker);

  final PluginManifest manifest;
  final Isolate _isolate;
  final SendPort _toWorker;
  final ReceivePort _fromWorker;

  /// 插件调用的宿主能力：(方法名, 参数) → 结果（可 JSON 化）。抛 [PluginError] 会原样传回插件。
  late Future<Object?> Function(String method, Object? args) onHost;
  void Function(String level, String text)? onLog;
  void Function(Map<String, dynamic>)? onRegistration;
  final registrations = <Map<String, dynamic>>[];
  final _emits = <int, void Function(Object?)>{};

  /// 插件运行时登记的工具（deeply.tools.register）。
  final tools = <String, Map<String, dynamic>>{};

  final _calls = <int, Completer<Object?>>{};
  var _seq = 0;
  var _pendingDialogs = 0;
  var _dead = false;
  bool get dead => _dead;

  static Future<PluginWorker> start({
    required PluginManifest manifest,
    required String code,
    required Map<String, dynamic> app,
    required Future<Object?> Function(String method, Object? args) onHost,
    void Function(String level, String text)? onLog,
    Duration loadTimeout = const Duration(seconds: 5),
  }) async {
    final fromWorker = ReceivePort();
    final first = Completer<SendPort>();
    final ready = Completer<void>();
    late PluginWorker worker;
    final isolate = await Isolate.spawn(_workerMain, fromWorker.sendPort, errorsAreFatal: false);
    fromWorker.listen((msg) {
      if (msg is SendPort) {
        first.complete(msg);
        return;
      }
      if (msg is! Map) return;
      switch (msg['t']) {
        case 'ready':
          if (!ready.isCompleted) ready.complete();
        case 'loadError':
          if (!ready.isCompleted) ready.completeError(PluginError('${msg['error']}'));
        default:
          worker._handle(msg);
      }
    });
    final SendPort port;
    try {
      port = await first.future.timeout(loadTimeout);
    } catch (_) {
      isolate.kill(priority: Isolate.immediate);
      fromWorker.close();
      rethrow;
    }
    worker = PluginWorker._(manifest, isolate, port, fromWorker)
      ..onHost = onHost
      ..onLog = onLog;
    port.send({
      't': 'load',
      'code': code,
      'plugin': {'id': manifest.id, 'name': manifest.name, 'version': manifest.version, 'api': manifest.api},
      'app': app,
    });
    try {
      await ready.future.timeout(loadTimeout);
    } catch (e) {
      worker.kill();
      throw e is PluginError ? e : const PluginError('插件启动超时');
    }
    return worker;
  }

  void _handle(Map msg) {
    switch (msg['t']) {
      case 'result':
        final c = _calls.remove(msg['id']);
        if (c == null || c.isCompleted) return;
        msg['ok'] == true ? c.complete(msg['value']) : c.completeError(PluginError('${msg['error']}'));
      case 'host':
        final id = msg['id'];
        final method = '${msg['method']}';
        final dialog = const {'ui.sheet', 'ui.confirm', 'ui.openPanel'}.contains(method);
        if (dialog) _pendingDialogs++;
        () async {
          try {
            final value = await onHost(method, msg['args']);
            if (!_dead) _toWorker.send({'t': 'host', 'id': id, 'ok': true, 'value': jsonEncode(value)});
          } catch (e) {
            final text = e is PluginError ? e.message : '$e';
            if (!_dead) _toWorker.send({'t': 'host', 'id': id, 'ok': false, 'value': jsonEncode({'message': text})});
          } finally {
            if (dialog) _pendingDialogs--;
          }
        }();
      case 'reg':
        final spec = msg['spec'];
        if (spec is! Map) return;
        final registration = Map<String, dynamic>.from(spec);
        if (registration['kind'] == 'tool' && registration['name'] is String) {
          tools['${registration['name']}'] = registration;
        }
        registrations.add(registration);
        onRegistration?.call(registration);
      case 'emit':
        _emits[msg['id']]?.call(msg['value']);
      case 'log':
        onLog?.call('${msg['level']}', '${msg['text']}');
    }
  }

  /// 调插件：kind = event / tool / command。超时杀掉整个 Isolate。
  Future<Object?> call(String kind, String name, Object? payload, {Duration timeout = const Duration(seconds: 20), void Function(Object?)? onEmit, void Function(void Function())? onCancel}) {
    if (_dead) return Future.error(const PluginError('插件已停止'));
    final encoded = jsonEncode(payload);
    final id = ++_seq;
    if (onEmit != null) _emits[id] = onEmit;
    final c = _calls[id] = Completer<Object?>();
    _toWorker.send({'t': 'call', 'id': id, 'kind': kind, 'name': name, 'payload': encoded});
    onCancel?.call(() => _toWorker.send({'t': 'cancel', 'id': id}));
    late Timer timer;
    void expire() {
      if (_pendingDialogs > 0) {
        timer = Timer(timeout, expire);
        return;
      }
      _calls.remove(id);
      c.completeError(PluginError('插件「${manifest.name}」超过 ${timeout.inSeconds} 秒没响应，已停止'));
      kill();
    }
    timer = Timer(timeout, expire);
    return c.future.whenComplete(() {
      timer.cancel();
      _emits.remove(id);
    });
  }

  void releaseReady() {
    if (!_dead) _toWorker.send({'t': 'hostReady'});
  }

  void kill() {
    if (_dead) return;
    _dead = true;
    _isolate.kill(priority: Isolate.immediate);
    _fromWorker.close();
    for (final c in _calls.values) {
      if (!c.isCompleted) c.completeError(const PluginError('插件已停止'));
    }
    _calls.clear();
    _emits.clear();
  }
}

class PluginError implements Exception {
  const PluginError(this.message);
  final String message;
  @override
  String toString() => message;
}

// ───────────────────────── 下面在后台 Isolate 里跑 ─────────────────────────

void _workerMain(SendPort toMain) {
  final inbox = ReceivePort();
  toMain.send(inbox.sendPort);
  JavascriptRuntime? rt;
  Timer? pump;

  void send(Map<String, dynamic> m) => toMain.send(m);

  inbox.listen((msg) {
    if (msg is! Map) return;
    switch (msg['t']) {
      case 'load':
        try {
          final r = rt = getJavascriptRuntime(xhr: false);
          r.onMessage('__host', (args) {
            send({'t': 'host', 'id': args['id'], 'method': args['method'], 'args': args['args']});
            return null;
          });
          r.onMessage('__result', (args) {
            send({'t': 'result', 'id': args['id'], 'ok': args['ok'] == true, 'value': args['value'], 'error': args['error']});
            return null;
          });
          r.onMessage('__reg', (args) {
            send({'t': 'reg', 'spec': args});
            return null;
          });
          r.onMessage('__emit', (args) {
            send({'t': 'emit', 'id': args['id'], 'value': args['value']});
            return null;
          });
          r.onMessage('__log', (args) {
            final list = args is List ? args : [args];
            send({'t': 'log', 'level': '${list.first}', 'text': list.skip(1).join(' ')});
            return null;
          });
          final boot = r.evaluate(
            '$pluginPrelude\n__deeplyBoot(${jsonEncode(msg['plugin'])}, ${jsonEncode(msg['app'])});',
            sourceUrl: 'deeply_prelude.js',
          );
          if (boot.isError) throw boot.stringResult;
          final res = r.evaluate('${msg['code']}', sourceUrl: 'main.js');
          if (res.isError) throw res.stringResult;
          r.executePendingJob();
          // QuickJS 的 Promise 任务和 setTimeout 回调要定期推一下
          pump = Timer.periodic(const Duration(milliseconds: 15), (_) => r.executePendingJob());
          send({'t': 'ready'});
        } catch (e) {
          send({'t': 'loadError', 'error': '插件代码出错：$e'});
        }
      case 'call':
        final r = rt;
        if (r == null) return;
        final res = r.evaluate(
          '__deeplyCall(${msg['id']}, ${jsonEncode(msg['kind'])}, ${jsonEncode(msg['name'])}, ${jsonEncode(msg['payload'])})',
        );
        if (res.isError) send({'t': 'result', 'id': msg['id'], 'ok': false, 'error': res.stringResult});
        r.executePendingJob();
      case 'hostReady':
        rt?.evaluate('__deeplyReady()');
        rt?.executePendingJob();
      case 'cancel':
        rt?.evaluate('__deeplyCancel(${msg['id']})');
      case 'host':
        final r = rt;
        if (r == null) return;
        r.evaluate('__deeplySettle(${msg['id']}, ${msg['ok'] == true}, ${jsonEncode(msg['value'])})');
        r.executePendingJob();
    }
  });
  // 保持引用，Isolate 被杀时一起没
  pump;
}

/// 注入到每个插件的 `deeply` 对象。只增不改（契约 §8）。
const pluginPrelude = r'''
var __deeplyBoot = (function () {
  var g = globalThis;
  var seq = 0, pending = {}, handlers = Object.create(null), tools = Object.create(null), commands = Object.create(null);
  var callbacks = Object.create(null), regSeq = 0, STOP = Object.freeze({__deeply_stop__: true}), signals = Object.create(null);
  function reg(kind, spec, fn) {
    if (typeof fn !== 'function' && fn != null) throw new Error('需要提供函数');
    var id = String(++regSeq);
    if (fn) callbacks[id] = fn;
    sendMessage('__reg', JSON.stringify(Object.assign({}, spec, {kind: kind, id: id})));
    return id;
  }
  function host(method, args) {
    return new Promise(function (resolve, reject) {
      var id = ++seq;
      pending[id] = { resolve: resolve, reject: reject };
      sendMessage('__host', JSON.stringify({ id: id, method: method, args: args === undefined ? null : args }));
    });
  }
  function fmt(a) {
    return Array.prototype.map.call(a, function (x) {
      if (typeof x === 'string') return x;
      try { return JSON.stringify(x); } catch (e) { return String(x); }
    });
  }
  g.console = {
    log: function () { sendMessage('__log', JSON.stringify(['log'].concat(fmt(arguments)))); },
    info: function () { sendMessage('__log', JSON.stringify(['log'].concat(fmt(arguments)))); },
    warn: function () { sendMessage('__log', JSON.stringify(['warn'].concat(fmt(arguments)))); },
    error: function () { sendMessage('__log', JSON.stringify(['error'].concat(fmt(arguments)))); },
  };
  g.__deeplySettle = function (id, ok, json) {
    var p = pending[id];
    if (!p) return;
    delete pending[id];
    var v = null;
    try { v = json == null ? null : JSON.parse(json); } catch (e) {}
    if (ok) p.resolve(v); else p.reject(new Error(v && v.message ? v.message : String(v)));
  };
  g.__deeplyCancel = function (id) { if (signals[id]) signals[id].aborted = true; };
  g.__deeplyCall = function (id, kind, name, payloadJson) {
    var payload = null;
    try { payload = JSON.parse(payloadJson); } catch (e) {}
    var fn = null;
    if (kind === 'event') {
      var list = handlers[name] || [];
      fn = async function (p) {
        var out = null;
        for (var i = 0; i < list.length; i++) {
          var r = await list[i](p);
          if (r !== undefined && r !== null && typeof r === 'object') out = Object.assign(out || {}, r);
        }
        return out;
      };
    } else if (kind === 'handler' || kind === 'custom') {
      fn = callbacks[name] || null;
    } else if (kind === 'tool') {
      fn = tools[name] ? tools[name] : null;
    } else if (kind === 'command') {
      fn = commands[name] || null;
    }
    function done(ok, value, error) {
      delete signals[id];
      var body;
      try { body = JSON.stringify({ id: id, ok: ok, value: value === undefined ? null : value, error: error }); }
      catch (e) { body = JSON.stringify({ id: id, ok: false, error: '返回值不能转成 JSON' }); }
      sendMessage('__result', body);
    }
    if (!fn) { done(true, null); return; }
    Promise.resolve().then(function () {
      if (kind !== 'custom') return fn(payload);
      var signal = signals[id] = {aborted: false};
      return fn(payload, function (chunk) {
        sendMessage('__emit', JSON.stringify({id: id, value: chunk}));
      }, {signal: signal});
    }).then(
      function (v) { done(true, v); },
      function (e) { done(false, null, String(e && e.message ? e.message : e)); }
    );
  };
  return function boot(plugin, app, panel) {
    var v2 = plugin.api >= 2;
    var ready = new Promise(function (resolve) { g.__deeplyReady = resolve; });
    if (panel) g.__deeplyReady();
    async function getCapability(key) {
      if (!await host('capabilities.has', {key: key})) return null;
      return new Proxy({}, {get: function (_, method) {
        if (method === 'then' || typeof method !== 'string') return undefined;
        return function () { return host('capabilities.call', {key: key, method: method, args: Array.from(arguments)}); };
      }});
    }
    function disposable(kind, spec, fn) {
      var callbackId = reg(kind, spec, fn);
      return function () { reg('dispose', {callbackId: callbackId}); };
    }
    function dataGroup(name, methods) {
      var group = {};
      Object.keys(methods).forEach(function (method) {
        group[method] = function () {
          var args = arguments, payload = {};
          methods[method].forEach(function (key, index) { payload[key] = args[index]; });
          return host('data.' + name + '.' + method, payload);
        };
      });
      return Object.freeze(group);
    }
    g.deeply = Object.freeze({
      ...(v2 ? {
        STOP: STOP,
        stop: function (value) { return {__deeply_stop__: true, value: value}; },
        ready: ready,
        capabilities: Object.freeze({
          provide: function (key, impl, opt) {
            var methods = Object.create(null);
            Object.keys(impl).forEach(function (method) {
              if (typeof impl[method] !== 'function') throw new Error('能力方法需要是函数');
              var id = String(++regSeq);
              callbacks[id] = function (args) { return impl[method].apply(impl, args); };
              methods[method] = id;
            });
            return disposable('capability', {key: key, methods: methods, priority: opt && opt.priority});
          },
          get: getCapability,
        }),
        prompt: Object.freeze({
          addSegment: function (id, fn, opt) { return disposable('segment', Object.assign({}, opt, {name: id}), fn); },
        }),
        slots: Object.freeze({
          contribute: function (slot, fn, opt) { return disposable('slot', Object.assign({}, opt, {slot: slot, name: opt && opt.id}), fn); },
          refresh: function (slot, opt) { return host('slots.refresh', {slot: slot, id: opt && opt.id}); },
        }),
        pages: Object.freeze({
          register: function (spec, fn) {
            spec = spec || {};
            var renderFn = typeof fn === 'function' ? fn : (typeof spec.render === 'function' ? spec.render : (typeof spec.fn === 'function' ? spec.fn : (typeof spec.node === 'function' ? spec.node : null)));
            var staticNode = renderFn ? null : (spec.node || null);
            return disposable('page', {
              pageId: spec.id,
              title: spec.title,
              icon: spec.icon,
              order: spec.order,
              node: staticNode,
              dynamic: !!renderFn,
            }, renderFn);
          },
          remove: function (pageId) { return disposable('pageRemove', {pageId: pageId}); },
          refresh: function (pageId) { return host('pages.refresh', {pageId: pageId === undefined ? null : pageId}); },
          list: function () { return host('pages.list', {}); },
        }),
        shell: Object.freeze({
          setHome: function (pageId, opt) { return host('shell.setHome', {pageId: pageId, priority: opt && opt.priority}); },
          setNav: function (nav) { return host('shell.setNav', {nav: nav}); },
          openPage: function (pageId, params) { return host('shell.openPage', {pageId: pageId, params: params === undefined ? null : params}); },
          action: function (name, data) { return host('shell.action', {action: name, data: data === undefined ? null : data}); },
          current: function () { return host('shell.current', {}); },
        }),
        render: Object.freeze({
          refresh: function (messageId) { return host('render.refresh', {messageId: messageId}); },
          register: function (opt, fn) {
            opt = opt || {};
            return disposable('render', {lang: opt.lang, match: opt.match, order: opt.order}, fn);
          },
        }),
        data: Object.freeze({
          characters: dataGroup('characters', {list: [], get: ['id'], update: ['id', 'patch']}),
          memory: dataGroup('memory', {list: ['options'], add: ['item'], remove: ['id'],
            search: ['query'], records: ['options'], profile: ['scope'], commit: ['ops'], undo: ['token']}),
          knowledge: dataGroup('knowledge', {
            bases: [], search: ['query', 'options'], createBase: ['name'],
            addEntry: ['id', 'entry'], removeEntry: ['id', 'entryId'],
            attach: ['chatId', 'id'], detach: ['chatId', 'id'],
          }),
          chats: dataGroup('chats', {list: ['options'], get: ['id'], stats: ['options']}),
        }),
      } : {}),
      plugin: Object.freeze(plugin),
      app: Object.freeze(app),
      ...(panel ? {panel: Object.freeze(panel)} : {
      on: function (name, fn, opt) {
        if (typeof fn !== 'function') throw new Error('deeply.on 第二个参数要是函数');
        (handlers[name] = handlers[name] || []).push(fn);
        reg('event', {name: name, priority: opt && opt.priority}, fn);
      },
      tools: Object.freeze({
        register: function (spec, fn) {
          if (!spec || !/^[A-Za-z0-9_]{1,40}$/.test(spec.name || '')) throw new Error('工具名只能用字母、数字、下划线');
          if (typeof fn !== 'function') throw new Error('deeply.tools.register 第二个参数要是函数');
          tools[spec.name] = fn;
          reg('tool', {
            name: spec.name,
            description: String(spec.description || ''),
            parameters: spec.parameters || { type: 'object', properties: {} },
          });
        },
      }),
      commands: Object.freeze({
        handle: function (id, fn) { commands[id] = fn; },
      }),
      }),
      toggles: Object.freeze({
        get: function (id) { return host('toggles.get', { id: id }); },
        set: function (id, value) { return host('toggles.set', { id: id, value: !!value }); },
      }),
      settings: Object.freeze({
        ...(v2 ? {set: function (key, value) { return host('settings.set', {key: key, value: value}); }} : {}),
        get: function (key) { return host('settings.get', { key: key === undefined ? null : key }); },
      }),
      storage: Object.freeze({
        get: function (key) { return host('storage.get', { key: String(key) }); },
        set: function (key, value) { return host('storage.set', { key: String(key), value: value === undefined ? null : value }); },
        remove: function (key) { return host('storage.remove', { key: String(key) }); },
        keys: function () { return host('storage.keys', {}); },
      }),
      http: Object.freeze({
        fetch: function (url, opt) {
          opt = opt || {};
          return host('http.fetch', { url: String(url), method: opt.method || 'GET', headers: opt.headers || {}, body: opt.body == null ? null : String(opt.body), timeout: opt.timeout || 15000 });
        },
      }),
      chat: Object.freeze({
        history: function () { return host('chat.history', {}); },
        send: function (text, opt) { return host('chat.send', { text: String(text), once: opt && opt.once || null }); },
      }),
      llm: Object.freeze({
        ...(v2 ? {registerProvider: function (spec) {
          var models = spec.models, chat = spec.chat;
          var modelId, chatId;
          if (typeof models === 'function') { modelId = String(++regSeq); callbacks[modelId] = models; }
          if (typeof chat === 'function') { chatId = String(++regSeq); callbacks[chatId] = chat; }
          reg('provider', Object.assign({}, spec, {
            name: spec.name, providerId: spec.id, models: Array.isArray(models) ? models : [],
            modelId: modelId, chatId: chatId,
          }));
          return spec.id;
        }, unregisterProvider: function (id) {
          reg('unregisterProvider', {providerId: id});
        }} : {}),
        complete: function (messages, opt) { return host('llm.complete', { messages: messages, model: opt && opt.model || null, maxTokens: opt && opt.maxTokens || null, provider: opt && opt.provider || null }); },
      }),
      ui: Object.freeze({
        ...(v2 ? {
          sheet: function (node) { return host('ui.sheet', {node: node}); },
          closeSheet: function (result) { return host('ui.closeSheet', {result: result}); },
          confirm: function (text) { return host('ui.confirm', {text: text}); },
          copy: function (text) { return host('ui.copy', {text: text}); },
          effect: function (spec) { return host('ui.effect', spec && typeof spec === 'object' ? spec : {}); },
        } : {}),
        toast: function (text) { return host('ui.toast', { text: String(text) }); },
        progress: function (text) { return host('ui.progress', { text: String(text) }); },
        openPanel: function (id, data) { return host('ui.openPanel', { id: String(id), data: data === undefined ? null : data }); },
        openUrl: function (url) { return host('ui.openUrl', { url: String(url) }); },
        setInput: function (text) { return host('ui.setInput', { text: String(text) }); },
      }),
      appearance: Object.freeze({
        ...(v2 ? {
          get: function () { return host('appearance.get', {}); },
          setTokens: function (value) { return host('appearance.setTokens', {value: value}); },
          setComponentStyle: function (component, style) { return host('appearance.setComponentStyle', {component: component, style: style}); },
          loadFont: function (family, path) { return host('appearance.loadFont', {family: String(family), path: String(path)}); },
          setIcons: function (icons) { return host('appearance.setIcons', {icons: icons}); },
          getIcons: function () { return host('appearance.getIcons', {}); },
        } : {}),
        applyTheme: function (theme) { return host('appearance.applyTheme', { theme: theme }); },
      }),
      ...(v2 ? {
        pets: Object.freeze({
          register: function (dir) { return host('pets.register', {dir: String(dir)}); },
          use: function (id) { return host('pets.use', {id: String(id)}); },
        }),
      } : {}),
    });
  };
})();
''';
