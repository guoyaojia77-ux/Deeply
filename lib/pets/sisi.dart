// 思思 2.0：从作者电脑上的「想法 Ideas」移植来的软体小宠物（原作 E:\Ideas\sisi.js，作者：小郭奉孝）。
//
// 结构和原版一致：
// - 身体是 13 个弹簧点围成的四段三次贝塞尔，11 种身形共用一套拓扑，所以能顺滑地互相变形；
// - 表情只换眼睛（8 种原版 + Deeply 新加的 worry / angry）和腮红、打哈欠的嘴；
// - 动作（融化、摇摆、探头、跳、打盹、惊讶、蹭蹭、躲起来、落地回弹、故障）叠在身形上；
// - 工作状态 > 被逗的反应 > 闲着自己玩。
//
// Deeply 在原版之上加的状态：听语音（跟着音量鼓起来）、联网查资料、读文件、写回复（拿笔）、
// 撤回时「哎呀」、余额低时担心、陪伴模式里安慰、偷笑、深夜打哈欠、演故事时跟着角色心情变。
// 手机上没有鼠标：眼睛跟着屏幕上最近一次点按的位置看；手指在她身上来回揉就是「摸一摸」，会冒爱心。

import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import 'petting.dart';

/// 思思贴着的边。null 表示自己坐着（圆团子）。
enum SisiEdge { left, right, top, bottom }

// ───────────────────────── 形体 ─────────────────────────

// 半边轮廓（左半边，7 个点），单位是 64 格画布里的像素；y<0 是离开贴附面的方向。
const _half = <String, List<List<double>>>{
  'bell': [
    [-92, 0],
    [-66, 0],
    [-54, -4],
    [-48, -16],
    [-44, -44],
    [-27, -58],
    [0, -58],
  ],
  'bellBreath': [
    [-95, 0],
    [-69, 0],
    [-56, -4],
    [-50, -15],
    [-46, -41],
    [-28, -54],
    [0, -54],
  ],
  'squash': [
    [-56, 0],
    [-42, 0],
    [-46, -4],
    [-46, -15],
    [-46, -33],
    [-26, -43],
    [0, -43],
  ],
  'melt': [
    [-106, 0],
    [-78, 0],
    [-66, -2],
    [-62, -8],
    [-57, -25],
    [-33, -33],
    [0, -33],
  ],
  'stretch': [
    [-70, 0],
    [-52, 0],
    [-42, -4],
    [-40, -17],
    [-38, -54],
    [-23, -72],
    [0, -72],
  ],
  'hide': [
    [-72, 0],
    [-54, 0],
    [-44, -2],
    [-40, -6],
    [-36, -15],
    [-20, -19],
    [0, -19],
  ],
  'ball': [
    [0, 0],
    [-16.5, 0],
    [-30, -13.5],
    [-30, -30],
    [-30, -46.5],
    [-16.5, -60],
    [0, -60],
  ],
  'ballWide': [
    [0, 0],
    [-18, 0],
    [-33, -12],
    [-33, -28],
    [-33, -44],
    [-18, -55],
    [0, -55],
  ],
  'droop': [
    [0, 0],
    [-27, 0],
    [-42, -6],
    [-40, -19],
    [-36, -36],
    [-17, -46],
    [0, -46],
  ],
  'tall': [
    [0, 0],
    [-14, 0],
    [-26, -14],
    [-26, -35],
    [-26, -57],
    [-14, -73],
    [0, -73],
  ],
  'tiny': [
    [0, 0],
    [-11, 0],
    [-20, -9],
    [-20, -20],
    [-20, -31],
    [-11, -40],
    [0, -40],
  ],
};

List<Offset> _mirror(List<List<double>> h) {
  final a = [for (final p in h) Offset(p[0], p[1])];
  Offset m(Offset o) => Offset(-o.dx, o.dy);
  return [...a, m(a[5]), m(a[4]), m(a[3]), m(a[2]), m(a[1]), m(a[0])];
}

final Map<String, List<Offset>> sisiShapes = {for (final e in _half.entries) e.key: _mirror(e.value)};

typedef _Frame = ({double x, double y, double a, double s});

// 在 64 格画布里的落点、朝向和缩放。贴边时小一点，免得抢内容。
const Map<String, _Frame> _frames = {
  'right': (x: 64, y: 32, a: -90, s: .68),
  'left': (x: 0, y: 32, a: 90, s: .68),
  'top': (x: 32, y: 0, a: 180, s: .68),
  'bottom': (x: 32, y: 64, a: 0, s: .68),
  'free': (x: 32, y: 57, a: 0, s: .8),
};

const _actionMs = {
  'melt': 4200.0, 'sway': 3000.0, 'peek': 2600.0, 'hop': 700.0, 'doze': 6000.0, 'surprise': 1300.0,
  'nuzzle': 1500.0, 'hide': 2300.0, 'settle': 850.0, 'glitch': 500.0,
  // Deeply 新动作
  'giggle': 1400.0, 'yawn': 2600.0, 'huff': 900.0,
};

const _heartColors = [
  Color(0xFFF2557A),
  Color(0xFFFF7A9C),
  Color(0xFFFF6B5E),
  Color(0xFFB57BFF),
  Color(0xFFFFB14A),
  Color(0xFFFF8FC7),
];
const _deg = pi / 180;

// ───────────────────────── 状态 ─────────────────────────

/// 一种状态长什么样：眼睛、出场动作、循环动作、腮红、拿笔、到处看、zz、嘴。
class SisiLook {
  const SisiLook(
    this.label,
    this.eyes, {
    this.action,
    this.loop,
    this.blush = false,
    this.tool = false,
    this.look,
    this.zz = false,
    this.breathe = false,
    this.work = false,
  });
  final String label;
  final String eyes;
  final String? action, loop;
  final bool blush, tool, zz, breathe, work;
  final String? look; // around / down / up
}

