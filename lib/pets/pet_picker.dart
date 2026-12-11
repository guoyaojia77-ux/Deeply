import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/settings.dart';
import '../core/tokens.dart';
import '../core/widgets.dart';
import 'pet_pack.dart';
import 'pet_view.dart';

/// 给角色挑一个 Q 版形象：横向一排，第一个是「不用」（跟随宠物设置）。
class PetPicker extends ConsumerWidget {
  const PetPicker({super.key, required this.value, required this.onChanged});
  final String? value;
  final ValueChanged<String?> onChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Tok.of(context);
    final list = ref.watch(petListProvider).value ?? const <PetInfo>[];
    final motion = ref.watch(settingsProvider.select((s) => s.motion));

    Widget tile(String? id, String name, Widget art) {
      final on = id == value;
      return Pressable(
        onTap: () => onChanged(id),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          width: 76,
          margin: const EdgeInsets.only(right: 8),
          padding: const EdgeInsets.symmetric(vertical: 8),
          decoration: BoxDecoration(
            color: on ? t.fill2 : Colors.transparent,
            borderRadius: BorderRadius.circular(t.controlCorner),
            border: Border.all(
              color: on && t.lightStrength == 0 ? t.label.withValues(alpha: .5) : t.sep,
              width: on && t.lightStrength == 0 ? 1.2 : .5,
            ),
            boxShadow: t.selectionGlow(on),
          ),
          child: Column(
            children: [
              SizedBox(height: 56, child: Center(child: art)),
              Text(
                name,
                style: TextStyle(fontSize: Tok.captionSize, color: t.label),
              ),
            ],
          ),
        ),
      );
    }

    return SizedBox(
      height: 92,
      child: ListView(
        scrollDirection: Axis.horizontal,
        children: [
          tile(null, '不用', Icon(Icons.block_rounded, size: 26, color: t.label3)),
          for (final p in list)
            tile(
              p.id,
              p.name,
              PetView(id: p.id, act: 'idle', height: isSisiId(p.id) ? 44 : 56, motion: motion, dark: t.dark),
            ),
        ],
      ),
    );
  }
}
