import 'package:pocket_tavern/kernel/api.dart';
import 'package:pocket_tavern/kernel/kernel.dart';

import 'replay_driver.dart';

// 在报告指定的 12A 之前的提交上运行，使用原始压缩、提取与提示词装配。
void main() => registerReplay(
  version: 'legacy',
  afterBatch: (container, chat) async {
    final service = container
        .read(kernelProvider)
        .caps
        .get<MemoryService>(CapKey.memory);
    if (service == null) throw StateError('旧版记忆能力未注册');
    final user = chat.messages.lastWhere((message) => message.role == 'user');
    await service.extract(
      chatId: chat.id,
      userText: user.content,
      reply: chat.messages.last.content,
    );
  },
);
