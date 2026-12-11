// 插件界面弹层与确认框（契约 §4、§9 M3）。负责人：反重力。
import 'package:material_ui/material_ui.dart';

import '../core/sheet.dart';
import '../core/tokens.dart';
import '../core/widgets.dart';
import 'ui_schema.dart';

final _openUiSheetRoutes = <ModalRoute<Object?>, Object?>{};

/// 弹出一个由 `UiNode` 描述的底部卡片页，返回关闭时通过 [closeUiSheet] 传出的结果；手动下滑或点遮罩返回 null。
Future<Object?> showUiSheet(
  BuildContext context, {
  required Map<String, dynamic> node,
  required void Function(String actionId, Object? data) onAction,
  String? baseDir,
  Object? Function(String key)? settingsValue,
  void Function(String key, Object? value)? onSettingChanged,
  String? title,
  Object? owner,
}) {
  return showAppSheet<Object?>(
    context,
    (ctx, scroll) => _UiSheetBody(
      scroll: scroll,
      node: node,
      onAction: onAction,
      baseDir: baseDir,
      settingsValue: settingsValue,
      onSettingChanged: onSettingChanged,
      title: title,
      owner: owner,
    ),
    size: .65,
    avoidKeyboard: true,
  );
}

/// 关闭当前最顶层由 [showUiSheet] 打开的弹层，并把 [result] 交给 `showUiSheet` 的 Future。
void closeUiSheet(BuildContext context, [Object? result, Object? owner]) {
  for (final entry in _openUiSheetRoutes.entries.toList().reversed) {
    final route = entry.key;
    if (!route.isActive || owner != null && !identical(entry.value, owner)) continue;
    final nav = route.navigator;
    if (nav == null) continue;
    if (route.isCurrent) {
      nav.pop(result);
    } else {
      nav.removeRoute(route, result);
    }
    return;
  }
}

/// 插件确认框（`deeply.ui.confirm(text)`）：风格与现有确认弹窗一致，点确定返回 true，取消或点外侧返回 false。
Future<bool> showUiConfirm(
  BuildContext context,
  String text, {
  String? title,
  String confirmLabel = '确定',
  String cancelLabel = '取消',
}) async {
  final t = Tok.of(context);
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: t.card,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(t.cardCorner)),
      title: title == null ? null : Text(title, style: t.dialogTitleStyle),
      content: Text(
        text,
        style: TextStyle(color: title == null ? t.label : t.label2, fontSize: Tok.bodySize, height: 1.5),
      ),
      actions: [
        SecondaryButton(label: cancelLabel, neutral: true, onTap: () => Navigator.pop(ctx, false)),
        SecondaryButton(label: confirmLabel, onTap: () => Navigator.pop(ctx, true)),
      ],
    ),
  );
  return ok == true;
}

class _UiSheetBody extends StatefulWidget {
  const _UiSheetBody({
    required this.scroll,
    required this.node,
    required this.onAction,
    this.baseDir,
    this.settingsValue,
    this.onSettingChanged,
    this.title,
    this.owner,
  });

  final ScrollController scroll;
  final Map<String, dynamic> node;
  final void Function(String actionId, Object? data) onAction;
  final String? baseDir;
  final Object? Function(String key)? settingsValue;
  final void Function(String key, Object? value)? onSettingChanged;
  final String? title;
  final Object? owner;

  @override
  State<_UiSheetBody> createState() => _UiSheetBodyState();
}

class _UiSheetBodyState extends State<_UiSheetBody> {
  ModalRoute<Object?>? _route;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route != null && _route != route) {
      if (_route != null) _openUiSheetRoutes.remove(_route);
      _route = route;
      _openUiSheetRoutes[route] = widget.owner;
    }
  }

  @override
  void dispose() {
    if (_route != null) _openUiSheetRoutes.remove(_route);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: Column(
        children: [
          if (widget.title != null && widget.title!.isNotEmpty)
            SheetHeader(title: widget.title!)
          else
            const SheetHandle(),
          Expanded(
            child: SingleChildScrollView(
              controller: widget.scroll,
              padding: const EdgeInsets.fromLTRB(Tok.pageInset, 12, Tok.pageInset, 24),
              child: UiNodeView(
                node: widget.node,
                onAction: widget.onAction,
                baseDir: widget.baseDir,
                settingsValue: widget.settingsValue,
                onSettingChanged: widget.onSettingChanged,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
