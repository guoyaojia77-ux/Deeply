import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/sheet.dart';
import '../../core/tokens.dart';
import '../../core/widgets.dart';
import '../../data/characters.dart';
import '../../data/chat_store.dart';
import '../../kernel/api.dart';
import 'memory_helpers.dart';
import 'profile_review_sheet.dart';

/// 打开档案编辑页（编辑 = commit ProfileOp，origin=user，可看历史版本、可撤销）。
Future<bool?> openProfileEditorSheet(
  BuildContext context, {
  required String scope,
  required String title,
}) => showAppSheet<bool>(
  context,
  (ctx, scroll) => _ProfileEditorSheet(hostContext: context, scope: scope, title: title, scroll: scroll),
  size: .86,
  avoidKeyboard: true,
);

class _ProfileEditorSheet extends ConsumerStatefulWidget {
  const _ProfileEditorSheet({
    required this.hostContext,
    required this.scope,
    required this.title,
    required this.scroll,
  });
  final BuildContext hostContext;
  final String scope;
  final String title;
  final ScrollController scroll;

  @override
  ConsumerState<_ProfileEditorSheet> createState() => _ProfileEditorSheetState();
}

class _ProfileEditorSheetState extends ConsumerState<_ProfileEditorSheet> {
  final _text = TextEditingController();
  Profile? _profile;
  bool _loading = true;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final store = memoryStoreOf(ref);
    final p = store == null ? null : await store.profile(widget.scope);
    if (!mounted) return;
    setState(() {
      _profile = p;
      _text.text = p?.text ?? '';
      _loading = false;
    });
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    final store = memoryStoreOf(ref);
    if (store == null) {
      showToast(context, '记忆存储还没开启');
      return;
    }
    final nextText = _text.text.trim();
    if (nextText.isEmpty) {
      showToast(context, '写点内容再保存');
      return;
    }
    if (_profile != null && nextText == _profile!.text.trim()) {
      Navigator.pop(context, false);
      return;
    }
    setState(() => _saving = true);
    try {
      final result = await store.commit(
        [ProfileOp(scope: widget.scope, text: nextText, basedOnVersion: _profile?.version ?? 0)],
        origin: 'user',
      );
      if (!mounted) return;
      if (result.rejected.isNotEmpty) {
        setState(() => _saving = false);
        showToast(context, '档案刚才有更新，请重新打开再保存');
        return;
      }
      final token = result.undoToken;
      final host = widget.hostContext;
      Navigator.pop(context, true);
      if (token != null && host.mounted) {
        showToast(
          host,
          '已更新「${widget.title}」',
          action: '撤销',
          onAction: () => undoMemoryCommit(host, store, token),
        );
      }
    } catch (_) {
      if (mounted) {
        setState(() => _saving = false);
        showToast(context, '没存好，再试一次');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final isChar = MemScope.kindOf(widget.scope) == 'character';
    final charId = isChar ? MemScope.idOf(widget.scope) : null;

    return Column(
      children: [
        SheetHeader(
          title: widget.title,
          trailing: [
            SecondaryButton(
              label: '历史版本',
              onTap: () async {
                final restored = await openProfileHistorySheet(context, scope: widget.scope, title: widget.title);
                if (restored == true && mounted) await _load();
              },
            ),
          ],
        ),
        Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : ListView(
                  controller: widget.scroll,
                  padding: const EdgeInsets.fromLTRB(Tok.pageInset, 0, Tok.pageInset, 16),
                  children: [
                    if (_profile != null)
                      Padding(
                        padding: const EdgeInsets.only(left: 4, bottom: 10),
                        child: Text(
                          '第 ${_profile!.version} 版 · ${originLabel(_profile!.origin)} · ${formatMemoryTime(context, _profile!.updatedAt)}',
                          style: t.sectionLabelStyle,
                        ),
                      ),
                    SheetSection(
                      children: [
                        TextField(
                          controller: _text,
                          minLines: 6,
                          maxLines: 14,
                          style: t.fieldStyle.copyWith(height: 1.55),
                          decoration: fieldDeco(context, '写下想让 AI 一直记住的核心信息…'),
                        ),
                      ],
                    ),
                    if (charId != null && charId.isNotEmpty)
                      SheetSection(
                        padding: 0,
                        children: [
                          SheetListRow(
                            icon: Icons.auto_awesome_outlined,
                            title: '从对话整理人设',
                            subtitle: '挑一段对话提炼变化，先对比再决定写不写',
                            onTap: () async {
                              await openProfileReviewSheet(context, characterId: charId);
                              if (mounted) await _load();
                            },
                          ),
                        ],
                      ),
                  ],
                ),
        ),
        SafeArea(
          top: false,
          child: ValueListenableBuilder<TextEditingValue>(
            valueListenable: _text,
            builder: (context, value, _) => BottomCapsuleBar(
              primaryLabel: _saving ? '保存中…' : '保存档案',
              onPrimary: _loading || _saving || value.text.trim().isEmpty ? null : _save,
            ),
          ),
        ),
      ],
    );
  }
}

