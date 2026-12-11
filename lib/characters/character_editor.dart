import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/sheet.dart';
import '../core/tokens.dart';
import '../core/widgets.dart';
import '../data/characters.dart';
import '../data/models.dart';
import '../kernel/api.dart';
import '../kernel/slots.dart';
import '../pets/pet_picker.dart';
import 'avatar.dart';

/// 编辑 / 新建一个角色扮演角色。全屏页，左「取消」右「完成」。
Future<void> openCharacterEditor(BuildContext context, {Character? ch}) =>
    Navigator.of(context).push(MaterialPageRoute(fullscreenDialog: true, builder: (_) => _Editor(ch: ch)));

class _Editor extends ConsumerStatefulWidget {
  const _Editor({this.ch});
  final Character? ch;
  @override
  ConsumerState<_Editor> createState() => _EditorState();
}

class _EditorState extends ConsumerState<_Editor> {
  late final Character _c = widget.ch ?? Character(id: 'c${newId()}', name: '');
  late final _name = TextEditingController(text: _c.name);
  late final _desc = TextEditingController(text: _c.description);
  late final _pers = TextEditingController(text: _c.personality);
  late final _scene = TextEditingController(text: _c.scenario);
  late final _first = TextEditingController(text: _c.firstMes);
  late final _alts = [for (final g in _c.altGreetings) TextEditingController(text: g)];
  late final _example = TextEditingController(text: _c.mesExample);
  late final _sys = TextEditingController(text: _c.systemPrompt);
  late final _post = TextEditingController(text: _c.postHistory);
  late String? _avatar = _c.avatar;
  late String? _pet = _c.pet;
  late bool _more = _c.mesExample.isNotEmpty || _c.systemPrompt.isNotEmpty || _c.postHistory.isNotEmpty;

  bool get _isNew => widget.ch == null;

  @override
  void initState() {
    super.initState();
    _name.addListener(() => setState(() {})); // 没头像时首字跟着名字变
  }

  @override
  void dispose() {
    for (final c in [_name, _desc, _pers, _scene, _first, _example, _sys, _post, ..._alts]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _pickAvatar() async {
    final files = await FilePicker.pickFiles(type: FileType.image);
    if (files.isEmpty) return;
    final bytes = await files.first.readAsBytes();
    final path = await ref.read(characterFileProvider).saveAvatar(_c.id, bytes);
    setState(() => _avatar = path);
  }

  void _save() {
    final name = _name.text.trim();
    if (name.isEmpty) {
      showToast(context, '给角色起个名字');
      return;
    }
    _c
      ..name = name
      ..avatar = _avatar
      ..pet = _pet
      ..description = _desc.text
      ..personality = _pers.text
      ..scenario = _scene.text
      ..firstMes = _first.text
      ..altGreetings = [
        for (final a in _alts)
          if (a.text.trim().isNotEmpty) a.text,
      ]
      ..mesExample = _example.text
      ..systemPrompt = _sys.text
      ..postHistory = _post.text;
    ref.read(bookProvider.notifier).upsert(_c);
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final preview = Character(id: _c.id, name: _name.text, avatar: _avatar, pet: _pet);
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
          _isNew ? '新角色' : '编辑角色',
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
              LabeledField(label: '名字', controller: _name, hint: '角色叫什么'),
              LabeledField(label: '设定', controller: _desc, hint: '外貌、身份、经历、和你的关系……', minLines: 3, maxLines: 12),
              LabeledField(label: '性格', controller: _pers, hint: '比如：嘴硬心软，怕黑', minLines: 1, maxLines: 6),
              LabeledField(label: '场景', controller: _scene, hint: '故事从哪里开始', minLines: 1, maxLines: 6),
            ],
          ),
          SheetSection(
            title: 'Q 版形象',
            padding: 10,
            foot: '选了形象，演故事时它会站在边上，跟着剧情变心情（开心、害羞、生气……）。',
            children: [PetPicker(value: _pet, onChanged: (v) => setState(() => _pet = v))],
          ),
          SheetSection(
            title: '开场白',
            foot: '有多句时，开新故事后可以左右滑着挑一句开始。',
            children: [
              LabeledField(label: '第一句', controller: _first, hint: '角色先开口说什么', minLines: 2, maxLines: 10),
              for (var i = 0; i < _alts.length; i++)
                Stack(
                  children: [
                    LabeledField(label: '备选 ${i + 1}', controller: _alts[i], minLines: 2, maxLines: 10),
                    Positioned(
                      right: 0,
                      top: -6,
                      child: CircleBtn(
                        icon: Icons.remove_circle_outline_rounded,
                        size: 34,
                        tooltip: '删掉这句',
                        onTap: () => setState(() => _alts.removeAt(i).dispose()),
                      ),
                    ),
                  ],
                ),
              Align(
                alignment: Alignment.centerLeft,
                child: SecondaryButton(
                  label: '再加一句',
                  icon: Icons.add_rounded,
                  onTap: () => setState(() => _alts.add(TextEditingController())),
                ),
              ),
            ],
          ),
          Pressable(
            onTap: () => setState(() => _more = !_more),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
              child: Row(
                children: [
                  Text(
                    '高级',
                    style: TextStyle(fontSize: Tok.captionSize, color: t.label2),
                  ),
                  AnimatedRotation(
                    turns: _more ? .5 : 0,
                    duration: const Duration(milliseconds: 240),
                    child: Icon(Icons.expand_more_rounded, size: 18, color: t.label3),
                  ),
                ],
              ),
            ),
          ),
          if (_more)
            SheetSection(
              children: [
                LabeledField(
                  label: '说话示例',
                  controller: _example,
                  hint: '几段示范对话，模型会学语气',
                  minLines: 2,
                  maxLines: 12,
                  note: '用 {{char}} 代表角色、{{user}} 代表你。',
                ),
                LabeledField(label: '系统提示词', controller: _sys, minLines: 1, maxLines: 10),
                LabeledField(label: '历史后指令', controller: _post, minLines: 1, maxLines: 8, note: '每次都放在对话最后，提醒模型的话。'),
              ],
            ),
          if (_c.creatorNotes.trim().isNotEmpty || _c.creator.trim().isNotEmpty)
            SheetSection(
              title: '作者${_c.creator.trim().isEmpty ? '' : ' · ${_c.creator.trim()}'}',
              children: [
                Text(
                  _c.creatorNotes.trim().isEmpty ? '（没有留言）' : _c.creatorNotes.trim(),
                  style: TextStyle(fontSize: Tok.captionSize, color: t.label2, height: 1.55),
                ),
              ],
            ),
          SlotHost(
            slot: SlotId.characterPanel,
            ctx: {'characterId': _c.id},
          ),
          if (!_isNew && !_c.builtin)
            SheetSection(
              padding: 2,
              children: [
                ArmButton(
                  icon: Icons.delete_outline_rounded,
                  label: '删除这个角色',
                  armedLabel: '再点一次删除',
                  onConfirm: () {
                    final book = ref.read(bookProvider.notifier);
                    final i = ref.read(bookProvider).characters.indexOf(_c);
                    book.remove(_c.id);
                    Navigator.pop(context);
                    showToast(context, '已删除 ${_c.name}', action: '撤销', onAction: () => book.insertAt(i, _c));
                  },
                ),
              ],
            ),
        ],
      ),
    );
  }
}