const sisiStates = <String, SisiLook>{
  // 原版
  'idle': SisiLook('陪着你', 'open'),
  'curious': SisiLook('好奇', 'open'),
  'bored': SisiLook('有点无聊', 'lid'),
  'drowsy': SisiLook('困困的', 'closed', zz: true, breathe: true),
  'sleeping': SisiLook('睡着了', 'closed', zz: true, breathe: true),
  'waking': SisiLook('醒来了', 'open', action: 'settle'),
  'content': SisiLook('心满意足', 'happy'),
  'happy': SisiLook('开心', 'happy', action: 'hop', blush: true),
  'done': SisiLook('完成', 'happy', action: 'hop', blush: true),
  'shy': SisiLook('小小害羞', 'happy', blush: true),
  'playful': SisiLook('俏皮', 'wink'),
  'surprised': SisiLook('咦？', 'surprise', action: 'surprise'),
  'puzzled': SisiLook('有点疑惑', 'surprise'),
  'relieved': SisiLook('松了一口气', 'happy'),
  'thinking': SisiLook('思考', 'focus', work: true),
  'searching': SisiLook('查找材料', 'open', look: 'around', work: true),
  'writing': SisiLook('正在写', 'focus', tool: true, work: true),
  'waiting': SisiLook('等你选', 'open'),
  'petting': SisiLook('被摸开心', 'happy', blush: true),
  'dragging': SisiLook('液体跟随', 'open'),
  'landing': SisiLook('落地回弹', 'happy', action: 'settle'),
  'error': SisiLook('出了点问题', 'flat', action: 'glitch'),
  // Deeply 新加
  'voice': SisiLook('在听你说', 'open', look: 'up', work: true),
  'browsing': SisiLook('上网查', 'open', look: 'around', loop: 'peek', work: true),
  'reading': SisiLook('读文件', 'focus', look: 'down', work: true),
  'oops': SisiLook('哎呀', 'surprise', action: 'hide'),
  'worried': SisiLook('有点担心', 'worry', action: 'sway'),
  'comfort': SisiLook('抱抱你', 'happy', blush: true, loop: 'nuzzle'),
  'giggle': SisiLook('偷笑', 'happy', blush: true, action: 'giggle'),
  'yawn': SisiLook('打哈欠', 'closed', action: 'yawn'),
  'grumpy': SisiLook('哼', 'angry', action: 'huff'),
  'sad': SisiLook('有点失落', 'worry', action: 'melt'),
};

/// Deeply 的动作名（pet_controller 发出的）→ 思思的状态。认不出的当 idle。
String sisiStatusFor(String act) => switch (act) {
  'typing' => 'writing',
  'happy' => 'done',
  'poke-left' || 'poke-right' => 'poked',
  'react-drag' => 'dragging',
  'smile-hearts' => 'petting',
  'listening' => 'voice',
  'notification' || 'mood-surprised' => 'surprised',
  'mood-happy' => 'content',
  'mood-sad' => 'sad',
  'mood-angry' => 'grumpy',
  'mood-shy' => 'shy',
  'mood-sleepy' => 'drowsy',
  _ => sisiStates.containsKey(act) ? act : 'idle',
};

const _idleAction = {'bored': 'melt', 'drowsy': 'doze', 'curious': 'peek', 'content': 'hide'};

/// 身体轮廓上的一个弹簧点。
class SisiPoint {
  SisiPoint(this.x, this.y);
  double x, y, vx = 0, vy = 0;
}

class SisiHeart {
  SisiHeart(this.x, this.y, this.vx, this.vy, this.t0, this.c, this.s, this.ph, this.dr);
  final double x, y, vx, vy, t0, s, ph, dr;
  final Color c;
}

class SisiAction {
  SisiAction(this.name, this.start, this.duration, {this.idle = false});
  final String name;
  final double start, duration;
  final bool idle;
}

// ───────────────────────── 模拟 ─────────────────────────

/// 思思的全部动态。纯 Dart，不依赖 widget，方便测试。时间单位：t 是毫秒，dt 是秒。
class SisiSim {
  SisiSim({Random? random, this.edge}) : _rnd = random ?? Random() {
    final shape = sisiShapes['ball']!;
    pts = [for (final p in shape) SisiPoint(p.dx, p.dy)];
    settle();
  }

  final Random _rnd;
  SisiEdge? edge;
  late final List<SisiPoint> pts;
  double frX = 32, frY = 57, frA = 0, frS = .8, _vx = 0, _vy = 0, _va = 0, _vs = 0;

  String base = 'idle'; // 外面给的状态
  String? _overlay; // 被逗时短暂的反应
  double _overlayUntil = 0;
  String? _idleMood;
  double _idleUntil = 0, _nextIdle = 0;
  final List<String> _idleDeck = [];
  bool idleMoods = true;
  bool quiet = false; // 安静模式不冒爱心
  bool night = false; // 23 点以后闲着会打哈欠

  String status = 'idle';
  SisiAction? action;
  double lean = 0, gazeX = 0, gazeY = 0, blink = 1, toolK = 0, blushK = 0, mouthK = 0;
  double _nextBlink = 0, _impactUntil = 0;
  ({double x, double y, double next}) _wander = (x: 0, y: 0, next: 0);
  final List<SisiHeart> hearts = [];
  double _nextHeart = 0;

  // 摸一摸
  double _rub = 0, _rev = 0, _rubDX = 0, _petUntil = 0, _petLean = 0;
  Offset? _rubAt, _rubV;

  /// 最近一次在屏幕上点按的位置（已换算到 64 格画布坐标），眼睛会看过去。
  Offset? cursor;
  double cursorUntil = 0;

  /// 整体移动速度（画布单位/毫秒），拖动时身体会像液体一样往后坠。
  double moveVX = 0;

  /// 语音音量 0..1。
  double level = 0;

  ({String eyes, bool zz, double slide, bool attached, bool petting}) look = (
    eyes: 'open',
    zz: false,
    slide: 0,
    attached: false,
    petting: false,
  );

  bool get pressed => status == 'dragging';
  bool get attached => edge != null && !pressed;
  SisiLook get spec => sisiStates[status] ?? sisiStates['idle']!;

  double _between(double a, double b) => a + _rnd.nextDouble() * (b - a);

