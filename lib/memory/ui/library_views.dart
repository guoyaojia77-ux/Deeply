import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../chat/attach.dart';
import '../../core/sheet.dart';
import '../../core/swipe_actions.dart';
import '../../core/tokens.dart';
import '../../core/widgets.dart';
import '../../data/characters.dart';
import '../../data/models.dart';
import '../../kernel/api.dart';
import '../../kernel/kernel.dart';
import 'memory_detail_sheets.dart';
import 'memory_helpers.dart';

/// 知识库标签页内容（新建、查看、导入文本、改名、绑定角色、设为默认、归档）。
class LibraryTabView extends ConsumerWidget {
  const LibraryTabView({
    super.key,
    required this.libraries,
    required this.entryCounts,
    required this.onRefresh,
  });

  final List<Library> libraries;
  final Map<String, int> entryCounts;
  final VoidCallback onRefresh;

  String _summaryOf(Library lib, List<Character> characters) {
    final count = entryCounts[lib.id] ?? 0;
    final tags = <String>['$count 条'];
    if (lib.isDefault) tags.add('默认全部对话');
    if (lib.characterIds.isNotEmpty) {
      final names = [
        for (final id in lib.characterIds) characterNameOf(characters, id),
      ];
      tags.add('已绑定 ${names.join('、')}');
    }
    return tags.join(' · ');
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Tok.of(context);
    final characters = ref.watch(bookProvider).characters;
    final store = memoryStoreOf(ref);

    if (libraries.isEmpty) {
      return const MemoryEmptyCard(
        icon: Icons.menu_book_outlined,
        message: '把世界观、人物设定或参考资料放进知识库，聊天时会自动查着用。',
      );
    }

    return SheetSection(
      padding: 0,
      children: [
        for (var i = 0; i < libraries.length; i++) ...[
          if (i > 0) Divider(height: .5, thickness: .5, indent: Tok.rowTextInset, color: t.sep),
          ClipRRect(
            key: ValueKey('lib-${libraries[i].id}'),
            borderRadius: BorderRadius.circular(t.cardCorner),
            child: SwipeActions(
              leftOnly: true,
              actions: [
                SwipeAction(
                  icon: Icons.archive_outlined,
                  label: '归档',
                  color: t.seal,
                  onTap: () async {
                    if (store == null) return;
                    final lib = libraries[i];
                    await store.archiveLibrary(lib.id);
                    onRefresh();
                    if (context.mounted) showToast(context, '已归档《${lib.name}》');
                  },
                ),
              ],
              child: SheetListRow(
                icon: Icons.menu_book_outlined,
                title: libraries[i].name,
                subtitle: _summaryOf(libraries[i], characters),
                onTap: () async {
                  await openLibraryDetailSheet(context, library: libraries[i]);
                  onRefresh();
                },
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// 新建知识库弹层。
Future<Library?> openCreateLibrarySheet(BuildContext context) => showAppSheet<Library>(
  context,
  (ctx, scroll) => _CreateLibrarySheet(scroll: scroll),
  size: .56,
  avoidKeyboard: true,
);

class _CreateLibrarySheet extends ConsumerStatefulWidget {
  const _CreateLibrarySheet({required this.scroll});
  final ScrollController scroll;

  @override
  ConsumerState<_CreateLibrarySheet> createState() => _CreateLibrarySheetState();
}

class _CreateLibrarySheetState extends ConsumerState<_CreateLibrarySheet> {
  final _name = TextEditingController();
  bool _isDefault = false;
  bool _saving = false;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _create() async {
    if (_saving) return;
    final store = memoryStoreOf(ref);
    if (store == null) {
      showToast(context, '记忆存储还没开启');
      return;
    }
    final name = _name.text.trim();
    if (name.isEmpty) {
      showToast(context, '给知识库起个名字');
      return;
    }
    setState(() => _saving = true);
    try {
      final saved = await store.saveLibrary(
        Library(
          id: 'lib_${newId()}',
          name: name,
          createdAt: DateTime.now(),
          isDefault: _isDefault,
        ),
      );
      if (mounted) Navigator.pop(context, saved);
    } catch (_) {
      if (mounted) {
        setState(() => _saving = false);
        showToast(context, '没建好，再试一次');
      }
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    children: [
      const SheetHeader(title: '新建知识库'),
      Expanded(
        child: ListView(
          controller: widget.scroll,
          padding: const EdgeInsets.fromLTRB(Tok.pageInset, 0, Tok.pageInset, 16),
          children: [
            SheetSection(
              children: [
                TextField(
                  controller: _name,
                  style: Tok.of(context).fieldStyle,
                  decoration: fieldDeco(context, '知识库名字，比如：世界观、常用资料'),
                ),
              ],
            ),
            SheetSection(
              padding: 0,
              children: [
                SheetListRow(
                  icon: Icons.public_rounded,
                  title: '设为默认',
                  subtitle: '所有对话都会自动查这个知识库',
                  chevron: false,
                  trailing: AppSwitch(
                    value: _isDefault,
                    onChanged: (v) => setState(() => _isDefault = v),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
      SafeArea(
        top: false,
        child: ValueListenableBuilder<TextEditingValue>(
          valueListenable: _name,
          builder: (context, value, _) => BottomCapsuleBar(
            primaryLabel: _saving ? '创建中…' : '创建知识库',
            onPrimary: _saving || value.text.trim().isEmpty ? null : _create,
          ),
        ),
      ),
    ],
  );
}

/// 知识库详情页：改名、绑定角色、设为默认、条目列表、添加/导入文本、归档。
Future<void> openLibraryDetailSheet(BuildContext context, {required Library library}) => showAppSheet<void>(
  context,
  (ctx, scroll) => _LibraryDetailSheet(hostContext: context, initial: library, scroll: scroll),
  size: .9,
);

class _LibraryDetailSheet extends ConsumerStatefulWidget {
  const _LibraryDetailSheet({required this.hostContext, required this.initial, required this.scroll});
  final BuildContext hostContext;
  final Library initial;
  final ScrollController scroll;

  @override
  ConsumerState<_LibraryDetailSheet> createState() => _LibraryDetailSheetState();
}

class _LibraryDetailSheetState extends ConsumerState<_LibraryDetailSheet> {
  late Library _lib = widget.initial;
  List<MemoryRecord> _entries = const [];
  bool _loading = true;
  StreamSubscription<MemoryChange>? _sub;
  Disposer? _eventCancel;

  @override
  void initState() {
    super.initState();
    _bindListeners();
    _load();
  }

  void _bindListeners() {
    final kernel = ref.read(kernelProvider);
    final store = kernel.caps.get<MemoryStore>(MemCap.store);
    _sub = store?.changes.listen((_) {
      if (mounted) _load();
    });
    _eventCancel = kernel.events.on(MemEv.changed, (_) {
      if (mounted) _load();
      return null;
    }, owner: 'builtin.memory.ui.library');
  }

  @override
  void dispose() {
    _sub?.cancel();
    _eventCancel?.call();
    super.dispose();
  }

  Future<void> _load() async {
    final store = memoryStoreOf(ref);
    if (store == null) {
      if (mounted) setState(() => _loading = false);
      return;
    }
    final libs = await store.libraries();
    final fresh = libs.where((l) => l.id == _lib.id).firstOrNull;
    final records = await store.records(scopes: {MemScope.library(_lib.id)}, status: 'active');
    if (!mounted) return;
    setState(() {
      if (fresh != null) _lib = fresh;
      _entries = records;
      _loading = false;
    });
  }

  Future<void> _saveMeta(Library next, {String? toast}) async {
    final store = memoryStoreOf(ref);
    if (store == null) return;
    try {
      final saved = await store.saveLibrary(next);
      if (!mounted) return;
      setState(() => _lib = saved);
      if (toast != null) showToast(context, toast);
    } catch (_) {
      if (mounted) showToast(context, '没改好，再试一次');
    }
  }

  Future<void> _rename() async {
    final name = await showAppSheet<String>(
      context,
      (ctx, scroll) => _RenameLibrarySheet(initial: _lib.name, scroll: scroll),
      size: .46,
      avoidKeyboard: true,
    );
    if (name == null || name == _lib.name || !mounted) return;
    await _saveMeta(
      Library(
        id: _lib.id,
        name: name,
        createdAt: _lib.createdAt,
        characterIds: _lib.characterIds,
        isDefault: _lib.isDefault,
      ),
      toast: '已改名为《$name》',
    );
  }

  Future<void> _bindCharacters() async {
    final characters = ref.read(bookProvider).characters;
    final picked = await showAppSheet<List<String>>(
      context,
      (ctx, scroll) => _CharacterBindSheet(
        characters: characters,
        initialIds: _lib.characterIds,
        scroll: scroll,
      ),
      size: .68,
    );
    if (picked == null || !mounted) return;
    await _saveMeta(
      Library(
        id: _lib.id,
        name: _lib.name,
        createdAt: _lib.createdAt,
        characterIds: picked,
        isDefault: _lib.isDefault,
      ),
      toast: picked.isEmpty ? '已取消角色绑定' : '已更新绑定角色',
    );
  }

  Future<void> _archiveLibrary() async {
    final store = memoryStoreOf(ref);
    if (store == null) return;
    await store.archiveLibrary(_lib.id);
    if (!mounted) return;
    final host = widget.hostContext;
    Navigator.pop(context);
    if (host.mounted) showToast(host, '已归档《${_lib.name}》');
  }

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final characters = ref.watch(bookProvider).characters;
    final store = memoryStoreOf(ref);
    final boundText = _lib.characterIds.isEmpty
        ? '未绑定'
        : [for (final id in _lib.characterIds) characterNameOf(characters, id)].join('、');

    final sorted = [..._entries]
      ..sort((a, b) {
        final ap = a.pinned ? 0 : 1;
        final bp = b.pinned ? 0 : 1;
        if (ap != bp) return ap.compareTo(bp);
        return b.createdAt.compareTo(a.createdAt);
      });

    return Column(
      children: [
        SheetHeader(
          title: _lib.name,
          trailing: [
            SecondaryButton(label: '改名', onTap: _rename),
          ],
        ),
        Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : ListView(
                  controller: widget.scroll,
                  padding: const EdgeInsets.fromLTRB(Tok.pageInset, 0, Tok.pageInset, 24),
                  children: [
                    SheetSection(
                      title: '怎么用',
                      padding: 0,
                      children: [
                        SheetListRow(
                          icon: Icons.public_rounded,
                          title: '设为默认',
                          subtitle: '打开后，所有对话都会自动查这个知识库',
                          chevron: false,
                          trailing: AppSwitch(
                            value: _lib.isDefault,
                            onChanged: (v) => _saveMeta(
                              Library(
                                id: _lib.id,
                                name: _lib.name,
                                createdAt: _lib.createdAt,
                                characterIds: _lib.characterIds,
                                isDefault: v,
                              ),
                            ),
                          ),
                        ),
                        Divider(height: .5, thickness: .5, indent: Tok.rowTextInset, color: t.sep),
                        SheetListRow(
                          icon: Icons.people_outline_rounded,
                          title: '绑定角色',
                          subtitle: '和这些角色聊天时自动查这个知识库',
                          value: boundText,
                          onTap: _bindCharacters,
                        ),
                      ],
                    ),
                    if (sorted.isEmpty)
                      const Padding(
                        padding: EdgeInsets.only(bottom: 24),
                        child: MemoryEmptyCard(
                          icon: Icons.description_outlined,
                          message: '这里还没有条目，可以点下方手动添加，或者直接导入一大段文字。',
                        ),
                      )
                    else
                      SheetSection(
                        title: '条目（${sorted.length}）',
                        padding: 0,
                        children: [
                          for (var i = 0; i < sorted.length; i++) ...[
                            if (i > 0) Divider(height: .5, thickness: .5, indent: Tok.rowTextInset, color: t.sep),
                            Builder(
                              builder: (context) {
                                final item = sorted[i];
                                final pinned = item.pinned;
                                return ClipRRect(
                                  key: ValueKey('kb-rec-${item.id}'),
                                  borderRadius: BorderRadius.circular(t.cardCorner),
                                  child: SwipeActions(
                                    leftOnly: true,
                                    actions: [
                                      SwipeAction(
                                        icon: pinned ? Icons.push_pin_rounded : Icons.push_pin_outlined,
                                        label: pinned ? '取消置顶' : '置顶',
                                        color: t.accent,
                                        onTap: () async {
                                          if (store == null) return;
                                          final res = await toggleRecordPin(context, ref, item);
                                          if (res == null || !context.mounted) return;
                                          await _load();
                                          if (!context.mounted) return;
                                          final token = res.undoToken;
                                          showToast(
                                            context,
                                            res.nextPinned ? '已置顶' : '已取消置顶',
                                            action: token == null ? null : '撤销',
                                            onAction: token == null
                                                ? null
                                                : () => undoMemoryCommit(context, store, token, onAfter: _load),
                                          );
                                        },
                                      ),
                                      SwipeAction(
                                        icon: Icons.archive_outlined,
                                        label: '归档',
                                        color: t.seal,
                                        onTap: () async {
                                          if (store == null) return;
                                          final res = await store.commit(
                                            [ArchiveOp(target: item.id, reason: '用户归档')],
                                            origin: 'user',
                                          );
                                          await _load();
                                          if (!context.mounted) return;
                                          final token = res.undoToken;
                                          showToast(
                                            context,
                                            '已归档',
                                            action: token == null ? null : '撤销',
                                            onAction: token == null
                                                ? null
                                                : () => undoMemoryCommit(context, store, token, onAfter: _load),
                                          );
                                        },
                                      ),
                                    ],
                                    child: SheetListRow(
                                      icon: pinned ? Icons.push_pin_rounded : Icons.description_outlined,
                                      title: item.title?.trim().isNotEmpty == true ? item.title!.trim() : item.text,
                                      subtitle: item.text,
                                      value: pinned ? '已置顶' : null,
                                      onTap: () async {
                                        final changed = await openRecordDetailSheet(
                                          context,
                                          record: item,
                                          isLibraryEntry: true,
                                        );
                                        if (changed == true && mounted) await _load();
                                      },
                                    ),
                                  ),
                                );
                              },
                            ),
                          ],
                        ],
                      ),
                    SheetSection(
                      padding: 2,
                      foot: '归档后不再参与聊天检索，里面的旧条目仍保留底稿。',
                      children: [
                        ArmButton(
                          icon: Icons.archive_outlined,
                          label: '归档这个知识库',
                          armedLabel: '再点一次归档',
                          onConfirm: _archiveLibrary,
                        ),
                      ],
                    ),
                  ],
                ),
        ),
        SafeArea(
          top: false,
          child: BottomCapsuleBar(
            secondaryLabel: '导入文本',
            secondaryIcon: Icons.upload_file_outlined,
            onSecondary: () async {
              final imported = await openImportTextSheet(context, library: _lib);
              if (imported == true && mounted) await _load();
            },
            primaryLabel: '添加条目',
            primaryIcon: Icons.add_rounded,
            onPrimary: () async {
              final added = await openRecordEditorSheet(
                context,
                defaultScope: MemScope.library(_lib.id),
                fixedScope: MemScope.library(_lib.id),
                fixedKind: MemKind.setting,
                requireTitle: true,
                headerTitle: '添加条目',
              );
              if (added == true && mounted) await _load();
            },
          ),
        ),
      ],
    );
  }
}

class _RenameLibrarySheet extends StatefulWidget {
  const _RenameLibrarySheet({required this.initial, required this.scroll});
  final String initial;
  final ScrollController scroll;

  @override
  State<_RenameLibrarySheet> createState() => _RenameLibrarySheetState();
}

class _RenameLibrarySheetState extends State<_RenameLibrarySheet> {
  late final _ctrl = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Column(
    children: [
      const SheetHeader(title: '修改知识库名字'),
      Expanded(
        child: ListView(
          controller: widget.scroll,
          padding: const EdgeInsets.fromLTRB(Tok.pageInset, 0, Tok.pageInset, 16),
          children: [
            SheetSection(
              children: [
                TextField(
                  controller: _ctrl,
                  style: Tok.of(context).fieldStyle,
                  decoration: fieldDeco(context, '输入新名字'),
                ),
              ],
            ),
          ],
        ),
      ),
      SafeArea(
        top: false,
        child: ValueListenableBuilder<TextEditingValue>(
          valueListenable: _ctrl,
          builder: (context, value, _) => BottomCapsuleBar(
            primaryLabel: '保存名字',
            onPrimary: value.text.trim().isEmpty ? null : () => Navigator.pop(context, value.text.trim()),
          ),
        ),
      ),
    ],
  );
}

class _CharacterBindSheet extends StatefulWidget {
  const _CharacterBindSheet({
    required this.characters,
    required this.initialIds,
    required this.scroll,
  });
  final List<Character> characters;
  final List<String> initialIds;
  final ScrollController scroll;

  @override
  State<_CharacterBindSheet> createState() => _CharacterBindSheetState();
}

class _CharacterBindSheetState extends State<_CharacterBindSheet> {
  late final _selected = <String>{...widget.initialIds};

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    return Column(
      children: [
        const SheetHeader(title: '绑定角色'),
        Expanded(
          child: ListView(
            controller: widget.scroll,
            padding: const EdgeInsets.fromLTRB(Tok.pageInset, 0, Tok.pageInset, 16),
            children: [
              if (widget.characters.isEmpty)
                const MemoryEmptyCard(
                  icon: Icons.people_outline_rounded,
                  message: '还没有角色，新建角色后就可以把知识库绑到 TA 身上。',
                )
              else
                SheetSection(
                  padding: 0,
                  foot: '选中的角色在聊天时会自动查这个知识库。',
                  children: [
                    for (var i = 0; i < widget.characters.length; i++) ...[
                      if (i > 0) Divider(height: .5, thickness: .5, indent: Tok.rowTextInset, color: t.sep),
                      SheetListRow(
                        icon: Icons.person_outline_rounded,
                        title: widget.characters[i].name,
                        selected: _selected.contains(widget.characters[i].id),
                        selectionPill: true,
                        chevron: false,
                        onTap: () => setState(() {
                          final id = widget.characters[i].id;
                          if (!_selected.remove(id)) _selected.add(id);
                        }),
                      ),
                    ],
                  ],
                ),
            ],
          ),
        ),
        SafeArea(
          top: false,
          child: BottomCapsuleBar(
            primaryLabel: '保存绑定',
            onPrimary: () => Navigator.pop(context, [..._selected]),
          ),
        ),
      ],
    );
  }
}

/// 导入文本到知识库（支持直接粘贴文本，也支持从本机挑文件）。
Future<bool?> openImportTextSheet(BuildContext context, {required Library library}) => showAppSheet<bool>(
  context,
  (ctx, scroll) => _ImportTextSheet(hostContext: context, library: library, scroll: scroll),
  size: .82,
  avoidKeyboard: true,
);

class _ImportTextSheet extends ConsumerStatefulWidget {
  const _ImportTextSheet({required this.hostContext, required this.library, required this.scroll});
  final BuildContext hostContext;
  final Library library;
  final ScrollController scroll;

  @override
  ConsumerState<_ImportTextSheet> createState() => _ImportTextSheetState();
}

class _ImportTextSheetState extends ConsumerState<_ImportTextSheet> {
  final _title = TextEditingController();
  final _content = TextEditingController();
  bool _importing = false;

  @override
  void dispose() {
    _title.dispose();
    _content.dispose();
    super.dispose();
  }

  Future<void> _pickFile() async {
    try {
      final files = await FilePicker.pickFiles();
      if (files.isEmpty || !mounted) return;
      final file = files.first;
      final bytes = await file.readAsBytes();
      final att = await readAttachment(bytes, file.name);
      if (!mounted) return;
      if (_title.text.trim().isEmpty) {
        _title.text = file.name.replaceFirst(RegExp(r'\.[^.]+$'), '');
      }
      _content.text = att.text;
      setState(() {});
    } catch (e) {
      if (mounted) showToast(context, e is AttachError ? e.message : '没能读这个文件');
    }
  }

  Future<void> _import() async {
    if (_importing) return;
    final store = memoryStoreOf(ref);
    if (store == null) {
      showToast(context, '记忆存储还没开启');
      return;
    }
    final fallback = _title.text.trim().isEmpty ? widget.library.name : _title.text.trim();
    final entries = parseImportedEntries(_content.text, fallbackTitle: fallback);
    if (entries.isEmpty) {
      showToast(context, '先贴一段文字或选一个文件');
      return;
    }
    setState(() => _importing = true);
    try {
      final scope = MemScope.library(widget.library.id);
      final ops = [
        for (final entry in entries)
          AddOp(scope: scope, kind: MemKind.setting, title: entry.title, text: entry.text),
      ];
      final result = await store.commit(ops, origin: 'user');
      if (!mounted) return;
      final token = result.undoToken;
      final count = result.applied.length;
      final host = widget.hostContext;
      Navigator.pop(context, true);
      if (token != null && host.mounted) {
        showToast(
          host,
          '已导入 $count 条到《${widget.library.name}》',
          action: '撤销',
          onAction: () => undoMemoryCommit(host, store, token),
        );
      }
    } catch (_) {
      if (mounted) {
        setState(() => _importing = false);
        showToast(context, '导入没成功，再试一次');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final fallback = _title.text.trim().isEmpty ? widget.library.name : _title.text.trim();
    final preview = parseImportedEntries(_content.text, fallbackTitle: fallback);

    return Column(
      children: [
        SheetHeader(
          title: '导入文本',
          trailing: [
            SecondaryButton(label: '选文件', icon: Icons.folder_open_outlined, onTap: _pickFile),
          ],
        ),
        Expanded(
          child: ListView(
            controller: widget.scroll,
            padding: const EdgeInsets.fromLTRB(Tok.pageInset, 0, Tok.pageInset, 16),
            children: [
              SheetSection(
                foot: '支持直接粘贴文档，带「# 标题」或空行分段会自动拆成多条，聊天时更容易查准。',
                children: [
                  LabeledField(
                    label: '默认标题（选填）',
                    controller: _title,
                    hint: '文本里没写标题时用这个名字',
                  ),
                  TextField(
                    controller: _content,
                    minLines: 6,
                    maxLines: 14,
                    style: t.fieldStyle.copyWith(height: 1.5),
                    decoration: fieldDeco(context, '把设定、笔记或资料贴在这里…'),
                    onChanged: (_) => setState(() {}),
                  ),
                ],
              ),
              if (preview.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(left: 4),
                  child: Text('将整理成 ${preview.length} 条写入《${widget.library.name}》', style: t.sectionLabelStyle),
                ),
            ],
          ),
        ),
        SafeArea(
          top: false,
          child: BottomCapsuleBar(
            primaryLabel: _importing
                ? '导入中…'
                : preview.isEmpty
                ? '导入到知识库'
                : '导入 ${preview.length} 条',
            onPrimary: _importing || preview.isEmpty ? null : _import,
          ),
        ),
      ],
    );
  }
}
