/// 插件接口 v1 的清单（plugin.json，`"api": 1`）。契约见 docs/插件接口v1.md。
library;

const kPluginApi = 2;

class PluginSetting {
  const PluginSetting({
    required this.key,
    required this.type,
    required this.label,
    this.hint = '',
    this.defaultValue,
    this.options = const [],
    this.min,
    this.max,
  });

  final String key, type, label, hint;
  final Object? defaultValue;
  final List<({String value, String label})> options;
  final num? min, max;

  static const types = {'text', 'url', 'secret', 'number', 'toggle', 'select'};

  static PluginSetting? fromJson(Object? j) {
    if (j is! Map) return null;
    final key = '${j['key'] ?? ''}'.trim();
    final type = '${j['type'] ?? 'text'}';
    if (!RegExp(r'^[A-Za-z0-9_]{1,40}$').hasMatch(key) || !types.contains(type)) return null;
    return PluginSetting(
      key: key,
      type: type,
      label: _clip('${j['label'] ?? key}', 24),
      hint: _clip('${j['hint'] ?? ''}', 80),
      defaultValue: j['default'],
      options: [
        for (final o in (j['options'] as List?) ?? const [])
          if (o is Map && o['value'] != null) (value: '${o['value']}', label: _clip('${o['label'] ?? o['value']}', 24)),
      ],
      min: j['min'] is num ? j['min'] as num : null,
      max: j['max'] is num ? j['max'] as num : null,
    );
  }

  /// 把用户填的值规范成这个设置项的类型；不合法就用默认值。
  Object? normalize(Object? v) {
    switch (type) {
      case 'toggle':
        return v is bool ? v : (defaultValue is bool ? defaultValue : false);
      case 'number':
        var n = v is num ? v : num.tryParse('${v ?? ''}');
        n ??= defaultValue is num ? defaultValue as num : 0;
        if (min != null && n < min!) n = min!;
        if (max != null && n > max!) n = max!;
        return n;
      case 'select':
        final s = '${v ?? defaultValue ?? ''}';
        if (options.any((o) => o.value == s)) return s;
        return options.isEmpty ? s : options.first.value;
      default:
        return v is String ? v : '${defaultValue ?? ''}';
    }
  }
}

class PluginToggle {
  const PluginToggle({required this.id, required this.label, this.icon = 'bolt', this.place = 'topbar', this.defaultValue = false});
  final String id, label, icon, place;
  final bool defaultValue;
}

class PluginCommand {
  const PluginCommand({required this.id, required this.name, this.sub = '', this.icon = 'bolt', this.place = 'plus'});
  final String id, name, sub, icon, place;
}

class PluginPanel {
  const PluginPanel({required this.id, required this.title, required this.page, this.place = 'plus', this.icon = 'tune'});
  final String id, title, page, place, icon;
}

class PluginManifest {
  const PluginManifest({
    required this.id,
    required this.name,
    this.api = 1,
    this.version = '0.0.0',
    this.author = '',
    this.description = '',
    this.main,
    this.permissions = const [],
    this.settings = const [],
    this.toggles = const [],
    this.commands = const [],
    this.panels = const [],
    this.theme,
    this.raw = const {},
  });

  final String id, name, version, author, description;
  final int api;
  final String? main, theme;
  final List<String> permissions;
  final List<PluginSetting> settings;
  final List<PluginToggle> toggles;
  final List<PluginCommand> commands;
  final List<PluginPanel> panels;
  final Map<String, dynamic> raw;

  static bool isRuntime(Map j) => j['api'] is int;

