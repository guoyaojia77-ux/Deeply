import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'pet_pack.dart';
import 'sisi.dart';

/// 画一只宠物：id 为 sisi 时是代码画的思思（见 sisi.dart），否则播放形象包里的动作。
/// [act] 是动作名（idle / thinking / typing / happy / error / sleeping / poke-left / react-drag / mood-xxx）。
class PetView extends ConsumerWidget {
  const PetView({
    super.key,
    required this.id,
    required this.act,
    this.height = 96,
    this.motion = true,
    this.dark = false,
    this.quiet = false,
  });
  final String id;
  final String act;
  final double height;
  final bool motion;
  final bool dark, quiet;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // 思思默认是黑色，不随深色主题变白
    final pid = resolvePetId(id);
    Widget sisi() => Sisi2(
      act: act,
      size: height * .95,
      motion: motion,
      quiet: quiet,
      colors: pid == 'sisi-white' ? SisiColors.white : SisiColors.black,
    );
    if (isSisiId(pid)) return sisi();
    final async = ref.watch(petPackProvider(pid));
    final pack = async.value;
    if (pack == null) {
      // 宠物包找不到（被删了、导入坏了）就让思思顶上，不留空白
      return async.isLoading ? SizedBox(height: height, width: height * .83) : sisi();
    }
    return PackSprite(pack: pack, act: quiet && act == 'smile-hearts' ? 'happy' : act, height: height, motion: motion);
  }
}

/// 播放形象包的一个动作。安静时 30fps 就够，换帧才重画。
class PackSprite extends StatefulWidget {
  const PackSprite({super.key, required this.pack, required this.act, this.height = 96, this.motion = true});
  final PetPack pack;
  final String act;
  final double height;
  final bool motion;

  @override
  State<PackSprite> createState() => _PackSpriteState();
}

class _PackSpriteState extends State<PackSprite> with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  Duration _start = Duration.zero;
  Duration _now = Duration.zero;
  late final _frame = ValueNotifier((widget.act, 0));

  /// 退场：上一个动作有进场过渡（loopFrom>0）时，先把过渡倒着播一遍再进新动作，
  /// 比如手放回口袋、耳朵竖回来，不会「啪」一下跳回去。
  String? _out;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_tick);
    if (widget.motion) _ticker.start();
  }

  @override
  void didUpdateWidget(PackSprite old) {
    super.didUpdateWidget(old);
    if (old.act != widget.act || old.pack != widget.pack) {
      final prev = old.pack == widget.pack ? (_out ?? old.act) : null;
      _out = prev != null && widget.motion && widget.pack.anim(prev).loopFrom > 0 ? prev : null;
      _start = _now;
      _frame.value = (_out ?? widget.act, _out == null ? 0 : widget.pack.anim(_out!).loopFrom - 1);
    }
    if (widget.motion && !_ticker.isActive) _ticker.start();
    if (!widget.motion && _ticker.isActive) _ticker.stop();
  }

  void _tick(Duration t) {
    _now = t;
    var ms = (t - _start).inMilliseconds;
    final out = _out;
    if (out != null) {
      // 倒放进场帧，每帧时长打七折
      final a = widget.pack.anim(out);
      for (var i = a.loopFrom - 1; i >= 0; i--) {
        ms -= a.frames[i].ms * 7 ~/ 10;
        if (ms < 0) {
          if (_frame.value != (out, i)) _frame.value = (out, i);
          return;
        }
      }
      _out = null;
      _start = t;
      ms = 0;
    }
    final a = widget.pack.anim(widget.act);
    final total = a.totalMs;
    if (a.loop) {
      final intro = a.introMs;
      if (ms >= intro) ms = intro + (ms - intro) % max(1, total - intro);
    } else {
      ms = min(ms, total - 1);
    }
    var i = 0;
    for (; i < a.frames.length - 1; i++) {
      ms -= a.frames[i].ms;
      if (ms < 0) break;
    }
    if (_frame.value != (widget.act, i)) _frame.value = (widget.act, i);
  }

  @override
  void dispose() {
    _ticker.dispose();
    _frame.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.pack;
    final w = widget.height * p.w / p.h;
    return RepaintBoundary(
      child: CustomPaint(size: Size(w, widget.height), painter: _SheetPainter(p, _frame)),
    );
  }
}

class _SheetPainter extends CustomPainter {
  _SheetPainter(this.pack, this.frame) : super(repaint: frame);
  final PetPack pack;
  final ValueNotifier<(String, int)> frame;

  @override
  void paint(Canvas canvas, Size size) {
    final (act, n) = frame.value;
    final a = pack.anim(act);
    final img = a.image;
    if (img == null) return;
    final f = a.frames[n.clamp(0, a.frames.length - 1)];
    final col = f.i % a.cols, row = f.i ~/ a.cols;
    final src = Rect.fromLTWH(
      col * a.frameW.toDouble(),
      row * a.frameH.toDouble(),
      a.frameW.toDouble(),
      a.frameH.toDouble(),
    );
    final dst = Rect.fromLTWH(0, 0, size.width, size.height);
    canvas.drawImageRect(
      img,
      src,
      dst,
      Paint()..filterQuality = pack.pixelArt ? FilterQuality.none : FilterQuality.medium,
    );
  }

  @override
  bool shouldRepaint(_SheetPainter old) => old.pack != pack || old.frame != frame;
}

/// 只画形象包某个动作的第一帧（当头像用）。
class PackStill extends StatelessWidget {
  const PackStill({super.key, required this.pack, this.act = 'idle', required this.size});
  final PetPack pack;
  final String act;
  final double size;

  @override
  Widget build(BuildContext context) => CustomPaint(size: Size.square(size), painter: _StillPainter(pack, act));
}

class _StillPainter extends CustomPainter {
  _StillPainter(this.pack, this.act);
  final PetPack pack;
  final String act;

  @override
  void paint(Canvas canvas, Size size) {
    final a = pack.anim(act);
    final img = a.image;
    if (img == null) return;
    // 取上半身：从顶上切一个正方形
    final s = min(a.frameW, a.frameH).toDouble() * .78;
    final src = Rect.fromLTWH((a.frameW - s) / 2, a.frameH * .06, s, s);
    canvas.drawImageRect(img, src, Offset.zero & size, Paint()..filterQuality = FilterQuality.none);
  }

  @override
  bool shouldRepaint(_StillPainter old) => old.pack != pack || old.act != act;
}

/// 给 ui.Image 起个别名，免得别处还要 import dart:ui。
typedef PetImage = ui.Image;
