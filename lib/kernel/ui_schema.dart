// 界面描述渲染（契约 §5.2）。负责人：反重力。签名定死：UiNodeView(node:, onAction:)。
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';

import '../chat/markdown_lite.dart';
import '../chat/message_view.dart' show showMenuSheet;
import '../core/appearance.dart';
import '../core/sheet.dart';
import '../core/surface.dart';
import '../core/tokens.dart';
import '../core/widgets.dart';
import '../plugins/host.dart';
import '../plugins/manifest.dart' show safePath;
import '../plugins/plugin_ui.dart';
import '../plugins/store.dart';
import 'slots.dart';

/// 把 JS 插件给的界面描述 `{type, props, children, on}` 画成原生控件，样式取 Tok。
/// onAction(actionId, data)：on.tap 传 props.data；on.change 传 {...props.data, value: 新值}。
class UiNodeView extends StatelessWidget {
  const UiNodeView({
    super.key,
    required this.node,
    required this.onAction,
    this.baseDir,
    this.settingsValue,
    this.onSettingChanged,
  });
  final Map<String, dynamic> node;
  final void Function(String actionId, Object? data) onAction;

  /// 插件目录，图片 / svg / webview 的相对路径从这里找。
  final String? baseDir;

  /// `props.bind` 绑定设置键时读取初始值（可选，构造函数原有参数不变）。
  final Object? Function(String key)? settingsValue;

  /// `props.bind` 绑定设置键时写回新值（可选）。
  final void Function(String key, Object? value)? onSettingChanged;

  @override
  Widget build(BuildContext context) {
    final type = node['type'];
    if (type is! String || type.isEmpty) return const SizedBox.shrink();
    final props = _mapOf(node['props']);
    if (props['visible'] == false) return const SizedBox.shrink();
    final nodeId = _strOrNull(node['id']);
    final ctrlKey = nodeId == null ? null : ValueKey<String>('ui-ctrl:$nodeId');
    final children = _listOfMaps(node['children']);
    final on = _mapOf(node['on']);
    final t = Tok.of(context);

    Widget? built;
    var handlesTap = false;

    switch (type) {
      case 'column':
        built = _buildFlex(Axis.vertical, props, children);
      case 'row':
        built = _buildFlex(Axis.horizontal, props, children);
      case 'stack':
        built = _buildStack(props, children);
      case 'spacer':
        built = _buildSpacer(props);
      case 'divider':
        built = _buildDivider(props, t);
      case 'text':
        built = _buildText(props, t);
      case 'markdown':
        built = _buildMarkdown(props);
      case 'icon':
        built = _buildIcon(props, t);
      case 'image':
        built = _buildImage(props, t);
      case 'button':
        handlesTap = true;
        built = _buildButton(context, props, on, t);
      case 'iconButton':
        handlesTap = true;
        built = _buildIconButton(props, on, t);
      case 'chip':
        handlesTap = true;
        built = _buildChip(props, on, t);
      case 'switch':
        handlesTap = true;
        final bindKey = _strOrNull(props['bind']);
        final bound = _boundValue(bindKey);
        final swChange = _actionId(on, 'change');
        final swTap = _actionId(on, 'tap');
        final hasHandler = swChange != null || swTap != null || (bindKey != null && onSettingChanged != null);
        built = _UiSwitch(
          key: ctrlKey,
          value: bound is bool ? bound : props['value'] == true,
          label: _strOrNull(props['label']),
          disabled: props['disabled'] == true,
          onChanged: !hasHandler
              ? null
              : (v) {
                  if (bindKey != null) onSettingChanged?.call(bindKey, v);
                  if (swChange != null) {
                    onAction(swChange, _changeData(props, v));
                  } else if (swTap != null) {
                    onAction(swTap, props['data']);
                  }
                },
        );
      case 'slider':
        handlesTap = true;
        final bindKey = _strOrNull(props['bind']);
        final bound = _boundValue(bindKey);
        final slAction = _actionId(on, 'change');
        final min = _doubleOf(props['min']) ?? 0;
        final max = _doubleOf(props['max']) ?? 1;
        final step = _doubleOf(props['step']);
        final divisions = _sliderDivisions(min, max, step, _intOf(props['divisions']));
        final hasHandler = slAction != null || (bindKey != null && onSettingChanged != null);
        built = _UiSlider(
          key: ctrlKey,
          value: _doubleOf(bound) ?? _doubleOf(props['value']) ?? min,
          min: min,
          max: max,
          divisions: divisions,
          step: step,
          label: _strOrNull(props['label']),
          showValue: props['showValue'] == true,
          disabled: props['disabled'] == true,
          onChanged: !hasHandler
              ? null
              : (v) {
                  if (bindKey != null) onSettingChanged?.call(bindKey, v);
                  if (slAction != null) onAction(slAction, _changeData(props, v));
                },
        );
      case 'input':
        handlesTap = true;
        final bindKey = _strOrNull(props['bind']);
        final bound = _boundValue(bindKey);
        final inChange = _actionId(on, 'change');
        final inSubmit = _actionId(on, 'submit');
        final hasChange = inChange != null || (bindKey != null && onSettingChanged != null);
        built = _UiInput(
          key: ctrlKey,
          value: bound != null ? _strOf(bound) : _strOf(props['value']),
          placeholder: _strOf(props['placeholder'] ?? props['hint']),
          label: _strOrNull(props['label']),
          multiline: props['multiline'] == true,
          minLines: _intOf(props['minLines']),
          maxLines: _intOf(props['maxLines']),
          obscure: props['obscure'] == true || props['secret'] == true,
          disabled: props['disabled'] == true,
          onChanged: !hasChange
              ? null
              : (v) {
                  if (bindKey != null) onSettingChanged?.call(bindKey, v);
                  if (inChange != null) onAction(inChange, _changeData(props, v));
                },
          onSubmitted: inSubmit == null ? null : (v) => onAction(inSubmit, _changeData(props, v)),
        );
      case 'select':
        handlesTap = true;
        final bindKey = _strOrNull(props['bind']);
        final bound = _boundValue(bindKey);
        final selAction = _actionId(on, 'change');
        final hasChange = selAction != null || (bindKey != null && onSettingChanged != null);
        built = _UiSelect(
          key: ctrlKey,
          value: bound != null ? _strOrNull(bound) : _strOrNull(props['value']),
          label: _strOrNull(props['label']),
          placeholder: _strOf(props['placeholder'] ?? props['hint'], fallback: '请选择'),
          options: _parseOptions(props['options']),
          disabled: props['disabled'] == true,
          onChanged: !hasChange
              ? null
              : (v) {
                  if (bindKey != null) onSettingChanged?.call(bindKey, v);
                  if (selAction != null) onAction(selAction, _changeData(props, v));
                },
        );
      case 'list':
        built = _buildList(props, children, t);
      case 'listRow':
        handlesTap = true;
        built = _buildListRow(props, on, t);
      case 'card':
        built = _buildCard(props, children, t);
      case 'progress':
        built = _buildProgress(props, t);
      case 'badge':
        built = _buildBadge(props, t);
      case 'webview':
        built = _buildWebView(context, props, t);
      default:
        return const SizedBox.shrink();
    }

    if (built == null) return const SizedBox.shrink();

    final padding = type == 'card' ? null : parseStylePadding(props['padding']);
    if (padding != null) built = Padding(padding: padding, child: built);

    final width = _doubleOf(props['width']);
    final height = _doubleOf(props['height']);
    if (type != 'spacer' && type != 'image' && type != 'webview' && (width != null || height != null)) {
      built = SizedBox(width: width, height: height, child: built);
    }

    if (!handlesTap) {
      final tapId = _actionId(on, 'tap');
      if (tapId != null) {
        built = Pressable(
          onTap: () => onAction(tapId, props['data']),
          child: built,
        );
      }
    }

    final margin = parseStylePadding(props['margin']);
    if (margin != null) built = Padding(padding: margin, child: built);

    return built;
  }

