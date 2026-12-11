import 'dart:math';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import 'appearance.dart';
import 'light_motion.dart';
import 'liquid_glass.dart';
import 'settings.dart';
import 'tokens.dart';

/// 控件轮廓负责约束模糊、着色和光照。
class FinishBox extends StatelessWidget {
  const FinishBox({
    super.key,
    required this.child,
    this.radius = 0,
    this.borderRadius,
    this.control = FinishControl.sheet,
    this.finish,
    this.opaque = false,
  });
  final Widget child;
  final double radius;
  final BorderRadius? borderRadius;
  final FinishControl control;
  final Finish? finish;
  // 已有实色底的卡片沿用原来的底色。
  final bool opaque;

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final material = finish ?? t.finish;
    final plain = material == Finish.plain;
    if ((plain || opaque) && t.lightStrength == 0) return child;
    final r = borderRadius ?? BorderRadius.circular(radius);
    final tuning = t.appearance.tuning(control).over(t.materialDefaults(material));
    // 玻璃是「全局材质」：选了玻璃，每一种控件（含侧边栏、面板）都走同一套折射玻璃。
    // 以前这里只白名单了顶栏/输入栏/标签三种，侧边栏和面板永远是普通模糊——这是「玻璃没全局」的根因。
    // 某个控件不想要折射，用该控件的调校把 refraction 调到 0，而不是在这里写死。
    final lens = material == Finish.glass && !opaque;
    final highContrast = lens && MediaQuery.highContrastOf(context);
    Widget body = child;
    if (!plain && !opaque) {
      final sigma = tuning.blur! * 40;
      final filter = ui.ImageFilter.compose(
        outer: ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
        inner: const ui.ColorFilter.matrix([
          1.55118, -.50064, -.05054, 0, 0,
          -.14882, 1.19936, -.05054, 0, 0,
          -.14882, -.50064, 1.64946, 0, 0,
          0, 0, 0, 1, 0,
        ]),
      );
      final tinted = ColoredBox(
        color: highContrast
            ? t.card
            : lens
            ? t.liquidGlassTint(tuning.opacity!)
            : t.finishTint(control, tuning.opacity!),
        child: material == Finish.acrylic
            ? CustomPaint(painter: const _Grain(), child: body)
            : body,
      );
      body = ClipRRect(
        borderRadius: r,
        child: highContrast
            ? tinted
            : lens
            ? LiquidGlassBackdrop(
                corners: r,
                frost: tuning.blur! * 8,
                refraction: tuning.refraction!,
                dispersion: tuning.dispersion!,
                bevel: tuning.bevel!,
                fallback: filter,
                fallbackEnabled: sigma > 0,
                child: tinted,
              )
            : BackdropFilter(enabled: sigma > 0, filter: filter, child: tinted),
      );
    }
    if (lens && tuning.border! > 0) {
      final edge = tuning.border!;
      body = CustomPaint(
        foregroundPainter: _LightEdge(
          r,
          t.glassRim.withValues(alpha: t.glassRim.a * edge),
          t.rimSide.withValues(alpha: t.rimSide.a * edge),
          t.glassRim.withValues(alpha: t.glassRim.a * edge * .46),
          null,
        ),
        child: body,
      );
    }
    if (t.lightStrength > 0) {
      if (!lens) {
        body = SurfaceLight(corners: r, strength: plain ? .54 : 1, edge: tuning.border!, child: body);
      }
      if (control == FinishControl.composer && !opaque) {
        body = PressLight(corners: r, child: body);
      }
    }
    final shadow = tuning.shadow! * (plain ? .45 : 1);
    return DecoratedBox(
      decoration: BoxDecoration(borderRadius: r, boxShadow: [if (shadow > 0) t.finishShadow(control, shadow)]),
      child: body,
    );
  }
}

