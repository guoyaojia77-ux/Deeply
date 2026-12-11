import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:http/http.dart' as http;

import '../core/config.dart';
import 'image_models.dart';

/// 生图接口的错误：已经翻成人话，界面上直接显示 message / fixHint。
class ImageError implements Exception {
  const ImageError(
    this.message, {
    this.fixHint,
    this.status,
    this.quota = false,
    this.retryVariant = false,
    this.empty = false,
  });

  final String message;
  final String? fixHint;
  final int? status;

  /// 额度 / 余额类：上层可以换一把令牌再试一次。
  final bool quota;

  /// 这个失败值得换一种请求写法再试（参数不认 / 路由不对）。
  final bool retryVariant;

  /// 接口通了，但里面没有图片（可以换对话接口再试一次）。
  final bool empty;

  @override
  String toString() => message;
}

/// 一张图的字节和类型。
class ImageBytes {
  const ImageBytes(this.bytes, this.mime);
  final Uint8List bytes;
  final String mime;

  String get ext => mime.contains('jpeg') ? 'jpg' : mime.contains('webp') ? 'webp' : 'png';
}

/// 一次出图的全部参数。模型族的差异都在这里收口，界面不用拼 JSON。
class GenRequest {
  const GenRequest({
    required this.prompt,
    required this.model,
    required this.ratio,
    this.count = 1,
    this.format = 'png',
    this.resolution = '1k',
    this.quality = '2K',
    this.transparent = false,
    this.gifFrames,
    this.gifFrameMs,
    this.images = const [],
  });

  final String prompt;
  final String model;
  final ArtRatio ratio;
  final int count;
  final String format;
  final String resolution;
  final String quality;
  final bool transparent;
  final int? gifFrames;
  final int? gifFrameMs;

  /// 本地文件读出来后的 data URI，或用户粘贴的 https 地址。
  final List<String> images;

  ImageModelSpec get spec => specOrDefault(model);
}

/// 组装 /images/generations 的请求体。rich=false 时只留模型必需的参数，
/// 用来绕过「不认 response_format / output_format」这类上游差异。
Map<String, dynamic> imageGenerationBody(
  GenRequest req, {
  required bool withFormat,
  required bool rich,
}) {
  final spec = req.spec;
  final m = req.model.toLowerCase();
  final size = imageSizeFor(req.model, req.ratio, resolution: req.resolution, quality: req.quality);
  // 站点明确拒 n>1（gpt-image n=2 → 400「该模型不支持 n 参数」），
  // 所以批量由上层连发多次单张，这里永远只出 1 张。
  return <String, dynamic>{
    'model': req.model,
    'prompt': req.prompt,
    if (withFormat) 'response_format': 'b64_json',
    // 豆包实测只认 ratio（1k/2k 与宽×高都会被判「超出支持范围」）；Gemini 用 quality。
    if (m.contains('seedream'))
      'ratio': req.ratio.label
    else if (!m.contains('gemini') && !m.contains('banana') && size.isNotEmpty)
      'size': size,
    // gpt：最多 9 张参考图；豆包：最多 10 张；Gemini：多图参考。都吃 data URI。
    if (req.images.isNotEmpty) 'image': req.images,
    if (rich) ...{
      if (spec.family == ImageFamily.gpt) ...{
        'output_format': req.format,
        'background': req.transparent ? 'transparent' : 'opaque',
        if (req.format == 'gif') ...{
          'frame_count': req.gifFrames ?? 9,
          'frame_duration_ms': req.gifFrameMs ?? 200,
        },
      },
      if (spec.family == ImageFamily.gemini) 'quality': req.quality,
    },
  };
}

/// 对话接口兜底：文字 + 参考图都放在 user content 里。
Map<String, dynamic> imageChatBody(GenRequest req) => {
  'model': req.model,
  'messages': [
    {
      'role': 'user',
      'content': <Object>[
        {'type': 'text', 'text': req.prompt},
        for (final u in req.images) {'type': 'image_url', 'image_url': {'url': u}},
      ],
    },
  ],
  'stream': false,
  if (req.spec.family == ImageFamily.gemini) 'quality': req.quality,
};

/// OpenAI 兼容的生图接口。
///
/// 走的顺序：
///   1. POST /images/generations（gpt-image / seedream / nano-banana）
///   2. 参数类报错就去掉 response_format / output_format 等再来一次
///   3. POST /chat/completions 兜底（Gemini 图像模型常在对话接口上出图）
class ImageApi {
  ImageApi({required this.base, required this.key});

  final String base;
  final String key;

