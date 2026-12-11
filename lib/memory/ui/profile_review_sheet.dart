import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/seg.dart';
import '../../core/sheet.dart';
import '../../core/tokens.dart';
import '../../core/widgets.dart';
import '../../data/characters.dart';
import '../../data/chat_store.dart';
import '../../data/models.dart';
import '../../kernel/api.dart';
import '../../kernel/builtin/common.dart' show ChatMemoryPipeline, memoryPipelineKey;
import '../../kernel/kernel.dart';
import 'memory_helpers.dart';
import 'profile_diff.dart';

/// 「从对话整理人设」：选对话 → 通过 MemCap.consolidate 跑 reason=profile →
/// 只取 ProfileOp 显示前后对比（逐段高亮）→ 写入 / 放弃。
Future<void> openProfileReviewSheet(BuildContext context, {required String characterId}) => showAppSheet<void>(
  context,
  (ctx, scroll) => _ProfileReviewSheet(hostContext: context, characterId: characterId, scroll: scroll),
  size: .88,
  avoidKeyboard: true,
);

enum _ReviewStage { pickChat, loading, diff, noChange, error }

class _ProfileReviewSheet extends ConsumerStatefulWidget {
  const _ProfileReviewSheet({required this.hostContext, required this.characterId, required this.scroll});
  final BuildContext hostContext;
  final String characterId;
  final ScrollController scroll;

  @override
  ConsumerState<_ProfileReviewSheet> createState() => _ProfileReviewSheetState();
}

class _ProfileReviewSheetState extends ConsumerState<_ProfileReviewSheet> {
  _ReviewStage _stage = _ReviewStage.pickChat;
  String? _selectedChatId;
  String _beforeText = '';
  int _basedOnVersion = 0;
  String _proposedText = '';
  bool _onlyChanges = false;
  bool _editing = false;
  bool _committing = false;
  String? _errorText;
  int _runToken = 0;
  late final _editCtrl = TextEditingController();

  @override
  void dispose() {
    _editCtrl.dispose();
    super.dispose();
  }

  List<Chat> _eligibleChats(List<Chat> all) => [
    for (final chat in all)
      if (chat.characterId == widget.characterId &&
          chat.messages.any((m) => m.error == null && m.content.trim().isNotEmpty))
        chat,
  ];

  Future<void> _runConsolidate(Chat chat) async {
    final consolidator = memoryConsolidatorOf(ref);
    final pipeline = ref.read(kernelProvider).caps.get<ChatMemoryPipeline>(memoryPipelineKey);
    if (consolidator == null || pipeline == null) {
      setState(() {
        _stage = _ReviewStage.error;
        _errorText = consolidator == null ? '记忆整理功能还没开启' : '记忆管线插件已停用，没法整理人设';
      });
      return;
    }
    final store = memoryStoreOf(ref);
    final token = ++_runToken;
    setState(() {
      _stage = _ReviewStage.loading;
      _errorText = null;
      _editing = false;
    });

    try {
      final scope = MemScope.character(widget.characterId);
      final currentProfile = store == null ? null : await store.profile(scope);
      final userProfile = store == null || chat.mode == 'rp' ? null : await store.profile(MemScope.user);
      final related = store == null ? const <MemoryRecord>[] : await store.records(scopes: {scope});
      final msgs = <({String id, String role, String text})>[
        for (final m in chat.messages)
          if (m.error == null && m.content.trim().isNotEmpty) (id: m.id, role: m.role, text: m.content.trim()),
      ];
      final route = pipeline.routeFor(chat);
      final request = ConsolidateRequest(
        chatId: chat.id,
        mode: chat.mode,
        characterId: widget.characterId,
        reason: 'profile',
        messages: msgs,
        related: related,
        profiles: [
          ?currentProfile,
          ?userProfile,
        ],
        source: route.source,
        provider: route.provider,
        model: route.model,
      );

      final result = await consolidator.consolidate(request);
      if (!mounted || token != _runToken) return;
      if (result.error != null && result.error!.trim().isNotEmpty) {
        setState(() {
          _stage = _ReviewStage.error;
          _errorText = result.error!.trim();
        });
        return;
      }

      // 只取 ProfileOp（优先匹配当前角色作用域）
      final profileOps = result.ops.whereType<ProfileOp>().toList();
      final matched = profileOps.where((op) => op.scope == scope).firstOrNull ?? profileOps.firstOrNull;
      final before = currentProfile?.text ?? '';
      if (matched == null || matched.text.trim().isEmpty || matched.text.trim() == before.trim()) {
        setState(() {
          _beforeText = before;
          _basedOnVersion = currentProfile?.version ?? 0;
          _stage = _ReviewStage.noChange;
        });
        return;
      }

      final proposed = matched.text.trim();
      _editCtrl.text = proposed;
      setState(() {
        _beforeText = before;
        _basedOnVersion = currentProfile?.version ?? matched.basedOnVersion;
        _proposedText = proposed;
        _stage = _ReviewStage.diff;
      });
    } catch (e) {
      if (!mounted || token != _runToken) return;
      setState(() {
        _stage = _ReviewStage.error;
        _errorText = '$e';
      });
    }
  }