  /// 立刻摆到当前状态的静止姿势（关掉动效时用）。
  void settle() {
    final g = _frames[attached ? edge!.name : 'free']!;
    final shape = sisiShapes[attached ? 'bell' : 'ball']!;
    frX = g.x;
    frY = g.y;
    frA = g.a;
    frS = g.s;
    _vx = _vy = _va = _vs = 0;
    for (var i = 0; i < pts.length; i++) {
      pts[i]
        ..x = shape[i].dx
        ..y = shape[i].dy
        ..vx = 0
        ..vy = 0;
    }
    lean = gazeX = gazeY = 0;
    blink = 1;
    toolK = spec.tool ? 1 : 0;
    blushK = spec.blush ? 1 : 0;
    mouthK = 0;
    hearts.clear();
    look = (eyes: spec.eyes, zz: spec.zz, slide: 0, attached: attached, petting: false);
  }

  /// 外面换了动作。
  void setBase(String act, double t) {
    final next = sisiStatusFor(act);
    if (next == 'poked') {
      if (t < _petUntil) return; // 正在被摸，连点不要每下都惊一跳
      // 戳一下：先「咦？」，马上变成被逗开心
      _react('surprised', t, 260);
      _pending = ('happy', t + 260, 1300);
      return;
    }
    final wasDragging = base == 'dragging';
    base = next;
    if (wasDragging && next != 'dragging') {
      _impactUntil = t + 160;
      _react('landing', t, 900);
    }
    _resolve(t);
  }

  (String, double, double)? _pending;

  void _react(String key, double t, double ms) {
    if (sisiStates[base]?.work == true && key != 'petting') return; // 工作时不打断
    _overlay = key;
    _overlayUntil = t + ms;
    _resolve(t);
  }

  void _resolve(double t) {
    String next;
    if (sisiStates[base]?.work == true || base == 'dragging') {
      next = base;
    } else if (_overlay != null && t < _overlayUntil) {
      next = _overlay!;
    } else if (base == 'idle' && _idleMood != null && t < _idleUntil) {
      next = _idleMood!;
    } else {
      next = base;
    }
    if (next == status) return;
    status = next;
    final s = spec;
    if (s.action != null) {
      act(s.action!, t);
    } else if (action != null && !action!.idle && !['settle', 'hop'].contains(action!.name)) {
      action = null;
    }
    if (s.loop != null) act(s.loop!, t);
  }

  void act(String name, double t, {bool idle = false}) {
    action = SisiAction(name, t, _actionMs[name] ?? 1800, idle: idle);
  }

  String _idlePick() {
    if (_idleDeck.isEmpty) {
      _idleDeck.addAll(['playful', 'bored', 'curious', 'happy', 'drowsy', 'content', 'giggle']);
      _idleDeck.shuffle(_rnd);
    }
    if (night && _rnd.nextDouble() < .35) return 'yawn';
    return _idleDeck.removeLast();
  }

  /// 手指在她身上移动（画布坐标）。来回揉几下就算摸一摸。
  void rubAt(Offset p, Offset delta) {
    final d = delta.distance;
    _rub += min(40, d);
    _rubDX = delta.dx;
    if (d > 2) {
      if (_rubV != null && delta.dx * _rubV!.dx + delta.dy * _rubV!.dy < 0) _rev += 1;
      _rubV = delta;
    }
    _rubAt = p;
  }

  void rubEnd() => _rubV = null;

  final PettingDetector _taps = PettingDetector();

  /// 点了她一下（画布坐标）。1.2 秒内连点 3 下就是「摸一摸」，之后每点一下都冒一串爱心。
  void tap(Offset p, double t) {
    _rubAt = p;
    // 揉一揉之后紧接着的一下也算（揉的时候 _petUntil 会被 step 续上），和旧行为一致。
    if (_taps.tap(t) >= 3 || t < _petUntil) {
      _petUntil = t + 1100;
      _nextHeart = 0;
      _burst = 3; // 这一下立刻冒 3 颗
      if (sisiStates[base]?.work != true) {
        action = null;
        _pending = null;
        _react('petting', t, 1400);
      }
      _nextIdle = max(_nextIdle, t + 5000);
    }
  }

  int _burst = 0;

  bool get petting => _petting;
  bool _petting = false;

