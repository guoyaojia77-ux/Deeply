import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

/// Refracts the rendered backdrop while leaving the control itself sharp.
class LiquidGlassBackdrop extends StatefulWidget {
  const LiquidGlassBackdrop({
    super.key,
    required this.corners,
    required this.frost,
    required this.refraction,
    required this.dispersion,
    required this.bevel,
    required this.fallback,
    required this.fallbackEnabled,
    required this.child,
  });

  final BorderRadius corners;
  final double frost;
  final double refraction, dispersion, bevel;
  final ui.ImageFilter fallback;
  final bool fallbackEnabled;
  final Widget child;

  @override
  State<LiquidGlassBackdrop> createState() => _LiquidGlassBackdropState();
}

class _LiquidGlassBackdropState extends State<LiquidGlassBackdrop> {
  static Future<ui.FragmentProgram>? _sharedProgram;
  ui.FragmentProgram? _program;
  ui.FragmentShader? _shader;
  ui.ImageFilter? _refractionFilter;
  (BorderRadius, double, double, double, double)? _shaderInputs;

  @override
  void initState() {
    super.initState();
    if (ui.ImageFilter.isShaderFilterSupported) _loadShader();
  }

  Future<void> _loadShader() async {
    try {
      final program = await (_sharedProgram ??= ui.FragmentProgram.fromAsset('shaders/liquid_glass.frag'));
      if (!mounted) return;
      setState(() => _program = program);
    } catch (error) {
      // Keep the frosted backdrop when a device cannot load the shader.
      debugPrint('Liquid Glass shader unavailable: $error');
    }
  }

  @override
  void dispose() {
    _shader?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final program = _program;
    final corners = widget.corners;
    final pixelRatio = MediaQuery.devicePixelRatioOf(context);
    final inputs = (corners, pixelRatio, widget.refraction, widget.dispersion, widget.bevel);
    if (program != null && inputs != _shaderInputs) {
      // A different shader instance makes Flutter invalidate the filter layer
      // when a slider changes, and keeps the uniforms of older layers intact.
      final shader = program.fragmentShader()
        ..setFloat(2, corners.topLeft.x)
        ..setFloat(3, corners.topRight.x)
        ..setFloat(4, corners.bottomRight.x)
        ..setFloat(5, corners.bottomLeft.x)
        ..setFloat(6, pixelRatio)
        ..setFloat(7, widget.refraction)
        ..setFloat(8, widget.dispersion)
        ..setFloat(9, widget.bevel);
      _shader?.dispose();
      _shader = shader;
      _shaderInputs = inputs;
      _refractionFilter = ui.ImageFilter.shader(shader, filterQuality: ui.FilterQuality.low);
    }
    final refraction = _refractionFilter;
    if (refraction == null) {
      return BackdropFilter(
        enabled: widget.fallbackEnabled,
        filter: widget.fallback,
        child: widget.child,
      );
    }
    final lens = BackdropFilter(
      filter: refraction,
      child: widget.child,
    );
    // The refractor must capture the clipped lens bounds, rather than the
    // processing texture expanded by a Gaussian within a composed filter.
    final sigma = widget.frost;
    return sigma == 0
        ? lens
        : BackdropFilter(
            filter: ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma, tileMode: TileMode.clamp),
            child: lens,
          );
  }
}
