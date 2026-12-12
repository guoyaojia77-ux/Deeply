import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:http/http.dart' as http;

import '../core/config.dart';
import '../net/api_client.dart';
import '../net/retry.dart';
import '../pay/pay_api.dart' show payGatewayMessage;
import 'site_core.dart';

/// New API 站点接口。
///
/// 认证有两条路，但主用 Bearer：
///   1. `access_token` → `Authorization: Bearer`，不受 cookie Path 限制；
///   2. httpOnly cookie（`new_api_refresh`，老版是 `session`）→ 兜底。
/// 站点给 refresh cookie 带 `Path=/api/user/auth`，只有授权路径认它，
/// 拿去请求 /api/user/self 会被判未登录，所以必须 Bearer 优先。
class SiteApi {
  SiteApi({this.inner});

  /// 只用于测试注入；正常路径为 null，由客户端自建自关。
  final http.Client? inner;

  /// 站点认证优先用 Bearer access_token，cookie 只在没有 token 时兜底。
  ///
  /// 两个一起发看着更「保险」，实际会互相干扰：cookie 只在
  /// `Path=/api/user/auth` 下有效，别的路径带上它没有意义；某些版本还会
  /// 优先读 cookie 而把 Bearer 判成未登录。所以这里二选一。
  ///
  /// [withOrigin] 只给 refresh / logout 用：这两个接口挂了站点侧的
  /// SessionCookieOriginGuard，开启 SESSION_COOKIE_SECURE 后会校验 Origin，
  /// 不带就直接 403 AUTH_ORIGIN_FORBIDDEN。普通业务接口不校验，带多了没用。
  Map<String, String> _headers({String? bearer, SessionCookie? session, bool withOrigin = false}) {
    final token = (bearer ?? '').trim();
    final useBearer = token.isNotEmpty;
    return {
      'Content-Type': 'application/json',
      'Accept': 'application/json',
      if (withOrigin) 'Origin': siteUri('/').origin,
      if (useBearer) 'Authorization': 'Bearer $token',
      if (!useBearer && session != null && session.value.isNotEmpty)
        'Cookie': '${session.name}=${session.value}',
    };
  }

