import 'card_parser.dart';

const _keywords = <String, List<String>>{
  'memory': ['记住', '以后', '我叫', '忘掉', 'remember', 'forget'],
  'kb': ['知识库', '设定', '调取', '存进', 'knowledge'],
  'plugin': ['插件', '主页', '页面', '导航', '图标', '布局', '外壳', 'plugin', 'extension'],
  'skill': ['技能', 'skill'],
  'character': ['角色', '人物', '生成一个', 'character'],
  'persona': ['人设', '身份', 'persona'],
  'settings': ['字', '字号', '联网', '思考', '压缩', '动效', '宠物', '深色', '浅色', '模型'],
  'theme': ['主题', '配色', '颜色', 'theme', 'color'],
  'chat': ['改名', '新开', '新对话'],
  'key': ['钥匙', 'key', 'api'],
};

Set<String> actionHintDomains(
  String userText, {
  Iterable<Map<String, dynamic>> previousActions = const [],
  Iterable<String> assistantRepliesNewestFirst = const [],
}) {
  final query = userText.toLowerCase();
  final domains = {
    for (final entry in _keywords.entries)
      if (entry.value.any(query.contains)) entry.key,
    for (final action in previousActions)
      if (const {'failed', 'pending', 'waiting'}.contains(action['status']) &&
          action['fence'] is String &&
          actionFences.contains(action['fence']))
        action['fence'] as String,
  };
  if (isActionConfirmation(userText)) {
    for (final reply in assistantRepliesNewestFirst) {
      final last = parseActionCards(reply).lastOrNull;
      if (last == null) continue;
      domains.add(last.fence);
      break;
    }
  }
  return domains;
}
