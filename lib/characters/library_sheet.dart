import '../core/pick_file.dart';

import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../chat/chat_controller.dart';
import '../chat/message_view.dart' show showMenuSheet;
import '../core/page_backdrop.dart';
import '../core/sheet.dart';
import '../core/swipe_actions.dart';
import '../core/tokens.dart';
import '../core/widgets.dart';
import '../data/characters.dart';
import 'avatar.dart';
import 'card_import.dart';
import 'char_wizard.dart';
import 'character_editor.dart';
import 'persona_sheet.dart';

/// 「演故事」：角色库。点角色继续故事；右边的笔改设定。
Future<void> showLibrarySheet(BuildContext context) => showAppSheet(context, (ctx, scroll) => _Library(scroll: scroll));

/// 作为外壳页面直接嵌入的角色库视图（不弹出、不 pop 顶层路由）。
class CharacterLibraryPage extends StatelessWidget {
  const CharacterLibraryPage({super.key});

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    return Stack(
      fit: StackFit.expand,
      children: [
        Positioned.fill(child: PageBackdrop(tokens: t)),
        const SafeArea(
          bottom: false,
          child: _Library(embedded: true),
        ),
      ],
    );
  }
}

Future<Character> saveImportedCard(WidgetRef ref, Uint8List bytes, String name) async {
  final r = parseCard(bytes, name);
  final ch = r.character;
  final book = ref.read(bookProvider.notifier);
  if (r.image != null) ch.avatar = await ref.read(characterFileProvider).saveAvatar(ch.id, r.image!);
  book.upsert(ch);
  return ch;
}

/// 导入酒馆角色卡，成功返回角色。
Future<Character?> importCard(BuildContext context, WidgetRef ref) async {
  final f = await pickOneFile(context);
  if (f == null || !context.mounted) return null;
  try {
    final ch = await saveImportedCard(ref, f.bytes, f.name);
    if (context.mounted) showToast(context, '已导入 ${ch.name}');
    return ch;
  } on CardError catch (e) {
    if (context.mounted) showToast(context, e.message);
  } catch (_) {
    if (context.mounted) showToast(context, '读不了这个文件');
  }
  return null;
}

class _Library extends ConsumerWidget {
  const _Library({this.scroll, this.embedded = false});
  final ScrollController? scroll;
  final bool embedded;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Tok.of(context);
    final book = ref.watch(bookProvider);
    final chars = book.characters.where((c) => c.kind == 'rp').toList();
    final persona = ref.read(bookProvider.notifier).persona(book.defaultPersona);

    void open(Character ch, {bool newStory = false}) {
      final gen = ref.read(genProvider.notifier);
      if (!embedded) Navigator.pop(context);
      if (newStory) {
        gen.startRp(ch);
      } else {
        gen.openRp(ch);
      }
    }

    Future<void> menu(Character ch) async {
      final choice = await showMenuSheet(context, [(Icons.add_rounded, '新开一段', 'new', false)]);
      if (context.mounted && choice == 'new') open(ch, newStory: true);
    }

    Future<void> forget(Character ch) async {
      final confirmed = await _confirmForget(context);
      if (confirmed != true || !context.mounted) return;
      await ref.read(genProvider.notifier).forgetCharacter(ch.id);
      if (context.mounted) showToast(context, 'TA已经不记得了');
    }