  Object? _boundValue(String? bindKey) {
    if (bindKey == null || settingsValue == null) return null;
    return settingsValue!(bindKey);
  }

  Widget _child(Map<String, dynamic> c, {bool withKey = true}) => UiNodeView(
    key: withKey ? _nodeKey(c) : null,
    node: c,
    onAction: onAction,
    baseDir: baseDir,
    settingsValue: settingsValue,
    onSettingChanged: onSettingChanged,
  );

  Widget _buildFlex(Axis axis, Map<String, dynamic> props, List<Map<String, dynamic>> children) {
    final gap = (_doubleOf(props['gap'] ?? props['spacing']) ?? 0).clamp(0.0, 64.0);
    final rawMain = props['justify'] ?? props['mainAlign'] ?? props['mainAxisAlignment'];
    final rawCross = props['align'] ?? props['crossAxisAlignment'];
    if (axis == Axis.horizontal && props['wrap'] == true) {
      final runGap = (_doubleOf(props['runGap'] ?? props['runSpacing']) ?? gap).clamp(0.0, 64.0);
      return Wrap(
        spacing: gap,
        runSpacing: runGap,
        alignment: _wrapMainAlign(rawMain),
        crossAxisAlignment: _wrapCrossAlign(rawCross),
        children: [for (final c in children) _child(c)],
      );
    }

    final hasFlexibleChild = children.any((c) {
      final cp = _mapOf(c['props']);
      if (_intOf(cp['flex']) != null) return true;
      if (c['type'] == 'spacer' &&
          _doubleOf(cp['size']) == null &&
          _doubleOf(cp['width']) == null &&
          _doubleOf(cp['height']) == null) {
        return true;
      }
      return false;
    });

    final mainAlign = _mainAlign(rawMain);
    final crossAlign = _crossAlign(
      rawCross,
      fallback: axis == Axis.horizontal ? CrossAxisAlignment.center : CrossAxisAlignment.stretch,
    );
    final wantsMax = props['mainAxisSize'] == 'max' || hasFlexibleChild || mainAlign != MainAxisAlignment.start;
    final needsLayout = wantsMax || (axis == Axis.horizontal && crossAlign == CrossAxisAlignment.stretch);

    Widget buildWithBounds(bool boundedMain, bool boundedCross) {
      final out = <Widget>[];
      for (var i = 0; i < children.length; i++) {
        if (i > 0 && gap > 0) {
          out.add(axis == Axis.horizontal ? SizedBox(width: gap) : SizedBox(height: gap));
        }
        final c = children[i];
        final cp = _mapOf(c['props']);
        final flex = _intOf(cp['flex']);
        final isBareSpacer = c['type'] == 'spacer' &&
            _doubleOf(cp['size']) == null &&
            _doubleOf(cp['width']) == null &&
            _doubleOf(cp['height']) == null;
        if (isBareSpacer) {
          out.add(
            boundedMain
                ? Spacer(key: _nodeKey(c), flex: (flex ?? 1).clamp(1, 20))
                : SizedBox(key: _nodeKey(c), width: 8, height: 8),
          );
        } else if (flex != null && flex > 0 && boundedMain) {
          final w = _child(c, withKey: false);
          final k = _nodeKey(c);
          out.add(
            cp['fit'] == 'loose'
                ? Flexible(key: k, flex: flex.clamp(1, 20), child: w)
                : Expanded(key: k, flex: flex.clamp(1, 20), child: w),
          );
        } else {
          out.add(_child(c));
        }
      }
      final size = wantsMax && boundedMain ? MainAxisSize.max : MainAxisSize.min;
      if (axis == Axis.horizontal) {
        final row = Row(mainAxisSize: size, mainAxisAlignment: mainAlign, crossAxisAlignment: crossAlign, children: out);
        return crossAlign == CrossAxisAlignment.stretch && !boundedCross ? IntrinsicHeight(child: row) : row;
      }
      return Column(mainAxisSize: size, mainAxisAlignment: mainAlign, crossAxisAlignment: crossAlign, children: out);
    }

    if (!needsLayout) {
      return buildWithBounds(false, true);
    }
    return LayoutBuilder(
      builder: (_, constraints) {
        final boundedMain = axis == Axis.horizontal ? constraints.hasBoundedWidth : constraints.hasBoundedHeight;
        final boundedCross = axis == Axis.horizontal ? constraints.hasBoundedHeight : constraints.hasBoundedWidth;
        return buildWithBounds(boundedMain, boundedCross);
      },
    );
  }