/// 档案历史版本列表（可预览并恢复到任意一版 + 撤销）。
Future<bool?> openProfileHistorySheet(
  BuildContext context, {
  required String scope,
  required String title,
}) => showAppSheet<bool>(
  context,
  (ctx, scroll) => _ProfileHistorySheet(hostContext: context, scope: scope, title: title, scroll: scroll),
  size: .8,
);

class _ProfileHistorySheet extends ConsumerStatefulWidget {
  const _ProfileHistorySheet({
    required this.hostContext,
    required this.scope,
    required this.title,
    required this.scroll,
  });
  final BuildContext hostContext;
  final String scope;
  final String title;
  final ScrollController scroll;

  @override
  ConsumerState<_ProfileHistorySheet> createState() => _ProfileHistorySheetState();
}

class _ProfileHistorySheetState extends ConsumerState<_ProfileHistorySheet> {
  List<Profile> _versions = const [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final store = memoryStoreOf(ref);
    final list = store == null ? const <Profile>[] : await store.profileHistory(widget.scope);
    if (!mounted) return;
    setState(() {
      _versions = list;
      _loading = false;
    });
  }

  Future<void> _inspect(Profile version) async {
    final store = memoryStoreOf(ref);
    if (store == null) return;
    final latestVersion = _versions.isEmpty ? version.version : _versions.first.version;
    final isCurrent = version.version == latestVersion;
    final restore = await showAppSheet<bool>(
      context,
      (ctx, scroll) => Column(
        children: [
          SheetHeader(title: '第 ${version.version} 版'),
          Expanded(
            child: ListView(
              controller: scroll,
              padding: const EdgeInsets.fromLTRB(Tok.pageInset, 0, Tok.pageInset, 16),
              children: [
                Padding(
                  padding: const EdgeInsets.only(left: 4, bottom: 10),
                  child: Text(
                    '${originLabel(version.origin)} · ${formatMemoryTime(ctx, version.updatedAt)}',
                    style: Tok.of(ctx).sectionLabelStyle,
                  ),
                ),
                SheetSection(
                  children: [
                    SelectableText(
                      version.text,
                      style: Tok.of(ctx).fieldStyle.copyWith(height: 1.55),
                    ),
                  ],
                ),
              ],
            ),
          ),
          if (!isCurrent)
            SafeArea(
              top: false,
              child: BottomCapsuleBar(
                primaryLabel: '恢复为这一版',
                onPrimary: () => Navigator.pop(ctx, true),
              ),
            ),
        ],
      ),
      size: .72,
    );
    if (restore != true || !mounted) return;
    final result = await store.commit(
      [ProfileOp(scope: widget.scope, text: version.text, basedOnVersion: latestVersion)],
      origin: 'user',
    );
    if (!mounted) return;
    if (result.rejected.isNotEmpty) {
      showToast(context, '档案刚才有更新，请刷新再试');
      return;
    }
    final token = result.undoToken;
    final host = widget.hostContext;
    Navigator.pop(context, true);
    if (token != null && host.mounted) {
      showToast(
        host,
        '已恢复到第 ${version.version} 版',
        action: '撤销',
        onAction: () => undoMemoryCommit(host, store, token),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    return Column(
      children: [
        SheetHeader(title: '${widget.title} · 历史版本'),
        Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : ListView(
                  controller: widget.scroll,
                  padding: const EdgeInsets.fromLTRB(Tok.pageInset, 0, Tok.pageInset, 24),
                  children: [
                    if (_versions.isEmpty)
                      const MemoryEmptyCard(
                        icon: Icons.history_rounded,
                        message: '还没有历史版本，每次改动档案都会自动留一份底。',
                      )
                    else
                      SheetSection(
                        padding: 0,
                        children: [
                          for (var i = 0; i < _versions.length; i++) ...[
                            if (i > 0) Divider(height: .5, thickness: .5, indent: Tok.rowTextInset, color: t.sep),
                            SheetListRow(
                              icon: Icons.history_rounded,
                              title: i == 0 ? '第 ${_versions[i].version} 版（当前）' : '第 ${_versions[i].version} 版',
                              subtitle: _versions[i].text,
                              value: originLabel(_versions[i].origin),
                              onTap: () => _inspect(_versions[i]),
                            ),
                          ],
                        ],
                      ),
                  ],
                ),
        ),
      ],
    );
  }
}

/// 添加或编辑记忆卡（AddOp / UpdateOp，origin=user + 撤销）。
Future<bool?> openRecordEditorSheet(
  BuildContext context, {
  MemoryRecord? existing,
  required String defaultScope,
  String? fixedScope,
  String? fixedKind,
  bool requireTitle = false,
  String? headerTitle,
}) => showAppSheet<bool>(
  context,
  (ctx, scroll) => _RecordEditorSheet(
    hostContext: context,
    existing: existing,
    defaultScope: defaultScope,
    fixedScope: fixedScope,
    fixedKind: fixedKind,
    requireTitle: requireTitle,
    headerTitle: headerTitle,
    scroll: scroll,
  ),
  size: .78,
  avoidKeyboard: true,
);

class _RecordEditorSheet extends ConsumerStatefulWidget {
  const _RecordEditorSheet({
    required this.hostContext,
    this.existing,
    required this.defaultScope,
    this.fixedScope,
    this.fixedKind,
    required this.requireTitle,
    this.headerTitle,
    required this.scroll,
  });

