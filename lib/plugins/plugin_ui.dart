import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';

import '../chat/chat_controller.dart';
import '../chat/message_view.dart' show showMenuSheet;
import '../core/config.dart';
import '../core/sheet.dart';
import '../core/swipe_actions.dart';
import '../core/tokens.dart';
import '../core/widgets.dart';
import '../kernel/api.dart';
import 'host.dart';
import 'manifest.dart';
import 'store.dart';
import 'worker.dart' show pluginPrelude;

/// 内核插件管理视图：由 main.dart override 为 Kernel 实例（GPT 接线）；默认 null（只显示 JS 插件）。
final kernelPluginsProvider = Provider<Kernel?>((ref) => null);

// ───────────────────────── 图标（60+ 常用 Material 名）─────────────────────────

const pluginIconNames = <String, IconData>{
  // 原有 16 个
  'language': Icons.language_rounded,
  'search': Icons.search_rounded,
  'translate': Icons.translate_rounded,
  'bolt': Icons.bolt_outlined,
  'star': Icons.star_outline_rounded,
  'image': Icons.image_outlined,
  'mic': Icons.mic_none_rounded,
  'book': Icons.menu_book_outlined,
  'code': Icons.code_rounded,
  'calculate': Icons.calculate_outlined,
  'cloud': Icons.cloud_outlined,
  'palette': Icons.palette_outlined,
  'tune': Icons.tune_rounded,
  'timer': Icons.timer_outlined,
  'favorite': Icons.favorite_border_rounded,
  'extension': Icons.extension_outlined,
  // 扩充常用图标
  'add': Icons.add_rounded,
  'remove': Icons.remove_rounded,
  'close': Icons.close_rounded,
  'check': Icons.check_rounded,
  'edit': Icons.edit_outlined,
  'delete': Icons.delete_outline_rounded,
  'refresh': Icons.refresh_rounded,
  'copy': Icons.content_copy_rounded,
  'paste': Icons.content_paste_rounded,
  'share': Icons.share_outlined,
  'download': Icons.download_outlined,
  'upload': Icons.upload_outlined,
  'send': Icons.send_rounded,
  'undo': Icons.undo_rounded,
  'redo': Icons.redo_rounded,
  'more': Icons.more_horiz_rounded,
  'menu': Icons.menu_rounded,
  'back': Icons.arrow_back_rounded,
  'forward': Icons.arrow_forward_rounded,
  'expand': Icons.expand_more_rounded,
  'collapse': Icons.expand_less_rounded,
  'open': Icons.open_in_new_rounded,
  'link': Icons.link_rounded,
  'settings': Icons.settings_outlined,
  'chat': Icons.chat_bubble_outline_rounded,
  'message': Icons.message_outlined,
  'note': Icons.sticky_note_2_outlined,
  'file': Icons.description_outlined,
  'folder': Icons.folder_outlined,
  'bookmark': Icons.bookmark_border_rounded,
  'tag': Icons.label_outline_rounded,
  'pin': Icons.push_pin_outlined,
  'history': Icons.history_rounded,
  'list': Icons.format_list_bulleted_rounded,
  'grid': Icons.grid_view_rounded,
  'filter': Icons.filter_list_rounded,
  'sort': Icons.sort_rounded,
  'quote': Icons.format_quote_rounded,
  'sparkle': Icons.auto_awesome_outlined,
  'magic': Icons.auto_fix_high_outlined,
  'brain': Icons.psychology_outlined,
  'robot': Icons.smart_toy_outlined,
  'camera': Icons.photo_camera_outlined,
  'photo': Icons.photo_outlined,
  'video': Icons.videocam_outlined,
  'audio': Icons.graphic_eq_rounded,
  'volume': Icons.volume_up_outlined,
  'mute': Icons.volume_off_outlined,
  'play': Icons.play_arrow_rounded,
  'pause': Icons.pause_rounded,
  'stop': Icons.stop_rounded,
  'music': Icons.music_note_outlined,
  'headphones': Icons.headphones_outlined,
  'brush': Icons.brush_outlined,
  'layers': Icons.layers_outlined,
  'crop': Icons.crop_rounded,
  'terminal': Icons.terminal_rounded,
  'bug': Icons.bug_report_outlined,
  'build': Icons.build_outlined,
  'science': Icons.science_outlined,
  'info': Icons.info_outline_rounded,
  'help': Icons.help_outline_rounded,
  'warning': Icons.warning_amber_rounded,
  'error': Icons.error_outline_rounded,
  'success': Icons.check_circle_outline_rounded,
  'lock': Icons.lock_outline_rounded,
  'unlock': Icons.lock_open_rounded,
  'shield': Icons.shield_outlined,
  'key': Icons.key_outlined,
  'eye': Icons.visibility_outlined,
  'eyeOff': Icons.visibility_off_outlined,
  'bell': Icons.notifications_none_rounded,
  'clock': Icons.schedule_rounded,
  'calendar': Icons.calendar_today_outlined,
  'location': Icons.location_on_outlined,
  'home': Icons.home_outlined,
  'person': Icons.person_outline_rounded,
  'group': Icons.group_outlined,
  'pet': Icons.pets_outlined,
  'sun': Icons.light_mode_outlined,
  'moon': Icons.dark_mode_outlined,
  'globe': Icons.public_rounded,
  'wifi': Icons.wifi_rounded,
  'heart': Icons.favorite_rounded,
  'thumbUp': Icons.thumb_up_outlined,
  'thumbDown': Icons.thumb_down_outlined,
  'flag': Icons.flag_outlined,
  'gift': Icons.card_giftcard_outlined,
  'fire': Icons.local_fire_department_outlined,
  'chart': Icons.bar_chart_rounded,
  'table': Icons.table_chart_outlined,
  'database': Icons.storage_rounded,
  'save': Icons.save_outlined,
};

