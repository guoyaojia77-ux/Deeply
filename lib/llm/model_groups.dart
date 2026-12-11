/// 模型分组与价格展示。
///
/// 数据来自站点 `/api/pricing`：每个模型有 model_ratio（输入倍率）
/// 与 completion_ratio（输出相对输入倍数）。New API 的计价约定：
///   1 quota = 1e-6 美元；ratio=1 时 $0.002 / 1K tokens。
/// 换算：输入 $/1K = ratio * 2 * 0.001 ... 这里直接用站点常见口径：
///   $/1M tokens = ratio * 2.0（ratio 1 => $2/1M 输入）
/// 为便于用户比较，价格统一显示为「输入 x / 输出 y 每 1M tokens」，
/// 文案不带美元符号（避免 `$` 转义踩坑，单位由「/ M」表达）。
library;

import 'model_catalog.dart';

/// 面向用户的分组。生图排在最后，单独一组。
///
/// 顺序就是面板里的显示顺序，所以 image 必须留在末尾。
enum ModelGroup { gpt, deepseek, claude, gemini, image }

extension ModelGroupText on ModelGroup {
  String get id => switch (this) {
    ModelGroup.gpt => 'gpt',
    ModelGroup.deepseek => 'deepseek',
    ModelGroup.claude => 'claude',
    ModelGroup.gemini => 'gemini',
    ModelGroup.image => 'image',
  };

  String get title => switch (this) {
    ModelGroup.gpt => 'GPT',
    ModelGroup.deepseek => 'DeepSeek',
    ModelGroup.claude => 'Claude',
    ModelGroup.gemini => 'Gemini',
    ModelGroup.image => '生图模型',
  };

  /// 生图模型不能拿来聊天：点了要带去生图工作台。
  bool get isImage => this == ModelGroup.image;

  /// 未登录时只有 deepseek 可用（官方接口）。
  bool get needsLogin => this != ModelGroup.deepseek;
}

/// 价格数字格式化：定宽分档，同一列里小数点对得齐，也不会出现 0.130000。
///
///   >=100 → 整数；>=10 → 1 位；>=1 → 2 位；>=0.01 → 3 位；更小 → 4 位。
/// 例：0.13 → `0.130`，0.54 → `0.540`，0.06 → `0.060`，0.0055 → `0.0055`。
String fmtUsd(double v) {
  if (!v.isFinite) return '0';
  if (v == 0) return '0';
  final a = v.abs();
  if (a >= 100) return v.toStringAsFixed(0);
  if (a >= 10) return v.toStringAsFixed(1);
  if (a >= 1) return v.toStringAsFixed(2);
  if (a >= 0.01) return v.toStringAsFixed(3);
  return v.toStringAsFixed(4);
}

/// 站点返回的一条模型定价。
class ModelPrice {
  const ModelPrice({
    required this.name,
    required this.ratio,
    required this.completionRatio,
    this.groups = const [],
    this.fixedPrice = 0,
    this.billingExpr,
  });

  final String name;
  final double ratio; // 输入倍率
  final double completionRatio; // 输出 / 输入
  final List<String> groups; // 站点内部计费分组
  final double fixedPrice; // 非 0 表示按次计费（图片/视频）
  final String? billingExpr;

  /// 按次计费的模型（图片、视频）：只有 model_price > 0 才是。
  /// billing_expr 是阶梯倍率表达式（按 token 计费），不能当成按次。
  bool get isFixed => fixedPrice > 0;

  /// 输入价：美元 / 1M tokens。
  double get inputPerM => ratio * 2.0;

  /// 输出价：美元 / 1M tokens。
  double get outputPerM => ratio * 2.0 * completionRatio;

  /// 给界面用的价格文字：输入 / 输出 / M。
  ///
  /// 默认分组的模型都是按量计费（quota_type=0，model_price=0），
  /// 价格由 model_ratio 换算：ratio 1 ≈ 2 / 1M tokens。
  ///
  /// 文案不带货币符号，也不带「美元」二字：单位已由「/ M」「/ 次」表达，
  /// 加上符号反而在站点改用别的结算单位时变成错的。
  String get priceLabel {
    if (isFixed) {
      return '${fmtUsd(fixedPrice)} / 次';
    }
    return '输入 ${fmtUsd(inputPerM)} / 输出 ${fmtUsd(outputPerM)} / M';
  }

