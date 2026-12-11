import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/sheet.dart';
import '../../core/tokens.dart';
import '../../core/widgets.dart';
import '../../data/characters.dart';
import '../../memory/ui/entry.dart';
import '../../memory/ui/memory_detail_sheets.dart';
import '../../memory/ui/memory_helpers.dart';
import '../api.dart';

/// 内置记忆界面插件：`builtin.memory.ui`。
/// 挂接四个插槽：`settings.sections`、`character.panel`、`chat.banner`、`overlay`。
/// 监听：`memory.changed`、`memory.consolidate.failed`。
KernelPlugin memoryUiPlugin([Ref? ref]) => _MemoryUiPlugin(ref);

class _MemoryUiPlugin implements KernelPlugin {
  _MemoryUiPlugin(this._ref);
  final Ref? _ref;

  @override
  String get id => 'builtin.memory.ui';

  @override
  String get name => '记忆界面';

  @override
  String get description => '记忆中心、角色档案与整理提示';

  @override
  void apply(Kernel k) {
    final ctrl = _MemoryUiController(k, _ref);

    k.events.on(MemEv.changed, (payload) {
      unawaited(ctrl.handleMemoryChanged(payload));
      return null;
    }, owner: k.owner);

    k.events.on(MemEv.consolidateFailed, (payload) {
      ctrl.handleConsolidateFailed(payload);
      return null;
    }, owner: k.owner);

    k.slots.contribute(
      SlotId.settingsSections,
      SlotContribution(
        id: 'memory-center',
        owner: k.owner,
        order: 10,
        build: (context, _) => _SettingsMemorySection(kernel: k),
      ),
    );

    k.slots.contribute(
      SlotId.characterPanel,
      SlotContribution(
        id: 'character-memory',
        owner: k.owner,
        order: 10,
        build: (context, ctx) {
          final characterId = ctx['characterId'];
          if (characterId is! String || characterId.isEmpty) return null;
          return _CharacterMemoryPanel(characterId: characterId, kernel: k);
        },
      ),
    );

    k.slots.contribute(
      SlotId.chatBanner,
      SlotContribution(
        id: 'consolidate-failed',
        owner: k.owner,
        order: 10,
        build: (context, ctx) {
          final chatId = ctx['chatId'];
          if (chatId is! String || chatId.isEmpty) return null;
          return _ConsolidateFailedBanner(chatId: chatId, controller: ctrl);
        },
      ),
    );

    k.slots.contribute(
      SlotId.overlay,
      SlotContribution(
        id: 'profile-updated-notice',
        owner: k.owner,
        order: 10,
        build: (context, _) => _ProfileNoticeOverlay(controller: ctrl),
      ),
    );
  }
}

class _FailedState {
  const _FailedState({required this.error, this.retrying = false});
  final String error;
  final bool retrying;
}

class _ProfileNotice {
  const _ProfileNotice({required this.id, required this.scope, this.undoToken});
  final int id;
  final String scope;
  final String? undoToken;
}

class _MemoryUiController {
  _MemoryUiController(this.kernel, this._ref);
  final Kernel kernel;
  final Ref? _ref;

  final failedChats = ValueNotifier<Map<String, _FailedState>>(const {});
  final notice = ValueNotifier<_ProfileNotice?>(null);
  final _seenProfileVersions = <String, int>{};
  int _noticeSeq = 0;

  void handleConsolidateFailed(Object? payload) {
    if (payload is! Map) return;
    final chatId = payload['chatId'];
    if (chatId is! String || chatId.isEmpty) return;
    final attempts = payload['attempts'];
    final count = attempts is int ? attempts : 3;
    if (count < 3) return;
    final error = '${payload['error'] ?? ''}'.trim();
    failedChats.value = {
      ...failedChats.value,
      chatId: _FailedState(error: error),
    };
  }

  void retryConsolidate(String chatId) {
    final cur = failedChats.value[chatId];
    if (cur != null) {
      failedChats.value = {
        ...failedChats.value,
        chatId: _FailedState(error: cur.error, retrying: true),
      };
    }
    kernel.events.emit(Ev.uiAction, <String, Object?>{'action': 'memory.retry', 'chatId': chatId});
  }

  Future<void> handleMemoryChanged(Object? payload) async {
    final Set<String> scopes;
    final String? chatId;
    final String origin;
    final String? undoToken;

    if (payload is MemoryChange) {
      scopes = payload.scopes;
      chatId = payload.chatId;
      origin = payload.origin;
      undoToken = payload.undoToken;
    } else if (payload is Map) {
      final rawScopes = payload['scopes'];
      scopes = {
        if (rawScopes is Iterable)
          for (final item in rawScopes)
            if (item is String) item,
      };
      chatId = payload['chatId'] as String?;
      origin = '${payload['origin'] ?? ''}';
      undoToken = payload['undoToken'] as String?;
    } else {
      return;
    }

    if (chatId != null && failedChats.value.containsKey(chatId)) {
      final next = {...failedChats.value}..remove(chatId);
      failedChats.value = next;
    }

    final store = kernel.caps.get<MemoryStore>(MemCap.store);
    if (store == null) return;

    for (final scope in scopes) {
      final kind = MemScope.kindOf(scope);
      if (kind != 'user' && kind != 'character') continue;
      final profile = await store.profile(scope);
      if (profile == null) continue;
      final prevVersion = _seenProfileVersions[scope];
      if (prevVersion == profile.version) continue;
      _seenProfileVersions[scope] = profile.version;

      if (origin == 'auto' && profile.origin == 'auto') {
        notice.value = _ProfileNotice(id: ++_noticeSeq, scope: scope, undoToken: undoToken);
      }
    }
  }

