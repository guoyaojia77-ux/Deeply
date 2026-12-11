import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/app_icon.dart';
import '../core/appearance.dart';
import '../core/pick_file.dart';
import '../core/seg.dart';
import '../core/logo.dart';
import '../core/settings.dart';
import '../core/sheet.dart';
import '../core/tokens.dart';
import '../core/wallpaper_color.dart';
import '../core/widgets.dart';
import '../ext/theme_pack.dart';
import 'appearance_preview.dart';
import 'my_themes.dart';
import 'wallpaper_preview.dart';

class AppearanceStudio extends ConsumerWidget {
  const AppearanceStudio({super.key, required this.scroll, required this.heading});

  final ScrollController scroll;
  final Widget heading;

  static const _appearanceNote = '配色换的是整套主题；用了主题包时，点任一配色就换回内置的。质感作用在顶栏、侧边栏和输入栏上。动效关掉后，宠物和光都会静止。';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(settingsProvider);
    final look = s.appearance;
    final packs = ref.watch(themesProvider);
    final set = ref.read(settingsProvider.notifier);
    final t = Tok.of(context);
    final change = set.editAppearance;

    final store = ref.read(themeStoreProvider);
    final wallpaper = look.wallpaper.isEmpty ? null : store.wallpaperFile(look.wallpaper).path;
    Tok preview(bool dark, {bool? wallpaperOn, LightFeel? lightLevel}) {
      final settings = s.copyWith(
        appearance: look.copyWith(wallpaperOn: wallpaperOn, light: lightLevel),
      );
      final tokens = Tok.forSettings(settings, packs, dark: dark, wallpaper: wallpaper);
      final path = tokens.bgImage;
      if (path == null || !look.followWallpaper) return tokens;
      return Tok.forSettings(
        settings,
        packs,
        dark: dark,
        wallpaper: wallpaper,
        wallpaperAccent: ref.watch(wallpaperColorProvider(path)).value,
      );
    }

    final light = preview(false, wallpaperOn: false);
    final dark = preview(true, wallpaperOn: false);
    final custom = preview(t.dark, wallpaperOn: true);
    final backgroundPresent = custom.bgImage != null;
    final tuning = look.material;
    final defaults = t.materialDefaults(s.finish);

    List<Widget> tuningSliders(MaterialTuning value, ValueChanged<MaterialTuning> update) => [
      AppearanceSlider('透明度', 1 - (value.opacity ?? defaults.opacity!), (v) => update(value.copyWith(opacity: 1 - v))),
      AppearanceSlider('模糊', value.blur ?? defaults.blur!, (v) => update(value.copyWith(blur: v))),
      AppearanceSlider('描边', value.border ?? defaults.border!, (v) => update(value.copyWith(border: v))),
      AppearanceSlider('阴影', value.shadow ?? defaults.shadow!, (v) => update(value.copyWith(shadow: v))),
    ];

