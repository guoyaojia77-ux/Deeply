/// 生图的纯数据层：风格、画幅、模型预设、一张成品。
///
/// 这里不碰网络也不碰界面，换模型 / 加风格只改这个文件。
library;

/// 画面风格：只往提示词后面拼一句英文，界面上仍显示中文。
enum ArtStyle { none, photo, cinematic, illustration, anime, watercolor, oil, ink, threeD, pixel }

extension ArtStyleText on ArtStyle {
  String get label => const {
    ArtStyle.none: '不指定',
    ArtStyle.photo: '摄影',
    ArtStyle.cinematic: '电影',
    ArtStyle.illustration: '插画',
    ArtStyle.anime: '动漫',
    ArtStyle.watercolor: '水彩',
    ArtStyle.oil: '油画',
    ArtStyle.ink: '国风',
    ArtStyle.threeD: '3D',
    ArtStyle.pixel: '像素',
  }[this]!;

  /// 拼进提示词的英文后缀。模型对英文风格词更敏感。
  String get suffix => const {
    ArtStyle.none: '',
    ArtStyle.photo: 'photorealistic, natural lighting, 50mm lens, sharp focus, fine detail',
    ArtStyle.cinematic: 'cinematic still, dramatic lighting, shallow depth of field, subtle film grain',
    ArtStyle.illustration: 'clean digital illustration, soft palette, editorial style',
    ArtStyle.anime: 'anime style, expressive, vibrant colors, clean line art',
    ArtStyle.watercolor: 'watercolor painting, wet-on-wet, soft edges, paper texture',
    ArtStyle.oil: 'oil painting, visible brush strokes, rich colors, canvas texture',
    ArtStyle.ink: 'Chinese ink wash painting, xuan paper, minimal composition, negative space',
    ArtStyle.threeD: '3D render, soft studio lighting, clay material, octane render',
    ArtStyle.pixel: 'pixel art, 16-bit, limited palette, crisp pixels',
  }[this]!;

  static ArtStyle parse(String? name) =>
      ArtStyle.values.firstWhere((v) => v.name == name, orElse: () => ArtStyle.none);
}

/// 画幅。前五个是通用比例，后四个是豆包支持的额外比例。
enum ArtRatio { square, portrait, landscape, tall, wide, classic, classicTall, ultraWide, ultraTall }

extension ArtRatioText on ArtRatio {
  String get label => const {
    ArtRatio.square: '1:1',
    ArtRatio.portrait: '3:4',
    ArtRatio.landscape: '4:3',
    ArtRatio.tall: '9:16',
    ArtRatio.wide: '16:9',
    ArtRatio.classic: '3:2',
    ArtRatio.classicTall: '2:3',
    ArtRatio.ultraWide: '21:9',
    ArtRatio.ultraTall: '9:21',
  }[this]!;

  String get hint => const {
    ArtRatio.square: '方形',
    ArtRatio.portrait: '竖图',
    ArtRatio.landscape: '横图',
    ArtRatio.tall: '长竖',
    ArtRatio.wide: '宽屏',
    ArtRatio.classic: '横幅',
    ArtRatio.classicTall: '竖幅',
    ArtRatio.ultraWide: '超宽',
    ArtRatio.ultraTall: '超长',
  }[this]!;

  double get aspect => const {
    ArtRatio.square: 1.0,
    ArtRatio.portrait: 3 / 4,
    ArtRatio.landscape: 4 / 3,
    ArtRatio.tall: 9 / 16,
    ArtRatio.wide: 16 / 9,
    ArtRatio.classic: 3 / 2,
    ArtRatio.classicTall: 2 / 3,
    ArtRatio.ultraWide: 21 / 9,
    ArtRatio.ultraTall: 9 / 21,
  }[this]!;

  bool get isPortrait => aspect < 1;
  bool get isLandscape => aspect > 1;

  static ArtRatio parse(String? name) =>
      ArtRatio.values.firstWhere((v) => v.name == name, orElse: () => ArtRatio.square);
}

/// 生图模型分三套参数：OpenAI 网页同款 / 豆包 seedream / Gemini 图像。
enum ImageFamily { gpt, doubao, gemini, other }

/// 站点「默认分组」里真正能用的生图模型。
/// 价格来自 /api/pricing 的 model_price（美元/张），界面再乘分组倍率 1.1。
class ImageModelSpec {
  const ImageModelSpec({
    required this.id,
    required this.hint,
    required this.family,
    required this.priceUsd,
    this.maxRefs = 0,
    this.maxCount = 1,
    this.needsHttpsRefs = false,
    this.note = '',
  });

  final String id;
  final String hint;
  final ImageFamily family;
  final double priceUsd;

  /// 最多几张参考图；0 = 不支持以图生图。
  final int maxRefs;

