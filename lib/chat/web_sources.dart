import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/tokens.dart';
import '../core/widgets.dart';
import '../llm/web_search.dart';

class WebSourcesView extends StatefulWidget {
  const WebSourcesView({super.key, required this.query, required this.sources, this.status, this.plugin = false});

  final String? query;
  final WebSources? sources;

  /// 插件正在做的事，原样显示。
  final String? status;

  /// 来源是插件给的（不一定是搜索）。
  final bool plugin;

  @override
  State<WebSourcesView> createState() => _WebSourcesViewState();
}

class _WebSourcesViewState extends State<WebSourcesView> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final query = widget.query;
    final sources = widget.sources;
    final items = sources?.items ?? const <WebSource>[];
    final label = switch (query) {
      _ when widget.status != null => widget.status!,
      '' => '正在搜索…',
      final q? => '正在搜索：$q',
      null when widget.plugin => '插件参考了 ${items.length} 个网页',
      null => '已${sources?.searched == true ? '搜索' : '阅读'} ${items.length} 个网页',
    };

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Pressable(
            onTap: items.isEmpty ? null : () => setState(() => _expanded = !_expanded),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: Tok.captionSize, color: t.label3),
                    ),
                  ),
                  if (items.isNotEmpty)
                    Icon(
                      _expanded ? Icons.expand_less_rounded : Icons.expand_more_rounded,
                      size: Tok.smallIconSize,
                      color: t.label3,
                    ),
                ],
              ),
            ),
          ),
          if (_expanded && items.isNotEmpty)
            Container(
              decoration: BoxDecoration(color: t.card, borderRadius: BorderRadius.circular(t.cardCorner)),
              child: Column(
                children: [
                  for (final source in items)
                    Pressable(
                      onTap: () async {
                        final opened = await launchUrl(
                          source.url,
                          mode: LaunchMode.externalApplication,
                        ).catchError((_) => false);
                        if (!opened && context.mounted) showToast(context, '打不开这个网页');
                      },
                      child: Padding(
                        padding: EdgeInsets.symmetric(horizontal: Tok.roundedInset(t.cardCorner), vertical: 8),
                        child: Row(
                          children: [
                            Icon(Icons.language_rounded, size: Tok.smallIconSize, color: t.label3),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                source.title.isEmpty ? source.site : '${source.site} · ${source.title}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: Tok.captionSize, color: t.label),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Icon(Icons.open_in_new_rounded, size: Tok.smallIconSize, color: t.label3),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