  final BuildContext hostContext;
  final MemoryRecord? existing;
  final String defaultScope;
  final String? fixedScope;
  final String? fixedKind;
  final bool requireTitle;
  final String? headerTitle;
  final ScrollController scroll;

  @override
  ConsumerState<_RecordEditorSheet> createState() => _RecordEditorSheetState();
}

class _RecordEditorSheetState extends ConsumerState<_RecordEditorSheet> {
  late final _title = TextEditingController(text: widget.existing?.title ?? '');
  late final _text = TextEditingController(text: widget.existing?.text ?? '');
  late String _scope = widget.fixedScope ?? widget.existing?.scope ?? widget.defaultScope;
  late String _kind = widget.fixedKind ?? widget.existing?.kind ?? MemKind.fact;
  bool _saving = false;

  @override
  void dispose() {
    _title.dispose();
    _text.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    final store = memoryStoreOf(ref);
    if (store == null) {
      showToast(context, '记忆存储还没开启');
      return;
    }
    final title = _title.text.trim();
    final text = _text.text.trim();
    if (widget.requireTitle && title.isEmpty) {
      showToast(context, '给这条资料起个标题');
      return;
    }
    if (text.isEmpty) {
      showToast(context, '写点内容再保存');
      return;
    }
    setState(() => _saving = true);
    try {
      final existing = widget.existing;
      final op = existing == null
          ? AddOp(
              scope: _scope,
              kind: _kind,
              title: title.isEmpty ? null : title,
              text: text,
            )
          : UpdateOp(
              target: existing.id,
              title: title.isEmpty ? existing.title : title,
              text: text,
              kind: _kind,
            );
      final result = await store.commit([op], origin: 'user');
      if (!mounted) return;
      if (result.applied.isEmpty) {
        setState(() => _saving = false);
        showToast(context, '没存好，再试一次');
        return;
      }
      final token = result.undoToken;
      final host = widget.hostContext;
      Navigator.pop(context, true);
      if (token != null && host.mounted) {
        showToast(
          host,
          existing == null ? '已添加' : '已更新',
          action: '撤销',
          onAction: () => undoMemoryCommit(host, store, token),
        );
      }
    } catch (_) {
      if (mounted) {
        setState(() => _saving = false);
        showToast(context, '没存好，再试一次');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final characters = ref.watch(bookProvider).characters;
    final isEdit = widget.existing != null;
    final showScopePicker = !isEdit && widget.fixedScope == null;
    final showKindPicker = widget.fixedKind == null;

    final scopeOptions = <(String, String)>[
      (MemScope.user, '关于你'),
      for (final ch in characters) (MemScope.character(ch.id), '和 ${ch.name} 的'),
    ];
    if (!scopeOptions.any((item) => item.$1 == _scope)) {
      scopeOptions.add((_scope, scopeLabel(_scope, characters: characters)));
    }

    return Column(
      children: [
        SheetHeader(title: widget.headerTitle ?? (isEdit ? '编辑记忆' : '添加记忆')),
        Expanded(
          child: ListView(
            controller: widget.scroll,
            padding: const EdgeInsets.fromLTRB(Tok.pageInset, 0, Tok.pageInset, 16),
            children: [
              if (showScopePicker) ...[
                Padding(
                  padding: const EdgeInsets.only(left: 4, bottom: 8),
                  child: Text('记在哪里', style: t.sectionLabelStyle),
                ),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final (sc, label) in scopeOptions)
                      MemoryFilterChip(
                        label: label,
                        selected: _scope == sc,
                        onTap: () => setState(() => _scope = sc),
                      ),
                  ],
                ),
                const SizedBox(height: 16),
              ],
              if (showKindPicker) ...[
                Padding(
                  padding: const EdgeInsets.only(left: 4, bottom: 8),
                  child: Text('类型', style: t.sectionLabelStyle),
                ),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final k in memoryKindOrder)
                      MemoryFilterChip(
                        label: kindLabel(k),
                        selected: _kind == k,
                        onTap: () => setState(() => _kind = k),
                      ),
                  ],
                ),
                const SizedBox(height: 16),
              ],
              SheetSection(
                children: [
                  if (widget.requireTitle || _title.text.isNotEmpty || _kind == MemKind.setting) ...[
                    LabeledField(
                      label: widget.requireTitle ? '标题' : '标题（选填）',
                      controller: _title,
                      hint: widget.requireTitle ? '条目叫什么' : '简短标题，不填也可以',
                    ),
                  ],
                  TextField(
                    controller: _text,
                    minLines: 4,
                    maxLines: 10,
                    style: t.fieldStyle.copyWith(height: 1.5),
                    decoration: fieldDeco(context, widget.requireTitle ? '详细内容' : '想记住什么？'),
                  ),
                ],
              ),
            ],
          ),
        ),
        SafeArea(
          top: false,
          child: ValueListenableBuilder<TextEditingValue>(
            valueListenable: _text,
            builder: (context, value, _) => BottomCapsuleBar(
              primaryLabel: _saving ? '保存中…' : '保存',
              onPrimary: _saving || value.text.trim().isEmpty ? null : _save,
            ),
          ),
        ),
      ],
    );
  }
}