  /// 解析清单；不合规抛 [FormatException]，消息是给用户看的中文。
  static PluginManifest parse(Map<String, dynamic> j) {
    final api = j['api'];
    if (api is! int || api < 1) throw const FormatException('plugin.json 缺少 "api": 1');
    if (api > kPluginApi) throw FormatException('这个插件要求更新的 Deeply（插件接口 $api，当前 $kPluginApi）');
    final id = '${j['id'] ?? ''}'.trim();
    if (!RegExp(r'^[a-z0-9][a-z0-9_\-]{0,39}$').hasMatch(id)) {
      throw const FormatException('plugin.json 的 id 只能用小写字母、数字、- 和 _，最长 40 个字');
    }
    final c = j['contributes'] is Map ? j['contributes'] as Map : const {};
    String place(Object? p, Set<String> ok, String fallback) => ok.contains('$p') ? '$p' : fallback;
    final main = j['main'] is String && '${j['main']}'.trim().isNotEmpty ? safePath('${j['main']}') : null;
    if (j['main'] != null && main == null) throw const FormatException('plugin.json 的 main 路径不合法');
    final toggleIds = <String>{}, commandIds = <String>{}, panelIds = <String>{};
    return PluginManifest(
      id: id,
      api: api,
      name: _clip('${j['name'] ?? id}', 24),
      version: _clip('${j['version'] ?? '0.0.0'}', 20),
      author: _clip('${j['author'] ?? ''}', 40),
      description: _clip('${j['description'] ?? ''}', 200),
      main: main,
      permissions: {
        for (final p in (j['permissions'] as List?) ?? const [])
          if (validPermission('$p') && (api >= 2 || !_v2Permissions.containsKey('$p'))) '$p',
      }.toList(),
      settings: [
        for (final s in (j['settings'] as List?) ?? const [])
          ?PluginSetting.fromJson(s),
      ].take(30).toList(),
      toggles: [
        for (final t in (c['toggles'] as List?) ?? const [])
          if (t is Map && _validId(t['id']) && toggleIds.add('${t['id']}'))
            PluginToggle(
              id: '${t['id']}',
              label: _clip('${t['label'] ?? t['id']}', 12),
              icon: '${t['icon'] ?? 'bolt'}',
              place: place(t['place'], const {'topbar', 'plus'}, 'topbar'),
              defaultValue: t['default'] == true,
            ),
      ].take(4).toList(),
      commands: [
        for (final m in (c['commands'] as List?) ?? const [])
          if (m is Map && _validId(m['id']) && commandIds.add('${m['id']}'))
            PluginCommand(
              id: '${m['id']}',
              name: _clip('${m['name'] ?? m['id']}', 12),
              sub: _clip('${m['sub'] ?? ''}', 40),
              icon: '${m['icon'] ?? 'bolt'}',
              place: place(m['place'], const {'plus', 'message'}, 'plus'),
            ),
      ].take(12).toList(),
      panels: [
        for (final p in (c['panels'] as List?) ?? const [])
          if (p is Map && _validId(p['id']) && safePath('${p['page'] ?? ''}') != null && panelIds.add('${p['id']}'))
            PluginPanel(
              id: '${p['id']}',
              title: _clip('${p['title'] ?? p['id']}', 20),
              page: safePath('${p['page']}')!,
              place: place(p['place'], const {'plus', 'settings', 'none'}, 'plus'),
              icon: '${p['icon'] ?? 'tune'}',
            ),
      ].take(6).toList(),
      theme: c['theme'] is String ? safePath('${c['theme']}') : null,
      raw: j,
    );
  }

  bool has(String permission) => permissions.contains(permission);

  /// 网络权限是否覆盖这个域名。内网地址一律不行。
  bool allowsHost(String host) => !isPrivateHost(host.toLowerCase()) && declaresHost(host);

  bool declaresHost(String host) {
    host = host.toLowerCase();
    for (final p in permissions) {
      if (!p.startsWith('network:')) continue;
      final pat = p.substring(8).toLowerCase();
      if (pat != 'user' && (pat == '*' || pat == host)) return true;
      if (pat.startsWith('*.') && (host == pat.substring(2) || host.endsWith(pat.substring(1)))) return true;
    }
    return false;
  }