IconData? pluginIconDataOrNull(String name) => pluginIconNames[name];

IconData pluginIconData(String name) => pluginIconNames[name] ?? Icons.extension_outlined;

/// 按目录解析插件图标：Material 图标名，或包里的 .svg / .png 路径。
Widget pluginIconFromDir(String? dir, String icon, {double size = 20, Color? color}) {
  if (pluginIconNames[icon] case final data?) return Icon(data, size: size, color: color);
  if (dir != null && dir.isNotEmpty) {
    final path = safePath(icon);
    if (path != null) {
      final f = File('$dir/$path');
      if (f.existsSync()) {
        if (path.toLowerCase().endsWith('.svg')) {
          return SvgPicture.file(
            f,
            width: size,
            height: size,
            colorFilter: color == null ? null : ColorFilter.mode(color, BlendMode.srcIn),
          );
        }
        return Image.file(
          f,
          width: size,
          height: size,
          fit: BoxFit.contain,
          errorBuilder: (_, _, _) => Icon(Icons.extension_outlined, size: size, color: color),
        );
      }
    }
  }
  return Icon(Icons.extension_outlined, size: size, color: color);
}

/// 插件图标：Material 图标名，或包里的 .svg / .png 路径。
Widget pluginIcon(InstalledPlugin p, String icon, {double size = 20, Color? color}) =>
    pluginIconFromDir(p.dir, icon, size: size, color: color);

/// 顶栏 / 菜单里的插件开关按钮（供 v1→v2 插槽适配层复用）。
class PluginToggleButton extends ConsumerWidget {
  const PluginToggleButton({super.key, required this.plugin, required this.toggle, this.expanded = false});
  final InstalledPlugin plugin;
  final PluginToggle toggle;
  final bool expanded;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Tok.of(context);
    final on = ref.watch(pluginHostProvider.select((s) => s.toggles[plugin.id]?[toggle.id] ?? false));
    return Tooltip(
      message: on ? '关闭${toggle.label}' : '打开${toggle.label}',
      child: Semantics(
        button: true,
        toggled: on,
        child: Pressable(
          onTap: () {
            ref.read(pluginHostProvider.notifier).setToggle(plugin.id, toggle.id, !on);
            showToast(context, on ? '已关闭${toggle.label}' : '已打开${toggle.label}');
          },
          child: SizedBox(
            width: expanded ? 44 : 30,
            height: expanded ? 44 : 26,
            child: Center(child: pluginIcon(plugin, toggle.icon, size: Tok.smallIconSize, color: on ? t.accent : t.label3)),
          ),
        ),
      ),
    );
  }
}

// ───────────────────────── 宿主请求桥 ─────────────────────────

/// 挂在应用根上：处理插件的弹提示、开面板、开网页；把主题导入接给插件宿主。
class PluginUiBridge extends ConsumerStatefulWidget {
  const PluginUiBridge({super.key, required this.child});
  final Widget child;

  @override
  ConsumerState<PluginUiBridge> createState() => _PluginUiBridgeState();
}

class _PluginUiBridgeState extends ConsumerState<PluginUiBridge> {
  StreamSubscription<PluginUiRequest>? _sub;

  @override
  void initState() {
    super.initState();
    final host = ref.read(pluginHostProvider.notifier);
    _sub = host.uiRequests.listen(_handle);
  }

