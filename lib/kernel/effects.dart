// 全屏图片粒子特效：插件用 `deeply.ui.effect(spec)` 放一段流星雨 / 弹幕 / 撒花。
//
// 一段特效只解码一张图、只挂一个 CustomPainter + 一个 Ticker：所有粒子画在同一张画布上，
// 不创建几百个 widget。特效层插在根 Overlay 上，IgnorePointer，不挡操作，放完自动移除。
import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../plugins/manifest.dart' show safePath;

/// 粒子从屏幕的哪块区域出发。
enum EffectOrigin { bottomLeft, bottom, left, top, right, center, point }

/// 像素图用 nearest（不糊），普通图用 smooth。
enum EffectFilter { nearest, smooth }

/// 特效请求本身有问题（不是插件权限问题）。宿主会把它翻成 PluginError。
class EffectError implements Exception {
  const EffectError(this.message);
  final String message;
  @override
  String toString() => message;
}

/// spec 允许的字段（契约 §11）。多一个都算错，方便插件作者发现自己写错了字段名。
const effectFields = <String>{
  'image', 'frames', 'fps', 'filter', 'count', 'size', 'sizeJitter', 'angle',
  'from', 'x', 'y', 'spread', 'speed', 'duration', 'rotate',
};

const _imageExtensions = r'\.(png|webp|gif)$';

/// 校验 `ui.effect` 的 spec：未知字段、类型不对、超范围都点名报错。空列表 = 合格。
/// 图片是否存在要宿主拿到插件目录后再查，不在这一步。
List<String> effectProblems(Map<String, Object?> raw) {
  final out = <String>[];
  for (final key in raw.keys) {
    if (!effectFields.contains(key)) {
      out.add('不认识的字段：$key（可用：${effectFields.join('、')}）');
    }
  }
  final image = raw['image'];
  if (image == null) {
    out.add('缺少 image（插件包里的图片路径）');
  } else if (image is! String) {
    out.add('image 要是字符串：$image');
  } else {
    final rel = safePath(image);
    if (rel == null) {
      out.add('image 要是插件包里的相对路径：$image');
    } else if (!RegExp(_imageExtensions, caseSensitive: false).hasMatch(rel)) {
      out.add('image 只支持 png / webp / gif：$image');
    }
  }
  void integer(String key, int lo, int hi) {
    if (!raw.containsKey(key)) return;
    final value = raw[key];
    if (value is! int) {
      out.add('$key 要是 $lo–$hi 的整数：$value');
      return;
    }
    if (value < lo || value > hi) out.add('$key 超出范围（$lo–$hi）：$value');
  }

  void number(String key, double lo, double hi) {
    if (!raw.containsKey(key)) return;
    final value = raw[key];
    if (value is! num || !value.isFinite) {
      out.add('$key 要是 $lo–$hi 的数字：$value');
      return;
    }
    if (value < lo || value > hi) out.add('$key 超出范围（$lo–$hi）：$value');
  }

  integer('frames', 1, 64);
  number('fps', 1, 30);
  integer('count', 1, 200);
  number('size', 8, 400);
  number('sizeJitter', 0, 1);
  number('angle', -180, 180);
  number('spread', 0, 90);
  number('speed', 50, 3000);
  integer('duration', 300, 8000);
  number('x', -100000, 100000);
  number('y', -100000, 100000);
  final filter = raw['filter'];
  if (filter != null && !const {'nearest', 'smooth'}.contains(filter)) {
    out.add('filter 只能是 nearest / smooth：$filter');
  }
  final from = raw['from'];
  if (from != null && !EffectOrigin.values.any((origin) => origin.name == from)) {
    out.add('from 只能是 ${EffectOrigin.values.map((origin) => origin.name).join(' / ')}：$from');
  }
  if (from == 'point' && (raw['x'] is! num || raw['y'] is! num)) {
    out.add('from 为 point 时 x / y 都得是数字');
  }
  final rotate = raw['rotate'];
  if (rotate != null && rotate is! bool) out.add('rotate 要是 true / false：$rotate');
  return out;
}

