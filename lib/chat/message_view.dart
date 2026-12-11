import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../agent/action_view.dart';
import '../agent/card_parser.dart';
import '../core/card_json.dart';
import '../core/sheet.dart';
import '../core/surface.dart';
import '../core/tokens.dart';
import '../core/widgets.dart';
import '../characters/avatar.dart';
import '../characters/char_wizard.dart';
import '../data/characters.dart';
import '../data/models.dart';
import '../ext/pack_card_view.dart';
import '../ext/skill_wizard.dart';
import '../kernel/api.dart';
import '../kernel/message_render.dart';
import '../kernel/slots.dart';
import '../llm/web_search.dart';
import 'markdown_lite.dart';
import 'web_sources.dart';

/// 用户消息：右侧淡墨色气泡。
class UserBubble extends StatelessWidget {
  const UserBubble({super.key, required this.msg, this.chatId = '', required this.fontSize, this.onDelete, this.onWithdraw});
  final Msg msg;
  final String chatId;
  final double fontSize;
  final VoidCallback? onDelete;
  final VoidCallback? onWithdraw;

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final msgCtx = <String, Object?>{'chatId': chatId, 'messageId': msg.id, 'role': msg.role, 'text': msg.content};
    return Align(
      alignment: Alignment.centerRight,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * .78),
        child: Pressable(
          haptic: false,
          onLongPress: () => showMsgMenu(
            context,
            text: msg.content,
            chatId: chatId,
            messageId: msg.id,
            role: msg.role,
            onDelete: onDelete,
            onWithdraw: onWithdraw,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              SlotHost(
                slot: SlotId.messageHeader,
                ctx: msgCtx,
                crossAxisAlignment: CrossAxisAlignment.end,
                padding: const EdgeInsets.only(bottom: 4),
              ),
              if (msg.images.isNotEmpty)
                Padding(
                  padding: EdgeInsets.only(bottom: msg.content.isEmpty ? 0 : 6),
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    alignment: WrapAlignment.end,
                    children: [
                      for (final p in msg.images)
                        ClipRRect(
                          borderRadius: BorderRadius.circular(t.cardCorner),
                          child: Image.file(
                            File(p),
                            width: msg.images.length == 1 ? 180 : 96,
                            height: msg.images.length == 1 ? 180 : 96,
                            fit: BoxFit.cover,
                            cacheWidth: 400,
                            errorBuilder: (_, _, _) => Container(width: 96, height: 96, color: t.fill2),
                          ),
                        ),
                    ],
                  ),
                ),
              for (final f in msg.files)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: FileChip(name: f.name, chars: f.text.length, truncated: f.truncated),
                ),
              if (msg.content.isNotEmpty)
                StyleBuilder(
                  component: StyleComponent.bubbleUser,
                  builder: (context, style) {
                    final radius = style?.radius ?? BorderRadius.circular(t.cardCorner);
                    final bg = style?.bg ?? t.bubbleFill;
                    final border = style != null && style.hasBorder
                        ? style.border
                        : (t.lightStrength > 0 ? null : Border.all(color: t.sep, width: .5));
                    final padding =
                        style?.padding ?? EdgeInsets.symmetric(horizontal: Tok.roundedInset(t.cardCorner), vertical: 12);
                    final shadow = style != null && style.hasShadow ? style.shadow : null;
                    final textStyle = TextStyle(fontSize: fontSize, height: 1.55, color: style?.fg ?? t.label)
                        .merge(style?.font);
                    Widget box = Container(
                      padding: padding,
                      decoration: BoxDecoration(
                        color: bg,
                        borderRadius: radius,
                        border: border,
                        boxShadow: shadow,
                      ),
                      child: MessageRenderScope(builder: (context, renderers) {
                        Widget fallback() => Text.rich(RpText.spansOf(msg.content, t), style: textStyle);
                        return tryRenderMessage(context, renderers: renderers, role: msg.role, text: msg.content,
                          chatId: chatId, messageId: msg.id, fallback: fallback) ?? fallback();
                      }),
                    );
                    box = applyComponentBlur(child: box, blur: style?.blur, borderRadius: radius);
                    return SurfaceLight(corners: radius, strength: .7, child: box);
                  },
                ),
              SlotHost(
                slot: SlotId.messageFooter,
                ctx: msgCtx,
                crossAxisAlignment: CrossAxisAlignment.end,
                padding: const EdgeInsets.only(top: 4),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 助手消息。三种排版：
/// - 问问：不加气泡，整宽 Markdown；
/// - 演故事：小说排版，*动作* 变斜体淡色；
/// - 陪聊：左边头像 + 一串短气泡，像在微信上聊。
/// 有多个版本（重新回答 / 多个开场白）时，下面有 ‹ 1/3 › 切换。
class AssistantMessage extends StatelessWidget {
  const AssistantMessage({
    super.key,
    required this.msg,
    required this.chatId,
    required this.fontSize,
    required this.streaming,
    required this.isLast,
    required this.onRetry,
    required this.onSwitch,
    this.mode = 'ask',
    this.ch,
    this.canRetry = true,
    this.onDelete,
    this.onRecharge,
  });
  final VoidCallback? onDelete;
  final Msg msg;
  final String chatId;
  final double fontSize;
  final bool streaming;
  final bool isLast;
  final bool canRetry;
  final String mode;
  final Character? ch;
  final VoidCallback onRetry;
  final VoidCallback? onRecharge;
  final void Function(int delta) onSwitch;

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final companion = mode == 'companion';
    final msgCtx = <String, Object?>{'chatId': chatId, 'messageId': msg.id, 'role': msg.role, 'text': msg.content};
    final children = <Widget>[
      SlotHost(
        slot: SlotId.messageHeader,
        ctx: msgCtx,
        padding: const EdgeInsets.only(bottom: 4),
      ),
    ];
    if (msg.reasoning.isNotEmpty) {
      children.add(
        ThinkBlock(
          key: ValueKey('think-${msg.id}-${msg.cur}'),
          text: msg.reasoning,
          thinking: streaming && msg.content.isEmpty,
          ms: msg.thinkMs,
        ),
      );
    }
    final progress = msg.v.webSearchProgress;
    final pluginSources = msg.v.pluginSources;
    final sources = msg.serverToolCalls != null
        ? WebSources.fromSteps(msg.serverToolCalls)
        : pluginSources != null
        ? WebSources.fromCalls(pluginSources.whereType<Map<String, dynamic>>())
        : progress?.sources;
    final pluginStatus = streaming ? msg.v.pluginProgress : null;
    final query = streaming ? progress?.query : null;
    if (pluginStatus != null || query != null || (sources != null && (sources.searched || sources.items.isNotEmpty))) {
      children.add(
        WebSourcesView(
          key: ValueKey('web-${msg.id}-${msg.cur}'),
          query: query,
          sources: sources,
          status: pluginStatus,
          plugin: pluginSources != null && msg.serverToolCalls == null,
        ),
      );
    }
    if (msg.content.isNotEmpty) {
      Widget prose(String text) => switch (mode) {
        'rp' => RpText(text, fontSize: fontSize),
        'companion' => _Bubbles(
          text: text,
          messageText: msg.content,
          chatId: chatId,
          messageId: msg.id,
          role: msg.role,
          fontSize: fontSize,
          onDelete: onDelete,
        ),
        _ => MarkdownLite(text, fontSize: fontSize, chatId: chatId, messageId: msg.id, streaming: streaming),
      };
      Widget defaultBody() => msg.v.agentCardsManaged || msg.v.actions.isNotEmpty
          ? _actionBody(msg, chatId, prose, streaming: streaming)
          : _cardBody(
              msg.content,
              chatId,
              '$chatId-${msg.id}-${msg.cur}',
              fontSize,
              prose,
              streaming: streaming,
              failed: msg.error != null,
            );
      final contentWidget = streaming
          ? defaultBody()
          : MessageRenderScope(
              builder: (ctx, renderers) =>
                  tryRenderMessage(
                    ctx,
                    renderers: renderers,
                    text: msg.content,
                    fallback: defaultBody,
                    chatId: chatId,
                    messageId: msg.id,
                    streaming: streaming,
                  ) ??
                  defaultBody(),
            );
      children.add(
        companion
            ? contentWidget
            : StyleBuilder(
                component: StyleComponent.bubbleAssistant,
                builder: (context, style) {
                  if (style == null) return contentWidget;
                  final radius = style.radius ?? BorderRadius.circular(t.cardCorner);
                  Widget inner = contentWidget;
                  if (style.textStyle case final ts?) {
                    inner = DefaultTextStyle.merge(style: ts, child: inner);
                  }
                  if (style.bg != null ||
                      style.hasBorder ||
                      style.padding != null ||
                      style.hasShadow ||
                      style.radius != null ||
                      (style.blur ?? 0) > 0) {
                    inner = Container(
                      padding: style.padding ?? const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      decoration: BoxDecoration(
                        color: style.bg,
                        borderRadius: radius,
                        border: style.hasBorder ? style.border : null,
                        boxShadow: style.hasShadow ? style.shadow : null,
                      ),
                      child: inner,
                    );
                    inner = applyComponentBlur(child: inner, blur: style.blur, borderRadius: radius);
                  }
                  return inner;
                },
              ),
      );
    } else if (streaming && msg.reasoning.isEmpty) {
      children.add(const Padding(padding: EdgeInsets.symmetric(vertical: 8), child: TypingDots()));
    }
    if (msg.error != null) {
      children.add(
        Container(
          margin: const EdgeInsets.only(top: 8),
          padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
          decoration: BoxDecoration(
            color: t.seal.withValues(alpha: .08),
            borderRadius: BorderRadius.circular(t.controlCorner),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      msg.error!,
                      style: TextStyle(color: t.seal, fontSize: Tok.actionSize, fontWeight: FontWeight.w600),
                    ),
                    if (onRecharge != null)
                      Pressable(
                        onTap: onRecharge,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          child: Text('去充值', style: TextStyle(color: t.accent, fontSize: Tok.actionSize)),
                        ),
                      ),
                    if (msg.errorHint != null && onRecharge == null) ...[
                      const SizedBox(height: 3),
                      Text(
                        msg.errorHint!,
                        style: TextStyle(color: t.label2, fontSize: Tok.captionSize),
                      ),
                    ],
                  ],
                ),
              ),
              if (isLast)
                Pressable(
                  onTap: onRetry,
                  child: Container(
                    padding: EdgeInsets.symmetric(horizontal: Tok.roundedInset(t.cardCorner), vertical: 8),
                    decoration: BoxDecoration(color: t.card, borderRadius: BorderRadius.circular(t.cardCorner)),
                    child: Text(
                      '重试',
                      style: TextStyle(color: t.label, fontSize: Tok.actionSize, fontWeight: FontWeight.w600),
                    ),
                  ),
                ),
            ],
          ),
        ),
      );
    }
    final versions = msg.versions.length;
    if (!streaming && (msg.content.isNotEmpty || versions > 1) && (!companion || isLast)) {
      children.add(
        Padding(
          padding: EdgeInsets.only(top: companion ? 2 : 4),
          child: Row(
            children: [
              if (versions > 1) ...[
                _Act(
                  icon: Icons.chevron_left_rounded,
                  label: '上一个版本',
                  onTap: msg.cur > 0 ? () => onSwitch(-1) : null,
                  pad: 4,
                ),
                Text(
                  '${msg.cur + 1}/$versions',
                  style: TextStyle(
                    fontSize: Tok.captionSize,
                    color: t.label2,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                _Act(
                  icon: Icons.chevron_right_rounded,
                  label: '下一个版本',
                  onTap: msg.cur < versions - 1 ? () => onSwitch(1) : null,
                  pad: 4,
                ),
                const SizedBox(width: 10),
              ],
              if (msg.content.isNotEmpty)
                _Act(
                  icon: Icons.content_copy_rounded,
                  label: '复制',
                  onTap: () {
                    Clipboard.setData(ClipboardData(text: msg.content));
                    showToast(context, '已复制');
                  },
                ),
              if (isLast && canRetry) _Act(icon: Icons.refresh_rounded, label: '重新回答', onTap: onRetry),
            ],
          ),
        ),
      );
    }
    children.add(
      SlotHost(
        slot: SlotId.messageFooter,
        ctx: msgCtx,
        padding: const EdgeInsets.only(top: 6),
      ),
    );
    final col = Column(crossAxisAlignment: CrossAxisAlignment.start, children: children);
    final body = companion || streaming
        ? col
        : GestureDetector(
            behavior: HitTestBehavior.opaque,
            onLongPress: () {
              HapticFeedback.mediumImpact();
              showMsgMenu(context, text: msg.content, chatId: chatId, messageId: msg.id, role: msg.role, onDelete: onDelete);
            },
            child: col,
          );
    if (!companion) return body;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        CharAvatar(ch: ch, size: 36),
        const SizedBox(width: 10),
        Expanded(child: body),
      ],
    );
  }
}