  Future<void> _handle(PluginUiRequest r) async {
    try {
      if (!mounted) return r.done.complete(null);
      switch (r.kind) {
        case 'toast':
          showToast(context, '${r.data['text']}');
          r.done.complete(null);
        case 'openUrl':
          await launchUrl(Uri.parse('${r.data['url']}'), mode: LaunchMode.externalApplication);
          r.done.complete(null);
        case 'setInput':
          ref.read(pluginHostProvider.notifier).inputSink?.call('${r.data['text']}');
          r.done.complete(null);
        case 'openPanel':
          final panel = r.plugin.manifest.panels.firstWhere((p) => p.id == r.data['id']);
          r.done.complete(await showPluginPanel(context, r.plugin, panel, data: r.data['data']));
        default:
          r.done.complete(null);
      }
    } catch (e) {
      if (!r.done.isCompleted) r.done.completeError(e);
    }
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// 插件命令的返回值交给界面执行：send / input / toast / openPanel / once。
Future<void> applyPluginCommandResult(BuildContext context, InstalledPlugin p, Map<String, dynamic> r) async {
  final container = ProviderScope.containerOf(context, listen: false);
  final host = container.read(pluginHostProvider.notifier);
  if (r['toast'] is String) showToast(context, r['toast'] as String);
  if (r['input'] is String) host.inputSink?.call(r['input'] as String);
  if (r['openPanel'] is String) {
    final panel = p.manifest.panels.where((x) => x.id == r['openPanel']).firstOrNull;
    if (panel != null && context.mounted) await showPluginPanel(context, p, panel, data: r['data']);
  }
  if (r['send'] is String && (r['send'] as String).trim().isNotEmpty) {
    if (container.read(genProvider).busy) {
      if (context.mounted) showToast(context, '正在回答，等这条说完再试');
      return;
    }
    final once = r['once'] is Map
        ? {p.id: {for (final e in (r['once'] as Map).entries) '${e.key}': e.value == true}}
        : <String, Map<String, bool>>{};
    if (r['input'] is! String) host.inputSink?.call('');
    await container.read(genProvider.notifier).send(r['send'] as String, once: once);
  }
}

/// 跑一个插件命令并执行结果；出错弹提示。
Future<void> runPluginCommand(BuildContext context, InstalledPlugin p, PluginCommand c, Map<String, dynamic> ctx) async {
  final host = ProviderScope.containerOf(context, listen: false).read(pluginHostProvider.notifier);
  HapticFeedback.selectionClick();
  try {
    final r = await host.runCommand(p.id, c.id, ctx);
    if (r != null && context.mounted) await applyPluginCommandResult(context, p, r);
  } catch (e) {
    if (context.mounted) showToast(context, '「${p.manifest.name}」出错：$e');
  }
}

// ───────────────────────── 安装 ─────────────────────────

/// 是运行时插件包就走安装（征求权限），返回 true；不是返回 false，交给旧的技能导入。
Future<bool> installPluginBytes(BuildContext context, WidgetRef ref, Uint8List bytes) async {
  if (!isRuntimePluginZip(bytes)) return false;
  final PluginPackage pkg;
  try {
    pkg = readPluginPackage(bytes);
  } on PluginInstallError catch (e) {
    showToast(context, e.message);
    return true;
  }
  final existing = ref.read(pluginHostProvider).plugins[pkg.manifest.id];
  final ok = await _confirmInstall(context, pkg, existing);
  if (ok != true || !context.mounted) return true;
  try {
    final p = await ref.read(pluginHostProvider.notifier).install(pkg);
    if (!context.mounted) return true;
    showToast(
      context,
      '${existing == null ? '已安装' : '已更新'}插件「${p.manifest.name}」',
      action: '去看看',
      onAction: () => showPluginDetail(context, p.id),
    );
  } catch (e) {
    if (context.mounted) showToast(context, '没装成功：$e');
  }
  return true;
}

Future<bool?> _confirmInstall(BuildContext context, PluginPackage pkg, InstalledPlugin? existing) {
  final m = pkg.manifest;
  final lines = m.permissionLines;
  return showAppSheet<bool>(
    context,
    size: .6,
    (ctx, scroll) {
      final t = Tok.of(ctx);
      return ListView(
        controller: scroll,
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 32),
        children: [
          SheetHeader(horizontalPadding: 0, title: existing == null ? '安装插件' : '更新插件'),
          SheetSection(
            padding: 0,
            foot: m.description.isEmpty ? null : m.description,
            children: [
              SheetListRow(
                leading: _tile(ctx, Icon(Icons.extension_outlined, size: Tok.rowIconSize, color: t.label2)),
                title: m.name,
                subtitle: [
                  existing == null ? m.version : '${existing.manifest.version} → ${m.version}',
                  if (m.author.isNotEmpty) m.author,
                ].join(' · '),
                chevron: false,
              ),
            ],
          ),
          SheetSection(
            padding: 0,
            title: '它需要',
            foot: '插件在独立的沙箱里运行，只能用上面这些能力。来源不明的插件不要装。',
            children: [
              if (lines.isEmpty) const SheetListRow(title: '不需要任何权限', chevron: false),
              for (final line in lines) SheetListRow(title: line, chevron: false,
                danger: line == '联网访问任意网站' || line == '可读写你的全部记忆'),
            ],
          ),
          Row(
            children: [
              Expanded(child: SecondaryButton(label: '取消', onTap: () => Navigator.pop(ctx, false))),
              const SizedBox(width: 12),
              Expanded(child: PrimaryButton(label: existing == null ? '安装' : '更新', onTap: () => Navigator.pop(ctx, true))),
            ],
          ),
        ],
      );
    },
  );
}

Widget _tile(BuildContext context, Widget child) {
  final t = Tok.of(context);
  return Container(
    width: 36,
    height: 36,
    decoration: BoxDecoration(color: t.fill2, borderRadius: BorderRadius.circular(t.controlCorner)),
    alignment: Alignment.center,
    child: child,
  );
}

Widget _builtinBadge(BuildContext context, {bool muted = false}) {
  final t = Tok.of(context);
  return Container(
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
    decoration: BoxDecoration(
      color: muted ? t.fill : t.fill2,
      borderRadius: BorderRadius.circular(Tok.chipRadius),
    ),
    child: Text(
      '内置',
      style: TextStyle(fontSize: 11, color: t.label2, fontWeight: FontWeight.w500),
    ),
  );
}

// ───────────────────────── 统一插件列表（内置 + JS 插件）─────────────────────────

typedef PluginToggleCallback = Future<void> Function(String pluginId, bool enabled);

class PluginListSection extends ConsumerWidget {
  const PluginListSection({
    super.key,
    this.plugins,
    this.pluginsChanged,
    this.onToggleEnabled,
    this.header,
    this.leading = const [],
    this.footer,
  });

  /// 板块标题；不传就是「插件」。
  final Widget? header;

  /// 排在同一张卡片最前面的行（「技能与插件」把快捷指令插件放这里，和内置、扩展插件合成一组）。
  final List<Widget> leading;