/// 校验通过后的特效参数（默认值见契约 §11 字段表）。
class EffectSpec {
  const EffectSpec({
    required this.image,
    this.frames = 1,
    this.fps = 8,
    this.filter = EffectFilter.smooth,
    this.count = 30,
    this.size = 64,
    this.sizeJitter = .3,
    this.angle = 45,
    this.from = EffectOrigin.bottomLeft,
    this.x,
    this.y,
    this.spread = 10,
    this.speed = 600,
    this.durationMs = 3000,
    this.rotate = false,
  });

  final String image;
  final int frames;
  final double fps;
  final EffectFilter filter;
  final int count;
  final double size;
  final double sizeJitter;
  final double angle;
  final EffectOrigin from;
  final double? x;
  final double? y;
  final double spread;
  final double speed;
  final int durationMs;
  final bool rotate;

  static EffectSpec parse(Map<String, Object?> raw) {
    final from = EffectOrigin.values.firstWhere(
      (origin) => origin.name == '${raw['from'] ?? 'bottomLeft'}',
      orElse: () => EffectOrigin.bottomLeft,
    );
    final filter = EffectFilter.values.firstWhere(
      (value) => value.name == '${raw['filter'] ?? 'smooth'}',
      orElse: () => EffectFilter.smooth,
    );
    double numOr(String key, double fallback) => raw[key] is num ? (raw[key] as num).toDouble() : fallback;
    int intOr(String key, int fallback) => raw[key] is int ? raw[key] as int : fallback;
    return EffectSpec(
      image: safePath('${raw['image']}')!,
      frames: intOr('frames', 1),
      fps: numOr('fps', 8),
      filter: filter,
      count: intOr('count', 30),
      size: numOr('size', 64),
      sizeJitter: numOr('sizeJitter', .3),
      angle: numOr('angle', 45),
      from: from,
      x: raw['x'] is num ? (raw['x'] as num).toDouble() : null,
      y: raw['y'] is num ? (raw['y'] as num).toDouble() : null,
      spread: numOr('spread', 10),
      speed: numOr('speed', 600),
      durationMs: intOr('duration', 3000),
      rotate: raw['rotate'] == true,
    );
  }
}

/// 一个粒子的固定参数；位置随时间算，不存中间状态。
class _Particle {
  const _Particle({
    required this.x,
    required this.y,
    required this.dx,
    required this.dy,
    required this.size,
    required this.delay,
    required this.phase,
  });
  final double x, y, dx, dy, size, delay;
  final int phase;
}

/// 按画布尺寸只生成一次粒子（尺寸变了才重来）。
class _EffectField {
  _EffectField(this.spec);
  final EffectSpec spec;
  final _rnd = Random();
  final List<_Particle> particles = [];
  Size _size = Size.zero;
  bool _built = false;

  void ensure(Size size) {
    if (_built && size == _size) return;
    _built = true;
    _size = size;
    particles.clear();
    if (size.width <= 0 || size.height <= 0) return;
    for (var i = 0; i < spec.count; i++) {
      final origin = _origin(size);
      final radians = (spec.angle + (_rnd.nextDouble() * 2 - 1) * spec.spread / 2) * pi / 180;
      particles.add(_Particle(
        x: origin.x,
        y: origin.y,
        dx: cos(radians),
        dy: -sin(radians), // 屏幕坐标 y 向下，90° = 向上
        size: max(1, spec.size * (1 + (_rnd.nextDouble() * 2 - 1) * spec.sizeJitter)),
        delay: _rnd.nextDouble() * spec.durationMs * .6,
        phase: _rnd.nextInt(max(1, spec.frames)),
      ));
    }
  }

