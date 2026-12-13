import 'dart:async';
import 'dart:math';

import 'package:flutter/rendering.dart' show RenderSliverList, ScrollDirection;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../agent/action_log.dart';
import '../agent/action_view.dart';
import '../agent/chat_key_import.dart';
import '../auth/auth_store.dart';
import '../characters/avatar.dart';
import '../characters/library_sheet.dart';
import '../core/appearance.dart';
import '../core/config.dart';
import '../core/edge.dart';
import '../core/page_backdrop.dart';
import '../core/logo.dart';
import '../core/settings.dart';
import '../core/sheet.dart';
import '../core/surface.dart';
import '../core/tokens.dart';
import '../core/widgets.dart';
import '../data/characters.dart';
import '../data/chat_store.dart';
import '../data/models.dart';
import '../kernel/builtin/memory_pipeline.dart' show memoryDegradationProvider;
import '../kernel/api.dart';
import '../kernel/icons.dart';
import '../kernel/kernel.dart';
import '../kernel/slots.dart';
import '../llm/model_catalog.dart';
import '../llm/providers.dart';
import '../pets/pet_layer.dart';
import '../pets/pet_pack.dart';
import '../settings/promo_sheet.dart';
import '../settings/settings_sheet.dart';
import '../update/app_update.dart';
import '../update/update_sheet.dart';
import 'chat_controller.dart';
import 'chat_drawer.dart';
import 'composer.dart';
import 'jump.dart';
import 'message_rail.dart';
import 'message_view.dart';
import 'model_popover.dart';
import 'slogans.dart';

/// 本次打开 App 的诗句（每次启动换一句）。
final sloganProvider = Provider<int>((ref) {
  final i = pickSlogan(ref.read(settingsProvider).lastSlogan);
  Future.microtask(() => ref.read(settingsProvider.notifier).update((s) => s.copyWith(lastSlogan: i)));
  return i;
});

bool _checkedUpdateOnStartup = false;

class ChatScreen extends ConsumerStatefulWidget {
  const ChatScreen({super.key});

