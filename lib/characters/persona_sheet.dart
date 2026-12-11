import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/sheet.dart';
import '../core/tokens.dart';
import '../core/widgets.dart';
import '../data/characters.dart';
import '../data/chat_store.dart';
import '../data/models.dart';

/// 「我的身份」：在故事里你是谁。给了 [chat] 时，点一下就是给这段故事换身份。
Future<void> showPersonaSheet(BuildContext context, {Chat? chat}) =>
    showAppSheet(context, (ctx, scroll) => _PersonaSheet(scroll: scroll, chat: chat), size: .7);

class _PersonaSheet extends ConsumerWidget {
  const _PersonaSheet({required this.scroll, this.chat});
  final ScrollController scroll;
  final Chat? chat;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Tok.of(context);
    final book = ref.watch(bookProvider);
    ref.watch(chatsProvider);
    final selected = chat != null ? chat!.personaId : book.defaultPersona;

    void choose(String? id) {
      if (chat != null) {
        chat!.personaId = id;
        ref.read(chatsProvider.notifier).touch(chat!);
      }
      ref.read(bookProvider.notifier).setDefaultPersona(id); // 新故事沿用
    }

    Widget row(String? id, String name, String desc) {
      final on = id == selected;
      return SheetListRow(
        leading: on ? Icon(Icons.check_rounded, size: Tok.rowIconSize, color: t.label) : const SizedBox(),
        title: name,
        subtitle: desc.isEmpty ? null : desc,
        chevron: false,
        onTap: () => choose(id),
        trailing: id == null
            ? null
            : CircleBtn(
                icon: Icons.edit_outlined,
                tooltip: '编辑',
                onTap: () => _editPersona(context, ref, book.personas.firstWhere((p) => p.id == id)),
              ),
      );
    }

    return ListView(
      controller: scroll,
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 32),
      children: [
        SheetHeader(
          horizontalPadding: 0,
          title: '我的身份',
          trailing: [
            SecondaryButton(label: '新建', icon: Icons.add_rounded, onTap: () => _editPersona(context, ref, null)),
          ],
        ),
        SheetSection(
          padding: 0,
          foot: '故事里你叫什么、是什么样的人。角色会照这个称呼你、对待你。',
          children: [
            row(null, '不设定', '角色叫你「你」'),
            for (final p in book.personas) ...[
              Divider(height: .5, thickness: .5, indent: Tok.rowTextInset, color: t.sep),
              row(p.id, p.name, p.description.trim()),
            ],
          ],
        ),
      ],
    );
  }
}

Future<void> _editPersona(BuildContext context, WidgetRef ref, Persona? p) async {
  final name = TextEditingController(text: p?.name ?? '');
  final desc = TextEditingController(text: p?.description ?? '');
  await showAppSheet(
    context,
    (ctx, scroll) => Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(ctx).bottom),
      child: ListView(
        controller: scroll,
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 32),
        children: [
          SheetHeader(
            horizontalPadding: 0,
            title: p == null ? '新身份' : '编辑身份',
            trailing: [
              PrimaryButton(
                label: '完成',
                onTap: () {
                  if (name.text.trim().isEmpty) {
                    showToast(ctx, '起个名字');
                    return;
                  }
                  final book = ref.read(bookProvider.notifier);
                  final np = p ?? Persona(id: 'p${newId()}', name: '');
                  np
                    ..name = name.text.trim()
                    ..description = desc.text;
                  book.upsertPersona(np);
                  if (p == null && ref.read(bookProvider).personas.length == 1) book.setDefaultPersona(np.id);
                  Navigator.pop(ctx);
                },
              ),
            ],
          ),
          SheetSection(
            children: [
              LabeledField(label: '名字', controller: name, hint: '故事里你叫什么'),
              LabeledField(label: '介绍', controller: desc, hint: '年龄、样子、性格、和角色的关系……写多少都行', minLines: 3, maxLines: 10),
            ],
          ),
          if (p != null)
            SheetSection(
              padding: 2,
              children: [
                ArmButton(
                  icon: Icons.delete_outline_rounded,
                  label: '删除这个身份',
                  armedLabel: '再点一次删除',
                  onConfirm: () {
                    ref.read(bookProvider.notifier).removePersona(p.id);
                    Navigator.pop(ctx);
                  },
                ),
              ],
            ),
        ],
      ),
    ),
    size: .75,
  );
  name.dispose();
  desc.dispose();
}
