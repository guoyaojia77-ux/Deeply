import 'package:flutter_riverpod/flutter_riverpod.dart';

/// 从侧边栏搜索跳到某条消息：侧边栏先打开那段对话，再 jump(消息 id)；
/// 对话页看到后滚到那条、轻轻高亮一下，然后 clear()。
class JumpTargetNotifier extends Notifier<String?> {
  @override
  String? build() => null;
  void jump(String msgId) => state = msgId;
  void clear() => state = null;
}

final jumpTargetProvider = NotifierProvider<JumpTargetNotifier, String?>(JumpTargetNotifier.new);