/// 记忆卡详情页（查看、编辑、置顶、看历史版本、归档、跳回原文）。
Future<bool?> openRecordDetailSheet(
  BuildContext context, {
  required MemoryRecord record,
  bool isLibraryEntry = false,
}) => showAppSheet<bool>(
  context,
  (ctx, scroll) => _RecordDetailSheet(
    hostContext: context,
    initial: record,
    isLibraryEntry: isLibraryEntry,
    scroll: scroll,
  ),
  size: .8,
);

class _RecordDetailSheet extends ConsumerStatefulWidget {
  const _RecordDetailSheet({
    required this.hostContext,
    required this.initial,
    required this.isLibraryEntry,
    required this.scroll,
  });
  final BuildContext hostContext;
  final MemoryRecord initial;
  final bool isLibraryEntry;
  final ScrollController scroll;

  @override
  ConsumerState<_RecordDetailSheet> createState() => _RecordDetailSheetState();
}

class _RecordDetailSheetState extends ConsumerState<_RecordDetailSheet> {
  late MemoryRecord _record = widget.initial;

  Future<void> _reload(String id) async {
    final store = memoryStoreOf(ref);
    final fresh = store == null ? null : await store.record(id);
    if (fresh != null && mounted) setState(() => _record = fresh);
  }

