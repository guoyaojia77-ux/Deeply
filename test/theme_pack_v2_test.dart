import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pocket_tavern/core/appearance.dart';
import 'package:pocket_tavern/core/settings.dart';
import 'package:pocket_tavern/core/tokens.dart';
import 'package:pocket_tavern/ext/theme_pack.dart';

void main() {
  test('v2 主题往返保留明暗色槽、外观设置和壁纸，删除后可以撤销', () async {
    final dir = await Directory.systemTemp.createTemp('deeply-theme-test-');
    addTearDown(() => dir.delete(recursive: true));
    final store = ThemeStore(Directory('${dir.path}/source'), {});
    final wallpaper = await File('${dir.path}/wallpaper.png').writeAsBytes([1, 2, 3]);
    final settings = AppSettings(
      palette: Palette.titanium,
      finish: Finish.acrylic,
      themeMode: ThemeMode.dark,
      aurora: true,
      motion: false,
      fontSize: 18,
      appearance: Appearance.fromJson({
        'light': 'bright',
        'washStrength': .27,
        'material': {'blur': .3, 'refraction': 91, 'dispersion': 0, 'bevel': 48},
        'controls': {
          'composer': {'opacity': .64},
        },
        'wallpaperX': .3,
        'wallpaperY': .7,
        'wallpaperZoom': 2.4,
        'wallpaperBlur': .2,
        'wallpaperLight': .45,
        'wallpaperOn': false,
        'followWallpaper': true,
        'accent': 0x994466,
        'roundness': .8,
        'icons': 'future-icons',
        'replyStyle': {'preset': 'page'},
      }),
    );
    Tok builtin(bool dark) => Tok.build(settings.palette, settings.finish, dark: dark, wallpaper: wallpaper.path);
    final light = builtin(false);
    final dark = builtin(true);
    final saved = await store.saveLook('海盐', settings, light.asScheme(), dark.asScheme());
    final reopened = ThemeStore(store.dir, {});
    await reopened.reload();
    expect(reopened.packs[saved.id]?.look?.appearance.toJson(), settings.appearance.toJson());

    await reopened.rename(saved.id, '海盐二号');
    final exported = await reopened.exportZip(saved.id);
    final target = ThemeStore(Directory('${dir.path}/target'), {});
    final imported = await target.importZip(exported);
    final copy = await target.importZip(exported);
    expect(copy.id, isNot(imported.id));
    expect(imported.name, '海盐二号');
    expect(imported.light.background, imported.dark.background);
    expect(await File(imported.light.background!).readAsBytes(), [1, 2, 3]);

    final applied = imported.apply(const AppSettings());
    expect(applied.themeMode, ThemeMode.dark);
    expect(applied.finish, Finish.acrylic);
    expect(applied.fontSize, 18);
    expect(applied.aurora, isTrue);
    expect(applied.motion, isFalse);
    expect(applied.appearance.toJson(), settings.appearance.toJson());
    expect(applied.appearance.light, LightFeel.bright);
    expect(applied.appearance.wallpaperZoom, 2.4);
    expect(applied.appearance.tuning(FinishControl.composer).blur, .3);
    expect(applied.appearance.tuning(FinishControl.composer).opacity, .64);
    expect(applied.appearance.tuning(FinishControl.composer).refraction, 91);
    expect(applied.appearance.tuning(FinishControl.composer).dispersion, 0);
    expect(applied.appearance.tuning(FinishControl.composer).bevel, 48);
    final result = Tok.forSettings(applied, target.packs, dark: true);
    expect(result.accent, const Color(0xff994466));
    expect(result.bgImage, isNull);
    expect(result.bg, dark.bg);
    expect(result.cardCorner, greaterThan(Tok.cardRadius));

    await target.remove(imported.id);
    expect(target.packs, isNot(contains(imported.id)));
    await target.undoRemove(imported.id);
    expect(target.packs[imported.id]?.name, '海盐二号');
    expect(await File(target.packs[imported.id]!.light.background!).exists(), isTrue);
  });

  test('老主题只换原有参数，并接受缺少深色方案的清单', () {
    final pack = parseTheme(
      {
        'light': {'bg': '#EEF2FF', 'label': '#222222', 'accent': '#4455AA'},
        'finish': 'glass',
      },
      id: 'legacy',
      dir: '.',
    );
    final settings = const AppSettings(
      aurora: true,
      appearance: Appearance(wash: .15, roundness: .8, light: LightFeel.off),
    );
    final applied = pack.apply(settings);
    expect(pack.look, isNull);
    expect(pack.dark.colors[7], const Color(0xff4455aa));
    expect(applied.themeId, 'legacy');
    expect(applied.finish, Finish.glass);
    expect(applied.aurora, isTrue);
    expect(applied.appearance.wash, .15);
    expect(applied.appearance.roundness, .8);
    expect(applied.appearance.light, LightFeel.soft);
  });

  test('旧版 v2 主题的浅色色槽与光感默认值互不干扰', () {
    final pack = parseTheme(
      {
        'version': 2,
        'light': {'bg': '#EEF2FF', 'label': '#222222', 'accent': '#4455AA'},
      },
      id: 'legacy-v2',
      dir: '.',
    );
    expect(pack.light.colors.first, const Color(0xffeef2ff));
    expect(pack.look!.appearance.light, LightFeel.soft);
    expect(pack.look!.appearance.wallpaperZoom, 1);
  });
}
