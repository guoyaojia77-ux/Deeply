// 界面插槽与组件样式（契约 §5.1、§6）。负责人：反重力。SlotRegistry / StyleSheet / SlotHost 现有构造签名定死。
import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/tokens.dart';
import 'api.dart';

/// 内核在 main.dart 里用自己的实例 override 这两个（GPT 接线）；测试里直接用默认实例。
final slotsProvider = Provider<Slots>((ref) => SlotRegistry());
final stylesProvider = Provider<StyleRegistry>((ref) => StyleSheet());

/// 契约 §6 第一批支持插件覆盖样式的组件名。
abstract final class StyleComponent {
  static const bubbleUser = 'bubble.user';
  static const bubbleAssistant = 'bubble.assistant';
  static const composer = 'composer';
  static const topbar = 'topbar';
  static const sheet = 'sheet';
  static const card = 'card';
  static const buttonPrimary = 'button.primary';
}

/// 契约 §9（v2.1 补丁）新增插槽 id（`api.dart` 定死未改，这里导出常量供接线与测试共用）。
abstract final class ExtraSlotId {
  static const chatListRow = 'chat.list.row';
  static const modelPickerRow = 'model.picker.row';
}

class SlotRegistry implements Slots {
  final _items = <String, List<SlotContribution>>{};
  final _changes = Pinger();

  @override
  Listenable get changes => _changes;

  @override
  Disposer contribute(String slot, SlotContribution c) {
    final list = _items[slot] ??= [];
    list.add(c);
    list.sort((a, b) => a.order.compareTo(b.order));
    _changes.ping();
    return () {
      if (_items[slot]?.remove(c) ?? false) {
        _changes.ping();
      }
    };
  }

  @override
  List<SlotContribution> of(String slot) => List.unmodifiable(_items[slot] ?? const []);
}

class StyleSheet implements StyleRegistry {
  final _styles = <String, List<({String owner, Map<String, Object?> style})>>{};
  final _changes = Pinger();

  @override
  Listenable get changes => _changes;

  @override
  Map<String, Object?>? styleOf(String component) {
    final list = _styles[component];
    if (list == null || list.isEmpty) return null;
    if (list.length == 1) return list.single.style;
    final merged = <String, Object?>{};
    for (final entry in list) {
      merged.addAll(entry.style);
    }
    return merged;
  }

  @override
  Disposer setStyle(String component, Map<String, Object?> style, {required String owner}) {
    final e = (owner: owner, style: Map<String, Object?>.unmodifiable(style));
    (_styles[component] ??= []).add(e);
    _changes.ping();
    return () {
      if (_styles[component]?.remove(e) ?? false) {
        _changes.ping();
      }
    };
  }
}

/// 收集菜单型插槽（`message.actions`、`composer.plus`）的全部菜单项。
Future<List<SlotMenuItem>> collectSlotMenuItems(
  Slots slots,
  String slot, [
  Map<String, Object?> ctx = const {},
]) async {
  final out = <SlotMenuItem>[];
  for (final contribution in slots.of(slot)) {
    final fn = contribution.menuItems;
    if (fn == null) continue;
    try {
      final items = await fn(ctx);
      out.addAll(items);
    } catch (e, st) {
      debugPrint('Slot menuItems error ($slot / ${contribution.owner}:${contribution.id}): $e\n$st');
    }
  }
  return out;
}

/// 菜单型插槽便捷入口，供带 [WidgetRef] 的组件调用。
Future<List<SlotMenuItem>> slotMenuItems(
  WidgetRef ref,
  String slot, [
  Map<String, Object?> ctx = const {},
]) => collectSlotMenuItems(ref.read(slotsProvider), slot, ctx);

/// 安全读取当前上下文里的 [Slots]；测试里没有 ProviderScope 时返回 null。
Slots? maybeSlots(BuildContext context) {
  try {
    return ProviderScope.containerOf(context, listen: false).read(slotsProvider);
  } catch (_) {
    return null;
  }
}

/// 安全读取当前上下文里的 [StyleRegistry]；测试里没有 ProviderScope 时返回 null。
StyleRegistry? maybeStyleRegistry(BuildContext context) {
  try {
    return ProviderScope.containerOf(context, listen: false).read(stylesProvider);
  } catch (_) {
    return null;
  }
}

