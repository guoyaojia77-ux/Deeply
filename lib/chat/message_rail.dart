import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/tokens.dart';
import '../data/models.dart';

const _tickPitch = 9.0;
const _rightInset = 6.0;
const _previewRight = _rightInset + MessageRail.hitWidth + 6;
const _previewDuration = Duration(milliseconds: 120);
const _waveRadius = 5.0;

List<int> userMessageIndices(List<Msg> messages) => [
  for (var i = 0; i < messages.length; i++)
    if (messages[i].role == 'user') i,
];

// 找到第一根对应消息下标 >= message 的刻度。
int railTickAtOrAfter(List<int> indices, int message) {
  var low = 0;
  var high = indices.length;
  while (low < high) {
    final mid = (low + high) ~/ 2;
    if (indices[mid] < message) {
      low = mid + 1;
    } else {
      high = mid;
    }
  }
  return low;
}

({int start, int count}) railWindow(int total, int capacity, int center) {
  final count = math.min(total, capacity);
  return (start: (center - count ~/ 2).clamp(0, total - count), count: count);
}

double railWave(double distance) => (1 + math.cos(math.pi * (distance.abs() / _waveRadius).clamp(0.0, 1.0))) / 2;

// 当前位置的标记在波峰外逐渐恢复，让波峰始终左右对称。
double _locationWeight(double? distance) => distance == null ? 1 : ((distance.abs() - _waveRadius) / 2).clamp(0.0, 1.0);

double railTickWidth({required bool visible, double? distance}) {
  final wave = distance == null ? 0.0 : railWave(distance);
  return 8 + 20 * wave + (visible ? 4 * _locationWeight(distance) : 0);
}

double railPreviewTop(double center, double cardHeight, double viewHeight) =>
    (center - cardHeight / 2).clamp(0.0, math.max(0.0, viewHeight - cardHeight));

double messageAlignmentOffset(double viewport, double top, double bottom) =>
    top + math.max(0.0, viewport - top - bottom) * .2;

typedef MessageSpan = ({int index, double top, double bottom});

// 用已布局的两端估算远处偏移。每次探测后用新的实际尺寸重新计算。
double estimateMessageOffset({
  required int target,
  required MessageSpan first,
  required MessageSpan last,
  required double pixels,
  required double viewport,
  required double alignment,
}) {
  final mean = (last.bottom - first.top) / (last.index - first.index + 1);
  if (target < first.index) {
    final estimate = first.top - (first.index - target) * mean - alignment;
    return math.min(estimate, pixels - viewport / 2);
  }
  final estimate = last.bottom + (target - last.index - 1) * mean - alignment;
  return math.max(estimate, pixels + viewport / 2);
}

typedef RailLocation = ({int first, int last, int center});

typedef _RailPreview = ({String id, int row, String title, String reply});

class MessageRail extends StatefulWidget {
  static const hitWidth = 28.0;

  const MessageRail({
    super.key,
    required this.messages,
    required this.userIndices,
    required this.location,
    required this.userScrolling,
    required this.onSelect,
  });

  final List<Msg> messages;
  final List<int> userIndices;
  final ValueListenable<RailLocation> location;
  final ValueListenable<bool> userScrolling;
  final ValueChanged<String> onSelect;

  @override
  State<MessageRail> createState() => _MessageRailState();
}

class _MessageRailState extends State<MessageRail> with TickerProviderStateMixin {
  late final AnimationController _opacity;
  late final AnimationController _previewAnimation;
  late final Ticker _edgeTicker;
  Timer? _hideTimer;
  int? _pointer;
  int? _selected;
  _RailPreview? _preview;
  var _hover = 0.0;
  var _start = 0;
  var _count = 0;
  var _edge = 0;
  var _lastStep = Duration.zero;