  Widget _buildStack(Map<String, dynamic> props, List<Map<String, dynamic>> children) {
    final align = _alignment(props['align'] ?? props['alignment']);
    final fit = switch ('${props['fit'] ?? ''}'.toLowerCase()) {
      'expand' => StackFit.expand,
      'passthrough' => StackFit.passthrough,
      _ => StackFit.loose,
    };
    return Stack(
      alignment: align,
      fit: fit,
      children: [
        for (final c in children) _maybePositioned(c),
      ],
    );
  }

  Widget _maybePositioned(Map<String, dynamic> c) {
    final cp = _mapOf(c['props']);
    final top = _doubleOf(cp['top']);
    final bottom = _doubleOf(cp['bottom']);
    final left = _doubleOf(cp['left']);
    final right = _doubleOf(cp['right']);
    if (top != null || bottom != null || left != null || right != null) {
      return Positioned(
        key: _nodeKey(c),
        top: top,
        bottom: bottom,
        left: left,
        right: right,
        child: _child(c, withKey: false),
      );
    }
    return _child(c);
  }

  Widget _buildSpacer(Map<String, dynamic> props) {
    final size = _doubleOf(props['size']);
    final w = _doubleOf(props['width']) ?? size;
    final h = _doubleOf(props['height']) ?? size;
    return SizedBox(width: w ?? 8, height: h ?? 8);
  }

  Widget _buildDivider(Map<String, dynamic> props, Tok t) => Divider(
    height: (_doubleOf(props['height']) ?? 1).clamp(.5, 48.0),
    thickness: (_doubleOf(props['thickness']) ?? .5).clamp(.5, 8.0),
    indent: (_doubleOf(props['indent']) ?? 0).clamp(0.0, 200.0),
    endIndent: (_doubleOf(props['endIndent']) ?? 0).clamp(0.0, 200.0),
    color: parseStyleColor(props['color'], t) ?? t.sep,
  );

  Widget _buildText(Map<String, dynamic> props, Tok t) {
    final text = _strOf(props['text'] ?? props['value']);
    final styleKey = '${props['style'] ?? 'body'}'.toLowerCase();
    var ts = switch (styleKey) {
      'title' => TextStyle(fontSize: Tok.groupSize, fontWeight: FontWeight.w500, color: t.label, height: 1.35),
      'caption' => TextStyle(fontSize: Tok.captionSize, fontWeight: FontWeight.w400, color: t.label2, height: 1.4),
      'mono' => TextStyle(fontFamily: 'monospace', fontSize: Tok.captionSize, color: t.label, height: 1.5),
      _ => TextStyle(fontSize: Tok.actionSize, fontWeight: FontWeight.w400, color: t.label, height: 1.5),
    };
    if (parseStyleColor(props['color'], t) case final c?) ts = ts.copyWith(color: c);
    if (_doubleOf(props['size']) case final s?) ts = ts.copyWith(fontSize: s.clamp(10.0, 40.0));
    if (_fontWeight(props['weight']) case final w?) ts = ts.copyWith(fontWeight: w);
    final align = switch ('${props['align'] ?? ''}'.toLowerCase()) {
      'center' => TextAlign.center,
      'right' || 'end' => TextAlign.end,
      _ => TextAlign.start,
    };
    final maxLines = _intOf(props['maxLines']);
    if (props['selectable'] == true) {
      return SelectableText(text, textAlign: align, maxLines: maxLines, style: ts);
    }
    return Text(
      text,
      textAlign: align,
      maxLines: maxLines,
      overflow: (props['ellipsis'] == true || maxLines != null) ? TextOverflow.ellipsis : null,
      style: ts,
    );
  }

  Widget _buildMarkdown(Map<String, dynamic> props) {
    final text = _strOf(props['text'] ?? props['value']);
    final size = (_doubleOf(props['fontSize'] ?? props['size']) ?? Tok.actionSize).clamp(11.0, 32.0);
    return MarkdownLite(text, fontSize: size, enableRenderers: false);
  }

  Widget _buildIcon(Map<String, dynamic> props, Tok t) {
    final name = _strOf(props['name'] ?? props['icon'] ?? props['src']);
    final size = (_doubleOf(props['size']) ?? Tok.rowIconSize).clamp(10.0, 64.0);
    final color = parseStyleColor(props['color'], t) ?? t.label2;
    return pluginIconFromDir(baseDir, name, size: size, color: color);
  }