/// 陪聊：一段回答按行拆成几条短气泡。
class _Bubbles extends StatelessWidget {
  const _Bubbles({
    required this.text,
    required this.messageText,
    required this.chatId,
    required this.messageId,
    required this.role,
    required this.fontSize,
    this.onDelete,
  });
  final String text;
  final String messageText;
  final String chatId;
  final String messageId;
  final String role;
  final double fontSize;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final parts = text.split(RegExp(r'\n+')).map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
    return StyleBuilder(
      component: StyleComponent.bubbleAssistant,
      builder: (context, style) {
        final radius = style?.radius ??
            BorderRadius.only(
              topLeft: Radius.circular(t.controlCorner),
              topRight: Radius.circular(t.cardCorner),
              bottomLeft: Radius.circular(t.cardCorner),
              bottomRight: Radius.circular(t.cardCorner),
            );
        final bg = style?.bg ?? t.card;
        final border = style != null && style.hasBorder ? style.border : Border.all(color: t.sep, width: .5);
        final pad = style?.padding ?? const EdgeInsets.symmetric(horizontal: 16, vertical: 8);
        final shadow = style != null && style.hasShadow ? style.shadow : null;
        final textStyle = TextStyle(fontSize: fontSize, height: 1.5, color: style?.fg ?? t.label).merge(style?.font);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final p in parts)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * .7),
                  child: Pressable(
                    haptic: false,
                    onLongPress: () => showMsgMenu(
                      context,
                      text: messageText,
                      chatId: chatId,
                      messageId: messageId,
                      role: role,
                      onDelete: onDelete,
                    ),
                    child: applyComponentBlur(
                      blur: style?.blur,
                      borderRadius: radius,
                      child: Container(
                        padding: pad,
                        decoration: BoxDecoration(
                          color: bg,
                          borderRadius: radius,
                          border: border,
                          boxShadow: shadow,
                        ),
                        child: Text(p, style: textStyle),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

/// 演故事：小说排版。*动作、神态* 斜体淡色，其余正常；段落之间留白。
class RpText extends StatelessWidget {
  const RpText(this.text, {super.key, required this.fontSize});
  final String text;
  final double fontSize;

  static final _act = RegExp(r'\*{1,2}([^*]+?)\*{1,2}');

  static TextSpan spansOf(String p, Tok t) {
    final out = <TextSpan>[];
    var i = 0;
    for (final m in _act.allMatches(p)) {
      if (m.start > i) out.add(TextSpan(text: p.substring(i, m.start)));
      out.add(
        TextSpan(
          text: m.group(1),
          style: TextStyle(fontStyle: FontStyle.italic, color: t.label2),
        ),
      );
      i = m.end;
    }
    if (i < p.length) out.add(TextSpan(text: p.substring(i)));
    return TextSpan(children: out);
  }

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final paras = text.split('\n').map((s) => s.trim()).where((s) => s.isNotEmpty);
    TextSpan spans(String p) {
      final out = <TextSpan>[];
      var i = 0;
      for (final m in _act.allMatches(p)) {
        if (m.start > i) out.add(TextSpan(text: p.substring(i, m.start)));
        out.add(
          TextSpan(
            text: m.group(1),
            style: TextStyle(fontStyle: FontStyle.italic, color: t.label2),
          ),
        );
        i = m.end;
      }
      if (i < p.length) out.add(TextSpan(text: p.substring(i)));
      return TextSpan(children: out);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final p in paras)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text.rich(
              spans(p),
              style: TextStyle(fontSize: fontSize, height: 1.75, color: t.label, letterSpacing: .2),
            ),
          ),
      ],
    );
  }
}

