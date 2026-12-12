import 'dart:convert';

/// 图片记忆的注入策略（v1.4）。
///
/// 说明永远先进请求（整理时写好的文字说明）；只有当前模型确实支持看图时才带图片本体。
/// 判断顺序：插件模型目录给的 `vision` 优先；内置模型按型号名保守识别。
/// 认不出来就只给说明——宁可少带图，也不要把图片塞给看不了的模型（会被中转站直接拒）。
const _visionModelHints = [
  'vision', 'gpt-4o', 'gpt-4.1', 'gpt-5', 'claude', 'gemini',
  'qwen-vl', 'qwen2-vl', 'qwen2.5-vl', 'glm-4v', 'llava', 'pixtral', 'internvl',
];

bool modelSeesImages({required String model, List<({String id, bool? vision})>? catalog}) {
  for (final item in catalog ?? const <({String id, bool? vision})>[]) {
    if (item.id == model && item.vision != null) return item.vision!;
  }
  final lower = model.toLowerCase();
  return _visionModelHints.any(lower.contains);
}

String imageDataUrl({required String mime, required List<int> bytes}) =>
    'data:${mime.isEmpty ? 'image/jpeg' : mime};base64,${base64Encode(bytes)}';

String imageMime(String name) {
  final lower = name.toLowerCase();
  if (lower.endsWith('.png')) return 'image/png';
  if (lower.endsWith('.webp')) return 'image/webp';
  if (lower.endsWith('.gif')) return 'image/gif';
  if (lower.endsWith('.heic')) return 'image/heic';
  return 'image/jpeg';
}
