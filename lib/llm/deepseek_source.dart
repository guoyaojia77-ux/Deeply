import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../diag/diag_log.dart';
import '../core/config.dart';
import '../core/shield_vault.dart';
import 'key_detect.dart';
import 'model_catalog.dart';
import 'model_source.dart';
import 'providers_table.dart';
import 'web_search.dart';

class DeepSeekSource implements ModelSource {
  /// [base] 为空时走 DeepSeek 官方；填站点地址时走站点 /v1（OpenAI 兼容）。
  ///
  /// 站点账户发的 sk- 令牌只能在站点上用，拿它去 api.deepseek.com 一定 401，
  /// 所以「登录站点」这条路必须能换 base，否则对话永远打不通。
  DeepSeekSource(
    this.apiKey, {
    String? base,
    this.repairApiKeyAfter403,
    this.platform = 'deepseek',
    this.alternatives = const [],
    this.onRotation,
    this.clientFactory = http.Client.new,
  }) : _base = (base == null || base.isEmpty) ? kOfficialModelBase : base;

  final String apiKey;
  final String _base;
  final String platform;
  final List<({int index, String key})> alternatives;
  final Future<void> Function(int index)? onRotation;
  final http.Client Function() clientFactory;

  TokenPrice? priceFor(String model, {DateTime? at}) {
    final official = keyPlatforms[platform];
    if (repairApiKeyAfter403 != null || official == null) return null;
    if (_base != official.baseUrl && !(platform == 'deepseek' && _base == kOfficialModelBase)) return null;
    final price = official.price[model];
    if (price == null || platform != 'deepseek') return price;
    final beijing = (at ?? DateTime.now()).toUtc().add(const Duration(hours: 8));
    final peakHours = (beijing.hour >= 9 && beijing.hour < 12) || (beijing.hour >= 14 && beijing.hour < 18);
    // Weekday public holidays within peak hours use the peak rate in this estimate.
    if (beijing.weekday <= DateTime.friday && peakHours) return price;
    return (
      input: price.input / 2,
      cachedInput: price.cachedInput / 2,
      output: price.output / 2,
      currency: price.currency,
    );
  }

  String backgroundModel(String current, List<String> available) {
    final recommended = keyPlatforms[platform]?.cheapModel;
    if (recommended == null) return current;
    if (available.isEmpty || available.contains(recommended)) return recommended;
    final fast = switch (platform) {
      'deepseek' => 'flash',
      'gemini' => 'flash',
      'anthropic' => 'haiku',
      'openai' => 'mini',
      _ => null,
    };
    return fast == null ? current : available.firstWhere((model) => model.contains(fast), orElse: () => current);
  }

  final Future<String?> Function()? repairApiKeyAfter403;

  /// 是否走站点（决定余额接口用哪一套：官方有 /user/balance，站点没有）。
  bool get _isOfficial => platform == 'deepseek' && (_base == kOfficialModelBase || _base == '$kOfficialModelBase/v1');

  @override
  String get label => keyPlatforms[platform]?.name ?? '第三方';
  @override
  bool get isDemo => false;

  Map<String, String> get _headers => {
    'Authorization': 'Bearer $apiKey',
    'Content-Type': 'application/json',
    'Accept': 'text/event-stream',
  };