  List<String> get networkHosts => [
    for (final p in permissions)
      if (p.startsWith('network:') && p != 'network:user') p.substring(8),
  ];

  /// 导入时给用户看的权限说明，一行一条。
  List<String> get permissionLines => [
    ...permissionLinesOf(permissions),
    if (api == 1 && settings.any((s) => s.type == 'secret')) '能读取你填写的钥匙',
  ];
}

/// 任意一组权限的说明，一行一条（联网合成一行）。
List<String> permissionLinesOf(Iterable<String> permissions) {
  final hosts = [
    for (final p in permissions)
      if (p.startsWith('network:') && p != 'network:user') p.substring(8),
  ];
  return [
    if (hosts.isNotEmpty) hosts.contains('*') ? '联网访问任意网站' : '联网访问 ${hosts.join('、')}',
    for (final p in permissions)
      ?_permissionText[p],
  ];
}

/// 重要权限：能把数据带出手机、花用户的钱、替用户发消息、改用户的资料。
/// AI 用操作卡装插件时这些不自动给，要用户自己点同意（作者 2026-12-13）。
bool isSensitivePermission(String p) => p.startsWith('network:') || const {
  'llm', 'llm.provide', 'chat.send', 'memory.write', 'memory.store.provide', 'characters.write', 'knowledge.write',
}.contains(p);

const _permissionText = {
  'chat.read': '读取当前对话',
  'prompt': '往发给模型的内容里补充资料',
  'reply.write': '修改回答内容',
  'chat.send': '替你发消息',
  'tools': '让模型调用插件的工具',
  'llm': '用你的额度调用模型',
  'storage': '保存自己的数据',
  'ui': '弹提示、打开面板',
  'appearance': '修改外观',
  ..._v2Permissions,
};

const _v2Permissions = {
  'request.write': '调整当前来源的模型和请求参数',
  'network:user': '访问你在插件设置里填写的地址',
  'chats.read': '读取全部对话',
  'clipboard': '复制文字到剪贴板',
  'web.provide': '提供联网搜索',
  'memory.provide': '提供记忆服务',
  'memory.store.provide': '可读写你的全部记忆',
  'memory.consolidate.provide': '整理对话和记忆',
  'memory.recall.provide': '提供记忆搜索',
  'context.budget.provide': '分配模型的上下文',
  'knowledge.provide': '提供知识库服务',
  'stream.read': '读取和修改正在生成的回答',
  'llm.provide': '提供模型来源',
  'characters.read': '读取角色资料',
  'characters.write': '修改角色资料',
  'memory.read': '读取记忆',
  'memory.write': '添加或删除记忆',
  'knowledge.read': '读取和搜索知识库',
  'knowledge.write': '向知识库添加内容',
  'slots': '在应用界面添加控件',
  'pets': '提供宠物并切换当前宠物',
  'render': '自定义消息显示',
  'shell': '自定义应用主页与导航栏',
  'pages': '添加、修改或隐藏应用页面',
};

bool validPermission(String p) {
  if (_permissionText.containsKey(p)) return true;
  if (!p.startsWith('network:')) return false;
  final host = p.substring(8);
  return host == '*' || host == 'localhost' || RegExp(r'^(\*\.)?[a-z0-9]([a-z0-9\-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9\-]*[a-z0-9])?)+$').hasMatch(host);
}

bool isPrivateHost(String host) {
  if (host == 'localhost' || host.endsWith('.localhost') || host.endsWith('.local')) return true;
  final v4 = RegExp(r'^(\d+)\.(\d+)\.(\d+)\.(\d+)$').firstMatch(host);
  if (v4 != null) {
    final a = int.parse(v4.group(1)!), b = int.parse(v4.group(2)!);
    return a == 10 || a == 127 || a == 0 || a == 169 && b == 254 || a == 172 && b >= 16 && b <= 31 || a == 192 && b == 168;
  }
  return host.contains(':'); // IPv6 字面量一律不放
}