  String labelForNotice(String scope, List<Character> characters) {
    if (scope == MemScope.user) return '已更新你的档案';
    final charId = MemScope.idOf(scope);
    String? name = charId == null ? null : characters.where((c) => c.id == charId).firstOrNull?.name;
    if (name == null && _ref != null && charId != null) {
      try {
        name = _ref.read(bookProvider).characters.where((c) => c.id == charId).firstOrNull?.name;
      } catch (_) {}
    }
    final who = (name == null || name.trim().isEmpty) ? '角色' : name.trim();
    return '已更新 $who 的档案';
  }

  void dismissNotice(int id) {
    if (notice.value?.id == id) notice.value = null;
  }

  Future<void> undoNotice(BuildContext context, _ProfileNotice item) async {
    dismissNotice(item.id);
    final token = item.undoToken;
    final store = kernel.caps.get<MemoryStore>(MemCap.store);
    if (token == null || token.isEmpty || store == null) return;
    await undoMemoryCommit(context, store, token);
  }
}

class _SettingsMemorySection extends StatelessWidget {
  const _SettingsMemorySection({required this.kernel});
  final Kernel kernel;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: kernel.caps.changes,
    builder: (context, _) {
      final hasStore = kernel.caps.get<MemoryStore>(MemCap.store) != null;
      return SheetSection(
        title: '记忆',
        padding: 0,
        children: [
          SheetListRow(
            icon: Icons.bookmark_border_rounded,
            title: '记忆中心',
            subtitle: hasStore ? '档案、记忆卡、章节和知识库' : '记忆存储未开启',
            onTap: () => openMemoryCenter(context),
          ),
        ],
      );
    },
  );
}

class _CharacterMemoryPanel extends ConsumerStatefulWidget {
  const _CharacterMemoryPanel({required this.characterId, required this.kernel});
  final String characterId;
  final Kernel kernel;

  @override
  ConsumerState<_CharacterMemoryPanel> createState() => _CharacterMemoryPanelState();
}

class _CharacterMemoryPanelState extends ConsumerState<_CharacterMemoryPanel> {
  Profile? _profile;
  int _recordCount = 0;
  StreamSubscription<MemoryChange>? _storeSub;
  Disposer? _eventCancel;

  String get _scope => MemScope.character(widget.characterId);

  @override
  void initState() {
    super.initState();
    widget.kernel.caps.changes.addListener(_onCapsChanged);
    _eventCancel = widget.kernel.events.on(MemEv.changed, (_) {
      if (mounted) _load();
      return null;
    }, owner: 'builtin.memory.ui.charPanel');
    _rebindStore();
    _load();
  }

  void _onCapsChanged() {
    _rebindStore();
    if (mounted) _load();
  }

  void _rebindStore() {
    _storeSub?.cancel();
    final store = widget.kernel.caps.get<MemoryStore>(MemCap.store);
    _storeSub = store?.changes.listen((_) {
      if (mounted) _load();
    });
  }

