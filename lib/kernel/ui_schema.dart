// 界面描述渲染（契约 §5.2、v2.2）。负责人：反重力。签名定死：UiNodeView(node:, onAction:)。
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';

import '../characters/avatar.dart';
import '../chat/markdown_lite.dart';
import '../chat/message_view.dart' show showMenuSheet;
import '../core/appearance.dart';
import '../core/page_backdrop.dart';
import '../core/settings.dart';
import '../core/sheet.dart';
import '../core/surface.dart';
import '../core/tokens.dart';
import '../core/widgets.dart';
import '../data/characters.dart';
import '../plugins/host.dart';
import '../plugins/manifest.dart' show safePath;
import '../plugins/plugin_ui.dart';
import '../plugins/store.dart';
import 'icons.dart';
import 'shell.dart';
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
  }) : _autoScrollColumn = false;

  const UiNodeView._({
    super.key,
    required this.node,
    required this.onAction,
    this.baseDir,
    this.settingsValue,
    this.onSettingChanged,
    this._autoScrollColumn = false,
  });

  final Map<String, dynamic> node;
  final void Function(String actionId, Object? data) onAction;
  final bool _autoScrollColumn;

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
        built = _buildFlex(Axis.vertical, props, children, autoScroll: _autoScrollColumn);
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
      case 'page':
        built = _buildPage(context, props, children, t);
      case 'background':
        built = _buildBackground(context, props, children, t);
      case 'glass':
        built = _buildGlass(props, children, t);
      case 'clock':
        built = _buildClock(props, t);
      case 'avatar':
        built = _buildAvatar(context, props, t);
      case 'navBar':
        handlesTap = true;
        built = _buildNavBar(props, on);
      default:
        return const SizedBox.shrink();
    }

    if (built == null) return const SizedBox.shrink();

    final padding = (type == 'card' || type == 'page' || type == 'glass') ? null : parseStylePadding(props['padding']);
    if (padding != null) built = Padding(padding: padding, child: built);

    final width = _doubleOf(props['width']);
    final height = _doubleOf(props['height']);
    if (type != 'spacer' &&
        type != 'image' &&
        type != 'webview' &&
        type != 'avatar' &&
        type != 'glass' &&
        type != 'text' &&
        type != 'clock' &&
        (width != null || height != null)) {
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

  Widget _child(Map<String, dynamic> c, {bool withKey = true, bool autoScrollColumn = false}) => UiNodeView._(
    key: withKey ? _nodeKey(c) : null,
    node: c,
    onAction: onAction,
    baseDir: baseDir,
    settingsValue: settingsValue,
    onSettingChanged: onSettingChanged,
    autoScrollColumn: autoScrollColumn,
  );

  Widget _buildFlex(
    Axis axis,
    Map<String, dynamic> props,
    List<Map<String, dynamic>> children, {
    bool autoScroll = false,
    EdgeInsets? scrollPadding,
  }) {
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

    if (axis == Axis.vertical && autoScroll) {
      List<Widget> buildAdaptiveChildren() {
        final out = <Widget>[];
        for (var i = 0; i < children.length; i++) {
          if (i > 0 && gap > 0) out.add(SizedBox(height: gap));
          final c = children[i];
          final cp = _mapOf(c['props']);
          final flex = _intOf(cp['flex']);
          final isBareSpacer = c['type'] == 'spacer' &&
              _doubleOf(cp['size']) == null &&
              _doubleOf(cp['width']) == null &&
              _doubleOf(cp['height']) == null;
          if (isBareSpacer) {
            out.add(
              _AdaptiveFlexItem(
                key: _nodeKey(c),
                flex: (flex ?? 1).clamp(1, 20),
                isSpacer: true,
                child: const SizedBox.shrink(),
              ),
            );
          } else if (flex != null && flex > 0) {
            out.add(
              _AdaptiveFlexItem(
                key: _nodeKey(c),
                flex: flex.clamp(1, 20),
                fit: cp['fit'] == 'loose' ? FlexFit.loose : FlexFit.tight,
                child: _child(c, withKey: false, autoScrollColumn: c['type'] == 'column'),
              ),
            );
          } else {
            out.add(_child(c));
          }
        }
        return out;
      }

      return LayoutBuilder(
        builder: (_, constraints) {
          final vPad = scrollPadding?.vertical ?? 0;
          if (constraints.hasBoundedHeight) {
            final minH = (constraints.maxHeight - vPad).clamp(0.0, double.infinity);
            return SingleChildScrollView(
              padding: scrollPadding,
              child: _AdaptiveVerticalFlex(
                minHeight: minH,
                mainAxisAlignment: mainAlign,
                crossAxisAlignment: crossAlign,
                children: buildAdaptiveChildren(),
              ),
            );
          }
          if (constraints.minHeight > 0) {
            final minH = (constraints.minHeight - vPad).clamp(0.0, double.infinity);
            final flexWidget = _AdaptiveVerticalFlex(
              minHeight: minH,
              mainAxisAlignment: mainAlign,
              crossAxisAlignment: crossAlign,
              children: buildAdaptiveChildren(),
            );
            return scrollPadding != null ? Padding(padding: scrollPadding, child: flexWidget) : flexWidget;
          }
          final out = <Widget>[];
          for (var i = 0; i < children.length; i++) {
            if (i > 0 && gap > 0) out.add(SizedBox(height: gap));
            final c = children[i];
            final cp = _mapOf(c['props']);
            final isBareSpacer = c['type'] == 'spacer' &&
                _doubleOf(cp['size']) == null &&
                _doubleOf(cp['width']) == null &&
                _doubleOf(cp['height']) == null;
            out.add(isBareSpacer ? SizedBox(key: _nodeKey(c), width: 8, height: 8) : _child(c));
          }
          final col = Column(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: mainAlign,
            crossAxisAlignment: crossAlign,
            children: out,
          );
          return scrollPadding != null ? Padding(padding: scrollPadding, child: col) : col;
        },
      );
    }

    final wantsMax = props['mainAxisSize'] == 'max' || hasFlexibleChild || mainAlign != MainAxisAlignment.start;
    // 横排里的文字放不下时要能换行，而不是被截掉：宽度有界时，没写 flex 的文字自动变成可伸缩（loose）。
    bool isText(Map<String, dynamic> c) => c['type'] == 'text' || c['type'] == 'markdown';
    final wrapsText = axis == Axis.horizontal && children.any(isText);
    final needsLayout = wantsMax || wrapsText || (axis == Axis.horizontal && crossAlign == CrossAxisAlignment.stretch);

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
        } else if (wrapsText && boundedMain && isText(c)) {
          out.add(Flexible(key: _nodeKey(c), child: _child(c, withKey: false)));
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

  Widget _maybePositioned(Map<String, dynamic> c, {bool autoScrollColumn = false}) {
    final cp = _mapOf(c['props']);
    final scrollCol = autoScrollColumn && c['type'] == 'column';
    if (c['type'] == 'background' && cp['top'] == null && cp['bottom'] == null && cp['left'] == null && cp['right'] == null) {
      return Positioned.fill(key: _nodeKey(c), child: _child(c, withKey: false));
    }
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
        child: _child(c, withKey: false, autoScrollColumn: scrollCol),
      );
    }
    if (cp['align'] != null || cp['alignment'] != null) {
      return Align(
        key: _nodeKey(c),
        alignment: _alignment(cp['align'] ?? cp['alignment']),
        child: _child(c, withKey: false, autoScrollColumn: scrollCol),
      );
    }
    return _child(c, autoScrollColumn: scrollCol);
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
    if ('${props['font'] ?? ''}'.toLowerCase() == 'serif') {
      ts = ts.copyWith(fontFamily: serifFamily, fontFamilyFallback: serifFallback, locale: zhLocale);
    }
    if (parseStyleColor(props['color'], t) case final c?) ts = ts.copyWith(color: c);
    if (_doubleOf(props['size']) case final s?) ts = ts.copyWith(fontSize: s.clamp(10.0, 120.0));
    if (_fontWeight(props['weight']) case final w?) ts = ts.copyWith(fontWeight: w);
    if (_doubleOf(props['letterSpacing']) case final ls?) ts = ts.copyWith(letterSpacing: ls.clamp(-4.0, 16.0));
    if (_doubleOf(props['height']) case final h?) ts = ts.copyWith(height: h.clamp(0.8, 2.5));
    if (props['shadow'] == true) {
      ts = ts.copyWith(
        shadows: [
          Shadow(
            color: (t.dark ? Tok.black : Tok.white).withValues(alpha: t.dark ? .45 : .65),
            blurRadius: 8,
            offset: const Offset(0, 1),
          ),
        ],
      );
    }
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
    return AppIcon(name, baseDir: baseDir, size: size, color: color);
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
    final layout = '${props['layout'] ?? 'horizontal'}'.toLowerCase();
    final disabled = props['disabled'] == true;
    final danger = props['danger'] == true;
    final tapId = _actionId(on, 'tap');
    final onTap = disabled || tapId == null ? null : () => onAction(tapId, props['data']);
    final iconName = _strOrNull(props['icon']);
    final iconData = iconName == null ? null : pluginIconDataOrNull(iconName);
    final customFg = parseStyleColor(props['color'] ?? props['fg'], t);
    final iconSize = (_doubleOf(props['iconSize']) ?? (layout == 'vertical' ? 24.0 : Tok.smallIconSize)).clamp(12.0, 40.0);

    if (layout == 'vertical') {
      final fg = disabled ? t.label3 : (danger ? t.seal : (customFg ?? t.label));
      final subFg = disabled ? t.label3 : (danger ? t.seal : (customFg ?? t.label2));
      return Semantics(
        button: true,
        enabled: !disabled,
        label: label,
        child: Pressable(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (iconName != null) ...[
                  AppIcon(iconName, baseDir: baseDir, size: iconSize, color: fg),
                  const SizedBox(height: 6),
                ],
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: (_doubleOf(props['size']) ?? 13).clamp(10.0, 24.0),
                    fontWeight: FontWeight.w500,
                    color: subFg,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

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
                    AppIcon(iconName, baseDir: baseDir, size: iconSize, color: t.seal),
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
      final fg = disabled ? t.label3 : (danger ? t.seal : (customFg ?? t.label));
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
                  AppIcon(iconName, baseDir: baseDir, size: iconSize, color: fg),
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
          child: AppIcon(name, baseDir: baseDir, size: iconSize, color: fg),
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
    return StyleBuilder(
      component: StyleComponent.chip,
      builder: (context, style) {
        final fg = style?.fg ?? (disabled ? t.label3 : (selected ? t.accent : t.label));
        final iconColor = style?.fg ?? (selected ? t.accent : t.label2);
        return Semantics(
          button: true,
          selected: selected,
          enabled: !disabled,
          child: Pressable(
            onTap: onTap,
            child: Container(
              height: Tok.chipHeight,
              padding: style?.padding ?? const EdgeInsets.symmetric(horizontal: Tok.chipInset),
              decoration: BoxDecoration(
                color: style?.bg ?? (selected ? t.fill : t.chipFill),
                borderRadius: style?.radius ?? BorderRadius.circular(Tok.textChipRadius),
                border: style != null && style.hasBorder
                    ? style.border
                    : (selected ? Border.all(color: t.accent, width: 1) : finishBorder(t)),
                boxShadow: style != null && style.hasShadow ? style.shadow : t.selectionGlow(selected),
                image: style?.image,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (iconName != null) ...[
                    pluginIconFromDir(baseDir, iconName, size: Tok.smallIconSize, color: iconColor),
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
      },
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

  Widget _buildPage(BuildContext context, Map<String, dynamic> props, List<Map<String, dynamic>> children, Tok t) {
    final bgColor = parseStyleColor(props['bg'], t);
    final pad = parseStylePadding(props['padding']);
    final scroll = props['scroll'] == true;
    final safeRaw = props['safeArea'];
    var safeTop = true;
    var safeBottom = true;
    var safeLeft = true;
    var safeRight = true;
    if (safeRaw == false) {
      safeTop = safeBottom = safeLeft = safeRight = false;
    } else if (safeRaw is Map) {
      safeTop = safeRaw['top'] != false;
      safeBottom = safeRaw['bottom'] != false;
      safeLeft = safeRaw['left'] != false;
      safeRight = safeRaw['right'] != false;
    }

    final backgrounds = <Map<String, dynamic>>[];
    final foregrounds = <Map<String, dynamic>>[];
    for (final c in children) {
      if (c['type'] == 'background') {
        backgrounds.add(c);
      } else {
        foregrounds.add(c);
      }
    }

    Widget content;
    if (foregrounds.isEmpty) {
      content = const SizedBox.shrink();
    } else if (scroll) {
      final gap = (_doubleOf(props['gap']) ?? 0).clamp(0.0, 64.0);
      content = SingleChildScrollView(
        padding: pad,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < foregrounds.length; i++) ...[
              if (i > 0 && gap > 0) SizedBox(height: gap),
              _child(foregrounds[i]),
            ],
          ],
        ),
      );
    } else {
      final hasPositioned = foregrounds.any((c) {
        final cp = _mapOf(c['props']);
        return cp['top'] != null ||
            cp['bottom'] != null ||
            cp['left'] != null ||
            cp['right'] != null ||
            cp['align'] != null ||
            cp['alignment'] != null;
      });
      if (hasPositioned) {
        content = Stack(
          fit: StackFit.expand,
          children: [for (final c in foregrounds) _maybePositioned(c, autoScrollColumn: true)],
        );
        if (pad != null) content = Padding(padding: pad, child: content);
      } else if (foregrounds.length == 1) {
        final single = foregrounds.single;
        if (single['type'] == 'column') {
          content = _child(single, autoScrollColumn: true);
          if (pad != null) content = Padding(padding: pad, child: content);
        } else if (single['type'] == 'stack' || single['type'] == 'page') {
          content = _child(single);
          if (pad != null) content = Padding(padding: pad, child: content);
        } else {
          content = LayoutBuilder(
            builder: (_, constraints) {
              final minW = constraints.hasBoundedWidth
                  ? (constraints.maxWidth - (pad?.horizontal ?? 0)).clamp(0.0, double.infinity)
                  : 0.0;
              final minH = constraints.hasBoundedHeight
                  ? (constraints.maxHeight - (pad?.vertical ?? 0)).clamp(0.0, double.infinity)
                  : 0.0;
              return SingleChildScrollView(
                padding: pad,
                child: ConstrainedBox(
                  constraints: BoxConstraints(minWidth: minW, minHeight: minH),
                  child: _child(single),
                ),
              );
            },
          );
        }
      } else {
        content = _buildFlex(Axis.vertical, props, foregrounds, autoScroll: true, scrollPadding: pad);
      }
    }

    if (safeTop || safeBottom || safeLeft || safeRight) {
      content = SafeArea(
        top: safeTop,
        bottom: safeBottom,
        left: safeLeft,
        right: safeRight,
        child: content,
      );
    }

    final layers = <Widget>[
      if (bgColor != null) Positioned.fill(child: ColoredBox(color: bgColor)),
      for (final bg in backgrounds) Positioned.fill(child: _child(bg)),
      Positioned.fill(child: content),
    ];
    return SizedBox.expand(child: Stack(fit: StackFit.expand, children: layers));
  }

  Widget _buildBackground(BuildContext context, Map<String, dynamic> props, List<Map<String, dynamic>> children, Tok t) {
    final source = '${props['source'] ?? 'wallpaper'}'.toLowerCase();
    final src = _strOf(props['src'] ?? props['path']).trim();
    final fallbackSrc = _strOf(props['fallbackSrc']).trim();
    final fit = switch ('${props['fit'] ?? 'cover'}'.toLowerCase()) {
      'contain' => BoxFit.contain,
      'fill' => BoxFit.fill,
      _ => BoxFit.cover,
    };
    final blur = (_doubleOf(props['blur']) ?? 0).clamp(0.0, 30.0);
    final dim = (_doubleOf(props['dim']) ?? 0).clamp(0.0, 1.0);
    final dimColor = parseStyleColor(props['dimColor'], t) ?? (t.dark ? Tok.black : Tok.black);

    Widget? imageWidget(String path) {
      if (path.isEmpty) return null;
      final uri = Uri.tryParse(path);
      if (uri != null && uri.scheme == 'https' && uri.host.isNotEmpty) {
        return Image.network(path, fit: fit, width: double.infinity, height: double.infinity, errorBuilder: (_, _, _) => PageBackdrop(tokens: t));
      }
      if (baseDir != null && baseDir!.isNotEmpty) {
        final rel = safePath(path);
        if (rel != null) {
          final f = File('$baseDir/$rel');
          if (f.existsSync()) {
            if (rel.toLowerCase().endsWith('.svg')) {
              return SvgPicture.file(f, fit: fit, width: double.infinity, height: double.infinity);
            }
            return Image.file(
              f,
              fit: fit,
              width: double.infinity,
              height: double.infinity,
              gaplessPlayback: true,
              errorBuilder: (_, _, _) => PageBackdrop(tokens: t),
            );
          }
        }
      }
      return null;
    }

    Widget layer;
    if (src.isNotEmpty && src != 'wallpaper' && source != 'theme') {
      layer = imageWidget(src) ?? PageBackdrop(tokens: t);
    } else if (source == 'theme') {
      layer = PageBackdrop(tokens: t);
    } else if (t.bgImage != null && t.bgImage!.isNotEmpty) {
      layer = PageBackdrop(tokens: t);
    } else if (fallbackSrc.isNotEmpty) {
      layer = imageWidget(fallbackSrc) ?? PageBackdrop(tokens: t);
    } else {
      layer = PageBackdrop(tokens: t);
    }

    if (blur > 0) {
      layer = ClipRect(
        child: ImageFiltered(
          imageFilter: ui.ImageFilter.blur(sigmaX: blur, sigmaY: blur, tileMode: TileMode.clamp),
          child: layer,
        ),
      );
    }

    final gradientRaw = props['gradient'];
    Widget? gradientLayer;
    if (gradientRaw is Map) {
      final rawColors = gradientRaw['colors'];
      final colors = <Color>[
        if (rawColors is List)
          for (final c in rawColors) ?parseStyleColor(c, t),
      ];
      if (colors.length >= 2) {
        gradientLayer = DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: _alignment(gradientRaw['begin'] ?? 'topCenter'),
              end: _alignment(gradientRaw['end'] ?? 'bottomCenter'),
              colors: colors,
            ),
          ),
        );
      }
    }

    final stack = Stack(
      fit: StackFit.expand,
      children: [
        Positioned.fill(child: layer),
        if (dim > 0) Positioned.fill(child: ColoredBox(color: dimColor.withValues(alpha: dim))),
        if (gradientLayer != null) Positioned.fill(child: gradientLayer),
        for (final c in children) _maybePositioned(c),
      ],
    );
    return stack;
  }

  Widget _buildGlass(Map<String, dynamic> props, List<Map<String, dynamic>> children, Tok t) {
    final shape = '${props['shape'] ?? 'rect'}'.toLowerCase();
    final isCircle = shape == 'circle';
    final isPill = shape == 'pill';
    final borderRadius = isCircle || isPill
        ? BorderRadius.circular(999)
        : (parseStyleRadius(props['radius']) ?? BorderRadius.circular(t.cardCorner));
    final control = switch ('${props['control'] ?? 'chip'}'.toLowerCase()) {
      'header' => FinishControl.header,
      'composer' => FinishControl.composer,
      'sheet' => FinishControl.sheet,
      'drawer' => FinishControl.drawer,
      _ => FinishControl.chip,
    };
    final finish = switch ('${props['finish'] ?? ''}'.toLowerCase()) {
      'glass' => Finish.glass,
      'acrylic' => Finish.acrylic,
      'plain' => Finish.plain,
      _ => null,
    };
    final width = _doubleOf(props['width']);
    final height = _doubleOf(props['height']);
    final pad = parseStylePadding(props['padding']);
    final tint = parseStyleColor(props['color'] ?? props['tint'], t) ??
        (t.dark ? Tok.black.withValues(alpha: .32) : Tok.white.withValues(alpha: .42));
    final borderRaw = props['border'];
    final BoxBorder? border = switch (borderRaw) {
      false || 0 || 'none' => null,
      Map m => Border.all(
          color: parseStyleColor(m['color'], t) ?? (t.dark ? Tok.white.withValues(alpha: .18) : Tok.white.withValues(alpha: .72)),
          width: (_doubleOf(m['width']) ?? .9).clamp(0.5, 8.0),
        ),
      _ => Border.all(
          color: parseStyleColor(borderRaw, t) ?? (t.dark ? Tok.white.withValues(alpha: .18) : Tok.white.withValues(alpha: .72)),
          width: .9,
        ),
    };

    Widget inner;
    if (children.isEmpty) {
      inner = const SizedBox.shrink();
    } else if (children.length == 1) {
      inner = _child(children.single);
    } else {
      inner = _buildFlex(Axis.vertical, props, children);
    }
    if (pad != null) inner = Padding(padding: pad, child: inner);
    if (props['align'] != null || props['alignment'] != null || isCircle) {
      inner = Align(
        alignment: props['align'] != null || props['alignment'] != null
            ? _alignment(props['align'] ?? props['alignment'])
            : Alignment.center,
        child: inner,
      );
    }

    Widget box = Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: tint,
        borderRadius: borderRadius,
        border: border,
      ),
      child: inner,
    );
    final customBlur = _doubleOf(props['blur']);
    if (customBlur != null && customBlur > 0) {
      box = applyComponentBlur(child: box, blur: customBlur.clamp(0.0, 30.0), borderRadius: borderRadius);
    }
    return FinishBox(
      borderRadius: borderRadius,
      control: control,
      finish: finish ?? Finish.glass,
      child: box,
    );
  }

  Widget _buildClock(Map<String, dynamic> props, Tok t) => _UiClock(
    format: _strOf(props['format'], fallback: 'HH:mm'),
    size: (_doubleOf(props['size']) ?? 48).clamp(10.0, 120.0),
    weight: _fontWeight(props['weight']) ?? FontWeight.w700,
    color: parseStyleColor(props['color'], t) ?? t.label,
    align: switch ('${props['align'] ?? 'center'}'.toLowerCase()) {
      'start' || 'left' => TextAlign.start,
      'end' || 'right' => TextAlign.end,
      _ => TextAlign.center,
    },
    letterSpacing: _doubleOf(props['letterSpacing'])?.clamp(-4.0, 16.0),
    height: _doubleOf(props['height'])?.clamp(0.8, 2.2),
    shadow: props['shadow'] == true,
    fixedTime: _strOrNull(props['fixedTime']),
  );

  Widget _buildAvatar(BuildContext context, Map<String, dynamic> props, Tok t) => _UiAvatar(
    characterId: _strOrNull(props['characterId']),
    src: _strOrNull(props['src']),
    name: _strOrNull(props['name']),
    baseDir: baseDir,
    size: (_doubleOf(props['size']) ?? 64).clamp(20.0, 200.0),
    shape: '${props['shape'] ?? 'circle'}'.toLowerCase(),
    radius: _doubleOf(props['radius']),
    ring: '${props['ring'] ?? 'none'}'.toLowerCase(),
    ringWidth: _doubleOf(props['ringWidth']),
    ringColor: parseStyleColor(props['ringColor'], t),
  );

  Widget _buildNavBar(Map<String, dynamic> props, Map<String, dynamic> on) {
    final items = <ShellNavItem>[
      for (final raw in _listOfMaps(props['items'])) ?ShellNavItem.fromJson(raw),
    ];
    final activeId = _strOrNull(props['activeId'] ?? props['active']);
    final showDrawer = props['showDrawerButton'] == true || props['drawerButton'] == true;
    final drawerIcon = _strOrNull(props['drawerIcon']);
    final selectAction = _actionId(on, 'select') ?? _actionId(on, 'tap');
    final drawerAction = _actionId(on, 'drawerTap') ?? ShellAction.openDrawer;
    return ShellNavBar(
      items: items,
      activeId: activeId,
      showDrawerButton: showDrawer,
      drawerIcon: drawerIcon,
      baseDir: baseDir,
      variant: '${props['variant'] ?? 'capsule'}'.toLowerCase(),
      onDrawerTap: () => onAction(drawerAction, props['data']),
      onSelect: (item) {
        if (selectAction != null) {
          onAction(selectAction, {'pageId': item.pageId, 'label': item.label, ...?item.data});
        } else if (item.action != null && item.action!.isNotEmpty) {
          onAction(item.action!, item.data);
        } else {
          onAction(ShellAction.openPage, {'pageId': item.pageId, ...?item.data});
        }
      },
    );
  }
}

// ───────────────────────── 时钟与头像积木 ─────────────────────────

class _UiClock extends StatefulWidget {
  const _UiClock({
    required this.format,
    required this.size,
    required this.weight,
    required this.color,
    required this.align,
    this.letterSpacing,
    this.height,
    required this.shadow,
    this.fixedTime,
  });

  final String format;
  final double size;
  final FontWeight weight;
  final Color color;
  final TextAlign align;
  final double? letterSpacing;
  final double? height;
  final bool shadow;
  final String? fixedTime;

  @override
  State<_UiClock> createState() => _UiClockState();
}

class _UiClockState extends State<_UiClock> {
  Timer? _timer;
  late DateTime _now = _resolveNow();

  DateTime _resolveNow() {
    if (widget.fixedTime != null) {
      final parsed = DateTime.tryParse(widget.fixedTime!);
      if (parsed != null) return parsed;
    }
    return DateTime.now();
  }

  @override
  void initState() {
    super.initState();
    _syncTimer();
  }

  @override
  void didUpdateWidget(covariant _UiClock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.fixedTime != widget.fixedTime || oldWidget.format != widget.format) {
      _now = _resolveNow();
      _syncTimer();
    }
  }

  void _syncTimer() {
    _timer?.cancel();
    _timer = null;
    if (widget.fixedTime != null) return;
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      final next = DateTime.now();
      if (next.second != _now.second || next.minute != _now.minute) {
        if (mounted) setState(() => _now = next);
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  static const _weekdays = ['一', '二', '三', '四', '五', '六', '日'];

  String _format(DateTime dt, String pattern) {
    if (pattern == 'date') return '${dt.month}月${dt.day}日 星期${_weekdays[dt.weekday - 1]}';
    String p2(int n) => n.toString().padLeft(2, '0');
    return pattern
        .replaceAll('YYYY', '${dt.year}')
        .replaceAll('MM', p2(dt.month))
        .replaceAll('M', '${dt.month}')
        .replaceAll('DD', p2(dt.day))
        .replaceAll('D', '${dt.day}')
        .replaceAll('dd', p2(dt.day))
        .replaceAll('d', '${dt.day}')
        .replaceAll('HH', p2(dt.hour))
        .replaceAll('mm', p2(dt.minute))
        .replaceAll('ss', p2(dt.second))
        .replaceAll('E', _weekdays[dt.weekday - 1]);
  }

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final shadows = widget.shadow
        ? [
            Shadow(
              color: (t.dark ? Tok.black : Tok.white).withValues(alpha: t.dark ? .4 : .6),
              blurRadius: 10,
              offset: const Offset(0, 1),
            ),
          ]
        : null;

    if (widget.format == 'full') {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            _format(_now, 'date'),
            textAlign: widget.align,
            style: TextStyle(
              fontSize: (widget.size * .22).clamp(12.0, 22.0),
              fontWeight: FontWeight.w500,
              color: widget.color.withValues(alpha: .78),
              shadows: shadows,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            _format(_now, 'HH:mm'),
            textAlign: widget.align,
            style: TextStyle(
              fontSize: widget.size,
              fontWeight: widget.weight,
              color: widget.color,
              letterSpacing: widget.letterSpacing,
              height: widget.height ?? 1.05,
              fontFeatures: const [FontFeature.tabularFigures()],
              shadows: shadows,
            ),
          ),
        ],
      );
    }

    return Text(
      _format(_now, widget.format),
      textAlign: widget.align,
      style: TextStyle(
        fontSize: widget.size,
        fontWeight: widget.weight,
        color: widget.color,
        letterSpacing: widget.letterSpacing,
        height: widget.height,
        fontFeatures: const [FontFeature.tabularFigures()],
        shadows: shadows,
      ),
    );
  }
}

