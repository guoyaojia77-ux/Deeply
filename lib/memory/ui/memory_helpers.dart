import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../chat/chat_controller.dart';
import '../../chat/jump.dart';
import '../../core/appearance.dart';
import '../../core/surface.dart';
import '../../core/tokens.dart';
import '../../core/widgets.dart';
import '../../data/characters.dart';
import '../../data/chat_store.dart';
import '../../data/models.dart';
import '../../kernel/api.dart';
import '../../kernel/kernel.dart';
import '../../kernel/slots.dart';

/// 记忆中心四个标签。
enum MemoryTab {
  profile('profile', '档案'),
  records('records', '记忆卡'),
  episodes('episodes', '章节'),
  library('library', '知识库');

  const MemoryTab(this.id, this.label);
  final String id;
  final String label;

  static MemoryTab fromId(String? raw) => switch (raw) {
    'records' => MemoryTab.records,
    'episodes' => MemoryTab.episodes,
    'library' => MemoryTab.library,
    _ => MemoryTab.profile,
  };
}

/// 记忆卡种类（大白话，不出现英文术语）。
const memoryKindOrder = [
  MemKind.fact,
  MemKind.preference,
  MemKind.event,
  MemKind.relation,
  MemKind.setting,
];

String kindLabel(String kind) => switch (kind) {
  MemKind.fact => '事实',
  MemKind.preference => '偏好',
  MemKind.event => '经历',
  MemKind.relation => '关系',
  MemKind.setting => '设定',
  _ => '其他',
};

IconData kindIcon(String kind) => switch (kind) {
  MemKind.fact => Icons.info_outline_rounded,
  MemKind.preference => Icons.favorite_border_rounded,
  MemKind.event => Icons.event_note_outlined,
  MemKind.relation => Icons.people_outline_rounded,
  MemKind.setting => Icons.menu_book_outlined,
  _ => Icons.bookmark_border_rounded,
};

String originLabel(String origin) {
  if (origin == 'user') return '你修改的';
  if (origin == 'auto') return '自动整理';
  if (origin == 'migrate') return '旧版迁入';
  if (origin.startsWith('plugin:')) return '扩展写入';
  return '系统记录';
}

String layerLabel(String layer) => switch (layer) {
  'profile' => '档案',
  'record' => '记忆卡',
  'episode' => '章节',
  'message' => '原文',
  _ => '记忆',
};

IconData layerIcon(String layer) => switch (layer) {
  'profile' => Icons.badge_outlined,
  'record' => Icons.bookmark_border_rounded,
  'episode' => Icons.auto_stories_outlined,
  'message' => Icons.chat_bubble_outline_rounded,
  _ => Icons.bookmark_border_rounded,
};

/// 作用域对用户一律用大白话：关于你 / 和 XX 的 / 这段对话 / 知识库。
String scopeLabel(
  String scope, {
  List<Character> characters = const [],
  List<Chat> chats = const [],
  List<Library> libraries = const [],
  String? currentChatId,
}) {
  if (scope == MemScope.user) return '关于你';
  final kind = MemScope.kindOf(scope);
  final id = MemScope.idOf(scope);
  switch (kind) {
    case 'character':
      final ch = id == null ? null : characters.where((c) => c.id == id).firstOrNull;
      return ch == null ? '和角色的' : '和 ${ch.name} 的';
    case 'chat':
      if (id != null && id == currentChatId) return '这段对话';
      final chat = id == null ? null : chats.where((c) => c.id == id).firstOrNull;
      if (chat == null) return '这段对话';
      final ch = chat.characterId == null ? null : characters.where((c) => c.id == chat.characterId).firstOrNull;
      final title = chatTitleFor(chat, ch);
      return '这段对话 · $title';
    case 'library':
      final lib = id == null ? null : libraries.where((l) => l.id == id).firstOrNull;
      return lib == null ? '知识库' : '知识库 · ${lib.name}';
    default:
      return '关于你';
  }
}

String characterNameOf(List<Character> characters, String? id, {String fallback = '角色'}) {
  if (id == null) return fallback;
  return characters.where((c) => c.id == id).firstOrNull?.name ?? fallback;
}

String chatNameOf(Chat chat, List<Character> characters) {
  final ch = chat.characterId == null ? null : characters.where((c) => c.id == chat.characterId).firstOrNull;
  return chatTitleFor(chat, ch);
}

