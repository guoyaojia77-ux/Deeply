import 'package:material_ui/material_ui.dart';

import '../core/appearance.dart';
import '../core/page_backdrop.dart';
import '../core/settings.dart';
import '../core/surface.dart';
import '../core/tokens.dart';
import '../core/widgets.dart';
import '../kernel/slots.dart';

class PreviewChoice extends StatelessWidget {
  const PreviewChoice({
    super.key,
    required this.label,
    required this.selected,
    this.onTap,
    this.onLongPress,
    required this.preview,
    this.aspectRatio = .8,
  });
  final String label;
  final bool selected;
  final VoidCallback? onTap, onLongPress;
  final Widget preview;
  final double aspectRatio;

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final corner = BorderRadius.circular(t.controlCorner);
    return Semantics(
      button: onTap != null,
      selected: selected,
      child: Pressable(
        onTap: onTap,
        onLongPress: onLongPress,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AspectRatio(
              aspectRatio: aspectRatio,
              child: Padding(
                padding: const EdgeInsets.all(2),
                child: DecoratedBox(
                  position: DecorationPosition.foreground,
                  decoration: BoxDecoration(
                    borderRadius: corner,
                    border: Border.all(
                      color: selected && t.lightStrength == 0 ? t.accent : t.sep,
                      width: selected && t.lightStrength == 0 ? 2 : .5,
                    ),
                  ),
                  child: DecoratedBox(
                    decoration: BoxDecoration(borderRadius: corner, boxShadow: t.selectionGlow(selected)),
                    child: ClipRRect(borderRadius: corner, child: preview),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              label,
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: selected ? t.accent : t.label2, fontSize: Tok.captionSize),
            ),
          ],
        ),
      ),
    );
  }
}

class PhonePreview extends StatelessWidget {
  const PhonePreview(this.tokens, {super.key, this.other, this.finish = Finish.plain, this.compareMaterials = false});
  final Tok tokens;
  final Tok? other;
  final Finish finish;
  final bool compareMaterials;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: Stack(
      fit: StackFit.expand,
      children: [
        _phone(tokens),
        if (other case final right?) ClipRect(clipper: const _RightHalf(), child: _phone(right)),
      ],
    ),
  );

  Widget _phone(Tok t) => Stack(
    fit: StackFit.expand,
    children: [
      PageBackdrop(tokens: t, animateLight: false),
      FractionallySizedBox(
        alignment: const Alignment(.2, -.12),
        widthFactor: .72,
        heightFactor: .55,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: [
            Align(alignment: Alignment.centerRight, child: _line(t.userBubble, .65, 7)),
            _line(t.label2.withValues(alpha: .5), .9, 2),
            _line(t.label2.withValues(alpha: .38), 1, 2),
            _line(t.label2.withValues(alpha: .38), .55, 2),
          ],
        ),
      ),
      if (compareMaterials)
        Positioned(
          left: 8,
          right: 8,
          bottom: 1,
          height: 26,
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(t.controlCorner),
              gradient: LinearGradient(
                begin: Alignment.bottomLeft,
                end: Alignment.topRight,
                colors: [t.bg, t.accent, t.aurora[1], t.bg],
                stops: const [0, .43, .47, 1],
              ),
            ),
          ),
        ),
      Positioned(
        left: 6,
        right: 6,
        bottom: 6,
        child: Theme(
          data: buildTheme(t, Tok.bodySize),
          child: FinishBox(
            finish: finish,
            control: FinishControl.composer,
            radius: Tok.chipRadius,
            child: Container(
              height: 13,
              padding: const EdgeInsets.symmetric(horizontal: 4),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(Tok.chipRadius),
                color: finish == Finish.plain ? t.card : null,
                border: finish == Finish.plain && t.lightStrength == 0 ? Border.all(color: t.sep, width: .5) : null,
              ),
              child: Row(
                children: [
                  Expanded(child: _line(t.label3, .48, 2)),
                  Container(
                    width: 5,
                    height: 5,
                    decoration: BoxDecoration(shape: BoxShape.circle, color: t.accent),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ],
  );

  Widget _line(Color color, double width, double height) => FractionallySizedBox(
    alignment: Alignment.centerLeft,
    widthFactor: width,
    child: Container(
      height: height,
      decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(Tok.chipRadius)),
    ),
  );
}

class _RightHalf extends CustomClipper<Rect> {
  const _RightHalf();

  @override
  Rect getClip(Size size) => Rect.fromLTRB(size.width / 2, 0, size.width, size.height);

  @override
  bool shouldReclip(_RightHalf oldClipper) => false;
}

/// High-contrast strokes continue behind the lens so refraction is visible.
class GlassTuningPreview extends StatelessWidget {
  const GlassTuningPreview({super.key});

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    const lensHeight = 56.0;
    return ExcludeSemantics(
      child: IgnorePointer(
        child: ClipRRect(
          borderRadius: BorderRadius.circular(t.controlCorner),
          child: SizedBox(
            height: 96,
            child: Stack(
              fit: StackFit.expand,
              children: [
                DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.bottomLeft,
                      end: Alignment.topRight,
                      colors: [Tok.darkTok.bg, t.accent, Tok.darkTok.bg],
                    ),
                  ),
                ),
                Align(
                  alignment: const Alignment(.46, 0),
                  child: Transform.rotate(
                    angle: .46,
                    child: Container(width: 9, height: 82, color: Tok.white),
                  ),
                ),
                Align(
                  alignment: const Alignment(-.5, -.38),
                  child: Transform.rotate(
                    angle: -.28,
                    child: Container(width: 48, height: 8, color: Tok.white),
                  ),
                ),
                Center(
                  child: FractionallySizedBox(
                    widthFactor: .82,
                    child: FinishBox(
                      radius: lensHeight / 2,
                      control: FinishControl.header,
                      child: const SizedBox(height: lensHeight),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class AppearanceSlider extends StatelessWidget {
  const AppearanceSlider(this.label, this.value, this.onChanged, {super.key, this.max = 1});

  final String label;
  final double value, max;
  final ValueChanged<double>? onChanged;

  String _display(double v) => max == 1 ? '${(v * 100).round()}%' : '${v.round()} dp';

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.rowTitleStyle)),
              Text(_display(value), style: t.rowValueStyle),
            ],
          ),
          Semantics(
            label: label,
            child: StyleBuilder(
              component: StyleComponent.slider,
              builder: (context, style) {
                final slider = Slider(
                  value: value,
                  max: max,
                  divisions: max == 1 ? null : max.toInt(),
                  onChanged: onChanged,
                  semanticFormatterCallback: _display,
                );
                if (style == null) return slider;
                return SliderTheme(
                  data: styledSliderTheme(context, style, SliderTheme.of(context)),
                  child: slider,
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