  ({double x, double y}) _origin(Size size) {
    switch (spec.from) {
      case EffectOrigin.bottomLeft:
        return (x: _rnd.nextDouble() * size.width * .2, y: size.height * (.82 + _rnd.nextDouble() * .18));
      case EffectOrigin.bottom:
        return (x: _rnd.nextDouble() * size.width, y: size.height);
      case EffectOrigin.left:
        return (x: 0, y: _rnd.nextDouble() * size.height);
      case EffectOrigin.top:
        return (x: _rnd.nextDouble() * size.width, y: 0);
      case EffectOrigin.right:
        return (x: size.width, y: _rnd.nextDouble() * size.height);
      case EffectOrigin.center:
        return (x: size.width / 2, y: size.height / 2);
      case EffectOrigin.point:
        return (x: spec.x ?? size.width / 2, y: spec.y ?? size.height / 2);
    }
  }
}

class _EffectPainter extends CustomPainter {
  _EffectPainter({
    required this.spec,
    required this.image,
    required this.field,
    required this.elapsedMs,
  });

  final EffectSpec spec;
  final ui.Image image;
  final _EffectField field;
  final double elapsedMs;

  @override
  void paint(Canvas canvas, Size size) {
    if (field.particles.isEmpty) return;
    final frameW = image.width / spec.frames;
    final frameH = image.height.toDouble();
    if (frameW <= 0 || frameH <= 0) return;
    final progress = elapsedMs / spec.durationMs;
    final fade = progress <= .72 ? 1.0 : ((1 - progress) / .28).clamp(0.0, 1.0).toDouble();
    if (fade <= 0) return;
    final frameAt = (elapsedMs / 1000 * spec.fps).floor();
    final paint = Paint()
      ..filterQuality = spec.filter == EffectFilter.nearest ? FilterQuality.none : FilterQuality.medium
      ..color = Colors.white.withValues(alpha: fade);
    for (final particle in field.particles) {
      final age = elapsedMs - particle.delay;
      if (age <= 0) continue;
      final seconds = age / 1000;
      final x = particle.x + particle.dx * spec.speed * seconds;
      final y = particle.y + particle.dy * spec.speed * seconds;
      final width = particle.size;
      final height = width * frameH / frameW;
      if (x < -width || y < -height || x > size.width + width || y > size.height + height) continue;
      final frame = spec.frames <= 1 ? 0 : (frameAt + particle.phase) % spec.frames;
      final src = Rect.fromLTWH(frame * frameW, 0, frameW, frameH);
      final dst = Rect.fromCenter(center: Offset.zero, width: width, height: height);
      canvas.save();
      canvas.translate(x, y);
      if (spec.rotate) canvas.rotate(atan2(particle.dy, particle.dx));
      canvas.drawImageRect(image, src, dst, paint);
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_EffectPainter old) =>
      old.elapsedMs != elapsedMs || old.image != image || old.spec != spec || old.field != field;
}

/// 特效画布。测试用 find.byType(EffectCanvas) 确认特效层在不在。
class EffectCanvas extends StatefulWidget {
  const EffectCanvas({
    super.key,
    required this.spec,
    required this.image,
    required this.onFinished,
  });

  final EffectSpec spec;
  final ui.Image image;
  final VoidCallback onFinished;

  @override
  State<EffectCanvas> createState() => _EffectCanvasState();
}

class _EffectCanvasState extends State<EffectCanvas> with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  late final _EffectField _field;
  Duration _elapsed = Duration.zero;
  bool _finished = false;

  @override
  void initState() {
    super.initState();
    _field = _EffectField(widget.spec);
    _ticker = createTicker(_tick)..start();
  }

  void _tick(Duration elapsed) {
    if (_finished) return;
    if (elapsed.inMilliseconds >= widget.spec.durationMs) {
      _finished = true;
      _ticker.stop();
      widget.onFinished();
      return;
    }
    setState(() => _elapsed = elapsed);
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final size = constraints.biggest;
      _field.ensure(size);
      return CustomPaint(
        size: size,
        painter: _EffectPainter(
          spec: widget.spec,
          image: widget.image,
          field: _field,
          elapsedMs: _elapsed.inMilliseconds.toDouble(),
        ),
      );
    },
  );
}

