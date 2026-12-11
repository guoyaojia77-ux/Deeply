import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../auth/auth_store.dart';
import '../auth/login_screen.dart';
import '../characters/character_editor.dart';
import '../characters/companion_page.dart';
import '../characters/persona_sheet.dart';
import '../core/config.dart';
import '../core/seg.dart';
import '../core/settings.dart';
import '../core/sheet.dart';
import '../core/tokens.dart';
import '../core/widgets.dart';
import '../data/characters.dart';
import '../data/chat_store.dart';
import '../image/image_studio.dart';
import '../kernel/slots.dart';
import '../kernel/api.dart';
import '../kernel/kernel.dart';
import '../kernel/builtin/models.dart';
import '../llm/model_catalog.dart';
import '../llm/model_groups.dart';
import '../llm/providers.dart';
import 'chat_controller.dart';
import '../memory/ui/entry.dart';
import 'usage_summary.dart';
import '../settings/key_card.dart';

/// 顶部「快速 ⌄」弹出的菜单：模型 + 思考等级；问问对话里顺带重命名、删除。
Future<void> showModelPopover(BuildContext context, Rect anchor) {
  return showGeneralDialog(
    context: context,
    barrierDismissible: true,
    barrierLabel: '关闭',
    barrierColor: Tok.black.withValues(alpha: .04),
    transitionDuration: Tok.of(context).motion ? const Duration(milliseconds: 260) : Duration.zero,
    pageBuilder: (ctx, _, _) => _Popover(anchor: anchor, host: context),
    transitionBuilder: (ctx, a, _, child) {
      final c = CurvedAnimation(parent: a, curve: Curves.easeOutBack, reverseCurve: Curves.easeIn);
      return FadeTransition(
        opacity: CurvedAnimation(parent: a, curve: Curves.easeOut),
        child: ScaleTransition(
          scale: Tween(begin: .88, end: 1.0).animate(c),
          alignment: Alignment(-1, -1 + 2 * (anchor.bottom / MediaQuery.sizeOf(ctx).height)),
          child: child,
        ),
      );
    },
  );
}

final _availableProviders = Provider<List<LlmProvider>>((ref) {
  final caps = ref.watch(kernelProvider).caps;
  void changed() => ref.invalidateSelf();
  caps.changes.addListener(changed);
  ref.onDispose(() => caps.changes.removeListener(changed));
  return caps.all<LlmProvider>(CapKey.llmProviders);
});
final _pluginModels = FutureProvider.autoDispose.family<List<PluginModelInfo>, LlmProvider>((ref, provider) async {
  if (provider is PluginModelCatalog) return (provider as PluginModelCatalog).modelDetails();
  return [for (final id in await provider.models()) (id: id, name: id, context: null, vision: null, tools: null)];
});