  @override
  ConsumerState<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends ConsumerState<ChatScreen> {
  final _composer = GlobalKey<ComposerState>();
  final _bannerHeight = ValueNotifier<double>(0);
  /// 底部那一块（模式胶囊 + 输入框）的高度：主页内容只排在它上面，键盘弹起时不被盖住。
  final _bottomHeight = ValueNotifier<double>(0);
  /// 顶栏的高度（含状态栏）：主页内容也不钻到它下面。
  final _topHeight = ValueNotifier<double>(0);
  Timer? _promoTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(authProvider.notifier).refresh();
      unawaited(ref.read(actionLogProvider.notifier).recover().catchError((_) {}));
      unawaited(_checkStartupUpdate());
    });
  }

  Future<void> _checkStartupUpdate() async {
    if (_checkedUpdateOnStartup) return;
    _checkedUpdateOnStartup = true;
    final result = await checkUpdate();
    // 启动检查不打扰用户，但「为什么没查到」不能丢：全部原因进 debug 日志。
    if (result is UpdateCheckFailed) {
      debugPrint('[update] 启动检查更新没查到：\n${result.detail}');
    }
    if (!mounted) return;
    switch (result) {
      case UpdateAvailable(:final info):
        // 有新版就弹，冷启动（从后台划掉再进）每次都会弹；只有勾了「本版本不再提示」的那一版不弹
        if (!isUpdateSkipped(ref.read(prefsProvider), info)) await showUpdateSheet(context, info);
        return;
      case UpToDate():
        break;
      case UpdateCheckFailed():
        break;
    }
    if (!ref.read(settingsProvider).promoSeen && !DateTime.now().isAfter(kPromoEnd)) {
      _promoTimer = Timer(const Duration(milliseconds: 900), () => maybeShowPromo(context, ref));
    }
  }

  @override
  void dispose() {
    _promoTimer?.cancel();
    _bannerHeight.dispose();
    _bottomHeight.dispose();
    _topHeight.dispose();
    super.dispose();
  }

  void _withdraw(Chat chat, Msg message) {
    if (ref.read(currentChatProvider) != chat.id) return;
    final composer = _composer.currentState;
    if (composer == null) return;
    final gen = ref.read(genProvider.notifier);
    final removed = gen.withdraw(chat, message);
    if (removed == null) return;
    final restoreDraft = composer.editWithdrawn(message);
    showToast(
      context,
      '已撤回，可以重新编辑',
      action: '撤销',
      onAction: () {
        if (!mounted || !gen.restoreWithdrawn(chat, removed)) return;
        if (ref.read(currentChatProvider) == chat.id) restoreDraft();
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final log = ref.read(actionLogProvider.notifier);
    ref.listen(actionNoticeProvider, (_, receipt) {
      if (receipt == null) return;
      final characterId = receipt.fence == 'character' && receipt.op == 'create'
          ? receipt.changes.where((change) => change.domain == 'character').firstOrNull?.id
          : null;
      showToast(
        context,
        receipt.description,
        action: '撤销',
        onAction: () => undoAgentAction(context, log, receipt.id),
        secondaryAction: characterId == null ? null : '去演故事',
        onSecondaryAction: characterId == null
            ? null
            : () {
                final character = ref.read(bookProvider.notifier).char(characterId);
                if (character != null) ref.read(genProvider.notifier).startRp(character);
              },
      );
    });
    ref.listen(keyImportNoticeProvider, (_, notice) {
      if (notice == null) return;
      final id = notice.profileId;
      final undo = notice.undoId;
      showToast(
        context,
        notice.text,
        action: undo == null ? null : '撤销',
        onAction: undo == null ? null : () => undoAgentAction(context, log, undo),
        secondaryAction: id == null ? null : '切换',
        onSecondaryAction: id == null
            ? null
            : () async {
                try {
                  await ref.read(keyProfilesProvider.notifier).use(id);
                  if (mounted) await ref.read(endpointProvider.notifier).setModelSource(ModelSourceKind.official);
                } catch (_) {
                  if (context.mounted) showToast(context, '没切换成功，再试一次');
                }
              },
      );
    });
    ref.listen(keyRotationProvider, (_, rotation) {
      if (rotation != null) showToast(context, '第 ${rotation.from} 把暂时用不了，已换第 ${rotation.to} 把');
    });
    ref.watch(chatsProvider);
    final chat = ref.read(chatsProvider.notifier).byId(ref.watch(currentChatProvider));
    final attempts = chat == null ? null : ref.watch(memoryDegradationProvider(chat.id));
    final settings = ref.watch(settingsProvider);
    final composerTop = ref.watch(composerTopProvider);
    final mq = MediaQuery.of(context);
    final kbOpen = mq.viewInsets.bottom > 0;
    final safeBottom = kbOpen ? 8.0 : max(mq.viewPadding.bottom, 12.0);
    var petOverlap = 0.0;
    if (chat != null && !kbOpen && settings.petOn && settings.petPerch && !ref.watch(petHiddenProvider)) {
      ref.watch(bookProvider);
      final character = chat.mode == 'ask' ? null : ref.read(bookProvider.notifier).char(chat.characterId);
      final id = resolvePetId(character?.pet ?? settings.petId);
      petOverlap = PetLayer.perchedHeight(isSisiId(id) ? null : ref.watch(petPackProvider(id)).value, settings.petSize);
    }

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: (t.dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark).copyWith(
        statusBarColor: Colors.transparent,
        systemNavigationBarColor: Colors.transparent,
        systemNavigationBarContrastEnforced: false,
      ),
      child: PopScope(
        canPop: chat == null,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) ref.read(currentChatProvider.notifier).open(null);
        },
        child: Scaffold(
          backgroundColor: t.bg,
          drawer: const ChatDrawer(),
          drawerScrimColor: Tok.black.withValues(alpha: .18),
          body: LayoutBuilder(
            builder: (context, c) {
              return Stack(
                children: [
                  Positioned.fill(child: PageBackdrop(tokens: t)),
                  Positioned.fill(
                    child: AnimatedSwitcher(
                      duration: settings.motion ? const Duration(milliseconds: 280) : Duration.zero,
                      child: chat == null
                          ? ValueListenableBuilder<double>(
                              key: const ValueKey('home'),
                              valueListenable: _bottomHeight,
                              builder: (context, bottomH, _) => ValueListenableBuilder<double>(
                                valueListenable: _topHeight,
                                builder: (context, topH, _) => _HomeHero(top: topH, bottom: bottomH + safeBottom),
                              ),
                            )
                          : ValueListenableBuilder<double?>(
                              key: ValueKey(chat.id),
                              valueListenable: composerTop,
                              builder: (context, edge, _) => ValueListenableBuilder<double>(
                                valueListenable: _bannerHeight,
                                builder: (context, bannerH, _) => _MessageList(
                                  chat: chat,
                                  extraTopPad: bannerH,
                                  viewportHeight: c.maxHeight,
                                  bottomPad: max(120 + safeBottom, c.maxHeight - (edge ?? c.maxHeight) + petOverlap + 8),
                                  onWithdraw: (message) => _withdraw(chat, message),
                                ),
                              ),
                            ),
                    ),
                  ),
                  Positioned(
                    left: 0,
                    right: 0,
                    top: 0,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        HeightReporter(notifier: _topHeight, child: const _TopBar()),
                        if (chat != null)
                          HeightReporter(
                            notifier: _bannerHeight,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (attempts != null && (attempts < 3 ||
                                    !ref.read(kernelProvider).isEnabled('builtin.memory.ui')))
                                  Padding(
                                    padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
                                    child: SheetListRow(
                                      icon: Icons.info_outline_rounded,
                                      title: '前面的内容还没整理好',
                                      value: '重试',
                                      onTap: () => ref.read(kernelProvider).events.emit(
                                        Ev.uiAction, {'action': 'memory.retry', 'chatId': chat.id}),
                                    ),
                                  ),
                                SlotHost(
                                  slot: SlotId.chatBanner,
                                  ctx: {'chatId': chat.id},
                                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
                                  spacing: 8,
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                  Positioned(
                    left: 20,
                    right: 20,
                    bottom: safeBottom,
                    child: HeightReporter(
                      notifier: _bottomHeight,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          AnimatedSwitcher(
                            duration: settings.motion ? const Duration(milliseconds: 220) : Duration.zero,
                            transitionBuilder: (c, a) => FadeTransition(
                              opacity: a,
                              child: SizeTransition(sizeFactor: a, alignment: Alignment.bottomCenter, child: c),
                            ),
                            child: chat == null ? const _ModeChips() : const SizedBox(width: double.infinity),
                          ),
                          EdgeReporter(
                            notifier: composerTop,
                            child: Composer(
                              key: _composer,
                              hint: switch (chat?.mode) {
                                'companion' => '说点什么…',
                                'rp' => '接着演…',
                                _ => '问点什么',
                              },
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  // 宠物在输入框上面一层：趴在输入框上沿时，身子「藏」到框后面是靠裁切做的
                  Positioned.fill(
                    child: PetLayer(topLimit: mq.padding.top + 70, bottomLimit: 110 + safeBottom),
                  ),
                  const Positioned.fill(
                    child: SlotHost(slot: SlotId.overlay, stack: true),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

/// 顶栏：左边菜单，中间模型选择。浮在内容上方，下面的字渐隐进去。
class _TopBar extends ConsumerWidget {
  const _TopBar();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Tok.of(context);
    ref.watch(chatsProvider);
    final chat = ref.read(chatsProvider.notifier).byId(ref.watch(currentChatProvider));
    final settings = ref.watch(settingsProvider);
    final source = ref.watch(modelSourceProvider);
    final gen = ref.watch(genProvider);
    final model = describeModel(resolveModel(chat?.model ?? settings.model, ref.watch(modelListProvider).value));
    final platformSearch = ref.watch(canSearchWebProvider);
    final canSearch = platformSearch && supportsWebSearch(model.id);
    final searchHint = !platformSearch
        ? '当前平台暂时不支持联网搜索'
        : !canSearch
        ? '联网要用 Flash 模型'
        : settings.webSearch
        ? '关闭联网搜索'
        : '打开联网搜索';
    final ch = chat == null || chat.mode == 'ask' ? null : ref.watch(bookProvider.notifier).char(chat.characterId);
    ref.watch(bookProvider);

    String sub;
    if (gen.busy && gen.chatId == chat?.id && chat != null) {
      sub = switch (gen.phase) {
        GenPhase.thinking => '正在思考…',
        GenPhase.typing => '正在输入…',
        _ => '正在连接…',
      };
    } else {
      final th = chat?.think ?? settings.think;
      final thinkText = th == ThinkLevel.off ? '不思考' : '思考 · ${th.title}';
      sub = chat == null
          ? (source.isDemo ? '演示模式' : thinkText)
          : ch != null
          ? '${model.name} · $thinkText'
          : (chat.title.isEmpty ? '新对话' : chat.title);
    }

    final plain = t.finish == Finish.plain;
    // 顶栏小按钮的外壳：没样式时是圆形玻璃；插件给了样式就按样式画（形状、底色、描边），
    // 不再在外面固定套一层圆玻璃。
    Widget capsule(Widget child, {double radius = Tok.chipRadius, String component = StyleComponent.iconButton}) =>
        StyleBuilder(
          component: component,
          builder: (context, style) {
            if (style == null) return FinishBox(radius: radius, control: FinishControl.header, child: child);
            final shape = style.radius ?? BorderRadius.circular(radius);
            final box = Container(
              decoration: BoxDecoration(
                color: style.bg,
                image: style.image,
                borderRadius: shape,
                border: style.hasBorder ? style.border : null,
                boxShadow: style.hasShadow ? style.shadow : null,
              ),
              child: child,
            );
            return applyComponentBlur(child: box, blur: style.blur, borderRadius: shape);
          },
        );
    Widget searchButton({bool expanded = false}) => Tooltip(
      message: searchHint,
      child: Semantics(
        button: true,
        toggled: settings.webSearch,
        child: Pressable(
          onTap: platformSearch
              ? () {
                  final notifier = ref.read(settingsProvider.notifier);
                  final enabled = !ref.read(settingsProvider).webSearch;
                  if (enabled && !canSearch) {
                    showToast(context, searchHint);
                    return;
                  }
                  notifier.setWebSearch(enabled);
                  showToast(context, enabled ? '已打开联网搜索' : '已关闭联网搜索');
                }
              : null,
          child: SizedBox(
            width: expanded ? 44 : 30,
            height: expanded ? 44 : 26,
            child: Center(
              child: AppIcon(
                AppIconKey.chatWeb,
                fallback: Icons.language_rounded,
                size: Tok.smallIconSize,
                color: platformSearch && settings.webSearch ? t.accent : t.label3,
              ),
            ),
          ),
        ),
      ),
    );
    final pillKey = GlobalKey();
    final bar = SafeArea(
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 20, 0),
        child: Row(
          children: [
            Builder(
              // 插件给了 iconButton 样式时，按钮自己画底；外面那层固定圆形的玻璃不能再套，
              // 否则直角按钮背后会透出一圈圆影。
              builder: (ctx) => StyleBuilder(
                component: StyleComponent.iconButton,
                builder: (context, style) {
                  final button = CircleBtn(
                    icon: Icons.notes_rounded,
                    iconKey: AppIconKey.navMenu,
                    size: 44,
                    tooltip: '对话列表',
                    onTap: () => Scaffold.of(ctx).openDrawer(),
                  );
                  return style == null ? capsule(button) : button;
                },
              ),
            ),
            if (!plain) const SizedBox(width: 8),
            Expanded(
              child: Align(
                alignment: Alignment.centerLeft,
                child: ModelPill(
                  key: pillKey,
                  title: ch?.name ?? model.name.replaceFirst('DeepSeek-', ''),
                  subtitle: sub,
                  leading: ch == null ? null : CharAvatar(ch: ch, size: 34),
                  trailing: plain && platformSearch ? searchButton() : null,
                  onTap: () {
                    final box = pillKey.currentContext!.findRenderObject() as RenderBox;
                    final r = box.localToGlobal(Offset.zero) & box.size;
                    showModelPopover(context, r);
                  },
                ),
              ),
            ),
            // 原生联网只在 DeepSeek 官方钥匙下出现；其余线路由插件的开关顶上
            if (!plain && platformSearch) ...[const SizedBox(width: 8), capsule(searchButton(expanded: true))],
            SlotHost(
              slot: SlotId.chatHeaderActions,
              ctx: {'chatId': chat?.id, 'mode': chat?.mode ?? 'ask'},
              axis: Axis.horizontal,
              iconButtons: true,
              spacing: plain ? 4 : 8,
              padding: const EdgeInsets.only(left: 8),
              itemBuilder: plain ? null : (_, child) => capsule(child),
            ),
            if (source.isDemo && chat == null) ...[
              if (!plain) const SizedBox(width: 8),
              capsule(
                component: StyleComponent.chip,
                Pressable(
                  onTap: () => showSettings(context),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: Tok.chipInset, vertical: 8),
                    decoration: BoxDecoration(
                      color: plain ? t.fill2 : null,
                      borderRadius: BorderRadius.circular(Tok.textChipRadius),
                      border: finishBorder(t),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 6,
                          height: 6,
                          decoration: BoxDecoration(color: t.seal, shape: BoxShape.circle),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          '填钥匙',
                          style: TextStyle(fontSize: Tok.captionSize, color: t.label2),
                        ),
                      ],
                    ),
                  ),
                ),
                radius: Tok.textChipRadius,
              ),
            ],
            // 右边不放按钮（默认极简）：新对话在侧边栏里；右侧留出和左边菜单等宽的空，标题不会贴边
            const SizedBox(width: 8),
          ],
        ),
      ),
    );
    // 顶栏默认透明，不画线、不做毛玻璃板（模糊的下沿在真机上是一道硬边）。
    // 消息滚上来时在顶栏下方渐渐隐去，这就是「羽化」（见 _MessageList 的 ShaderMask）。
    return StyleBuilder(
      component: StyleComponent.topbar,
      builder: (context, style) {
        if (style == null) return bar;
        Widget styled = bar;
        if (style.padding case final pad?) styled = Padding(padding: pad, child: styled);
        if (style.fg case final fg?) styled = IconTheme.merge(data: IconThemeData(color: fg), child: styled);
        if (style.textStyle case final ts?) styled = DefaultTextStyle.merge(style: ts, child: styled);
        if (style.bg != null || style.hasBorder || style.radius != null || style.hasShadow) {
          styled = DecoratedBox(
            decoration: BoxDecoration(
              color: style.bg,
              borderRadius: style.radius,
              border: style.hasBorder ? style.border : null,
              boxShadow: style.hasShadow ? style.shadow : null,
            ),
            child: styled,
          );
        }
        return applyComponentBlur(child: styled, blur: style.blur, borderRadius: style.radius);
      },
    );
  }
}

/// 首页：图标 + 一句诗。
/// 主页内容的位置：放得下时和以前一样（整屏高度里 Alignment(0, -.22) 的位置），
/// 放不下时往上推，绝不压到底部的胶囊和输入框；再放不下就在这块区域里滚动。
class _HeroLayout extends SingleChildLayoutDelegate {
  const _HeroLayout(this.top, this.bottom);
  final double top, bottom;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) => constraints.loosen();

  @override
  Offset getPositionForChild(Size size, Size child) {
    final full = top + size.height + bottom;
    final y = ((full - child.height) * .39 - top).clamp(0.0, max(0.0, size.height - child.height)).toDouble();
    return Offset((size.width - child.width) / 2, y);
  }

  @override
  bool shouldRelayout(_HeroLayout old) => old.top != top || old.bottom != bottom;
}

class _HomeHero extends ConsumerWidget {
  const _HomeHero({required this.top, required this.bottom});

  /// 顶栏和底部（胶囊 + 输入框）各占掉的高度。
  final double top, bottom;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Tok.of(context);
    final (line, author) = slogans[ref.watch(sloganProvider)];
    final parts = line.split('，');
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: t.motion ? const Duration(milliseconds: 900) : Duration.zero,
      curve: Curves.easeOutCubic,
      builder: (_, v, child) => Opacity(
        opacity: v,
        child: Transform.translate(offset: Offset(0, 10 * (1 - v)), child: child),
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Padding(
            padding: EdgeInsets.only(top: top, bottom: bottom),
            child: CustomSingleChildLayout(
              delegate: _HeroLayout(top, bottom),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const AppLogo(size: 62),
                    const SizedBox(height: 24),
                    for (final p in parts)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: Text(
                          p,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontFamily: serifFamily,
                            fontFamilyFallback: serifFallback,
                            locale: zhLocale,
                            fontSize: Tok.groupSize,
                            letterSpacing: 2,
                            height: 1.55,
                            color: t.pageLabel,
                          ),
                        ),
                      ),
                    if (author.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      Text(
                        '— $author',
                        style: TextStyle(
                          fontFamily: serifFamily,
                          fontFamilyFallback: serifFallback,
                          locale: zhLocale,
                          fontSize: Tok.captionSize,
                          letterSpacing: 1,
                          color: t.pageLabel2Override ?? t.label3,
                        ),
                      ),
                    ],
                    const SlotHost(
                      slot: SlotId.homeCards,
                      padding: EdgeInsets.fromLTRB(20, 20, 20, 0),
                      spacing: 12,
                    ),
                  ],
                ),
              ),
            ),
          ),
          Positioned(
            left: 20,
            right: 20,
            top: MediaQuery.paddingOf(context).top + 76,
            child: const SlotHost(
              slot: SlotId.homeHeader,
              axis: Axis.horizontal,
              wrap: true,
              spacing: 8,
              runSpacing: 8,
            ),
          ),
        ],
      ),
    );
  }
}

