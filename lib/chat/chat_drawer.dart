import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../characters/avatar.dart';
import '../characters/library_sheet.dart';
import '../core/logo.dart';
import '../core/appearance.dart';
import '../core/page_backdrop.dart';
import '../core/settings.dart';
import '../core/surface.dart';
import '../core/sheet.dart';
import '../core/swipe_actions.dart';
import '../core/tokens.dart';
import '../core/widgets.dart';
import '../data/characters.dart';
import '../data/chat_store.dart';
import '../data/folders.dart';
import '../data/models.dart';
import '../ext/ext_sheets.dart';
import '../image/image_studio.dart';
import '../kernel/api.dart';
import '../kernel/icons.dart';
import '../kernel/slots.dart';
import '../pets/pet_sheet.dart';
import '../settings/settings_sheet.dart';
import 'chat_controller.dart';
import 'chat_search.dart';
import 'jump.dart';
import 'message_view.dart';
import 'model_popover.dart';

/// 左侧抽屉：新对话、历史（合集 + 搜索）、设置。图标统一淡灰，不抢眼。
///
/// - 「最近」右边的放大镜：就地变成搜索框，搜标题和聊过的内容，点结果直接跳到那句话。
/// - 长按对话：设为默认、重命名、移到合集、删除（可撤销）。左滑也能设为默认或删。
/// - 长按合集：重命名、删除合集（对话回到「最近」，不删对话）。
class ChatDrawer extends ConsumerStatefulWidget {
  const ChatDrawer({super.key});

  @override
  ConsumerState<ChatDrawer> createState() => _ChatDrawerState();
}

class _ChatDrawerState extends ConsumerState<ChatDrawer> {
  final _q = TextEditingController();
  bool _searching = false;
  final _open = <String>{}; // 展开着的合集

  @override
  void dispose() {
    _q.dispose();
    super.dispose();
  }

  void _stopSearch() {
    FocusScope.of(context).unfocus();
    setState(() {
      _searching = false;
      _q.clear();
    });
  }

  String _titleOf(Chat c) {
    final book = ref.read(bookProvider.notifier);
    if (c.mode != 'ask') return chatTitleFor(c, book.char(c.characterId));
    if (c.alias?.trim().isNotEmpty ?? false) return c.alias!.trim();
    return c.title.isEmpty ? '新对话' : c.title;
  }

  void _openChat(Chat c, {String? msgId}) {
    Navigator.pop(context);
    ref.read(currentChatProvider.notifier).open(c.id);
    if (msgId != null) ref.read(jumpTargetProvider.notifier).jump(msgId);
  }

  Future<void> _toggleDefault(Chat c) async {
    final isDefault = ref.read(settingsProvider).defaultChatId == c.id;
    final next = isDefault ? null : c.id;
    try {
      await ref.read(settingsProvider.notifier).setDefaultChat(next);
      if (!mounted) return;
      HapticFeedback.lightImpact();
      showToast(context, next != null ? '已设为默认，下次打开直接进这段对话' : '已取消默认');
    } on FormatException catch (e) {
      if (mounted) showToast(context, e.message);
    } catch (e) {
      if (mounted) showToast(context, '设置没存好，再试一次：$e');
    }
  }