    return ListView(
      controller: scroll,
      padding: EdgeInsets.fromLTRB(20, embedded ? 8 : 0, 20, embedded ? 112 : 32),
      children: [
        SheetHeader(
          horizontalPadding: 0,
          title: '演故事',
          trailing: [
            SecondaryButton(label: '导入', icon: Icons.file_download_outlined, onTap: () => importCard(context, ref)),
            const SizedBox(width: 8),
            SecondaryButton(label: '新建', icon: Icons.add_rounded, onTap: () => openCharacterEditor(context)),
          ],
        ),
        SheetSection(
          padding: 0,
          children: [
            // 不会写角色卡的人：和 AI 聊着建
            SheetListRow(
              icon: Icons.auto_awesome_outlined,
              title: '和 AI 聊着建角色',
              subtitle: '说大白话就行，它帮你写好',
              onTap: () {
                if (!embedded) Navigator.pop(context);
                ref.read(genProvider.notifier).startSkill(charWizard);
              },
            ),
            Divider(height: .5, thickness: .5, indent: Tok.rowTextInset, color: t.sep),
            SheetListRow(
              icon: Icons.person_outline_rounded,
              title: '我的身份',
              value: persona?.name ?? '不设定',
              onTap: () => showPersonaSheet(context),
            ),
          ],
        ),
        if (chars.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 32, 20, 0),
            child: Column(
              children: [
                Icon(Icons.auto_stories_outlined, size: 40, color: t.label3),
                const SizedBox(height: 14),
                Text(
                  '还没有角色',
                  style: TextStyle(fontSize: Tok.bodySize, color: t.label, fontWeight: FontWeight.w500),
                ),
                const SizedBox(height: 6),
                Text(
                  '不会写？点上面「和 AI 聊着建角色」\n也可以导入酒馆角色卡，或者点「新建」自己填',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: Tok.actionSize, color: t.label2, height: 1.6),
                ),
              ],
            ),
          )
        else
          SheetSection(
            title: '角色',
            padding: 0,
            children: [
              for (var i = 0; i < chars.length; i++) ...[
                if (i > 0)
                  Divider(
                    height: .5,
                    thickness: .5,
                    indent: Tok.rowInset + _characterAvatarSize + Tok.rowIconGap,
                    color: t.sep,
                  ),
                SwipeActions(
                  key: ValueKey(chars[i].id),
                  rightOnly: true,
                  actions: [
                    SwipeAction(
                      icon: Icons.delete_outline_rounded,
                      label: '失忆',
                      color: t.seal,
                      onTap: () => forget(chars[i]),
                    ),
                  ],
                  child: _CharRow(ch: chars[i], onTap: () => open(chars[i]), onLongPress: () => menu(chars[i])),
                ),
              ],
            ],
          ),
      ],
    );
  }
}

Future<bool?> _confirmForget(BuildContext context) => showAppSheet<bool>(context, (ctx, scroll) {
  final t = Tok.of(ctx);
  return ListView(
    controller: scroll,
    padding: const EdgeInsets.fromLTRB(Tok.pageInset, 0, Tok.pageInset, 24),
    children: [
      const SheetHeader(title: '你真的要这么做吗？', horizontalPadding: 0),
      Padding(
        padding: const EdgeInsets.only(bottom: 16),
        child: Text('TA会丧失和你所有的聊天内容，该过程不可逆。', style: t.rowSubtitleStyle),
      ),
      SheetSection(
        padding: 0,
        children: [
          SheetListRow(title: '让TA失忆', danger: true, chevron: false, onTap: () => Navigator.pop(ctx, true)),
          SheetListRow(title: '算了', chevron: false, onTap: () => Navigator.pop(ctx, false)),
        ],
      ),
    ],
  );
}, size: .4);

const _characterAvatarSize = 46.0;

class _CharRow extends StatelessWidget {
  const _CharRow({required this.ch, required this.onTap, required this.onLongPress});
  final Character ch;
  final VoidCallback onTap, onLongPress;

  @override
  Widget build(BuildContext context) {
    final line = (ch.description.trim().isNotEmpty ? ch.description : ch.firstMes)
        .replaceAll(RegExp(r'\s+'), ' ')
        .replaceAll(RegExp(r'\{\{char\}\}', caseSensitive: false), ch.name)
        .replaceAll(RegExp(r'\{\{user\}\}', caseSensitive: false), '你')
        .trim();
    return SheetListRow(
      title: ch.name,
      subtitle: line.isEmpty ? null : line,
      leading: CharAvatar(ch: ch, size: _characterAvatarSize),
      onTap: onTap,
      onLongPress: onLongPress,
      trailing: CircleBtn(
        icon: Icons.edit_outlined,
        tooltip: '编辑 ${ch.name}',
        onTap: () => openCharacterEditor(context, ch: ch),
      ),
    );
  }
}