  /// 卡片下面的说明；不传用默认说明。
  final String? footer;

  /// 可选：直接传入插件列表（内置在前 + JS 插件）；不传时优先从 [kernelPluginsProvider] 取。
  final List<PluginInfo>? plugins;

  /// 可选：列表变化通知（对应 `Kernel.pluginsChanged`）。
  final Listenable? pluginsChanged;

  /// 可选：开关回调（对应 `Kernel.setEnabled`）；未传时优先调 `kernelPluginsProvider.setEnabled`，否则退回 `pluginHostProvider.setEnabled`。
  final PluginToggleCallback? onToggleEnabled;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final kernel = ref.watch(kernelPluginsProvider);
    final listenable = pluginsChanged ?? kernel?.pluginsChanged;
    if (listenable != null) {
      return ListenableBuilder(
        listenable: listenable,
        builder: (context, _) => _buildList(context, ref, kernel),
      );
    }
    return _buildList(context, ref, kernel);
  }

  Widget _buildList(BuildContext context, WidgetRef ref, Kernel? kernel) {
    final t = Tok.of(context);
    final installedMap = ref.watch(pluginHostProvider).plugins;
    final host = ref.read(pluginHostProvider.notifier);
    final kernelList = plugins ?? kernel?.plugins ?? const <PluginInfo>[];

    // 合并内核插件（内置在前）与已安装的 JS 插件，按 id 去重。
    final entries = <({PluginInfo info, InstalledPlugin? installed})>[];
    final seen = <String>{};
    final builtins = [for (final p in kernelList) if (p.builtin) p];
    final nonBuiltins = [for (final p in kernelList) if (!p.builtin) p];

    for (final info in builtins) {
      if (seen.add(info.id)) entries.add((info: info, installed: null));
    }
    for (final info in nonBuiltins) {
      if (seen.add(info.id)) entries.add((info: info, installed: installedMap[info.id]));
    }
    final remainingJs = installedMap.values.where((p) => !seen.contains(p.id)).toList()
      ..sort((a, b) => a.manifest.name.compareTo(b.manifest.name));
    for (final p in remainingJs) {
      entries.add((
        info: PluginInfo(
          id: p.id,
          name: p.manifest.name,
          description: p.manifest.description,
          builtin: false,
          enabled: p.enabled,
        ),
        installed: p,
      ));
    }

    if (entries.isEmpty && leading.isEmpty) return const SizedBox.shrink();

    Future<void> toggle(String id, bool enabled) async {
      if (onToggleEnabled != null) {
        await onToggleEnabled!(id, enabled);
      } else if (kernel != null) {
        await kernel.setEnabled(id, enabled);
      } else {
        await host.setEnabled(id, enabled);
      }
    }

    final rows = [
      ...leading,
      for (final e in entries) _entryRow(context, host, e.info, e.installed, toggle),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        header ??
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 20, 8, 8),
              child: Text('插件', style: TextStyle(fontSize: Tok.captionSize, color: t.label2)),
            ),
        ClipRRect(
          borderRadius: BorderRadius.circular(t.cardCorner),
          child: ColoredBox(
            color: t.card,
            child: Column(
              children: [
                for (var i = 0; i < rows.length; i++) ...[
                  if (i > 0)
                    Padding(
                      padding: const EdgeInsets.only(left: Tok.rowInset + 36 + Tok.rowIconGap),
                      child: Container(height: .5, color: t.sep),
                    ),
                  rows[i],
                ],
              ],
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
          child: Text(
            footer ?? '内置功能和扩展插件都在这里管理，可随时开关；扩展插件点开可看设置和权限，滑一下可删除。',
            style: TextStyle(fontSize: Tok.captionSize, color: t.label3, height: 1.5),
          ),
        ),
      ],
    );
  }

  Widget _entryRow(
    BuildContext context,
    PluginHost host,
    PluginInfo info,
    InstalledPlugin? installed,
    PluginToggleCallback toggle,
  ) {
    final t = Tok.of(context);
    if (info.builtin) {
      return ColoredBox(
        color: info.enabled ? Colors.transparent : t.fill2,
        child: SheetListRow(
          leading: _tile(context, Icon(Icons.widgets_outlined, size: Tok.rowIconSize, color: t.label2)),
          title: info.name,
          subtitle: info.description.isEmpty ? null : info.description,
          chevron: false,
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _builtinBadge(context, muted: !info.enabled),
              const SizedBox(width: 8),
              AppSwitch(
                value: info.enabled,
                onChanged: (v) => toggle(info.id, v),
              ),
            ],
          ),
          onTap: () => _showBuiltinDetail(context, info, toggle),
        ),
      );
    }

    final needsConsent = installed?.needsConsent ?? false;
    final enabled = info.enabled && !needsConsent;
    final title = installed?.manifest.name ?? info.name;
    final subtitle = needsConsent
        ? '更新后多了权限，点开同意后才能用'
        : info.description.isNotEmpty
        ? info.description
        : (installed?.manifest.version ?? '');

    final row = ColoredBox(
      color: enabled ? Colors.transparent : t.fill2,
      child: SheetListRow(
        leading: _tile(context, Icon(Icons.extension_outlined, size: Tok.rowIconSize, color: t.label2)),
        title: title,
        subtitle: subtitle.isEmpty ? null : subtitle,
        chevron: false,
        trailing: AppSwitch(
          value: enabled,
          onChanged: needsConsent ? null : (v) => toggle(info.id, v),
        ),
        onTap: installed == null ? null : () => showPluginDetail(context, installed.id, onToggleEnabled: toggle),
      ),
    );

    if (installed == null) return row;

    return SwipeActions(
      key: ValueKey('plugin-${installed.id}-${info.enabled}'),
      actions: [
        SwipeAction(
          icon: info.enabled ? Icons.pause_circle_outline_rounded : Icons.play_circle_outline_rounded,
          label: info.enabled ? '停用' : '启用',
          color: info.enabled ? t.label3 : t.accent,
          onTap: () => toggle(installed.id, !info.enabled),
        ),
        SwipeAction(
          icon: Icons.delete_outline_rounded,
          label: '删除',
          color: t.seal,
          onTap: () async {
            await host.remove(installed.id);
            if (context.mounted) {
              showToast(context, '已删除「${installed.manifest.name}」', action: '撤销', onAction: () => host.undoRemove(installed));
            }
          },
        ),
      ],
      child: row,
    );
  }
}