  Map<String, String> get _auth => {'Authorization': 'Bearer $key'};

  /// 站点 / 钥匙能用的模型名。失败返回空表，不打扰界面。
  Future<List<String>> listModels() async {
    try {
      final r = await http
          .get(apiUri(base, '/models'), headers: _auth)
          .timeout(const Duration(seconds: 15));
      if (r.statusCode != 200) return const [];
      final j = jsonDecode(r.body);
      final data = j is Map ? j['data'] : null;
      if (data is! List) return const [];
      return [
        for (final m in data)
          if (m is Map && m['id'] is String) m['id'] as String,
      ];
    } catch (_) {
      return const [];
    }
  }

  /// 出一批。站点不收 n>1，所以按张串行请求：第一张走完整兜底顺序，
  /// 后续张只打一次 images（失败一次就停，不把额度花在重试上）。
  ///
  /// 每张成功就通过 [onEach] 交出去，界面能边出边显示，不必等整批。
  Future<void> createBatch(
    GenRequest req, {
    required Future<void> Function(ImageBytes, int index) onEach,
  }) async {
    final spec = req.spec;
    final total = spec.supportsBatch ? req.count.clamp(1, spec.maxCount) : 1;
    for (var i = 0; i < total; i++) {
      final List<ImageBytes> one;
      if (i == 0) {
        one = await create(req);
      } else {
        // 第二张起：同一套参数刚成功过，不再跑兜底分支，省一次扣费机会。
        one = await _imagesOnce(req, withFormat: true, rich: true);
      }
      for (final b in one) {
        await onEach(b, i);
      }
    }
  }

  /// 单张：最多三次请求，顺序按「最可能成功、最不浪费额度」排。
  /// 鉴权、余额、限流这三类错误跟写法无关，一次就停，不重复扣费。
  Future<List<ImageBytes>> create(GenRequest req) async {
    ImageError? last;
    try {
      try {
        return await _imagesOnce(req, withFormat: true, rich: true);
      } on ImageError catch (e) {
        if (_fatal(e)) rethrow;
        last = e;
      }

      final paramProblem = last.status == 400 || last.status == 422;
      if (paramProblem) {
        try {
          return await _imagesOnce(req, withFormat: false, rich: false);
        } on ImageError catch (e) {
          if (_fatal(e)) rethrow;
          last = e;
        }
      }

      if (last.retryVariant || last.empty) {
        try {
          return await _chatOnce(req);
        } on ImageError catch (e) {
          if (_fatal(e)) rethrow;
          throw last;
        }
      }
      throw last;
    } catch (e) {
      throw _wrap(e);
    }
  }

  /// 这几种错跟「换一种写法」无关，不必再试。
  static bool _fatal(ImageError e) => e.status == 401 || e.status == 402 || e.quota;

  Future<List<ImageBytes>> _imagesOnce(
    GenRequest req, {
    required bool withFormat,
    required bool rich,
  }) async {
    final j = await _post(
      '/images/generations',
      imageGenerationBody(req, withFormat: withFormat, rich: rich),
      model: req.model,
    );
    final got = await _imagesFrom(j);
    if (got.isEmpty) {
      throw const ImageError(
        '接口没有返回图片',
        fixHint: '换一个生图模型试试；模型名要按站点里的图片模型写',
        empty: true,
      );
    }
    return got;
  }

  Future<List<ImageBytes>> _chatOnce(GenRequest req) async {
    final j = await _post(
      '/chat/completions',
      imageChatBody(req),
      model: req.model,
    );
    final got = await _imagesFrom(j);
    if (got.isNotEmpty) return got;
    throw const ImageError(
      '模型没有给出图片',
      fixHint: '这个模型可能不是生图模型，换一个；或者把描述写得更具体',
    );
  }