/// 长按弹出的小菜单（底部一张圆角卡片），返回选中项的 id。
/// items：(图标, 文字, id, 是否危险操作)
Future<String?> showMenuSheet(BuildContext context, List<(IconData, String, String, bool)> items) {
  return showModalBottomSheet<String>(
    context: context,
    backgroundColor: Colors.transparent,
    sheetAnimationStyle: Tok.of(context).motion ? null : AnimationStyle.noAnimation,
    builder: (ctx) => SafeArea(
      minimum: const EdgeInsets.fromLTRB(20, 0, 20, 12),
      child: SheetSurface(
        inset: true,
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final (icon, label, id, danger) in items)
                SheetListRow(
                  title: label,
                  icon: icon,
                  danger: danger,
                  chevron: false,
                  onTap: () => Navigator.pop(ctx, id),
                ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// 长按消息的菜单：复制、插件操作（`message.actions` 插槽）、选择文字、撤回、删除（可撤销）。
Future<void> showMsgMenu(
  BuildContext context, {
  required String text,
  String chatId = '',
  String messageId = '',
  String role = '',
  VoidCallback? onDelete,
  VoidCallback? onWithdraw,
}) async {
  final t = Tok.of(context);
  final slots = maybeSlots(context);
  final msgCtx = <String, Object?>{'chatId': chatId, 'messageId': messageId, 'role': role, 'text': text};
  final slotItems = slots == null
      ? const <SlotMenuItem>[]
      : await collectSlotMenuItems(slots, SlotId.messageActions, msgCtx);
  if (!context.mounted) return;
  final pick = await showModalBottomSheet<String>(
    context: context,
    backgroundColor: Colors.transparent,
    sheetAnimationStyle: t.motion ? null : AnimationStyle.noAnimation,
    builder: (ctx) => SafeArea(
      minimum: const EdgeInsets.fromLTRB(20, 0, 20, 12),
      child: SheetSurface(
        inset: true,
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (text.isNotEmpty)
                SheetListRow(
                  title: '复制',
                  icon: Icons.content_copy_rounded,
                  chevron: false,
                  onTap: () => Navigator.pop(ctx, 'copy'),
                ),
              for (var i = 0; i < slotItems.length; i++)
                SheetListRow(
                  title: slotItems[i].label,
                  subtitle: slotItems[i].sub.isEmpty ? null : slotItems[i].sub,
                  leading: slotItems[i].icon,
                  icon: slotItems[i].icon == null ? Icons.extension_outlined : null,
                  chevron: false,
                  onTap: () => Navigator.pop(ctx, 'slot:$i'),
                ),
              if (text.isNotEmpty)
                SheetListRow(
                  title: '选择文字',
                  icon: Icons.text_fields_rounded,
                  chevron: false,
                  onTap: () => Navigator.pop(ctx, 'select'),
                ),
              if (onWithdraw != null)
                SheetListRow(
                  title: '撤回重新编辑',
                  icon: Icons.undo_rounded,
                  chevron: false,
                  onTap: () => Navigator.pop(ctx, 'withdraw'),
                ),
              if (onDelete != null)
                SheetListRow(
                  title: '删除这条',
                  icon: Icons.delete_outline_rounded,
                  danger: true,
                  chevron: false,
                  onTap: () => Navigator.pop(ctx, 'del'),
                ),
            ],
          ),
        ),
      ),
    ),
  );
  if (!context.mounted) return;
  if (pick != null && pick.startsWith('slot:')) {
    final idx = int.parse(pick.substring(5));
    await slotItems[idx].onTap(context);
    return;
  }
  switch (pick) {
    case 'copy':
      Clipboard.setData(ClipboardData(text: text));
      showToast(context, '已复制');
    case 'select':
      showModalBottomSheet(
        context: context,
        isScrollControlled: true,
        backgroundColor: t.bg,
        shape: RoundedRectangleBorder(borderRadius: t.cardTopCorners),
        builder: (ctx) => SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * .7),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 24, 20, 24),
              child: SelectableText(
                text,
                style: TextStyle(fontSize: Tok.bodySize, height: 1.65, color: t.label),
              ),
            ),
          ),
        ),
      );
    case 'del':
      onDelete?.call();
    case 'withdraw':
      onWithdraw?.call();
  }
}