void _showBuiltinDetail(BuildContext context, PluginInfo info, PluginToggleCallback toggle) {
  var enabled = info.enabled;
  showAppSheet<void>(
    context,
    size: .46,
    (ctx, scroll) => StatefulBuilder(
      builder: (ctx, setState) {
        final t = Tok.of(ctx);
        return ListView(
          controller: scroll,
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 32),
          children: [
            SheetHeader(
              horizontalPadding: 0,
              title: info.name,
              trailing: [_builtinBadge(ctx)],
            ),
            SheetSection(
              padding: 0,
              foot: '内置插件不能删除，关闭后对应功能会暂停，可随时重新打开。',
              children: [
                SheetListRow(
                  icon: Icons.widgets_outlined,
                  title: '启用',
                  subtitle: info.description.isEmpty ? null : info.description,
                  chevron: false,
                  trailing: AppSwitch(
                    value: enabled,
                    onChanged: (v) async {
                      setState(() => enabled = v);
                      await toggle(info.id, v);
                    },
                  ),
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Text(
                '插件 id：${info.id}',
                style: TextStyle(fontSize: Tok.captionSize, color: t.label3),
              ),
            ),
          ],
        );
      },
    ),
  );
}

// ───────────────────────── 详情 ─────────────────────────

Future<void> showPluginDetail(BuildContext context, String id, {PluginToggleCallback? onToggleEnabled}) =>
    showAppSheet<void>(
      context,
      (ctx, scroll) => _PluginDetail(id: id, scroll: scroll, onToggleEnabled: onToggleEnabled),
      avoidKeyboard: true,
    );

class _PluginDetail extends ConsumerStatefulWidget {
  const _PluginDetail({required this.id, required this.scroll, this.onToggleEnabled});
  final String id;
  final ScrollController scroll;
  final PluginToggleCallback? onToggleEnabled;

  @override
  ConsumerState<_PluginDetail> createState() => _PluginDetailState();
}

class _PluginDetailState extends ConsumerState<_PluginDetail> {
  Map<String, Object?> _values = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final v = await ref.read(pluginHostProvider.notifier).settings(widget.id);
    if (mounted) setState(() => _values = v);
  }

  Future<void> _set(PluginSetting s, Object? value) async {
    await ref.read(pluginHostProvider.notifier).setSetting(widget.id, s.key, value);
    await _load();
  }

  Future<void> _edit(PluginSetting s) async {
    final t = Tok.of(context);
    if (s.type == 'select') {
      final pick = await showMenuSheet(context, [
        for (final o in s.options) (o.value == _values[s.key] ? Icons.check_rounded : Icons.circle_outlined, o.label, o.value, false),
      ]);
      if (pick != null) await _set(s, pick);
      return;
    }
    final ctl = TextEditingController(text: '${_values[s.key] ?? ''}');
    final text = await showDialog<String>(
      context: context,
      builder: (ctx) => AppDialog(
        title: Text(s.label, style: t.dialogTitleStyle),
        content: TextField(
          controller: ctl,
          autofocus: true,
          obscureText: s.type == 'secret',
          keyboardType: s.type == 'number' ? const TextInputType.numberWithOptions(decimal: true, signed: true) : null,
          style: t.fieldStyle,
          decoration: fieldDeco(ctx, s.hint.isEmpty ? s.label : s.hint),
        ),
        actions: [
          SecondaryButton(label: '取消', onTap: () => Navigator.pop(ctx)),
          PrimaryButton(label: '保存', onTap: () => Navigator.pop(ctx, ctl.text)),
        ],
      ),
    );
    if (text != null) await _set(s, s.type == 'number' ? num.tryParse(text.trim()) : text.trim());
  }

  String _show(PluginSetting s) {
    final v = _values[s.key];
    if (s.type == 'secret') return '$v'.isEmpty ? '未填' : '已填';
    if (s.type == 'select') return s.options.where((o) => o.value == v).firstOrNull?.label ?? '$v';
    return '$v'.isEmpty ? '未填' : '$v';
  }

  Future<void> _setEnabled(String id, bool v) async {
    if (widget.onToggleEnabled != null) {
      await widget.onToggleEnabled!(id, v);
      return;
    }
    final kernel = ref.read(kernelPluginsProvider);
    if (kernel != null) {
      await kernel.setEnabled(id, v);
      return;
    }
    await ref.read(pluginHostProvider.notifier).setEnabled(id, v);
  }

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final state = ref.watch(pluginHostProvider);
    final host = ref.read(pluginHostProvider.notifier);
    final p = state.plugins[widget.id];
    if (p == null) return const SizedBox.shrink();
    final m = p.manifest;
    final lines = m.permissionLines;
    final panels = m.panels.where((x) => x.place != 'none').toList();
    final logs = host.logs[p.id] ?? const <String>[];
    return ListView(
      controller: widget.scroll,
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 32),
      children: [
        SheetHeader(horizontalPadding: 0, title: m.name),
        SheetSection(
          padding: 0,
          foot: m.description.isEmpty ? null : m.description,
          children: [
            SheetListRow(
              icon: Icons.extension_outlined,
              title: '${m.name} ${m.version}',
              subtitle: m.author.isEmpty ? null : m.author,
              chevron: false,
              trailing: AppSwitch(
                value: p.enabled && !p.needsConsent,
                onChanged: p.needsConsent ? null : (v) => _setEnabled(p.id, v),
              ),
            ),
          ],
        ),
        if (p.needsConsent)
          SheetSection(
            padding: 0,
            children: [
              SheetListRow(
                icon: Icons.verified_user_outlined,
                title: '同意新权限并启用',
                subtitle: permissionLinesOf(m.permissions.where((x) => !p.granted.contains(x))).join('；'),
                onTap: () => host.grant(p.id),
              ),
            ],
          ),
        if (m.toggles.isNotEmpty)
          SheetSection(
            padding: 0,
            title: '开关',
            children: [
              for (final tg in m.toggles)
                SheetListRow(
                  leading: pluginIcon(p, tg.icon, size: Tok.rowIconSize, color: t.label2),
                  title: tg.label,
                  subtitle: tg.place == 'topbar' ? '顶栏上也有这个按钮' : '在输入框的 ＋ 里',
                  chevron: false,
                  trailing: AppSwitch(
                    value: state.toggles[p.id]?[tg.id] ?? false,
                    onChanged: (v) => host.setToggle(p.id, tg.id, v),
                  ),
                ),
            ],
          ),
        if (panels.isNotEmpty)
          SheetSection(
            padding: 0,
            title: '面板',
            children: [
              for (final panel in panels)
                SheetListRow(
                  leading: pluginIcon(p, panel.icon, size: Tok.rowIconSize, color: t.label2),
                  title: panel.title,
                  onTap: () => showPluginPanel(context, p, panel),
                ),
            ],
          ),
        if (m.settings.isNotEmpty)
          SheetSection(
            padding: 0,
            title: '设置',
            children: [
              for (final s in m.settings)
                s.type == 'toggle'
                    ? SheetListRow(
                        title: s.label,
                        subtitle: s.hint.isEmpty ? null : s.hint,
                        chevron: false,
                        trailing: AppSwitch(value: _values[s.key] == true, onChanged: (v) => _set(s, v)),
                      )
                    : SheetListRow(
                        title: s.label,
                        subtitle: s.hint.isEmpty ? null : s.hint,
                        value: _show(s),
                        onTap: () => _edit(s),
                      ),
            ],
          ),
        SheetSection(
          padding: 0,
          title: '权限',
          foot: '插件 id：${m.id}\n插件接口 v$kPluginApi · Deeply $kAppVersion',
          children: [
            if (lines.isEmpty) const SheetListRow(title: '不需要任何权限', chevron: false),
            for (final line in lines) SheetListRow(title: line, chevron: false,
                danger: line == '联网访问任意网站' || line == '可读写你的全部记忆'),
          ],
        ),
        SheetSection(
          padding: 0,
          children: [
            SheetListRow(
              icon: Icons.receipt_long_outlined,
              title: '运行日志',
              value: '${logs.length} 条',
              onTap: () => _showLogs(context, m.name, logs),
            ),
            SheetListRow(
              icon: Icons.ios_share_rounded,
              title: '导出插件',
              subtitle: '存成 zip，发给别人就能导入；不含你在插件里存的数据',
              onTap: () async {
                try {
                  final bytes = await ref.read(pluginStoreProvider).exportZip(p.id);
                  final name = m.name.replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1f]'), '_');
                  final saved = await FilePicker.saveFile(fileName: 'Deeply-插件-$name.zip', bytes: bytes, mimeType: 'application/zip');
                  if (saved != null && context.mounted) showToast(context, '已导出');
                } catch (e) {
                  if (context.mounted) showToast(context, '没能导出：$e');
                }
              },
            ),
            SheetListRow(
              icon: Icons.delete_outline_rounded,
              title: '删除插件',
              danger: true,
              chevron: false,
              onTap: () async {
                Navigator.pop(context);
                await host.remove(p.id);
              },
            ),
          ],
        ),
      ],
    );
  }
}

