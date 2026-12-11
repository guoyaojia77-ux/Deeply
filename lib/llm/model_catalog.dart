/// 模型的官方全名和一句说明。列表本身从 DeepSeek 实时拉取（/models），
/// 新出的模型不用改代码也会出现；这里只负责把名字写全、说得好懂。
/// 官方对照见 api-docs.deepseek.com/quick_start/pricing。
library;

class ModelInfo {
  const ModelInfo(this.id, this.name, this.hint);
  final String id; // 接口里的名字：deepseek-flash
  final String name; // 官方全名：DeepSeek-V4.1-Flash
  final String hint; // 一句人话，可能为空
}

const _known = {
  'deepseek-flash': ('DeepSeek-V4.1-Flash', '快、便宜，能看图'),
  'deepseek-v4-flash': ('DeepSeek-V4.1-Flash', '旧名字，已由 V4.1-Flash 接手'),
  'deepseek-v4-pro': ('DeepSeek-V4-Pro', '更强，适合难题和长文，慢一点、贵一点'),
  // 站点（newapi.gaoruoheng.top）实际返回的名字，和官方 id 不同
  'deepseek-v4.1-flash': ('DeepSeek-V4.1-Flash', '快、便宜，能看图'),
  'deepseek-v4.1-flash-ruoheng': ('DeepSeek-V4.1-Flash（专属）', '站点专属线路，与其他 Flash 同等能力'),
};

/// 站点可能下发的图片模型 —— 这些不该出现在聊天模型面板里，
/// 但可能出现在 /v1/models 的返回中，需要过滤掉。
final _imageModelPattern = RegExp(
  r'(image|dall-?e|seedream|banana|flux|midjourney|sdxl|stable-diffusion|imagen|kolors|qwen-image|wanx)',
  caseSensitive: false,
);

bool isImageModel(String id) => _imageModelPattern.hasMatch(id);

/// 聊天面板里只留对话模型（图片模型走生图工作台，不混进聊天选择）。
List<String> chatModelsOf(List<String> ids) => [
  for (final id in ids)
    if (!isImageModel(id) && !_nonChatModel.hasMatch(id)) id,
];

final _nonChatModel = RegExp(r'embedding|(?:^|[-_/])tts|whisper|moderation|rerank|transcrib|speech|realtime', caseSensitive: false);

ModelInfo describeModel(String id) {
  final k = _known[id];
  if (k != null) return ModelInfo(id, k.$1, k.$2);
  // 不认识的新模型：按接口名排版成 DeepSeek-Xxx-Yyy；常见品牌按官方写法（GPT-5、Qwen…）
  final name = id
      .split(RegExp(r'[-_]'))
      .where((p) => p.isNotEmpty)
      .map(
        (p) => _brandCase[p.toLowerCase()] != null
            ? _brandCase[p.toLowerCase()]!
            : RegExp(r'^v\d').hasMatch(p.toLowerCase())
            ? p.toUpperCase()
            : p[0].toUpperCase() + p.substring(1),
      )
      .join('-');
  return ModelInfo(id, name, '');
}

const _brandCase = {
  'deepseek': 'DeepSeek',
  'gpt': 'GPT',
  'chatgpt': 'ChatGPT',
  'glm': 'GLM',
  'qwen': 'Qwen',
  'kimi': 'Kimi',
  'claude': 'Claude',
  'gemini': 'Gemini',
};

/// 拉不到列表时（演示模式、没网）先显示这两个。
const fallbackModels = ['deepseek-flash', 'deepseek-v4-pro'];

final _flashModel = RegExp(r'^deepseek-(?:v\d+(?:\.\d+)*-)?flash$');

bool supportsWebSearch(String model) => _flashModel.hasMatch(model);

/// 想用的模型不在这把钥匙的列表里（比如旧名字下线了），就换成列表第一个。
String resolveModel(String wanted, List<String>? available) {
  final chat = chatModelsOf(available ?? const []);
  if (chat.isNotEmpty) return chat.contains(wanted) ? wanted : chat.first;
  return isImageModel(wanted) ? fallbackModels.first : wanted;
}
