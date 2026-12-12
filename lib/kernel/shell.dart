// 应用外壳与页面注册表（契约 v2.2）：页面即插件，外壳即积木。
// 低耦合边界：本文件不 import 任何业务模块（chat/memory/settings/characters/image）。
import 'dart:async';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/appearance.dart';
import '../core/settings.dart';
import '../core/surface.dart';
import '../core/tokens.dart';
import '../core/widgets.dart';
import 'api.dart';
import 'icons.dart';
import 'kernel.dart';
import 'slots.dart';

/// 外壳与页面相关能力键。
abstract final class ShellCap {
  /// 单个型能力 [AppShellSpec]：当前生效的应用外壳（主页 id + 导航方式）。
  static const shell = 'app.shell';

  /// 列表型能力 [ShellPage]：所有注册的页面（内置 Dart 页与 JS 插件 UiNode 页）。
  static const pages = 'app.pages';

  /// 列表型能力 [ShellPageHide]：插件隐藏/移除的页面 id（停用时自动恢复）。
  static const hiddenPages = 'app.pages.hidden';

  /// 单个型能力 [ShellActionHandler]：标准宿主动作分发器（open.page / open.chat / open.memory / open.settings / open.drawer / chat.new）。
  static const actions = 'app.actions';

  /// 单个型能力 [WidgetBuilder]：侧边栏抽屉构建器（由 builtin.pages 提供）。
  static const drawer = 'app.drawer';

  /// 单个型能力 [WidgetBuilder]：内置主页/对话屏构建器（故障回退与进入对话用）。
  static const builtinHome = 'app.builtin.home';
}

/// 标准宿主动作名。
abstract final class ShellAction {
  static const openPage = 'open.page';
  static const openChat = 'open.chat';
  static const openMemory = 'open.memory';
  static const openSettings = 'open.settings';
  static const openDrawer = 'open.drawer';
  static const chatNew = 'chat.new';
  static const shellHome = 'shell.home';
  static const shellBack = 'shell.back';

  static const all = {
    openPage,
    openChat,
    openMemory,
    openSettings,
    openDrawer,
    chatNew,
    shellHome,
    shellBack,
  };
}

/// 由 main.dart 覆写为 `ref.watch(currentChatProvider) != null`，避免内核反向依赖 chat 层。
final shellChatActiveProvider = Provider<bool>((ref) => false);

/// 导航方式。
enum ShellNavType { none, capsule, drawer }

/// 导航栏单项。
class ShellNavItem {
  const ShellNavItem({
    required this.pageId,
    required this.label,
    this.icon,
    this.action,
    this.data,
  });

  final String pageId;
  final String label;
  final String? icon;
  final String? action;
  final Map<String, Object?>? data;

  Map<String, Object?> toJson() => {
    'pageId': pageId,
    'label': label,
    if (icon != null) 'icon': icon,
    if (action != null) 'action': action,
    if (data != null) 'data': data,
  };

  static ShellNavItem? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final pageId = '${raw['pageId'] ?? raw['id'] ?? ''}'.trim();
    final action = raw['action'] is String && (raw['action'] as String).trim().isNotEmpty
        ? (raw['action'] as String).trim()
        : null;
    if (pageId.isEmpty && action == null) return null;
    final label = '${raw['label'] ?? raw['title'] ?? pageId}'.trim();
    final icon = raw['icon'] is String && (raw['icon'] as String).trim().isNotEmpty
        ? (raw['icon'] as String).trim()
        : null;
    final data = raw['data'] is Map ? Map<String, Object?>.from(raw['data'] as Map) : null;
    return ShellNavItem(
      pageId: pageId.isEmpty ? (action ?? '') : pageId,
      label: label.isEmpty ? pageId : label,
      icon: icon,
      action: action,
      data: data,
    );
  }
}

/// 外壳导航配置。
class ShellNavSpec {
  const ShellNavSpec({
    this.type = ShellNavType.drawer,
    this.items = const [],
    this.showDrawerButton = false,
    this.drawerIcon,
  });

