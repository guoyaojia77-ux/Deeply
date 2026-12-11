import 'package:material_ui/material_ui.dart';

import '../../core/tokens.dart';

enum DiffKind { unchanged, removed, added }

/// 逐段对比的一块。
@immutable
class DiffChunk {
  const DiffChunk(this.kind, this.text);
  final DiffKind kind;
  final String text;

  @override
  bool operator ==(Object other) => other is DiffChunk && other.kind == kind && other.text == text;

  @override
  int get hashCode => Object.hash(kind, text);
}

List<String> splitProfileParagraphs(String text) => [
  for (final line in text.replaceAll('\r\n', '\n').split('\n'))
    if (line.trim().isNotEmpty) line.trim(),
];

/// 按段落做 LCS 前后对比，稳定高亮新增 / 删去 / 保留段落。
List<DiffChunk> diffParagraphs(String before, String after) {
  final a = splitProfileParagraphs(before);
  final b = splitProfileParagraphs(after);
  if (a.isEmpty && b.isEmpty) return const [];
  if (a.isEmpty) return [for (final line in b) DiffChunk(DiffKind.added, line)];
  if (b.isEmpty) return [for (final line in a) DiffChunk(DiffKind.removed, line)];

  final m = a.length;
  final n = b.length;
  final dp = List.generate(m + 1, (_) => List<int>.filled(n + 1, 0));
  for (var i = m - 1; i >= 0; i--) {
    for (var j = n - 1; j >= 0; j--) {
      dp[i][j] = a[i] == b[j]
          ? dp[i + 1][j + 1] + 1
          : (dp[i + 1][j] >= dp[i][j + 1] ? dp[i + 1][j] : dp[i][j + 1]);
    }
  }

  final out = <DiffChunk>[];
  var i = 0;
  var j = 0;
  while (i < m && j < n) {
    if (a[i] == b[j]) {
      out.add(DiffChunk(DiffKind.unchanged, a[i]));
      i++;
      j++;
    } else if (dp[i + 1][j] >= dp[i][j + 1]) {
      out.add(DiffChunk(DiffKind.removed, a[i]));
      i++;
      } else {
      out.add(DiffChunk(DiffKind.added, b[j]));
      j++;
    }
  }
  while (i < m) {
    out.add(DiffChunk(DiffKind.removed, a[i++]));
  }
  while (j < n) {
    out.add(DiffChunk(DiffKind.added, b[j++]));
  }
  return out;
}

/// 档案前后逐段高亮对比视图（只用 Tok 色彩，不画通栏分割线）。
class ProfileDiffView extends StatelessWidget {
  const ProfileDiffView({
    super.key,
    required this.chunks,
    this.onlyChanges = false,
  });

  final List<DiffChunk> chunks;
  final bool onlyChanges;

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final visible = onlyChanges ? chunks.where((c) => c.kind != DiffKind.unchanged).toList() : chunks;
    if (visible.isEmpty) {
      return Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: t.card,
          borderRadius: BorderRadius.circular(t.cardCorner),
        ),
        child: Text(
          '前后没有文字变化',
          style: TextStyle(fontSize: Tok.actionSize, color: t.label2),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: t.card,
        borderRadius: BorderRadius.circular(t.cardCorner),
        border: t.lightStrength == 0 ? Border.all(color: t.sep, width: .5) : null,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < visible.length; i++) ...[
            if (i > 0) const SizedBox(height: 8),
            _DiffBlock(chunk: visible[i]),
          ],
        ],
      ),
    );
  }
}

class _DiffBlock extends StatelessWidget {
  const _DiffBlock({required this.chunk});
  final DiffChunk chunk;

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final (Color bg, Color badgeColor, String badge, TextDecoration? deco, Color textColor) = switch (chunk.kind) {
      DiffKind.added => (
        Tok.success.withValues(alpha: t.dark ? .18 : .10),
        Tok.success,
        '新增',
        null,
        t.label,
      ),
      DiffKind.removed => (
        t.seal.withValues(alpha: t.dark ? .18 : .10),
        t.seal,
        '删去',
        TextDecoration.lineThrough,
        t.label2,
      ),
      DiffKind.unchanged => (
        t.fill2.withValues(alpha: .55),
        t.label3,
        '保留',
        null,
        t.label2,
      ),
    };

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(t.controlCorner),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              badge,
              style: TextStyle(
                fontSize: Tok.captionSize,
                fontWeight: FontWeight.w600,
                color: badgeColor,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              chunk.text,
              style: TextStyle(
                fontSize: Tok.actionSize,
                color: textColor,
                height: 1.5,
                decoration: deco,
                decorationColor: t.seal,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