class _EffectRun {
  _EffectRun(this.owner, this.spec, this.image);
  final String owner;
  final EffectSpec spec;
  final ui.Image image;
  OverlayEntry? entry;
  bool inserted = false;
  bool _done = false;

  void finish() {
    if (_done) return;
    _done = true;
    EffectPlayer._runs.remove(this);
    if (inserted) entry?.remove();
    entry = null;
    EffectPlayer._disposeLater(image);
  }
}

/// 同时最多两段特效；按插件记 owner，插件停用时立即清掉它放的那几段。
class EffectPlayer {
  static const maxActive = 2;
  static final _runs = <_EffectRun>[];

  /// 当前正在放的特效数量（测试 / 排查用）。
  static int get activeCount => _runs.length;

  static OverlayState? _overlayOf(BuildContext context) {
    if (context is StatefulElement && context.state is OverlayState) {
      final self = context.state as OverlayState;
      return Overlay.maybeOf(context, rootOverlay: true) ?? self;
    }
    return Overlay.maybeOf(context, rootOverlay: true);
  }

  /// 解码一张图并全屏放一段。图片只解码一次，所有粒子共用。
  static Future<void> play(
    BuildContext context, {
    required String owner,
    required EffectSpec spec,
    required File file,
  }) async {
    if (_runs.length >= maxActive) throw const EffectError('特效太多了，等上一段放完');
    if (!context.mounted) throw const EffectError('界面已经关掉了，特效没地方放');
    late final ui.Image image;
    try {
      image = await _decode(file);
    } catch (_) {
      throw EffectError('特效图片解码失败：${file.uri.pathSegments.isEmpty ? file.path : file.uri.pathSegments.last}');
    }
    // 解码期间可能已经有别的插件占满了名额，界面也可能已经退出。
    if (!context.mounted) {
      _disposeLater(image);
      throw const EffectError('图片解码期间界面关掉了，特效没地方放');
    }
    if (_runs.length >= maxActive) {
      _disposeLater(image);
      throw const EffectError('特效太多了，等上一段放完');
    }
    // 宿主可能直接给 Overlay 自己的 context（main.dart 用 navigator.overlay.context），
    // 它上面没有别的 Overlay，只往上找会落空；所以先认它本身，再往上找最外层。
    final overlay = _overlayOf(context);
    if (overlay == null) {
      _disposeLater(image);
      throw const EffectError('找不到可以放特效的界面层（Overlay）');
    }
    final run = _EffectRun(owner, spec, image);
    final entry = OverlayEntry(
      builder: (_) => Positioned.fill(
        child: IgnorePointer(
          child: EffectCanvas(
            spec: spec,
            image: image,
            onFinished: run.finish,
          ),
        ),
      ),
    );
    run.entry = entry;
    _runs.add(run);
    try {
      overlay.insert(entry);
      run.inserted = true;
    } catch (_) {
      run.finish();
      rethrow;
    }
  }

  /// 插件停用 / 卸载时，把它放的特效全部立即撤掉。
  static void clearOwner(String owner) {
    for (final run in _runs.where((run) => run.owner == owner).toList()) {
      run.finish();
    }
  }

  /// 清掉所有特效（测试收尾用）。
  static void clearAll() {
    for (final run in _runs.toList()) {
      run.finish();
    }
  }

  static Future<ui.Image> _decode(File file) async {
    final codec = await ui.instantiateImageCodec(await file.readAsBytes());
    try {
      return (await codec.getNextFrame()).image;
    } finally {
      codec.dispose();
    }
  }

  /// 等这一帧画完再释放图片，避免还在画布上就被 dispose。
  static void _disposeLater(ui.Image image) {
    final binding = SchedulerBinding.instance;
    binding.addPostFrameCallback((_) => image.dispose());
    binding.ensureVisualUpdate();
  }
}