  const ShellNavSpec.drawer()
    : type = ShellNavType.drawer,
      items = const [],
      showDrawerButton = false,
      drawerIcon = null;

  const ShellNavSpec.none()
    : type = ShellNavType.none,
      items = const [],
      showDrawerButton = false,
      drawerIcon = null;

  final ShellNavType type;
  final List<ShellNavItem> items;
  final bool showDrawerButton;
  final String? drawerIcon;

  Map<String, Object?> toJson() => {
    'type': type.name,
    'showDrawerButton': showDrawerButton,
    if (drawerIcon != null) 'drawerIcon': drawerIcon,
    'items': [for (final item in items) item.toJson()],
  };

  static ShellNavSpec parse(Object? raw) {
    if (raw is String) {
      return ShellNavSpec(type: _parseNavType(raw));
    }
    if (raw is! Map) return const ShellNavSpec.none();
    final type = _parseNavType('${raw['type'] ?? 'none'}');
    final items = <ShellNavItem>[
      for (final item in (raw['items'] as List?) ?? const []) ?ShellNavItem.fromJson(item),
    ];
    final showDrawer = raw['showDrawerButton'] == true || raw['drawerButton'] == true;
    final drawerIcon = raw['drawerIcon'] is String && (raw['drawerIcon'] as String).trim().isNotEmpty
        ? (raw['drawerIcon'] as String).trim()
        : null;
    return ShellNavSpec(type: type, items: items, showDrawerButton: showDrawer, drawerIcon: drawerIcon);
  }

  static ShellNavType _parseNavType(String name) => switch (name.trim().toLowerCase()) {
    'capsule' => ShellNavType.capsule,
    'drawer' => ShellNavType.drawer,
    _ => ShellNavType.none,
  };
}

/// 传给页面 builder 的上下文。
class ShellPageContext {
  const ShellPageContext({
    required this.pageId,
    this.params = const {},
    required this.onAction,
    required this.onFallbackHome,
  });

  final String pageId;
  final Map<String, Object?> params;
  final Future<bool> Function(String action, Object? data) onAction;
  final VoidCallback onFallbackHome;
}

/// 一个注册页：内置页用 Dart builder，JS 插件页用包在 UiNode 里的异步 builder。
class ShellPage {
  const ShellPage({
    required this.id,
    required this.owner,
    required this.title,
    this.icon,
    this.order = 0,
    this.pluginName,
    this.pluginDir,
    required this.build,
  });

  final String id;
  final String owner;
  final String title;
  final String? icon;
  final int order;
  final String? pluginName;
  final String? pluginDir;
  final Widget Function(BuildContext context, ShellPageContext ctx) build;

  bool get builtin => owner.startsWith('builtin.');

  Map<String, Object?> toJson() => {
    'id': id,
    'title': title,
    if (icon != null) 'icon': icon,
    'owner': owner,
    'builtin': builtin,
    'order': order,
  };
}

/// 插件声明隐藏某个页面 id；停用插件后自动解除隐藏。
class ShellPageHide {
  const ShellPageHide({required this.pageId, required this.owner});
  final String pageId;
  final String owner;
}

/// 应用外壳描述：主页 id + 导航方式。
class AppShellSpec {
  const AppShellSpec({
    required this.owner,
    this.homePageId,
    this.nav,
    this.isBuiltinDefault = false,
    this.buildShell,
  });

  final String owner;
  final String? homePageId;
  final ShellNavSpec? nav;
  final bool isBuiltinDefault;
  final Widget Function(BuildContext context)? buildShell;
}

/// 宿主标准动作处理器（由内置适配器实现）。
abstract class ShellActionHandler {
  Future<bool> handle(BuildContext context, String action, Map<String, Object?> data);
}