void _showLogs(BuildContext context, String name, List<String> logs) => showAppSheet<void>(
  context,
  (ctx, scroll) => ListView(
    controller: scroll,
    padding: const EdgeInsets.fromLTRB(20, 0, 20, 32),
    children: [
      SheetHeader(
        horizontalPadding: 0,
        title: '$name · 日志',
        trailing: [
          SecondaryButton(
            label: '复制',
            onTap: () {
              Clipboard.setData(ClipboardData(text: logs.join('\n')));
              showToast(ctx, '已复制');
            },
          ),
        ],
      ),
      SelectableText(
        logs.isEmpty ? '还没有日志' : logs.join('\n'),
        style: TextStyle(fontSize: Tok.captionSize, height: 1.6, color: Tok.of(ctx).label2, fontFamily: 'monospace'),
      ),
    ],
  ),
);

// ───────────────────────── 面板 / 内嵌 WebView ─────────────────────────

Future<Object?> showPluginPanel(BuildContext context, InstalledPlugin p, PluginPanel panel, {Object? data}) =>
    showAppSheet<Object?>(context, (ctx, scroll) => _PanelView(plugin: p, panel: panel, data: data), size: .9);

/// 可复用的插件包内 WebView（面板页和 UiNodeView 的 webview 共用）。
class PluginWebView extends ConsumerStatefulWidget {
  const PluginWebView({
    super.key,
    required this.baseDir,
    required this.page,
    this.plugin,
    this.panelId = 'inline',
    this.data,
    this.onClose,
  });