  Widget? _buildImage(Map<String, dynamic> props, Tok t) {
    final src = _strOf(props['src'] ?? props['url'] ?? props['path']).trim();
    if (src.isEmpty) return null;
    final width = _doubleOf(props['width']);
    final height = _doubleOf(props['height']);
    final radius = _doubleOf(props['radius']) ?? t.controlCorner;
    final fit = switch ('${props['fit'] ?? 'cover'}'.toLowerCase()) {
      'contain' => BoxFit.contain,
      'fill' => BoxFit.fill,
      'fitwidth' => BoxFit.fitWidth,
      'fitheight' => BoxFit.fitHeight,
      _ => BoxFit.cover,
    };
    final alt = _strOrNull(props['alt']);

    Widget fallback() => Container(
      width: width ?? 96,
      height: height ?? 96,
      color: t.fill2,
      alignment: Alignment.center,
      child: Icon(Icons.broken_image_outlined, size: Tok.rowIconSize, color: t.label3),
    );

    Widget img;
    final uri = Uri.tryParse(src);
    if (uri != null && uri.scheme == 'https' && uri.host.isNotEmpty) {
      img = Image.network(
        src,
        width: width,
        height: height,
        fit: fit,
        errorBuilder: (_, _, _) => fallback(),
        loadingBuilder: (_, child, progress) => progress == null
            ? child
            : Container(
                width: width ?? 96,
                height: height ?? 96,
                color: t.fill2,
                alignment: Alignment.center,
                child: Icon(Icons.image_outlined, size: Tok.rowIconSize, color: t.label3),
              ),
      );
    } else if (baseDir != null && baseDir!.isNotEmpty) {
      final rel = safePath(src);
      if (rel == null) return fallback();
      final f = File('$baseDir/$rel');
      if (!f.existsSync()) return fallback();
      if (rel.toLowerCase().endsWith('.svg')) {
        img = SvgPicture.file(f, width: width, height: height, fit: fit);
      } else {
        img = Image.file(f, width: width, height: height, fit: fit, errorBuilder: (_, _, _) => fallback());
      }
    } else {
      return fallback();
    }

    final clipped = ClipRRect(borderRadius: BorderRadius.circular(radius), child: img);
    return alt == null ? clipped : Semantics(image: true, label: alt, child: clipped);
  }