  /// 一次最多出几张。
  final int maxCount;

  /// 站点不接受 n>1，批量只能连发多次单张请求。
  /// （实测：gpt-image n=2 → 400「该模型不支持 n 参数」）
  bool get batchByRepeat => maxCount > 1;

  /// 参考图是否只收 HTTPS 网址。实测 gpt / gemini 都吃 data URI，
  /// 豆包也吃（只校验 size 与 ratio），所以这里已不启用。
  final bool needsHttpsRefs;

  /// 一条使用注意，直接显示在面板里。
  final String note;

  bool get supportsRefs => maxRefs > 0;
  bool get supportsBatch => maxCount > 1;
  bool get supportsFormat => family == ImageFamily.gpt;
  bool get supportsTransparent => family == ImageFamily.gpt;
  bool get supportsResolution => family == ImageFamily.doubao;
  bool get supportsQuality => family == ImageFamily.gemini;

  List<String> get formats => const ['png', 'jpeg', 'webp', 'gif'];
  List<String> get resolutions => const ['1k', '2k'];
  List<String> get qualities => const ['1K', '2K', '4K'];

  List<ArtRatio> get ratios => family == ImageFamily.doubao ? ArtRatio.values : ArtRatio.values.sublist(0, 5);

  /// 默认分组倍率 1.1 后的单张价格（不带货币符号）。
  String priceText([double groupRatio = 1.1]) => '${(priceUsd * groupRatio).toStringAsFixed(3)}/张';
}

/// 默认分组可用模型；不在 /api/pricing 默认分组白名单里的不列，免得点了报错。
const kImageModelSpecs = <ImageModelSpec>[
  ImageModelSpec(
    id: 'gpt-image-2.6',
    hint: '综合最稳，画面干净、出字准',
    family: ImageFamily.gpt,
    priceUsd: 0.02,
    maxRefs: 9,
    maxCount: 10,
    note: 'OpenAI 网页同款：最多 9 张参考图、支持透明背景；站点不收 n，批量按张连发；不支持蒙版、不提供 quality',
  ),
  ImageModelSpec(
    id: 'doubao-seedream-5-5',
    hint: '写实人像、国风、中文场景',
    family: ImageFamily.doubao,
    priceUsd: 0.2,
    maxRefs: 10,
    note: '文生图 / 参考图编辑：一次 1 张；站点只收 ratio，不收宽×高与 1k/2k；返回的是图片直链',
  ),
  ImageModelSpec(
    id: 'doubao-seedream-5-0-pro',
    hint: '豆包 5.0 Pro，中文海报更稳',
    family: ImageFamily.doubao,
    priceUsd: 0.15,
    maxRefs: 10,
    note: '文生图 / 参考图编辑：一次 1 张；站点只收 ratio，不收宽×高与 1k/2k；返回的是图片直链',
  ),
  ImageModelSpec(
    id: 'gemini-nano-banana-2.1',
    hint: '多图参考，适合概念图和海报',
    family: ImageFamily.gemini,
    priceUsd: 0.15,
    maxRefs: 10,
    note: '多图参考与高分辨率创作：用 quality 选 1K / 2K / 4K 输出，一次 1 张',
  ),
];

/// 默认模型：站点当前主推、综合最稳的一档。
const kDefaultImageModel = 'gpt-image-2.6';

ImageModelSpec? imageSpecFor(String id) {
  for (final s in kImageModelSpecs) {
    if (s.id == id) return s;
  }
  return null;
}

ImageModelSpec specOrDefault(String id) => imageSpecFor(id) ?? kImageModelSpecs.first;

/// 常用模型（保留旧记录结构，界面按真实配置显示）。
const kImageModelPresets = <({String id, String hint})>[
  (id: 'gpt-image-2.6', hint: '综合最稳，画面干净、出字准'),
  (id: 'doubao-seedream-5-5', hint: '写实人像、国风、中文场景'),
  (id: 'doubao-seedream-5-0-pro', hint: '豆包 5.0 Pro，中文海报更稳'),
  (id: 'gemini-nano-banana-2.1', hint: '多图参考，适合概念图和海报'),
];

/// 模型给一句人话说明；不认识的只显示接口名。
String imageModelHint(String id) => imageSpecFor(id)?.hint ?? '站点提供的模型';

