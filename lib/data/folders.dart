import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/settings.dart';
import 'chat_store.dart';

/// 对话合集：只存合集名字和顺序；哪段对话在哪个合集，记在 Chat.folder 上。
/// 合集空了也留着，用户自己删。
class FoldersNotifier extends Notifier<List<String>> {
  static const _key = 'chatFolders';

  @override
  List<String> build() {
    final saved = ref.read(prefsProvider).getStringList(_key) ?? const [];
    // 旧数据里对话指向的合集如果不在列表里，补上，不让对话「消失」
    final extra = {
      for (final c in ref.read(chatsProvider))
        if (c.folder != null && !saved.contains(c.folder)) c.folder!,
    };
    return [...saved, ...extra];
  }

  void _save(List<String> l) {
    state = l;
    ref.read(prefsProvider).setStringList(_key, l);
  }

  /// 新建合集，返回最终名字（重名自动加序号）；名字为空返回 null。
  String? add(String raw) {
    final name = raw.trim();
    if (name.isEmpty) return null;
    var n = name;
    for (var i = 2; state.contains(n); i++) {
      n = '$name $i';
    }
    _save([...state, n]);
    return n;
  }

  void rename(String from, String raw) {
    final to = raw.trim();
    if (to.isEmpty || to == from || state.contains(to)) return;
    _save([for (final f in state) f == from ? to : f]);
    final chats = ref.read(chatsProvider.notifier);
    for (final c in ref.read(chatsProvider)) {
      if (c.folder == from) {
        c.folder = to;
        chats.save(c);
      }
    }
  }

  /// 删合集：里面的对话回到「最近」，不删对话。返回被移出的对话，撤销时用。
  List<String> remove(String name) {
    final moved = <String>[];
    final chats = ref.read(chatsProvider.notifier);
    for (final c in ref.read(chatsProvider)) {
      if (c.folder == name) {
        c.folder = null;
        moved.add(c.id);
        chats.save(c);
      }
    }
    _save(state.where((f) => f != name).toList());
    return moved;
  }

  void restore(int index, String name, List<String> chatIds) {
    final l = [...state]..insert(index.clamp(0, state.length), name);
    _save(l);
    final chats = ref.read(chatsProvider.notifier);
    for (final c in ref.read(chatsProvider)) {
      if (chatIds.contains(c.id)) {
        c.folder = name;
        chats.save(c);
      }
    }
  }
}

final foldersProvider = NotifierProvider<FoldersNotifier, List<String>>(FoldersNotifier.new);
