import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_tavern/core/appearance.dart';
import 'package:pocket_tavern/core/settings.dart';
import 'package:pocket_tavern/core/tokens.dart';

void main() {
  Tok tok(double light, {bool dark = false}) => Tok.build(
    Palette.values.first,
    Finish.glass,
    dark: dark,
    wallpaper: 'x.jpg',
    appearance: Appearance(wallpaperLight: light),
  );

  test('提亮滑到最左 = 照片原样，没有任何蒙版', () {
    for (final dark in [false, true]) {
      final t = tok(0, dark: dark);
      expect(t.wallpaperVeil, 0);
      expect(t.wallpaperTint.a, 0);
    }
  });

  test('默认位置保持老版本观感（浅 .653 / 深 .68）', () {
    expect(tok(.35).wallpaperTint.a, closeTo(.653, .002));
    expect(tok(.35, dark: true).wallpaperTint.a, closeTo(.68, .002));
  });

  test('滑块单调，最右不超过 .9', () {
    var last = -1.0;
    for (var i = 0; i <= 20; i++) {
      final a = tok(i / 20).wallpaperTint.a;
      expect(a, greaterThanOrEqualTo(last));
      last = a;
    }
    expect(last, closeTo(.9, .002));
  });
}