  @override
  Stream<LlmChunk> chat(
    List<LlmMessage> messages, {
    required String model,
    required String? effort,
    required CancelToken cancel,
    bool webSearch = false,
    List<Map<String, dynamic>> tools = const [],
    Map<String, Object?> params = const {},
  }) async* {
    if (kReleaseMode && Platform.isAndroid && !ShieldVault.verified) {
      throw const LlmError('连接异常', fixHint: '请重新安装官方版本后再试');
    }
    if (!_isOfficial && isImageModel(model)) {
      throw const LlmError('暂时没有可用的聊天模型', fixHint: '图片模型可以在画图工作台使用');
    }
    final client = clientFactory();
    cancel.onCancel(client.close);
    try {
      final uri = Uri.parse('$_base/chat/completions');
      var usage = repairApiKeyAfter403 != null || keyPlatforms[platform]?.usage == true;

      Future<http.StreamedResponse> send(String key) async {
        final req = http.Request('POST', uri)
          ..followRedirects = false
          ..headers.addAll(_headers)
          ..headers['Authorization'] = 'Bearer $key'
          ..body = jsonEncode(
            {
              for (final entry in params.entries)
                if (!const {'effort', 'model', 'messages', 'stream', 'tools', 'kbIds'}.contains(entry.key)) entry.key: entry.value,
              ...buildChatRequest(
              messages,
              model: model,
              effort: effort,
              webSearch: webSearch,
              tools: tools,
              // 站点上挂着别家模型（如 Gemini）时，DeepSeek 专用字段不能带过去，
              // 否则上游可能拒绝或反复重试到超时。
              platform: platform == 'deepseek' && !model.toLowerCase().contains('deepseek') ? 'other' : platform,
              includeUsage: usage,
              ),
            },
          );
        try {
          return await client.send(req).timeout(const Duration(seconds: 40));
        } on TimeoutException {
          throw const LlmError('等了 40 秒还没连上', fixHint: '网络可能不稳，换个网络再试试');
        }
      }

      var sendingKey = apiKey;
      var resp = await send(sendingKey);
      final repair = repairApiKeyAfter403;
      if (!_isOfficial && resp.statusCode == 403 && repair != null) {
        final body = await resp.stream.bytesToString();
        if (cancel.cancelled) return;
        if (!_quotaError.hasMatch(_errorMessage(body))) throw humanize(403, body);
        final key = await repair();
        if (cancel.cancelled) return;
        if (key == null) throw humanize(403, body);
        // 令牌可能在站点被原地修复，返回同一串也要重试。
        sendingKey = key;
        resp = await send(sendingKey);
      }
      var tried = 0;
      int? usedIndex;
      // Keep using one account on success to preserve its server-side prompt cache.
      while (resp.statusCode != 200) {
        final status = resp.statusCode;
        final body = await resp.stream.bytesToString();
        if (cancel.cancelled) return;
        if (usage && (status == 400 || status == 422) && _usageOptionError.hasMatch(body)) {
          usage = false;
          resp = await send(sendingKey);
          continue;
        }
        final rotate =
            status == 401 ||
            status == 402 ||
            status == 429 ||
            status == 403 && _quotaError.hasMatch(_errorMessage(body));
        if (!rotate || tried >= alternatives.length) throw humanize(status, body);
        final next = alternatives[tried++];
        sendingKey = next.key;
        usedIndex = next.index;
        resp = await send(sendingKey);
      }
      if (usedIndex != null && !cancel.cancelled) {
        try {
          await onRotation?.call(usedIndex);
        } catch (_) {
          // A successful response remains usable if the active key cannot be saved.
        }
      }
      await for (final chunk in parseChatStream(resp.stream)) {
        if (cancel.cancelled) return;
        yield chunk;
      }
    } on LlmError {
      if (cancel.cancelled) return;
      rethrow;
    } catch (e, stack) {
      if (cancel.cancelled) return;
      final network = e is SocketException || e is http.ClientException || e is HandshakeException;
      // 发布版里 debugCause 是空的，真正的原因只有这里留得住：记进报错检测
      DiagLog.instance?.error(network ? '模型请求·网络' : '模型请求', e, stack);
      final error = network
          ? LlmError('连不上 DeepSeek', fixHint: '看看手机有没有网，或者换个网络', debugCause: kDebugMode ? e : null)
          : LlmError('连接异常', fixHint: '点重试再来一次', debugCause: kDebugMode ? e : null);
      Error.throwWithStackTrace(error, stack);
    } finally {
      client.close();
    }
  }

  @override
  Future<List<String>> listModels() async {
    final client = clientFactory();
    final http.Response r;
    try {
      final req = http.Request('GET', Uri.parse('$_base/models'))
        ..followRedirects = false
        ..headers['Authorization'] = 'Bearer $apiKey';
      if (platform == 'anthropic') req.headers['anthropic-version'] = '2026-10-21';
      r = await client.send(req).then(http.Response.fromStream).timeout(const Duration(seconds: 15));
    } finally {
      client.close();
    }
    if (r.statusCode != 200) throw humanize(r.statusCode, r.body);
    // 站点与官方信封略有差异，三种都认：
    //   {data:[{id:..}]}            —— OpenAI / DeepSeek 官方
    //   {data:{items:[{id:..}]}}    —— 部分 New API 版本分页包了一层
    //   {models:[{id:..}]}          —— 兜底
    final j = jsonDecode(r.body);
    Object? raw = j is Map ? j['data'] : null;
    if (raw is Map) raw = raw['items'] ?? raw['models'];
    if (raw == null && j is Map) raw = j['models'];
    if (raw is! List) return const [];
    final out = <String>[];
    for (final m in raw) {
      if (m is Map && m['id'] is String) {
        final id = (m['id'] as String).trim();
        if (id.isNotEmpty) out.add(id);
      } else if (m is String && m.trim().isNotEmpty) {
        out.add(m.trim());
      }
    }
    // 去重但保留顺序
    return {for (final id in out) id}.toList();
  }