  Widget _buildButton(BuildContext context, Map<String, dynamic> props, Map<String, dynamic> on, Tok t) {
    final label = _strOf(props['label'] ?? props['text']);
    final variant = '${props['kind'] ?? props['variant'] ?? props['style'] ?? 'secondary'}'.toLowerCase();
    final disabled = props['disabled'] == true;
    final danger = props['danger'] == true;
    final tapId = _actionId(on, 'tap');
    final onTap = disabled || tapId == null ? null : () => onAction(tapId, props['data']);
    final iconName = _strOrNull(props['icon']);
    final iconData = iconName == null ? null : pluginIconDataOrNull(iconName);

    Widget btn;
    if (variant == 'primary') {
      btn = PrimaryButton(label: label, icon: iconData, onTap: onTap);
    } else if (variant == 'plain') {
      if (danger && onTap != null) {
        btn = Semantics(
          button: true,
          child: Pressable(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (iconName != null) ...[
                    pluginIconFromDir(baseDir, iconName, size: Tok.smallIconSize, color: t.seal),
                    const SizedBox(width: 4),
                  ],
                  Text(label, style: TextStyle(fontSize: Tok.actionSize, fontWeight: FontWeight.w500, color: t.seal)),
                ],
              ),
            ),
          ),
        );
      } else {
        btn = SecondaryButton(label: label, icon: iconData, onTap: onTap);
      }
    } else {
      final fg = disabled ? t.label3 : (danger ? t.seal : t.label);
      btn = Semantics(
        button: true,
        enabled: !disabled,
        child: Pressable(
          onTap: onTap,
          child: Container(
            height: 40,
            padding: EdgeInsets.symmetric(horizontal: Tok.roundedInset(t.controlCorner)),
            decoration: BoxDecoration(
              color: t.fill2,
              borderRadius: BorderRadius.circular(t.controlCorner),
              border: finishBorder(t),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (iconName != null) ...[
                  pluginIconFromDir(baseDir, iconName, size: Tok.smallIconSize, color: fg),
                  const SizedBox(width: 6),
                ],
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: Tok.actionSize, fontWeight: FontWeight.w500, color: fg),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return props['fullWidth'] == true ? SizedBox(width: double.infinity, child: btn) : btn;
  }

  Widget _buildIconButton(Map<String, dynamic> props, Map<String, dynamic> on, Tok t) {
    final name = _strOf(props['icon'] ?? props['name']);
    final tooltip = _strOrNull(props['tooltip'] ?? props['label']);
    final size = (_doubleOf(props['size']) ?? 36).clamp(24.0, 56.0);
    final iconSize = (_doubleOf(props['iconSize']) ?? Tok.smallIconSize).clamp(12.0, 32.0);
    final active = props['active'] == true || props['selected'] == true;
    final filled = props['filled'] == true;
    final disabled = props['disabled'] == true;
    final tapId = _actionId(on, 'tap');
    final onTap = disabled || tapId == null ? null : () => onAction(tapId, props['data']);
    final fg = parseStyleColor(props['color'], t) ??
        (disabled
            ? t.label3
            : filled
            ? t.onAccent
            : active
            ? t.accent
            : t.label2);
    final bg = filled
        ? t.accent
        : active
        ? t.fill2
        : Colors.transparent;

    Widget child = Semantics(
      button: true,
      enabled: !disabled,
      toggled: active,
      label: tooltip,
      child: Pressable(
        onTap: onTap,
        child: Container(
          width: size,
          height: size,
          decoration: BoxDecoration(color: bg, shape: BoxShape.circle),
          alignment: Alignment.center,
          child: pluginIconFromDir(baseDir, name, size: iconSize, color: fg),
        ),
      ),
    );
    if (tooltip != null && tooltip.isNotEmpty) {
      child = Tooltip(message: tooltip, child: child);
    }
    return child;
  }

  Widget _buildChip(Map<String, dynamic> props, Map<String, dynamic> on, Tok t) {
    final label = _strOf(props['label'] ?? props['text']);
    final iconName = _strOrNull(props['icon']);
    final bindKey = _strOrNull(props['bind']);
    final bound = _boundValue(bindKey);
    final selected = bound is bool ? bound : (props['selected'] == true || props['active'] == true);
    final disabled = props['disabled'] == true;
    final tapId = _actionId(on, 'tap');
    final changeId = _actionId(on, 'change');
    final hasBind = bindKey != null && onSettingChanged != null;
    final onTap = disabled || (tapId == null && changeId == null && !hasBind)
        ? null
        : () {
            final next = !selected;
            if (hasBind) onSettingChanged!(bindKey, next);
            if (changeId != null) {
              onAction(changeId, _changeData(props, next));
            } else if (tapId != null) {
              onAction(tapId, props['data']);
            }
          };
    final fg = disabled ? t.label3 : (selected ? t.accent : t.label);
    return Semantics(
      button: true,
      selected: selected,
      enabled: !disabled,
      child: Pressable(
        onTap: onTap,
        child: Container(
          height: Tok.chipHeight,
          padding: const EdgeInsets.symmetric(horizontal: Tok.chipInset),
          decoration: BoxDecoration(
            color: selected ? t.fill : t.chipFill,
            borderRadius: BorderRadius.circular(Tok.textChipRadius),
            border: selected ? Border.all(color: t.accent, width: 1) : finishBorder(t),
            boxShadow: t.selectionGlow(selected),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (iconName != null) ...[
                pluginIconFromDir(baseDir, iconName, size: Tok.smallIconSize, color: selected ? t.accent : t.label2),
                const SizedBox(width: 6),
              ],
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: Tok.captionSize, fontWeight: FontWeight.w500, color: fg),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildList(Map<String, dynamic> props, List<Map<String, dynamic>> children, Tok t) {
    final title = _strOrNull(props['title']);
    final foot = _strOrNull(props['foot'] ?? props['footer']);
    final flat = props['flat'] == true;
    final dividers = props['dividers'] != false;
    final rows = [
      for (var i = 0; i < children.length; i++) ...[
        if (i > 0 && dividers)
          Divider(height: .5, thickness: .5, indent: Tok.rowTextInset, color: t.sep),
        _child(children[i]),
      ],
    ];
    return SheetSection(title: title, foot: foot, padding: 0, flat: flat, children: rows);
  }

  Widget _buildListRow(Map<String, dynamic> props, Map<String, dynamic> on, Tok t) {
    final title = _strOf(props['title'] ?? props['label']);
    final subtitle = _strOrNull(props['subtitle'] ?? props['sub']);
    var value = _strOrNull(props['value']);
    final leadingRaw = props['leading'];
    final trailingRaw = props['trailing'];
    final leadingNode = leadingRaw is Map ? Map<String, dynamic>.from(leadingRaw) : null;
    final trailingNode = trailingRaw is Map ? Map<String, dynamic>.from(trailingRaw) : null;
    final leadingIcon = leadingNode == null ? _strOrNull(leadingRaw ?? props['icon']) : null;
    final trailingStr = trailingNode == null ? _strOrNull(trailingRaw) : null;
    final selected = props['selected'] == true;
    final danger = props['danger'] == true;
    final disabled = props['disabled'] == true;
    final tapId = _actionId(on, 'tap');
    final onTap = disabled || tapId == null ? null : () => onAction(tapId, props['data']);

    Widget? leading;
    if (leadingNode != null) {
      leading = _child(leadingNode);
    } else if (leadingIcon != null) {
      leading = pluginIconFromDir(
        baseDir,
        leadingIcon,
        size: Tok.rowIconSize,
        color: danger ? t.seal : (disabled ? t.label3 : t.label2),
      );
    }

    Widget? trailing;
    if (trailingNode != null) {
      trailing = _child(trailingNode);
    } else if (trailingStr != null) {
      if (pluginIconDataOrNull(trailingStr) != null || _looksLikeImagePath(trailingStr)) {
        trailing = pluginIconFromDir(
          baseDir,
          trailingStr,
          size: Tok.rowIconSize,
          color: t.label3,
        );
      } else if (value == null) {
        value = trailingStr;
      } else {
        trailing = Padding(
          padding: const EdgeInsets.only(left: 8),
          child: Text(trailingStr, style: t.rowValueStyle),
        );
      }
    }

    final hasTrailingVisual = trailing != null || trailingStr != null;
    final chevron = props['chevron'] is bool ? props['chevron'] as bool : (onTap != null && !hasTrailingVisual && !selected);

    return SheetListRow(
      title: title,
      subtitle: subtitle,
      value: value,
      leading: leading,
      trailing: trailing,
      selected: selected,
      danger: danger,
      enabled: !disabled,
      chevron: chevron,
      onTap: onTap,
    );
  }

  Widget _buildCard(Map<String, dynamic> props, List<Map<String, dynamic>> children, Tok t) {
    final title = _strOrNull(props['title']);
    final subtitle = _strOrNull(props['subtitle'] ?? props['foot']);
    final propPadding = parseStylePadding(props['padding']);
    final propRadius = parseStyleRadius(props['radius']);
    final gap = (_doubleOf(props['gap']) ?? 8).clamp(0.0, 32.0);

    return StyleBuilder(
      component: StyleComponent.card,
      builder: (context, style) {
        final radius = style?.radius ?? propRadius ?? BorderRadius.circular(t.cardCorner);
        final bg = style?.bg ?? t.card;
        final border = style != null && style.hasBorder
            ? style.border
            : (t.lightStrength == 0 ? Border.all(color: t.sep, width: .5) : null);
        final pad = style?.padding ?? propPadding ?? const EdgeInsets.all(Tok.rowInset);
        final shadow = style != null && style.hasShadow ? style.shadow : null;

        Widget content = Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (title != null)
              Text(
                title,
                style: TextStyle(fontSize: Tok.bodySize, fontWeight: FontWeight.w500, color: style?.fg ?? t.label),
              ),
            if (subtitle != null)
              Padding(
                padding: EdgeInsets.only(top: title == null ? 0 : 2),
                child: Text(subtitle, style: t.rowSubtitleStyle),
              ),
            if (children.isNotEmpty && (title != null || subtitle != null)) SizedBox(height: gap),
            for (var i = 0; i < children.length; i++) ...[
              if (i > 0 && gap > 0) SizedBox(height: gap),
              _child(children[i]),
            ],
          ],
        );

        if (style?.textStyle case final ts?) {
          content = DefaultTextStyle.merge(style: ts, child: content);
        }

        Widget box = Container(
          padding: pad,
          decoration: BoxDecoration(
            color: bg,
            borderRadius: radius,
            border: border,
            boxShadow: shadow,
          ),
          child: content,
        );
        box = applyComponentBlur(child: box, blur: style?.blur, borderRadius: radius);
        return FinishBox(borderRadius: radius, opaque: true, control: FinishControl.chip, child: box);
      },
    );
  }

  Widget _buildProgress(Map<String, dynamic> props, Tok t) {
    final value = _doubleOf(props['value'])?.clamp(0.0, 1.0);
    final label = _strOrNull(props['label']);
    final color = parseStyleColor(props['color'], t) ?? t.accent;
    final variant = '${props['variant'] ?? 'bar'}'.toLowerCase();

    if (variant == 'circular') {
      final size = (_doubleOf(props['size']) ?? 24).clamp(14.0, 64.0);
      final indicator = SizedBox(
        width: size,
        height: size,
        child: CircularProgressIndicator(value: value, strokeWidth: 2.2, color: color, backgroundColor: t.fill2),
      );
      if (label == null) return indicator;
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          indicator,
          const SizedBox(width: 8),
          Text(label, style: TextStyle(fontSize: Tok.captionSize, color: t.label2)),
        ],
      );
    }

    final bar = ClipRRect(
      borderRadius: BorderRadius.circular(Tok.chipRadius),
      child: LinearProgressIndicator(value: value, minHeight: 6, backgroundColor: t.fill2, color: color),
    );
    if (label == null) return bar;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(label, style: TextStyle(fontSize: Tok.captionSize, color: t.label2)),
            ),
            if (value != null)
              Text(
                '${(value * 100).round()}%',
                style: TextStyle(
                  fontSize: Tok.captionSize,
                  color: t.label3,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
          ],
        ),
        const SizedBox(height: 6),
        bar,
      ],
    );
  }

  Widget _buildBadge(Map<String, dynamic> props, Tok t) {
    final text = _strOf(props['text'] ?? props['label']);
    final tone = '${props['tone'] ?? props['variant'] ?? 'neutral'}'.toLowerCase();
    final (bg, fg) = switch (tone) {
      'accent' || 'primary' => (t.accent.withValues(alpha: .14), t.accent),
      'success' => (Tok.success.withValues(alpha: .14), Tok.success),
      'danger' || 'error' => (t.seal.withValues(alpha: .14), t.seal),
      _ => (t.fill2, t.label2),
    };
    if (props['dot'] == true && text.isEmpty) {
      return Container(width: 8, height: 8, decoration: BoxDecoration(color: fg, shape: BoxShape.circle));
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(Tok.chipRadius),
      ),
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: fg),
      ),
    );
  }

  Widget? _buildWebView(BuildContext context, Map<String, dynamic> props, Tok t) {
    final page = _strOf(props['page'] ?? props['src']);
    final dir = baseDir;
    if (dir == null || dir.isEmpty || page.isEmpty) return null;
    final height = (_doubleOf(props['height']) ?? 240).clamp(60.0, 800.0);
    InstalledPlugin? plugin;
    final pluginId = _strOrNull(props['pluginId']);
    if (pluginId != null) {
      try {
        plugin = ProviderScope.containerOf(context, listen: false).read(pluginHostProvider).plugins[pluginId];
      } catch (_) {}
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(t.controlCorner),
      child: SizedBox(
        height: height,
        child: PluginWebView(
          baseDir: dir,
          page: page,
          plugin: plugin,
          panelId: _strOf(node['id'] ?? props['id'], fallback: 'node'),
          data: props['data'],
        ),
      ),
    );
  }
}