  Future<Map<String, dynamic>> _send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    SessionCookie? sessionCookie,
    String? bearer,
    bool withOrigin = false,
  }) =>
      withRetry(
        () => _sendOnce(
          method,
          path,
          body: body,
          sessionCookie: sessionCookie,
          bearer: bearer,
          withOrigin: withOrigin,
        ),
        onRetry: (n, e, d) => debugPrint('[site] $method $path 第 $n 次重试：$e'),
      );

  Future<Map<String, dynamic>> _sendOnce(
    String method,
    String path, {
    Map<String, dynamic>? body,
    SessionCookie? sessionCookie,
    String? bearer,
    bool withOrigin = false,
  }) async {
    final client = inner ?? http.Client();
    final uri = siteUri(path);
    try {
      final req = http.Request(method, uri)
        ..headers.addAll(_headers(bearer: bearer, session: sessionCookie, withOrigin: withOrigin));
      if (body != null) req.body = jsonEncode(body);
      final resp = await client.send(req).timeout(const Duration(seconds: 30));
      final text = await resp.stream.bytesToString();
      if (resp.statusCode == 401) {
        throw ApiException(
          '登录已失效',
          fixHint: '重新登录一次站点账户',
          status: 401,
        );
      }
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        // 把原始返回带出来：站点 4xx 有时只回 HTML 或空 body，不抓现场没法定位。
        final detail = _rawDetail(text);
        throw ApiException(
          '站点返回 ${resp.statusCode}${detail.isEmpty ? '' : '：$detail'}',
          status: resp.statusCode,
        );
      }
      final decoded = text.trim().isEmpty ? const <String, dynamic>{} : _decodeOrThrow(text);
      final Map<String, dynamic> j =
          decoded is Map ? decoded.cast<String, dynamic>() : {'data': decoded};
      // New API 统一信封：{success:bool, message:string, data:any}
      if (j['success'] == false) {
        final raw = (j['message'] ?? '').toString().trim();
        final human = _humanize(raw);
        throw ApiException(
          human,
          // 翻译过就把站点原话留在 fixHint 里，别让原始信息丢掉；
          // 站点根本没给 message 时给原始 body，便于判断是 nginx 还是业务拒绝。
          fixHint: raw.isEmpty
              ? '站点没给 message，原始返回：${_rawDetail(text)}'
              : (raw == human ? null : '站点原话：${_rawDetail(raw)}'),
          status: resp.statusCode,
        );
      }
      return j;
    } on ApiException {
      rethrow;
    } on TimeoutException {
      throw const ApiException('站点没响应', fixHint: '检查网络，或稍后再试');
    } on SocketException {
      throw ApiException('连不上 ${uri.host}', fixHint: '看看网络通不通');
    } on http.ClientException catch (e) {
      throw ApiException('请求失败：${e.message}');
    } finally {
      if (inner == null) client.close();
    }
  }

  static String _humanize(String raw) => humanizeSiteMessage(raw);

  /// 解析 JSON；站点回 HTML/纯文本时给一句能诊断的话，而不是裸 FormatException。
  static Object? _decodeOrThrow(String text) {
    try {
      return jsonDecode(text);
    } on FormatException {
      throw ApiException(
        '站点返回的不是 JSON',
        fixHint: _rawDetail(text),
      );
    }
  }

  /// 把非 200 的原始返回截一小段，塞进报错里当现场证据。
  ///
  /// 站点被 nginx 覆盖时回的是 HTML 登录页，jsonDecode 会抛
  /// FormatException 把整段 HTML 甩到界面；这里提前截断并剥掉标签。
  static String _rawDetail(String text) {
    var s = text.trim();
    if (s.isEmpty) return '';
    if (s.startsWith('<')) {
      // HTML：取 <title> 或 <h1> 里的字，比整段标签有用
      final m = RegExp(r'<(?:title|h1)[^>]*>([^<]{1,120})').firstMatch(s);
      final label = m?.group(1)?.trim() ?? '';
      s = label.isEmpty ? '服务器返回了网页（可能 nginx 把 /api 路径覆盖了）' : '服务器返回了网页：$label';
      return s;
    }
    s = s.replaceAll(RegExp(r'\s+'), ' ');
    return s.length > 160 ? '${s.substring(0, 160)}…' : s;
  }

  /// 发邮箱验证码（注册前一步）。站点把信发到这个邮箱。
  Future<void> sendVerificationCode(String email) async {
    await _send('GET', '/api/verification?email=${Uri.encodeQueryComponent(email)}');
  }

  /// 注册。成功后站点一般直接登录，返回 access_token 与 cookie。
  Future<({String? accessToken, SessionCookie? cookie})> register({
    required String username,
    required String password,
    required String email,
    required String code,
  }) =>
      withRetry(
        () => _registerOnce(
          username: username,
          password: password,
          email: email,
          code: code,
        ),
        onRetry: (n, e, d) => debugPrint('[site] 注册第 $n 次重试：$e'),
      );

  Future<({String? accessToken, SessionCookie? cookie})> _registerOnce({
    required String username,
    required String password,
    required String email,
    required String code,
  }) async {
    final client = inner ?? http.Client();
    try {
      final req = http.Request('POST', siteUri('/api/user/register'))
        ..headers.addAll(_headers())
        ..body = jsonEncode({
          'username': username,
          'password': password,
          'email': email,
          'verification_code': code,
        });
      final resp = await client.send(req).timeout(const Duration(seconds: 30));
      final text = await resp.stream.bytesToString();
      final decoded = text.trim().isEmpty ? const <String, dynamic>{} : _decodeOrThrow(text);
      final j = decoded is Map ? decoded.cast<String, dynamic>() : <String, dynamic>{};
      if (j['success'] != true) {
        throw ApiException(
          _humanize((j['message'] ?? '').toString()),
          fixHint: (j['message'] ?? '').toString().trim().isEmpty ? _rawDetail(text) : null,
          status: resp.statusCode,
        );
      }
      var token = accessTokenFrom(j);
      var cookie = _cookieOf(resp.headers['set-cookie']);
      if ((token == null || token.isEmpty) && cookie == null) {
        // 注册响应没给凭证，就用刚设的密码走一次登录
        final r = await login(username, password);
        token = r.accessToken;
        cookie = r.cookie;
      }
      return (accessToken: token, cookie: cookie);
    } on ApiException {
      rethrow;
    } on TimeoutException {
      throw const ApiException('站点没响应', fixHint: '稍后再试');
    } on SocketException {
      throw ApiException('连不上 ${siteUri('/').host}', fixHint: '看看网络通不通');
    } finally {
      if (inner == null) client.close();
    }
  }

  /// 账号密码登录。返回 access_token（主用）与 cookie（备用）。
  Future<({String? accessToken, SessionCookie? cookie})> login(
    String username,
    String password,
  ) =>
      withRetry(
        () => _loginOnce(username, password),
        onRetry: (n, e, d) => debugPrint('[site] 登录第 $n 次重试：$e'),
      );

  Future<({String? accessToken, SessionCookie? cookie})> _loginOnce(
    String username,
    String password,
  ) async {
    final client = inner ?? http.Client();
    try {
      final req = http.Request('POST', siteUri('/api/user/login'))
        ..headers.addAll(_headers())
        ..body = jsonEncode({'username': username, 'password': password});
      final resp = await client.send(req).timeout(const Duration(seconds: 30));
      final text = await resp.stream.bytesToString();
      Map<String, dynamic> j = const {};
      try {
        final decoded = text.trim().isEmpty ? null : jsonDecode(text);
        if (decoded is Map) j = decoded.cast<String, dynamic>();
      } on FormatException {
        // 站点回 HTML 时不在这里炸，下面统一给可诊断的报错
      }
      if (j['success'] != true) {
        final msg = (j['message'] ?? '').toString().trim();
        throw ApiException(
          _humanize(msg),
          fixHint: msg.isEmpty
              ? 'HTTP ${resp.statusCode}，原始返回：${_rawDetail(text)}'
              : null,
          status: resp.statusCode,
        );
      }
      final token = accessTokenFrom(j);
      final c = _cookieOf(resp.headers['set-cookie']);
      if ((token == null || token.isEmpty) && c == null) {
        final keys = (j['data'] is Map) ? (j['data'] as Map).keys.join(',') : j.keys.join(',');
        throw ApiException(
          '登录成功，但响应里既没有 access_token 也没有会话 cookie',
          fixHint: 'data 字段=[$keys]',
        );
      }
      return (accessToken: token, cookie: c);
    } on ApiException {
      rethrow;
    } on TimeoutException {
      throw const ApiException('站点没响应', fixHint: '稍后再试');
    } on SocketException {
      throw ApiException('连不上 ${siteUri('/').host}', fixHint: '看看网络通不通');
    } finally {
      if (inner == null) client.close();
    }
  }

  /// 当前用户（含 quota / used_quota）。
  ///
  /// 只认 Bearer。**不要**在这里用 cookie 兜底：站点鉴权只读
  /// `Authorization` 头（站点 middleware/auth.go:151），cookie 的 Path 是
  /// `/api/user/auth`，全站只有 refresh / logout 两个接口会读它
  /// （站点 controller/auth_session.go:19、50、129）。拿 cookie 打
  /// `/api/user/self` 一定还是 401，兜底等于没做。
  ///
  /// token 过期（15 分钟）后的正确出路是先调 [refreshSession] 换新 token，
  /// 这一步由 AuthNotifier 统一负责，见 auth_store.dart 的 _withAuthRetry。
  Future<Map<String, dynamic>> me({String? bearer, SessionCookie? sessionCookie}) async {
    final j = await _send('GET', '/api/user/self', bearer: bearer, sessionCookie: sessionCookie);
    final d = j['data'];
    if (d is! Map) {
      // 站点回了 success:true 但没 data：把字段名带出来，别只报「失败」
      throw ApiException(
        '站点没返回用户资料',
        fixHint: '响应字段=${j.keys.join(',')}（缺 data）',
      );
    }
    // 老版本把用户对象再包一层 data.user
    final root = d.cast<String, dynamic>();
    final u = root['user'];
    final user = u is Map ? u.cast<String, dynamic>() : root;
    if (user.isEmpty) {
      throw ApiException(
        '站点返回的用户资料是空的',
        fixHint: 'data 字段=${root.keys.join(',')}',
      );
    }
    // quota 缺失不算失败（有的版本额度在别处），由 SiteUser 兜底成 0；
    // 这里只保证「报错时一定带得上字段名」。
    return user;
  }

  /// 站点注销。
  ///
  /// 新版站点的注销是 `POST /api/user/auth/logout`，而且要靠 refresh cookie
  /// 定位「哪一次登录」，光有 access_token 只能撤销当前会话但清不掉 cookie。
  /// 老版的 `GET /api/user/logout` 在新站点上不存在，打过去只会回 401，
  /// 服务端的会话其实没被撤销。
  Future<void> logout({String? bearer, SessionCookie? sessionCookie}) async {
    try {
      await _send(
        'POST',
        '/api/user/auth/logout',
        bearer: bearer,
        sessionCookie: sessionCookie,
        withOrigin: true,
      );
    } catch (_) {
      // 站点不支持注销也无所谓，本地清掉即可
    }
  }

  /// 用 refresh cookie 换一个新的 access_token。
  ///
  /// 为什么需要它：站点 access_token 只有 15 分钟有效期
  /// （站点 service/auth_token.go:18 AccessTokenTTL），过期后所有
  /// `/api/user/*` 都回 401。而站点鉴权只读 `Authorization` 头
  /// （站点 middleware/auth.go:151 authorizeDashboardRequest），cookie
  /// 本身进不了任何业务接口——它唯一的用处就是来这里换 token。
  ///
  /// 站点每次刷新都会**轮换** refresh token（旧值 30 秒后彻底失效），
  /// 所以响应里的 Set-Cookie 必须原样写回会话，否则第二次刷新会被判
  /// 「refresh token 已被轮换」直接 401。
  Future<({String accessToken, SessionCookie? cookie})> refreshSession(
    SessionCookie session,
  ) =>
      withRetry(
        () => _refreshSessionOnce(session),
        onRetry: (n, e, d) => debugPrint('[site] 续期第 $n 次重试：$e'),
      );

  Future<({String accessToken, SessionCookie? cookie})> _refreshSessionOnce(
    SessionCookie session,
  ) async {
    final client = inner ?? http.Client();
    try {
      final req = http.Request('POST', siteUri('/api/user/auth/refresh'))
        ..headers.addAll(_headers(session: session, withOrigin: true));
      final resp = await client.send(req).timeout(const Duration(seconds: 30));
      final text = await resp.stream.bytesToString();
      Map<String, dynamic> j = const {};
      try {
        final decoded = text.trim().isEmpty ? null : jsonDecode(text);
        if (decoded is Map) j = decoded.cast<String, dynamic>();
      } on FormatException {
        // 站点回 HTML 时不在这里炸，下面统一给可诊断的报错
      }
      if (j['success'] != true) {
        final msg = (j['message'] ?? '').toString().trim();
        throw ApiException(
          _humanize(msg),
          fixHint: msg.isEmpty ? 'HTTP ${resp.statusCode}，原始返回：${_rawDetail(text)}' : null,
          status: resp.statusCode,
        );
      }
      final token = accessTokenFrom(j);
      if (token == null || token.isEmpty) {
        throw ApiException(
          '续期没拿到新的 access_token',
          fixHint: '响应字段=${(j['data'] is Map) ? (j['data'] as Map).keys.join(',') : j.keys.join(',')}',
        );
      }
      // 拿不到轮换后的 cookie 就沿用旧的：30 秒重放窗口内它还没失效
      final rotated = _cookieOf(resp.headers['set-cookie']);
      return (accessToken: token, cookie: rotated ?? session);
    } on ApiException {
      rethrow;
    } on TimeoutException {
      throw const ApiException('站点没响应', fixHint: '稍后再试');
    } on SocketException {
      throw ApiException('连不上 ${siteUri('/').host}', fixHint: '看看网络通不通');
    } finally {
      if (inner == null) client.close();
    }
  }

  /// 列表接口给的是掩码（SlJL**********QmT2），不能当钥匙用。
  /// 真钥匙只能对单条令牌调 POST /api/token/{id}/key 取回。
  Future<String?> _revealTokenKey({
    String? bearer,
    SessionCookie? sessionCookie,
    required String id,
  }) async {
    if (id.isEmpty) return null;
    try {
      final j = await _send(
        'POST',
        '/api/token/$id/key',
        bearer: bearer,
        sessionCookie: sessionCookie,
      );
      final d = j['data'];
      final k = d is Map ? (d['key'] ?? '').toString() : '';
      if (k.isEmpty || k.contains('*')) return null;
      return normalizeTokenKey(k);
    } catch (_) {
      return null;
    }
  }

  /// 把一条已有令牌改成「无限额度」。
  ///
  /// 站点注册时会自动发一个默认分组令牌，但它默认带额度上限（常见
  /// remain_quota=0），拿去请求就会 403「剩余额度 $0」。这里直接把它
  /// 改成 unlimited_quota=true，而不是再新建一堆令牌。
  Future<bool> makeTokenUnlimited({
    String? bearer,
    SessionCookie? sessionCookie,
    required Map existing,
  }) async {
    final id = (existing['id'] ?? '').toString();
    if (id.isEmpty) return false;
    try {
      // 更新接口要带完整字段，缺的会被清空，所以按原值回填
      final body = <String, dynamic>{
        'id': int.tryParse(id) ?? id,
        'name': (existing['name'] ?? 'Deeply').toString(),
        'expired_time': existing['expired_time'] ?? -1,
        'remain_quota': existing['remain_quota'] ?? 0,
        'unlimited_quota': true,
        'model_limits_enabled': existing['model_limits_enabled'] ?? false,
        'model_limits': (existing['model_limits'] ?? '').toString(),
        'allow_ips': (existing['allow_ips'] ?? '').toString(),
        'group': (existing['group'] ?? '').toString(),
      };
      final j = await _send('PUT', '/api/token/', bearer: bearer, sessionCookie: sessionCookie, body: body);
      return j['success'] != false;
    } catch (_) {
      return false;
    }
  }

  /// 取一条**真能用来对话**的令牌。
  ///
  /// 站点注册时会自动发一个默认分组令牌，但默认带额度上限（常见
  /// remain_quota=0、unlimited_quota=false）。这种令牌拿去请求会 403
  /// 「剩余额度: $0.000000」——历史上的 bug 就是盲目复用了它。
  ///
  /// 顺序：
  ///   1. 有 unlimited_quota=true 的直接用；
  ///   2. 还有 remain_quota>0 的也能用（同样不碰站点状态）；
  ///   3. 都是零额度废令牌：把第一条改成 unlimited_quota=true 再用；
  ///   4. 改不成 / 一条令牌都没有：新建一条 unlimited_quota=true 的。
  Future<String?> ensureTokenKey({String? bearer, SessionCookie? sessionCookie}) async {
    final items = await _listTokens(bearer: bearer, sessionCookie: sessionCookie);

    // 只留启用中的令牌（status 缺失按启用算，老版本没这个字段）
    final usable = <Map>[];
    for (final it in items) {
      if (it is! Map) continue;
      final status = it['status'];
      if (status != null && status != 1) continue;
      usable.add(it);
    }

    // 1) 已经能用的（不限额，或自己还有余额）：不碰站点状态，直接取明文
    for (final it in usable) {
      if (!_tokenHasQuota(it)) continue;
      final key = await _revealTokenKey(
        bearer: bearer,
        sessionCookie: sessionCookie,
        id: (it['id'] ?? '').toString(),
      );
      if (key != null) return key;
    }

    // 2) 全是零额度废令牌：把第一条改成不限额，改成功才用它
    if (usable.isNotEmpty) {
      final target = usable.first;
      final ok = await makeTokenUnlimited(
        bearer: bearer,
        sessionCookie: sessionCookie,
        existing: target,
      );
      if (ok) {
        final key = await _revealTokenKey(
          bearer: bearer,
          sessionCookie: sessionCookie,
          id: (target['id'] ?? '').toString(),
        );
        if (key != null) return key;
      }
    }

    // 3) 兜底：新建一条 unlimited_quota=true 的，别再拿废令牌去撞 403
    return createTokenKey(
      bearer: bearer,
      sessionCookie: sessionCookie,
      name: 'Deeply',
    );
  }

  /// 兼容旧调用名。
  Future<String?> findTokenKey({String? bearer, SessionCookie? sessionCookie}) =>
      ensureTokenKey(bearer: bearer, sessionCookie: sessionCookie);

  /// 拉令牌列表；站点两种信封都认（{data:{items:[]}} 与 {data:[]}）。
  Future<List> _listTokens({String? bearer, SessionCookie? sessionCookie}) async {
    try {
      final j = await _send(
        'GET',
        '/api/token/?p=0&size=50',
        bearer: bearer,
        sessionCookie: sessionCookie,
      );
      final d = j['data'];
      if (d is Map) return (d['items'] as List?) ?? const [];
      if (d is List) return d;
    } catch (_) {}
    return const [];
  }

  /// 这条令牌还能不能用：不限额的，或者自己还剩额度的。
  ///
  /// 字段缺失一律按「不可用」处理——宁可多花一次接口调用去修/建令牌，
  /// 也不要把零额度令牌当好的拿去请求（那正是 403「剩余额度 $0」的来源）。
  /// `unlimited_quota` 兼容 bool / 1 / "true" 三种写法：站点那边是 gorm
  /// 的 bool 列，正常回 true/false，但经中间层或老版本可能被序列化成字符串。
  static bool _tokenHasQuota(Map it) {
    final unlimited = it['unlimited_quota'];
    if (unlimited == true) return true;
    if (unlimited is num && unlimited != 0) return true;
    if (unlimited is String) {
      final s = unlimited.trim().toLowerCase();
      if (s == 'true' || s == '1') return true;
    }
    final remain = it['remain_quota'];
    final n = remain is num ? remain.toInt() : int.tryParse('$remain') ?? 0;
    return n > 0;
  }

  /// 新建一个令牌并用它当 API Key（省得用户去网页点一次）。
  ///
  /// group 留空 = 跟随用户自己的分组（站点按用户分组计费/分渠道），
  /// 这正是「默认分组」的语义；填别的值会被站点校验为「无权访问 xx 分组」。
  ///
  /// 站点新建接口只回 success:true，不回钥匙；列表接口又只回掩码，
  /// 所以必须回查最新一条的 id，再调 /api/token/{id}/key 取明文。
  Future<String?> createTokenKey({
    String? bearer,
    SessionCookie? sessionCookie,
    required String name,
    String group = '',
  }) async {
    try {
      // 第一步：记下当前最大 id，用来识别「刚建的那条」
      String? beforeId;
      for (final it in await _listTokens(bearer: bearer, sessionCookie: sessionCookie)) {
        if (it is Map) {
          final id = (it['id'] ?? '').toString();
          if (id.isNotEmpty && (beforeId == null || _idGreater(id, beforeId))) beforeId = id;
        }
      }

      // 第二步：创建。走 unlimited_quota=true，避免又造出一条零额度废令牌。
      final body = <String, dynamic>{
        'name': name,
        'remain_quota': 0,
        'expired_time': -1,
        'unlimited_quota': true,
        if (group.isNotEmpty) 'group': group,
      };
      await _send('POST', '/api/token/', bearer: bearer, sessionCookie: sessionCookie, body: body);

      // 第三步：回查新 id，再调 /api/token/{id}/key 取明文（列表里只有掩码）
      final items = await _listTokens(bearer: bearer, sessionCookie: sessionCookie);
      final candidates = <Map>[];
      for (final it in items) {
        if (it is! Map) continue;
        final id = (it['id'] ?? '').toString();
        final status = it['status'];
        if (id.isEmpty) continue;
        if (status != null && status != 1) continue;
        // beforeId 为空（列表老接口失败）时退化为「按名字找」，别把所有旧令牌都当候选
        if (beforeId != null && !_idGreater(id, beforeId)) continue;
        if (beforeId == null && it['name'] != name) continue;
        candidates.add(it);
      }
      candidates.sort(
        (a, b) => _idGreater((a['id'] ?? '').toString(), (b['id'] ?? '').toString()) ? -1 : 1,
      );

      for (final it in candidates) {
        final key = await _revealTokenKey(
          bearer: bearer,
          sessionCookie: sessionCookie,
          id: (it['id'] ?? '').toString(),
        );
        if (key != null) return key;
      }
      // 兜底：直接按名字找回刚建的那条
      for (final it in items) {
        if (it is! Map || it['name'] != name) continue;
        final key = await _revealTokenKey(
          bearer: bearer,
          sessionCookie: sessionCookie,
          id: (it['id'] ?? '').toString(),
        );
        if (key != null) return key;
      }
    } catch (_) {}
    return null;
  }

  static bool _idGreater(String a, String b) {
    final ia = int.tryParse(a) ?? -1;
    final ib = int.tryParse(b) ?? -1;
    return ia > ib;
  }


  /// 用兑换码给当前账号充值。
  ///
  /// 站点 POST /api/user/topup 直接接受 {key}，核销成功返回本次入账的
  /// quota（1 美元 = 50 万）。站点侧失败时统一回「兑换失败」，不区分
  /// 无效/已用/过期（防探测）；这里不猜状态，但把原始返回带上，
  /// 出问题时至少能看到服务端原话。
  Future<int> redeem({
    String? bearer,
    SessionCookie? sessionCookie,
    required String code,
  }) async {
    final k = code.trim();
    if (k.isEmpty) {
      throw const ApiException('兑换码是空的', fixHint: '把买到的那串码粘进来');
    }
    // 失败时让 _send 的报错直接穿出去：它已带 HTTP 状态 + 服务端原话。
    final j = await _send(
      'POST',
      '/api/user/topup',
      bearer: bearer,
      sessionCookie: sessionCookie,
      body: {'key': k},
    );
    final d = j['data'];
    if (d is int) return d;
    if (d is num) return d.toInt();
    final parsed = int.tryParse('$d');
    if (parsed == null) {
      // success:true 但 data 里没有 quota 数：核销大概率已成功，金额以刷新后的余额差为准
      return 0;
    }
    return parsed;
  }

  /// 从 Set-Cookie 里解析会话 cookie（同时认 new_api_refresh 与 session）。
  static SessionCookie? _cookieOf(String? raw) => parseSessionCookie(raw);

  // ── 在线充值：支付网关（站点 /pay-api/ 下，见 lib/pay/pay_api.dart） ──

  /// 套餐直充下单。只发档位和渠道，价格由网关的档位表决定。
  ///
  /// 不套 withRetry：建单请求发出去但没收到回应时重试，网关里会多出一笔待付单，
  /// 用户只付其中一笔，另一笔永远挂着。宁可让用户自己再点一次。
  /// 网关要表单里的 `token`（拿去站点 /api/user/self 换用户 id），同时带 Bearer。
  Future<Map<String, dynamic>> createPackageOrder({
    required String bearer,
    required String tier,
    required String channel,
  }) async {
    final token = bearer.trim();
    if (token.isEmpty) {
      throw const ApiException('还没登录站点账户', fixHint: '用账号密码登录后才能在线充值');
    }
    final j = await _gateway(
      'POST',
      siteUri('/pay-api/api/pay/package'),
      bearer: token,
      form: {'tier': tier, 'channel': channel, 'token': token},
    );
    final code = j['code'];
    if (code is num && code.toInt() != 1) {
      final msg = '${j['msg'] ?? ''}'.trim();
      // auth_failed：网关拿这个令牌换不到用户，通常是 access_token 过期。标成 401，
      // 让 AuthNotifier 续期后重试一次——网关是在建单之前拒的，重试不会多出一笔单。
      throw ApiException(
        payGatewayMessage(msg),
        fixHint: msg.isEmpty ? '网关没给原因，原始返回：${_rawDetail(jsonEncode(j))}' : '网关原话：$msg',
        status: msg == 'auth_failed' ? 401 : null,
        retryable: false,
      );
    }
    return j;
  }

  /// 查一笔套餐单的状态（不需要登录凭证，订单号就是凭据）。
  Future<Map<String, dynamic>> packageOrderStatus(String outTradeNo) {
    final no = outTradeNo.trim();
    if (no.isEmpty) throw const ApiException('订单号是空的');
    return _gateway('GET', siteUri('/pay-api/api/pay/status').replace(queryParameters: {'out_trade_no': no}));
  }

  /// 支付网关的统一出口。网关不是 New API，信封是 `{code, msg, ...}`，
  /// 所以不走 [_sendOnce] 的 `{success, message}` 判定；报错照样带上原始返回。
  Future<Map<String, dynamic>> _gateway(
    String method,
    Uri uri, {
    String? bearer,
    Map<String, String>? form,
  }) async {
    final client = inner ?? http.Client();
    try {
      final req = http.Request(method, uri)
        ..headers.addAll({
          'Accept': 'application/json',
          if (bearer != null && bearer.isNotEmpty) 'Authorization': 'Bearer $bearer',
        });
      if (form != null) req.bodyFields = form;
      final resp = await client.send(req).timeout(const Duration(seconds: 30));
      final text = await resp.stream.bytesToString();
      if (resp.statusCode == 401) {
        throw const ApiException('登录已失效', fixHint: '重新登录一次站点账户', status: 401);
      }
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        final detail = _rawDetail(text);
        throw ApiException(
          '支付网关返回 ${resp.statusCode}${detail.isEmpty ? '' : '：$detail'}',
          status: resp.statusCode,
        );
      }
      if (text.trim().isEmpty) {
        throw ApiException('支付网关没给返回', fixHint: '${uri.path} 回了空响应');
      }
      final decoded = _decodeOrThrow(text);
      if (decoded is! Map) {
        throw ApiException('支付网关返回的不是 JSON 对象', fixHint: _rawDetail(text));
      }
      return decoded.cast<String, dynamic>();
    } on ApiException {
      rethrow;
    } on TimeoutException {
      throw const ApiException('支付网关没响应', fixHint: '检查网络，或稍后再试');
    } on SocketException {
      throw ApiException('连不上 ${uri.host}', fixHint: '看看网络通不通');
    } on http.ClientException catch (e) {
      throw ApiException('请求失败：${e.message}');
    } finally {
      if (inner == null) client.close();
    }
  }
}