  /// 删一段对话：先从列表拿掉，toast 里能撤销（默认对话一并清空与恢复）。
  Future<void> _remove(Chat c) async {
    final container = ProviderScope.containerOf(context, listen: false);
    final toastContext = Scaffold.maybeOf(context)?.context ?? context;
    try {
      final undo = await deleteChat(container, c);
      if (!toastContext.mounted) return;
      showToast(
        toastContext,
        '已删除对话',
        action: '撤销',
        onAction: () async {
          try {
            await undo();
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
  }

  Future<void> _rename(Chat c) async {
    final name = await askName(context, _titleOf(c));
    if (name == null || !mounted) return;
    final v = name.trim();
    if (c.mode == 'ask') {
      if (v.isEmpty) return;
      c.title = v;
    } else {
      c.alias = v.isEmpty ? null : v; // 清空 = 用回角色名
    }
    ref.read(chatsProvider.notifier).save(c);
  }

  Future<void> _move(Chat c) async {
    final folders = ref.read(foldersProvider);
    final pick = await showMenuSheet(context, [
      for (final f in folders)
        if (f != c.folder) (Icons.folder_outlined, f, 'to:$f', false),
      (Icons.create_new_folder_outlined, '新建合集', 'new', false),
      if (c.folder != null) (Icons.drive_file_move_outline, '移出「${c.folder}」', 'out', false),
    ]);
    if (pick == null || !mounted) return;
    String? to;
    if (pick == 'new') {
      final name = await askName(context, '', title: '新建合集');
      if (name == null || !mounted) return;
      to = ref.read(foldersProvider.notifier).add(name);
      if (to == null) return;
    } else if (pick.startsWith('to:')) {
      to = pick.substring(3);
    }
    c.folder = to;
    ref.read(chatsProvider.notifier).save(c);
    if (to != null) setState(() => _open.add(to!));
    HapticFeedback.lightImpact();
    showToast(context, to == null ? '已移回「最近」' : '已移到「$to」');
  }

  Future<void> _newFolder() async {
    final name = await askName(context, '', title: '新建合集');
    if (name == null || !mounted) return;
    final f = ref.read(foldersProvider.notifier).add(name);
    if (f == null) return;
    setState(() => _open.add(f));
    showToast(context, '已新建「$f」。长按对话，选「移到合集」放进来');
  }

  Future<void> _chatMenu(Chat c) async {
    final isDefault = ref.read(settingsProvider).defaultChatId == c.id;
    final pick = await showMenuSheet(context, [
      (
        isDefault ? Icons.push_pin_rounded : Icons.push_pin_outlined,
        isDefault ? '取消默认' : '设为默认',
        'default',
        false,
      ),
      (Icons.edit_outlined, '重命名', 'rename', false),
      (Icons.folder_outlined, c.folder == null ? '移到合集' : '换个合集', 'move', false),
      if (c.mode != 'companion') (Icons.delete_outline_rounded, '删除这段对话', 'del', true),
    ]);
    if (!mounted) return;
    switch (pick) {
      case 'default':
        await _toggleDefault(c);
      case 'rename':
        _rename(c);
      case 'move':
        _move(c);
      case 'del':
        await _remove(c);
    }
  }

  Future<void> _folderMenu(String f) async {
    final pick = await showMenuSheet(context, [
      (Icons.edit_outlined, '重命名合集', 'rename', false),
      (Icons.folder_off_outlined, '删除合集（对话会留着）', 'del', true),
    ]);
    if (!mounted) return;
    final store = ref.read(foldersProvider.notifier);
    if (pick == 'rename') {
      final name = await askName(context, f, title: '重命名合集');
      if (name == null || !mounted) return;
      store.rename(f, name);
      if (_open.remove(f)) _open.add(name.trim());
      setState(() {});
    } else if (pick == 'del') {
      final i = ref.read(foldersProvider).indexOf(f);
      final moved = store.remove(f);
      showToast(context, '已删除合集，对话回到「最近」', action: '撤销', onAction: () => store.restore(i, f, moved));
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final all = ref.watch(chatsProvider);
    final folders = ref.watch(foldersProvider);
    final current = ref.watch(currentChatProvider);
    final defaultChatId = ref.watch(settingsProvider.select((s) => s.defaultChatId));
    ref.watch(bookProvider);
    final book = ref.read(bookProvider.notifier);
    final searching = _q.text.trim().isNotEmpty;

    // 列表里的每一行：合集行、对话行
    final rows = <Widget>[];
    const listInset = 8.0;
    const rowPadding = Tok.rowInset - listInset;
    const folderIndent = 18.0;
    Widget chatRow(Chat c, {String? snippet, String? msgId, bool inFolder = false}) {
      final on = c.id == current;
      final isDefault = c.id == defaultChatId;
      return ClipRRect(
        borderRadius: BorderRadius.circular(t.controlCorner),
        child: SwipeActions(
          key: ValueKey('drawer-${c.id}-$isDefault'),
          leftOnly: true,
          backgroundColor: Colors.transparent,
          actions: [
            SwipeAction(
              icon: isDefault ? Icons.push_pin_rounded : Icons.push_pin_outlined,
              label: isDefault ? '取消默认' : '设为默认',
              color: isDefault ? t.label3 : t.accent,
              onTap: () => _toggleDefault(c),
            ),
            if (c.mode != 'companion')
              SwipeAction(
                icon: Icons.delete_outline_rounded,
                label: '删除',
                color: t.seal,
                onTap: () => _remove(c),
              ),
          ],
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: on ? t.fill2 : Colors.transparent,
              borderRadius: BorderRadius.circular(t.controlCorner),
            ),
            child: SheetListRow(
              title: _titleOf(c),
              subtitle: snippet ?? (searching ? c.folder : null),
              leading: c.mode == 'ask' ? null : CharAvatar(ch: book.char(c.characterId), size: Tok.rowIconSize),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (isDefault)
                    Padding(
                      padding: const EdgeInsets.only(left: 8),
                      child: Text(
                        '默认',
                        style: TextStyle(fontSize: Tok.captionSize, color: t.accent),
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.only(left: 8),
                    child: Text(_ago(c.updated), style: t.sectionLabelStyle.copyWith(color: t.label3)),
                  ),
                  SlotHost(
                    slot: ExtraSlotId.chatListRow,
                    ctx: {'chatId': c.id},
                    axis: Axis.horizontal,
                    spacing: 4,
                    padding: const EdgeInsets.only(left: 6),
                  ),
                ],
              ),
              chevron: false,
              horizontalPadding: rowPadding,
              indent: inFolder ? folderIndent : 0,
              onTap: () => _openChat(c, msgId: msgId),
              onLongPress: () => _chatMenu(c),
            ),
          ),
        ),
      );
    }

    if (searching) {
      // 搜索：标题或聊过的内容里有关键词就留下，点了直接跳到那句话
      for (final c in all) {
        final m = matchChat(c, _titleOf(c), _q.text);
        if (m != null) rows.add(chatRow(c, snippet: m.snippet, msgId: m.msgId));
      }
    } else {
      for (final f in folders) {
        final inside = all.where((c) => c.folder == f).toList();
        final open = _open.contains(f);
        rows.add(
          SheetListRow(
            key: ValueKey('folder-$f'),
            title: f,
            icon: open ? Icons.folder_open_outlined : Icons.folder_outlined,
            horizontalPadding: rowPadding,
            onTap: () => setState(() => open ? _open.remove(f) : _open.add(f)),
            onLongPress: () => _folderMenu(f),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(width: 8),
                Text('${inside.length}', style: t.sectionLabelStyle.copyWith(color: t.label3)),
                const SizedBox(width: 4),
                AnimatedRotation(
                  turns: open ? .25 : 0,
                  duration: const Duration(milliseconds: 180),
                  child: Icon(Icons.chevron_right_rounded, size: Tok.rowIconSize, color: t.label3),
                ),
              ],
            ),
          ),
        );
        if (open) {
          if (inside.isEmpty) {
            rows.add(
              Padding(
                padding: const EdgeInsets.fromLTRB(Tok.rowTextInset - listInset, 4, rowPadding, 12),
                child: Text(
                  '长按对话，选「移到合集」放进来',
                  style: TextStyle(fontSize: Tok.captionSize, color: t.label3),
                ),
              ),
            );
          }
          for (final c in inside) {
            rows.add(chatRow(c, inFolder: true));
          }
        }
      }
      for (final c in all) {
        if (c.folder == null || !folders.contains(c.folder)) rows.add(chatRow(c));
      }
    }

    Widget item(String iconKey, IconData icon, String label, VoidCallback onTap) => SheetListRow(
      leading: AppIcon(iconKey, fallback: icon, size: Tok.rowIconSize, color: t.label2),
      title: label,
      onTap: onTap,
      chevron: false,
    );

    final r = BorderRadius.horizontal(right: Radius.circular(t.cardCorner));
    final drawerBody = SafeArea(
      child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 16, 16, 12),
                  child: Row(
                    children: [
                      const AppLogo(size: 26),
                      const SizedBox(width: 10),
                      Text(
                        'Deeply',
                        style: TextStyle(fontSize: Tok.groupSize, fontWeight: FontWeight.w600, color: t.label),
                      ),
                    ],
                  ),
                ),
                const SlotHost(
                  slot: SlotId.drawerTop,
                  padding: EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                  spacing: 4,
                ),
                item(AppIconKey.chatNew, Icons.add_rounded, '新对话', () {
                  Navigator.pop(context);
                  ref.read(currentChatProvider.notifier).open(null);
                }),
                item(AppIconKey.chatStory, Icons.auto_stories_outlined, '演故事', () {
                  Navigator.pop(context);
                  showLibrarySheet(context);
                }),
                item(AppIconKey.chatPet, Icons.pets_outlined, '宠物', () {
                  Navigator.pop(context);
                  showPetSheet(context);
                }),
                item(AppIconKey.chatImage, Icons.image_outlined, '画图工作台', () {
                  openImageStudio(context, closeCurrent: true);
                }),
                item(AppIconKey.chatPlugins, Icons.extension_outlined, '技能与插件', () {
                  Navigator.pop(context);
                  showSkillSheet(context);
                }),
                // 「最近」右边一个放大镜，点开就地变成搜索框
                SizedBox(
                  height: 50,
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 180),
                    child: _searching
                        ? Padding(
                            key: const ValueKey('search'),
                            padding: const EdgeInsets.fromLTRB(Tok.rowInset, 8, 8, 4),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Container(
                                    height: 36,
                                    padding: EdgeInsets.symmetric(horizontal: Tok.roundedInset(t.controlCorner)),
                                    decoration: BoxDecoration(
                                      color: t.fill2,
                                      borderRadius: BorderRadius.circular(t.controlCorner),
                                    ),
                                    child: Row(
                                      children: [
                                        Icon(Icons.search_rounded, size: Tok.rowIconSize, color: t.label3),
                                        const SizedBox(width: 6),
                                        Expanded(
                                          child: TextField(
                                            controller: _q,
                                            autofocus: true,
                                            onChanged: (_) => setState(() {}),
                                            textInputAction: TextInputAction.search,
                                            style: TextStyle(fontSize: Tok.actionSize, color: t.label),
                                            cursorColor: t.label2,
                                            decoration: InputDecoration.collapsed(
                                              hintText: '搜索聊过的内容',
                                              hintStyle: TextStyle(fontSize: Tok.actionSize, color: t.label3),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                                Pressable(
                                  onTap: _stopSearch,
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                                    child: Text(
                                      '取消',
                                      style: TextStyle(fontSize: Tok.actionSize, color: t.label2),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          )
                        : Padding(
                            key: const ValueKey('title'),
                            padding: const EdgeInsets.fromLTRB(Tok.rowInset, 12, 12, 0),
                            child: Row(
                              children: [
                                Text('最近', style: t.pageSectionStyle),
                                const Spacer(),
                                Semantics(
                                  button: true,
                                  label: '新建合集',
                                  child: Pressable(
                                    onTap: _newFolder,
                                    child: Padding(
                                      padding: const EdgeInsets.all(8),
                                      child: Icon(
                                        Icons.create_new_folder_outlined,
                                        size: Tok.rowIconSize,
                                        color: t.label3,
                                      ),
                                    ),
                                  ),
                                ),
                                if (all.isNotEmpty)
                                  Semantics(
                                    button: true,
                                    label: '搜索对话',
                                    child: Pressable(
                                      onTap: () => setState(() => _searching = true),
                                      child: Padding(
                                        padding: const EdgeInsets.all(8),
                                        child: Icon(Icons.search_rounded, size: Tok.rowIconSize, color: t.label3),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                  ),
                ),
                Expanded(
                  child: rows.isEmpty
                      ? Padding(
                          padding: const EdgeInsets.all(24),
                          child: Text(
                            searching ? '没找到相关的对话' : '还没有对话',
                            style: TextStyle(fontSize: Tok.actionSize, color: t.label3),
                          ),
                        )
                      : ListView(
                          padding: const EdgeInsets.symmetric(horizontal: listInset),
                          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                          children: rows,
                        ),
                ),
                const SlotHost(
                  slot: SlotId.drawerBottom,
                  padding: EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                  spacing: 4,
                ),
                const SizedBox(height: 4), // 不画通栏线
                item(AppIconKey.navSettings, Icons.settings_outlined, '设置', () {
                  Navigator.pop(context);
                  showSettings(context);
                }),
                const SizedBox(height: 8),
              ],
            ),
        );

    return StyleBuilder(
      component: StyleComponent.drawer,
      builder: (context, style) {
        final radius = style?.radius ?? r;
        Widget panel;
        if (style == null) {
          panel = FinishBox(
            borderRadius: radius,
            control: FinishControl.drawer,
            child: PageBackdrop(
              tokens: t,
              borderRadius: radius,
              overlay: t.finish != Finish.plain,
              child: drawerBody,
            ),
          );
        } else {
          Widget body = drawerBody;
          if (style.padding case final pad?) body = Padding(padding: pad, child: body);
          if (style.textStyle case final ts?) body = DefaultTextStyle.merge(style: ts, child: body);
          if (style.fg case final fg?) {
            body = IconTheme.merge(data: IconThemeData(color: fg), child: body);
            body = ComponentFg(color: fg, child: body);
          }
          panel = Container(
            decoration: BoxDecoration(
              color: style.bg ?? t.bg,
              image: style.image,
              borderRadius: radius,
              border: style.hasBorder ? style.border : null,
              boxShadow: style.hasShadow ? style.shadow : null,
            ),
            child: body,
          );
          panel = applyComponentBlur(child: panel, blur: style.blur, borderRadius: radius);
        }
        return Drawer(
          backgroundColor: Colors.transparent,
          elevation: 0,
          width: min(310, MediaQuery.sizeOf(context).width * .82),
          shape: RoundedRectangleBorder(borderRadius: radius),
          child: panel,
        );
      },
    );
  }
}

String _ago(DateTime d) {
  final diff = DateTime.now().difference(d);
  if (diff.inMinutes < 1) return '刚刚';
  if (diff.inHours < 1) return '${diff.inMinutes} 分钟前';
  if (diff.inDays < 1) return '${diff.inHours} 小时前';
  if (diff.inDays < 7) return '${diff.inDays} 天前';
  return '${d.month}月${d.day}日';
}