/// 在界面某处放一个插槽。支持横排、竖排、换行、图标按钮组与全局叠层，没有贡献时返回零尺寸。
class SlotHost extends StatelessWidget {
  const SlotHost({
    super.key,
    required this.slot,
    this.ctx = const {},
    this.axis = Axis.vertical,
    this.spacing = 0,
    this.runSpacing = 0,
    this.wrap = false,
    this.stack = false,
    this.iconButtons = false,
    this.padding,
    this.mainAxisSize = MainAxisSize.min,
    this.mainAxisAlignment = MainAxisAlignment.start,
    this.crossAxisAlignment,
    this.itemBuilder,
  });

  final String slot;
  final Map<String, Object?> ctx;
  final Axis axis;
  final double spacing;
  final double runSpacing;
  final bool wrap;
  final bool stack;
  final bool iconButtons;
  final EdgeInsetsGeometry? padding;
  final MainAxisSize mainAxisSize;
  final MainAxisAlignment mainAxisAlignment;
  final CrossAxisAlignment? crossAxisAlignment;
  final Widget Function(BuildContext context, Widget child)? itemBuilder;

  @override
  Widget build(BuildContext context) {
    final slots = maybeSlots(context);
    if (slots == null) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: slots.changes,
      builder: (context, _) {
        final contributions = slots.of(slot);
        if (contributions.isEmpty) return const SizedBox.shrink();
        final children = <Widget>[];
        for (final c in contributions) {
          final builder = c.build;
          if (builder == null) continue;
          try {
            final widget = builder(context, ctx);
            if (widget == null) continue;
            final wrapped = itemBuilder != null ? itemBuilder!(context, widget) : widget;
            children.add(KeyedSubtree(key: ValueKey('slot-$slot-${c.owner}-${c.id}'), child: wrapped));
          } catch (e, st) {
            debugPrint('Slot build error ($slot / ${c.owner}:${c.id}): $e\n$st');
          }
        }
        if (children.isEmpty) return const SizedBox.shrink();

        Widget body;
        if (stack) {
          body = Stack(fit: StackFit.expand, children: children);
        } else if (wrap) {
          body = Wrap(
            direction: iconButtons ? Axis.horizontal : axis,
            spacing: spacing,
            runSpacing: runSpacing > 0 ? runSpacing : spacing,
            alignment: _wrapAlignment(mainAxisAlignment),
            crossAxisAlignment: _wrapCross(crossAxisAlignment),
            children: children,
          );
        } else if (iconButtons || axis == Axis.horizontal) {
          body = Row(
            mainAxisSize: mainAxisSize,
            mainAxisAlignment: mainAxisAlignment,
            crossAxisAlignment: crossAxisAlignment ?? CrossAxisAlignment.center,
            children: _interleave(children, SizedBox(width: spacing)),
          );
        } else {
          body = Column(
            mainAxisSize: mainAxisSize,
            mainAxisAlignment: mainAxisAlignment,
            crossAxisAlignment: crossAxisAlignment ?? CrossAxisAlignment.stretch,
            children: _interleave(children, SizedBox(height: spacing)),
          );
        }
        return padding == null ? body : Padding(padding: padding!, child: body);
      },
    );
  }

  List<Widget> _interleave(List<Widget> items, Widget gap) {
    if (spacing <= 0 || items.length <= 1) return items;
    return [
      for (var i = 0; i < items.length; i++) ...[
        if (i > 0) gap,
        items[i],
      ],
    ];
  }

  WrapAlignment _wrapAlignment(MainAxisAlignment a) => switch (a) {
    MainAxisAlignment.center => WrapAlignment.center,
    MainAxisAlignment.end => WrapAlignment.end,
    MainAxisAlignment.spaceBetween => WrapAlignment.spaceBetween,
    MainAxisAlignment.spaceAround => WrapAlignment.spaceAround,
    MainAxisAlignment.spaceEvenly => WrapAlignment.spaceEvenly,
    _ => WrapAlignment.start,
  };

  WrapCrossAlignment _wrapCross(CrossAxisAlignment? a) => switch (a) {
    CrossAxisAlignment.start => WrapCrossAlignment.start,
    CrossAxisAlignment.end => WrapCrossAlignment.end,
    _ => WrapCrossAlignment.center,
  };
}

// ───────────────────────── 组件样式（契约 §6） ─────────────────────────

/// 监听 [stylesProvider] 中某个组件的样式；没有注册样式时传 null，保持原样。
class StyleBuilder extends StatelessWidget {
  const StyleBuilder({super.key, required this.component, required this.builder});
  final String component;
  final Widget Function(BuildContext context, ComponentStyle? style) builder;