// ───────────────────────── 有状态的输入类控件 ─────────────────────────

class _UiSwitch extends StatefulWidget {
  const _UiSwitch({super.key, required this.value, this.label, required this.disabled, this.onChanged});
  final bool value;
  final String? label;
  final bool disabled;
  final ValueChanged<bool>? onChanged;

  @override
  State<_UiSwitch> createState() => _UiSwitchState();
}

class _UiSwitchState extends State<_UiSwitch> {
  late bool _value = widget.value;

  @override
  void didUpdateWidget(covariant _UiSwitch oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.value != widget.value) _value = widget.value;
  }

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final sw = AppSwitch(
      value: _value,
      onChanged: widget.disabled || widget.onChanged == null
          ? null
          : (v) {
              setState(() => _value = v);
              widget.onChanged!(v);
            },
    );
    if (widget.label == null) return sw;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: Text(widget.label!, style: TextStyle(fontSize: Tok.actionSize, color: widget.disabled ? t.label3 : t.label)),
        ),
        const SizedBox(width: 8),
        sw,
      ],
    );
  }
}

class _UiSlider extends StatefulWidget {
  const _UiSlider({
    super.key,
    required this.value,
    required this.min,
    required this.max,
    this.divisions,
    this.step,
    this.label,
    required this.showValue,
    required this.disabled,
    this.onChanged,
  });

  final double value;
  final double min;
  final double max;
  final int? divisions;
  final double? step;
  final String? label;
  final bool showValue;
  final bool disabled;
  final ValueChanged<double>? onChanged;