/// 首页输入框上方的两个入口：陪我聊、演故事。
class _ModeChips extends ConsumerWidget {
  const _ModeChips();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Tok.of(context);
    Widget chip(String iconKey, IconData icon, String label, VoidCallback onTap) => StyleBuilder(
      component: StyleComponent.chip,
      builder: (context, style) {
        final fg = style?.fg ?? t.label;
        Widget row = Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            AppIcon(iconKey, fallback: icon, size: Tok.smallIconSize, color: style?.fg ?? t.label2),
            const SizedBox(width: 8),
            Text(
              label,
              style: TextStyle(fontSize: Tok.actionSize, color: fg),
            ),
          ],
        );
        if (style?.textStyle case final ts?) row = DefaultTextStyle.merge(style: ts, child: row);
        if (style?.fg case final fg?) row = IconTheme.merge(data: IconThemeData(color: fg), child: row);
        return Pressable(
          onTap: onTap,
          child: FinishBox(
            control: FinishControl.chip,
            radius: style?.radius?.topLeft.x ?? Tok.textChipRadius,
            child: Container(
              padding: style?.padding ?? const EdgeInsets.symmetric(horizontal: Tok.chipInset, vertical: 8),
              decoration: BoxDecoration(
                color: style?.bg ?? (t.finish == Finish.plain ? t.fill2 : null),
                borderRadius: style?.radius ?? BorderRadius.circular(Tok.textChipRadius),
                border: style != null && style.hasBorder ? style.border : finishBorder(t),
                boxShadow: style != null && style.hasShadow ? style.shadow : null,
                image: style?.image,
              ),
              child: row,
            ),
          ),
        );
      },
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        children: [
          chip(AppIconKey.chatCompanion, Icons.chat_bubble_outline_rounded, '陪我聊', () => ref.read(genProvider.notifier).openCompanion()),
          const SizedBox(width: 8),
          chip(AppIconKey.chatStory, Icons.auto_stories_outlined, '演故事', () => showLibrarySheet(context)),
        ],
      ),
    );
  }
}

