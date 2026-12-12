import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../characters/library_sheet.dart';
import '../../chat/chat_controller.dart';
import '../../chat/chat_drawer.dart';
import '../../chat/chat_screen.dart';
import '../../core/settings.dart';
import '../../core/tokens.dart';
import '../../core/widgets.dart';
import '../../data/characters.dart';
import '../../data/chat_store.dart';
import '../../data/models.dart';
import '../../image/image_studio.dart';
import '../../memory/ui/memory_center_sheet.dart';
import '../../settings/settings_sheet.dart';
import '../api.dart';
import '../shell.dart';

class _ShellBuiltinPlugin implements KernelPlugin {
  const _ShellBuiltinPlugin(this.id, this.name, this.description, this._apply);
  @override
  final String id;
  @override
  final String name;
  @override
  final String description;
  final void Function(Kernel k) _apply;
  @override
  void apply(Kernel k) => _apply(k);
}

/// 内置页面与宿主动作插件：把对话、角色库、图片、记忆、设置注册为可组合的页面积木。
/// 与 `builtin.shell` 分离：关掉默认外壳后，插件外壳仍可调用内置页面与动作。
KernelPlugin builtinPagesPlugin(Ref ref) => _ShellBuiltinPlugin(
  'builtin.pages',
  '内置页面',
  '提供对话、角色库、画图工作台、记忆与设置页面及标准跳转动作',
  (k) {
    k.caps.provide<WidgetBuilder>(ShellCap.drawer, (_) => const ChatDrawer(), owner: k.owner, priority: -100);
    k.caps.provide<WidgetBuilder>(ShellCap.builtinHome, (_) => const ChatScreen(), owner: k.owner, priority: -100);
    k.caps.provide<ShellActionHandler>(ShellCap.actions, _BuiltinShellActions(ref, k), owner: k.owner, priority: -100);

    void addPage(String id, String title, String icon, int order, Widget Function(BuildContext, ShellPageContext) build) {
      k.caps.contribute<ShellPage>(
        ShellCap.pages,
        ShellPage(id: id, owner: k.owner, title: title, icon: icon, order: order, pluginName: '内置页面', build: build),
        owner: k.owner,
        order: order,
      );
    }

    addPage('chat', '对话', 'chat', 10, (_, _) => const ChatScreen());
    addPage('characters', '角色', 'stories', 20, (_, _) => const CharacterLibraryPage());
    addPage('images', '图片', 'image', 30, (_, _) => const ImageStudioScreen());
    addPage('memory', '记忆', 'bookmark', 40, (context, ctx) => _ActionTriggerPage(
      title: '记忆中心',
      subtitle: '查看和管理角色与全局记忆',
      buttonLabel: '打开记忆中心',
      onOpen: () => openMemoryCenterSheet(
        context,
        tab: ctx.params['tab'] as String?,
        scope: ctx.params['scope'] as String?,
      ),
    ));
    addPage('settings', '设置', 'settings', 50, (context, _) => _ActionTriggerPage(
      title: '设置',
      subtitle: '模型、外观、记忆与插件设置',
      buttonLabel: '打开设置',
      onOpen: () => showSettings(context),
    ));
  },
);

/// 内置默认外壳插件：优先级 -100；插件提供 `app.shell` 或关闭本插件后自动让位。
KernelPlugin builtinShellPlugin(Ref ref) => _ShellBuiltinPlugin(
  'builtin.shell',
  '默认外壳',
  '默认主页、对话界面与左侧抽屉导航；关闭后可由第三方外壳插件接管',
  (k) {
    k.caps.provide<AppShellSpec>(
      ShellCap.shell,
      AppShellSpec(
        owner: k.owner,
        homePageId: 'chat',
        nav: const ShellNavSpec.drawer(),
        isBuiltinDefault: true,
        buildShell: (_) => const ChatScreen(),
      ),
      owner: k.owner,
      priority: -100,
    );
  },
);

class _BuiltinShellActions implements ShellActionHandler {
  _BuiltinShellActions(this.ref, this.kernel);
  final Ref ref;
  final Kernel kernel;