  /// 查余额。text 形如「¥12.34」，多币种用 / 隔开；available=false 表示余额不够用了。
  ///
  /// 站点（/v1）没有官方那套 `/user/balance`，不能照打；余额在站点账户页里看，
  /// 这里直接报「不适用」，让上层别把它当成钥匙有问题。
  Future<({String text, bool available})> balance() async {
    if (!_isOfficial) {
      throw const LlmError('站点账户的余额在「充值」里看', fixHint: '这里只检测官方钥匙');
    }
    final http.Response r;
    try {
      r = await http
          .get(Uri.parse('$kOfficialModelBase/user/balance'), headers: _headers)
          .timeout(const Duration(seconds: 15));
    } on TimeoutException {
      throw const LlmError('连接超时', fixHint: '网络可能不稳，换个网络再试试');
    } catch (_) {
      throw const LlmError('连不上 DeepSeek', fixHint: '看看手机有没有网');
    }
    if (r.statusCode != 200) throw humanize(r.statusCode, r.body);
    final j = jsonDecode(r.body) as Map<String, dynamic>;
    final infos = (j['balance_infos'] as List?) ?? const [];
    final text = infos
        .map((i) {
          final m = i as Map;
          final sym = switch (m['currency']) {
            'CNY' => '¥',
            'USD' => r'$',
            final c => '$c ',
          };
          return '$sym${m['total_balance']}';
        })
        .join(' / ');
    return (text: text, available: j['is_available'] != false);
  }

  /// 检测钥匙：查一次余额。成功返回余额文字。
  ///
  /// 站点账户没有官方 `/user/balance`，改用 `GET /v1/models` 探活——
  /// 能拉到模型列表就说明这把 sk- 令牌在站点上是有效的。
  Future<String> checkKey() async {
    if (!_isOfficial) {
      final models = await listModels();
      return models.isEmpty ? '可用' : '可用，${models.length} 个模型';
    }
    final b = await balance();
    if (!b.available) {
      throw LlmError('钥匙是对的，但余额不够了${b.text.isEmpty ? '' : '（${b.text}）'}', fixHint: '点下面的「去充值」，充一点就能用');
    }
    return b.text.isEmpty ? '可用' : '余额 ${b.text}';
  }
}

Map<String, dynamic> buildChatRequest(
  List<LlmMessage> messages, {
  required String model,
  required String? effort,
  bool webSearch = false,
  List<Map<String, dynamic>> tools = const [],
  String platform = 'deepseek',
  bool includeUsage = false,
}) => {
  'model': model,
  'messages': normalizeTurns(messages).map((m) => m.toJson()).toList(),
  'stream': true,
  if (includeUsage) 'stream_options': {'include_usage': true},
  if (platform == 'deepseek') 'thinking': {'type': effort == null ? 'disabled' : 'enabled'},
  if (effort != null &&
      (platform == 'deepseek' || platform == 'openai' && RegExp(r'^(o[134]|gpt-5)(?:-|$)').hasMatch(model)))
    'reasoning_effort': effort == 'max' && platform == 'openai' ? 'high' : effort,
  if (platform == 'deepseek' && webSearch && supportsWebSearch(model) || tools.isNotEmpty)
    'tools': [
      if (platform == 'deepseek' && webSearch && supportsWebSearch(model)) ...[
        {'type': 'deepseek_web_search', 'name': 'deepseek_web_search'},
        {'type': 'deepseek_read_url', 'name': 'deepseek_read_url'},
      ],
      ...tools,
    ],
};