class _UiAvatar extends StatelessWidget {
  const _UiAvatar({
    this.characterId,
    this.src,
    this.name,
    this.baseDir,
    required this.size,
    required this.shape,
    this.radius,
    required this.ring,
    this.ringWidth,
    this.ringColor,
  });

  final String? characterId;
  final String? src;
  final String? name;
  final String? baseDir;
  final double size;
  final String shape;
  final double? radius;
  final String ring;
  final double? ringWidth;
  final Color? ringColor;

  Character? _lookupCharacter(BuildContext context) {
    if (characterId == null || characterId!.isEmpty) return null;
    try {
      return ProviderScope.containerOf(context, listen: false).read(bookProvider.notifier).char(characterId);
    } catch (_) {
      return null;
    }
  }

  Widget _buildImageFromSrc(String path, Tok t) {
    final uri = Uri.tryParse(path);
    if (uri != null && uri.scheme == 'https' && uri.host.isNotEmpty) {
      return Image.network(path, width: size, height: size, fit: BoxFit.cover, errorBuilder: (_, _, _) => _initialAvatar(t));
    }
    if (baseDir != null && baseDir!.isNotEmpty) {
      final rel = safePath(path);
      if (rel != null) {
        final f = File('$baseDir/$rel');
        if (f.existsSync()) {
          if (rel.toLowerCase().endsWith('.svg')) {
            return SvgPicture.file(f, width: size, height: size, fit: BoxFit.cover);
          }
          return Image.file(
            f,
            width: size,
            height: size,
            fit: BoxFit.cover,
            alignment: const Alignment(0, -.35),
            gaplessPlayback: true,
            errorBuilder: (_, _, _) => _initialAvatar(t),
          );
        }
      }
    }
    return _initialAvatar(t);
  }