class SurfaceLight extends StatelessWidget {
  const SurfaceLight({super.key, required this.corners, this.strength = 1, this.edge = 1, required this.child});
  final BorderRadius corners;
  final double strength, edge;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final amount = t.lightStrength * strength;
    if (amount == 0) return child;
    Color lit(Color color, [double scale = 1]) => color.withValues(alpha: color.a * amount * scale);
    final tilt = t.motion ? LightMotion.of(context)?.tilt : null;
    return Stack(
      fit: StackFit.passthrough,
      children: [
        CustomPaint(
          foregroundPainter: _Volume(corners, lit(t.volumeLight), lit(t.volumeShade), lit(t.refractionLight)),
          child: child,
        ),
        if (edge > 0)
          Positioned.fill(
            child: IgnorePointer(
              child: RepaintBoundary(
                child: CustomPaint(
                  painter: _LightEdge(
                    corners,
                    lit(t.rimLight, edge),
                    lit(t.rimSide, edge),
                    lit(t.rimBounce, edge),
                    tilt,
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _LightEdge extends CustomPainter {
  _LightEdge(this.corners, this.peak, this.side, this.bounce, this.tilt) : super(repaint: tilt);

  final BorderRadius corners;
  final Color peak, side, bounce;
  final ValueNotifier<double>? tilt;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.shortestSide < 1) return;
    final rect = Offset.zero & size;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..shader = SweepGradient(
        colors: [peak, side, bounce, side, peak],
        stops: const [0, .25, .5, .75, 1],
        transform: GradientRotation(-pi / 2 - 35 * pi / 180 + (tilt?.value ?? 0)),
      ).createShader(rect);
    canvas.drawRRect(corners.toRRect(rect).deflate(.5), paint);
  }

  @override
  bool shouldRepaint(_LightEdge old) =>
      corners != old.corners || peak != old.peak || side != old.side || bounce != old.bounce || tilt != old.tilt;
}

class _Volume extends CustomPainter {
  const _Volume(this.corners, this.light, this.shade, this.refraction);
  final BorderRadius corners;
  final Color light, shade, refraction;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rect = Offset.zero & size;
    final outline = corners.toRRect(rect);
    final clear = light.withValues(alpha: 0);
    final thickness = min(7.0, size.shortestSide / 4);
    canvas.drawDRRect(
      outline,
      outline.deflate(thickness),
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            refraction,
            refraction.withValues(alpha: refraction.a * .16),
            refraction,
          ],
          stops: const [0, .55, 1],
        ).createShader(rect),
    );
    canvas.drawRRect(
      outline,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [light, clear, clear, shade],
          stops: const [0, .35, .96, 1],
        ).createShader(rect),
    );
  }

  @override
  bool shouldRepaint(_Volume old) =>
      corners != old.corners || light != old.light || shade != old.shade || refraction != old.refraction;
}

/// 被动观察按压，保留控件原有的点击、拖动和长按判定。
class PressLight extends StatefulWidget {
  const PressLight({super.key, required this.child, this.corners});
  final Widget child;
  final BorderRadius? corners;

  @override
  State<PressLight> createState() => _PressLightState();
}

class _PressLightState extends State<PressLight> with SingleTickerProviderStateMixin {
  late final _animation = AnimationController(vsync: this, duration: const Duration(milliseconds: 460));
  Offset _position = Offset.zero;

  @override
  void dispose() {
    _animation.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).extension<Tok>();
    if (t == null || t.lightStrength == 0 || !t.motion || MediaQuery.disableAnimationsOf(context)) {
      return widget.child;
    }
    final motion = LightMotion.of(context);
    return Listener(
      onPointerDown: (event) {
        if (motion?.active == false) return;
        _position = event.localPosition;
        _animation.forward(from: 0);
      },
      child: Stack(
        fit: StackFit.passthrough,
        children: [
          widget.child,
          Positioned.fill(
            child: IgnorePointer(
              child: RepaintBoundary(
                child: CustomPaint(
                  painter: _PressGlow(
                    this,
                    widget.corners ?? BorderRadius.circular(t.controlCorner),
                    t.pressLight.withValues(alpha: t.pressLight.a * t.lightStrength),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _PressGlow extends CustomPainter {
  _PressGlow(this.state, this.corners, this.color) : super(repaint: state._animation);
  final _PressLightState state;
  final BorderRadius corners;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final time = state._animation.value;
    if (!state._animation.isAnimating || size.isEmpty || time >= 1) return;
    final radius = ui.lerpDouble(8, size.longestSide * .65 + 8, Curves.easeOutCubic.transform(time))!;
    final rect = Offset.zero & size;
    final path = Path()..addRRect(corners.toRRect(rect));
    canvas.drawPath(
      path,
      Paint()
        ..shader = ui.Gradient.radial(state._position, radius, [
          color.withValues(alpha: color.a * (1 - time)),
          color.withValues(alpha: 0),
        ]),
    );
  }

  @override
  bool shouldRepaint(_PressGlow old) => corners != old.corners || color != old.color;
}

class _Grain extends CustomPainter {
  const _Grain();

  static ui.Image _makeTile() {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    final random = Random(47);
    final paint = Paint()..isAntiAlias = false;
    for (var y = 0; y < 64; y++) {
      for (var x = 0; x < 64; x++) {
        paint.color = (random.nextBool() ? Tok.white : Tok.black).withValues(alpha: random.nextDouble() * .03);
        canvas.drawRect(Rect.fromLTWH(x.toDouble(), y.toDouble(), 1, 1), paint);
      }
    }
    final picture = recorder.endRecording();
    final tile = picture.toImageSync(64, 64);
    picture.dispose();
    return tile;
  }

  static final _tile = _makeTile();
  static final _shader = ui.ImageShader(_tile, TileMode.repeated, TileMode.repeated, Matrix4.identity().storage);

  @override
  void paint(Canvas canvas, Size size) => canvas.drawRect(Offset.zero & size, Paint()..shader = _shader);

  @override
  bool shouldRepaint(_Grain old) => false;
}

Border? finishBorder(Tok t) =>
    t.finish == Finish.plain && t.lightStrength == 0 ? Border.all(color: t.sep, width: .5) : null;