/// 包内相对路径：不允许绝对路径、`..`、反斜杠。合法返回规范化路径，否则 null。
String? safePath(String p) {
  p = p.trim().replaceAll('\\', '/');
  if (p.isEmpty || p.startsWith('/') || p.contains(':')) return null;
  final parts = p.split('/').where((s) => s.isNotEmpty && s != '.').toList();
  if (parts.isEmpty || parts.any((s) => s == '..')) return null;
  return parts.join('/');
}

bool _validId(Object? id) => id is String && RegExp(r'^[A-Za-z0-9_\-]{1,32}$').hasMatch(id);

String _clip(String s, int n) => s.length > n ? s.substring(0, n) : s;

const capabilityPermissions = {
  'llm.providers': 'llm.provide',
  'prompt.segments': 'prompt',
  'render.message': 'render',
  'web': 'web.provide',
  'memory': 'memory.provide',
  'memory.store': 'memory.store.provide',
  'memory.consolidate': 'memory.consolidate.provide',
  'memory.recall': 'memory.recall.provide',
  'context.budget': 'context.budget.provide',
  'knowledge': 'knowledge.provide',
  'tools': 'tools',
  'appearance.tokens': 'appearance',
  'appearance.components': 'appearance',
  'appearance.icons': 'appearance',
  'app.shell': 'shell',
  'app.pages': 'pages',
};

const bridgePermissions = <String, String?>{
  'toggles.get': null, 'toggles.set': null, 'settings.get': null, 'settings.set': null,
  'http.fetch': null, 'ui.progress': null,
  'capabilities.has': null, 'capabilities.call': null,
  'appearance.get': null, 'appearance.getIcons': null, 'data.chats.get': null,
  'shell.current': null, 'pages.list': null,
  'shell.openPage': null, 'shell.action': null,
  'shell.setHome': 'shell', 'shell.setNav': 'shell',
  'pages.refresh': 'pages',
  'storage.get': 'storage', 'storage.set': 'storage',
  'storage.remove': 'storage', 'storage.keys': 'storage',
  'chat.history': 'chat.read', 'chat.send': 'chat.send',
  'llm.complete': 'llm',
  'ui.toast': 'ui', 'ui.openPanel': 'ui', 'ui.openUrl': 'ui',
  'ui.setInput': 'ui', 'ui.sheet': 'ui', 'ui.closeSheet': 'ui',
  'ui.confirm': 'ui', 'ui.copy': 'clipboard', 'ui.effect': 'ui',
  'slots.refresh': 'slots', 'render.refresh': 'render',
  'appearance.applyTheme': 'appearance', 'appearance.setTokens': 'appearance',
  'appearance.setComponentStyle': 'appearance', 'appearance.loadFont': 'appearance', 'appearance.setIcons': 'appearance',
  'pets.register': 'pets', 'pets.use': 'pets',
  'data.characters.list': 'characters.read', 'data.characters.get': 'characters.read',
  'data.characters.update': 'characters.write',
  'data.memory.list': 'memory.read', 'data.memory.add': 'memory.write',
  'data.memory.remove': 'memory.write',
  'data.memory.search': 'memory.read', 'data.memory.records': 'memory.read',
  'data.memory.profile': 'memory.read', 'data.memory.commit': 'memory.write',
  'data.memory.undo': 'memory.write',
  'data.chats.list': 'chats.read', 'data.chats.stats': 'chats.read',
  'data.knowledge.bases': 'knowledge.read', 'data.knowledge.search': 'knowledge.read',
  'data.knowledge.createBase': 'knowledge.write', 'data.knowledge.addEntry': 'knowledge.write',
  'data.knowledge.removeEntry': 'knowledge.write', 'data.knowledge.attach': 'knowledge.write',
  'data.knowledge.detach': 'knowledge.write',
};