  @override
  void initState() {
    super.initState();
    _opacity = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 150),
      reverseDuration: const Duration(milliseconds: 300),
    );
    _previewAnimation = AnimationController(vsync: this, duration: _previewDuration)
      ..addStatusListener((status) {
        if (status == AnimationStatus.dismissed && _preview != null) {
          setState(() => _preview = null);
        }
      });
    _edgeTicker = createTicker(_scrollEdge);
    widget.userScrolling.addListener(_updateVisibility);
    if (widget.userScrolling.value) _updateVisibility();
  }

  @override
  void didUpdateWidget(MessageRail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.userScrolling != widget.userScrolling) {
      oldWidget.userScrolling.removeListener(_updateVisibility);
      widget.userScrolling.addListener(_updateVisibility);
      _updateVisibility();
    }
    if (_pointer != null && widget.userIndices.length != oldWidget.userIndices.length) {
      _release();
    }
  }

  void _updateVisibility() {
    _hideTimer?.cancel();
    if (_pointer != null || widget.userScrolling.value) {
      _opacity.forward();
    } else {
      // 停下后留一会儿，没人碰就渐隐
      _hideTimer = Timer(const Duration(milliseconds: 1500), _opacity.reverse);
    }
  }

  void _select(double y) {
    _hover = (y / _tickPitch - .5).clamp(0.0, _count - 1.0);
    final selected = _start + _hover.round();
    if (_selected == selected) return;
    if (_selected != null) HapticFeedback.selectionClick();
    _selected = selected;
    final index = widget.userIndices[selected];
    final message = widget.messages[index];
    final next = index + 1 < widget.messages.length ? widget.messages[index + 1] : null;
    final title = _singleLine(message.content);
    _preview = (
      id: message.id,
      row: selected - _start,
      title: title.isNotEmpty
          ? title
          : message.files.isNotEmpty
          ? '文件：${message.files.first.name}'
          : message.images.isNotEmpty
          ? '图片'
          : title,
      reply: next != null && next.role == 'assistant' ? _singleLine(next.content) : '',
    );
  }

  String _singleLine(String text) => text.replaceAll(RegExp(r'\s+'), ' ').trim();

  void _updateEdge(double y) {
    final edge = y < _tickPitch
        ? -1
        : y > (_count - 1) * _tickPitch
        ? 1
        : 0;
    if (edge == _edge) return;
    _edge = edge;
    _edgeTicker.stop();
    _lastStep = Duration.zero;
    if (edge != 0 && _count < widget.userIndices.length) _edgeTicker.start();
  }

  void _scrollEdge(Duration elapsed) {
    if (elapsed - _lastStep < const Duration(milliseconds: 75)) return;
    _lastStep = elapsed;
    final next = (_start + _edge).clamp(0, widget.userIndices.length - _count);
    if (next == _start) {
      _edgeTicker.stop();
      return;
    }
    setState(() {
      _start = next;
      _select((_hover + .5) * _tickPitch);
    });
  }

  void _release({bool jump = false}) {
    final id = _preview?.id;
    setState(() {
      _pointer = null;
      _selected = null;
    });
    _edge = 0;
    _edgeTicker.stop();
    _previewAnimation.reverse();
    if (jump && id != null) widget.onSelect(id);
    _updateVisibility();
  }

  @override
  void dispose() {
    widget.userScrolling.removeListener(_updateVisibility);
    _hideTimer?.cancel();
    _edgeTicker.dispose();
    _previewAnimation.dispose();
    _opacity.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final total = widget.userIndices.length;
    return LayoutBuilder(
      builder: (context, constraints) {
        final capacity = (constraints.maxHeight / _tickPitch).floor();
        // 只有一句也给刻度：滑一下就出现，点一下就跳过去
        if (total < 1 || capacity < 1) return const SizedBox.shrink();
        return ValueListenableBuilder(
          valueListenable: widget.location,
          builder: (context, location, _) {
            final window = railWindow(total, capacity, location.center);
            final count = window.count;
            final start = _pointer == null ? window.start : _start.clamp(0, total - count);
            final height = count * _tickPitch;
            final top = (constraints.maxHeight - height) / 2;
            final peak = _pointer == null ? null : _hover;
            final preview = _preview;

            return Stack(
              clipBehavior: Clip.none,
              children: [
                Positioned(
                  top: top,
                  right: _rightInset,
                  width: MessageRail.hitWidth,
                  height: height,
                  child: IgnorePointer(
                    child: FadeTransition(
                      // 上下滑就出现（刻度是平的，按住才起波峰），停下一会儿渐隐
                      opacity: _opacity,
                      child: RepaintBoundary(
                        child: CustomPaint(painter: _RailPainter(t, start, count, location, peak)),
                      ),
                    ),
                  ),
                ),
                Positioned(
                  top: top,
                  right: 0,
                  width: MessageRail.hitWidth,
                  height: height,
                  child: AnimatedBuilder(
                    animation: _opacity,
                    child: Listener(
                      behavior: HitTestBehavior.opaque,
                      onPointerDown: (event) {
                        if (_pointer != null) return;
                        setState(() {
                          _pointer = event.pointer;
                          _start = start;
                          _count = count;
                          _select(event.localPosition.dy);
                        });
                        _previewAnimation.forward();
                        _updateVisibility();
                      },
                      onPointerMove: (event) {
                        if (_pointer != event.pointer) return;
                        setState(() => _select(event.localPosition.dy));
                        _updateEdge(event.localPosition.dy);
                      },
                      onPointerUp: (event) {
                        if (_pointer == event.pointer) _release(jump: true);
                      },
                      onPointerCancel: (event) {
                        if (_pointer == event.pointer) _release();
                      },
                    ),
                    // 隐着的时候不挡消息右边的点按
                    builder: (context, child) =>
                        IgnorePointer(ignoring: _opacity.value == 0 && _pointer == null, child: child),
                  ),
                ),
                if (preview != null && constraints.maxWidth > _previewRight)
                  Positioned.fill(
                    right: _previewRight,
                    child: IgnorePointer(
                      child: TweenAnimationBuilder<double>(
                        tween: Tween(end: top + (preview.row + .5) * _tickPitch),
                        duration: _previewDuration,
                        curve: Curves.easeOut,
                        builder: (context, center, child) => CustomSingleChildLayout(
                          delegate: _PreviewLayout(center: center, width: math.min(constraints.maxWidth * .62, 300)),
                          child: child,
                        ),
                        child: FadeTransition(
                          opacity: _previewAnimation,
                          child: ScaleTransition(
                            alignment: Alignment.centerRight,
                            scale: _previewAnimation.drive(Tween(begin: .96, end: 1.0)),
                            child: _PreviewCard(tokens: t, preview: preview),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            );
          },
        );
      },
    );
  }
}

class _PreviewLayout extends SingleChildLayoutDelegate {
  const _PreviewLayout({required this.center, required this.width});

  final double center;
  final double width;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints.tightFor(width: math.min(constraints.maxWidth, width)).copyWith(maxHeight: constraints.maxHeight);

  @override
  Offset getPositionForChild(Size size, Size childSize) =>
      Offset(size.width - childSize.width, railPreviewTop(center, childSize.height, size.height));

  @override
  bool shouldRelayout(_PreviewLayout oldDelegate) => center != oldDelegate.center || width != oldDelegate.width;
}

class _PreviewCard extends StatelessWidget {
  const _PreviewCard({required this.tokens, required this.preview});

  final Tok tokens;
  final _RailPreview preview;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(13),
    decoration: BoxDecoration(
      color: tokens.card,
      borderRadius: BorderRadius.circular(tokens.controlCorner),
      boxShadow: tokens.floatingShadow,
    ),
    child: SingleChildScrollView(
      primary: false,
      physics: const NeverScrollableScrollPhysics(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            preview.title,
            style: TextStyle(color: tokens.label, fontSize: Tok.actionSize, fontWeight: FontWeight.w600),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          if (preview.reply.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              preview.reply,
              style: TextStyle(color: tokens.label2, fontSize: Tok.captionSize, height: 1.5),
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ],
      ),
    ),
  );
}

class _RailPainter extends CustomPainter {
  const _RailPainter(this.tokens, this.start, this.count, this.location, this.peak);

  final Tok tokens;
  final int start, count;
  final RailLocation location;
  final double? peak;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    final right = size.width - 1;
    for (var i = 0; i < count; i++) {
      final tick = start + i;
      final visible = tick >= location.first && tick <= location.last;
      final distance = peak == null ? null : i - peak!;
      final base = visible ? Color.lerp(tokens.label3, tokens.label2, _locationWeight(distance))! : tokens.label3;
      paint.color = distance == null ? base : Color.lerp(base, tokens.label, railWave(distance))!;
      final width = railTickWidth(visible: visible, distance: distance);
      final y = (i + .5) * _tickPitch;
      canvas.drawLine(Offset(right - width + 2, y), Offset(right, y), paint);
    }
  }

  @override
  bool shouldRepaint(_RailPainter oldDelegate) =>
      tokens != oldDelegate.tokens ||
      start != oldDelegate.start ||
      count != oldDelegate.count ||
      location != oldDelegate.location ||
      peak != oldDelegate.peak;
}

class MessageJumpFlash extends StatelessWidget {
  const MessageJumpFlash({super.key, required this.onEnd, required this.child});

  final VoidCallback onEnd;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: const Duration(milliseconds: 1200),
      onEnd: onEnd,
      child: child,
      builder: (context, progress, child) {
        const peak = .125;
        final alpha = progress < peak
            ? Curves.easeOut.transform(progress / peak)
            : 1 - Curves.easeOut.transform((progress - peak) / (1 - peak));
        return DecoratedBox(
          decoration: BoxDecoration(
            color: t.fill2.withValues(alpha: alpha),
            borderRadius: BorderRadius.circular(t.controlCorner),
          ),
          child: child,
        );
      },
    );
  }
}