String formatMemoryTime(BuildContext context, DateTime at) {
  final local = at.toLocal();
  final loc = MaterialLocalizations.of(context);
  return '${loc.formatShortDate(local)} ${loc.formatTimeOfDay(TimeOfDay.fromDateTime(local))}';
}

/// 安全获取内核能力（任一插件停用返回 null，不崩）。
MemoryStore? memoryStoreOf(WidgetRef ref) => ref.read(kernelProvider).caps.get<MemoryStore>(MemCap.store);

MemoryRecall? memoryRecallOf(WidgetRef ref) => ref.read(kernelProvider).caps.get<MemoryRecall>(MemCap.recall);

MemoryConsolidator? memoryConsolidatorOf(WidgetRef ref) =>
    ref.read(kernelProvider).caps.get<MemoryConsolidator>(MemCap.consolidate);

/// 切换置顶状态：通过 UpdateOp(target, pinned, origin: 'user') 提交新版本。
Future<({String? undoToken, bool nextPinned, String? newId})?> toggleRecordPin(
  BuildContext context,
  WidgetRef ref,
  MemoryRecord record,
) async {
  final store = memoryStoreOf(ref);
  if (store == null) return null;
  final nextPinned = !record.pinned;
  final result = await store.commit(
    [UpdateOp(target: record.id, pinned: nextPinned)],
    origin: 'user',
  );
  if (result.applied.isEmpty) {
    if (context.mounted) showToast(context, '没改成功，再试一次');
    return null;
  }
  return (undoToken: result.undoToken, nextPinned: nextPinned, newId: result.applied.first);
}

/// 撤销一次记忆提交并给出轻提示。
Future<void> undoMemoryCommit(BuildContext context, MemoryStore store, String token, {VoidCallback? onAfter}) async {
  try {
    final full = await store.undo(token);
    onAfter?.call();
    if (!context.mounted) return;
    showToast(context, full ? '已撤销' : '已撤销可以回退的部分');
  } catch (_) {
    if (context.mounted) showToast(context, '没能撤销，再试一次');
  }
}

/// 点来源跳回原文消息：切到对应对话、设置跳转消息并收起弹层回到聊天页。
void jumpToChatMessage(
  BuildContext context,
  WidgetRef ref, {
  required String chatId,
  String? msgId,
}) {
  final chat = ref.read(chatsProvider.notifier).byId(chatId);
  if (chat == null) {
    showToast(context, '这段对话已经不在了');
    return;
  }
  ref.read(currentChatProvider.notifier).open(chat.id);
  final hasMsg = msgId != null && msgId.isNotEmpty && chat.messages.any((m) => m.id == msgId);
  if (hasMsg) {
    ref.read(jumpTargetProvider.notifier).jump(msgId);
  }
  Navigator.of(context, rootNavigator: true).popUntil((route) => route.isFirst);
  if (msgId != null && msgId.isNotEmpty && !hasMsg) {
    showToast(context, '这条原消息已删除，已打开所在对话');
  }
}

/// 导入文本切分：支持按 Markdown 标题（# / ## / ###）拆成多条；
/// 没有标题时按整段或空行拆条，避免整本糊成一条。
List<({String title, String text})> parseImportedEntries(String raw, {String fallbackTitle = '导入资料'}) {
  final normalized = raw.replaceAll('\r\n', '\n').trim();
  if (normalized.isEmpty) return const [];
  final heading = RegExp(r'^#{1,3}\s+(.+?)\s*$');
  final lines = normalized.split('\n');
  final hasHeading = lines.any((line) => heading.hasMatch(line));
  if (hasHeading) {
    final out = <({String title, String text})>[];
    String? title;
    final buf = <String>[];
    void flush() {
      final body = buf.join('\n').trim();
      if (body.isNotEmpty) {
        final t = title;
        out.add((title: (t == null || t.isEmpty) ? fallbackTitle : t, text: body));
      }
      buf.clear();
    }

    for (final line in lines) {
      final m = heading.firstMatch(line);
      if (m != null) {
        flush();
        title = m.group(1)!.trim();
      } else {
        buf.add(line);
      }
    }
    flush();
    return out;
  }

  final blocks = normalized
      .split(RegExp(r'\n{2,}'))
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty)
      .toList();
  if (blocks.length <= 1) {
    return [(title: fallbackTitle, text: normalized)];
  }
  return [
    for (var i = 0; i < blocks.length; i++)
      (
        title: blocks.length == 1 ? fallbackTitle : '$fallbackTitle ${i + 1}',
        text: blocks[i],
      ),
  ];
}