  @override
  State<_UiSlider> createState() => _UiSliderState();
}

class _UiSliderState extends State<_UiSlider> {
  late double _value = _clamp(widget.value);
  bool _dragging = false;

  double _clamp(double v) => widget.max > widget.min ? v.clamp(widget.min, widget.max) : widget.min;

  @override
  void didUpdateWidget(covariant _UiSlider oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_dragging && (oldWidget.value != widget.value || oldWidget.min != widget.min || oldWidget.max != widget.max)) {
      _value = _clamp(widget.value);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final maxVal = widget.max > widget.min ? widget.max : widget.min + 1;
    final slider = SliderTheme(
      data: SliderTheme.of(context).copyWith(
        activeTrackColor: t.accent,
        inactiveTrackColor: t.fill,
        thumbColor: Tok.white,
        overlayColor: t.accent.withValues(alpha: .14),
        trackHeight: 4,
      ),
      child: Slider(
        value: _value.clamp(widget.min, maxVal),
        min: widget.min,
        max: maxVal,
        divisions: widget.divisions,
        onChangeStart: widget.disabled || widget.onChanged == null ? null : (_) => _dragging = true,
        onChangeEnd: widget.disabled || widget.onChanged == null ? null : (_) => _dragging = false,
        onChanged: widget.disabled || widget.onChanged == null
            ? null
            : (v) {
                final snapped = _snapStep(v, widget.min, maxVal, widget.step);
                setState(() => _value = snapped);
                widget.onChanged!(snapped);
              },
      ),
    );
    if (widget.label == null && !widget.showValue) return slider;
    final formatted = _value == _value.roundToDouble() ? '${_value.round()}' : _value.toStringAsFixed(2);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            if (widget.label != null)
              Expanded(child: Text(widget.label!, style: TextStyle(fontSize: Tok.captionSize, color: t.label2))),
            if (widget.showValue)
              Text(
                formatted,
                style: TextStyle(
                  fontSize: Tok.captionSize,
                  color: t.label2,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
          ],
        ),
        slider,
      ],
    );
  }
}

class _UiInput extends StatefulWidget {
  const _UiInput({
    super.key,
    required this.value,
    required this.placeholder,
    this.label,
    required this.multiline,
    this.minLines,
    this.maxLines,
    required this.obscure,
    required this.disabled,
    this.onChanged,
    this.onSubmitted,
  });

  final String value;
  final String placeholder;
  final String? label;
  final bool multiline;
  final int? minLines;
  final int? maxLines;
  final bool obscure;
  final bool disabled;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;

  @override
  State<_UiInput> createState() => _UiInputState();
}

class _UiInputState extends State<_UiInput> {
  late final TextEditingController _ctl = TextEditingController(text: widget.value);
  final FocusNode _focusNode = FocusNode();

  @override
  void didUpdateWidget(covariant _UiInput oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_focusNode.hasFocus && oldWidget.value != widget.value && _ctl.text != widget.value) {
      _ctl.value = TextEditingValue(
        text: widget.value,
        selection: TextSelection.collapsed(offset: widget.value.length),
      );
    }
  }

  @override
  void dispose() {
    _focusNode.dispose();
    _ctl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final field = TextField(
      controller: _ctl,
      focusNode: _focusNode,
      enabled: !widget.disabled,
      obscureText: widget.obscure && !widget.multiline,
      minLines: widget.multiline ? (widget.minLines ?? 3) : 1,
      maxLines: widget.multiline ? (widget.maxLines ?? 8) : 1,
      keyboardType: widget.multiline ? TextInputType.multiline : TextInputType.text,
      style: t.fieldStyle.copyWith(height: 1.45),
      decoration: fieldDeco(context, widget.placeholder),
      onChanged: widget.onChanged,
      onSubmitted: widget.onSubmitted,
    );
    if (widget.label == null) return field;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Text(
            widget.label!,
            style: TextStyle(fontSize: Tok.captionSize, fontWeight: FontWeight.w500, color: t.label2),
          ),
        ),
        field,
      ],
    );
  }
}

class _UiSelect extends StatefulWidget {
  const _UiSelect({
    super.key,
    this.value,
    this.label,
    required this.placeholder,
    required this.options,
    required this.disabled,
    this.onChanged,
  });

  final String? value;
  final String? label;
  final String placeholder;
  final List<({String value, String label})> options;
  final bool disabled;
  final ValueChanged<String>? onChanged;

  @override
  State<_UiSelect> createState() => _UiSelectState();
}

class _UiSelectState extends State<_UiSelect> {
  late String? _value = widget.value;

  @override
  void didUpdateWidget(covariant _UiSelect oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.value != widget.value) _value = widget.value;
  }

  Future<void> _pick() async {
    if (widget.disabled || widget.options.isEmpty) return;
    final picked = await showMenuSheet(context, [
      for (final o in widget.options)
        (o.value == _value ? Icons.check_rounded : Icons.circle_outlined, o.label, o.value, false),
    ]);
    if (picked == null || !mounted) return;
    setState(() => _value = picked);
    widget.onChanged?.call(picked);
  }

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final current = widget.options.where((o) => o.value == _value).firstOrNull;
    final box = Pressable(
      onTap: widget.disabled ? null : _pick,
      child: Container(
        padding: EdgeInsets.symmetric(horizontal: Tok.roundedInset(t.controlCorner), vertical: 12),
        decoration: BoxDecoration(
          color: t.fill2,
          borderRadius: BorderRadius.circular(t.controlCorner),
        ),
        child: Row(
          children: [
            Expanded(
              child: Text(
                current?.label ?? widget.placeholder,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: Tok.actionSize,
                  color: current == null || widget.disabled ? t.label3 : t.label,
                ),
              ),
            ),
            Icon(Icons.expand_more_rounded, size: Tok.rowIconSize, color: t.label3),
          ],
        ),
      ),
    );
    if (widget.label == null) return box;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Text(
            widget.label!,
            style: TextStyle(fontSize: Tok.captionSize, fontWeight: FontWeight.w500, color: t.label2),
          ),
        ),
        box,
      ],
    );
  }
}