  /// 推进一小步。调用方负责把大的 dt 切成 ≤1/120 秒的小步。
  void step(double dt, double t) {
    if (_pending != null && t >= _pending!.$2) {
      final p = _pending!;
      _pending = null;
      _react(p.$1, t, p.$3);
    }
    if (_overlay != null && t >= _overlayUntil) {
      _overlay = null;
      _resolve(t);
    }
    // 闲着自己找点事做
    if (base == 'idle' && _overlay == null) {
      if (_nextIdle == 0) _nextIdle = t + _between(15000, 25000);
      if (_idleMood != null && t >= _idleUntil) {
        _idleMood = null;
        _resolve(t);
      }
      if (idleMoods && t >= _nextIdle && action == null) {
        final pick = _idlePick();
        _idleMood = pick;
        _idleUntil = t + 6500;
        _resolve(t);
        if (sisiStates[pick]?.action == null) {
          act(pick == 'playful' ? (_rnd.nextBool() ? 'sway' : 'nuzzle') : _idleAction[pick] ?? 'hop', t, idle: true);
        }
        _nextIdle = t + _between(8000, 15000);
      }
    } else {
      _idleMood = null;
    }
    if (action != null && t > action!.start + action!.duration) {
      final loop = spec.loop;
      action = null;
      if (loop != null) act(loop, t);
    }

    // 摸一摸
    _rub *= exp(-dt * 2);
    _rev *= exp(-dt * 1.2);
    if (!pressed && ((_rub > 55 && _rev > .6) || (t < _petUntil && _rub > 25))) {
      _petUntil = t + 450;
      if (status != 'petting' && sisiStates[base]?.work != true) {
        action = null;
        _react('petting', t, 900);
      } else if (_overlay == 'petting') {
        _overlayUntil = t + 900;
      }
      _nextIdle = max(_nextIdle, t + 5000);
    }
    _petting = t < _petUntil;
    _petLean += ((_petting ? (_rubDX * .5).clamp(-10.0, 10.0) : 0) - _petLean) * min(1, dt * 10);

    final p = _pose(t);
    var key = p.key, alt = p.alt, k = p.k, eyes = p.eyes;
    if (_petting) {
      eyes = 'happy';
      alt = p.attached ? 'squash' : 'ballWide';
      k = .3 + .22 * sin(t / 1000 * 15);
    }

    // 好奇：最近点过的地方在附近，就往那边歪一点、伸长一点
    var lt = 0.0;
    final local = cursor != null && t < cursorUntil ? _toLocal(cursor!) : null;
    if (local != null && action == null && !pressed && !_petting && sisiStates[status]?.work != true) {
      final d = sqrt(local.dx * local.dx + (local.dy + 30) * (local.dy + 30)) * frS;
      if (d < 200 && local.dy < 10) {
        lt = (local.dx * .06).clamp(-9.0, 9.0);
        if (d < 150 && key == (p.attached ? 'bell' : 'ball')) {
          key = p.attached ? 'stretch' : 'tall';
          alt = null;
        }
      }
    }
    if (pressed) lt = (-moveVX * 14 * .9).clamp(-12.0, 12.0);
    lean += (lt + p.ln + _petLean - lean) * min(1, dt * 9);

    final a = sisiShapes[key]!, b = alt == null ? null : sisiShapes[alt]!;
    for (var i = 0; i < 13; i++) {
      final q = pts[i];
      var bx = a[i].dx, by = a[i].dy;
      if (b != null) {
        bx += (b[i].dx - bx) * k;
        by += (b[i].dy - by) * k;
      }
      final tx = bx + lean * (-by / 57);
      final soft = i >= 4 && i <= 8;
      final kk = soft ? 170.0 : 240.0, c = soft ? 11.0 : 15.0;
      q.vx += ((tx - q.x) * kk - q.vx * c) * dt;
      q.vy += ((by - q.y) * kk - q.vy * c) * dt;
      q.x += q.vx * dt;
      q.y += q.vy * dt;
    }

    final goal = _frames[p.attached ? edge!.name : 'free']!;
    var ga = goal.a;
    final d = ((ga - frA) % 360 + 540) % 360 - 180;
    ga = frA + d;
    _vx += ((goal.x + p.ox - frX) * 200 - _vx * 24) * dt;
    _vy += ((goal.y + p.oy - frY) * 200 - _vy * 24) * dt;
    _va += ((ga - frA) * 200 - _va * 26) * dt;
    _vs += ((goal.s - frS) * 200 - _vs * 26) * dt;
    frS += _vs * dt;
    frX += _vx * dt;
    frY += _vy * dt;
    frA += _va * dt;
    frA = -(((-frA + 180) % 360 + 360) % 360 - 180);

    final wantTool = spec.tool;
    toolK += ((wantTool ? 1 : 0) - toolK) * min(1, dt * (wantTool ? 10 : 14));
    final wantBlush = _petting || spec.blush;
    blushK += ((wantBlush ? 1 : 0) - blushK) * min(1, dt * (wantBlush ? 7 : 4));
    mouthK += (p.mouth - mouthK) * min(1, dt * 10);

    // 眼神
    final h = -pts[6].y;
    var gx = 0.0, gy = 0.0;
    void aim(double lx, double ly, [double m = 4]) {
      final ex = lx, ey = ly + h * .42, l = sqrt(ex * ex + ey * ey);
      if (l == 0) return;
      final s = min(m, l * .05);
      gx = ex / l * s;
      gy = ey / l * s;
    }

    if (toolK > .3) {
      final tp = sisiToolPose(t, pts, p.attached);
      final ex = tp.tipX, ey = tp.tipY + h * .42, l = sqrt(ex * ex + ey * ey);
      if (l > 0) {
        gx = ex / l * 3.6;
        gy = ey / l * 3.6;
      }
    } else if (p.look == 'around') {
      gx = sin(t / 1000 * 2.6) * 4;
      gy = -1.5;
    } else if (p.look == 'down') {
      gx = sin(t / 1000 * 1.1) * 2.6; // 一行一行往下读
      gy = 2.6;
    } else if (p.look == 'up') {
      gx = 0;
      gy = -2.4;
    } else if (local != null) {
      aim(local.dx, local.dy);
    } else {
      if (t > _wander.next) {
        final r = _rnd.nextDouble();
        _wander = (
          x: r < .45 ? 0 : _between(-3.5, 3.5),
          y: r < .45 ? 0 : _between(-2, 1.5),
          next: t + _between(1600, 4200),
        );
      }
      gx = _wander.x;
      gy = _wander.y;
    }
    gazeX += (gx - gazeX) * min(1, dt * 12);
    gazeY += (gy - gazeY) * min(1, dt * 12);
    if (t > _nextBlink && eyes != 'closed' && eyes != 'flat') {
      blink = 0;
      _nextBlink = t + _between(2600, 6000);
    }
    blink += (1 - blink) * min(1, dt * 14);

    // 摸的时候冒爱心
    if (_petting && !quiet && _rubAt != null && t > _nextHeart) {
      final c = cos(frA * _deg), s = sin(frA * _deg), l = _toLocal(_rubAt!);
      final bx = l.dx.clamp(-24.0, 24.0) + (_rnd.nextDouble() - .5) * 16, by = pts[6].y - 4;
      final dx = s, dy = -c - .55, dl = sqrt(dx * dx + dy * dy);
      hearts.add(
        SisiHeart(
          frX + (bx * c - by * s) * frS,
          frY + (bx * s + by * c) * frS,
          dx / dl,
          dy / dl,
          t,
          _heartColors[_rnd.nextInt(_heartColors.length)],
          .75 + _rnd.nextDouble() * .5,
          _rnd.nextDouble() * 6,
          _rnd.nextDouble() - .5,
        ),
      );
      _nextHeart = _burst > 1 ? t + 40 : t + _between(170, 320);
      if (_burst > 0) _burst--;
    }
    hearts.removeWhere((e) => t - e.t0 >= 1300);
    look = (eyes: eyes, zz: p.zz, slide: p.slide, attached: p.attached, petting: _petting);
  }

