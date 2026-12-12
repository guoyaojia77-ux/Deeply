import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../characters/library_sheet.dart';
import '../chat/chat_controller.dart';
import '../core/edge.dart';
import '../core/settings.dart';
import '../core/tokens.dart';
import '../core/widgets.dart';
import '../data/characters.dart';
import '../data/chat_store.dart';
import '../kernel/api.dart';
import '../kernel/kernel.dart';
import 'pet_controller.dart';
import 'pet_pack.dart';
import 'pet_sheet.dart';
import 'pet_view.dart';
import 'petting.dart';
import 'sisi.dart';

/// 剧情心情 → 动作名（形象包自己没写 moods 时用这套）。
const defaultMoods = {
  '平静': 'idle',
  '开心': 'mood-happy',
  '害羞': 'mood-shy',
  '生气': 'mood-angry',
  '难过': 'mood-sad',
  '困了': 'sleeping',
  '惊讶': 'notification',
};

/// 对话页上的宠物。两种待的地方：
/// - 趴在输入框上沿（默认）：对话里平时只露出脑袋，有动静才站起来；
/// - 贴在屏幕左右边：对话里平时半个身子藏在屏幕外。
/// 轻点逗它；拖动换位置，松手时靠近输入框就趴上去，否则贴边；长按展开半圈菜单，按住滑到某项松手即选。
class PetLayer extends ConsumerStatefulWidget {
  const PetLayer({super.key, required this.topLimit, required this.bottomLimit});
  final double topLimit, bottomLimit;

  static double perchedHeight(PetPack? pack, PetSize size) {
    final height = 92 * (pack?.scale ?? 1) * size.scale;
    return (height * (pack?.perchLine ?? 1) - 4).clamp(0, height);
  }

  @override
  ConsumerState<PetLayer> createState() => _PetLayerState();
}

class _Item {
  const _Item(this.icon, this.label, this.run);
  final IconData icon;
  final String label;
  final void Function() run;
}

class _PetLayerState extends ConsumerState<PetLayer> {
  Offset? _drag; // 拖动中的左上角
  bool _menu = false;
  int? _hot;
  static const _radius = 100.0;
  // 宠物框的大小：默认 80×92，形象包可以用 display.scale 放大（细节多的人形角色要大一点才看得清）
  double _w = 80, _h = 92;
  final _pets = PettingDetector();
  String? _petId;

  List<_Item> _items() => [
    _Item(Icons.add_comment_outlined, '新对话', () => ref.read(currentChatProvider.notifier).open(null)),
    _Item(Icons.chat_bubble_outline_rounded, '陪我聊', () => ref.read(genProvider.notifier).openCompanion()),
    _Item(Icons.auto_stories_outlined, '演故事', () => showLibrarySheet(context)),
    _Item(Icons.visibility_off_outlined, '藏起来', () {
      hidePetForHour(context, ref.read(settingsProvider.notifier));
    }),
    _Item(Icons.pets_outlined, '宠物设置', () => showPetSheet(context)),
  ];