// ───────────────────────── 解析工具 ─────────────────────────

Key? _nodeKey(Map<String, dynamic> node) {
  final id = _strOrNull(node['id']);
  return id == null ? null : ValueKey<String>('ui-node:$id');
}

Map<String, dynamic> _changeData(Map<String, dynamic> props, Object? value) {
  final raw = props['data'];
  if (raw is Map) {
    return {...Map<String, dynamic>.from(raw), 'value': value};
  }
  return {'value': value};
}

int? _sliderDivisions(double min, double max, double? step, int? fallback) {
  if (step != null && step > 0 && max > min) {
    final count = ((max - min) / step).round();
    if (count > 0 && count <= 10000) return count;
  }
  return fallback;
}

double _snapStep(double value, double min, double max, double? step) {
  final clamped = value.clamp(min, max);
  if (step == null || step <= 0) return clamped;
  final snapped = (min + ((clamped - min) / step).round() * step).clamp(min, max);
  final stepStr = step.toString();
  final dot = stepStr.indexOf('.');
  if (dot < 0) return snapped.roundToDouble();
  final decimals = (stepStr.length - dot - 1).clamp(0, 6);
  return double.parse(snapped.toStringAsFixed(decimals));
}

bool _looksLikeImagePath(String s) {
  final low = s.toLowerCase();
  return low.endsWith('.svg') ||
      low.endsWith('.png') ||
      low.endsWith('.jpg') ||
      low.endsWith('.jpeg') ||
      low.endsWith('.webp');
}

Map<String, dynamic> _mapOf(Object? v) => v is Map ? Map<String, dynamic>.from(v) : const {};

List<Map<String, dynamic>> _listOfMaps(Object? v) => [
  if (v is List)
    for (final item in v)
      if (item is Map) Map<String, dynamic>.from(item),
];

List<({String value, String label})> _parseOptions(Object? raw) {
  if (raw is! List) return const [];
  final out = <({String value, String label})>[];
  for (final item in raw) {
    if (item is String) {
      out.add((value: item, label: item));
    } else if (item is Map && item['value'] != null) {
      final v = '${item['value']}';
      final l = item['label'] is String && (item['label'] as String).isNotEmpty ? item['label'] as String : v;
      out.add((value: v, label: l));
    }
  }
  return out;
}

String _strOf(Object? v, {String fallback = ''}) => v is String ? v : (v == null ? fallback : '$v');

String? _strOrNull(Object? v) {
  if (v == null) return null;
  final s = v is String ? v : '$v';
  return s.isEmpty ? null : s;
}

double? _doubleOf(Object? v) => v is num && v.isFinite ? v.toDouble() : null;

int? _intOf(Object? v) => v is num && v.isFinite ? v.toInt() : null;

String? _actionId(Map<String, dynamic> on, String key) {
  final v = on[key];
  return v is String && v.isNotEmpty ? v : null;
}

MainAxisAlignment _mainAlign(Object? v) => switch ('$v'.toLowerCase()) {
  'center' => MainAxisAlignment.center,
  'end' || 'right' || 'bottom' => MainAxisAlignment.end,
  'spacebetween' || 'between' => MainAxisAlignment.spaceBetween,
  'spacearound' || 'around' => MainAxisAlignment.spaceAround,
  'spaceevenly' || 'evenly' => MainAxisAlignment.spaceEvenly,
  _ => MainAxisAlignment.start,
};

CrossAxisAlignment _crossAlign(Object? v, {required CrossAxisAlignment fallback}) => switch ('$v'.toLowerCase()) {
  'start' || 'left' || 'top' => CrossAxisAlignment.start,
  'center' => CrossAxisAlignment.center,
  'end' || 'right' || 'bottom' => CrossAxisAlignment.end,
  'stretch' => CrossAxisAlignment.stretch,
  _ => fallback,
};

WrapAlignment _wrapMainAlign(Object? v) => switch ('$v'.toLowerCase()) {
  'center' => WrapAlignment.center,
  'end' => WrapAlignment.end,
  'spacebetween' || 'between' => WrapAlignment.spaceBetween,
  'spacearound' || 'around' => WrapAlignment.spaceAround,
  'spaceevenly' || 'evenly' => WrapAlignment.spaceEvenly,
  _ => WrapAlignment.start,
};

WrapCrossAlignment _wrapCrossAlign(Object? v) => switch ('$v'.toLowerCase()) {
  'start' => WrapCrossAlignment.start,
  'end' => WrapCrossAlignment.end,
  _ => WrapCrossAlignment.center,
};

Alignment _alignment(Object? v) => switch ('$v'.toLowerCase()) {
  'topcenter' => Alignment.topCenter,
  'topright' => Alignment.topRight,
  'centerleft' => Alignment.centerLeft,
  'center' => Alignment.center,
  'centerright' => Alignment.centerRight,
  'bottomleft' => Alignment.bottomLeft,
  'bottomcenter' => Alignment.bottomCenter,
  'bottomright' => Alignment.bottomRight,
  _ => Alignment.topLeft,
};

FontWeight? _fontWeight(Object? v) => switch ('$v'.toLowerCase()) {
  '300' || 'w300' || 'light' => FontWeight.w300,
  '400' || 'w400' || 'normal' => FontWeight.w400,
  '500' || 'w500' || 'medium' => FontWeight.w500,
  '600' || 'w600' || 'semibold' => FontWeight.w600,
  '700' || 'w700' || 'bold' => FontWeight.w700,
  _ => null,
};