  ({
    String key,
    String? alt,
    double k,
    double ln,
    String eyes,
    double slide,
    double ox,
    double oy,
    bool zz,
    String? look,
    bool attached,
    double mouth,
  })
  _pose(double t) {
    final on = attached, fl = !on;
    var key = on ? 'bell' : 'ball';
    String? alt;
    var k = 0.0, ln = 0.0, slide = 0.0, ox = 0.0, oy = 0.0, mouth = 0.0;
    var zz = false;
    final s = spec;
    var look = s.look;
    var eyes = s.eyes;
    if (on && t < _impactUntil) key = 'squash';
    if (fl && !pressed) {
      final ph = sin(t / 1000 * 2.1);
      oy = ph * 4;
      alt = 'ballWide';
      k = (1 - ph) / 2 * .35;
    }
    if (on) {
      alt = 'bellBreath';
      k = (sin(t / 1000 * pi * 2 / 3.6) + 1) / 2 * .28;
    }
    if (s.breathe) {
      alt = on ? 'bellBreath' : 'ballWide';
      k = (sin(t / 1000 * pi * 2 / 3.2) + 1) / 2;
      zz = s.zz;
    }
    if (status == 'voice') {
      // 跟着音量鼓起来
      alt = on ? 'bellBreath' : 'ballWide';
      k = (.15 + level * .85).clamp(0.0, 1.0);
    }
    if (status == 'reading') {
      // 一边读一边轻轻点头
      oy += sin(t / 1000 * 2.2) * 1.2;
    }
    final a = action;
    final p = a == null ? 0.0 : (t - a.start) / a.duration;
    final env = a == null ? 0.0 : min(1.0, min(p * 5, (1 - p) * 5));
    if (a != null && !pressed) {
      switch (a.name) {
        case 'melt':
          key = on ? 'melt' : 'droop';
          alt = null;
        case 'sway':
          ln = sin(p * pi * 2 * 2.2) * 13 * env;
        case 'peek':
          key = on ? 'stretch' : 'tall';
          alt = null;
          look = 'around';
        case 'hop':
          key = p < .2
              ? (on ? 'squash' : 'ballWide')
              : p < .6
              ? (on ? 'stretch' : 'tall')
              : key;
          alt = null;
        case 'doze':
          alt = on ? 'bellBreath' : 'ballWide';
          k = (sin(t / 1000 * pi * 2 / 3.2) + 1) / 2;
          eyes = 'closed';
          zz = true;
        case 'surprise':
          key = p < .14 ? (on ? 'squash' : 'ballWide') : (on ? 'stretch' : 'tall');
          alt = null;
          eyes = 'surprise';
        case 'nuzzle':
          if (on) {
            slide = sin(p * pi) * 36;
            ln = cos(p * pi) * 9 * env;
          } else {
            ox = sin(p * pi * 2) * 22;
            oy += -(1 - cos(p * pi * 2)) * 10;
            ln = cos(p * pi * 2) * 8 * env;
          }
        case 'hide':
          key = p < .62 ? (on ? 'hide' : 'tiny') : (on ? 'stretch' : 'tall');
          alt = null;
          eyes = p < .62 ? 'lid' : (status == 'oops' ? 'surprise' : 'open');
        case 'settle':
          alt = on ? 'squash' : 'ballWide';
          k = .5 * exp(-4 * p) * sin(3 * pi * p).abs();
        case 'glitch':
          ox = sin(p * 60) * 2 * (1 - p);
        case 'giggle':
          // 憋笑：小幅快速抖，身体一鼓一鼓
          ln = sin(p * pi * 2 * 6) * 4 * env;
          alt = on ? 'squash' : 'ballWide';
          k = (.25 + .25 * sin(p * pi * 2 * 6)).abs() * env;
          eyes = 'happy';
        case 'yawn':
          // 先往上伸，嘴张开，再塌下来
          if (p < .55) {
            key = on ? 'stretch' : 'tall';
            alt = null;
            mouth = sin(p / .55 * pi);
          } else {
            key = on ? 'melt' : 'droop';
            alt = null;
            k = 0;
          }
          eyes = 'closed';
        case 'huff':
          key = on ? 'squash' : 'ballWide';
          alt = null;
          ox = sin(p * 40) * 1.6 * (1 - p);
      }
    }
    return (
      key: key,
      alt: alt,
      k: k,
      ln: ln,
      eyes: eyes,
      slide: slide,
      ox: ox,
      oy: oy,
      zz: zz,
      look: look,
      attached: on,
      mouth: mouth,
    );
  }

  /// 画布坐标 → 身体坐标（frame 变换的逆）
  Offset _toLocal(Offset c) {
    final co = cos(frA * _deg), si = sin(frA * _deg);
    final dx = (c.dx - frX) / frS, dy = (c.dy - frY) / frS;
    return Offset(dx * co + dy * si, -dx * si + dy * co);
  }

  /// 是否有东西在动（静下来时降到 30 帧省电）。
  bool get busy {
    if (pressed || action != null || hearts.isNotEmpty || _petting || (toolK > .01 && toolK < .99) || blink < .97) {
      return true;
    }
    if (status == 'voice' || toolK > .5 || !attached) return true;
    final moving = _vs.abs() * 40 + _va.abs() + _vx.abs() + _vy.abs();
    if (moving > .5) return true;
    for (final p in pts) {
      if (p.vx.abs() + p.vy.abs() > .3) return true;
    }
    return false;
  }
}

/// 手和笔的位置：手在外侧肩膀旁，笔往身体那边斜，笔尖着地。
({double hx, double hy, double ang, double tipX, double tipY}) sisiToolPose(
  double t,
  List<SisiPoint> p,
  bool attached,
) {
  final s = p[9];
  final w = t / 1000 * pi * 2 * 2.3;
  final hx = s.x + (attached ? 6 : 5) + sin(w) * 2.6;
  final hy = s.y + (attached ? 6 : 1) - sin(w * .5).abs() * 1.4;
  final ang = -36 + sin(w + .7) * 7;
  final r = ang * _deg;
  return (hx: hx, hy: hy, ang: ang, tipX: hx - sin(r) * 13, tipY: hy + cos(r) * 13);
}

// ───────────────────────── 配色 ─────────────────────────

