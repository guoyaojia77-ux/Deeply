import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../chat/slogans.dart';
import '../core/appearance.dart';
import '../core/logo.dart';
import '../core/page_backdrop.dart';
import '../core/settings.dart';
import '../core/surface.dart';
import '../core/tokens.dart';
import '../core/wallpaper_color.dart';
import '../core/widgets.dart';
import '../ext/theme_pack.dart';
import '../llm/model_catalog.dart';

class WallpaperPreview extends ConsumerStatefulWidget {
  const WallpaperPreview({super.key, required this.adjust});
  final bool adjust;

  @override
  ConsumerState<WallpaperPreview> createState() => _WallpaperPreviewState();
}

class _WallpaperPreviewState extends ConsumerState<WallpaperPreview> {
  ({double x, double y, double zoom})? _crop;
  String? _path;
  ImageStream? _stream;
  late final _imageListener = ImageStreamListener((info, _) {
    _imageSize = Size(info.image.width.toDouble(), info.image.height.toDouble());
    info.dispose();
  }, onError: (_, _) {});
  Size? _imageSize;
  double _lastScale = 1;
  Offset _lastFocus = Offset.zero;
  int _pointers = 0;
  final _fingers = <int>{};

  void _listen(String? path) {
    if (path == _path) return;
    _path = path;
    _stream?.removeListener(_imageListener);
    _imageSize = null;
    _crop = null;
    _stream = path == null ? null : wallpaperImage(path).resolve(createLocalImageConfiguration(context));
    _stream?.addListener(_imageListener);
  }

  @override
  void dispose() {
    _stream?.removeListener(_imageListener);
    super.dispose();
  }

  void _save() {
    final crop = _crop;
    if (crop == null) return;
    ref
        .read(settingsProvider.notifier)
        .editAppearance(
          (a) => a.copyWith(wallpaperOn: true, wallpaperX: crop.x, wallpaperY: crop.y, wallpaperZoom: crop.zoom),
        );
    setState(() => _crop = null);
  }

  void _move(ScaleUpdateDetails d, Size viewport, Appearance a) {
    final image = _imageSize;
    if (image == null || viewport.isEmpty) return;
    final lastFocus = _lastFocus;
    final scale = max(.001, d.scale);
    final ratio = scale / _lastScale;
    _lastScale = scale;
    _lastFocus = d.localFocalPoint;
    if (_pointers != d.pointerCount) {
      _pointers = d.pointerCount;
      return;
    }

    final cover = max(viewport.width / image.width, viewport.height / image.height);
    final current = _crop ?? (x: a.wallpaperX, y: a.wallpaperY, zoom: a.wallpaperZoom);
    final nextZoom = (current.zoom * ratio).clamp(1.0, Appearance.maxWallpaperZoom);
    final factor = nextZoom / current.zoom;
    double axis(double length, double view, double relative, double before, double after) {
      final nextOverflow = length * cover * nextZoom - view;
      if (nextOverflow < .001) return relative;
      final offset = (length * cover * current.zoom - view) * relative;
      return ((offset + before) * factor - after).clamp(0.0, nextOverflow) / nextOverflow;
    }

    setState(() {
      _crop = (
        x: axis(image.width, viewport.width, current.x, lastFocus.dx, _lastFocus.dx),
        y: axis(image.height, viewport.height, current.y, lastFocus.dy, _lastFocus.dy),
        zoom: nextZoom,
      );
    });
  }