  @override
  Widget build(BuildContext context) {
    final registry = maybeStyleRegistry(context);
    if (registry == null) return builder(context, null);
    return ListenableBuilder(
      listenable: registry.changes,
      builder: (context, _) {
        final raw = registry.styleOf(component);
        if (raw == null || raw.isEmpty) return builder(context, null);
        final parsed = ComponentStyle.parse(raw, Tok.of(context));
        return builder(context, parsed.isEmpty ? null : parsed);
      },
    );
  }
}

/// 契约 §6 组件样式的解析结果：`bg fg border radius padding shadow blur font`。
@immutable
class ComponentStyle {
  const ComponentStyle({
    this.bg,
    this.fg,
    this.border,
    this.hasBorder = false,
    this.radius,
    this.padding,
    this.shadow,
    this.hasShadow = false,
    this.blur,
    this.font,
  });

  final Color? bg;
  final Color? fg;
  final BoxBorder? border;
  final bool hasBorder;
  final BorderRadius? radius;
  final EdgeInsets? padding;
  final List<BoxShadow>? shadow;
  final bool hasShadow;
  final double? blur;
  final TextStyle? font;

  bool get isEmpty =>
      bg == null &&
      fg == null &&
      !hasBorder &&
      radius == null &&
      padding == null &&
      !hasShadow &&
      blur == null &&
      font == null;

  static ComponentStyle parse(Map<String, Object?> raw, Tok t) {
    final bg = parseStyleColor(raw['bg'], t);
    final fg = parseStyleColor(raw['fg'], t);
    final (hasBorder, border) = _parseBorder(raw['border'], t);
    final radius = parseStyleRadius(raw['radius']);
    final padding = parseStylePadding(raw['padding']);
    final (hasShadow, shadow) = _parseShadow(raw['shadow'], t);
    final blurRaw = raw['blur'];
    final blur = blurRaw is num && blurRaw.isFinite ? blurRaw.toDouble().clamp(0.0, 40.0) : null;
    final font = _parseFont(raw['font']);
    return ComponentStyle(
      bg: bg,
      fg: fg,
      border: border,
      hasBorder: hasBorder,
      radius: radius,
      padding: padding,
      shadow: shadow,
      hasShadow: hasShadow,
      blur: blur,
      font: font,
    );
  }

  /// 合并 fg 与 font 成一个 TextStyle，供 `DefaultTextStyle.merge` 或文本组件直接用。
  TextStyle? get textStyle {
    if (fg == null && font == null) return null;
    return (font ?? const TextStyle()).copyWith(color: fg);
  }
}

/// 如果组件样式指定了 `blur > 0`，在圆角内叠加一层 BackdropFilter；否则原样返回。
Widget applyComponentBlur({required Widget child, required double? blur, BorderRadius? borderRadius}) {
  if (blur == null || blur <= 0) return child;
  final filtered = BackdropFilter(
    filter: ui.ImageFilter.blur(sigmaX: blur, sigmaY: blur),
    child: child,
  );
  return borderRadius == null ? ClipRect(child: filtered) : ClipRRect(borderRadius: borderRadius, child: filtered);
}

/// 解析颜色：支持 Tok 令牌名、`#RGB`/`#RRGGBB`/`#AARRGGBB`、`rgb(...)`/`rgba(...)`、`transparent`、整数色值。
Color? parseStyleColor(Object? value, Tok t) {
  if (value is Color) return value;
  if (value is int) return Color(value <= 0xffffff ? (0xff000000 | value) : value);
  if (value is! String) return null;
  final s = value.trim();
  if (s.isEmpty) return null;
  switch (s.toLowerCase()) {
    case 'transparent':
      return const Color(0x00000000);
    case 'bg':
      return t.bg;
    case 'card':
      return t.card;
    case 'fill':
      return t.fill;
    case 'fill2':
      return t.fill2;
    case 'label':
      return t.label;
    case 'label2':
      return t.label2;
    case 'label3':
      return t.label3;
    case 'sep':
      return t.sep;
    case 'accent':
      return t.accent;
    case 'onaccent':
      return t.onAccent;
    case 'seal':
    case 'danger':
      return t.seal;
    case 'success':
      return Tok.success;
    case 'userbubble':
      return t.userBubble;
  }
  if (s.startsWith('#')) {
    var h = s.substring(1);
    if (h.length == 3) {
      h = 'FF${h[0]}${h[0]}${h[1]}${h[1]}${h[2]}${h[2]}';
    } else if (h.length == 4) {
      h = '${h[0]}${h[0]}${h[1]}${h[1]}${h[2]}${h[2]}${h[3]}${h[3]}';
    } else if (h.length == 6) {
      h = 'FF$h';
    }
    if (h.length == 8) {
      final n = int.tryParse(h, radix: 16);
      if (n != null) return Color(n);
    }
    return null;
  }
  final rgba = RegExp(
    r'^rgba?\(\s*(\d{1,3})\s*,\s*(\d{1,3})\s*,\s*(\d{1,3})(?:\s*,\s*([0-9]*\.?[0-9]+))?\s*\)$',
    caseSensitive: false,
  ).firstMatch(s);
  if (rgba != null) {
    final r = int.parse(rgba.group(1)!).clamp(0, 255);
    final g = int.parse(rgba.group(2)!).clamp(0, 255);
    final b = int.parse(rgba.group(3)!).clamp(0, 255);
    final a = rgba.group(4) == null ? 1.0 : double.tryParse(rgba.group(4)!)?.clamp(0.0, 1.0) ?? 1.0;
    return Color.fromRGBO(r, g, b, a);
  }
  return null;
}