class _Popover extends ConsumerWidget {
  const _Popover({required this.anchor, required this.host});
  final Rect anchor;
  final BuildContext host;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Tok.of(context);
    final settings = ref.watch(settingsProvider);
    ref.watch(chatsProvider);
    final store = ref.read(chatsProvider.notifier);
    final chat = store.byId(ref.watch(currentChatProvider));
    final usage = chat == null ? null : ChatUsageSummary(chat);
    final providers = ref.watch(_availableProviders).where((provider) => provider is! BuiltinLlmProvider).toList();
    final selected = ref.watch(selectedLlmProviderIdProvider);
    final pluginProvider = providers.where((provider) => provider.id == selected).firstOrNull;
    final pluginModels = pluginProvider == null ? null : ref.watch(_pluginModels(pluginProvider));
    final models = selected != null && pluginModels == null ? const AsyncData(<String>[]) :
        pluginModels == null ? ref.watch(modelListProvider) :
        pluginModels.whenData((items) => [for (final item in items) item.id]);
    final pluginNames = {for (final item in pluginModels?.value ?? const <PluginModelInfo>[]) item.id: item.name};
    final session = ref.watch(authProvider);
    final usesSite = selected == null && ref.watch(usesSiteProvider);
    final canUseSite = session?.apiKey.isNotEmpty ?? false;
    final platformSearch = ref.watch(canSearchWebProvider);
    final keyProfiles = ref.watch(keyProfilesProvider);
    final selectable = keyProfiles.profiles.where((p) => p.activeKey != null && p.baseUrl.isNotEmpty).toList();
    final pricing = usesSite ? ref.watch(groupedModelsProvider) : const <ModelGroup, List<ModelPrice>>{};
    final prices = {
      for (final group in pricing.values)
        for (final model in group) model.name: model,
    };
    final ids = selected == null ? chatModelsOf(models.value ?? fallbackModels) : models.value ?? const <String>[];
    final groups = <ModelGroup, List<String>>{};
    for (final id in ids) {
      final group = (prices[id] ?? ModelPrice(name: id, ratio: 0, completionRatio: 0)).group;
      if (!group.isImage) (groups[usesSite ? group : ModelGroup.deepseek] ??= []).add(id);
    }
    final current = selected == null ? resolveModel(chat?.model ?? settings.model, models.value) :
        (ids.contains(chat?.model ?? settings.model) ? chat?.model ?? settings.model : ids.firstOrNull ?? '');
    final canSearch = platformSearch && supportsWebSearch(current);
    final images = pricing[ModelGroup.image] ?? const <ModelPrice>[];
    ref.watch(bookProvider);
    final book = ref.read(bookProvider.notifier);
    final ch = book.char(chat?.characterId);

    void pick(String id) {
      if (chat != null) {
        chat.model = id;
        store.touch(chat);
      }
      // 新对话默认沿用最近一次的选择
      ref.read(settingsProvider.notifier).update((s) => s.copyWith(model: id));
      Navigator.pop(context);
    }

    Widget modelRow(String id) {
      final info = describeModel(id);
      final price = prices[id];
      return SheetListRow(
        icon: usesSite ? Icons.chat_bubble_outline_rounded : null,
        leading: usesSite
            ? null
            : (id == current ? Icon(Icons.check_rounded, size: Tok.rowIconSize, color: t.label) : const SizedBox()),
        selected: usesSite && id == current,
        selectionPill: usesSite,
        title: pluginProvider == null ? info.name : pluginNames[id] ?? id,
        subtitle: price?.perReplyLabel ?? (info.hint.isEmpty ? id : '$id · ${info.hint}'),
        chevron: false,
        horizontalPadding: usesSite ? 4 : Tok.rowInset,
        onTap: () => pick(id),
      );
    }

    final think = chat?.think ?? settings.think;
    void setThink(ThinkLevel v) {
      if (chat != null) {
        chat.think = v;
        store.touch(chat);
      }
      ref.read(settingsProvider.notifier).update((s) => s.copyWith(think: v));
    }