  Future<void> _commitProfile(String charName) async {
    if (_committing) return;
    final store = memoryStoreOf(ref);
    if (store == null) {
      showToast(context, '记忆存储还没开启');
      return;
    }
    final text = (_editing ? _editCtrl.text : _proposedText).trim();
    if (text.isEmpty) {
      showToast(context, '档案内容不能为空');
      return;
    }
    setState(() => _committing = true);
    try {
      final scope = MemScope.character(widget.characterId);
      final result = await store.commit(
        [ProfileOp(scope: scope, text: text, basedOnVersion: _basedOnVersion)],
        origin: 'user',
        chatId: _selectedChatId,
      );
      if (!mounted) return;
      if (result.rejected.isNotEmpty) {
        setState(() => _committing = false);
        showToast(context, '档案刚才被改过，请重新整理一次');
        return;
      }
      final undoToken = result.undoToken;
      final host = widget.hostContext;
      Navigator.pop(context);
      if (undoToken != null && host.mounted) {
        showToast(
          host,
          '已更新 $charName 的档案',
          action: '撤销',
          onAction: () => undoMemoryCommit(host, store, undoToken),
        );
      }
    } catch (_) {
      if (mounted) {
        setState(() => _committing = false);
        showToast(context, '没写进去，再试一次');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final characters = ref.watch(bookProvider).characters;
    final charName = characterNameOf(characters, widget.characterId);
    final chats = _eligibleChats(ref.watch(chatsProvider));
    if (_selectedChatId == null && chats.isNotEmpty) {
      _selectedChatId = chats.first.id;
    } else if (_selectedChatId != null && !chats.any((c) => c.id == _selectedChatId)) {
      _selectedChatId = chats.firstOrNull?.id;
    }
    final selectedChat = chats.where((c) => c.id == _selectedChatId).firstOrNull;

    return Column(
      children: [
        SheetHeader(
          title: '从对话整理人设',
          trailing: [
            if (_stage == _ReviewStage.diff)
              SecondaryButton(
                label: _editing ? '看对比' : '微调',
                onTap: () => setState(() {
                  if (_editing) _proposedText = _editCtrl.text.trim();
                  _editing = !_editing;
                }),
              ),
          ],
        ),
        Expanded(
          child: switch (_stage) {
            _ReviewStage.pickChat => _buildPickChat(context, t, charName, chats, characters),
            _ReviewStage.loading => _buildLoading(t, charName),
            _ReviewStage.error => _buildError(t),
            _ReviewStage.noChange => _buildNoChange(t, charName),
            _ReviewStage.diff => _buildDiff(context, t, charName),
          },
        ),
        SafeArea(
          top: false,
          child: switch (_stage) {
            _ReviewStage.pickChat => BottomCapsuleBar(
              primaryLabel: '开始整理',
              primaryIcon: Icons.auto_awesome_outlined,
              onPrimary: selectedChat == null ? null : () => _runConsolidate(selectedChat),
            ),
            _ReviewStage.loading => BottomCapsuleBar(
              primaryLabel: '取消',
              onPrimary: () {
                _runToken++;
                setState(() => _stage = _ReviewStage.pickChat);
              },
            ),
            _ReviewStage.error => BottomCapsuleBar(
              secondaryLabel: '换段对话',
              onSecondary: () => setState(() => _stage = _ReviewStage.pickChat),
              primaryLabel: '再试一次',
              onPrimary: selectedChat == null ? null : () => _runConsolidate(selectedChat),
            ),
            _ReviewStage.noChange => BottomCapsuleBar(
              secondaryLabel: '换段对话',
              onSecondary: () => setState(() => _stage = _ReviewStage.pickChat),
              primaryLabel: '关闭',
              onPrimary: () => Navigator.pop(context),
            ),
            _ReviewStage.diff => BottomCapsuleBar(
              secondaryLabel: '放弃',
              onSecondary: _committing ? null : () => Navigator.pop(context),
              primaryLabel: _committing ? '写入中…' : '写入档案',
              primaryIcon: Icons.check_rounded,
              onPrimary: _committing ? null : () => _commitProfile(charName),
            ),
          },
        ),
      ],
    );
  }

  Widget _buildPickChat(
    BuildContext context,
    Tok t,
    String charName,
    List<Chat> chats,
    List<Character> characters,
  ) {
    return ListView(
      controller: widget.scroll,
      padding: const EdgeInsets.fromLTRB(Tok.pageInset, 0, Tok.pageInset, 16),
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 4, bottom: 12),
          child: Text(
            '选一段和 $charName 的对话，整理出人设变化后先给你对比，确认了才写入档案。',
            style: TextStyle(fontSize: Tok.actionSize, color: t.label2, height: 1.5),
          ),
        ),
        if (chats.isEmpty)
          MemoryEmptyCard(
            icon: Icons.chat_bubble_outline_rounded,
            message: '还没有和 $charName 的聊天记录，聊过几轮后再来整理人设吧。',
          )
        else
          SheetSection(
            title: '选择对话',
            padding: 0,
            children: [
              for (var i = 0; i < chats.length; i++) ...[
                if (i > 0) Divider(height: .5, thickness: .5, indent: Tok.rowTextInset, color: t.sep),
                Builder(
                  builder: (context) {
                    final chat = chats[i];
                    final count = chat.messages.where((m) => m.error == null && m.content.trim().isNotEmpty).length;
                    return SheetListRow(
                      icon: Icons.chat_bubble_outline_rounded,
                      title: chatNameOf(chat, characters),
                      subtitle: '$count 条消息 · ${formatMemoryTime(context, chat.updated)}',
                      selected: chat.id == _selectedChatId,
                      selectionPill: true,
                      chevron: false,
                      onTap: () => setState(() => _selectedChatId = chat.id),
                    );
                  },
                ),
              ],
            ],
          ),
      ],
    );
  }

  Widget _buildLoading(Tok t, String charName) => Center(
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const CircularProgressIndicator(),
          const SizedBox(height: 16),
          Text(
            '正在整理 $charName 的人设…',
            style: TextStyle(fontSize: Tok.bodySize, color: t.label, fontWeight: FontWeight.w500),
          ),
          const SizedBox(height: 6),
          Text(
            '整理完会先给你看前后对比，不会直接覆盖。',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: Tok.captionSize, color: t.label2),
          ),
        ],
      ),
    ),
  );

  Widget _buildError(Tok t) => ListView(
    controller: widget.scroll,
    padding: const EdgeInsets.fromLTRB(Tok.pageInset, 12, Tok.pageInset, 16),
    children: [
      MemoryEmptyCard(
        icon: Icons.error_outline_rounded,
        message: '这次没整理好${_errorText == null || _errorText!.isEmpty ? '' : '：$_errorText'}',
      ),
    ],
  );

  Widget _buildNoChange(Tok t, String charName) => ListView(
    controller: widget.scroll,
    padding: const EdgeInsets.fromLTRB(Tok.pageInset, 12, Tok.pageInset, 16),
    children: [
      MemoryEmptyCard(
        icon: Icons.check_circle_outline_rounded,
        message: '这段对话里没有需要补充到 $charName 档案的新变化。',
      ),
    ],
  );

  Widget _buildDiff(BuildContext context, Tok t, String charName) {
    final currentText = _editing ? _editCtrl.text : _proposedText;
    final chunks = diffParagraphs(_beforeText, currentText);
    final added = chunks.where((c) => c.kind == DiffKind.added).length;
    final removed = chunks.where((c) => c.kind == DiffKind.removed).length;
    final kept = chunks.where((c) => c.kind == DiffKind.unchanged).length;

    return ListView(
      controller: widget.scroll,
      padding: const EdgeInsets.fromLTRB(Tok.pageInset, 0, Tok.pageInset, 16),
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 4, bottom: 10),
          child: Text(
            '$charName 的档案对比 · 新增 $added 段、删去 $removed 段、保留 $kept 段',
            style: t.sectionLabelStyle,
          ),
        ),
        if (_editing)
          SheetSection(
            title: '微调要写入的内容',
            children: [
              TextField(
                controller: _editCtrl,
                minLines: 8,
                maxLines: 16,
                style: t.fieldStyle.copyWith(height: 1.55),
                decoration: fieldDeco(context, '整理后的人设内容'),
                onChanged: (_) => setState(() {}),
              ),
            ],
          )
        else ...[
          Seg<bool>(
            items: const [(false, '全部段落'), (true, '只看变化')],
            value: _onlyChanges,
            onChanged: (v) => setState(() => _onlyChanges = v),
          ),
          const SizedBox(height: 12),
          ProfileDiffView(chunks: chunks, onlyChanges: _onlyChanges),
        ],
      ],
    );
  }
}
