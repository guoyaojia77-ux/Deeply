import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../chat/chat_controller.dart';
import '../../core/seg.dart';
import '../../core/sheet.dart';
import '../../core/swipe_actions.dart';
import '../../core/tokens.dart';
import '../../core/widgets.dart';
import '../../data/characters.dart';
import '../../data/chat_store.dart';
import '../../data/models.dart';
import '../../kernel/api.dart';
import '../../kernel/kernel.dart';
import 'library_views.dart';
import 'memory_detail_sheets.dart';
import 'memory_helpers.dart';
import 'profile_review_sheet.dart';

/// 打开记忆中心。tab：profile / records / episodes / library；scope 预选范围（如 `character:{id}`）。
Future<void> openMemoryCenterSheet(BuildContext context, {String? tab, String? scope}) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  enableDrag: false,
  backgroundColor: Colors.transparent,
  sheetAnimationStyle: Tok.of(context).motion ? null : AnimationStyle.noAnimation,
  builder: (_) => _MemoryCenterSheet(initialTab: MemoryTab.fromId(tab), initialScope: scope),
);

class _MemoryCenterSheet extends ConsumerStatefulWidget {
  const _MemoryCenterSheet({required this.initialTab, this.initialScope});
  final MemoryTab initialTab;
  final String? initialScope;

  @override
  ConsumerState<_MemoryCenterSheet> createState() => _MemoryCenterSheetState();
}

class _MemoryCenterSheetState extends ConsumerState<_MemoryCenterSheet> {
  final _scroll = ScrollController();
  final _searchCtrl = TextEditingController();
  late MemoryTab _tab = widget.initialTab;
  late String? _scopeFilter = widget.initialScope;
  bool _showArchived = false;
  bool _loading = true;
  bool _searching = false;
  Timer? _searchTimer;
  int _searchSeq = 0;

  Map<String, Profile> _profiles = const {};
  List<MemoryRecord> _records = const [];
  Map<String, List<Episode>> _episodesByChat = const {};
  List<Library> _libraries = const [];
  Map<String, int> _libraryCounts = const {};
  List<MemoryHit> _searchHits = const [];

  StreamSubscription<MemoryChange>? _storeSub;
  Disposer? _eventCancel;
  VoidCallback? _capsListener;
  Listenable? _capsChanges;

  @override
  void initState() {
    super.initState();
    _bindListeners();
    _reload();
  }

  void _bindListeners() {
    final kernel = ref.read(kernelProvider);
    void rebindStore() {
      _storeSub?.cancel();
      final store = kernel.caps.get<MemoryStore>(MemCap.store);
      _storeSub = store?.changes.listen((_) {
        if (mounted) _reload();
      });
    }

    rebindStore();
    _capsChanges = kernel.caps.changes;
    _capsListener = () {
      rebindStore();
      if (mounted) _reload();
    };
    _capsChanges!.addListener(_capsListener!);
    _eventCancel = kernel.events.on(MemEv.changed, (_) {
      if (mounted) _reload();
      return null;
    }, owner: 'builtin.memory.ui.center');
  }