/// 解析圆角：数字、4 元素数组 `[tl, tr, br, bl]`、或对象 `{topLeft, topRight, bottomLeft, bottomRight, top, bottom}`。
BorderRadius? parseStyleRadius(Object? value) {
  double? numVal(Object? x) => x is num && x.isFinite ? x.toDouble().clamp(0.0, 200.0) : null;
  if (numVal(value) case final n?) return BorderRadius.circular(n);
  if (value is List && value.length == 4) {
    final vals = [for (final x in value) numVal(x) ?? 0.0];
    return BorderRadius.only(
      topLeft: Radius.circular(vals[0]),
      topRight: Radius.circular(vals[1]),
      bottomRight: Radius.circular(vals[2]),
      bottomLeft: Radius.circular(vals[3]),
    );
  }
  if (value is Map) {
    final top = numVal(value['top']);
    final bottom = numVal(value['bottom']);
    final tl = numVal(value['topLeft'] ?? value['tl']) ?? top ?? 0;
    final tr = numVal(value['topRight'] ?? value['tr']) ?? top ?? 0;
    final br = numVal(value['bottomRight'] ?? value['br']) ?? bottom ?? 0;
    final bl = numVal(value['bottomLeft'] ?? value['bl']) ?? bottom ?? 0;
    return BorderRadius.only(
      topLeft: Radius.circular(tl),
      topRight: Radius.circular(tr),
      bottomRight: Radius.circular(br),
      bottomLeft: Radius.circular(bl),
    );
  }
  return null;
}

/// 解析内边距：数字、2 元素 `[v, h]`、4 元素 `[t, r, b, l]`、或对象 `{all, horizontal, vertical, left, top, right, bottom}`。
EdgeInsets? parseStylePadding(Object? value) {
  double? numVal(Object? x) => x is num && x.isFinite ? x.toDouble().clamp(0.0, 120.0) : null;
  if (numVal(value) case final n?) return EdgeInsets.all(n);
  if (value is List) {
    if (value.length == 2) {
      return EdgeInsets.symmetric(vertical: numVal(value[0]) ?? 0, horizontal: numVal(value[1]) ?? 0);
    }
    if (value.length == 4) {
      return EdgeInsets.fromLTRB(
        numVal(value[3]) ?? 0,
        numVal(value[0]) ?? 0,
        numVal(value[1]) ?? 0,
        numVal(value[2]) ?? 0,
      );
    }
  }
  if (value is Map) {
    final all = numVal(value['all']) ?? 0;
    final h = numVal(value['horizontal'] ?? value['x']);
    final v = numVal(value['vertical'] ?? value['y']);
    return EdgeInsets.fromLTRB(
      numVal(value['left'] ?? value['l']) ?? h ?? all,
      numVal(value['top'] ?? value['t']) ?? v ?? all,
      numVal(value['right'] ?? value['r']) ?? h ?? all,
      numVal(value['bottom'] ?? value['b']) ?? v ?? all,
    );
  }
  return null;
}