/// 解析当前可见页面列表（过滤隐藏项；同 id 时第三方插件覆盖内置，后者覆盖前者）。
List<ShellPage> resolveShellPages(Capabilities caps) {
  final hidden = {
    for (final hide in caps.all<ShellPageHide>(ShellCap.hiddenPages)) hide.pageId,
  };
  final byId = <String, ShellPage>{};
  for (final page in caps.all<ShellPage>(ShellCap.pages)) {
    if (hidden.contains(page.id)) continue;
    final prev = byId[page.id];
    if (prev == null || (prev.builtin && !page.builtin) || (!prev.builtin && !page.builtin)) {
      byId[page.id] = page;
    }
  }
  final out = byId.values.toList()..sort((a, b) => a.order.compareTo(b.order));
  return out;
}

/// 按 id 查找当前可见页面。
ShellPage? findShellPage(Capabilities caps, String? pageId) {
  if (pageId == null || pageId.isEmpty) return null;
  for (final page in resolveShellPages(caps)) {
    if (page.id == pageId) return page;
  }
  return null;
}

/// 当前外壳导航状态。
class ShellState {
  const ShellState({
    this.activePageId,
    this.pageParams = const {},
    this.forcedBuiltinHome = false,
    this.pageRevision = 0,
  });

  final String? activePageId;
  final Map<String, Object?> pageParams;
  final bool forcedBuiltinHome;
  final int pageRevision;

  ShellState copyWith({
    String? activePageId,
    bool clearActivePage = false,
    Map<String, Object?>? pageParams,
    bool? forcedBuiltinHome,
    int? pageRevision,
  }) => ShellState(
    activePageId: clearActivePage ? null : (activePageId ?? this.activePageId),
    pageParams: pageParams ?? this.pageParams,
    forcedBuiltinHome: forcedBuiltinHome ?? this.forcedBuiltinHome,
    pageRevision: pageRevision ?? this.pageRevision,
  );
}

class ShellController extends Notifier<ShellState> {
  @override
  ShellState build() => const ShellState();

  void openPage(String pageId, {Map<String, Object?> params = const {}}) {
    state = state.copyWith(
      activePageId: pageId,
      pageParams: Map<String, Object?>.unmodifiable(params),
      forcedBuiltinHome: false,
    );
  }

  void goHome() {
    state = state.copyWith(clearActivePage: true, pageParams: const {}, forcedBuiltinHome: false);
  }

  void fallbackToBuiltinHome() {
    state = state.copyWith(forcedBuiltinHome: true);
  }

  void clearFallback() {
    if (state.forcedBuiltinHome) {
      state = state.copyWith(forcedBuiltinHome: false);
    }
  }

  void bumpPageRevision() {
    state = state.copyWith(pageRevision: state.pageRevision + 1);
  }
}

final shellControllerProvider = NotifierProvider<ShellController, ShellState>(ShellController.new);

/// 通过当前内核分发标准宿主动作（open.page / open.chat / open.memory / open.settings / open.drawer / chat.new / shell.home / shell.back）。
Future<bool> dispatchShellAction(
  BuildContext context,
  WidgetRef ref,
  String action,
  Object? rawData,
) async {
  final data = rawData is Map ? Map<String, Object?>.from(rawData) : const <String, Object?>{};
  final ctl = ref.read(shellControllerProvider.notifier);
  if (action == ShellAction.shellHome || action == ShellAction.shellBack) {
    ctl.goHome();
    return true;
  }
  if (action == ShellAction.openDrawer) {
    final scaffold = Scaffold.maybeOf(context);
    if (scaffold != null && scaffold.hasDrawer) {
      scaffold.openDrawer();
      return true;
    }
  }
  final handler = ref.read(kernelProvider).caps.get<ShellActionHandler>(ShellCap.actions);
  if (handler != null) {
    return handler.handle(context, action, data);
  }
  if (action == ShellAction.openPage) {
    final pageId = '${data['pageId'] ?? data['id'] ?? ''}'.trim();
    if (pageId.isNotEmpty) {
      ctl.openPage(pageId, params: data);
      return true;
    }
  }
  return false;
}

