import 'dart:async';
import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../chat/chat_controller.dart';
import '../data/chat_store.dart';

/// 宠物此刻在做什么。只看事件，不花 token：
/// 模型在想 → thinking；在出字 → typing；答完 → happy；出错 → error；很久没人理 → sleeping。
class PetMood {
  const PetMood({this.act = 'idle', this.bubble, this.bubbleId = 0});
  final String act;
  final String? bubble;
  final int bubbleId;
  PetMood copyWith({String? act, String? bubble, bool clearBubble = false, int? bubbleId}) => PetMood(
    act: act ?? this.act,
    bubble: clearBubble ? null : (bubble ?? this.bubble),
    bubbleId: bubbleId ?? this.bubbleId,
  );
}

class PetNotifier extends Notifier<PetMood> {
  Timer? _back, _sleep, _bubble;
  final _rnd = Random();
  String _rest = 'idle'; // 平时的样子：idle 或剧情心情对应的动作
  bool _busy = false;
  bool _dragging = false; // 拖动中动作锁定为 react-drag，平时的样子不能把它盖掉

  static const _pokeLines = ['嗯？', '在呢', '别戳啦', '痒…', '要聊点什么吗', '嘿嘿', '（伸了个懒腰）', '我一直在'];
  static const _wakeLines = ['唔…你回来啦', '我没睡！', '（揉眼睛）'];

  @override
  PetMood build() {
    ref.onDispose(() {
      _back?.cancel();
      _sleep?.cancel();
      _bubble?.cancel();
    });
    ref.listen(genProvider, (prev, next) {
      if (next.busy) {
        _busy = true;
        _sleep?.cancel();
        _set(next.phase == GenPhase.typing ? 'typing' : 'thinking');
      } else if (prev?.busy == true) {
        _busy = false;
        final chat = ref.read(chatsProvider.notifier).byId(prev!.chatId);
        final last = chat == null || chat.messages.isEmpty ? null : chat.messages.last;
        if (last?.error != null) {
          _flash('error', 2600);
        } else {
          _flash('happy', 1400);
        }
      }
    });
    _armSleep();
    return const PetMood();
  }

  /// 剧情心情变了（来自角色扮演回复开头的【心情：X】对应的动作）。
  void setRest(String act) {
    _rest = act;
    if (!_busy && !_dragging && _back == null && state.act != 'sleeping') _set(act);
  }

  void poke({String? line}) {
    if (_busy) return;
    final wasAsleep = state.act == 'sleeping';
    _flash('poke-left', 700);
    say(line ?? (wasAsleep ? _wakeLines : _pokeLines)[_rnd.nextInt(wasAsleep ? _wakeLines.length : _pokeLines.length)]);
  }

  void dragStart() {
    _back?.cancel();
    _back = null;
    _sleep?.cancel();
    _dragging = true;
    _set('react-drag');
  }

  void dragEnd() {
    _dragging = false;
    _flash('happy', 900);
  }

  void say(String text, {int ms = 2600}) {
    _bubble?.cancel();
    state = state.copyWith(bubble: text, bubbleId: state.bubbleId + 1);
    _bubble = Timer(Duration(milliseconds: ms), () => state = state.copyWith(clearBubble: true));
  }

  /// 有人碰过 / 聊过，重新计时入睡。
  void touch() => _armSleep();

  void _flash(String act, int ms) {
    _back?.cancel();
    _set(act);
    _back = Timer(Duration(milliseconds: ms), () {
      _back = null;
      if (!_busy && !_dragging) _set(_rest);
    });
    _armSleep();
  }

  void _set(String act) {
    if (state.act != act) state = state.copyWith(act: act);
  }

  void _armSleep() {
    _sleep?.cancel();
    _sleep = Timer(const Duration(seconds: 90), () {
      if (!_busy && !_dragging) _set('sleeping');
    });
  }
}

final petProvider = NotifierProvider<PetNotifier, PetMood>(PetNotifier.new);