  @override
  void dispose() {
    _searchTimer?.cancel();
    _storeSub?.cancel();
    _eventCancel?.call();
    if (_capsListener != null) {
      _capsChanges?.removeListener(_capsListener!);
    }
    _scroll.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  Set<String> _allKnownScopes(List<Character> characters, List<Chat> chats, List<Library> libs) => {
    MemScope.user,
    for (final ch in characters) MemScope.character(ch.id),
    for (final chat in chats) MemScope.chat(chat.id),
    for (final lib in libs) MemScope.library(lib.id),
    ?_scopeFilter,
  };

  Future<void> _reload() async {
    final store = memoryStoreOf(ref);
    if (store == null) {
      if (mounted) {
        setState(() {
          _loading = false;
          _profiles = const {};
          _records = const [];
          _episodesByChat = const {};
          _libraries = const [];
          _libraryCounts = const {};
        });
      }
      return;
    }

    final characters = ref.read(bookProvider).characters;
    final chats = ref.read(chatsProvider);

    final profileScopes = <String>{
      MemScope.user,
      for (final ch in characters) MemScope.character(ch.id),
      if (_scopeFilter != null &&
          (MemScope.kindOf(_scopeFilter!) == 'user' || MemScope.kindOf(_scopeFilter!) == 'character'))
        _scopeFilter!,
    };

    final profileMap = <String, Profile>{};
    for (final sc in profileScopes) {
      final p = await store.profile(sc);
      if (p != null) profileMap[sc] = p;
    }

    final filterScopes = _scopeFilter == null ? null : {_scopeFilter!};
    final recs = await store.records(
      scopes: filterScopes,
      status: _showArchived ? 'archived' : 'active',
    );
    // 记忆卡标签排除知识库条目（除非用户明确筛选了某个 library），保持四个标签清晰不混杂
    final filteredRecs = _scopeFilter != null && MemScope.kindOf(_scopeFilter!) == 'library'
        ? recs
        : recs.where((r) => MemScope.kindOf(r.scope) != 'library').toList();

    final epMap = <String, List<Episode>>{};
    final targetChats = _chatsForEpisodes(chats);
    for (final chat in targetChats) {
      final eps = await store.episodes(chat.id);
      if (eps.isNotEmpty) epMap[chat.id] = eps;
    }

    final libs = await store.libraries();
    final counts = <String, int>{};
    for (final lib in libs) {
      final items = await store.records(scopes: {MemScope.library(lib.id)}, status: 'active');
      counts[lib.id] = items.length;
    }

    if (!mounted) return;
    setState(() {
      _profiles = profileMap;
      _records = filteredRecs;
      _episodesByChat = epMap;
      _libraries = libs;
      _libraryCounts = counts;
      _loading = false;
    });
    if (_searchCtrl.text.trim().isNotEmpty) {
      _runSearch(_searchCtrl.text.trim());
    }
  }

  List<Chat> _chatsForEpisodes(List<Chat> chats) {
    final filter = _scopeFilter;
    if (filter == null) return chats;
    final kind = MemScope.kindOf(filter);
    final id = MemScope.idOf(filter);
    if (kind == 'chat' && id != null) {
      return chats.where((c) => c.id == id).toList();
    }
    if (kind == 'character' && id != null) {
      return chats.where((c) => c.characterId == id).toList();
    }
    return chats;
  }

  void _onSearchChanged(String value) {
    _searchTimer?.cancel();
    final query = value.trim();
    if (query.isEmpty) {
      setState(() {
        _searching = false;
        _searchHits = const [];
      });
      return;
    }
    setState(() => _searching = true);
    _searchTimer = Timer(const Duration(milliseconds: 180), () => _runSearch(query));
  }

  Future<void> _runSearch(String query) async {
    final recall = memoryRecallOf(ref);
    if (recall == null) {
      if (mounted) {
        setState(() {
          _searching = false;
          _searchHits = const [];
        });
      }
      return;
    }
    final seq = ++_searchSeq;
    final characters = ref.read(bookProvider).characters;
    final chats = ref.read(chatsProvider);
    final scopes = _scopeFilter != null ? {_scopeFilter!} : _allKnownScopes(characters, chats, _libraries);
    try {
      final hits = await recall.search(
        MemoryQuery(
          text: query,
          scopes: scopes,
          layers: const {'profile', 'record', 'episode', 'message'},
          limit: 30,
          includeArchived: _showArchived,
        ),
      );
      if (!mounted || seq != _searchSeq) return;
      setState(() {
        _searchHits = hits;
        _searching = false;
      });
    } catch (_) {
      if (!mounted || seq != _searchSeq) return;
      setState(() {
        _searchHits = const [];
        _searching = false;
      });
    }
  }

  Future<void> _openHit(MemoryHit hit, List<Character> characters, List<Chat> chats) async {
    final store = memoryStoreOf(ref);
    if (hit.layer == 'message' && hit.chatId != null) {
      jumpToChatMessage(context, ref, chatId: hit.chatId!, msgId: hit.msgId);
      return;
    }
    if (hit.layer == 'profile') {
      final title = scopeLabel(hit.scope, characters: characters, chats: chats, libraries: _libraries);
      final changed = await openProfileEditorSheet(context, scope: hit.scope, title: title);
      if (changed == true && mounted) await _reload();
      return;
    }
    if (hit.layer == 'record' && store != null) {
      final rec = await store.record(hit.id);
      if (!mounted) return;
      if (rec != null) {
        final changed = await openRecordDetailSheet(
          context,
          record: rec,
          isLibraryEntry: MemScope.kindOf(rec.scope) == 'library',
        );
        if (changed == true && mounted) await _reload();
        return;
      }
    }
    if (hit.layer == 'episode' && store != null && hit.chatId != null) {
      final eps = await store.episodes(hit.chatId!);
      final idx = eps.indexWhere((e) => e.id == hit.id);
      if (idx >= 0 && mounted) {
        final chat = chats.where((c) => c.id == hit.chatId).firstOrNull;
        final chatName = chat == null ? '原对话' : chatNameOf(chat, characters);
        await openEpisodeDetailSheet(context, episode: eps[idx], chatTitle: chatName, chapterIndex: idx + 1);
        return;
      }
    }
    if (hit.chatId != null && mounted) {
      jumpToChatMessage(context, ref, chatId: hit.chatId!, msgId: hit.msgId);
    }
  }

  List<(String?, String)> _scopeChips(List<Character> characters, String? currentChatId, List<Chat> chats) {
    final items = <(String?, String)>[
      (null, '全部'),
      (MemScope.user, '关于你'),
      for (final ch in characters) (MemScope.character(ch.id), '和 ${ch.name} 的'),
      if (currentChatId != null) (MemScope.chat(currentChatId), '这段对话'),
    ];
    if (_scopeFilter != null && !items.any((e) => e.$1 == _scopeFilter)) {
      items.add((
        _scopeFilter,
        scopeLabel(
          _scopeFilter!,
          characters: characters,
          chats: chats,
          libraries: _libraries,
          currentChatId: currentChatId,
        ),
      ));
    }
    return items;
  }

  Widget? _bottomAction(List<Character> characters) {
    final store = memoryStoreOf(ref);
    if (store == null || _searchCtrl.text.trim().isNotEmpty) return null;
    switch (_tab) {
      case MemoryTab.profile:
        final targetScope = (_scopeFilter != null &&
                (MemScope.kindOf(_scopeFilter!) == 'user' || MemScope.kindOf(_scopeFilter!) == 'character'))
            ? _scopeFilter!
            : MemScope.user;
        final title = scopeLabel(targetScope, characters: characters);
        final isChar = MemScope.kindOf(targetScope) == 'character';
        final charId = isChar ? MemScope.idOf(targetScope) : null;
        return BottomCapsuleBar(
          secondaryLabel: charId == null ? null : '从对话整理人设',
          secondaryIcon: charId == null ? null : Icons.auto_awesome_outlined,
          onSecondary: charId == null
              ? null
              : () async {
                  await openProfileReviewSheet(context, characterId: charId);
                  if (mounted) await _reload();
                },
          primaryLabel: _profiles.containsKey(targetScope) ? '编辑「$title」' : '写「$title」',
          primaryIcon: Icons.edit_outlined,
          onPrimary: () async {
            final changed = await openProfileEditorSheet(context, scope: targetScope, title: title);
            if (changed == true && mounted) await _reload();
          },
        );
      case MemoryTab.records:
        final defaultScope = (_scopeFilter != null && MemScope.kindOf(_scopeFilter!) != 'library')
            ? _scopeFilter!
            : MemScope.user;
        return BottomCapsuleBar(
          primaryLabel: '添加一条记忆',
          primaryIcon: Icons.add_rounded,
          onPrimary: () async {
            final added = await openRecordEditorSheet(context, defaultScope: defaultScope);
            if (added == true && mounted) await _reload();
          },
        );
      case MemoryTab.episodes:
        return null;
      case MemoryTab.library:
        return BottomCapsuleBar(
          primaryLabel: '新建知识库',
          primaryIcon: Icons.add_rounded,
          onPrimary: () async {
            final created = await openCreateLibrarySheet(context);
            if (created != null && mounted) {
              await _reload();
              if (mounted) await openLibraryDetailSheet(context, library: created);
              if (mounted) await _reload();
            }
          },
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final characters = ref.watch(bookProvider).characters;
    final chats = ref.watch(chatsProvider);
    final currentChatId = ref.watch(currentChatProvider);
    final store = memoryStoreOf(ref);
    final recall = memoryRecallOf(ref);
    final query = _searchCtrl.text.trim();
    final isSearching = query.isNotEmpty;
    final duration = t.motion ? const Duration(milliseconds: 220) : Duration.zero;
    final bottomBar = _bottomAction(characters);

    return AnimatedPadding(
      duration: duration,
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: FractionallySizedBox(
        heightFactor: .92,
        child: SheetSurface(
          backdrop: true,
          child: Material(
            type: MaterialType.transparency,
            child: SafeArea(
              top: false,
              child: Column(
                children: [
                  SheetHeader(
                    title: '记忆中心',
                    trailing: [
                      CircleBtn(
                        icon: Icons.close_rounded,
                        tooltip: '关闭',
                        onTap: () => Navigator.pop(context),
                      ),
                    ],
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(Tok.pageInset, 0, Tok.pageInset, 10),
                    child: TextField(
                      controller: _searchCtrl,
                      style: t.fieldStyle,
                      textInputAction: TextInputAction.search,
                      onChanged: _onSearchChanged,
                      onSubmitted: (v) {
                        if (v.trim().isNotEmpty) _runSearch(v.trim());
                      },
                      decoration: fieldDeco(context, '搜索档案、记忆、章节或原文…').copyWith(
                        prefixIcon: Icon(Icons.search_rounded, size: Tok.rowIconSize, color: t.label3),
                        suffixIcon: query.isEmpty
                            ? null
                            : Pressable(
                                onTap: () {
                                  _searchCtrl.clear();
                                  _onSearchChanged('');
                                },
                                child: Icon(Icons.close_rounded, size: Tok.smallIconSize, color: t.label3),
                              ),
                      ),
                    ),
                  ),
                  if (!isSearching) ...[
                    Padding(
                      padding: const EdgeInsets.fromLTRB(Tok.pageInset, 0, Tok.pageInset, 10),
                      child: Seg<MemoryTab>(
                        items: [for (final tab in MemoryTab.values) (tab, tab.label)],
                        value: _tab,
                        onChanged: (next) => setState(() => _tab = next),
                      ),
                    ),
                    if (_tab != MemoryTab.library)
                      SizedBox(
                        height: Tok.chipHeight + 8,
                        child: ListView(
                          scrollDirection: Axis.horizontal,
                          padding: const EdgeInsets.fromLTRB(Tok.pageInset, 0, Tok.pageInset, 8),
                          children: [
                            for (final (sc, label) in _scopeChips(characters, currentChatId, chats)) ...[
                              MemoryFilterChip(
                                label: label,
                                selected: _scopeFilter == sc,
                                onTap: () {
                                  setState(() => _scopeFilter = sc);
                                  _reload();
                                },
                              ),
                              const SizedBox(width: 8),
                            ],
                          ],
                        ),
                      ),
                  ],
                  Expanded(
                    child: store == null && !isSearching
                        ? ListView(
                            controller: _scroll,
                            padding: const EdgeInsets.fromLTRB(Tok.pageInset, 8, Tok.pageInset, 24),
                            children: const [
                              MemoryEmptyCard(
                                icon: Icons.bookmark_border_rounded,
                                message: '记忆存储目前没有开启，打开后这里会展示你的档案、记忆卡、章节和知识库。',
                              ),
                            ],
                          )
                        : _loading && !isSearching
                        ? const Center(child: CircularProgressIndicator())
                        : ListView(
                            controller: _scroll,
                            padding: const EdgeInsets.fromLTRB(Tok.pageInset, 4, Tok.pageInset, 24),
                            children: [
                              if (isSearching)
                                _buildSearchResults(context, t, recall, characters, chats)
                              else
                                switch (_tab) {
                                  MemoryTab.profile => _buildProfiles(context, t, characters),
                                  MemoryTab.records => _buildRecords(context, t, characters, chats),
                                  MemoryTab.episodes => _buildEpisodes(context, t, characters, chats),
                                  MemoryTab.library => LibraryTabView(
                                    libraries: _libraries,
                                    entryCounts: _libraryCounts,
                                    onRefresh: _reload,
                                  ),
                                },
                            ],
                          ),
                  ),
                  ?bottomBar,
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSearchResults(
    BuildContext context,
    Tok t,
    MemoryRecall? recall,
    List<Character> characters,
    List<Chat> chats,
  ) {
    if (recall == null) {
      return const MemoryEmptyCard(
        icon: Icons.search_off_rounded,
        message: '记忆搜索功能还没开启，开启后可以在这里一次搜遍档案、记忆卡、章节和原文。',
      );
    }
    if (_searching) {
      return const Padding(
        padding: EdgeInsets.only(top: 40),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    if (_searchHits.isEmpty) {
      return const MemoryEmptyCard(
        icon: Icons.search_rounded,
        message: '没有找到相关记忆，换个说法再搜搜看。',
      );
    }
    return SheetSection(
      title: '找到 ${_searchHits.length} 条',
      padding: 0,
      children: [
        for (var i = 0; i < _searchHits.length; i++) ...[
          if (i > 0) Divider(height: .5, thickness: .5, indent: Tok.rowTextInset, color: t.sep),
          Builder(
            builder: (context) {
              final hit = _searchHits[i];
              final label = scopeLabel(hit.scope, characters: characters, chats: chats, libraries: _libraries);
              final title = hit.title?.trim().isNotEmpty == true ? hit.title!.trim() : hit.text;
              final subtitle = hit.title?.trim().isNotEmpty == true
                  ? '${layerLabel(hit.layer)} · $label · ${hit.text}'
                  : '${layerLabel(hit.layer)} · $label';
              return SheetListRow(
                icon: layerIcon(hit.layer),
                title: title,
                subtitle: subtitle,
                value: hit.chatId != null && hit.layer == 'message' ? '跳回原文' : null,
                onTap: () => _openHit(hit, characters, chats),
              );
            },
          ),
        ],
      ],
    );
  }

  Widget _buildProfiles(BuildContext context, Tok t, List<Character> characters) {
    final scopes = <String>[
      MemScope.user,
      for (final ch in characters) MemScope.character(ch.id),
      for (final sc in _profiles.keys)
        if (sc != MemScope.user && !characters.any((c) => MemScope.character(c.id) == sc)) sc,
    ];
    final visibleScopes = _scopeFilter == null
        ? scopes
        : scopes.where((sc) => sc == _scopeFilter).toList();
    final hasAny = visibleScopes.any(_profiles.containsKey);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!hasAny)
          const Padding(
            padding: EdgeInsets.only(bottom: 16),
            child: MemoryEmptyCard(
              icon: Icons.badge_outlined,
              message: '聊过一段时间后，这里会自动沉淀「关于你」和每个角色的档案，也可以点下方自己写。',
            ),
          ),
        if (visibleScopes.isNotEmpty)
          SheetSection(
            padding: 0,
            children: [
              for (var i = 0; i < visibleScopes.length; i++) ...[
                if (i > 0) Divider(height: .5, thickness: .5, indent: Tok.rowTextInset, color: t.sep),
                Builder(
                  builder: (context) {
                    final sc = visibleScopes[i];
                    final p = _profiles[sc];
                    final title = scopeLabel(sc, characters: characters);
                    return SheetListRow(
                      icon: sc == MemScope.user ? Icons.person_outline_rounded : Icons.auto_stories_outlined,
                      title: title,
                      subtitle: p == null || p.text.trim().isEmpty ? '还没有档案内容，点这里编写' : p.text,
                      value: p == null ? null : '第 ${p.version} 版',
                      onTap: () async {
                        final changed = await openProfileEditorSheet(context, scope: sc, title: title);
                        if (changed == true && mounted) await _reload();
                      },
                    );
                  },
                ),
              ],
            ],
          ),
      ],
    );
  }

  Widget _buildRecords(BuildContext context, Tok t, List<Character> characters, List<Chat> chats) {
    final store = memoryStoreOf(ref);
    final sorted = [..._records]
      ..sort((a, b) {
        final ap = a.pinned ? 0 : 1;
        final bp = b.pinned ? 0 : 1;
        if (ap != bp) return ap.compareTo(bp);
        return b.createdAt.compareTo(a.createdAt);
      });

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Row(
            children: [
              MemoryFilterChip(
                label: '进行中',
                selected: !_showArchived,
                onTap: () {
                  if (!_showArchived) return;
                  setState(() => _showArchived = false);
                  _reload();
                },
              ),
              const SizedBox(width: 8),
              MemoryFilterChip(
                label: '已归档',
                selected: _showArchived,
                onTap: () {
                  if (_showArchived) return;
                  setState(() => _showArchived = true);
                  _reload();
                },
              ),
            ],
          ),
        ),
        if (sorted.isEmpty)
          MemoryEmptyCard(
            icon: _showArchived ? Icons.archive_outlined : Icons.bookmark_border_rounded,
            message: _showArchived
                ? '归档后的旧记忆会留在这里，随时可以翻看或恢复。'
                : '对话里提到的事实、偏好、经历和约定，会整理成记忆卡放在这里。',
          )
        else
          SheetSection(
            padding: 0,
            children: [
              for (var i = 0; i < sorted.length; i++) ...[
                if (i > 0) Divider(height: .5, thickness: .5, indent: Tok.rowTextInset, color: t.sep),
                Builder(
                  builder: (context) {
                    final rec = sorted[i];
                    final pinned = rec.pinned;
                    final hasTitle = rec.title?.trim().isNotEmpty == true;
                    final scLabel = scopeLabel(rec.scope, characters: characters, chats: chats, libraries: _libraries);
                    final row = SheetListRow(
                      icon: pinned ? Icons.push_pin_rounded : kindIcon(rec.kind),
                      title: hasTitle ? rec.title!.trim() : rec.text,
                      subtitle: hasTitle ? '${kindLabel(rec.kind)} · $scLabel · ${rec.text}' : '${kindLabel(rec.kind)} · $scLabel',
                      value: pinned ? '已置顶' : null,
                      onTap: () async {
                        final changed = await openRecordDetailSheet(context, record: rec);
                        if (changed == true && mounted) await _reload();
                      },
                    );
                    if (_showArchived) return row;
                    return ClipRRect(
                      key: ValueKey('rec-${rec.id}'),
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
                              final res = await toggleRecordPin(context, ref, rec);
                              if (res == null || !context.mounted) return;
                              await _reload();
                              if (!context.mounted) return;
                              final token = res.undoToken;
                              showToast(
                                context,
                                res.nextPinned ? '已置顶' : '已取消置顶',
                                action: token == null ? null : '撤销',
                                onAction: token == null
                                    ? null
                                    : () => undoMemoryCommit(context, store, token, onAfter: _reload),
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
                                [ArchiveOp(target: rec.id, reason: '用户归档')],
                                origin: 'user',
                              );
                              await _reload();
                              if (!context.mounted) return;
                              final token = res.undoToken;
                              showToast(
                                context,
                                '已归档',
                                action: token == null ? null : '撤销',
                                onAction: token == null
                                    ? null
                                    : () => undoMemoryCommit(context, store, token, onAfter: _reload),
                              );
                            },
                          ),
                        ],
                        child: row,
                      ),
                    );
                  },
                ),
              ],
            ],
          ),
      ],
    );
  }

  Widget _buildEpisodes(BuildContext context, Tok t, List<Character> characters, List<Chat> chats) {
    if (_episodesByChat.isEmpty) {
      return const MemoryEmptyCard(
        icon: Icons.auto_stories_outlined,
        message: '对话变长时，前面的内容会按时间整理成一章一章的摘要，方便随时翻看和跳回原文。',
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final entry in _episodesByChat.entries)
          Builder(
            builder: (context) {
              final chat = chats.where((c) => c.id == entry.key).firstOrNull;
              final title = chat == null ? '这段对话' : chatNameOf(chat, characters);
              final eps = entry.value;
              return SheetSection(
                title: title,
                padding: 0,
                children: [
                  for (var i = 0; i < eps.length; i++) ...[
                    if (i > 0) Divider(height: .5, thickness: .5, indent: Tok.rowTextInset, color: t.sep),
                    SheetListRow(
                      icon: Icons.auto_stories_outlined,
                      title: eps[i].legacy ? '旧版摘要' : '第 ${i + 1} 章',
                      subtitle: eps[i].text,
                      value: MaterialLocalizations.of(context).formatShortDate(eps[i].createdAt.toLocal()),
                      onTap: () => openEpisodeDetailSheet(
                        context,
                        episode: eps[i],
                        chatTitle: title,
                        chapterIndex: i + 1,
                      ),
                    ),
                  ],
                ],
              );
            },
          ),
      ],
    );
  }
}