/// 应用外壳宿主：根据 `app.shell` 能力决定呈现内置外壳还是插件外壳，并在出错时提供明确回退。
class AppShellHost extends ConsumerWidget {
  const AppShellHost({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final kernel = ref.watch(kernelProvider);
    final shellState = ref.watch(shellControllerProvider);
    final chatActive = ref.watch(shellChatActiveProvider);

    return ListenableBuilder(
      listenable: kernel.caps.changes,
      builder: (context, _) {
        final caps = kernel.caps;
        final activeShell = caps.get<AppShellSpec>(ShellCap.shell);
        final builtinHome = caps.get<WidgetBuilder>(ShellCap.builtinHome);

        // 用户从出错插件页手动回到内置主页
        if (shellState.forcedBuiltinHome && builtinHome != null) {
          return builtinHome(context);
        }

        // 所有外壳均已关闭（包括 builtin.shell 被关且无插件接管）→ 显示恢复页，绝不白屏/崩溃
        if (activeShell == null) {
          return _NoShellFallback(
            onRestoreBuiltin: () async {
              await kernel.setEnabled('builtin.shell', true);
              ref.read(shellControllerProvider.notifier).goHome();
            },
            onOpenSettings: () => dispatchShellAction(context, ref, ShellAction.openSettings, null),
          );
        }

        // 内置默认外壳生效 → 直接渲染原 ChatScreen，保证行为零变化
        if (activeShell.isBuiltinDefault && activeShell.buildShell != null) {
          return activeShell.buildShell!(context);
        }

        // 插件外壳生效，但用户正在某个具体对话里 → 切入对话屏（返回即回到插件主页）
        if (chatActive && builtinHome != null) {
          return builtinHome(context);
        }

        final homeId = activeShell.homePageId ?? 'chat';
        final requestedId = shellState.activePageId ?? homeId;
        final page = findShellPage(caps, requestedId) ??
            (requestedId != homeId ? findShellPage(caps, homeId) : null);
        final currentPageId = page?.id ?? requestedId;
        final nav = activeShell.nav ?? const ShellNavSpec.none();
        final drawerBuilder = caps.get<WidgetBuilder>(ShellCap.drawer);

        return _PluginShellScaffold(
          shell: activeShell,
          page: page,
          requestedPageId: currentPageId,
          params: shellState.pageParams,
          nav: nav,
          drawerBuilder: drawerBuilder,
          onAction: (actionCtx, action, data) => dispatchShellAction(actionCtx, ref, action, data),
          onSelectNavItem: (actionCtx, item) async {
            if (item.action != null && item.action!.isNotEmpty) {
              await dispatchShellAction(actionCtx, ref, item.action!, item.data);
              return;
            }
            if (item.pageId.isNotEmpty) {
              await dispatchShellAction(actionCtx, ref, ShellAction.openPage, {'pageId': item.pageId, ...?item.data});
            }
          },
          onFallbackHome: () => ref.read(shellControllerProvider.notifier).fallbackToBuiltinHome(),
        );
      },
    );
  }
}

class _PluginShellScaffold extends StatelessWidget {
  const _PluginShellScaffold({
    required this.shell,
    required this.page,
    required this.requestedPageId,
    required this.params,
    required this.nav,
    required this.drawerBuilder,
    required this.onAction,
    required this.onSelectNavItem,
    required this.onFallbackHome,
  });

  final AppShellSpec shell;
  final ShellPage? page;
  final String requestedPageId;
  final Map<String, Object?> params;
  final ShellNavSpec nav;
  final WidgetBuilder? drawerBuilder;
  final Future<bool> Function(BuildContext actionCtx, String action, Object? data) onAction;
  final Future<void> Function(BuildContext actionCtx, ShellNavItem item) onSelectNavItem;
  final VoidCallback onFallbackHome;

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final safeBottom = max(MediaQuery.viewPaddingOf(context).bottom, 12.0);
    final isHome = requestedPageId == (shell.homePageId ?? requestedPageId);

