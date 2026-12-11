import 'package:material_ui/material_ui.dart';

import '../core/tokens.dart';
import '../core/widgets.dart';

/// 底部主操作，全宽胶囊。
class PrimaryPill extends StatelessWidget {
  const PrimaryPill({super.key, required this.label, this.onTap, this.busy = false, this.danger = false});

  final String label;
  final VoidCallback? onTap;
  final bool busy, danger;

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final enabled = onTap != null && !busy;
    return Semantics(
      button: true,
      enabled: enabled,
      child: Pressable(
        onTap: enabled ? onTap : null,
        child: AnimatedContainer(
          duration: t.motion ? const Duration(milliseconds: 140) : Duration.zero,
          width: double.infinity,
          constraints: const BoxConstraints(minHeight: Tok.modelPillHeight),
          padding: const EdgeInsets.symmetric(horizontal: Tok.rowInset, vertical: 10),
          decoration: BoxDecoration(
            color: enabled ? (danger ? t.seal : t.accent) : t.fill2,
            borderRadius: BorderRadius.circular(Tok.chipRadius),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (busy) ...[
                SizedBox.square(
                  dimension: Tok.captionSize,
                  child: CircularProgressIndicator(strokeWidth: 1.5, color: t.accent),
                ),
                const SizedBox(width: 8),
              ],
              Flexible(
                child: Text(
                  label,
                  textAlign: TextAlign.center,
                  style: t.fieldStyle.copyWith(
                    fontWeight: FontWeight.w500,
                    color: enabled ? (danger ? Tok.white : t.onAccent) : t.label3,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