  void _lift(PointerEvent event) {
    _fingers.remove(event.pointer);
    if (_fingers.isEmpty) _save();
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider);
    final packs = ref.watch(themesProvider);
    final dark = Tok.of(context).dark;
    final name = settings.appearance.wallpaper;
    final path = name.isEmpty ? null : ref.read(themeStoreProvider).wallpaperFile(name).path;
    var look = settings.appearance;
    if (widget.adjust) {
      look = look.copyWith(wallpaperOn: true, wallpaperX: _crop?.x, wallpaperY: _crop?.y, wallpaperZoom: _crop?.zoom);
    }
    final active = settings.copyWith(appearance: look);
    var t = Tok.forSettings(active, packs, dark: dark, wallpaper: path);
    final background = t.bgImage;
    if (widget.adjust) _listen(background);
    if (look.followWallpaper && background != null) {
      t = Tok.forSettings(
        active,
        packs,
        dark: dark,
        wallpaper: path,
        wallpaperAccent: ref.watch(wallpaperColorProvider(background)).value,
      );
    }
    final tokens = t;
    final model = describeModel(settings.model).name.replaceFirst(RegExp(r'^DeepSeek-'), '');
    final slogan = slogans[settings.lastSlogan.clamp(0, slogans.length - 1)];
    Widget sample({required bool home}) => _SampleScreen(home: home, model: model, slogan: slogan);
    return Theme(
      data: Theme.of(context).copyWith(extensions: [tokens]),
      child: Scaffold(
        backgroundColor: tokens.bg,
        body: LayoutBuilder(
          builder: (context, constraints) {
            final frame = Stack(
              fit: StackFit.expand,
              children: [
                PageBackdrop(tokens: tokens),
                if (widget.adjust)
                  sample(home: false)
                else
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => Navigator.of(context).pop(),
                    child: PageView(children: [sample(home: true), sample(home: false)]),
                  ),
              ],
            );
            if (!widget.adjust) return frame;
            return Stack(
              fit: StackFit.expand,
              children: [
                Listener(
                  onPointerDown: (event) => _fingers.add(event.pointer),
                  onPointerUp: _lift,
                  onPointerCancel: _lift,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onScaleStart: (d) {
                      _lastScale = 1;
                      _lastFocus = d.localFocalPoint;
                      _pointers = d.pointerCount;
                    },
                    onScaleUpdate: (d) => _move(d, constraints.biggest, look),
                    child: frame,
                  ),
                ),
                Positioned(
                  left: 20,
                  right: 20,
                  top: MediaQuery.paddingOf(context).top + 64,
                  child: FinishBox(
                    radius: tokens.controlCorner,
                    control: FinishControl.chip,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: Row(
                        children: [
                          CircleBtn(
                            icon: Icons.arrow_back_rounded,
                            tooltip: '返回',
                            onTap: () => Navigator.of(context).pop(),
                          ),
                          Expanded(
                            child: Text(
                              '调整位置',
                              style: TextStyle(color: tokens.label, fontSize: Tok.bodySize),
                            ),
                          ),
                          TextButton(
                            onPressed: () {
                              _crop = (x: .5, y: .5, zoom: 1);
                              _save();
                            },
                            child: const Text('重置'),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _SampleScreen extends StatelessWidget {
  const _SampleScreen({required this.home, required this.model, required this.slogan});
  final bool home;
  final String model;
  final (String, String) slogan;

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final plain = t.finish == Finish.plain;
    final safe = MediaQuery.paddingOf(context);
    final text = TextStyle(color: t.label, fontSize: Tok.bodySize);
    Widget icon(IconData icon, [double size = Tok.smallIconSize]) => Icon(icon, size: size, color: t.label2);
    Widget capsule(Widget child, {FinishControl control = FinishControl.header, double radius = Tok.chipRadius}) =>
        FinishBox(radius: radius, control: control, child: child);
    Widget round(IconData data) => capsule(SizedBox(width: 44, height: 44, child: icon(data)));
    return Stack(
      fit: StackFit.expand,
      children: [
        Positioned(
          top: safe.top + 8,
          left: 12,
          right: 28,
          child: Row(
            children: [
              round(Icons.notes_rounded),
              if (!plain) const SizedBox(width: 8),
              Expanded(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: ModelPill(
                    title: model,
                    subtitle: home ? '不思考' : '周末散步',
                    trailing: plain ? SizedBox(width: 30, height: 26, child: icon(Icons.language_rounded)) : null,
                  ),
                ),
              ),
              if (!plain) ...[const SizedBox(width: 8), round(Icons.language_rounded)],
            ],
          ),
        ),
        if (home)
          Align(
            alignment: const Alignment(0, -.22),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const AppLogo(size: 62),
                const SizedBox(height: 24),
                for (final line in slogan.$1.split('，'))
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Text(
                      line,
                      textAlign: TextAlign.center,
                      style: text.copyWith(
                        fontFamily: serifFamily,
                        fontFamilyFallback: serifFallback,
                        locale: zhLocale,
                        fontSize: Tok.groupSize,
                        letterSpacing: 2,
                        height: 1.55,
                      ),
                    ),
                  ),
                if (slogan.$2.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Text(
                    '— ${slogan.$2}',
                    style: TextStyle(color: t.label3, fontSize: Tok.captionSize),
                  ),
                ],
              ],
            ),
          )
        else
          Align(
            alignment: const Alignment(0, -.12),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Align(
                    alignment: Alignment.centerRight,
                    child: Container(
                      padding: EdgeInsets.symmetric(horizontal: Tok.roundedInset(t.cardCorner), vertical: 10),
                      decoration: BoxDecoration(color: t.userBubble, borderRadius: BorderRadius.circular(t.cardCorner)),
                      child: Text('周末想出去走走。', style: text),
                    ),
                  ),
                  const SizedBox(height: 18),
                  Text('可以去附近的公园，走累了就在树下坐一会儿。', style: text.copyWith(height: 1.55)),
                ],
              ),
            ),
          ),
        Positioned(
          left: 20,
          right: 20,
          bottom: max(safe.bottom, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (home)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Row(
                    children: [
                      for (final (iconData, label) in [
                        (Icons.chat_bubble_outline_rounded, '陪我聊'),
                        (Icons.auto_stories_outlined, '演故事'),
                      ])
                        Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: capsule(
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: Tok.chipInset, vertical: 8),
                              decoration: BoxDecoration(
                                color: plain ? t.fill2 : null,
                                borderRadius: BorderRadius.circular(Tok.textChipRadius),
                                border: finishBorder(t),
                              ),
                              child: Row(
                                children: [
                                  icon(iconData),
                                  const SizedBox(width: 8),
                                  Text(label, style: text.copyWith(fontSize: Tok.actionSize)),
                                ],
                              ),
                            ),
                            control: FinishControl.chip,
                            radius: Tok.textChipRadius,
                          ),
                        ),
                    ],
                  ),
                ),
              FinishBox(
                radius: Tok.composerClosedRadius,
                control: FinishControl.composer,
                child: Container(
                  height: 62,
                  padding: const EdgeInsets.all(Tok.composerInset),
                  decoration: BoxDecoration(
                    color: plain ? t.card : null,
                    borderRadius: BorderRadius.circular(Tok.composerClosedRadius),
                    border: finishBorder(t),
                  ),
                  child: Row(
                    children: [
                      const CircleBtn(icon: Icons.attach_file_rounded, size: 46),
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          child: Text('问点什么', style: text.copyWith(color: t.label3)),
                        ),
                      ),
                      const CircleBtn(icon: Icons.mic_none_rounded, size: 46),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