(bool, BoxBorder?) _parseBorder(Object? value, Tok t) {
  if (value == null) return (false, null);
  if (value == false || value == 0 || (value is String && value.trim().toLowerCase() == 'none')) {
    return (true, null);
  }
  if (value is num && value.isFinite) {
    final w = value.toDouble().clamp(0.0, 12.0);
    return (true, w <= 0 ? null : Border.all(color: t.sep, width: w));
  }
  if (value is Map) {
    final wRaw = value['width'];
    final w = wRaw is num && wRaw.isFinite ? wRaw.toDouble().clamp(0.0, 12.0) : 1.0;
    if (w <= 0) return (true, null);
    final c = parseStyleColor(value['color'], t) ?? t.sep;
    return (true, Border.all(color: c, width: w));
  }
  if (value is String) {
    if (parseStyleColor(value, t) case final c?) {
      return (true, Border.all(color: c, width: 1));
    }
    final m = RegExp(r'^([0-9]*\.?[0-9]+)(?:px)?\s+solid\s+(.+)$', caseSensitive: false).firstMatch(value.trim());
    if (m != null) {
      final w = (double.tryParse(m.group(1)!) ?? 1.0).clamp(0.0, 12.0);
      final c = parseStyleColor(m.group(2)!, t) ?? t.sep;
      return (true, w <= 0 ? null : Border.all(color: c, width: w));
    }
  }
  return (false, null);
}

(bool, List<BoxShadow>?) _parseShadow(Object? value, Tok t) {
  if (value == null) return (false, null);
  if (value == false || value == 0 || (value is String && value.trim().toLowerCase() == 'none')) {
    return (true, const []);
  }
  if (value == true) return (true, t.floatingShadow);
  if (value is num && value.isFinite) {
    final blur = value.toDouble().clamp(0.0, 64.0);
    if (blur <= 0) return (true, const []);
    return (true, [BoxShadow(color: t.shadow, blurRadius: blur, offset: Offset(0, (blur / 2.5).clamp(0.0, 24.0)))]);
  }
  BoxShadow? one(Object? item) {
    if (item is! Map) return null;
    final blur = (item['blur'] is num ? (item['blur'] as num).toDouble() : 16.0).clamp(0.0, 64.0);
    final spread = (item['spread'] is num ? (item['spread'] as num).toDouble() : 0.0).clamp(-16.0, 32.0);
    final x = (item['x'] is num ? (item['x'] as num).toDouble() : 0.0).clamp(-32.0, 32.0);
    final y = (item['y'] is num ? (item['y'] as num).toDouble() : 6.0).clamp(-32.0, 32.0);
    final color = parseStyleColor(item['color'], t) ?? t.shadow;
    return BoxShadow(color: color, blurRadius: blur, spreadRadius: spread, offset: Offset(x, y));
  }

  if (value is Map) {
    final s = one(value);
    return s == null ? (false, null) : (true, [s]);
  }
  if (value is List) {
    final list = [for (final item in value) ?one(item)];
    return (true, list);
  }
  return (false, null);
}

TextStyle? _parseFont(Object? value) {
  if (value == null) return null;
  if (value is String && value.trim().isNotEmpty) {
    return TextStyle(fontFamily: value.trim());
  }
  if (value is num && value.isFinite) {
    return TextStyle(fontSize: value.toDouble().clamp(10.0, 40.0));
  }
  if (value is Map) {
    final family = value['family'] is String && (value['family'] as String).trim().isNotEmpty
        ? (value['family'] as String).trim()
        : null;
    final size = value['size'] is num && (value['size'] as num).isFinite
        ? (value['size'] as num).toDouble().clamp(10.0, 40.0)
        : null;
    final height = value['height'] is num && (value['height'] as num).isFinite
        ? (value['height'] as num).toDouble().clamp(1.0, 3.0)
        : null;
    final spacing = value['letterSpacing'] is num && (value['letterSpacing'] as num).isFinite
        ? (value['letterSpacing'] as num).toDouble().clamp(-2.0, 8.0)
        : null;
    final weight = _parseWeight(value['weight']);
    final italic = value['italic'] == true ? FontStyle.italic : null;
    if (family == null && size == null && height == null && spacing == null && weight == null && italic == null) {
      return null;
    }
    return TextStyle(
      fontFamily: family,
      fontSize: size,
      height: height,
      letterSpacing: spacing,
      fontWeight: weight,
      fontStyle: italic,
    );
  }
  return null;
}

FontWeight? _parseWeight(Object? value) => switch ('$value'.toLowerCase()) {
  '300' || 'w300' || 'light' => FontWeight.w300,
  '400' || 'w400' || 'normal' || 'regular' => FontWeight.w400,
  '500' || 'w500' || 'medium' => FontWeight.w500,
  '600' || 'w600' || 'semibold' => FontWeight.w600,
  '700' || 'w700' || 'bold' => FontWeight.w700,
  _ => null,
};

/// 可以从外面触发通知的 ChangeNotifier。
class Pinger extends ChangeNotifier {
  void ping() => notifyListeners();
}