  @override
  Future<bool> handle(BuildContext context, String action, Map<String, Object?> data) async {
    final ctl = ref.read(shellControllerProvider.notifier);

    switch (action) {
      case ShellAction.openPage:
        final pageId = '${data['pageId'] ?? data['id'] ?? ''}'.trim();
        if (pageId.isEmpty) return false;
        final resolved = findShellPage(kernel.caps, pageId);
        // 内置记忆/设置页若未被第三方页面覆盖，直接以原 Sheet 打开，手感一致
        if (pageId == 'settings' && (resolved == null || resolved.builtin)) {
          if (context.mounted) await showSettings(context);
          return true;
        }
        if (pageId == 'memory' && (resolved == null || resolved.builtin)) {
          if (context.mounted) {
            await openMemoryCenterSheet(
              context,
              tab: data['tab'] as String?,
              scope: data['scope'] as String?,
            );
          }
          return true;
        }
        // 切到普通页时先离开当前对话，避免被 chatActive 遮住
        if (pageId != 'chat' && ref.read(currentChatProvider) != null) {
          ref.read(currentChatProvider.notifier).open(null);
        }
        ctl.openPage(pageId, params: data);
        return true;

      case ShellAction.openChat:
        ctl.clearFallback();
        final chatId = data['chatId'] is String ? (data['chatId'] as String).trim() : '';
        if (chatId.isNotEmpty && ref.read(chatsProvider.notifier).byId(chatId) != null) {
          ref.read(currentChatProvider.notifier).open(chatId);
          return true;
        }
        final characterId = data['characterId'] is String ? (data['characterId'] as String).trim() : '';
        if (characterId.isNotEmpty) {
          final character = ref.read(bookProvider.notifier).char(characterId);
          if (character != null) {
            if (character.kind == 'companion') {
              ref.read(genProvider.notifier).openCompanion();
            } else {
              ref.read(genProvider.notifier).openRp(character);
            }
            return true;
          }
        }
        final chats = ref.read(chatsProvider);
        if (chats.isNotEmpty) {
          ref.read(currentChatProvider.notifier).open(chats.first.id);
          return true;
        }
        return _createAndOpenChat(mode: 'ask');

      case ShellAction.chatNew:
        ctl.clearFallback();
        final characterId = data['characterId'] is String ? (data['characterId'] as String).trim() : '';
        final mode = data['mode'] is String ? (data['mode'] as String).trim() : 'ask';
        if (characterId.isNotEmpty) {
          final character = ref.read(bookProvider.notifier).char(characterId);
          if (character != null) {
            if (character.kind == 'companion') {
              ref.read(genProvider.notifier).openCompanion();
            } else {
              ref.read(genProvider.notifier).startRp(character);
            }
            return true;
          }
        }
        if (mode == 'companion') {
          ref.read(genProvider.notifier).openCompanion();
          return true;
        }
        return _createAndOpenChat(mode: mode == 'rp' ? 'rp' : 'ask');

      case ShellAction.openMemory:
        if (!context.mounted) return false;
        await openMemoryCenterSheet(
          context,
          tab: data['tab'] as String?,
          scope: data['scope'] as String?,
        );
        return true;

      case ShellAction.openSettings:
        if (!context.mounted) return false;
        await showSettings(context);
        return true;

      case ShellAction.openDrawer:
        final scaffold = Scaffold.maybeOf(context);
        if (scaffold != null && scaffold.hasDrawer) {
          scaffold.openDrawer();
          return true;
        }
        return false;

      case ShellAction.shellHome:
      case ShellAction.shellBack:
        if (ref.read(currentChatProvider) != null) {
          ref.read(currentChatProvider.notifier).open(null);
        }
        ctl.goHome();
        return true;
    }
    return false;
  }

  bool _createAndOpenChat({required String mode}) {
    final s = ref.read(settingsProvider);
    final chat = Chat(
      id: newId(),
      mode: mode,
      model: s.model,
      think: mode == 'ask' ? s.think : ThinkLevel.off,
    );
    ref.read(chatsProvider.notifier).add(chat);
    ref.read(currentChatProvider.notifier).open(chat.id);
    return true;
  }
}

class _ActionTriggerPage extends StatelessWidget {
  const _ActionTriggerPage({
    required this.title,
    required this.subtitle,
    required this.buttonLabel,
    required this.onOpen,
  });

  final String title;
  final String subtitle;
  final String buttonLabel;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    return SafeArea(
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(title, style: TextStyle(fontSize: Tok.titleSize, fontWeight: FontWeight.w600, color: t.label)),
              const SizedBox(height: 8),
              Text(subtitle, style: TextStyle(fontSize: Tok.captionSize, color: t.label2)),
              const SizedBox(height: 20),
              PrimaryButton(label: buttonLabel, onTap: onOpen),
            ],
          ),
        ),
      ),
    );
  }
}