class _Act extends StatelessWidget {
  const _Act({required this.icon, required this.label, required this.onTap, this.pad = 18});
  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final double pad;

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    return Semantics(
      button: true,
      label: label,
      child: Pressable(
        onTap: onTap,
        child: Padding(
          padding: EdgeInsets.fromLTRB(0, 8, pad, 8),
          child: Icon(
            icon,
            size: pad < 10 ? 22 : 18,
            color: onTap == null ? t.label3.withValues(alpha: .35) : t.label3,
          ),
        ),
      ),
    );
  }
}

/// 思考过程：想的时候展开、字淡；想完自动收起成一行「已思考 X 秒」，点开可看。
class ThinkBlock extends StatefulWidget {
  const ThinkBlock({super.key, required this.text, required this.thinking, this.ms});
  final String text;
  final bool thinking;
  final int? ms;

  @override
  State<ThinkBlock> createState() => _ThinkBlockState();
}

class _ThinkBlockState extends State<ThinkBlock> {
  bool? _userOpen;

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final open = _userOpen ?? widget.thinking;
    final secs = widget.ms == null ? null : (widget.ms! / 1000).toStringAsFixed(widget.ms! < 10000 ? 1 : 0);
    final title = widget.thinking ? '正在思考' : (secs == null ? '思考过程' : '已思考 $secs 秒');
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Pressable(
            onTap: () => setState(() => _userOpen = !open),
            child: SurfaceLight(
              corners: BorderRadius.circular(t.cardCorner),
              strength: .6,
              child: Container(
                padding: EdgeInsets.symmetric(horizontal: Tok.roundedInset(t.cardCorner), vertical: 8),
                decoration: BoxDecoration(color: t.chipFill, borderRadius: BorderRadius.circular(t.cardCorner)),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (widget.thinking) ...[const _Breath(), const SizedBox(width: 8)],
                    Text(
                      title,
                      style: TextStyle(fontSize: Tok.captionSize, color: t.label2),
                    ),
                    const SizedBox(width: 2),
                    AnimatedRotation(
                      turns: open ? .5 : 0,
                      duration: const Duration(milliseconds: 260),
                      child: Icon(Icons.expand_more_rounded, size: Tok.smallIconSize, color: t.label3),
                    ),
                  ],
                ),
              ),
            ),
          ),
          AnimatedSize(
            duration: const Duration(milliseconds: 300),
            curve: Curves.easeOutCubic,
            alignment: Alignment.topLeft,
            child: open
                ? Container(
                    margin: const EdgeInsets.only(top: 8, left: 8),
                    padding: const EdgeInsets.only(left: 12),
                    decoration: BoxDecoration(
                      border: Border(left: BorderSide(color: t.fill, width: 2)),
                    ),
                    child: Text(
                      widget.text,
                      style: TextStyle(fontSize: Tok.actionSize, height: 1.65, color: t.label2),
                    ),
                  )
                : const SizedBox(width: double.infinity),
          ),
        ],
      ),
    );
  }
}