/// 不同模型接受的尺寸词表不一样：
///   - gpt-image：1024x1024 / 1024x1536 / 1536x1024
///   - 豆包：1k / 2k，比例另传 ratio
///   - Gemini：1K / 2K / 4K，走 quality
String imageSizeFor(
  String model,
  ArtRatio ratio, {
  String resolution = '1k',
  String quality = '2K',
}) {
  final m = model.toLowerCase();
  if (m.contains('gpt-image')) {
    if (ratio.isPortrait) return '1024x1536';
    if (ratio.isLandscape) return '1536x1024';
    return '1024x1024';
  }
  if (m.contains('dall-e')) {
    if (ratio.isPortrait) return '1024x1792';
    if (ratio.isLandscape) return '1792x1024';
    return '1024x1024';
  }
  // 实测站点对 seedream 的 size 一律判「超出支持范围」，连 1k/2k 都拒；
  // 只能靠 ratio 出图，所以这里不给 size。
  if (m.contains('seedream')) return '';
  if (m.contains('gemini') || m.contains('banana')) return quality;
  return switch (ratio) {
    ArtRatio.square => '1024x1024',
    ArtRatio.portrait || ArtRatio.classicTall || ArtRatio.ultraTall => '768x1024',
    ArtRatio.landscape || ArtRatio.classic || ArtRatio.ultraWide => '1024x768',
    ArtRatio.tall => '720x1280',
    ArtRatio.wide => '1280x720',
  };
}

/// 接口里的模型名是不是画图的。
/// 名字五花八门，只能按关键字认；带 video 的一律排除。
bool isImageModelName(String id) {
  final s = id.toLowerCase();
  if (s.contains('video')) return false;
  return s.contains('image') ||
      s.contains('dall-e') ||
      s.contains('dalle') ||
      s.contains('flux') ||
      s.contains('seedream') ||
      s.contains('imagen') ||
      s.contains('kolors') ||
      s.contains('wanx') ||
      s.contains('qwen-image') ||
      s.contains('stable-diffusion') ||
      s.contains('sdxl') ||
      s.contains('midjourney') ||
      s.contains('nano-banana');
}

/// 把用户写的画面描述和风格拼成真正发给模型的提示词。
String imagePromptFor(String text, ArtStyle style) {
  final t = text.trim();
  if (t.isEmpty || style == ArtStyle.none) return t;
  final sep = t.endsWith('.') || t.endsWith('。') || t.endsWith('，') || t.endsWith(',') ? ' ' : '. ';
  return '$t$sep${style.suffix}';
}

/// 一张生成好的图。
class GenImage {
  const GenImage({
    required this.id,
    required this.prompt,
    required this.model,
    required this.path,
    required this.at,
    this.style = ArtStyle.none,
    this.ratio = ArtRatio.square,
    this.refs = const [],
    this.batch = '',
    this.count = 1,
    this.format = 'png',
    this.resolution = '1k',
    this.quality = '2K',
    this.transparent = false,
    this.gifFrames,
    this.gifFrameMs,
  });

  final String id;

  /// 用户写的原话（复制提示词 / 再画一张都用它）。
  final String prompt;
  final String model;

  /// 本地文件绝对路径。
  final String path;
  final DateTime at;
  final ArtStyle style;
  final ArtRatio ratio;

  /// 以图生图用的参考图：本地路径或 https 地址。
  final List<String> refs;

  /// 同一批请求出的图共用一个 batch，界面可以把它们放在一起。
  final String batch;
  final int count;
  final String format;
  final String resolution;
  final String quality;
  final bool transparent;
  final int? gifFrames;
  final int? gifFrameMs;

  Map<String, dynamic> toJson() => {
    'id': id,
    'prompt': prompt,
    'model': model,
    'path': path,
    'at': at.millisecondsSinceEpoch,
    'style': style.name,
    'ratio': ratio.name,
    'refs': refs,
    'batch': batch,
    'count': count,
    'format': format,
    'resolution': resolution,
    'quality': quality,
    'transparent': transparent,
    'gifFrames': gifFrames,
    'gifFrameMs': gifFrameMs,
  };

  factory GenImage.fromJson(Map<String, dynamic> j) => GenImage(
    id: j['id'] as String? ?? '',
    prompt: j['prompt'] as String? ?? '',
    model: j['model'] as String? ?? kDefaultImageModel,
    path: j['path'] as String? ?? '',
    at: DateTime.fromMillisecondsSinceEpoch(j['at'] as int? ?? 0),
    style: ArtStyleText.parse(j['style'] as String?),
    ratio: ArtRatioText.parse(j['ratio'] as String?),
    refs: (j['refs'] as List?)?.whereType<String>().toList() ?? const [],
    batch: j['batch'] as String? ?? '',
    count: j['count'] as int? ?? 1,
    format: j['format'] as String? ?? 'png',
    resolution: j['resolution'] as String? ?? '1k',
    quality: j['quality'] as String? ?? '2K',
    transparent: j['transparent'] as bool? ?? false,
    gifFrames: j['gifFrames'] as int?,
    gifFrameMs: j['gifFrameMs'] as int?,
  );
}