  final String baseDir;
  final String page;
  final InstalledPlugin? plugin;
  final String panelId;
  final Object? data;
  final void Function(Object? result)? onClose;

  @override
  ConsumerState<PluginWebView> createState() => _PluginWebViewState();
}

class _PluginWebViewState extends ConsumerState<PluginWebView> {
  WebViewController? _c;
  final _callbacks = <int, Completer<Object?>>{};
  final _emits = <int, void Function(Object?)>{};
  final _disposers = <void Function()>[];
  int _sequence = 0;

  @override
  void dispose() {
    for (final dispose in _disposers.reversed) {
      dispose();
    }
    for (final callback in _callbacks.values) {
      callback.completeError(StateError('面板已关闭'));
    }
    _callbacks.clear();
    super.dispose();
  }

  Future<Object?> _invokePanel(String kind, String handler, Object? payload, {
    void Function(Object?)? onEmit, void Function(void Function())? onCancel,
  }) async {
    final controller = _c;
    if (!mounted || controller == null) throw StateError('面板已关闭');
    final id = ++_sequence;
    final callback = _callbacks[id] = Completer<Object?>();
    if (onEmit != null) _emits[id] = onEmit;
    try {
      final send = controller.runJavaScript('__deeplyCall($id, ${jsonEncode(kind)}, ${jsonEncode(handler)}, '
          '${jsonEncode(jsonEncode(payload))})');
      onCancel?.call(() => unawaited(controller.runJavaScript('__deeplyCancel($id)')));
      return await Future.wait([send, callback.future.timeout(const Duration(seconds: 20))]).then((values) => values.last);
    } finally {
      _callbacks.remove(id);
      _emits.remove(id);
    }
  }
  String? _error;
  bool _unsupported = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_c == null && _error == null && !_unsupported) _open();
  }

  InstalledPlugin? get _plugin => widget.plugin ?? ref.read(pluginHostProvider).plugins.values
      .where((plugin) => plugin.dir == widget.baseDir).firstOrNull;

  Future<void> _open() async {
    final t = Tok.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final rel = safePath(widget.page);
    if (rel == null) {
      if (mounted) setState(() => _error = '页面路径不合法');
      return;
    }
    if (WebViewPlatform.instance == null) {
      if (mounted) setState(() => _unsupported = true);
      return;
    }
    try {
      final page = File('${widget.baseDir}/$rel');
      if (!await page.exists()) {
        if (mounted) setState(() => _error = '找不到页面 $rel');
        return;
      }
      final dirUri = Directory(widget.baseDir).uri.toString();
      final p = _plugin;
      String loadPath = page.path;
      if (p != null) {
        final html = await page.readAsString();
        final injected = File('${page.parent.path}/.deeply_${widget.panelId}.html');
        await injected.writeAsString(_inject(html, panelBridge(p, t, dark, widget.data)));
        loadPath = injected.path;
      }
      final c = WebViewController()
        ..setJavaScriptMode(JavaScriptMode.unrestricted)
        ..setBackgroundColor(t.bg)
        ..setNavigationDelegate(
          NavigationDelegate(
            onNavigationRequest: (req) {
              final u = Uri.tryParse(req.url);
              if (u == null) return NavigationDecision.prevent;
              if (u.scheme == 'file' && req.url.startsWith(dirUri)) return NavigationDecision.navigate;
              if (u.scheme == 'about' && u.path == 'blank') return NavigationDecision.navigate;
              if (['http', 'https'].contains(u.scheme)) launchUrl(u, mode: LaunchMode.externalApplication);
              return NavigationDecision.prevent;
            },
          ),
        );
      if (p != null) {
        await c.addJavaScriptChannel('DeeplyBridge', onMessageReceived: (m) => _onMessage(m.message));
      }
      if (c.platform case final AndroidWebViewController android) {
        await android.setAllowFileAccess(true);
      }
      if (!mounted) return;
      setState(() => _c = c);
      await c.loadFile(loadPath);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  Future<void> _onMessage(String raw) async {
    final p = _plugin;
    final c = _c;
    if (p == null) return;
    Map<String, dynamic> m;
    try {
      m = Map<String, dynamic>.from(jsonDecode(raw) as Map);
    } catch (_) {
      return;
    }
    final host = ref.read(pluginHostProvider.notifier);
    final channel = m['channel'];
    if (channel == '__reg' && m['body'] is Map) {
      try {
        _disposers.add(host.registerPanel(p, Map<String, dynamic>.from(m['body'] as Map), _invokePanel));
      } catch (_) {
        // 注册错误已记到插件日志。
      }
      return;
    }
    if (channel == '__result' || channel == '__emit') {
      final body = m['body'];
      if (body is! Map || body['id'] is! int) return;
      final id = body['id'] as int;
      if (channel == '__emit') {
        _emits[id]?.call(body['value']);
      } else if (_callbacks.remove(id) case final callback?) {
        if (body['ok'] == true) {
          callback.complete(body['value']);
        } else {
          callback.completeError(StateError('${body['error']}'));
        }
      }
      return;
    }
    if (channel == '__host' && m['body'] is Map) m = Map<String, dynamic>.from(m['body'] as Map);
    final id = m['id'];
    final method = '${m['method']}';
    final args = m['args'] is Map ? Map<String, dynamic>.from(m['args'] as Map) : <String, dynamic>{};
    if (method == 'panel.close') {
      widget.onClose?.call(args['result']);
      return;
    }
    if (id is! int) return;
    try {
      final value = await host.callHost(p.id, method, args);
      await c?.runJavaScript('__deeplySettle($id, true, ${jsonEncode(jsonEncode(value))})');
    } catch (e) {
      await c?.runJavaScript('__deeplySettle($id, false, ${jsonEncode(jsonEncode({'message': '$e'}))})');
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Text('面板打不开：$_error', style: TextStyle(fontSize: Tok.captionSize, color: t.label2)),
        ),
      );
    }
    if (_unsupported) {
      return Container(
        alignment: Alignment.center,
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: t.fill2,
          borderRadius: BorderRadius.circular(t.controlCorner),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.web_asset_outlined, size: Tok.rowIconSize, color: t.label2),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                widget.page,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: Tok.captionSize, color: t.label2),
              ),
            ),
          ],
        ),
      );
    }
    if (_c == null) return const Center(child: CircularProgressIndicator());
    return WebViewWidget(controller: _c!);
  }
}

