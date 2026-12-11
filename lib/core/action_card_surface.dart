import 'package:material_ui/material_ui.dart';

import 'tokens.dart';
import 'widgets.dart';

class ActionCardSurface extends StatelessWidget {
  const ActionCardSurface({
    super.key,
    required this.title,
    required this.icon,
    required this.children,
    required this.saveLabel,
    this.onSave,
    this.saveIcon = Icons.add_rounded,
    this.hideSave = false,
    this.prominent = false,
  });

  final String title;
  final IconData icon;
  final List<Widget> children;
  final String saveLabel;
  final VoidCallback? onSave;
  final IconData? saveIcon;
  final bool hideSave, prominent;

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 8),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: t.card,
        borderRadius: BorderRadius.circular(t.cardCorner),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: Tok.smallIconSize, color: t.label2),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: Tok.bodySize,
                    color: t.label,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
          ...children,
          if (!hideSave) ...[
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerRight,
              child: prominent && onSave != null
                  ? PrimaryButton(label: saveLabel, icon: saveIcon, onTap: onSave)
                  : SecondaryButton(label: saveLabel, icon: onSave == null ? null : saveIcon, onTap: onSave),
            ),
          ],
        ],
      ),
    );
  }
}