/// 原版的黑白两套：黑色在浅色背景上，白色在深色背景上。
class SisiColors {
  const SisiColors({
    required this.body,
    required this.eye,
    required this.rim,
    required this.shine,
    required this.pen,
    required this.penLine,
  });
  final Color body, eye, rim, shine, pen, penLine;
  static const black = SisiColors(
    body: Color(0xFF0E0E10),
    eye: Color(0xFFF4F4EE),
    rim: Color(0x29FFFFFF),
    shine: Color(0x33FFFFFF),
    pen: Color(0xFFF4F4EE),
    penLine: Color(0xFF0E0E10),
  );
  static const white = SisiColors(
    body: Color(0xFFF6F5F1),
    eye: Color(0xFF17181B),
    rim: Color(0x3D14161C),
    shine: Color(0xF2FFFFFF),
    pen: Color(0xFF17181B),
    penLine: Color(0xFFF6F5F1),
  );
}

const _blushColor = Color(0xFFFF8FAB);
const _zzColor = Color(0xFF888780);

// ───────────────────────── 绘制 ─────────────────────────

class SisiPainter extends CustomPainter {
  SisiPainter(this.sim, this.clock, this.colors, {super.repaint});
  final SisiSim sim;
  final double Function() clock; // 毫秒
  final SisiColors colors;

  @override
  void paint(Canvas canvas, Size size) {
    final t = clock();
    final k = size.shortestSide / 64;
    canvas.save();
    canvas.translate((size.width - 64 * k) / 2, (size.height - 64 * k) / 2);
    canvas.scale(k);
    final slide = sim.look.slide;
    final e = sim.attached ? sim.edge : null;
    final sx = e == SisiEdge.top || e == SisiEdge.bottom ? slide : 0.0;
    final sy = e == SisiEdge.left || e == SisiEdge.right ? slide : 0.0;
    canvas.save();
    canvas.translate(sim.frX + sx, sim.frY + sy);
    canvas.rotate(sim.frA * _deg);
    canvas.scale(sim.frS);
    _figure(canvas, t);
    canvas.restore();
    _hearts(canvas, t, Offset(sx, sy));
    canvas.restore();
  }

  void _figure(Canvas canvas, double t) {
    final p = sim.pts;
    final outline = Path()..moveTo(p[0].x, p[0].y);
    for (var s = 0; s < 4; s++) {
      final b = p[s * 3 + 1], c = p[s * 3 + 2], d = p[s * 3 + 3];
      outline.cubicTo(b.x, b.y, c.x, c.y, d.x, d.y);
    }
    final body = Path.from(outline)..close();
    canvas.drawPath(body, Paint()..color = colors.body);
    canvas.drawPath(
      outline,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = .9
        ..color = colors.rim,
    );

    // 高光：沿轮廓取朝左上方的那一段，往里收一点
    final h = -p[6].y, cy = -h * .46;
    final ca = cos(sim.frA * _deg), sa = sin(sim.frA * _deg);
    const l0 = -.62, l1 = -.78;
    final llx = l0 * ca + l1 * sa, lly = -l0 * sa + l1 * ca;
    final hl = Path();
    var on = false;
    double bz(double a, double b, double c, double d, double t) {
      final u = 1 - t;
      return u * u * u * a + 3 * u * u * t * b + 3 * u * t * t * c + t * t * t * d;
    }

    for (var s = 0; s < 4; s++) {
      final a = p[s * 3], b = p[s * 3 + 1], c = p[s * 3 + 2], d = p[s * 3 + 3];
      for (var i = 0; i < 24; i++) {
        final u = i / 24;
        final x = bz(a.x, b.x, c.x, d.x, u), y = bz(a.y, b.y, c.y, d.y, u);
        final nx = x, ny = y - cy, nl = sqrt(nx * nx + ny * ny);
        final ok = nl > 0 && y <= -h * .3 && (nx * llx + ny * lly) / nl > .84;
        if (ok) {
          final px = x * .84, py = y + (cy - y) * .16;
          on ? hl.lineTo(px, py) : hl.moveTo(px, py);
          on = true;
        } else {
          on = false;
        }
      }
    }
    canvas.drawPath(
      hl,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.6
        ..strokeCap = StrokeCap.round
        ..color = colors.shine,
    );

    // 眼睛
    final inv = cos(sim.frA * _deg) < -.5;
    final ey = -h * .42 + sim.gazeY, sh = sim.lean * (h * .42 / 57);
    final x1 = -11 + sim.gazeX + sh, x2 = 11 + sim.gazeX + sh, yb = ey + 6.5;
    final fill = Path(), line = Path();
    void arcUp(double x) => inv
        ? (line
            ..moveTo(x - 5, ey - 3)
            ..quadraticBezierTo(x, ey + 6, x + 5, ey - 3))
        : (line
            ..moveTo(x - 5, ey + 3)
            ..quadraticBezierTo(x, ey - 6, x + 5, ey + 3));
    void arcDown(double x) => inv
        ? (line
            ..moveTo(x - 5, ey - 2)
            ..quadraticBezierTo(x, ey - 6, x + 5, ey - 2))
        : (line
            ..moveTo(x - 5, ey + 2)
            ..quadraticBezierTo(x, ey + 6, x + 5, ey + 2));
    for (final (x, side) in [(x1, -1), (x2, 1)]) {
      switch (sim.look.eyes) {
        case 'open':
          fill.addPath(_pill(x, yb, 10, max(1, 13 * sim.blink)), Offset.zero);
        case 'lid':
          fill.addPath(_lidded(x, yb, 10, 6), Offset.zero);
        case 'focus':
          fill.addPath(_lidded(x, yb, 10.5, 8.5), Offset.zero);
        case 'surprise':
          fill.addPath(_pill(x, yb + .5, 13.2, max(1.6, 13.2 * sim.blink)), Offset.zero);
        case 'flat':
          fill.addPath(_pill(x, yb, 10, 3.2), Offset.zero);
        case 'wink':
          side < 0 ? fill.addPath(_pill(x, yb, 10, max(1, 13 * sim.blink)), Offset.zero) : arcUp(x);
        case 'happy':
          arcUp(x);
        case 'closed':
          arcDown(x);
        case 'worry': // 新：内侧眼角抬起，八字眉的感觉
          fill.addPath(_slanted(x, yb, 10, side, inner: 9, outer: 5.8), Offset.zero);
        case 'angry': // 新：内侧眼角压低
          fill.addPath(_slanted(x, yb, 10.5, side, inner: 5.4, outer: 8.8), Offset.zero);
      }
    }
    canvas.drawPath(fill, Paint()..color = colors.eye);
    canvas.drawPath(
      line,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..strokeCap = StrokeCap.round
        ..color = colors.eye,
    );

    // 打哈欠的嘴
    if (sim.mouthK > .02) {
      final my = inv ? ey - 12 : ey + 13;
      canvas.drawOval(
        Rect.fromCenter(center: Offset(sim.gazeX + sh, my), width: 5 * sim.mouthK + 1, height: 7 * sim.mouthK + .5),
        Paint()..color = colors.eye.withValues(alpha: .92),
      );
    }

    // 腮红：三道斜线
    if (sim.blushK > .01) {
      final len = 3.6 * (.4 + .6 * sim.blushK);
      final bl = Path();
      for (final (x, side) in [(x1, -1), (x2, 1)]) {
        final bx = x + side * 7.5, by = inv ? ey - 11.5 : ey + 11.5;
        for (var i = -1; i <= 1; i++) {
          final mx = bx + i * 4.1, my = by + i.abs() * .4;
          bl
            ..moveTo(mx - len * .42, my + len * .5)
            ..lineTo(mx + len * .42, my - len * .5);
        }
      }
      canvas.drawPath(
        bl,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.3
          ..strokeCap = StrokeCap.round
          ..color = _blushColor.withValues(alpha: sim.blushK.clamp(0, 1)),
      );
    }

    // zz
    if (sim.look.zz) {
      for (var i = 0; i < 3; i++) {
        final ph = ((t / 1000) / 2.4 + i / 3) % 1;
        canvas.drawCircle(
          Offset(16 + ph * 16, -h - 4 - ph * 28),
          1.6 + ph * 2.6,
          Paint()..color = _zzColor.withValues(alpha: sin(ph * pi) * .75),
        );
      }
    }

    // 笔
    if (sim.toolK >= .02) {
      final tp = sisiToolPose(t, p, sim.look.attached);
      canvas.save();
      canvas.translate(tp.hx, tp.hy);
      canvas.rotate(tp.ang * _deg);
      canvas.scale(max(.001, sim.toolK));
      final pen = Path()
        ..moveTo(-3.6, -25)
        ..arcToPoint(const Offset(3.6, -25), radius: const Radius.circular(3.6))
        ..lineTo(3.6, 4)
        ..lineTo(0, 13)
        ..lineTo(-3.6, 4)
        ..close();
      canvas.drawPath(pen, Paint()..color = colors.pen);
      final ink = Paint()
        ..style = PaintingStyle.stroke
        ..strokeJoin = StrokeJoin.round
        ..color = colors.penLine;
      canvas.drawPath(pen, ink..strokeWidth = 1.5);
      canvas.drawLine(const Offset(-3.6, 4), const Offset(3.6, 4), ink..strokeWidth = 1.1);
      final hand = Rect.fromCenter(center: Offset.zero, width: 14.4, height: 12.4);
      canvas.drawOval(hand, Paint()..color = colors.body);
      canvas.drawOval(
        hand,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = .8
          ..color = colors.rim,
      );
      canvas.drawArc(
        Rect.fromCircle(center: Offset.zero, radius: 5),
        pi * 1.15,
        pi * .4,
        false,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.6
          ..strokeCap = StrokeCap.round
          ..color = colors.shine,
      );
      canvas.restore();
    }
  }