class _Breath extends StatefulWidget {
  const _Breath();
  @override
  State<_Breath> createState() => _BreathState();
}

class _BreathState extends State<_Breath> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1100))..repeat(reverse: true);
  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    return FadeTransition(
      opacity: Tween(begin: .25, end: 1.0).animate(_c),
      child: Container(
        width: 7,
        height: 7,
        decoration: BoxDecoration(color: t.seal, shape: BoxShape.circle),
      ),
    );
  }
}

/// 还没出字时的三个点。
class TypingDots extends StatefulWidget {
  const TypingDots({super.key});
  @override
  State<TypingDots> createState() => _TypingDotsState();
}

class _TypingDotsState extends State<TypingDots> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1200))..repeat();
  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    return AnimatedBuilder(
      animation: _c,
      builder: (_, _) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < 3; i++)
            Container(
              margin: const EdgeInsets.only(right: 8),
              width: 7,
              height: 7,
              decoration: BoxDecoration(
                color: t.label3.withValues(alpha: (.3 + .7 * (1 - ((_c.value * 3 - i) % 3).clamp(0, 1))).clamp(.3, 1)),
                shape: BoxShape.circle,
              ),
            ),
        ],
      ),
    );
  }
}

Widget _actionBody(Msg message, String chatId, Widget Function(String) prose, {required bool streaming}) {
  final text = message.content;
  final cards = parseActionCards(text);
  final children = <Widget>[];
  var end = 0;
  for (var i = 0; i < cards.length; i++) {
    final card = cards[i];
    final before = text.substring(end, card.start).trim();
    if (before.isNotEmpty) children.add(prose(before));
    end = card.end;
    final key = actionCardId(message.id, message.cur, card, text);
    final record = message.v.actions.where((item) => item['cardHash'] == key).firstOrNull;
    if (record == null) {
      if (streaming) children.add(const _ActionCardWriting());
      continue;
    }
    final json = card.json;
    final fence = json == null ? '' : '${'\x60' * 3}deeply-${card.fence}\n${jsonEncode(json)}\n${'\x60' * 3}';
    Widget? legacy(VoidCallback? confirm) {
      if (json == null) return null;
      final detail = confirm == null;
      return switch (card.fence) {
        'plugin' when splitPluginCard(fence)?.card != null => PluginCardView(
          card: json,
          cardKey: key,
          detailOnly: detail,
          onConfirm: confirm,
        ),
        'skill' when splitSkillCard(fence)?.card != null => SkillCardView(
          card: json,
          cardKey: key,
          detailOnly: detail,
          onConfirm: confirm,
        ),
        'character' when splitCharCard(fence)?.card != null => CharCardView(
          card: json,
          cardKey: key,
          detailOnly: detail,
          onConfirm: confirm,
        ),
        _ => null,
      };
    }

    children.add(
      AgentReceiptView(
        key: ValueKey('$key/$i'),
        reply: message,
        chatId: chatId,
        ordinal: i,
        card: card,
        record: record,
        legacy: legacy,
      ),
    );
  }
  final after = text.substring(end).trim();
  if (after.isNotEmpty) children.add(prose(after));
  return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children);
}