  Future<Map<String, dynamic>> _post(
    String path,
    Map<String, dynamic> body, {
    required String model,
    Duration timeout = const Duration(seconds: 180),
  }) async {
    final http.Response r;
    try {
      r = await http
          .post(
            apiUri(base, path),
            headers: {
              ..._auth,
              'Content-Type': 'application/json',
              'Accept': 'application/json',
            },
            body: jsonEncode(body),
          )
          .timeout(timeout);
    } on TimeoutException {
      throw const ImageError(
        '等太久了，服务器一直没画完',
        fixHint: '网络慢或模型在排队；过一会儿再试一次，别连着点',
      );
    } on SocketException {
      throw ImageError('连不上 ${_hostOf(base)}', fixHint: '看看手机有没有网，或者换个网络');
    } on HandshakeException {
      throw const ImageError('证书握手失败', fixHint: '自建站点的话检查一下证书是否有效');
    } on http.ClientException catch (e) {
      throw ImageError('请求失败：${e.message}', fixHint: '检查网络后再试');
    }

    final text = r.body;
    if (r.statusCode < 200 || r.statusCode >= 300) {
      throw _humanize(r.statusCode, text, model: model);
    }
    final head = text.trimLeft();
    if (head.startsWith('<')) {
      throw const ImageError('接口返回了网页，不是数据', fixHint: '接口来源可能指错了，去设置里确认一下');
    }
    try {
      final j = jsonDecode(text);
      if (j is Map<String, dynamic>) return j;
      if (j is Map) return j.cast<String, dynamic>();
      throw const ImageError('接口返回的内容看不懂', fixHint: '换一个模型，或稍后再试');
    } on FormatException {
      throw ImageError(
        '接口返回的内容不是 JSON',
        fixHint: head.length > 80 ? '${head.substring(0, 80)}…' : head,
      );
    }
  }

  /// 从各种可能的响应结构里挖出这一批的所有图。
  Future<List<ImageBytes>> _imagesFrom(Map<String, dynamic> j) async {
    final candidates = <Object?>[];
    final data = j['data'];
    if (data is List) candidates.addAll(data);
    if (data is Map && data.isNotEmpty) candidates.add(data);
    final topImages = j['images'];
    if (topImages is List) candidates.addAll(topImages);

    Map? message;
    final choices = j['choices'];
    if (choices is List) {
      for (final c in choices) {
        if (c is! Map) continue;
        final m = c['message'] ?? c['delta'];
        if (m is! Map) continue;
        message ??= m;
        final imgs = m['images'];
        if (imgs is List) candidates.addAll(imgs);
      }
    }

    final out = <ImageBytes>[];
    for (final c in candidates) {
      final got = await _fromCandidate(c);
      if (got != null) out.add(got);
    }
    if (message != null) {
      final content = message['content'];
      final urls = <String>[
        if (content is String) ..._urlsInText(content),
        if (content is List)
          for (final part in content) ...[
            if (part is String) ..._urlsInText(part),
            if (part is Map && part['image_url'] is Map && (part['image_url'] as Map)['url'] is String)
              (part['image_url'] as Map)['url'] as String,
            if (part is Map && part['url'] is String) part['url'] as String,
          ],
      ];
      for (final u in urls) {
        final got = await _fromUrl(u);
        if (got != null) out.add(got);
      }
    }
    return out;
  }

  Future<ImageBytes?> _fromCandidate(Object? c) async {
    if (c is String) {
      final s = c.trim();
      // content 有时是一段 JSON 字符串（"[{\"image_url\": ...}]"）
      if (s.startsWith('[') || s.startsWith('{')) {
        try {
          final j = jsonDecode(s);
          if (j is List) {
            for (final x in j) {
              final got = await _fromCandidate(x);
              if (got != null) return got;
            }
          } else if (j is Map) {
            return await _fromCandidate(j);
          }
        } catch (_) {
          // 不是 JSON，按普通链接处理
        }
      }
      return _fromUrl(s);
    }
    if (c is! Map) return null;
    final b64 = c['b64_json'] ?? c['b64'] ?? c['image_base64'];
    if (b64 is String && b64.isNotEmpty) {
      if (b64.startsWith('data:image')) return _decodeDataUri(b64);
      return _decodeBase64(b64);
    }
    // Gemini 原生 / Anthropic 形态：inline_data / inlineData / source / image
    for (final key in const ['inline_data', 'inlineData', 'source', 'image']) {
      final inner = c[key];
      if (inner is! Map) continue;
      final data = inner['data'] ?? inner['b64_json'] ?? inner['image_base64'];
      if (data is String && data.isNotEmpty) {
        final mime = (inner['mime_type'] ?? inner['media_type'] ?? inner['mimeType'] ?? 'image/png').toString();
        try {
          final bytes = base64Decode(data.replaceAll(RegExp(r'\s'), ''));
          if (bytes.lengthInBytes < 100) continue;
          return ImageBytes(bytes, mime.startsWith('image/') ? mime : 'image/png');
        } catch (_) {
          continue;
        }
      }
      final u = inner['url'];
      if (u is String && u.isNotEmpty) return _fromUrl(u);
    }
    final url = c['url'] ?? (c['image_url'] is Map ? (c['image_url'] as Map)['url'] : c['image_url']);
    if (url is String && url.isNotEmpty) return _fromUrl(url);
    return null;
  }