    return ListView(
      controller: scroll,
      padding: const EdgeInsets.fromLTRB(Tok.pageInset, 0, Tok.pageInset, 24),
      children: [
        heading,
        SheetSection(
          title: '明暗',
          children: [
            _choices([
              for (final (mode, label) in [(ThemeMode.light, '浅色'), (ThemeMode.dark, '深色'), (ThemeMode.system, '跟随系统')])
                PreviewChoice(
                  label: label,
                  selected: s.themeMode == mode,
                  onTap: () => set.update((x) => x.copyWith(themeMode: mode)),
                  preview: PhonePreview(
                    mode == ThemeMode.dark ? dark : light,
                    other: mode == ThemeMode.system ? dark : null,
                  ),
                ),
            ]),
          ],
        ),
        SheetSection(
          title: '配色',
          padding: 0,
          children: [
            Padding(
              padding: const EdgeInsets.all(8),
              child: _paletteDots(context, [
                for (final p in Palette.values)
                  _ColorDot(
                    label: p.title,
                    color: Tok.build(p, Finish.plain, dark: t.dark).accent,
                    selected: packs[s.themeId] == null && s.palette == p && look.accent == null,
                    onTap: () => set.update((x) {
                      return x.copyWith(palette: p, themeId: '', appearance: x.appearance.copyWith(resetAccent: true));
                    }),
                  ),
                _ColorDot(
                  label: '自定义',
                  color: t.accent,
                  rainbow: true,
                  selected: look.accent != null,
                  onTap: () => _pickAccent(
                    context,
                    t.accent,
                    (color) => change((x) => x.copyWith(accent: color.toARGB32() & 0xffffff, followWallpaper: false)),
                  ),
                ),
              ]),
            ),
            SheetListRow(
              title: '跟随壁纸',
              trailing: AppSwitch(
                value: look.followWallpaper,
                onChanged: (v) => change((x) => x.copyWith(followWallpaper: v)),
              ),
            ),
          ],
        ),
        SheetSection(
          title: '渐变底',
          children: [AppearanceSlider('浓度', look.wash, (v) => change((x) => x.copyWith(wash: v)))],
        ),
        SheetSection(
          title: '质感',
          children: [
            _choices([
              for (final f in Finish.values)
                PreviewChoice(
                  label: f.title,
                  selected: s.finish == f,
                  onTap: () => set.update((x) => x.copyWith(finish: f)),
                  preview: PhonePreview(t, finish: f, compareMaterials: true),
                ),
            ]),
            ExpansionTile(
              title: Text('高级', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.rowTitleStyle),
              tilePadding: EdgeInsets.zero,
              shape: const Border(),
              collapsedShape: const Border(),
              children: [
                if (s.finish == Finish.glass)
                  ExpansionTile(
                    title: Text('玻璃效果', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.rowTitleStyle),
                    tilePadding: EdgeInsets.zero,
                    shape: const Border(),
                    collapsedShape: const Border(),
                    expansionAnimationStyle: !t.motion || MediaQuery.disableAnimationsOf(context)
                        ? AnimationStyle.noAnimation
                        : null,
                    children: [
                      const GlassTuningPreview(),
                      AppearanceSlider(
                        '折射强度',
                        tuning.refraction ?? defaults.refraction!,
                        (v) => change((x) => x.copyWith(material: x.material.copyWith(refraction: v))),
                        max: MaterialTuning.maxRefraction,
                      ),
                      AppearanceSlider(
                        '色散',
                        tuning.dispersion ?? defaults.dispersion!,
                        (v) => change((x) => x.copyWith(material: x.material.copyWith(dispersion: v))),
                        max: MaterialTuning.maxDispersion,
                      ),
                      AppearanceSlider(
                        '边缘厚度',
                        tuning.bevel ?? defaults.bevel!,
                        (v) => change((x) => x.copyWith(material: x.material.copyWith(bevel: v))),
                        max: MaterialTuning.maxBevel,
                      ),
                      ...tuningSliders(tuning, (v) => change((x) => x.copyWith(material: v))),
                    ],
                  )
                else
                  ...tuningSliders(tuning, (v) => change((x) => x.copyWith(material: v))),
              ],
            ),
          ],
        ),
        SheetSection(
          title: '光感',
          children: [
            _choices([
              for (final level in LightFeel.values)
                PreviewChoice(
                  label: level.title,
                  selected: look.light == level,
                  onTap: () => change((a) => a.copyWith(light: level)),
                  preview: PhonePreview(preview(t.dark, wallpaperOn: false, lightLevel: level), finish: s.finish),
                ),
            ]),
          ],
        ),
        SheetSection(
          title: '功能图标',
          children: [
            _choices([
              const PreviewChoice(label: 'Deeply 线', selected: false, aspectRatio: 1.4, preview: _FunctionIcons()),
              PreviewChoice(
                label: '导入',
                selected: false,
                aspectRatio: 1.4,
                preview: Icon(Icons.add_rounded, color: t.label3),
              ),
              const SizedBox.shrink(),
            ]),
          ],
        ),
        SheetSection(
          title: 'App 图标',
          padding: 8,
          children: [
            Row(
              children: [
                for (final icon in appIcons)
                  Expanded(
                    child: Semantics(
                      button: true,
                      selected: s.appIcon == icon.id,
                      label: icon.name,
                      child: GestureDetector(
                        onTap: () => _pickAppIcon(context, ref, icon),
                        child: Padding(
                          padding: const EdgeInsets.all(2),
                          child: AspectRatio(
                            aspectRatio: 1,
                            child: LayoutBuilder(
                              builder: (context, c) => AnimatedContainer(
                                duration: const Duration(milliseconds: 200),
                                padding: const EdgeInsets.all(2.5),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(c.maxWidth * .3),
                                  border: Border.all(
                                    color: s.appIcon == icon.id ? t.accent : Colors.transparent,
                                    width: 1.8,
                                  ),
                                ),
                                child: Center(
                                  child: AppIconTile(style: icon, size: c.maxWidth - 9),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
        SheetSection(
          title: '背景图片',
          padding: 0,
          foot: '提亮滑到最左就是照片原样；往右在浅色下提亮、深色下压暗，让文字看得清。',
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(Tok.rowInset, Tok.rowInset, Tok.rowInset, 0),
              child: _choices([
                PreviewChoice(
                  label: '默认',
                  selected: !look.wallpaperOn || !backgroundPresent,
                  onTap: () => change((x) => x.copyWith(wallpaperOn: false)),
                  preview: PhonePreview(t.dark ? dark : light),
                ),
                PreviewChoice(
                  label: '自定义',
                  selected: look.wallpaperOn && backgroundPresent,
                  onTap: backgroundPresent
                      ? () => change((x) => x.copyWith(wallpaperOn: true))
                      : () => _pickWallpaper(context, ref),
                  preview: backgroundPresent ? PhonePreview(custom) : Icon(Icons.image_outlined, color: t.label3),
                ),
                const SizedBox.shrink(),
              ]),
            ),
            SheetListRow(
              title: '调整位置',
              enabled: backgroundPresent,
              onTap: backgroundPresent ? () => _wallpaperPreview(context, adjust: true) : null,
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Tok.rowInset),
              child: AppearanceSlider(
                '模糊',
                look.wallpaperBlur,
                backgroundPresent ? (v) => change((x) => x.copyWith(wallpaperBlur: v)) : null,
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Tok.rowInset),
              child: AppearanceSlider(
                '提亮',
                look.wallpaperLight,
                backgroundPresent ? (v) => change((x) => x.copyWith(wallpaperLight: v)) : null,
              ),
            ),
            SheetListRow(title: '更换图片', onTap: () => _pickWallpaper(context, ref)),
            SheetListRow(title: '预览', onTap: () => _wallpaperPreview(context)),
          ],
        ),
        SheetSection(
          title: '圆角',
          children: [AppearanceSlider('圆角大小', look.roundness, (v) => change((x) => x.copyWith(roundness: v)))],
        ),
        SheetSection(
          title: '对话字号',
          children: [
            Seg<double>(
              items: const [(15, '小'), (16, '标准'), (18, '大'), (20, '特大')],
              value: s.fontSize,
              onChanged: (v) => set.update((x) => x.copyWith(fontSize: v)),
            ),
          ],
        ),
        SheetSection(
          padding: 0,
          children: [
            SheetListRow(
              title: '动效',
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AppSwitch(
                    value: s.motion,
                    onChanged: (v) => set.update((x) => x.copyWith(motion: v)),
                  ),
                  CircleBtn(
                    icon: Icons.help_outline_rounded,
                    tooltip: '外观',
                    onTap: () => showAppSheet<void>(
                      context,
                      (ctx, scroll) => ListView(
                        controller: scroll,
                        children: const [
                          SheetHeader(title: '外观'),
                          Padding(padding: EdgeInsets.symmetric(horizontal: 20), child: Text(_appearanceNote)),
                        ],
                      ),
                      size: .48,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        const MyThemes(),
      ],
    );
  }

  Widget _paletteDots(BuildContext context, List<Widget> dots) => LayoutBuilder(
    builder: (context, constraints) {
      final minWidth = (MediaQuery.textScalerOf(context).scale(Tok.captionSize) * 3 + 4).clamp(36.0, double.infinity);
      final fit = (constraints.maxWidth / minWidth).floor();
      final columns = fit >= dots.length ? dots.length : fit.clamp(1, 4);
      return Wrap(
        children: [for (final dot in dots) SizedBox(width: constraints.maxWidth / columns, child: dot)],
      );
    },
  );

  Widget _choices(List<Widget> choices) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      for (var i = 0; i < choices.length; i++) ...[if (i > 0) const SizedBox(width: 8), Expanded(child: choices[i])],
    ],
  );

  Future<void> _pickWallpaper(BuildContext context, WidgetRef ref) async {
    final store = ref.read(themeStoreProvider);
    final set = ref.read(settingsProvider.notifier);
    try {
      final file = await pickOneFile(context);
      if (file == null || !context.mounted) return;
      final ext = file.name.split('.').last.toLowerCase().replaceFirst(RegExp(r'^jpeg$'), 'jpg');
      if (!['png', 'jpg', 'webp'].contains(ext) || file.bytes.length > 15 * 1024 * 1024) {
        showToast(context, '请选择 15 MB 以内的 PNG、JPG 或 WebP 图片');
        return;
      }
      await wallpaperColor(file.bytes); // 解码失败时不替换正在用的图片。
      if (!context.mounted) return;
      final name = await store.saveWallpaper(file.bytes, ext);
      set.editAppearance(
        (look) => look.copyWith(wallpaper: name, wallpaperOn: true, wallpaperX: .5, wallpaperY: .5, wallpaperZoom: 1),
      );
    } catch (_) {
      if (context.mounted) showToast(context, '读不了这张图片');
    }
  }

  Future<void> _wallpaperPreview(BuildContext context, {bool adjust = false}) =>
      Navigator.of(context).push<void>(MaterialPageRoute(builder: (_) => WallpaperPreview(adjust: adjust)));
}

class _FunctionIcons extends StatelessWidget {
  const _FunctionIcons();

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    Widget icon(IconData data) => Icon(data, size: Tok.smallIconSize, color: t.label2);
    return Column(
      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: [icon(Icons.notes_rounded), icon(Icons.language_rounded)],
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: [icon(Icons.mic_none_rounded), icon(Icons.chat_bubble_outline_rounded)],
        ),
      ],
    );
  }
}

class _ColorDot extends StatelessWidget {
  const _ColorDot({
    required this.label,
    required this.color,
    required this.selected,
    required this.onTap,
    this.rainbow = false,
  });
  final String label;
  final Color color;
  final bool selected, rainbow;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    return Semantics(
      selected: selected,
      button: true,
      child: Pressable(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(
            children: [
              Container(
                width: 34,
                height: 34,
                padding: const EdgeInsets.all(3),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: selected && t.lightStrength == 0 ? Border.all(color: color, width: 2) : null,
                  boxShadow: t.selectionGlow(selected),
                ),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: rainbow ? null : color,
                    gradient: rainbow ? const SweepGradient(colors: Tok.spectrum) : null,
                  ),
                  child: rainbow
                      ? Center(
                          child: Container(
                            width: 15,
                            height: 15,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: color,
                              border: Border.all(color: t.card, width: 2),
                            ),
                          ),
                        )
                      : null,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                label,
                textAlign: TextAlign.center,
                style: TextStyle(color: selected ? t.accent : t.label2, fontSize: Tok.captionSize),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

Future<void> _pickAccent(BuildContext context, Color initial, ValueChanged<Color> onChanged) async {
  var hsv = HSVColor.fromColor(initial);
  await showAppSheet<void>(
    context,
    (ctx, scroll) => StatefulBuilder(
      builder: (ctx, redraw) {
        final t = Tok.of(ctx);
        void select(HSVColor next) {
          redraw(() => hsv = next);
          onChanged(next.toColor());
        }

        return ListView(
          controller: scroll,
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
          children: [
            const SheetHeader(title: '自定义', horizontalPadding: 0),
            ClipRRect(
              borderRadius: BorderRadius.circular(t.controlCorner),
              child: SizedBox(
                height: 144,
                child: LayoutBuilder(
                  builder: (context, size) {
                    void point(Offset offset) => select(
                      hsv
                          .withSaturation((offset.dx / size.maxWidth).clamp(0, 1))
                          .withValue(1 - (offset.dy / size.maxHeight).clamp(0, 1)),
                    );
                    return GestureDetector(
                      onTapDown: (d) => point(d.localPosition),
                      onPanStart: (d) => point(d.localPosition),
                      onPanUpdate: (d) => point(d.localPosition),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                colors: [Tok.white, HSVColor.fromAHSV(1, hsv.hue, 1, 1).toColor()],
                              ),
                            ),
                          ),
                          const DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: [Colors.transparent, Tok.black],
                              ),
                            ),
                          ),
                          Align(
                            alignment: Alignment(hsv.saturation * 2 - 1, 1 - hsv.value * 2),
                            child: Container(
                              width: 18,
                              height: 18,
                              decoration: BoxDecoration(
                                color: hsv.toColor(),
                                shape: BoxShape.circle,
                                border: Border.all(color: Tok.white, width: 2),
                              ),
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ),
            AppearanceSlider('色相', hsv.hue / 360, (v) => select(hsv.withHue(v * 360))),
            AppearanceSlider('饱和度', hsv.saturation, (v) => select(hsv.withSaturation(v))),
            AppearanceSlider('明度', hsv.value, (v) => select(hsv.withValue(v))),
            PrimaryButton(
              label: '完成',
              onTap: () {
                onChanged(hsv.toColor());
                Navigator.pop(ctx);
              },
            ),
          ],
        );
      },
    ),
    size: .85,
  );
}

/// 换桌面图标：先说清楚桌面会刷新一下，确认后再换；首页标志跟着变。
Future<void> _pickAppIcon(BuildContext context, WidgetRef ref, AppIconStyle icon) async {
  final set = ref.read(settingsProvider.notifier);
  if (ref.read(settingsProvider).appIcon == icon.id) return;
  final t = Tok.of(context);
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: t.card,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(t.cardCorner)),
      title: Text('换成「${icon.name}」？'),
      content: Text(
        '桌面上的 Deeply 会刷新一下，个别手机要等几秒才变；图标位置可能回到最后一页。',
        style: TextStyle(color: t.label2, fontSize: Tok.actionSize, height: 1.5),
      ),
      actions: [
        SecondaryButton(label: '取消', onTap: () => Navigator.pop(ctx)),
        SecondaryButton(label: '换', onTap: () => Navigator.pop(ctx, true)),
      ],
    ),
  );
  if (ok != true) return;
  final now = await setAppIcon(icon.id);
  if (now == null) {
    if (context.mounted) showToast(context, '这台手机暂时换不了图标');
    return;
  }
  set.update((x) => x.copyWith(appIcon: now));
  if (context.mounted) showToast(context, '已换成「${appIconOf(now).name}」');
}