typedef _CardView = Widget Function(Map<String, dynamic> card, String cardKey, String chatId);
typedef _CardStyle = ({_CardView view, Widget writing, String failure});

const _cardFailure = '（没整理成功，跟我说『重新生成』就好）';
final _cardStyles = <CardParts? Function(String), _CardStyle>{
  splitCharCard: (
    view: (card, key, _) => CharCardView(card: card, cardKey: key),
    writing: const CharCardWriting(),
    failure: '（角色没写成功，跟我说「重新生成」就好）',
  ),
  splitSkillCard: (
    view: (card, key, _) => SkillCardView(card: card, cardKey: key),
    writing: const SkillCardWriting(),
    failure: _cardFailure,
  ),
  splitPluginCard: (
    view: (card, key, _) => PluginCardView(card: card, cardKey: key),
    writing: const _ActionCardWriting(),
    failure: _cardFailure,
  ),
};

Widget _cardBody(
  String text,
  String chatId,
  String cardKey,
  double fontSize,
  Widget Function(String) prose, {
  required bool streaming,
  required bool failed,
}) {
  ({CardParts parts, _CardStyle style})? first;
  for (final entry in _cardStyles.entries) {
    final parts = entry.key(text);
    if (parts != null &&
        (first == null || parts.before.length < first.parts.before.length)) {
      first = (parts: parts, style: entry.value);
    }
  }
  if (first == null) return prose(text);
  final (:parts, :style) = first;
  final card = parts.card;
  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (parts.before.isNotEmpty) prose(parts.before),
      if (parts.writing)
        style.writing
      else if (card == null)
        MarkdownLite(style.failure, fontSize: fontSize)
      else
        style.view(card, cardKey, chatId),
      if (parts.after.isNotEmpty)
        _cardBody(parts.after, chatId, '$cardKey-next', fontSize, prose, streaming: streaming, failed: failed),
    ],
  );
}

