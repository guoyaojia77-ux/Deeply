import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../core/config.dart';
import '../net/api_client.dart';
import '../pay/pay_api.dart';
import 'session.dart';
import 'site_api.dart';
import 'site_core.dart';

const _storage = FlutterSecureStorage();
const _sessionKey = 'session';

/// 启动时注入（main 里读钥匙串）。
final initialSessionProvider = Provider<Session?>((ref) => null);

/// 从系统钥匙串读出上次的登录态。
Future<Session?> readStoredSession() async {
  try {
    final raw = await _storage.read(key: _sessionKey);
    if (raw == null || raw.isEmpty) return null;
    final j = jsonDecode(raw);
    if (j is! Map) return null;
    final s = Session.fromJson(j.cast<String, dynamic>());
    // 只贴了 sk- 钥匙的登录态也要能恢复：canTalk 覆盖「站点凭证或钥匙」两种情况
    if (!s.canTalk || s.expired) return null;
    return s;
  } catch (_) {
    return null;
  }
}

/// 登录态只存钥匙串，不明文落盘，也不进备份包。
class AuthNotifier extends Notifier<Session?> {
  bool _busy = false;

  SiteApi get _api => SiteApi();

  @override
  Session? build() => ref.watch(initialSessionProvider);

  Session? get session => state;

  /// 登录成功后把接口来源切成 deeply API：地址自动变成站点，余额就是站点额度。
  Future<void> _useSiteSource() async {
    final ep = ref.read(endpointProvider.notifier);
    await ep.setModelSource(ModelSourceKind.site);
  }

  Future<void> _persist(Session? s) async {
    if (s == null) {
      await _storage.delete(key: _sessionKey);
      // 登录态没了，之前的「同步失败」也就失去意义，别让设置页一直挂着旧错
      _reportSyncError(null);
    } else {
      await _storage.write(key: _sessionKey, value: jsonEncode(s.toJson()));
    }
    state = s;
  }

  /// 账号 + 密码登录站点。成功返回 null，失败返回一句人话错误。
  Future<String?> login({required String username, required String password}) async {
    if (_busy) return '正在登录，请稍候';
    _busy = true;
    try {
      final r = await _api.login(username, password);
      final s = await _buildSession(accessToken: r.accessToken, cookie: r.cookie);
      await _persist(s);
      await _useSiteSource();
      return null;
    } catch (e) {
      return authErrorText(e);
    } finally {
      _busy = false;
    }
  }

  /// 注册站点账号并直接登录：邮箱 → 验证码 → 账号密码。
  Future<String?> sendCode(String email) async {
    try {
      await _api.sendVerificationCode(email);
      return null;
    } catch (e) {
      return authErrorText(e);
    }
  }

  Future<String?> register({
    required String username,
    required String password,
    required String email,
    required String code,
  }) async {
    if (_busy) return '正在处理，请稍候';
    if (username.trim().length < 3) return '用户名至少 3 个字符';
    if (password.length < 6) return '密码至少 6 位';
    if (!email.contains('@')) return '邮箱写得不对';
    _busy = true;
    try {
      final r = await _api.register(
        username: username.trim(),
        password: password,
        email: email.trim(),
        code: code.trim(),
      );
      final s = await _buildSession(accessToken: r.accessToken, cookie: r.cookie);
      await _persist(s);
      await _useSiteSource();
      return null;
    } catch (e) {
      return authErrorText(e);
    } finally {
      _busy = false;
    }
  }

  /// 直接粘贴站点令牌登录。
  Future<String?> loginWithToken(String token) async {
    final t = token.trim();
    if (t.isEmpty) return '令牌是空的';
    final s = Session(cookie: '', apiKey: t);
    await _persist(s);
    return null;
  }

