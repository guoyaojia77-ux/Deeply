import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/tokens.dart';
import '../data/characters.dart';
import '../pets/pet_pack.dart';
import '../pets/pet_view.dart';

/// 角色头像：有图用图，没图用名字首字 + 一个由名字决定的柔和底色。
class CharAvatar extends ConsumerWidget {
  const CharAvatar({super.key, required this.ch, this.size = 40});
  final Character? ch;
  final double size;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Tok.of(context);
    final path = ch?.avatar;
    final radius = BorderRadius.circular(size <= 40 ? t.controlCorner : t.cardCorner);
    if (path != null && File(path).existsSync()) {
      return ClipRRect(
        borderRadius: radius,
        child: Image.file(
          File(path),
          width: size,
          height: size,
          fit: BoxFit.cover,
          alignment: const Alignment(0, -.6), // 角色卡多是竖图，脸在上半
          cacheWidth: (size * MediaQuery.devicePixelRatioOf(context)).round(),
          gaplessPlayback: true,
        ),
      );
    }
    final name = ch?.name.trim() ?? '';
    final tint = Tok.avatarTints[name.hashCode.abs() % Tok.avatarTints.length];
    final petId = ch?.pet == null ? null : resolvePetId(ch!.pet!);
    final pet = petId == null || isSisiId(petId) ? null : ref.watch(petPackProvider(petId)).value;
    if (pet != null) {
      return Container(
        width: size,
        height: size,
        decoration: BoxDecoration(color: t.dark ? Color.lerp(tint, Tok.black, .62) : tint, borderRadius: radius),
        clipBehavior: Clip.antiAlias,
        child: PackStill(pack: pet, size: size),
      );
    }
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: t.dark ? Color.lerp(tint, Tok.black, .62) : tint, borderRadius: radius),
      child: Text(
        name.isEmpty ? '?' : name.characters.first,
        style: TextStyle(
          fontSize: size <= 32
              ? Tok.captionSize
              : size <= 48
              ? Tok.bodySize
              : Tok.titleSize,
          fontWeight: FontWeight.w500,
          color: t.label.withValues(alpha: .78),
        ),
      ),
    );
  }
}