  Future<void> _togglePin() async {
    final store = memoryStoreOf(ref);
    if (store == null) return;
    final previousId = _record.id;
    final res = await toggleRecordPin(context, ref, _record);
    if (res == null || !mounted) return;
    if (res.newId != null) await _reload(res.newId!);
    if (!mounted) return;
    final token = res.undoToken;
    showToast(
      context,
      res.nextPinned ? '已置顶' : '已取消置顶',
      action: token == null ? null : '撤销',
      onAction: token == null
          ? null
          : () => undoMemoryCommit(
              context,
              store,
              token,
              onAfter: () {
                if (mounted) _reload(previousId);
              },
            ),
    );
  }

  Future<void> _archive() async {
    final store = memoryStoreOf(ref);
    if (store == null) return;
    final result = await store.commit(
      [ArchiveOp(target: _record.id, reason: '用户归档')],
      origin: 'user',
    );
    if (!mounted) return;
    final token = result.undoToken;
    final host = widget.hostContext;
    Navigator.pop(context, true);
    if (token != null && host.mounted) {
      showToast(
        host,
        '已归档',
        action: '撤销',
        onAction: () => undoMemoryCommit(host, store, token),
      );
    }
  }

  Future<void> _restoreArchived() async {
    final store = memoryStoreOf(ref);
    if (store == null) return;
    final result = await store.commit(
      [
        AddOp(
          scope: _record.scope,
          kind: _record.kind,
          title: _record.title,
          text: _record.text,
          importance: _record.importance,
          sources: _record.sources,
        ),
      ],
      origin: 'user',
    );
    if (!mounted) return;
    final token = result.undoToken;
    final host = widget.hostContext;
    Navigator.pop(context, true);
    if (token != null && host.mounted) {
      showToast(
        host,
        '已恢复到记忆库',
        action: '撤销',
        onAction: () => undoMemoryCommit(host, store, token),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final characters = ref.watch(bookProvider).characters;
    final chats = ref.watch(chatsProvider);
    final pinned = _record.pinned;
    final active = _record.status == 'active';
    final title = _record.title?.trim().isNotEmpty == true ? _record.title!.trim() : kindLabel(_record.kind);

    return PopScope(
      onPopInvokedWithResult: (_, _) {},
      child: Column(
        children: [
          SheetHeader(
            title: title,
            trailing: [
              if (pinned)
                Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: Icon(Icons.push_pin_rounded, size: Tok.rowIconSize, color: t.accent),
                ),
            ],
          ),
          Expanded(
            child: ListView(
              controller: widget.scroll,
              padding: const EdgeInsets.fromLTRB(Tok.pageInset, 0, Tok.pageInset, 24),
              children: [
                SheetSection(
                  children: [
                    SelectableText(
                      _record.text,
                      style: t.fieldStyle.copyWith(height: 1.55),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      '${kindLabel(_record.kind)} · ${scopeLabel(_record.scope, characters: characters, chats: chats)} · ${originLabel(_record.origin)} · ${formatMemoryTime(context, _record.createdAt)}',
                      style: t.sectionLabelStyle,
                    ),
                  ],
                ),
                if (_record.sources.isNotEmpty)
                  SheetSection(
                    title: '来源对话',
                    padding: 0,
                    children: [
                      for (var i = 0; i < _record.sources.length; i++) ...[
                        if (i > 0) Divider(height: .5, thickness: .5, indent: Tok.rowTextInset, color: t.sep),
                        Builder(
                          builder: (context) {
                            final src = _record.sources[i];
                            final chat = chats.where((c) => c.id == src.chatId).firstOrNull;
                            final label = chat == null ? '原对话' : chatNameOf(chat, characters);
                            return SheetListRow(
                              icon: Icons.chat_bubble_outline_rounded,
                              title: label,
                              subtitle: '点这里回到原文位置',
                              onTap: () => jumpToChatMessage(
                                context,
                                ref,
                                chatId: src.chatId,
                                msgId: src.msgIds.firstOrNull,
                              ),
                            );
                          },
                        ),
                      ],
                    ],
                  ),
                SheetSection(
                  padding: 0,
                  children: [
                    if (active) ...[
                      SheetListRow(
                        icon: Icons.edit_outlined,
                        title: '编辑内容',
                        onTap: () async {
                          final edited = await openRecordEditorSheet(
                            context,
                            existing: _record,
                            defaultScope: _record.scope,
                            fixedScope: widget.isLibraryEntry ? _record.scope : null,
                            fixedKind: widget.isLibraryEntry ? MemKind.setting : null,
                            requireTitle: widget.isLibraryEntry,
                            headerTitle: widget.isLibraryEntry ? '编辑条目' : '编辑记忆',
                          );
                          if (edited == true && context.mounted) Navigator.pop(context, true);
                        },
                      ),
                      Divider(height: .5, thickness: .5, indent: Tok.rowTextInset, color: t.sep),
                      SheetListRow(
                        icon: pinned ? Icons.push_pin_rounded : Icons.push_pin_outlined,
                        title: pinned ? '取消置顶' : '置顶这条记忆',
                        subtitle: '置顶后自动整理不会合并或归档它',
                        chevron: false,
                        onTap: _togglePin,
                      ),
                      Divider(height: .5, thickness: .5, indent: Tok.rowTextInset, color: t.sep),
                    ],
                    SheetListRow(
                      icon: Icons.history_rounded,
                      title: '历史版本',
                      onTap: () async {
                        final restored = await openRecordHistorySheet(context, record: _record);
                        if (restored == true && context.mounted) Navigator.pop(context, true);
                      },
                    ),
                    if (!active) ...[
                      Divider(height: .5, thickness: .5, indent: Tok.rowTextInset, color: t.sep),
                      SheetListRow(
                        icon: Icons.restore_rounded,
                        title: '恢复到记忆库',
                        chevron: false,
                        onTap: _restoreArchived,
                      ),
                    ],
                  ],
                ),
                if (active)
                  SheetSection(
                    padding: 2,
                    children: [
                      ArmButton(
                        icon: Icons.archive_outlined,
                        label: '归档这条记忆',
                        armedLabel: '再点一次归档',
                        onConfirm: _archive,
                      ),
                    ],
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 记忆卡版本链（store.history，新→旧，支持恢复任一历史版本 + 撤销）。
Future<bool?> openRecordHistorySheet(
  BuildContext context, {
  required MemoryRecord record,
}) => showAppSheet<bool>(
  context,
  (ctx, scroll) => _RecordHistorySheet(hostContext: context, record: record, scroll: scroll),
  size: .78,
);

class _RecordHistorySheet extends ConsumerStatefulWidget {
  const _RecordHistorySheet({required this.hostContext, required this.record, required this.scroll});
  final BuildContext hostContext;
  final MemoryRecord record;
  final ScrollController scroll;

  @override
  ConsumerState<_RecordHistorySheet> createState() => _RecordHistorySheetState();
}

class _RecordHistorySheetState extends ConsumerState<_RecordHistorySheet> {
  List<MemoryRecord> _chain = const [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final store = memoryStoreOf(ref);
    final chain = store == null ? const <MemoryRecord>[] : await store.history(widget.record.id);
    if (!mounted) return;
    setState(() {
      _chain = chain.isEmpty ? [widget.record] : chain;
      _loading = false;
    });
  }

  Future<void> _restore(MemoryRecord version) async {
    final store = memoryStoreOf(ref);
    if (store == null) return;
    final op = widget.record.status == 'active'
        ? UpdateOp(
            target: widget.record.id,
            title: version.title,
            text: version.text,
            kind: version.kind,
            importance: version.importance,
            sources: version.sources,
          )
        : AddOp(
            scope: version.scope,
            kind: version.kind,
            title: version.title,
            text: version.text,
            importance: version.importance,
            sources: version.sources,
          );
    final result = await store.commit([op], origin: 'user');
    if (!mounted) return;
    final token = result.undoToken;
    final host = widget.hostContext;
    Navigator.pop(context, true);
    if (token != null && host.mounted) {
      showToast(
        host,
        '已恢复为这个版本',
        action: '撤销',
        onAction: () => undoMemoryCommit(host, store, token),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    return Column(
      children: [
        SheetHeader(
          title: '历史版本',
          trailing: [
            CircleBtn(icon: Icons.close_rounded, tooltip: '关闭', onTap: () => Navigator.pop(context)),
          ],
        ),
        Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : ListView(
                  controller: widget.scroll,
                  padding: const EdgeInsets.fromLTRB(Tok.pageInset, 0, Tok.pageInset, 24),
                  children: [
                    if (_chain.length <= 1)
                      const MemoryEmptyCard(
                        icon: Icons.history_rounded,
                        message: '这条记忆还没有更早的历史版本，每次修改都会保留旧底稿。',
                      )
                    else
                      SheetSection(
                        padding: 0,
                        children: [
                          for (var i = 0; i < _chain.length; i++) ...[
                            if (i > 0) Divider(height: .5, thickness: .5, indent: Tok.rowTextInset, color: t.sep),
                            SheetListRow(
                              icon: Icons.history_rounded,
                              title: i == 0 ? '当前版本' : formatMemoryTime(context, _chain[i].createdAt),
                              subtitle: _chain[i].text,
                              value: originLabel(_chain[i].origin),
                              onTap: i == 0
                                  ? null
                                  : () async {
                                      final ok = await showAppSheet<bool>(
                                        context,
                                        (ctx, scroll) => Column(
                                          children: [
                                            SheetHeader(title: formatMemoryTime(ctx, _chain[i].createdAt)),
                                            Expanded(
                                              child: ListView(
                                                controller: scroll,
                                                padding: const EdgeInsets.fromLTRB(Tok.pageInset, 0, Tok.pageInset, 16),
                                                children: [
                                                  SheetSection(
                                                    children: [
                                                      SelectableText(
                                                        _chain[i].text,
                                                        style: Tok.of(ctx).fieldStyle.copyWith(height: 1.55),
                                                      ),
                                                    ],
                                                  ),
                                                ],
                                              ),
                                            ),
                                            SafeArea(
                                              top: false,
                                              child: BottomCapsuleBar(
                                                primaryLabel: '恢复为这一版',
                                                onPrimary: () => Navigator.pop(ctx, true),
                                              ),
                                            ),
                                          ],
                                        ),
                                        size: .65,
                                      );
                                      if (ok == true) await _restore(_chain[i]);
                                    },
                            ),
                          ],
                        ],
                      ),
                  ],
                ),
        ),
      ],
    );
  }
}

/// 章节详情页（展示整章摘要 + 一键回到原文位置）。
Future<void> openEpisodeDetailSheet(
  BuildContext context, {
  required Episode episode,
  required String chatTitle,
  required int chapterIndex,
}) => showAppSheet<void>(
  context,
  (ctx, scroll) => Consumer(
    builder: (ctx, ref, _) {
      final t = Tok.of(ctx);
      final jumpMsg = episode.fromMsgId.isNotEmpty ? episode.fromMsgId : episode.toMsgId;
      return Column(
        children: [
          SheetHeader(title: episode.legacy ? '旧版摘要' : '第 $chapterIndex 章'),
          Expanded(
            child: ListView(
              controller: scroll,
              padding: const EdgeInsets.fromLTRB(Tok.pageInset, 0, Tok.pageInset, 16),
              children: [
                SheetSection(
                  children: [
                    SelectableText(episode.text, style: t.fieldStyle.copyWith(height: 1.6)),
                    const SizedBox(height: 10),
                    Text(
                      '$chatTitle · ${formatMemoryTime(ctx, episode.createdAt)}${episode.legacy ? ' · 旧版迁入' : ''}',
                      style: t.sectionLabelStyle,
                    ),
                  ],
                ),
              ],
            ),
          ),
          SafeArea(
            top: false,
            child: BottomCapsuleBar(
              primaryLabel: '回到这段原文',
              primaryIcon: Icons.chat_bubble_outline_rounded,
              onPrimary: () => jumpToChatMessage(ctx, ref, chatId: episode.chatId, msgId: jumpMsg),
            ),
          ),
        ],
      );
    },
  ),
  size: .74,
);
