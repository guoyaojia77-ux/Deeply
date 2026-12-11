import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

final wallpaperColorProvider = FutureProvider.autoDispose.family<Color?, String>((ref, path) async {
  try {
    return await wallpaperColor(await File(path).readAsBytes());
  } catch (_) {
    return null;
  }
});

/// Downsample first, then choose the most common color family.
Future<Color?> wallpaperColor(List<int> bytes) async {
  final codec = await ui.instantiateImageCodec(
    bytes is Uint8List ? bytes : Uint8List.fromList(bytes),
    targetWidth: 32,
    targetHeight: 32,
  );
  try {
    final image = (await codec.getNextFrame()).image;
    try {
      final pixels = await image.toByteData();
      if (pixels == null) return null;
      final buckets = <int, List<Color>>{};
      for (var i = 0; i < pixels.lengthInBytes; i += 4) {
        if (pixels.getUint8(i + 3) < 192) continue;
        final color = Color.fromARGB(255, pixels.getUint8(i), pixels.getUint8(i + 1), pixels.getUint8(i + 2));
        final hsl = HSLColor.fromColor(color);
        final key = hsl.saturation < .12 ? 12 : (hsl.hue / 30).floor() % 12;
        (buckets[key] ??= []).add(color);
      }
      if (buckets.isEmpty) return null;
      final dominant = buckets.values.reduce((a, b) => a.length >= b.length ? a : b);
      double mean(double Function(Color) channel) =>
          dominant.fold<double>(0, (sum, color) => sum + channel(color)) / dominant.length;
      return Color.from(alpha: 1, red: mean((c) => c.r), green: mean((c) => c.g), blue: mean((c) => c.b));
    } finally {
      image.dispose();
    }
  } finally {
    codec.dispose();
  }
}