Stream<LlmChunk> parseChatStream(Stream<List<int>> bytes) async* {
  final lines = bytes.transform(utf8.decoder).transform(const LineSplitter());
  await for (final line in lines) {
    if (!line.startsWith('data:')) continue;
    final data = line.substring(5).trim();
    if (data == '[DONE]') return;
    if (data.isEmpty) continue;
    final json = jsonDecode(data) as Map<String, dynamic>;
    if (json['error'] != null) {
      throw const LlmError('回答中断了', fixHint: '点重试再来一次');
    }
    final usage = json['usage'];
    if (usage is Map && usage['prompt_tokens'] is int) {
      final details = usage['prompt_tokens_details'];
      final cached =
          usage['prompt_cache_hit_tokens'] ??
          (details is Map ? details['cached_tokens'] : null) ??
          usage['cached_tokens'];
      final output = usage['completion_tokens'];
      final completionDetails = usage['completion_tokens_details'];
      final reasoning = completionDetails is Map ? completionDetails['reasoning_tokens'] : null;
      yield LlmChunk(
        promptTokens: usage['prompt_tokens'] as int,
        cachedTokens: cached is int ? cached : null,
        completionTokens: output is int ? output : null,
        reasoningTokens: reasoning is int ? reasoning : null,
      );
    }
    final choices = json['choices'] as List?;
    if (choices == null || choices.isEmpty) continue;
    final choice = choices.first as Map;
    final delta = choice['delta'] as Map? ?? const {};
    final filtered = choice['finish_reason'] == 'content_filter';
    final reasoning = filtered ? '' : delta['reasoning_content'] as String? ?? '';
    final content = filtered ? '' : delta['content'] as String? ?? '';
    final event = choice['server_tool_event'] as Map<String, dynamic>?;
    final webToolEvent = event == null ? null : WebToolEvent.fromJson(event);
    final calls = delta['server_tool_calls'] as List?;
    final annotations = delta['annotations'] as List?;
    final toolCalls = delta['tool_calls'] as List?;
    if (reasoning.isNotEmpty ||
        content.isNotEmpty ||
        webToolEvent != null ||
        calls != null ||
        annotations != null ||
        toolCalls != null) {
      yield LlmChunk(
        reasoning: reasoning,
        content: content,
        webToolEvent: webToolEvent,
        serverToolCalls: calls,
        annotations: annotations,
        toolCallDeltas: toolCalls,
      );
    }
    if (filtered) throw const ContentFilteredError();
  }
}

final _usageOptionError = RegExp(r'stream[_ ]?options', caseSensitive: false);
final _quotaError = RegExp(r'额度|余额|quota|balance|credit', caseSensitive: false);

String _errorMessage(String body) {
  try {
    final json = jsonDecode(body);
    if (json is Map) {
      final error = json['error'];
      final message = error is Map ? error['message'] : json['message'];
      if (message is String) return message;
    }
  } catch (_) {}
  return '';
}

/// 把接口的报错翻译成人话。
LlmError humanize(int status, String body) {
  final raw = redactKeys(_errorMessage(body));
  if (status == 402 || (status == 403 || status == 429) && _quotaError.hasMatch(raw)) {
    return const LlmError('余额不足', fixHint: '设置里点「去充值」，充一点就能用', canRecharge: true);
  }
  switch (status) {
    case 401:
      return const LlmError('钥匙不对', fixHint: '去设置里重新粘贴一次，注意别多复制空格');
    case 400:
    case 422:
      return LlmError('请求格式有问题${raw.isEmpty ? '' : '：$raw'}', fixHint: '如果改过模型名，检查一下有没有写错');
    case 429:
      return const LlmError('发得太快了，DeepSeek 让歇一下', fixHint: '等几秒再点重试');
    case 500:
    case 502:
    case 503:
      return const LlmError('模型那边忙不过来', fixHint: '稍等一会儿再试');
    case 504:
    case 520:
    case 522:
    case 524:
      return LlmError(
        '模型那边处理超时了（$status）',
        fixHint: '这次可能已经扣了费，先别连着点重试；换个模型或过几分钟再试，扣费有疑问截图给站长',
      );
    default:
      return LlmError('出错了（$status）${raw.isEmpty ? '' : '：$raw'}');
  }
}

/// DeepSeek 要求每条 assistant 前面都有一条 user（2026-11-23 起会直接拒：
/// 「an assistant message must follow a user message」）。角色开场白、连着两条回复
/// 这类情况，在前面垫一条用户看不见的占位，内容本身不动。
List<LlmMessage> normalizeTurns(List<LlmMessage> messages) {
  final out = <LlmMessage>[];
  String? last; // 上一条非 system 的角色
  for (final m in messages) {
    // 工具结果（role=tool）后面接 assistant 是正常的工具轮
    if (m.role == 'assistant' && last != 'user' && last != 'tool') {
      out.add(LlmMessage('user', last == null ? '（开始）' : '（继续）'));
    }
    out.add(m);
    if (m.role != 'system') last = m.role;
  }
  return out;
}