  static final _heartPath = Path()
    ..moveTo(0, 7)
    ..cubicTo(-6, 2.5, -9, -.5, -9, -4)
    ..cubicTo(-9, -7, -6.5, -8.5, -4.5, -8.5)
    ..cubicTo(-2.5, -8.5, -1, -7.3, 0, -5.5)
    ..cubicTo(1, -7.3, 2.5, -8.5, 4.5, -8.5)
    ..cubicTo(6.5, -8.5, 9, -7, 9, -4)
    ..cubicTo(9, -.5, 6, 2.5, 0, 7)
    ..close();

  void _hearts(Canvas canvas, double t, Offset slide) {
    for (final h in sim.hearts) {
      final k = (t - h.t0) / 1300;
      if (k < 0 || k > 1) continue;
      final eo = 1 - pow(1 - k, 3);
      final u = min(1.0, k / .22);
      final pop = 1 + 2.7 * pow(u - 1, 3) + 1.7 * pow(u - 1, 2);
      final s = h.s * max(.01, pop) * (1 - .25 * k);
      final sw = sin(k * 5 + h.ph) * 7 * k;
      final x = h.x + h.vx * 58 * eo - h.vy * sw + slide.dx, y = h.y + h.vy * 58 * eo + h.vx * sw + slide.dy;
      final o = k < .65 ? 1.0 : max(0.0, 1 - (k - .65) / .35);
      canvas.save();
      canvas.translate(x, y);
      canvas.rotate(h.dr * 14 * k * _deg);
      canvas.scale(s);
      canvas.drawPath(_heartPath, Paint()..color = h.c.withValues(alpha: o));
      canvas.restore();
    }
  }

  static Path _pill(double cx, double yb, double w, double h) {
    final r = min(w, h) / 2;
    return Path()..addRRect(RRect.fromRectAndRadius(Rect.fromLTWH(cx - w / 2, yb - h, w, h), Radius.circular(r)));
  }

  static Path _lidded(double cx, double yb, double w, double h) {
    const rt = 2.4;
    final rx = w / 2, ry = min(w / 2, h - rt), x0 = cx - w / 2, top = yb - h;
    return Path()
      ..moveTo(x0, top + rt)
      ..arcToPoint(Offset(x0 + rt, top), radius: const Radius.circular(rt))
      ..lineTo(x0 + w - rt, top)
      ..arcToPoint(Offset(x0 + w, top + rt), radius: const Radius.circular(rt))
      ..lineTo(x0 + w, yb - ry)
      ..arcToPoint(Offset(x0, yb - ry), radius: Radius.elliptical(rx, ry))
      ..close();
  }