/// 底部主操作胶囊（对齐 Deeply 家族风格与「主操作放底部胶囊」原则）。
class BottomCapsuleBar extends StatelessWidget {
  const BottomCapsuleBar({
    super.key,
    required this.primaryLabel,
    this.primaryIcon,
    required this.onPrimary,
    this.secondaryLabel,
    this.secondaryIcon,
    this.onSecondary,
  });

  final String primaryLabel;
  final IconData? primaryIcon;
  final VoidCallback? onPrimary;
  final String? secondaryLabel;
  final IconData? secondaryIcon;
  final VoidCallback? onSecondary;

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final enabled = onPrimary != null;
    final radius = BorderRadius.circular(Tok.chipRadius);

    Widget pill({
      required String label,
      IconData? icon,
      required VoidCallback? onTap,
      required bool filled,
    }) {
      final bg = filled ? (onTap != null ? t.accent : t.fill2) : t.card;
      final fg = filled ? (onTap != null ? t.onAccent : t.label3) : (onTap != null ? t.label : t.label3);
      return Semantics(
        button: true,
        enabled: onTap != null,
        child: Pressable(
          onTap: onTap,
          child: FinishBox(
            borderRadius: radius,
            opaque: true,
            control: FinishControl.chip,
            child: Container(
              height: 48,
              padding: const EdgeInsets.symmetric(horizontal: 20),
              decoration: BoxDecoration(
                color: bg,
                borderRadius: radius,
                border: filled ? null : Border.all(color: t.sep, width: .5),
                boxShadow: filled && enabled ? t.floatingShadow : null,
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (icon != null) ...[
                    Icon(icon, size: Tok.smallIconSize, color: fg),
                    const SizedBox(width: 6),
                  ],
                  Flexible(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: fg, fontSize: Tok.actionSize, fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(Tok.pageInset, 8, Tok.pageInset, 12),
      child: Row(
        children: [
          if (secondaryLabel != null) ...[
            Expanded(
              child: pill(
                label: secondaryLabel!,
                icon: secondaryIcon,
                onTap: onSecondary,
                filled: false,
              ),
            ),
            const SizedBox(width: 10),
          ],
          Expanded(
            flex: secondaryLabel != null ? 2 : 1,
            child: pill(
              label: primaryLabel,
              icon: primaryIcon,
              onTap: onPrimary,
              filled: true,
            ),
          ),
        ],
      ),
    );
  }
}

/// 筛选小胶囊（关于你 / 和 XX 的 / 这段对话）。
class MemoryFilterChip extends StatelessWidget {
  const MemoryFilterChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    return StyleBuilder(
      component: StyleComponent.chip,
      builder: (context, style) {
        final fg = style?.fg ?? (selected ? t.onAccent : t.label2);
        return Pressable(
          onTap: onTap,
          child: AnimatedContainer(
            duration: t.motion ? const Duration(milliseconds: 180) : Duration.zero,
            height: Tok.chipHeight,
            padding: style?.padding ?? const EdgeInsets.symmetric(horizontal: 14),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: style?.bg ?? (selected ? t.accent : t.chipFill),
              borderRadius: style?.radius ?? BorderRadius.circular(Tok.chipRadius),
              border: style != null && style.hasBorder ? style.border : null,
              boxShadow: style != null && style.hasShadow ? style.shadow : t.selectionGlow(selected),
              image: style?.image,
            ),
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: Tok.captionSize,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                color: fg,
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 统一空状态卡片：一句话说明这里会出现什么。
class MemoryEmptyCard extends StatelessWidget {
  const MemoryEmptyCard({super.key, required this.icon, required this.message});
  final IconData icon;
  final String message;

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 28),
      decoration: BoxDecoration(
        color: t.card,
        borderRadius: BorderRadius.circular(t.cardCorner),
        border: t.lightStrength == 0 ? Border.all(color: t.sep, width: .5) : null,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 28, color: t.label3),
          const SizedBox(height: 10),
          Text(
            message,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: Tok.actionSize, color: t.label2, height: 1.55),
          ),
        ],
      ),
    );
  }
}