  /// 手里的钥匙报「额度不足」时，换一条真正可用的令牌。
  ///
  /// 站点里「用户余额」和「令牌额度」是两层：旧令牌可能 remain_quota=0，
  /// 用它请求就会 403「剩余额度 $0」，但账号本身是有钱的。ensureTokenKey
  /// 会跳过零额度废令牌、必要时把它改成不限额（此时**钥匙字符串不变**）、
  /// 实在没有就新建一条。
  ///
  /// 所以这里不能用「钥匙变了没有」判断成败：原地修成不限额时返回的还是
  /// 同一把钥匙，它其实已经能用了。判据只能是「ensureTokenKey 交回了
  /// 非空钥匙」——它只在三件事都失败时才返回 null。
  Future<bool> renewApiKey() async {
    final cur = state;
    if (cur == null || !cur.hasCredential) return false;
    try {
      final key = await _withAuthRetry(
        (s) => _api.ensureTokenKey(bearer: s.accessToken, sessionCookie: _cookieOf(s)),
      );
      if (key == null || key.isEmpty) return false;
      final base = state ?? cur;
      if (key != base.apiKey) await _persist(base.copyWith(apiKey: key));
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 对话请求被判 403（「剩余额度: $0」）时调一次：换/修令牌 + 对齐余额。
  ///
  /// 只做一次，调用方负责重试一次；不在这里循环，避免令牌被刷爆。
  /// 返回可直接用于重试的钥匙，换不到返回 null。
  ///
  /// 注意返回值**可能等于**调用前的 apiKey：零额度令牌被就地改成
  /// unlimited_quota=true 时，站点给的还是同一串钥匙。调用方拿到非 null
  /// 就该原样重试一次，不要拿它和旧值比。
  ///
  /// 不再单独 createTokenKey：ensureTokenKey 的第 4 步（列表里一条都没有
  /// 或修不动）本来就会新建一条 unlimited 令牌，再补一刀只会在站点里
  /// 堆一串用不上的令牌。
  Future<String?> repairApiKeyAfter403() async {
    final cur = state;
    if (cur == null || !cur.hasCredential) return null;
    try {
      // 令牌接口自己也可能因为 access_token 过期而 401，走同一套续期逻辑
      final key = await _withAuthRetry(
        (s) => _api.ensureTokenKey(bearer: s.accessToken, sessionCookie: _cookieOf(s)),
      );
      if (key == null || key.isEmpty) return null;
      final base = state ?? cur;
      if (key != base.apiKey) await _persist(base.copyWith(apiKey: key));
      // 令牌换了/修了，余额也顺手对齐（站点额度可能刚变），让界面数字可信
      await refreshQuota();
      return key;
    } catch (_) {
      return null;
    }
  }

  /// 用 cookie 换一个新的 access_token，并把轮换后的 cookie 写回会话。
  ///
  /// 站点 access_token 只有 15 分钟（站点 service/auth_token.go:18），
  /// 过期后 `/api/user/*` 全回 401。refresh cookie 能活 30 天，是唯一出路。
  /// 站点每次刷新都会轮换 refresh token，新旧只在 30 秒重放窗口内共存，
  /// 所以响应里的 cookie 必须落盘，不然下一次刷新会被判「已被轮换」。
  ///
  /// 返回 null 表示续不上：要么没有会话 cookie（只贴了 sk- 钥匙），
  /// 要么站点判定会话已撤销。401 时顺手清掉本地登录态，别让用户
  /// 反复撞同一个错。
  Future<Session?> _renewBearer(Session cur) async {
    final cookie = _cookieOf(cur);
    if (cookie == null) return null;
    try {
      final r = await _api.refreshSession(cookie);
      final next = cur.copyWith(
        accessToken: r.accessToken,
        cookie: r.cookie?.value,
        cookieName: r.cookie?.name,
      );
      await _persist(next);
      return next;
    } on ApiException catch (e) {
      if (e.status == 401) await _persist(null);
      return null;
    } catch (_) {
      return null;
    }
  }

  /// 跑一次需要站点凭证的请求；被 401 就续一次 token 再重试一次。
  ///
  /// 只续一次，不循环，避免 refresh token 被自己刷到轮换失效。
  Future<T> _withAuthRetry<T>(Future<T> Function(Session s) fn) async {
    final cur = state;
    if (cur == null) {
      throw const ApiException('还没登录站点账户', fixHint: '先用账号密码登录，或粘贴一把 sk- 钥匙');
    }
    try {
      return await fn(cur);
    } on ApiException catch (e) {
      if (e.status != 401) rethrow;
      final renewed = await _renewBearer(cur);
      if (renewed == null) rethrow;
      return await fn(renewed);
    }
  }

  /// 用 cookie 拉一次资料与额度，顺手确保有一个可用令牌。
  SessionCookie? _cookieOf(Session s) =>
      s.cookie.isEmpty ? null : (name: s.cookieName, value: s.cookie);

  /// 登录/注册成功后组装会话。
  ///
  /// 凭证（access_token / cookie）是硬要求，拿不到就直接失败；
  /// 资料与额度是软要求——站点 /api/user/self 偶发抽风时不能让用户
  /// 「登录成功却进不去」，此时先用空资料落地，余额交给 refresh 补。
  Future<Session> _buildSession({String? accessToken, SessionCookie? cookie}) async {
    var token = accessToken;
    var ck = cookie;
    // 站点只回 cookie 不给 access_token 时，先拿 cookie 换一把 token。
    // 站点鉴权只读 Authorization 头，没有 token 的话后面每个接口都 401。
    if ((token == null || token.isEmpty) && ck != null && ck.value.isNotEmpty) {
      try {
        final r = await _api.refreshSession(ck);
        token = r.accessToken;
        ck = r.cookie ?? ck;
      } catch (_) {
        // 换不到就先按 cookie 落地，后续 refresh() 还会再试
      }
    }
    Map<String, dynamic> self = const {};
    String? selfError;
    try {
      self = await _api.me(bearer: token, sessionCookie: ck);
    } on ApiException catch (e) {
      selfError = e.fixHint == null ? e.message : '${e.message}（${e.fixHint}）';
    }
    final u = SiteUser.fromSelf(self);
    // 用账号自带的那个默认令牌，并把它设成不限额度；
    // 这样不会在站点里堆一串新建的令牌。
    final key = await _api.ensureTokenKey(bearer: token, sessionCookie: ck);
    return Session(
      cookie: ck?.value ?? '',
      cookieName: ck?.name ?? 'new_api_refresh',
      accessToken: token ?? '',
      userId: (self['id'] ?? '').toString(),
      name: u.name,
      email: u.email,
      quota: u.quota,
      usedQuota: u.usedQuota,
      quotaPerUnit: u.quotaPerUnit,
      group: u.group,
      apiKey: key ?? '',
      // 资料没拉到时把原因留在会话里，设置页能看见，不至于「什么都没说」
      extra: selfError == null ? const {} : {'selfError': selfError},
    );
  }

  /// 刷新资料与额度；会话失效会清掉登录态。
  ///
  /// 顺带自愈：登录时没拿到密钥（站点令牌接口临时抽风）的账号，
  /// 这里补发一次，否则对话会一直落到演示模式。
  ///
  /// 失败不抛异常（产品上要保持静默），但会把最后一次失败原因记到
  /// [authSyncErrorProvider] 里，让设置页能区分「网络不通」和「登录已失效」。
  Future<void> refresh() async {
    final cur = state;
    if (cur == null || !cur.hasCredential) return;
    try {
      final self = await _withAuthRetry(
        (s) => _api.me(bearer: s.accessToken, sessionCookie: _cookieOf(s)),
      );
      final u = SiteUser.fromSelf(self);
      final base = state ?? cur;
      var next = base.copyWith(
        name: u.name,
        email: u.email,
        quota: u.quota,
        usedQuota: u.usedQuota,
        quotaPerUnit: u.quotaPerUnit,
      );
      if (next.apiKey.isEmpty) {
        final key = await _api.ensureTokenKey(
          bearer: next.accessToken,
          sessionCookie: _cookieOf(next),
        );
        if (key != null && key.isNotEmpty) next = next.copyWith(apiKey: key);
      }
      await _persist(next);
      _reportSyncError(null);
    } catch (e) {
      // Token 失效由后续请求自己暴露，这里不误清；但原因要留痕
      _reportSyncError(e);
    }
  }

  /// 在线充值下单（套餐直充）。
  ///
  /// 和兑换码一样，只有账号密码登录、手里有站点凭证时才知道「充给谁」；
  /// 只贴了 sk- 钥匙的登录方式进不了账号钱包。
  Future<PayOrder> createPackageOrder(PayTier tier, String channel) async {
    final cur = state;
    if (cur == null || !cur.hasCredential) {
      throw ApiException(
        cur == null ? '先登录站点账户再充值' : '当前是「只填 API 钥匙」状态，在线充值进不了这个账号',
        fixHint: '用账号密码登录站点后，在线支付才会进账号钱包',
      );
    }
    final j = await _withAuthRetry(
      (s) => _api.createPackageOrder(bearer: s.accessToken, tier: tier.id, channel: channel),
    );
    final order = PayOrder.fromGateway(j, tier);
    if (order.tradeNo.isEmpty || order.payUrl.isEmpty) {
      throw ApiException('下单没拿到收银台', fixHint: '网关原始返回：${jsonEncode(j)}');
    }
    return order;
  }

  /// 查一笔充值单的状态。
  Future<PayStatus> checkPackageOrder(String tradeNo) async =>
      payStatusOf(await _api.packageOrderStatus(tradeNo));

  /// 只刷新额度，给余额那一行用。
  ///
  /// 同样不抛异常，失败原因进 [authSyncErrorProvider]。401 且续期也失败时
  /// 登录态已经被 _withAuthRetry 清掉，界面会自然回到未登录。
  Future<void> refreshQuota() async {
    final cur = state;
    if (cur == null || !cur.hasCredential) return;
    try {
      final self = await _withAuthRetry(
        (s) => _api.me(bearer: s.accessToken, sessionCookie: _cookieOf(s)),
      );
      final u = SiteUser.fromSelf(self);
      final base = state ?? cur;
      await _persist(
        base.copyWith(quota: u.quota, usedQuota: u.usedQuota, quotaPerUnit: u.quotaPerUnit),
      );
      _reportSyncError(null);
    } catch (e) {
      _reportSyncError(e);
    }
  }

  /// 把「同步失败」的状态与原因挂到 provider 上，供 UI 探测。
  ///
  /// 401 与其它错误的区别很关键：401 说明凭证没了（_withAuthRetry 已清
  /// state），而超时/500 只是这一次没拿到数，登录态还在。
  void _reportSyncError(Object? e) {
    String? text;
    if (e != null) {
      text = e is ApiException
          ? (e.fixHint == null ? e.message : '${e.message}（${e.fixHint}）')
          : e.toString();
    }
    final notifier = ref.read(authSyncErrorProvider.notifier);
    if (notifier.state != text) notifier.set(text);
  }

  /// 兑换码充值：核销后把余额刷新回来，返回本次入账的美元数。
  ///
  /// 站点核销成功时会在 data 里回本次入账的 quota；万一没回，就用
  /// 「刷新前后余额差」兜底，保证返回的数跟用户看到的余额一致。
  Future<double> redeemCode(String code) async {
    final cur = state;
    if (cur == null || !cur.hasCredential) {
      // 只贴了 sk- 钥匙的登录方式没有账号会话，站点不认这笔充值
      throw ApiException(
        cur == null ? '先登录站点账户再兑换' : '当前是「只填 API 钥匙」状态，兑换码进不了这个账号',
        fixHint: '用账号密码登录站点后，兑换码才会进账号钱包',
      );
    }
    final beforeQuota = cur.quota;
    // 401 说明请求在鉴权层就被挡下了，兑换码没被核销，续期后重试不会重复入账。
    final quota = await _withAuthRetry(
      (s) => _api.redeem(bearer: s.accessToken, sessionCookie: _cookieOf(s), code: code),
    );
    await refreshQuota();
    final unit = (state?.quotaPerUnit ?? cur.quotaPerUnit) <= 0
        ? kQuotaPerUsd.toDouble()
        : (state?.quotaPerUnit ?? cur.quotaPerUnit);
    if (quota > 0) return quota / unit;
    // 站点没回 quota：用余额差算（refreshQuota 失败时差值为 0，返回 0 不谎报）
    final afterQuota = state?.quota ?? beforeQuota;
    final delta = afterQuota - beforeQuota;
    return delta > 0 ? delta / unit : 0;
  }

  Future<void> logout() async {
    final cur = state;
    if (cur == null) return;
    if (cur.hasCredential) {
      await _api.logout(bearer: cur.accessToken, sessionCookie: _cookieOf(cur));
    }
    await _persist(null);
    // 退出后没有站点额度了，回落到官方 API
    await ref.read(endpointProvider.notifier).setModelSource(ModelSourceKind.official);
  }
}

final authProvider = NotifierProvider<AuthNotifier, Session?>(AuthNotifier.new);

/// 上一次「后台同步」（refresh / refreshQuota）失败的原因；null = 一切正常。
///
/// 这两个方法本身必须保持静默（不能因为一次网络抖动把界面炸了），
/// 但「静默」不等于「不可见」：设置页的余额行可以 watch 这个 provider，
/// 在拿不到数时给出「网络不通」还是「登录已失效」的区别。
final authSyncErrorProvider = NotifierProvider<AuthSyncErrorNotifier, String?>(
  AuthSyncErrorNotifier.new,
);

class AuthSyncErrorNotifier extends Notifier<String?> {
  @override
  String? build() => null;

  /// 直接赋值，不触发任何副作用：它只是给 UI 读的一面镜子。
  void set(String? text) => state = text;
}

/// 站点令牌，给模型源用。
final authTokenProvider = Provider<String?>((ref) => ref.watch(authProvider)?.apiKey);

/// 把任意异常翻成界面上能直接显示的一句话。
String authErrorText(Object e) {
  if (e is ApiException) {
    return e.fixHint == null ? e.message : '${e.message}（${e.fixHint}）';
  }
  try {
    final s = e.toString();
    return s.length > 160 ? s.substring(0, 160) : s;
  } catch (_) {
    return '登录失败';
  }
}
