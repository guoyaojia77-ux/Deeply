import 'package:material_ui/material_ui.dart';

import '../core/tokens.dart';
import '../kernel/api.dart';
import '../kernel/message_render.dart';

/// 够用的 Markdown：标题、粗体、行内代码、代码块、列表、引用、分隔线。
/// 表格先按等宽原样显示。只做排版，不执行任何东西。
/// 非流式且代码块闭合时，会先查 `render.message` 能力（[renderersProvider]）；出错自动回退为代码块。
class MarkdownLite extends StatelessWidget {
  const MarkdownLite(
    this.text, {
    super.key,
    required this.fontSize,
    this.chatId = '',
    this.messageId = '',
    this.streaming = false,
    this.enableRenderers = true,
  });
  final String text;
  final double fontSize;
  final String chatId;
  final String messageId;
  final bool streaming;
  final bool enableRenderers;

  @override
  Widget build(BuildContext context) {
    if (!enableRenderers || streaming) {
      return _buildBlocks(context, const []);
    }
    return MessageRenderScope(builder: _buildBlocks);
  }

  Widget _buildBlocks(BuildContext context, List<MessageRenderer> renderers) {
    final t = Tok.of(context);
    final base = TextStyle(fontSize: fontSize, height: 1.7, color: t.label);
    final mono = TextStyle(fontFamily: 'monospace', fontSize: fontSize * .86, height: 1.5, color: t.label);
    final blocks = <Widget>[];
    final lines = text.split('\n');
    var i = 0;
    var gapPending = false;

    void add(Widget w) {
      if (blocks.isNotEmpty) blocks.add(SizedBox(height: gapPending ? 10 : 4));
      gapPending = false;
      blocks.add(w);
    }

    while (i < lines.length) {
      final line = lines[i];
      final trimmed = line.trimLeft();
      if (trimmed.startsWith('```')) {
        final info = trimmed.substring(3).trim();
        final lang = info.isEmpty ? '' : info.split(RegExp(r'\s+')).first;
        final code = <String>[];
        i++;
        while (i < lines.length && !lines[i].trimLeft().startsWith('```')) {
          code.add(lines[i]);
          i++;
        }
        final closed = i < lines.length;
        i++;
        final codeText = code.join('\n');
        Widget fallback() => Container(
          width: double.infinity,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(color: t.fill2, borderRadius: BorderRadius.circular(t.controlCorner)),
          child: SingleChildScrollView(scrollDirection: Axis.horizontal, child: Text(codeText, style: mono)),
        );
        final rendered = enableRenderers && !streaming && closed && lang.isNotEmpty
            ? tryRenderCodeBlock(
                context,
                renderers: renderers,
                lang: lang,
                code: codeText,
                fallback: fallback,
                chatId: chatId,
                messageId: messageId,
                streaming: streaming,
                closed: closed,
              )
            : null;
        add(KeyedSubtree(key: ValueKey(i), child: rendered ?? fallback()));
        continue;
      }
      if (trimmed.isEmpty) {
        gapPending = true;
        i++;
        continue;
      }
      if (trimmed.startsWith('|')) {
        final rows = <String>[];
        while (i < lines.length && lines[i].trimLeft().startsWith('|')) {
          rows.add(lines[i].trim());
          i++;
        }
        add(
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Text(rows.join('\n'), style: mono),
          ),
        );
        continue;
      }
      final h = RegExp(r'^(#{1,6})\s+(.*)').firstMatch(trimmed);
      if (h != null) {
        final level = h.group(1)!.length;
        add(
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text.rich(
              _inline(h.group(2)!, base, mono, t),
              style: base.copyWith(fontSize: fontSize + (level <= 2 ? 3 : 1), fontWeight: FontWeight.w600, height: 1.5),
            ),
          ),
        );
        i++;
        continue;
      }
      if (RegExp(r'^(-{3,}|\*{3,}|_{3,})$').hasMatch(trimmed)) {
        add(Divider(height: 12, thickness: .5, color: t.sep));
        i++;
        continue;
      }
      if (trimmed.startsWith('>')) {
        add(
          Container(
            padding: const EdgeInsets.only(left: 12),
            decoration: BoxDecoration(
              border: Border(left: BorderSide(color: t.fill, width: 3)),
            ),
            child: Text.rich(
              _inline(trimmed.replaceFirst(RegExp(r'^>\s?'), ''), base, mono, t),
              style: base.copyWith(color: t.label2),
            ),
          ),
        );
        i++;
        continue;
      }
      final indent = (line.length - trimmed.length) ~/ 2;
      final ul = RegExp(r'^[-*•+]\s+(.*)').firstMatch(trimmed);
      final ol = RegExp(r'^(\d+)[.、)]\s*(.*)').firstMatch(trimmed);
      if (ul != null || ol != null) {
        final marker = ul != null ? '•' : '${ol!.group(1)}.';
        final body = ul != null ? ul.group(1)! : ol!.group(2)!;
        add(
          Padding(
            padding: EdgeInsets.only(left: 4.0 + indent * 16),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: ul != null ? 18 : 24,
                  child: Text(
                    marker,
                    style: base.copyWith(color: t.label2, fontWeight: FontWeight.w600),
                  ),
                ),
                Expanded(child: Text.rich(_inline(body, base, mono, t), style: base)),
              ],
            ),
          ),
        );
        i++;
        continue;
      }
      add(Text.rich(_inline(trimmed, base, mono, t), style: base));
      i++;
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: blocks);
  }

  static final _inlineRe = RegExp(r'\*\*(.+?)\*\*|`([^`]+)`|\*(?!\s)(.+?)\*');

  TextSpan _inline(String s, TextStyle base, TextStyle mono, Tok t) {
    final spans = <InlineSpan>[];
    var last = 0;
    for (final m in _inlineRe.allMatches(s)) {
      if (m.start > last) spans.add(TextSpan(text: s.substring(last, m.start)));
      if (m.group(1) != null) {
        spans.add(
          TextSpan(
            text: m.group(1),
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
        );
      } else if (m.group(2) != null) {
        spans.add(
          TextSpan(
            text: ' ${m.group(2)} ',
            style: mono.copyWith(backgroundColor: t.fill2),
          ),
        );
      } else {
        spans.add(
          TextSpan(
            text: m.group(3),
            style: const TextStyle(fontStyle: FontStyle.italic),
          ),
        );
      }
      last = m.end;
    }
    if (last < s.length) spans.add(TextSpan(text: s.substring(last)));
    return TextSpan(children: spans);
  }
}
