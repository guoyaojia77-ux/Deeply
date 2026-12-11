import 'dart:io';
import 'dart:math';
import 'dart:ui';

import 'package:material_ui/material_ui.dart';

import 'light_motion.dart';
import 'tokens.dart';

FileImage wallpaperImage(String path) => FileImage(File(path));

/// 首页、对话、抽屉和设置共用的背景。
class PageBackdrop extends StatelessWidget {
  const PageBackdrop({
    super.key,
    required this.tokens,
    this.overlay = false,
    this.animateLight = true,
    this.borderRadius,
    this.child,
  });

  final Tok tokens;
  final bool overlay;
  final bool animateLight;
  final BorderRadius? borderRadius;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final t = tokens;
    final image = t.bgImage;
    final blur = t.appearance.wallpaperBlur * 24;
    // 有壁纸时，底色和光晕都算「蒙在照片上的一层」，跟着提亮滑块一起归零。
    final veil = image != null && !overlay ? t.wallpaperVeil.clamp(0.0, 1.0) : 1.0;
    final phase = animateLight && t.motion ? LightMotion.of(context)?.phase : null;
    final background = RepaintBoundary(
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (!overlay) ColoredBox(color: t.bg),
          if (image != null && !overlay)
            ClipRect(
              child: ImageFiltered(
                enabled: blur > 0,
                imageFilter: ImageFilter.blur(sigmaX: blur, sigmaY: blur, tileMode: TileMode.clamp),
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final zoom = t.appearance.wallpaperZoom;
                    return OverflowBox(
                      alignment: t.wallpaperAlignment,
                      maxWidth: constraints.maxWidth * zoom,
                      maxHeight: constraints.maxHeight * zoom,
                      child: Image(
                        image: wallpaperImage(image),
                        width: constraints.maxWidth * zoom,
                        height: constraints.maxHeight * zoom,
                        fit: BoxFit.cover,
                        alignment: t.wallpaperAlignment,
                        gaplessPlayback: true,
                        frameBuilder: (context, child, frame, _) => frame == null || veil <= 0
                            ? child
                            : Stack(
                                fit: StackFit.expand,
                                children: [
                                  child,
                                  ColoredBox(color: t.wallpaperTint),
                                ],
                              ),
                        errorBuilder: (_, _, _) => const SizedBox.shrink(),
                      ),
                    );
                  },
                ),
              ),
            ),
          if (t.appearance.wash > 0 && veil > 0)
            CustomPaint(painter: _Wash(t.wash, t.appearance.wash * (overlay || image != null ? .3 : 1) * veil)),
          if (t.lightStrength > 0 && veil > 0)
            RepaintBoundary(child: CustomPaint(painter: _Ambient(t.ambientLights, (overlay ? .5 : 1) * veil, phase))),
        ],
      ),
    );
    final body = child == null
        ? background
        : Stack(
            fit: StackFit.passthrough,
            children: [
              Positioned.fill(child: background),
              child!,
            ],
          );
    return borderRadius == null ? body : ClipRRect(borderRadius: borderRadius!, child: body);
  }
}

class _Ambient extends CustomPainter {
  _Ambient(this.colors, this.strength, this.phase) : super(repaint: phase);
  final List<Color> colors;
  final double strength;
  final ValueNotifier<double>? phase;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rect = Offset.zero & size;
    final angle = (phase?.value ?? 0) * 2 * pi;
    for (var i = 0; i < colors.length; i++) {
      final direction = i == 0 ? 1 : -1;
      final color = colors[i];
      canvas.drawRect(
        rect,
        Paint()
          ..shader = RadialGradient(
            center: Alignment(direction * (-.65 + .27 * cos(angle)), direction * (-.72 + .22 * sin(angle))),
            radius: size.longestSide / size.shortestSide * .62,
            colors: [
              color.withValues(alpha: color.a * strength),
              color.withValues(alpha: 0),
            ],
          ).createShader(rect),
      );
    }
  }

  @override
  bool shouldRepaint(_Ambient old) =>
      old.colors[0] != colors[0] || old.colors[1] != colors[1] || old.strength != strength || old.phase != phase;
}

class _Wash extends CustomPainter {
  const _Wash(this.colors, this.strength);
  final List<Color> colors;
  final double strength;
  static const _centers = [Alignment(-1.1, -.95), Alignment(1.12, 1.02), Alignment(1.15, -.35)];

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rect = Offset.zero & size;
    for (var i = 0; i < colors.length; i++) {
      final color = colors[i];
      canvas.drawRect(
        rect,
        Paint()
          ..shader = RadialGradient(
            center: _centers[i],
            radius: size.longestSide / size.shortestSide * .65,
            colors: [
              color.withValues(alpha: color.a * strength),
              color.withValues(alpha: 0),
            ],
          ).createShader(rect),
      );
    }
  }

  @override
  bool shouldRepaint(_Wash old) => old.colors != colors || old.strength != strength;
}