    Widget buildBody(BuildContext bodyCtx) {
      if (page == null) {
        return PluginPageErrorView(
          pluginName: shell.owner,
          pluginId: shell.owner,
          error: '找不到已注册的页面「$requestedPageId」',
          onGoBuiltinHome: onFallbackHome,
        );
      }
      try {
        return page!.build(
          bodyCtx,
          ShellPageContext(
            pageId: page!.id,
            params: params,
            onAction: (action, data) => onAction(bodyCtx, action, data),
            onFallbackHome: onFallbackHome,
          ),
        );
      } catch (e) {
        return PluginPageErrorView(
          pluginName: page!.pluginName ?? page!.owner,
          pluginId: page!.owner,
          error: '$e',
          onGoBuiltinHome: onFallbackHome,
        );
      }
    }

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: (t.dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark).copyWith(
        statusBarColor: Colors.transparent,
        systemNavigationBarColor: Colors.transparent,
        systemNavigationBarContrastEnforced: false,
      ),
      child: PopScope(
        canPop: isHome,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && !isHome) {
            unawaited(onAction(context, ShellAction.shellHome, null));
          }
        },
        child: Scaffold(
          backgroundColor: t.bg,
          drawer: drawerBuilder?.call(context),
          drawerScrimColor: Tok.black.withValues(alpha: .18),
          body: Builder(
            builder: (scaffoldCtx) => Stack(
              fit: StackFit.expand,
              children: [
                Positioned.fill(child: buildBody(scaffoldCtx)),
                if (nav.type == ShellNavType.capsule && nav.items.isNotEmpty)
                  Positioned(
                    left: 16,
                    right: 16,
                    bottom: safeBottom + 4,
                    child: Center(
                      child: ShellNavBar(
                        items: nav.items,
                        activeId: requestedPageId,
                        showDrawerButton: nav.showDrawerButton && drawerBuilder != null,
                        drawerIcon: nav.drawerIcon,
                        onDrawerTap: () => Scaffold.maybeOf(scaffoldCtx)?.openDrawer(),
                        onSelect: (item) => unawaited(onSelectNavItem(scaffoldCtx, item)),
                      ),
                    ),
                  ),
                const Positioned.fill(
                  child: SlotHost(slot: SlotId.overlay, stack: true),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 浮动玻璃胶囊导航栏（外壳与 UiNode `navBar` 共用）。
class ShellNavBar extends StatelessWidget {
  const ShellNavBar({
    super.key,
    required this.items,
    required this.activeId,
    required this.onSelect,
    this.showDrawerButton = false,
    this.drawerIcon,
    this.onDrawerTap,
    this.baseDir,
    this.variant = 'capsule',
  });

  final List<ShellNavItem> items;
  final String? activeId;
  final void Function(ShellNavItem item) onSelect;
  final bool showDrawerButton;
  final String? drawerIcon;
  final VoidCallback? onDrawerTap;
  final String? baseDir;
  final String variant;

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final glassFill = t.dark
        ? Tok.black.withValues(alpha: .42)
        : Tok.white.withValues(alpha: .54);
    final rimColor = t.dark
        ? Tok.white.withValues(alpha: .16)
        : Tok.white.withValues(alpha: .72);
    final activePillFill = t.dark
        ? Tok.white.withValues(alpha: .14)
        : Tok.white.withValues(alpha: .65);

    Widget wrapGlass(Widget child, {double radius = 999}) => FinishBox(
      radius: radius,
      finish: Finish.glass,
      control: FinishControl.header,
      child: Container(
        decoration: BoxDecoration(
          color: glassFill,
          borderRadius: BorderRadius.circular(radius),
          border: Border.all(color: rimColor, width: .8),
        ),
        child: child,
      ),
    );

    final row = Row(
      mainAxisSize: variant == 'bar' ? MainAxisSize.max : MainAxisSize.min,
      mainAxisAlignment: variant == 'bar' ? MainAxisAlignment.spaceEvenly : MainAxisAlignment.center,
      children: [
        for (final item in items)
          variant == 'bar' ? Flexible(child: _navItem(context, item, t, activePillFill)) : _navItem(context, item, t, activePillFill),
      ],
    );

    final capsule = wrapGlass(
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
        child: variant == 'bar'
            ? row
            : SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: row,
              ),
      ),
    );

    if (!showDrawerButton) return capsule;

    final drawerBtn = Semantics(
      button: true,
      label: '打开对话列表',
      child: Pressable(
        onTap: onDrawerTap,
        child: wrapGlass(
          SizedBox(
            width: 48,
            height: 48,
            child: Center(
              child: AppIcon(
                drawerIcon ?? 'drag',
                fallback: Icons.drag_handle_rounded,
                baseDir: baseDir,
                size: 20,
                color: t.label,
              ),
            ),
          ),
        ),
      ),
    );

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        drawerBtn,
        const SizedBox(width: 12),
        Flexible(child: capsule),
      ],
    );
  }

  Widget _navItem(BuildContext context, ShellNavItem item, Tok t, Color activePillFill) {
    final active = item.pageId == activeId;
    final fg = active ? t.label : t.label2;
    return Semantics(
      button: true,
      selected: active,
      label: item.label,
      child: Pressable(
        onTap: () => onSelect(item),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: BoxDecoration(
            color: active ? activePillFill : Colors.transparent,
            borderRadius: BorderRadius.circular(999),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (item.icon != null) ...[
                AppIcon(
                  item.icon!,
                  baseDir: baseDir,
                  size: 18,
                  color: fg,
                ),
                const SizedBox(width: 6),
              ],
              Text(
                item.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                  color: fg,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 插件页面渲染失败时的错误展示与回退卡片（硬要求：显示错误原文和插件名，并能回到内置主页）。
class PluginPageErrorView extends StatelessWidget {
  const PluginPageErrorView({
    super.key,
    required this.pluginName,
    required this.pluginId,
    required this.error,
    required this.onGoBuiltinHome,
    this.onRetry,
  });

  final String pluginName;
  final String pluginId;
  final String error;
  final VoidCallback onGoBuiltinHome;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    return SafeArea(
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: t.card,
                borderRadius: BorderRadius.circular(t.cardCorner),
                border: Border.all(color: t.sep, width: .5),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Icon(Icons.error_outline_rounded, size: 22, color: t.seal),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '插件页面渲染失败',
                          style: TextStyle(fontSize: Tok.groupSize, fontWeight: FontWeight.w600, color: t.label),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '插件：$pluginName（$pluginId）',
                    style: TextStyle(fontSize: Tok.captionSize, color: t.label2),
                  ),
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: t.fill2,
                      borderRadius: BorderRadius.circular(t.controlCorner),
                    ),
                    child: SelectableText(
                      error,
                      style: TextStyle(fontFamily: 'monospace', fontSize: Tok.captionSize, color: t.label, height: 1.45),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      if (onRetry != null) ...[
                        Expanded(child: SecondaryButton(label: '重试', onTap: onRetry)),
                        const SizedBox(width: 10),
                      ],
                      Expanded(child: PrimaryButton(label: '回到内置主页', onTap: onGoBuiltinHome)),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _NoShellFallback extends StatelessWidget {
  const _NoShellFallback({required this.onRestoreBuiltin, required this.onOpenSettings});

  final Future<void> Function() onRestoreBuiltin;
  final Future<bool> Function() onOpenSettings;

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    return Scaffold(
      backgroundColor: t.bg,
      body: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 380),
              child: Container(
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  color: t.card,
                  borderRadius: BorderRadius.circular(t.cardCorner),
                  border: Border.all(color: t.sep, width: .5),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      '当前没有启用应用外壳',
                      style: TextStyle(fontSize: Tok.groupSize, fontWeight: FontWeight.w600, color: t.label),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      '内置外壳已关闭，且没有其他外壳插件接管。你可以恢复默认外壳或打开设置管理插件。',
                      style: TextStyle(fontSize: Tok.captionSize, color: t.label2, height: 1.5),
                    ),
                    const SizedBox(height: 16),
                    PrimaryButton(label: '恢复默认外壳', onTap: () => unawaited(onRestoreBuiltin())),
                    const SizedBox(height: 8),
                    SecondaryButton(label: '打开设置', onTap: () => unawaited(onOpenSettings())),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