class _ActionCardWriting extends StatelessWidget {
  const _ActionCardWriting();

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 12),
    child: Row(
      children: [
        const TypingDots(),
        const SizedBox(width: 8),
        Text(
          '正在整理……',
          style: TextStyle(
            fontSize: Tok.actionSize,
            color: Tok.of(context).label2,
          ),
        ),
      ],
    ),
  );
}

/// 文件卡片：图标、文件名、大约多少字。气泡里和输入框上方都用它。
class FileChip extends StatelessWidget {
  const FileChip({super.key, required this.name, required this.chars, this.truncated = false, this.onRemove});
  final String name;
  final int chars;
  final bool truncated;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final size = chars >= 10000 ? '${(chars / 10000).toStringAsFixed(1)} 万字' : '$chars 字';
    final ext = name.contains('.') ? name.split('.').last.toUpperCase() : '';
    final inset = Tok.roundedInset(t.cardCorner);
    const removeInset = 8.0;
    return Container(
      constraints: const BoxConstraints(maxWidth: 260),
      padding: EdgeInsets.fromLTRB(inset, 8, inset - (onRemove == null ? 0 : removeInset), 8),
      decoration: BoxDecoration(
        color: t.card,
        borderRadius: BorderRadius.circular(t.cardCorner),
        border: Border.all(color: t.sep, width: .5),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 36,
            height: 36,
            alignment: Alignment.center,
            decoration: BoxDecoration(color: t.fill2, borderRadius: BorderRadius.circular(t.controlCorner)),
            child: ext.isEmpty || ext.length > 4
                ? Icon(Icons.description_outlined, size: Tok.rowIconSize, color: t.label2)
                : Text(
                    ext,
                    style: TextStyle(fontSize: Tok.captionSize, fontWeight: FontWeight.w500, color: t.label2),
                  ),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: Tok.actionSize, color: t.label),
                ),
                Text(
                  truncated ? '约 $size · 只附了前面一部分' : '约 $size',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: Tok.captionSize, color: t.label3),
                ),
              ],
            ),
          ),
          if (onRemove != null)
            Pressable(
              onTap: onRemove,
              child: Padding(
                padding: const EdgeInsets.all(removeInset),
                child: Icon(Icons.close_rounded, size: 18, color: t.label3),
              ),
            ),
        ],
      ),
    );
  }
}