/// 消息列表：顶部渐隐羽化进顶栏，底部被输入框覆盖。
class _MessageList extends ConsumerStatefulWidget {
  const _MessageList({
    required this.chat,
    required this.bottomPad,
    required this.onWithdraw,
    this.extraTopPad = 0,
    this.viewportHeight,
  });
  final Chat chat;
  final double bottomPad;

  /// 列表所在区域的高度。键盘弹起时 Scaffold 把它变矮，用来算可视区底边挪了多少。
  final double? viewportHeight;
  final double extraTopPad;
  final ValueChanged<Msg> onWithdraw;

  @override
  ConsumerState<_MessageList> createState() => _MessageListState();
}

class _MessageListState extends ConsumerState<_MessageList> {
  final _scroll = ScrollController();
  final _sliver = GlobalKey();
  final _userScrolling = ValueNotifier(false);
  final _railLocation = ValueNotifier<RailLocation>((first: 0, last: -1, center: 0));
  bool _stick = true; // 在底部时跟着新字滚
  bool _revealing = false; // 正在回弹到回复开头，别被「跟到底」抢回去
  bool _frameQueued = false;
  var _messageIndices = <String, int>{};
  var _userIndices = <int>[];
  var _topPad = 0.0;
  String? _railTarget;
  String? _flashId;
  var _flashNumber = 0;
  var _probeDirection = 0;
  var _useAdjacentProbe = false;

