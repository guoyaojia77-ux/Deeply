// 记忆界面入口（契约）。其他代码只调这两个函数，不直接 import ui/ 下的其他文件。
import 'package:flutter/widgets.dart';

import 'memory_center_sheet.dart';
import 'profile_review_sheet.dart';

/// 打开记忆中心。tab：profile / records / episodes / library；scope 预选范围（如 `character:{id}`）。
Future<void> openMemoryCenter(BuildContext context, {String? tab, String? scope}) =>
    openMemoryCenterSheet(context, tab: tab, scope: scope);

/// 「从对话整理人设」：选对话 → 跑 reason=profile 的整理 → 前后对比 → 写入 / 放弃。
Future<void> openProfileReview(BuildContext context, {required String characterId}) =>
    openProfileReviewSheet(context, characterId: characterId);