  @override
  void didUpdateWidget(covariant _CharacterMemoryPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.characterId != widget.characterId) _load();
  }

  @override
  void dispose() {
    _storeSub?.cancel();
    _eventCancel?.call();
    widget.kernel.caps.changes.removeListener(_onCapsChanged);
    super.dispose();
  }

  Future<void> _load() async {
    final store = widget.kernel.caps.get<MemoryStore>(MemCap.store);
    if (store == null) {
      if (mounted) {
        setState(() {
          _profile = null;
          _recordCount = 0;
        });
      }
      return;
    }
    final p = await store.profile(_scope);
    final recs = await store.records(scopes: {_scope}, status: 'active');
    if (!mounted) return;
    setState(() {
      _profile = p;
      _recordCount = recs.length;
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final characters = ref.watch(bookProvider).characters;
    final name = characterNameOf(characters, widget.characterId);
    final profileText = _profile?.text.trim() ?? '';

    return SheetSection(
      title: '档案与记忆',
      padding: 0,
      children: [
        SheetListRow(
          icon: Icons.badge_outlined,
          title: '$name 的档案',
          subtitle: profileText.isEmpty ? '还没有档案，聊过之后会自动沉淀，也可以点这里手动写' : profileText,
          value: _profile == null ? null : '第 ${_profile!.version} 版',
          onTap: () async {
            final changed = await openProfileEditorSheet(context, scope: _scope, title: '和 $name 的');
            if (changed == true && mounted) await _load();
          },
        ),
        Divider(height: .5, thickness: .5, indent: Tok.rowTextInset, color: t.sep),
        SheetListRow(
          icon: Icons.auto_awesome_outlined,
          title: '从对话整理人设',
          subtitle: '挑一段对话提炼变化，先对比再决定写不写',
          onTap: () async {
            await openProfileReview(context, characterId: widget.characterId);
            if (mounted) await _load();
          },
        ),
        Divider(height: .5, thickness: .5, indent: Tok.rowTextInset, color: t.sep),
        SheetListRow(
          icon: Icons.bookmark_border_rounded,
          title: '查看和 $name 的记忆',
          value: _recordCount > 0 ? '$_recordCount 条' : null,
          onTap: () => openMemoryCenter(context, tab: 'records', scope: _scope),
        ),
      ],
    );
  }
}

class _ConsolidateFailedBanner extends StatelessWidget {
  const _ConsolidateFailedBanner({required this.chatId, required this.controller});
  final String chatId;
  final _MemoryUiController controller;

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    return ValueListenableBuilder<Map<String, _FailedState>>(
      valueListenable: controller.failedChats,
      builder: (context, map, _) {
        final state = map[chatId];
        if (state == null) return const SizedBox.shrink();
        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: t.card,
            borderRadius: BorderRadius.circular(t.controlCorner),
            border: Border.all(color: t.seal.withValues(alpha: .28), width: .5),
            boxShadow: t.floatingShadow,
          ),
          child: Row(
            children: [
              Icon(Icons.error_outline_rounded, size: Tok.smallIconSize, color: t.seal),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '前面的内容还没整理好',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: Tok.actionSize, color: t.label),
                ),
              ),
              const SizedBox(width: 8),
              Pressable(
                onTap: state.retrying ? null : () => controller.retryConsolidate(chatId),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  child: Text(
                    state.retrying ? '重试中…' : '重试',
                    style: TextStyle(
                      fontSize: Tok.actionSize,
                      fontWeight: FontWeight.w600,
                      color: state.retrying ? t.label3 : t.accent,
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _ProfileNoticeOverlay extends ConsumerStatefulWidget {
  const _ProfileNoticeOverlay({required this.controller});
  final _MemoryUiController controller;

  @override
  ConsumerState<_ProfileNoticeOverlay> createState() => _ProfileNoticeOverlayState();
}

class _ProfileNoticeOverlayState extends ConsumerState<_ProfileNoticeOverlay> {
  Timer? _timer;
  int? _scheduledId;

  @override
  void initState() {
    super.initState();
    widget.controller.notice.addListener(_syncTimer);
    _syncTimer();
  }

  void _syncTimer() {
    final item = widget.controller.notice.value;
    if (item == null) {
      _timer?.cancel();
      _timer = null;
      _scheduledId = null;
      return;
    }
    if (_scheduledId == item.id) return;
    _timer?.cancel();
    _scheduledId = item.id;
    _timer = Timer(const Duration(milliseconds: 4500), () {
      if (mounted) widget.controller.dismissNotice(item.id);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    widget.controller.notice.removeListener(_syncTimer);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<_ProfileNotice?>(
    valueListenable: widget.controller.notice,
    builder: (context, item, _) {
      if (item == null) return const SizedBox.shrink();
      final t = Tok.of(context);
      final mq = MediaQuery.of(context);
      final characters = ref.watch(bookProvider).characters;
      final noticeText = widget.controller.labelForNotice(item.scope, characters);
      return Align(
        alignment: Alignment.bottomCenter,
        child: Padding(
          padding: EdgeInsets.only(bottom: 120 + mq.viewInsets.bottom + mq.padding.bottom),
          child: Material(
            color: Colors.transparent,
            child: Container(
              margin: const EdgeInsets.symmetric(horizontal: 20),
              padding: EdgeInsets.fromLTRB(
                Tok.roundedInset(t.cardCorner),
                12,
                Tok.roundedInset(t.cardCorner) - (item.undoToken == null ? 0 : 10),
                12,
              ),
              decoration: BoxDecoration(
                color: t.toastColor,
                borderRadius: BorderRadius.circular(t.cardCorner),
                boxShadow: t.floatingShadow,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(
                      noticeText,
                      style: const TextStyle(color: Tok.white, fontSize: Tok.actionSize),
                    ),
                  ),
                  if (item.undoToken != null && item.undoToken!.isNotEmpty) ...[
                    const SizedBox(width: 6),
                    Pressable(
                      onTap: () => widget.controller.undoNotice(context, item),
                      child: const Padding(
                        padding: EdgeInsets.symmetric(horizontal: 10, vertical: 2),
                        child: Text(
                          '撤销',
                          style: TextStyle(
                            color: Tok.toastAction,
                            fontSize: Tok.actionSize,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
}