  /// 换算成人能直接对照余额的一句话：一轮对话大约花多少钱。
  ///
  /// 「输入 0.130 / 输出 0.540 / M」是给懂行的人看的；普通用户只想知道
  /// 「我这点余额还能聊几句」。按一轮 ≈ 1500 输入 token + 800 输出 token
  /// 估，这个量级对短问答偏差不大，足够判断余额够不够。
  String get perReplyLabel {
    if (isFixed) return '每次 ${fmtUsd(fixedPrice)}';
    final cost = inputPerM * 1500 / 1000000 + outputPerM * 800 / 1000000;
    return '≈ ${fmtUsd(cost)} / 轮';
  }

  /// 猜它属于哪个厂商分组。
  ///
  /// 生图模型优先判：gpt-image / seedream / nano-banana 名字里都带
  /// gpt 或 gemini 字样，不先拦下来就会被错分进聊天组，用户点了当聊天用。
  ModelGroup get group {
    final s = name.toLowerCase();
    if (!s.contains('video') && isImageModel(s)) return ModelGroup.image;
    if (s.contains('claude')) return ModelGroup.claude;
    if (s.contains('gemini')) return ModelGroup.gemini;
    if (s.contains('gpt') || s.startsWith('o1') || s.startsWith('o3')) return ModelGroup.gpt;
    if (s.contains('deepseek')) return ModelGroup.deepseek;
    // grok / doubao 等其余厂商先并到 GPT 组
    return ModelGroup.gpt;
  }
}

/// 只保留「默认」计费分组的模型。
///
/// 站点把模型挂在多个计费分组下（普通006 / Gemini分组 / Claude分组 / 默认），
/// 用户侧统一只展示默认分组里的那批，其余不要。
const kDefaultGroupName = '默认';

/// 从 /api/pricing 的 data 数组解析（只取默认分组）。
List<ModelPrice> parsePricing(List<dynamic> data) {
  final out = <ModelPrice>[];
  for (final raw in data) {
    if (raw is! Map) continue;
    final name = (raw['model_name'] ?? '').toString();
    if (name.isEmpty) continue;
    final rawGroups = ((raw['enable_groups'] as List?) ?? const []).map((e) => e.toString()).toList();
    // 只要默认分组的模型
    if (!rawGroups.contains(kDefaultGroupName)) continue;
    final ratio = (raw['model_ratio'] as num?)?.toDouble() ?? 1;
    final cr = (raw['completion_ratio'] as num?)?.toDouble() ?? 1;
    final fixed = (raw['model_price'] as num?)?.toDouble() ?? 0;
    out.add(
      ModelPrice(
        name: name,
        ratio: ratio,
        completionRatio: cr,
        groups: rawGroups,
        fixedPrice: fixed,
        billingExpr: raw['billing_expr']?.toString(),
      ),
    );
  }
  // 按名字排序，同名去重
  final seen = <String>{};
  return [
    for (final m in out)
      if (seen.add(m.name)) m,
  ]..sort((a, b) => a.name.compareTo(b.name));
}

/// 按厂商分组；每组内按价格从低到高。
Map<ModelGroup, List<ModelPrice>> groupModels(List<ModelPrice> all) {
  final m = <ModelGroup, List<ModelPrice>>{};
  for (final g in ModelGroup.values) {
    m[g] = [];
  }
  for (final p in all) {
    final key = p.group;
    m[key]!.add(p);
  }
  for (final g in m.keys) {
    // 生图是按次计费，按单张价排；聊天模型按输入价排
    if (g.isImage) {
      m[g]!.sort((a, b) => a.fixedPrice.compareTo(b.fixedPrice));
    } else {
      m[g]!.sort((a, b) => a.inputPerM.compareTo(b.inputPerM));
    }
  }
  return m;
}

/// 未登录时能用的兜底列表（DeepSeek 官方模型）。
const fallbackDeepSeekModels = ['deepseek-flash', 'deepseek-v4-pro'];
