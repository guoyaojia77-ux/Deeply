import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/sheet.dart';
import '../core/tokens.dart';
import '../core/widgets.dart';
import '../data/characters.dart';
import '../data/chat_store.dart';
import '../data/models.dart';
import '../kernel/api.dart';
import '../kernel/slots.dart';
import '../kernel/kernel.dart';
import '../pets/pet_picker.dart';
import 'avatar.dart';

/// 陪聊伙伴设置：名字、头像、风格、我喜欢的聊天方式、TA 记得的事、重新认识。
Future<void> openCompanionPage(BuildContext context, {Chat? chat}) =>
    Navigator.of(context).push(MaterialPageRoute(fullscreenDialog: true, builder: (_) => _Page(chat: chat)));

class _Page extends ConsumerStatefulWidget {
  const _Page({this.chat});
  final Chat? chat;
  @override
  ConsumerState<_Page> createState() => _PageState();
}

class _PageState extends ConsumerState<_Page> {
  late final Character _c = ref.read(bookProvider.notifier).companion;
  late final _name = TextEditingController(text: _c.name);
  late final _desc = TextEditingController(text: _c.description);
  late final _way = TextEditingController(text: _c.chatWay);
  late String? _avatar = _c.avatar;
  late String? _pet = _c.pet;
  late CompanionStyle _style = _c.style;

  @override
  void initState() {
    super.initState();
    _name.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _name.dispose();
    _desc.dispose();
    _way.dispose();
    super.dispose();
  }

  Future<void> _pickAvatar() async {
    final files = await FilePicker.pickFiles(type: FileType.image);
    if (files.isEmpty) return;
    final path = await ref.read(characterFileProvider).saveAvatar(_c.id, await files.first.readAsBytes());
    setState(() => _avatar = path);
  }

  void _save() {
    final name = _name.text.trim();
    if (name.isEmpty) {
      showToast(context, '起个名字');
      return;
    }
    _c
      ..name = name
      ..avatar = _avatar
      ..pet = _pet
      ..description = _desc.text
      ..chatWay = _way.text
      ..style = _style;
    ref.read(bookProvider.notifier).upsert(_c);
    final chat = widget.chat;
    if (chat != null && chat.title != name) {
      chat.title = name;
      ref.read(chatsProvider.notifier).touch(chat);
    }
    Navigator.pop(context);
  }

  Future<void> _resetMemory() async {
    final store = ref.read(kernelProvider).caps.get<MemoryStore>(MemCap.store);
    if (store == null) {
      showToast(context, '记忆暂不可用');
      return;
    }
    try {
      final scope = MemScope.character(_c.id);
      final records = await store.records(scopes: {scope});
      final profile = await store.profile(scope);
      final result = await store.commit([
        for (final record in records) ArchiveOp(target: record.id),
        if (profile != null && profile.text.isNotEmpty)
          ProfileOp(scope: scope, text: '', basedOnVersion: profile.version),
      ], origin: 'user');
      if (!mounted) return;
      final token = result.undoToken;
      showToast(context, result.rejected.isEmpty ? '重新开始了' : result.rejected.first.reason,
        action: token == null ? null : '撤销',
        onAction: token == null ? null : () async {
          try {
            if (!await store.undo(token) && mounted) showToast(context, '有些记忆后来改过，没能撤销');
          } catch (error) {
            if (mounted) showToast(context, error.toString());
          }
        });
    } catch (error) {
      if (mounted) showToast(context, error.toString());
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final preview = Character(id: _c.id, name: _name.text, avatar: _avatar, pet: _pet);
    final who = _name.text.trim().isEmpty ? 'TA' : _name.text.trim();

    return Scaffold(
      backgroundColor: t.bg,
      appBar: AppBar(
        backgroundColor: t.bg,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        leadingWidth: 76,
        leading: SecondaryButton(label: '取消', onTap: () => Navigator.pop(context)),
        centerTitle: true,
        title: Text(
          '聊天伙伴',
          style: TextStyle(fontSize: Tok.bodySize, fontWeight: FontWeight.w600, color: t.label),
        ),
        actions: [
          SecondaryButton(label: '完成', onTap: _save),
          const SizedBox(width: 12),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 40),
        children: [
          Center(
            child: Pressable(
              onTap: _pickAvatar,
              child: Column(
                children: [
                  CharAvatar(ch: preview, size: 84),
                  const SizedBox(height: 8),
                  Text(
                    '换头像',
                    style: TextStyle(fontSize: Tok.captionSize, color: t.label2),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          SheetSection(
            children: [
              LabeledField(label: '名字', controller: _name, hint: '叫TA什么'),
              LabeledField(label: '关于$who', controller: _desc, hint: 'TA是个什么样的人', minLines: 2, maxLines: 8),
            ],
          ),
          SheetSection(
            title: 'Q 版形象',
            padding: 10,
            foot: '聊天时站在边上的样子。选「不用」就跟宠物设置里的那只一样。',
            children: [PetPicker(value: _pet, onChanged: (v) => setState(() => _pet = v))],
          ),
          SheetSection(
            title: '说话风格',
            padding: 6,
            children: [
              for (final s in CompanionStyle.values)
                Pressable(
                  onTap: () => setState(() => _style = s),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 180),
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                    decoration: BoxDecoration(
                      color: s == _style ? t.fill2 : Colors.transparent,
                      borderRadius: BorderRadius.circular(t.controlCorner),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                s.title,
                                style: TextStyle(fontSize: Tok.bodySize, color: t.label),
                              ),
                              Text(
                                s.hint,
                                style: TextStyle(fontSize: Tok.captionSize, color: t.label2, height: 1.4),
                              ),
                            ],
                          ),
                        ),
                        if (s == _style) Icon(Icons.check_rounded, size: 20, color: t.label),
                      ],
                    ),
                  ),
                ),
            ],
          ),
          SheetSection(
            title: '我喜欢的聊天方式',
            foot: '想让$who怎么跟你聊，直接写。比如：别老问我问题；多夸夸我；说话带点方言。',
            children: [
              TextField(
                controller: _way,
                minLines: 2,
                maxLines: 6,
                style: TextStyle(fontSize: Tok.actionSize, color: t.label, height: 1.5),
                decoration: fieldDeco(context, '写给$who的话'),
              ),
            ],
          ),
          SlotHost(
            slot: SlotId.characterPanel,
            ctx: {'characterId': _c.id},
          ),
          SheetSection(
              padding: 2,
              foot: '归档$who记得的事，清空档案。',
              children: [
                ArmButton(
                  icon: Icons.restart_alt_rounded,
                  label: '重新认识',
                  armedLabel: '再点一次，确认',
                  onConfirm: _resetMemory,
                ),
              ],
            ),
        ],
      ),
    );
  }
}
