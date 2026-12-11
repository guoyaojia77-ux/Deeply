import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:http/http.dart' as http;

import 'retry.dart';

/// 接口层统一的错误：已经翻译成人话，界面上直接显示 message。
class ApiException implements Exception, RetrySignal {
  const ApiException(this.message, {this.fixHint, this.status, this.retryable});
  final String message;
  final String? fixHint;
  final int? status;

  /// 显式指定是否重试；null = 按 status 推断（网络类错误没有 status）。
  final bool? retryable;

  @override
  bool get shouldRetry {
    final s = status;
    return retryable ?? (s == null || s == 408 || s == 425 || s == 429 || s >= 500);
  }

  @override
  String toString() => message;
}

/// 一次 JSON 请求的可选参数。
class ApiCall {
  const ApiCall({
    required this.base,
    required this.path,
    this.method = 'POST',
    this.body,
    this.headers = const {},
    this.token,
    this.timeout = const Duration(seconds: 30),
  });

  final String base;
  final String path;
  final String method;
  final Map<String, dynamic>? body;
  final Map<String, String> headers;
  final String? token;
  final Duration timeout;
}

/// 全 App 唯一的 HTTP 出口：带 Token、超时、错误归一。
///
/// 换站点只改 base；登录态只改 token。上层（模型源、业务接口）不再自己拼 http。
class ApiClient {
  ApiClient({this.inner});

  /// 只用于测试注入；正常路径为 null，由客户端自建自关。
  final http.Client? inner;

  http.Client? get _inner => inner;

  Map<String, String> _headers(ApiCall c) => {
    'Content-Type': 'application/json',
    'Accept': 'application/json',
    if (c.token != null && c.token!.isNotEmpty) 'Authorization': 'Bearer ${c.token}',
    ...c.headers,
  };

  Uri _uri(ApiCall c) {
    var b = c.base.trim();
    if (!b.startsWith('http://') && !b.startsWith('https://')) b = 'https://$b';
    while (b.endsWith('/')) {
      b = b.substring(0, b.length - 1);
    }
    final p = c.path.startsWith('/') ? c.path : '/${c.path}';
    return Uri.parse('$b$p');
  }

  /// 发一次 JSON 请求。网络抖动 / 服务端临时繁忙会自动退避重试。
  Future<Map<String, dynamic>> send(ApiCall c) => withRetry(
        () => _sendOnce(c),
        onRetry: (n, e, delay) =>
            debugPrint('[api] 第 $n 次重试，${delay.inMilliseconds}ms 后：$e'),
      );

  Future<Map<String, dynamic>> _sendOnce(ApiCall c) async {
    final client = _inner ?? http.Client();
    try {
      final req = http.Request(c.method, _uri(c))..headers.addAll(_headers(c));
      if (c.body != null) req.body = jsonEncode(c.body);
      final resp = await client.send(req).timeout(c.timeout);
      final text = await resp.stream.bytesToString();
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        throw _humanize(resp.statusCode, text);
      }
      if (text.trim().isEmpty) return const {};
      // 站点没配好时可能返回 HTML（登录页、404 页面）。直接 jsonDecode 会抛
      // FormatException 把原始 HTML 甩到界面上，这里翻译成一句能看懂的话。
      final head = text.trimLeft();
      if (head.startsWith('<')) {
        throw const ApiException(
          '接口返回了网页，不是数据',
          fixHint: '服务器地址可能指错，或站点的 API 路径没配对',
        );
      }
      final Object? decoded;
      try {
        decoded = jsonDecode(text);
      } on FormatException {
        throw ApiException(
          '返回内容不是 JSON',
          fixHint: head.length > 80 ? '${head.substring(0, 80)}…' : head,
        );
      }
      if (decoded is Map<String, dynamic>) return decoded;
      if (decoded is Map) return decoded.cast<String, dynamic>();
      return {'data': decoded};
    } on ApiException {
      rethrow;
    } on TimeoutException {
      throw const ApiException('服务器没响应', fixHint: '检查网络，或稍后再试', retryable: true);
    } on SocketException {
      throw ApiException(
        '连不上 ${_hostOf(c.base)}',
        fixHint: '看看网络通不通，或服务器地址有没有填错',
        retryable: true,
      );
    } on HandshakeException {
      throw const ApiException('证书握手失败', fixHint: '如果用的是自建站点，确认证书是否有效');
    } on http.ClientException catch (e) {
      throw ApiException('请求失败：${e.message}', retryable: true);
    } finally {
      if (_inner == null) client.close();
    }
  }

  static String _hostOf(String base) {
    try {
      return Uri.parse(base.trim()).host;
    } catch (_) {
      return '服务器';
    }
  }

  static ApiException _humanize(int status, String body) {
    String raw = '';
    try {
      final j = jsonDecode(body);
      if (j is Map) {
        final e = j['error'];
        if (e is Map) raw = (e['message'] ?? '').toString();
        if (raw.isEmpty) raw = (j['message'] ?? j['msg'] ?? j['detail'] ?? '').toString();
      }
    } catch (_) {
      raw = body.length > 120 ? '${body.substring(0, 120)}…' : body;
    }
    switch (status) {
      case 400:
        return ApiException('请求格式有问题${raw.isEmpty ? '' : '：$raw'}', status: status);
      case 401:
        return ApiException('没登录，或登录已过期', fixHint: '重新登录一次', status: status);
      case 403:
        return ApiException('没有权限', fixHint: '换个账号，或者找管理员要权限', status: status);
      case 404:
        return ApiException('接口不存在', fixHint: '检查服务器地址是否填对', status: status);
      case 429:
        return ApiException('请求太频繁，让歇一下', fixHint: '等几秒再试', status: status);
      case 402:
        return ApiException('余额不足', fixHint: '去网页端充值后重试', status: status);
      case 500:
      case 502:
      case 503:
        return ApiException('服务器忙不过来', fixHint: '稍等一会儿再试', status: status);
      default:
        return ApiException('出错了（$status）${raw.isEmpty ? '' : '：$raw'}', status: status);
    }
  }
}

/// 全局单例入口（riverpod 里注入 Token）。
final apiClient = ApiClient();