  String? get _searchTarget {
    if (ref.read(currentChatProvider) != widget.chat.id) return null;
    final id = ref.read(jumpTargetProvider);
    return _messageIndices.containsKey(id) ? id : null;
  }

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _searchTarget == null) _toBottom(jump: true);
    });
  }

  void _onScroll() {
    if (_railTarget == null && _searchTarget == null && !_revealing) {
      final p = _scroll.position;
      _stick = p.maxScrollExtent - p.pixels < 60;
    }
    _queueFrame();
  }

  @override
  void dispose() {
    _scroll.dispose();
    _userScrolling.dispose();
    _railLocation.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant _MessageList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_stick && oldWidget.bottomPad != widget.bottomPad) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_stick) _toBottom(jump: true);
      });
      return;
    }
    // 不在底部（比如正在从头读一条长回复）：可视区底边挪了多少，交给「跟着上移」插件决定列表怎么挪
    final oldH = oldWidget.viewportHeight, newH = widget.viewportHeight;
    if (oldH == null || newH == null) return;
    final shift = (oldH - oldWidget.bottomPad) - (newH - widget.bottomPad);
    if (shift == 0 || _railTarget != null || _searchTarget != null || _revealing) return;
    final follower = ref.read(kernelProvider).caps.get<ChatViewportFollow>(CapKey.chatViewportFollow);
    if (follower == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final p = _scroll.position;
      final next = follower.follow(pixels: p.pixels, shift: shift);
      if (next != null) _scroll.jumpTo(next.clamp(p.minScrollExtent, p.maxScrollExtent));
    });
  }

  void _delete(Msg m) {
    final g = ref.read(genProvider.notifier);
    final chat = widget.chat;
    final i = g.deleteMsg(chat, m);
    showToast(context, '已删除', action: '撤销', onAction: () => g.restoreMsg(chat, i, m));
  }

  void _toBottom({bool jump = false}) {
    if (!mounted || !_scroll.hasClients || _railTarget != null || _searchTarget != null) return;
    final end = _scroll.position.maxScrollExtent;
    if (jump) {
      _scroll.jumpTo(end);
    } else {
      _scroll.animateTo(end, duration: const Duration(milliseconds: 160), curve: Curves.easeOut);
    }
  }

  void _revealReplyTop() {
    final msgs = widget.chat.messages;
    if (!mounted || !_scroll.hasClients || msgs.isEmpty || msgs.last.role == 'user') return;
    if (_railTarget != null || _searchTarget != null) return;
    final sliver = _sliver.currentContext?.findRenderObject() as RenderSliverList?;
    if (sliver == null) return;
    final index = msgs.length - 1;
    for (var child = sliver.firstChild; child != null; child = sliver.childAfter(child)) {
      if (sliver.indexOf(child) != index) continue;
      final p = _scroll.position;
      // 列表内容从 _topPad 开始排，所以把这条的偏移量滚到 pixels，开头就正好停在顶栏下面。
      final top = sliver.childScrollOffset(child)!;
      if (top >= p.pixels - 4) return; // 开头本来就看得见：短回复不动
      _stick = false;
      _revealing = true;
      _scroll
          .animateTo(
            top.clamp(p.minScrollExtent, p.maxScrollExtent),
            duration: const Duration(milliseconds: 620),
            curve: Curves.easeOutCubic,
          )
          .whenComplete(() => _revealing = false);
      return;
    }
  }

  void _resetProbe() {
    _probeDirection = 0;
    _useAdjacentProbe = false;
  }

  double _messageGap(Msg message) => message.role == 'user' ? 20 : 24;

  void _queueFrame() {
    if (_frameQueued) return;
    _frameQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _frameQueued = false;
      if (mounted) _afterLayout();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _selectRailMessage(String id) {
    _railTarget = id;
    _stick = false;
    _resetProbe();
    _queueFrame();
  }

  void _afterLayout() {
    final sliver = _sliver.currentContext?.findRenderObject() as RenderSliverList?;
    if (!_scroll.hasClients || sliver == null || sliver.firstChild == null) return;
    final position = _scroll.position;
    final search = _searchTarget;
    final targetId = search ?? _railTarget;
    final targetIndex = _messageIndices[targetId];
    if (targetIndex == null) _railTarget = null;
    final visibleTop = position.pixels + _topPad;
    final visibleBottom = position.pixels + position.viewportDimension - widget.bottomPad;
    int? visibleFirst, visibleLast;
    MessageSpan? first, last, target;

    for (var child = sliver.firstChild; child != null; child = sliver.childAfter(child)) {
      final top = sliver.childScrollOffset(child)! + _topPad;
      final span = (index: sliver.indexOf(child), top: top, bottom: top + child.size.height);
      first ??= span;
      last = span;
      if (span.index == targetIndex) target = span;
      final contentBottom = span.bottom - _messageGap(widget.chat.messages[span.index]);
      if (contentBottom > visibleTop && span.top < visibleBottom) {
        visibleFirst ??= span.index;
        visibleLast = span.index;
      }
    }

    if (_userIndices.isNotEmpty && visibleFirst != null) {
      final start = railTickAtOrAfter(_userIndices, visibleFirst);
      final end = railTickAtOrAfter(_userIndices, visibleLast! + 1) - 1;
      _railLocation.value = (
        first: start,
        last: end,
        center: ((start + end + 1) ~/ 2).clamp(0, _userIndices.length - 1),
      );
    }
    if (targetIndex == null) return;

    final alignment = messageAlignmentOffset(position.viewportDimension, _topPad, widget.bottomPad);
    double offset;
    if (target != null) {
      offset = target.top - alignment;
    } else {
      final direction = targetIndex < first!.index ? -1 : 1;
      // 如果估算跨过目标，就从已布局的边缘逐段接近。
      if (_probeDirection != 0 && _probeDirection != direction) _useAdjacentProbe = true;
      _probeDirection = direction;
      offset = _useAdjacentProbe
          ? (direction < 0 ? first.top : last!.bottom) - alignment
          : estimateMessageOffset(
              target: targetIndex,
              first: first,
              last: last!,
              pixels: position.pixels,
              viewport: position.viewportDimension,
              alignment: alignment,
            );
    }
    final next = offset.clamp(position.minScrollExtent, position.maxScrollExtent);
    _stick = false;
    if ((next - position.pixels).abs() > .5) {
      _scroll.jumpTo(next);
      _queueFrame(); // 滚动后布局范围及内容总高度可能会变。
      return;
    }
    if (target == null) {
      // 内容变化时下一次布局会再试，避免在同一个偏移反复跳转。
      return;
    }
    _railTarget = null;
    _resetProbe();
    if (search == null) return;
    setState(() {
      _flashNumber++;
      _flashId = search;
    });
    ref.read(jumpTargetProvider.notifier).clear();
  }

  @override
  Widget build(BuildContext context) {
    final gen = ref.watch(genProvider);
    final fs = ref.watch(settingsProvider.select((s) => s.fontSize));
    final rechargeUri = ref.watch(rechargeUriProvider);
    ref.listen(chatsProvider, (_, _) {
      final last = widget.chat.messages.isEmpty ? null : widget.chat.messages.last;
      if (last?.role == 'user') _stick = true; // 自己刚发的，一定滚到底
      if (_stick && _railTarget == null && _searchTarget == null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (_stick) _toBottom(jump: gen.busy);
        });
      }
    });
    // 长回复写完后回到这条回复的开头，方便从上往下读（作者 2026-11-23）。
    // 只在一直跟着看到底时才动；生成中自己往上翻过，就不打扰。
    ref.listen(genProvider, (prev, next) {
      if (prev == null || !prev.busy || next.busy || prev.chatId != widget.chat.id || !_stick) return;
      WidgetsBinding.instance.addPostFrameCallback((_) => _revealReplyTop());
    });
    ref.listen(jumpTargetProvider, (_, target) {
      if (target == null) return;
      _resetProbe();
      _queueFrame();
    });
    final msgs = widget.chat.messages;
    _messageIndices = {for (var i = 0; i < msgs.length; i++) msgs[i].id: i};
    _userIndices = userMessageIndices(msgs);
    final top = MediaQuery.paddingOf(context).top;
    // 给模型按钮两行文字及内边距留出完整透明区；有对话横幅时再向下让出横幅高度。
    final scale = MediaQuery.textScalerOf(context);
    final titleRow = max(32.0, scale.scale(Tok.bodySize) * 1.5);
    final extra = widget.extraTopPad > 0 ? widget.extraTopPad + 8 : 0.0;
    final fadeStart = top + 16 + titleRow + scale.scale(Tok.captionSize) * 1.25 + extra;
    _topPad = max(top + 92 + extra, fadeStart + 28);
    ref.watch(bookProvider);
    final ch = ref.read(bookProvider.notifier).char(widget.chat.characterId);
    final hasUser = _userIndices.isNotEmpty;
    final busyHere = gen.busy && gen.chatId == widget.chat.id;

    return LayoutBuilder(
      builder: (context, c) {
        final h = c.maxHeight;
        double f(double px) => (px / h).clamp(0.0, 1.0);
        _queueFrame();
        return Stack(
          fit: StackFit.expand,
          children: [
            NotificationListener<ScrollMetricsNotification>(
              onNotification: (notification) {
                if (notification.depth == 0) _queueFrame();
                return false;
              },
              child: NotificationListener<UserScrollNotification>(
                onNotification: (notification) {
                  if (notification.depth == 0) {
                    _userScrolling.value = notification.direction != ScrollDirection.idle;
                  }
                  return false;
                },
                child: ShaderMask(
                  blendMode: BlendMode.dstIn,
                  shaderCallback: (r) => LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: const [Colors.transparent, Tok.black, Tok.black, Colors.transparent],
                    stops: [f(fadeStart), f(_topPad), f(max(_topPad, h - 16)), 1],
                  ).createShader(r),
                  child: CustomScrollView(
                    controller: _scroll,
                    // 内容不满一屏也能拖：拖一下刻度条就会出现
                    physics: const AlwaysScrollableScrollPhysics(),
                    semanticChildCount: msgs.length,
                    slivers: [
                      SliverPadding(
                        padding: EdgeInsets.fromLTRB(
                          20,
                          _topPad,
                          _userIndices.isEmpty ? 20 : MessageRail.hitWidth,
                          widget.bottomPad,
                        ),
                        sliver: SliverList.builder(
                          key: _sliver,
                          itemCount: msgs.length,
                          findChildIndexCallback: (key) => _messageIndices[(key as ValueKey<String>).value],
                          itemBuilder: (context, i) {
                            final m = msgs[i];
                            final isLast = i == msgs.length - 1;
                            final isUser = m.role == 'user';
                            final message = isUser
                                ? UserBubble(
                                    msg: m,
                                    chatId: widget.chat.id,
                                    fontSize: fs,
                                    onDelete: busyHere ? null : () => _delete(m),
                                    onWithdraw: () => widget.onWithdraw(m),
                                  )
                                : AssistantMessage(
                                    msg: m,
                                    chatId: widget.chat.id,
                                    fontSize: fs,
                                    isLast: isLast,
                                    streaming: isLast && gen.busy && gen.chatId == widget.chat.id,
                                    mode: widget.chat.mode,
                                    ch: ch,
                                    canRetry: hasUser,
                                    onRecharge: !m.canRecharge || rechargeUri == null
                                        ? null
                                        : () async {
                                            final opened = await launchUrl(rechargeUri, mode: LaunchMode.externalApplication)
                                                .catchError((_) => false);
                                            if (!opened && context.mounted) showToast(context, '没打开充值网站');
                                          },
                                    onDelete: busyHere ? null : () => _delete(m),
                                    onRetry: () => ref.read(genProvider.notifier).regenerate(widget.chat),
                                    onSwitch: (d) => ref.read(genProvider.notifier).switchVersion(widget.chat, m, d),
                                  );
                            final flash = _flashNumber;
                            final bubble = m.id == _flashId
                                ? MessageJumpFlash(
                                    key: ValueKey(flash),
                                    onEnd: () {
                                      if (_flashNumber == flash) setState(() => _flashId = null);
                                    },
                                    child: message,
                                  )
                                : message;
                            return Padding(
                              key: ValueKey(m.id),
                              padding: EdgeInsets.only(bottom: _messageGap(m)),
                              child: bubble,
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            Positioned.fill(
              top: _topPad,
              bottom: min(widget.bottomPad, max(0.0, h - _topPad)),
              child: MessageRail(
                messages: msgs,
                userIndices: _userIndices,
                location: _railLocation,
                userScrolling: _userScrolling,
                onSelect: _selectRailMessage,
              ),
            ),
          ],
        );
      },
    );
  }
}

/// 测量对话顶部横幅（`chat.banner`）的渲染高度，供消息列表让出顶部空间。