  /// 菜单项围着宠物朝屏幕里侧排成半圈。
  /// 贴边时朝屏幕里侧展开；趴在输入框上时朝上方展开。
  List<Offset> _spots(Offset center, bool left, {required bool perch, required double width}) {
    final n = _items().length;
    return [
      for (var i = 0; i < n; i++)
        () {
          if (perch) {
            final a = (-200 + 130 * i / (n - 1)) * pi / 180;
            final p = center + Offset(cos(a) * 110 * (left ? -1 : 1), sin(a) * 110);
            return Offset(p.dx.clamp(32, width - 32), p.dy);
          }
          final a = (-70 + 140 * i / (n - 1)) * pi / 180;
          final dx = cos(a) * _radius * (left ? 1 : -1);
          return center + Offset(dx, sin(a) * _radius);
        }(),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final s = ref.watch(settingsProvider);
    final pet = ref.watch(petProvider);
    ref.watch(chatsProvider);
    final chat = ref.read(chatsProvider.notifier).byId(ref.watch(currentChatProvider));
    ref.watch(bookProvider);
    final ch = ref.read(bookProvider.notifier).char(chat?.characterId);
    final kb = View.of(context).viewInsets.bottom > 0; // Scaffold 会把键盘高度从 MediaQuery 里拿掉
    final id = resolvePetId((chat != null && chat.mode != 'ask' ? ch?.pet : null) ?? s.petId);
    // 打字时形象包宠物让位；思思个子小，吸在输入框上沿跟着一起上去，不消失
    if (!s.petOn || ref.watch(petHiddenProvider) || (kb && !isSisiId(id))) {
      return const SizedBox.shrink();
    }

    // 剧情心情 → 平时的样子
    final mood = chat?.mode == 'rp' ? chat?.mood : null;
    final pack = isSisiId(id) ? null : ref.watch(petPackProvider(id)).value;
    final k = (pack?.scale ?? 1.0) * s.petSize.scale;
    _w = 80 * k;
    _h = 92 * k;
    final rest = mood == null ? 'idle' : (pack?.moods[mood] ?? defaultMoods[mood] ?? 'idle');
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) ref.read(petProvider.notifier).setRest(rest);
    });

    return ValueListenableBuilder<double?>(
      valueListenable: ref.watch(composerTopProvider),
      builder: (context, edge, _) => LayoutBuilder(
        builder: (context, c) {
          final lo = widget.topLimit, hi = max(lo, c.maxHeight - widget.bottomLimit - _h);
          // 对话里平时半个身子藏在屏幕边上「探头」，不挡字；有动静（思考、打字、被逗）或气泡时才完全出来
          const active = {'thinking', 'typing', 'happy', 'error', 'poke-left', 'react-drag'};
          // 思思不说话，全靠动作和表情回应
          final isSisi = isSisiId(id);
          final showBubble = !isSisi && !s.petQuiet && pet.bubble != null && !_menu;
          final calm = !active.contains(pet.act) && !showBubble && !_menu && _drag == null;
          final perch = s.petPerch && edge != null;
          final Offset restPos;
          if (perch) {
            // 趴在输入框上沿：形象包里标的那条线对齐输入框上沿，线以下藏到框后面。
            // 露多少、怎么趴，由每只宠物自己的 perch 动作决定（见 PetPack.perchAct）
            // 思思不藏到框后面，而是像原版贴边那样吸附在输入框上沿
            final line = pack?.perchLine ?? 1.0;
            restPos = Offset(s.petX * max(0, c.maxWidth - _w), isSisi ? edge - _h : edge - _h * line + 4);
          } else {
            // 贴屏幕左右边时藏半个身子探头（思思也一样）
            final peek = chat != null && calm ? _w * .5 : 0.0;
            restPos = Offset(
              s.petLeft ? 2 - peek : c.maxWidth - _w - 2 + peek,
              (s.petY * c.maxHeight).clamp(lo, hi),
            );
          }
          final pos = _drag ?? restPos;
          // 趴着时只显示输入框上沿以上的部分（看起来是从框后面探出来）
          final shown = perch && _drag == null && !isSisi ? (edge - pos.dy).clamp(0.0, _h) : _h;
          final left = perch ? s.petX < .5 : s.petLeft;
          final center = pos + Offset(_w / 2, _h / 2);
          final spots = _menu ? _spots(center, left, perch: perch, width: c.maxWidth) : const <Offset>[];
          final items = _items();

          int? nearest(Offset g) {
            for (var i = 0; i < spots.length; i++) {
              if ((spots[i] - g).distance < 38) return i;
            }
            return null;
          }

          void choose(int i) {
            setState(() {
              _menu = false;
              _hot = null;
            });
            HapticFeedback.selectionClick();
            items[i].run();
          }

          final act = perch && pack != null && _drag == null
              ? pack.perchAct(pet.act, peek: chat != null && calm)
              : pet.act;
          final petWidget = isSisi
              ? Sisi2(
                  act: pet.act,
                  size: 70 * s.petSize.scale * .95,
                  motion: s.motion,
                  quiet: s.petQuiet,
                  colors: id == 'sisi-white' ? SisiColors.white : SisiColors.black,
                  // 趴在输入框上时吸附成扁扁一团；拖着、贴屏幕边时是圆团子
                  edge: _drag == null && perch ? SisiEdge.bottom : null,
                )
              : PetView(
                  id: id,
                  act: act,
                  height: id == 'sisi' ? 70 * s.petSize.scale : _h,
                  motion: s.motion,
                  dark: t.dark,
                  quiet: s.petQuiet,
                );

          return Stack(
            clipBehavior: Clip.none,
            children: [
              if (_menu)
                Positioned.fill(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTapDown: (_) => setState(() => _menu = false),
                    child: ColoredBox(color: Tok.black.withValues(alpha: .06)),
                  ),
                ),
              // 气泡
              if (showBubble)
                Positioned(
                  key: ValueKey(pet.bubbleId),
                  left: left ? pos.dx + 8 : null,
                  right: left ? null : c.maxWidth - pos.dx - _w + 8,
                  bottom: c.maxHeight - pos.dy + 2,
                  child: IgnorePointer(
                    child: TweenAnimationBuilder<double>(
                      tween: Tween(begin: 0, end: 1),
                      duration: const Duration(milliseconds: 240),
                      curve: Curves.easeOutBack,
                      builder: (_, v, child) => Transform.scale(
                        scale: .7 + .3 * v,
                        alignment: left ? Alignment.bottomLeft : Alignment.bottomRight,
                        child: Opacity(opacity: v.clamp(0, 1), child: child),
                      ),
                      child: Container(
                        constraints: const BoxConstraints(maxWidth: 180),
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                        decoration: BoxDecoration(
                          color: t.card,
                          borderRadius: BorderRadius.circular(t.controlCorner),
                          border: Border.all(color: t.sep, width: .5),
                          boxShadow: t.floatingShadow,
                        ),
                        child: Text(
                          pet.bubble!,
                          style: TextStyle(fontSize: Tok.captionSize, color: t.label),
                        ),
                      ),
                    ),
                  ),
                ),
              // 宠物本体
              AnimatedPositioned(
                duration: _drag == null ? const Duration(milliseconds: 380) : Duration.zero,
                curve: perch ? Curves.easeOutCubic : Curves.easeOutBack,
                left: pos.dx,
                top: pos.dy,
                width: _w,
                height: shown,
                child: ClipRect(
                  clipBehavior: isSisi ? Clip.none : Clip.hardEdge,
                  child: OverflowBox(
                    alignment: Alignment.topCenter,
                    minHeight: _h,
                    maxHeight: _h,
                    child: Semantics(
                      button: true,
                      label: '宠物，轻点逗它，长按打开菜单',
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () {
                          if (_menu) {
                            setState(() => _menu = false);
                            return;
                          }
                          HapticFeedback.selectionClick();
                          final m = chat?.mode == 'rp' ? chat?.mood : null;
                          ref.read(petProvider.notifier).poke(line: m == null ? null : '心情：$m');
                          // 「摸一摸」：所有宠物共用一套连点判定。count 从 3 起，之后每点一下继续算。
                          if (_petId != id) {
                            _pets.reset();
                            _petId = id;
                          }
                          final count = _pets.tap(DateTime.now().millisecondsSinceEpoch.toDouble());
                          if (count >= 3) {
                            final box = context.findRenderObject() as RenderBox?;
                            final local = Offset(pos.dx + _w / 2, pos.dy + _h / 2);
                            final center = box != null && box.attached ? box.localToGlobal(local) : local;
                            ref.read(kernelProvider).events.emit(Ev.petting, {
                              'petId': id,
                              'x': center.dx,
                              'y': center.dy,
                              'count': count,
                            });
                          }
                        },
                        onPanStart: (d) {
                          setState(() {
                            _menu = false;
                            _drag = pos;
                          });
                          ref.read(petProvider.notifier).dragStart();
                        },
                        onPanUpdate: (d) => setState(() => _drag = (_drag ?? pos) + d.delta),
                        onPanEnd: (_) {
                          final p = _drag ?? pos;
                          // 松手时脚离输入框上沿不远：趴上去；否则贴到近的那一边
                          if (edge != null && (p.dy + _h - edge).abs() < 90) {
                            final x = (p.dx / (c.maxWidth - _w)).clamp(0.0, 1.0);
                            ref.read(settingsProvider.notifier).update((s) => s.copyWith(petPerch: true, petX: x));
                          } else {
                            final toLeft = p.dx + _w / 2 < c.maxWidth / 2;
                            final y = (p.dy.clamp(lo, hi)) / c.maxHeight;
                            ref
                                .read(settingsProvider.notifier)
                                .update((x) => x.copyWith(petPerch: false, petLeft: toLeft, petY: y));
                          }
                          setState(() => _drag = null);
                          ref.read(petProvider.notifier).dragEnd();
                        },
                        onLongPressStart: (d) {
                          HapticFeedback.mediumImpact();
                          ref.read(petProvider.notifier).touch();
                          setState(() {
                            _menu = true;
                            _hot = null;
                          });
                        },
                        onLongPressMoveUpdate: (d) {
                          final h = nearest(pos + d.localPosition);
                          if (h != _hot) {
                            if (h != null) HapticFeedback.selectionClick();
                            setState(() => _hot = h);
                          }
                        },
                        onLongPressEnd: (d) {
                          final h = nearest(pos + d.localPosition);
                          if (h != null) choose(h); // 滑到某项松手：直接选；没滑：菜单留着，再点
                        },
                        child: Align(alignment: Alignment.bottomCenter, child: petWidget),
                      ),
                    ),
                  ),
                ),
              ),
              // 半圈菜单
              for (var i = 0; i < spots.length; i++)
                Positioned(
                  left: spots[i].dx - 30,
                  top: spots[i].dy - 30,
                  width: 60,
                  height: 60,
                  child: TweenAnimationBuilder<double>(
                    tween: Tween(begin: 0, end: 1),
                    duration: Duration(milliseconds: 220 + i * 40),
                    curve: Curves.easeOutBack,
                    builder: (_, v, child) => Transform.translate(
                      offset: (center - spots[i]) * (1 - v),
                      child: Opacity(opacity: v.clamp(0, 1), child: child),
                    ),
                    child: Pressable(
                      haptic: false,
                      onTap: () => choose(i),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          AnimatedContainer(
                            duration: const Duration(milliseconds: 120),
                            width: _hot == i ? 48 : 42,
                            height: _hot == i ? 48 : 42,
                            decoration: BoxDecoration(
                              color: _hot == i ? t.accent : t.card,
                              shape: BoxShape.circle,
                              boxShadow: t.floatingShadow,
                            ),
                            child: Icon(items[i].icon, size: 20, color: _hot == i ? t.onAccent : t.label),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            items[i].label,
                            maxLines: 1,
                            style: TextStyle(fontSize: Tok.captionSize, color: t.label, fontWeight: FontWeight.w500),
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
    );
  }
}

/// 宠物名字（给菜单、设置用）。
String petName(String id, List<PetInfo>? list) =>
    list?.where((p) => p.id == id).firstOrNull?.name ??
    (id == 'sisi'
        ? '思思'
        : id == 'sisi-white'
        ? '白思思'
        : '宠物');