    final top = anchor.bottom + 8;
    final height = MediaQuery.sizeOf(context).height - MediaQuery.viewInsetsOf(context).bottom;
    return Stack(
      children: [
        Positioned(
          left: 20,
          top: top,
          width: (MediaQuery.sizeOf(context).width - 40).clamp(0.0, 320.0),
          child: Material(
            color: Colors.transparent,
            child: SheetSurface(
              inset: true,
              child: ConstrainedBox(
                constraints: BoxConstraints(maxHeight: (height - top - 20).clamp(0.0, height)),
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(Tok.rowInset, 8, Tok.rowInset, 4),
                        child: Row(
                          children: [
                            Text('选择模型', style: t.sectionLabelStyle),
                            const Spacer(),
                            if (models.isLoading)
                              SizedBox(
                                width: 12,
                                height: 12,
                                child: CircularProgressIndicator(strokeWidth: 1.5, color: t.label3),
                              ),
                          ],
                        ),
                      ),
                      if (providers.isNotEmpty || selected != null)
                        SheetSection(flat: true, children: [
                          for (final (id, name) in [('', '内置模型来源'), for (final provider in providers) (provider.id, provider.name)])
                            SheetListRow(title: name, chevron: false,
                              selected: (selected ?? '') == id,
                              onTap: () => ref.read(selectedLlmProviderIdProvider.notifier).select(id.isEmpty ? null : id)),
                        ]),
                      if (canUseSite && selected == null)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(Tok.rowInset, 4, Tok.rowInset, 8),
                          child: Seg<ModelSourceKind>(
                            height: 36,
                            items: const [
                              (ModelSourceKind.site, '站点账户'),
                              (ModelSourceKind.official, '自己的钥匙'),
                            ],
                            value: usesSite ? ModelSourceKind.site : ModelSourceKind.official,
                            onChanged: (v) => ref.read(endpointProvider.notifier).setModelSource(v),
                          ),
                        ),
                      if (selected == null && !usesSite && selectable.length > 1)
                        _KeyProfileSlider(profiles: selectable, selected: keyProfiles.active),
                      for (final group in ModelGroup.values)
                        if (groups[group] case final ids?) ...[
                          if (usesSite)
                            Padding(
                              padding: const EdgeInsets.symmetric(horizontal: Tok.rowInset - 4),
                              child: SheetSection(
                                title: group.title,
                                flat: true,
                                children: [for (final id in ids) modelRow(id)],
                              ),
                            )
                          else
                            for (final id in ids) modelRow(id),
                        ],
                      if (groups.isEmpty)
                        Padding(
                          padding: const EdgeInsets.all(Tok.rowInset),
                          child: Text('暂时没有可用的聊天模型', style: t.rowSubtitleStyle),
                        ),
                      if (images.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: Tok.rowInset - 4),
                          child: SheetSection(
                            title: '画图模型',
                            flat: true,
                            children: [
                              for (final image in images)
                                SheetListRow(
                                  icon: Icons.image_outlined,
                                  title: describeModel(image.name).name,
                                  subtitle: image.priceLabel,
                                  horizontalPadding: 4,
                                  onTap: () => openImageStudio(context, model: image.name, closeCurrent: true),
                                ),
                            ],
                          ),
                        ),
                      if (session == null)
                        SheetListRow(
                          icon: Icons.account_circle_outlined,
                          title: '登录账户',
                          onTap: () {
                            final nav = Navigator.of(context);
                            nav.pop();
                            nav.push(MaterialPageRoute(fullscreenDialog: true, builder: (_) => const LoginScreen()));
                          },
                        ),
                      const SizedBox(height: 8),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(Tok.rowInset, 8, Tok.rowInset, 12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('思考等级', style: t.sectionLabelStyle),
                            Text(
                              think == ThinkLevel.off ? '不思考，直接回答，最快' : '越高想得越久、越周全，也更费钱',
                              style: t.rowSubtitleStyle,
                            ),
                            const SizedBox(height: 10),
                            Seg<ThinkLevel>(
                              height: 36,
                              items: [for (final v in ThinkLevel.values) (v, v.title)],
                              value: think,
                              onChanged: setThink,
                            ),
                          ],
                        ),
                      ),
                      SheetListRow(
                        title: '联网搜索',
                        icon: Icons.language_rounded,
                        enabled: canSearch,
                        chevron: false,
                        subtitle: !platformSearch ? '当前平台暂时不支持联网搜索' : !canSearch ? '联网要用 Flash 模型' : null,
                        trailing: AppSwitch(
                          value: canSearch && settings.webSearch,
                          onChanged: canSearch ? ref.read(settingsProvider.notifier).setWebSearch : null,
                        ),
                      ),
                      if (chat != null && chat.mode == 'rp') ...[
                        const SizedBox(height: 8),
                        SheetListRow(
                          icon: Icons.person_outline_rounded,
                          chevron: false,
                          title: '我的身份',
                          value: book.persona(chat.personaId)?.name ?? '不设定',
                          onTap: () {
                            Navigator.pop(context);
                            showPersonaSheet(context, chat: chat);
                          },
                        ),
                        if (ch != null)
                          SheetListRow(
                            icon: Icons.edit_note_rounded,
                            chevron: false,
                            title: '编辑角色',
                            onTap: () {
                              Navigator.pop(context);
                              openCharacterEditor(context, ch: ch);
                            },
                          ),
                      ],
                      if (chat != null && chat.mode == 'companion') ...[
                        const SizedBox(height: 8),
                        SheetListRow(
                          icon: Icons.tune_rounded,
                          chevron: false,
                          title: '伙伴设置',
                          subtitle: '名字、风格、TA记得的事',
                          onTap: () {
                            Navigator.pop(context);
                            openCompanionPage(context, chat: chat);
                          },
                        ),
                      ],
                      if (chat != null && chat.mode == 'ask') ...[
                        const SizedBox(height: 8),
                        SheetListRow(
                          icon: Icons.edit_outlined,
                          chevron: false,
                          title: '重命名对话',
                          onTap: () async {
                            Navigator.pop(context);
                            final name = await askName(context, chat.title);
                            if (name != null && name.trim().isNotEmpty) {
                              chat.title = name.trim();
                              store.touch(chat);
                            }
                          },
                        ),
                      ],
                      if (chat != null) ...[
                        SheetListRow(
                          icon: Icons.compress_rounded,
                          title: '压缩对话',
                          onTap: () {
                            Navigator.pop(context);
                            if (host.mounted) openMemoryCenter(host, tab: 'episodes', scope: MemScope.chat(chat.id));
                          },
                        ),
                        SheetListRow(
                          icon: Icons.bookmark_border_rounded,
                          title: '记忆',
                          onTap: () {
                            Navigator.pop(context);
                            if (host.mounted) openMemoryCenter(host, tab: 'records', scope: MemScope.chat(chat.id));
                          },
                        ),
                        SheetListRow(
                          icon: Icons.menu_book_outlined,
                          title: '知识库',
                          onTap: () {
                            Navigator.pop(context);
                            if (host.mounted) openMemoryCenter(host, tab: 'library');
                          },
                        ),
                      ],
                      if (chat != null && chat.mode != 'companion')
                        ArmButton.row(
                          rowBuilder: (label, onTap) => SheetListRow(
                            icon: Icons.delete_outline_rounded,
                            title: label,
                            danger: true,
                            chevron: false,
                            onTap: onTap,
                          ),
                          label: '删除这段对话',
                          armedLabel: '再点一次删除',
                          onConfirm: () async {
                            final container = ProviderScope.containerOf(context, listen: false);
                            final toastContext = host;
                            Navigator.pop(context);
                            try {
                              final undo = await deleteChat(container, chat);
                              if (!toastContext.mounted) return;
                              showToast(
                                toastContext,
                                '已删除对话',
                                action: '撤销',
                                onAction: () async {
                                  try {
                                    if (await undo()) container.read(currentChatProvider.notifier).open(chat.id);
                                  } on FormatException catch (e) {
                                    if (toastContext.mounted) showToast(toastContext, e.message);
                                  } catch (e) {
                                    if (toastContext.mounted) showToast(toastContext, '设置没存好，再试一次：$e');
                                  }
                                },
                              );
                            } on FormatException catch (e) {
                              if (toastContext.mounted) showToast(toastContext, e.message);
                            } catch (e) {
                              if (toastContext.mounted) showToast(toastContext, '设置没存好，再试一次：$e');
                            }
                          },
                        ),
                      if (usage != null && (usage.total.requests.isNotEmpty || usage.legacyCachePercent != null))
                        SheetListRow(
                          title: _usageTitle(usage, showCost: !usesSite),
                          onTap: () {
                            Navigator.pop(context);
                            if (host.mounted) _showUsage(host, usage, showCost: !usesSite);
                          },
                        ),
                      SlotHost(
                        slot: ExtraSlotId.modelPickerRow,
                        ctx: {
                          if (chat != null) 'chatId': chat.id,
                          'model': current,
                        },
                        padding: const EdgeInsets.only(bottom: 4),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

String _usageTitle(ChatUsageSummary usage, {required bool showCost}) {
  final hit = usage.reply.cachePercent ??
      (usage.total.requests.isEmpty ? usage.legacyCachePercent : null);
  final cost = showCost && usage.reply.requests.isNotEmpty ? usage.latest.estimatedCost : null;
  return [
    if (hit != null) '缓存命中 $hit%',
    if (cost != null) '本轮$cost' else if (hit == null) '本轮用量',
  ].join(' · ');
}

Future<void> _showUsage(BuildContext context, ChatUsageSummary usage, {required bool showCost}) {
  final reply = usage.reply;
  final background = usage.background;
  final total = usage.total;
  final totalCost = showCost ? total.estimatedCost : null;
  String counts(UsageSummary summary) => '输入${usageWords(summary.input)} · 输出${usageWords(summary.output)}';
  return showAppSheet<void>(
    context,
    (context, scroll) => ListView(
      controller: scroll,
      padding: const EdgeInsets.fromLTRB(Tok.pageInset, 0, Tok.pageInset, 24),
      children: [
        const SheetHeader(title: '本轮用量'),
        SheetSection(
          padding: 0,
          children: [
            if (reply.requests.isNotEmpty) ...[
              SheetListRow(title: '输入', value: usageWords(reply.input)),
              SheetListRow(title: '其中命中缓存', value: usageWords(reply.cachedInput)),
              SheetListRow(title: '输出', value: usageWords(reply.output)),
            ],
            SheetListRow(
              title: '后台整理',
              subtitle: background.requests.isEmpty ? '本轮暂无' : counts(background),
              value: showCost ? background.estimatedCost : null,
            ),
            if (total.requests.isNotEmpty)
              SheetListRow(title: '这段对话累计', subtitle: counts(total), value: totalCost),
            if (total.requests.isEmpty && usage.legacyCachePercent != null)
              SheetListRow(title: '这段对话缓存命中 ${usage.legacyCachePercent}%'),
          ],
        ),
      ],
    ),
    size: .5,
  );
}

class _KeyProfileSlider extends ConsumerStatefulWidget {
  const _KeyProfileSlider({required this.profiles, required this.selected});
  final List<KeyProfile> profiles;
  final String? selected;

  @override
  ConsumerState<_KeyProfileSlider> createState() => _KeyProfileSliderState();
}

class _KeyProfileSliderState extends ConsumerState<_KeyProfileSlider> {
  int get _index {
    final current = widget.profiles.indexWhere((profile) => profile.id == widget.selected);
    return current < 0 ? 0 : current;
  }

  late final PageController _controller = PageController(initialPage: _index, viewportFraction: .56);

  @override
  void didUpdateWidget(covariant _KeyProfileSlider oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.selected != oldWidget.selected &&
        _controller.hasClients &&
        (_controller.page?.round() ?? -1) != _index) {
      _controller.jumpToPage(_index);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _select(int index) async {
    final profile = widget.profiles[index];
    if (profile.id == widget.selected) return;
    try {
      await ref.read(keyProfilesProvider.notifier).use(profile.id);
    } catch (_) {
      if (mounted) showToast(context, '没切换成功，再试一次');
    }
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 52,
      child: PageView.builder(
        controller: _controller,
        itemCount: widget.profiles.length,
        onPageChanged: _select,
        itemBuilder: (context, index) {
          final p = widget.profiles[index];
          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
            child: KeyCard(
              profile: p,
              compact: true,
              active: p.id == widget.selected,
              onTap: () {
                _controller.animateToPage(index, duration: const Duration(milliseconds: 220), curve: Curves.easeOut);
                _select(index);
              },
            ),
          );
        },
      ),
    );
  }
}

/// 弹一个输入框改名字，取消返回 null。
Future<String?> askName(BuildContext context, String current, {String title = '重命名'}) {
  final ctl = TextEditingController(text: current);
  final t = Tok.of(context);
  return showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: t.card,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(t.cardCorner)),
      title: Text(title, style: t.dialogTitleStyle),
      content: TextField(
        controller: ctl,
        autofocus: true,
        style: t.fieldStyle,
        decoration: fieldDeco(context, ''),
        onSubmitted: (v) => Navigator.pop(ctx, v),
      ),
      actions: [
        SecondaryButton(label: '取消', onTap: () => Navigator.pop(ctx)),
        PrimaryButton(label: '好', onTap: () => Navigator.pop(ctx, ctl.text)),
      ],
    ),
  );
}