  Future<ImageBytes?> _fromUrl(String raw) async {
    final u = raw.trim();
    if (u.isEmpty) return null;
    if (u.startsWith('data:image')) return _decodeDataUri(u);
    try {
      final uri = _absolute(u);
      // 钥匙只发给自己的站点：第三方 CDN 的签名链接带上 Authorization 会被拒，
      // 也不该把站点钥匙递给别人。
      final headers = uri.host == _baseUri().host ? _auth : const <String, String>{};
      final r = await http.get(uri, headers: headers).timeout(const Duration(seconds: 60));
      if (r.statusCode != 200 || r.bodyBytes.lengthInBytes < 100) return null;
      return ImageBytes(r.bodyBytes, _mimeOf(r.headers['content-type'], r.bodyBytes, u));
    } catch (e) {
      debugPrint('[image] 下载图片失败：$e');
      return null;
    }
  }

  Uri _baseUri() {
    var b = base.trim();
    if (!b.startsWith('http://') && !b.startsWith('https://')) b = 'https://$b';
    while (b.endsWith('/')) {
      b = b.substring(0, b.length - 1);
    }
    return Uri.parse(b);
  }

  /// 把接口给的图片地址补成完整 URL。
  /// 站点常回 `/v1/files/xxx` 或 `v1/files/xxx`，而 base 本身已经带 `/v1`：
  /// 按 RFC 规则合并（base 补尾斜杠）后，再去掉可能重复的一层 `/v1`。
  Uri _absolute(String raw) {
    final u = raw.trim();
    final parsed = Uri.tryParse(u);
    if (parsed == null) return apiUri(base, u);
    if (parsed.hasScheme) return parsed;
    final b = _baseUri();
    if (u.startsWith('//')) return b.replace(path: '', query: '', fragment: '').resolveUri(parsed);
    final dir = b.path.endsWith('/') ? b : b.replace(path: '${b.path}/');
    var merged = dir.resolveUri(parsed);
    if (dir.path.endsWith('/v1/') && merged.path.startsWith('/v1/v1/')) {
      merged = merged.replace(path: merged.path.substring(3));
    }
    return merged;
  }

  ImageBytes? _decodeDataUri(String raw) {
    try {
      final comma = raw.indexOf(',');
      if (comma < 0) return null;
      final meta = raw.substring(0, comma);
      final mime = meta.contains('image/')
          ? meta.substring(meta.indexOf('image/'), meta.contains(';') ? meta.indexOf(';') : meta.length)
          : 'image/png';
      final b64 = raw.substring(comma + 1).replaceAll(RegExp(r'\s'), '');
      return ImageBytes(base64Decode(b64), mime);
    } catch (e) {
      debugPrint('[image] base64 解码失败：$e');
      return null;
    }
  }

  ImageBytes? _decodeBase64(String raw) {
    try {
      final b64 = raw.trim().replaceAll(RegExp(r'\s'), '');
      final bytes = base64Decode(b64);
      if (bytes.lengthInBytes < 100) return null;
      return ImageBytes(bytes, _mimeOf(null, bytes, ''));
    } catch (e) {
      debugPrint('[image] base64 解码失败：$e');
      return null;
    }
  }

  static String _hostOf(String base) {
    try {
      final h = Uri.parse(base.trim()).host;
      return h.isEmpty ? '服务器' : h;
    } catch (_) {
      return '服务器';
    }
  }
}

/// 正文里的图片链接：markdown、裸 URL、data URI。
List<String> _urlsInText(String s) {
  final out = <String>[];
  for (final m in RegExp(r'!\[[^\]]*\]\(([^)\s]+)\)').allMatches(s)) {
    out.add(m.group(1)!);
  }
  for (final m in RegExp(r'data:image/[a-zA-Z0-9.+-]+;base64,[A-Za-z0-9+/=\s]+').allMatches(s)) {
    out.add(m.group(0)!.replaceAll(RegExp(r'\s'), ''));
  }
  for (final m in RegExp(
    r'https?://[^\s)\]"<>]+\.(?:png|jpe?g|webp|gif)(?:\?[^\s)\]]*)?',
    caseSensitive: false,
  ).allMatches(s)) {
    out.add(m.group(0)!);
  }
  return out;
}