/// 站点用户。额度的单位是站点配置的 quota_per_unit（这个站点 1 美元 = 500000）。
class SiteUser {
  const SiteUser({
    required this.name,
    required this.email,
    required this.quota,
    required this.usedQuota,
    required this.quotaPerUnit,
    this.group = '',
  });

  final String name;
  final String email;
  final int quota;
  final int usedQuota;
  final double quotaPerUnit;
  final String group;

  /// 剩余额度（美元）。站点 quota_display_type 是 USD 时按美元显示。
  double get remainingUsd => quotaToUsd(quota, quotaPerUnit);

  /// 已用额度（美元）。
  double get usedUsd => quotaToUsd(usedQuota, quotaPerUnit);

  factory SiteUser.fromSelf(Map<String, dynamic> m) {
    int i(Object? v) {
      if (v is int) return v;
      if (v is num) return v.toInt();
      return int.tryParse('$v') ?? 0;
    }

    double d(Object? v, double fallback) {
      if (v is num) return v.toDouble();
      return double.tryParse('$v') ?? fallback;
    }

    return SiteUser(
      name: (m['display_name'] ?? m['username'] ?? m['name'] ?? '').toString(),
      email: (m['email'] ?? '').toString(),
      quota: i(m['quota']),
      usedQuota: i(m['used_quota']),
      quotaPerUnit: d(m['quota_per_unit'], 500000),
      group: (m['group'] ?? '').toString(),
    );
  }
}