  /// 斜上眼皮：inner / outer 是内外侧眼角离底部的高度。side=-1 是左眼（内侧在右）。
  static Path _slanted(double cx, double yb, double w, int side, {required double inner, required double outer}) {
    final x0 = cx - w / 2, x1 = cx + w / 2;
    final hl = side < 0 ? outer : inner, hr = side < 0 ? inner : outer;
    final rx = w / 2, ry = min(w / 2, min(hl, hr) - 1);
    return Path()
      ..moveTo(x0, yb - hl)
      ..lineTo(x1, yb - hr)
      ..lineTo(x1, yb - ry)
      ..arcToPoint(Offset(x0, yb - ry), radius: Radius.elliptical(rx, ry))
      ..close();
  }

  @override
  bool shouldRepaint(SisiPainter old) => old.colors != colors || old.sim != sim;
}

// ───────────────────────── 组件 ─────────────────────────

/// 思思 2.0。[act] 用 Deeply 的动作名（见 [sisiStatusFor]）。
/// [size] 是 64 格画布的边长；身体在贴边时会伸出画布外，不裁切。
class Sisi2 extends StatefulWidget {
  const Sisi2({
    super.key,
    required this.act,
    this.size = 72,
    this.motion = true,
    this.dark = false,
    this.edge,
    this.idleMoods = true,
    this.quiet = false,
    this.level,
    this.colors,
  });
  final String act;
  final double size;
  final bool motion, dark, idleMoods;

  /// 安静模式：不冒爱心。
  final bool quiet;
  final SisiEdge? edge;
  final ValueListenable<double>? level;
  final SisiColors? colors;

  @override
  State<Sisi2> createState() => _Sisi2State();
}

class _Sisi2State extends State<Sisi2> with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  final _repaint = ValueNotifier(0);
  final _sim = SisiSim();
  double _now = 0, _lastFrame = 0, _lastPaint = 0;
  Offset? _lastGlobal;
  double _lastMoveAt = 0;
  Offset? _rubLast, _downAt;
  double _downTime = 0;

  double get _k => widget.size / 64;

  @override
  void initState() {
    super.initState();
    _sim
      ..edge = widget.edge
      ..idleMoods = widget.idleMoods
      ..quiet = widget.quiet
      ..night = _isNight();
    _sim.setBase(widget.act, 0);
    _sim.settle();
    _ticker = createTicker(_tick);
    if (widget.motion) _ticker.start();
    GestureBinding.instance.pointerRouter.addGlobalRoute(_onGlobalPointer);
  }

  static bool _isNight() {
    final h = DateTime.now().hour;
    return h >= 23 || h < 5;
  }

  @override
  void didUpdateWidget(Sisi2 old) {
    super.didUpdateWidget(old);
    _sim
      ..edge = widget.edge
      ..idleMoods = widget.idleMoods
      ..quiet = widget.quiet;
    if (old.act != widget.act) {
      _sim.setBase(widget.act, _now);
      if (!widget.motion) _sim.settle();
    }
    if (old.edge != widget.edge && !widget.motion) _sim.settle();
    if (widget.motion && !_ticker.isActive) _ticker.start();
    if (!widget.motion && _ticker.isActive) {
      _ticker.stop();
      _sim.settle();
    }
    _repaint.value++;
  }

  @override
  void dispose() {
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_onGlobalPointer);
    _ticker.dispose();
    _repaint.dispose();
    super.dispose();
  }

  // 屏幕上任何地方点按，她都会往那边看两眼
  void _onGlobalPointer(PointerEvent e) {
    if (e is! PointerDownEvent && !(e is PointerMoveEvent && e.down)) return;
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.attached) return;
    final local = box.globalToLocal(e.position);
    final off = Offset((box.size.width - widget.size) / 2, (box.size.height - widget.size) / 2);
    _sim
      ..cursor = (local - off) / _k
      ..cursorUntil = _now + 2600;
  }

  void _tick(Duration elapsed) {
    _now = elapsed.inMicroseconds / 1000;
    final t = _now;
    final dt = min(.1, _lastFrame == 0 ? 1 / 60 : (t - _lastFrame) / 1000);
    _lastFrame = t;
    _sim.night = _isNight();
    _sim.level = widget.level?.value ?? 0;

    // 整体在屏幕上移动的速度（拖动时用来往后坠）
    final box = context.findRenderObject() as RenderBox?;
    if (box != null && box.attached && box.hasSize) {
      final g = box.localToGlobal(Offset.zero);
      if (_lastGlobal != null && dt > 0) {
        final v = (g.dx - _lastGlobal!.dx) / _k / max(8, dt * 1000);
        _sim.moveVX += (v - _sim.moveVX) * .5;
        if (v.abs() > .001) _lastMoveAt = t;
      }
      if (t - _lastMoveAt > 80) _sim.moveVX *= .8;
      _lastGlobal = g;
    }

    var left = dt;
    while (left > 1e-6) {
      final s = min(left, 1 / 120);
      _sim.step(s, t);
      left -= s;
    }
    final fps = _sim.busy ? 60 : 30;
    if (t - _lastPaint >= 1000 / fps - 2) {
      _lastPaint = t;
      _repaint.value++;
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = widget.colors ?? (widget.dark ? SisiColors.white : SisiColors.black);
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (e) {
        _downAt = e.localPosition;
        _downTime = _now;
      },
      onPointerMove: (e) {
        final p = e.localPosition / _k;
        if (_rubLast != null) _sim.rubAt(p, p - _rubLast!);
        _rubLast = p;
      },
      onPointerUp: (e) {
        // 轻点（没怎么动、很快松手）算一下「点」，连点就是摸一摸
        if (_downAt != null && (e.localPosition - _downAt!).distance < 14 && _now - _downTime < 350) {
          _sim.tap(e.localPosition / _k, _now);
        }
        _downAt = null;
        _rubLast = null;
        _sim.rubEnd();
      },
      onPointerCancel: (_) {
        _rubLast = null;
        _sim.rubEnd();
      },
      child: RepaintBoundary(
        child: CustomPaint(
          size: Size.square(widget.size),
          painter: SisiPainter(_sim, () => _now, colors, repaint: _repaint),
        ),
      ),
    );
  }
}