  Widget _initialAvatar(Tok t) {
    final display = (name ?? '').trim();
    final tint = Tok.avatarTints[display.hashCode.abs() % Tok.avatarTints.length];
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      color: t.dark ? Color.lerp(tint, Tok.black, .58) : tint,
      child: Text(
        display.isEmpty ? '?' : display.characters.first,
        style: TextStyle(
          fontSize: (size * .38).clamp(14.0, 44.0),
          fontWeight: FontWeight.w500,
          color: t.label.withValues(alpha: .82),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final isCircle = shape != 'rounded';
    final innerRadius = isCircle ? BorderRadius.circular(size) : BorderRadius.circular(radius ?? t.cardCorner);
    final character = _lookupCharacter(context);

    Widget core;
    if (character?.avatar != null && File(character!.avatar!).existsSync()) {
      core = Image.file(
        File(character.avatar!),
        width: size,
        height: size,
        fit: BoxFit.cover,
        alignment: const Alignment(0, -.4),
        gaplessPlayback: true,
      );
    } else if (src != null && src!.isNotEmpty) {
      core = _buildImageFromSrc(src!, t);
    } else if (character != null) {
      core = CharAvatar(ch: character, size: size);
    } else {
      core = _initialAvatar(t);
    }

    final clipped = ClipRRect(
      borderRadius: innerRadius,
      child: SizedBox(width: size, height: size, child: core),
    );

    if (ring == 'none' || ring.isEmpty) return clipped;

    final rw = (ringWidth ?? (ring == 'glass' ? 10.0 : 2.5)).clamp(1.0, 24.0);
    final outerRadius = isCircle ? BorderRadius.circular(size + rw * 2) : BorderRadius.circular((radius ?? t.cardCorner) + rw);

    if (ring == 'glass') {
      final glassFill = ringColor ??
          (t.dark ? Tok.white.withValues(alpha: .18) : Tok.white.withValues(alpha: .46));
      final rim = t.dark ? Tok.white.withValues(alpha: .32) : Tok.white.withValues(alpha: .78);
      return Container(
        decoration: BoxDecoration(
          borderRadius: outerRadius,
          boxShadow: [
            BoxShadow(
              color: Tok.black.withValues(alpha: t.dark ? .28 : .10),
              blurRadius: 18,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: FinishBox(
          borderRadius: outerRadius,
          finish: Finish.glass,
          control: FinishControl.header,
          child: Container(
            padding: EdgeInsets.all(rw),
            decoration: BoxDecoration(
              color: glassFill,
              borderRadius: outerRadius,
              border: Border.all(color: rim, width: 1.1),
            ),
            child: clipped,
          ),
        ),
      );
    }

    final borderCol = ringColor ?? (ring == 'accent' ? t.accent : t.sep);
    return Container(
      padding: EdgeInsets.all(rw),
      decoration: BoxDecoration(
        borderRadius: outerRadius,
        border: Border.all(color: borderCol, width: rw),
      ),
      child: clipped,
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
    final base = SliderTheme.of(context).copyWith(
      activeTrackColor: t.accent,
      inactiveTrackColor: t.fill,
      thumbColor: Tok.white,
      overlayColor: t.accent.withValues(alpha: .14),
      trackHeight: 4,
    );
    final slider = StyleBuilder(
      component: StyleComponent.slider,
      builder: (context, style) {
        final control = Slider(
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
        );
        if (style == null) return SliderTheme(data: base, child: control);
        return SliderTheme(data: styledSliderTheme(context, style, base), child: control);
      },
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

// ───────────────────────── 自适应竖排弹性布局（放得下保持弹性/居中，放不下自然增高交由外层滚动） ─────────────────────────

class _FlexSlotData extends ContainerBoxParentData<RenderBox> {
  int flex = 0;
  FlexFit fit = FlexFit.tight;
  bool isSpacer = false;
}

class _AdaptiveFlexItem extends ParentDataWidget<_FlexSlotData> {
  const _AdaptiveFlexItem({
    super.key,
    required this.flex,
    this.fit = FlexFit.tight,
    this.isSpacer = false,
    required super.child,
  });

  final int flex;
  final FlexFit fit;
  final bool isSpacer;

  @override
  void applyParentData(RenderObject renderObject) {
    final data = renderObject.parentData! as _FlexSlotData;
    var needsLayout = false;
    if (data.flex != flex) {
      data.flex = flex;
      needsLayout = true;
    }
    if (data.fit != fit) {
      data.fit = fit;
      needsLayout = true;
    }
    if (data.isSpacer != isSpacer) {
      data.isSpacer = isSpacer;
      needsLayout = true;
    }
    if (needsLayout) {
      renderObject.parent?.markNeedsLayout();
    }
  }

  @override
  Type get debugTypicalAncestorWidgetClass => _AdaptiveVerticalFlex;
}

class _AdaptiveVerticalFlex extends MultiChildRenderObjectWidget {
  const _AdaptiveVerticalFlex({
    required this.minHeight,
    required this.mainAxisAlignment,
    required this.crossAxisAlignment,
    required super.children,
  });

  final double minHeight;
  final MainAxisAlignment mainAxisAlignment;
  final CrossAxisAlignment crossAxisAlignment;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderAdaptiveVerticalFlex(
    minHeight: minHeight,
    mainAxisAlignment: mainAxisAlignment,
    crossAxisAlignment: crossAxisAlignment,
  );

  @override
  void updateRenderObject(BuildContext context, _RenderAdaptiveVerticalFlex renderObject) {
    renderObject
      ..minHeight = minHeight
      ..mainAxisAlignment = mainAxisAlignment
      ..crossAxisAlignment = crossAxisAlignment;
  }
}

class _RenderAdaptiveVerticalFlex extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _FlexSlotData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _FlexSlotData> {
  _RenderAdaptiveVerticalFlex({
    required double minHeight,
    required MainAxisAlignment mainAxisAlignment,
    required CrossAxisAlignment crossAxisAlignment,
  }) : this._(minHeight, mainAxisAlignment, crossAxisAlignment);

  _RenderAdaptiveVerticalFlex._(
    this._minHeight,
    this._mainAxisAlignment,
    this._crossAxisAlignment,
  );

  double _minHeight;
  double get minHeight => _minHeight;
  set minHeight(double value) {
    if (_minHeight == value) return;
    _minHeight = value;
    markNeedsLayout();
  }

  MainAxisAlignment _mainAxisAlignment;
  MainAxisAlignment get mainAxisAlignment => _mainAxisAlignment;
  set mainAxisAlignment(MainAxisAlignment value) {
    if (_mainAxisAlignment == value) return;
    _mainAxisAlignment = value;
    markNeedsLayout();
  }

  CrossAxisAlignment _crossAxisAlignment;
  CrossAxisAlignment get crossAxisAlignment => _crossAxisAlignment;
  set crossAxisAlignment(CrossAxisAlignment value) {
    if (_crossAxisAlignment == value) return;
    _crossAxisAlignment = value;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _FlexSlotData) {
      child.parentData = _FlexSlotData();
    }
  }

  @override
  void performLayout() {
    final maxWidth = constraints.maxWidth;
    final stretch = _crossAxisAlignment == CrossAxisAlignment.stretch;
    final crossConstraints = stretch && maxWidth.isFinite
        ? BoxConstraints.tightFor(width: maxWidth)
        : BoxConstraints(minWidth: 0, maxWidth: maxWidth);

    var nonFlexHeight = 0.0;
    var totalFlex = 0;
    var maxChildWidth = stretch && maxWidth.isFinite ? maxWidth : constraints.minWidth;

    // 第一遍：按自然高度排所有非弹性子节点（不依赖 IntrinsicHeight，支持内嵌 LayoutBuilder）。
    var child = firstChild;
    while (child != null) {
      final data = child.parentData! as _FlexSlotData;
      if (data.flex > 0) {
        totalFlex += data.flex;
      } else {
        child.layout(crossConstraints, parentUsesSize: true);
        nonFlexHeight += child.size.height;
        if (child.size.width > maxChildWidth) maxChildWidth = child.size.width;
      }
      child = data.nextSibling;
    }

    // 第二遍：排弹性子节点（spacer / flex）。视口放得下时按比例分剩余空间；放不下时退化为自然高度交由滚动。
    var flexUsedHeight = 0.0;
    if (totalFlex > 0) {
      final remaining = _minHeight - nonFlexHeight;
      if (remaining > 0) {
        final spacePerFlex = remaining / totalFlex;
        child = firstChild;
        while (child != null) {
          final data = child.parentData! as _FlexSlotData;
          if (data.flex > 0) {
            final share = spacePerFlex * data.flex;
            if (data.isSpacer) {
              child.layout(BoxConstraints.tightFor(width: 0, height: share), parentUsesSize: true);
            } else {
              final flexConstraints = BoxConstraints(
                minWidth: crossConstraints.minWidth,
                maxWidth: crossConstraints.maxWidth,
                minHeight: data.fit == FlexFit.tight ? share : 0,
                maxHeight: double.infinity,
              );
              child.layout(flexConstraints, parentUsesSize: true);
            }
            flexUsedHeight += child.size.height;
            if (child.size.width > maxChildWidth) maxChildWidth = child.size.width;
          }
          child = data.nextSibling;
        }
      } else {
        child = firstChild;
        while (child != null) {
          final data = child.parentData! as _FlexSlotData;
          if (data.flex > 0) {
            if (data.isSpacer) {
              child.layout(BoxConstraints.tightFor(width: 0, height: 8), parentUsesSize: true);
            } else {
              child.layout(crossConstraints, parentUsesSize: true);
            }
            flexUsedHeight += child.size.height;
            if (child.size.width > maxChildWidth) maxChildWidth = child.size.width;
          }
          child = data.nextSibling;
        }
      }
    }

    final totalChildHeight = nonFlexHeight + flexUsedHeight;
    final actualWidth = constraints.constrainWidth(maxChildWidth);
    final actualHeight = totalChildHeight > _minHeight ? totalChildHeight : _minHeight;
    size = Size(actualWidth, actualHeight);

    final freeSpace = (actualHeight - totalChildHeight).clamp(0.0, double.infinity);
    final count = childCount;
    var leadingSpace = 0.0;
    var betweenSpace = 0.0;
    switch (_mainAxisAlignment) {
      case MainAxisAlignment.start:
        leadingSpace = 0.0;
        betweenSpace = 0.0;
      case MainAxisAlignment.end:
        leadingSpace = freeSpace;
        betweenSpace = 0.0;
      case MainAxisAlignment.center:
        leadingSpace = freeSpace / 2.0;
        betweenSpace = 0.0;
      case MainAxisAlignment.spaceBetween:
        leadingSpace = 0.0;
        betweenSpace = count > 1 ? freeSpace / (count - 1) : 0.0;
      case MainAxisAlignment.spaceAround:
        betweenSpace = count > 0 ? freeSpace / count : 0.0;
        leadingSpace = betweenSpace / 2.0;
      case MainAxisAlignment.spaceEvenly:
        betweenSpace = count > 0 ? freeSpace / (count + 1) : 0.0;
        leadingSpace = betweenSpace;
    }

    var y = leadingSpace;
    child = firstChild;
    while (child != null) {
      final data = child.parentData! as _FlexSlotData;
      final dx = switch (_crossAxisAlignment) {
        CrossAxisAlignment.end => actualWidth - child.size.width,
        CrossAxisAlignment.center => (actualWidth - child.size.width) / 2.0,
        CrossAxisAlignment.start || CrossAxisAlignment.stretch || CrossAxisAlignment.baseline => 0.0,
      };
      data.offset = Offset(dx, y);
      y += child.size.height + betweenSpace;
      child = data.nextSibling;
    }
  }

  @override
  void paint(PaintingContext context, Offset offset) => defaultPaint(context, offset);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);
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