String _mimeOf(String? contentType, Uint8List bytes, String hint) {
  final ct = contentType?.toLowerCase() ?? '';
  if (ct.startsWith('image/')) {
    final bare = ct.split(';').first.trim();
    if (bare == 'image/jpg') return 'image/jpeg';
    return bare;
  }
  if (bytes.length >= 8) {
    if (bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E && bytes[3] == 0x47) return 'image/png';
    if (bytes[0] == 0xFF && bytes[1] == 0xD8) return 'image/jpeg';
    if (bytes[0] == 0x52 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x46) return 'image/webp';
  }
  final low = hint.toLowerCase();
  if (low.contains('.jpg') || low.contains('.jpeg') || low.contains('image/jpeg')) return 'image/jpeg';
  if (low.contains('.webp') || low.contains('image/webp')) return 'image/webp';
  return 'image/png';
}

String _rawOf(String body) {
  try {
    final j = jsonDecode(body);
    if (j is Map) {
      final e = j['error'];
      if (e is Map) return (e['message'] ?? e['msg'] ?? e['code'] ?? '').toString();
      if (e is String) return e;
      return (j['message'] ?? j['msg'] ?? j['detail'] ?? '').toString();
    }
    if (j is String) return j;
  } catch (_) {
    return body.length > 200 ? body.substring(0, 200) : body;
  }
  return '';
}

bool _isQuotaText(String low) =>
    low.contains('剩余额度') ||
    low.contains('额度') ||
    low.contains('余额') ||
    low.contains('quota') ||
    low.contains('insufficient') ||
    low.contains('balance') ||
    low.contains('credit');

/// 400 里哪些是「参数不认」：只有这类才值得去掉 response_format 再试。
bool _isParamText(String low) =>
    low.contains('response_format') ||
    low.contains('unknown parameter') ||
    low.contains('unrecognized') ||
    low.contains('unsupported') ||
    low.contains('invalid parameter') ||
    low.contains('not supported') ||
    low.contains('参数') ||
    low.contains('不支持');

bool _isModerationText(String low) =>
    low.contains('moderation') ||
    low.contains('safety') ||
    low.contains('sensitive') ||
    low.contains('policy') ||
    low.contains('violation') ||
    low.contains('blocked') ||
    low.contains('审核') ||
    low.contains('敏感') ||
    low.contains('违规');

ImageError _humanize(int status, String body, {required String model}) {
  final raw = _rawOf(body);
  final low = raw.toLowerCase();
  final clip = raw.isEmpty ? '' : '：${raw.length > 90 ? '${raw.substring(0, 90)}…' : raw}';
  switch (status) {
    case 400:
    case 422:
      if (_isModerationText(low)) {
        return const ImageError(
          '这段描述被拦下了',
          fixHint: '换一种说法，避开具体人名、品牌和敏感词',
          status: 400,
        );
      }
      return ImageError(
        '这个模型不接受当前的请求$clip',
        fixHint: '换个模型试试（gpt-image / seedream 都行），描述别太短',
        status: status,
        retryVariant: _isParamText(low),
      );
    case 401:
      return const ImageError('钥匙不对', fixHint: '去设置里重新粘贴一次，注意别多复制空格', status: 401);
    case 402:
      return const ImageError(
        '余额不足',
        fixHint: '打开设置，点「账户」里的充值，充一点就能画',
        status: 402,
        quota: true,
      );
    case 403:
      if (_isQuotaText(low)) {
        return const ImageError(
          '这个密钥的额度用完了',
          fixHint: '去设置里充值，或换一个账号的钥匙',
          status: 403,
          quota: true,
        );
      }
      return ImageError('这把钥匙被拒了$clip', fixHint: '去设置里换一把钥匙，或者确认模型分组有没有权限', status: 403);
    case 404:
      return ImageError(
        '接口或模型不存在（$model）',
        fixHint: '模型名按站点里的写法抄；或把接口来源切成「deeply API」',
        status: 404,
        retryVariant: true,
      );
    case 405:
      return ImageError(
        '这个接口不支持生图',
        fixHint: '把接口来源切成「deeply API」再试',
        status: 405,
        retryVariant: true,
      );
    case 429:
      return const ImageError('画得太快了，让歇一下', fixHint: '等十几秒再试', status: 429);
    case 500:
    case 502:
    case 503:
    case 504:
      return ImageError('服务器那边忙不过来$clip', fixHint: '稍等一会儿再试；一直这样就换个模型', status: status);
    default:
      return ImageError('出错了（$status）$clip', fixHint: '稍后再试；一直这样就换个模型', status: status);
  }
}

ImageError _wrap(Object e) {
  if (e is ImageError) return e;
  debugPrint('[image] 未预期的异常：$e');
  return const ImageError('这次没画成', fixHint: '再试一次；一直这样就换个模型');
}