class _PanelView extends StatelessWidget {
  const _PanelView({required this.plugin, required this.panel, this.data});
  final InstalledPlugin plugin;
  final PluginPanel panel;
  final Object? data;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        SheetHeader(
          title: panel.title,
          trailing: [SecondaryButton(label: '关闭', onTap: () => Navigator.pop(context))],
        ),
        Expanded(
          child: PluginWebView(
            baseDir: plugin.dir,
            page: panel.page,
            plugin: plugin,
            panelId: panel.id,
            data: data,
            onClose: (result) {
              if (context.mounted) Navigator.pop(context, result);
            },
          ),
        ),
      ],
    );
  }
}

String _inject(String html, String script) {
  const policy = "default-src 'none'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; "
      "img-src 'self' data: blob:; font-src 'self' data:; frame-src 'none'; connect-src 'none'; form-action 'none'";
  final escaped = script.replaceAll(RegExp('</script', caseSensitive: false), r'<\/script');
  final tag = '<meta http-equiv="Content-Security-Policy" content="$policy"><script>$escaped</script>';
  final head = RegExp(r'<head[^>]*>', caseSensitive: false).firstMatch(html);
  if (head != null) return html.replaceRange(head.end, head.end, tag);
  final htmlTag = RegExp(r'<html[^>]*>', caseSensitive: false).firstMatch(html);
  if (htmlTag != null) return html.replaceRange(htmlTag.end, htmlTag.end, '<head>$tag</head>');
  return '$tag$html';
}

String _hex(Color c) => '#${(c.toARGB32() & 0xffffff).toRadixString(16).padLeft(6, '0')}';

/// 面板页面里的 `deeply`：和插件 JS 同一套能力（没有 on / tools / commands），多了 panel。
String panelBridge(InstalledPlugin p, Tok t, bool dark, Object? data) {
  final vars = {
    '--deeply-bg': _hex(t.bg),
    '--deeply-card': _hex(t.card),
    '--deeply-fill': _hex(t.fill2),
    '--deeply-label': _hex(t.label),
    '--deeply-label2': _hex(t.label2),
    '--deeply-label3': _hex(t.label3),
    '--deeply-accent': _hex(t.accent),
    '--deeply-radius': '${t.cardCorner}px',
    '--deeply-font-size': '${Tok.bodySize}px',
  };
  final plugin = jsonEncode({'id': p.id, 'name': p.manifest.name, 'version': p.manifest.version, 'api': p.manifest.api});
  final app = jsonEncode({'version': kAppVersion, 'api': kPluginApi, 'platform': 'android'});
  return '''
(function () {
  if (window.deeply) return;
  function sendMessage(channel, body) {
    DeeplyBridge.postMessage(JSON.stringify({channel: channel, body: JSON.parse(body)}));
  }
  $pluginPrelude
  __deeplyBoot($plugin, $app, {
    data: ${jsonEncode(data)},
    close: function (result) {
      DeeplyBridge.postMessage(JSON.stringify({method: 'panel.close', args: {result: result}}));
    },
  });
  var vars = ${jsonEncode(vars)};
  var root = document.documentElement;
  for (var k in vars) root.style.setProperty(k, vars[k]);
  root.setAttribute('data-dark', ${dark ? "'true'" : "'false'"});
  setTimeout(function () { window.dispatchEvent(new Event('deeplyready')); }, 0);
})();
''';
}
