/// 站点登录的纯逻辑：cookie 解析、额度换算、报错翻译。
///
/// 不依赖 Flutter，方便单测直接跑（见 test/site_core_test.dart）。
library;

/// 登录响应里可能放 access_token 的位置。
///
/// New API 成功时返回 {success:true, data:{...user, access_token}}；
/// 老版本也可能把 token 放在顶层。依次找。
String? accessTokenFrom(Map<String, dynamic> j) {
  const keys = ['access_token', 'accessToken', 'token'];
  final sources = <Map<String, dynamic>>[
    if (j['data'] is Map) (j['data'] as Map).cast<String, dynamic>(),
    if (j['data'] is Map && (j['data'] as Map)['user'] is Map)
      ((j['data'] as Map)['user'] as Map).cast<String, dynamic>(),
    j,
  ];
  for (final m in sources) {
    for (final k in keys) {
      final v = m[k];
      if (v is String && v.trim().isNotEmpty) return v.trim();
    }
  }
  return null;
}

/// 站点下发的会话 cookie 名，按优先级排列。
///
/// 新版 New API 用 `new_api_refresh`（Path=/api/user/auth），
/// 老版用 `session`。两个都认，谁在响应里就用谁。
const sessionCookieNames = ['new_api_refresh', 'session'];

/// 解析结果：名字 + 值，两个都要，发请求时得按原名带上。
typedef SessionCookie = ({String name, String value});

/// 从 Set-Cookie 响应头里挑出会话 cookie。
///
/// 服务器可能把多个 cookie 塞进一个字符串（逗号分隔），单个 cookie 的
/// `Expires=Wed, 21 Oct ...` 里也有逗号——直接 split(',') 会把名字切断，
/// 所以用正则按 `名字=` 定位，值取到 `;` 或 `,` 为止。
SessionCookie? parseSessionCookie(String? raw) {
  if (raw == null || raw.trim().isEmpty) return null;
  for (final name in sessionCookieNames) {
    final m = RegExp(
      '(?:^|[;,\\s])${RegExp.escape(name)}=([^;,\\s]+)',
    ).firstMatch(raw);
    final v = m?.group(1)?.trim() ?? '';
    if (v.isNotEmpty) return (name: name, value: v);
  }
  return null;
}

/// quota 计数换成美元。站点 quota_per_unit 默认 500000（1 美元）。
double quotaToUsd(int quota, double quotaPerUnit) {
  if (quotaPerUnit <= 0) return 0;
  return quota / quotaPerUnit;
}

/// 把站点返回的英文报错翻成人话。
String humanizeSiteMessage(String raw) {
  final s = raw.trim();
  if (s.isEmpty) return '站点拒绝了这次请求';
  final low = s.toLowerCase();
  if (low.contains('username or password is incorrect')) return '账号或密码不对';
  if (low.contains('verification code')) return '邮箱验证码不对或已过期';
  if (low.contains('non-existent account')) return '这个邮箱收不到信，换一个再试';
  if (low.contains('already exist') || low.contains('已被注册')) return '这个用户名已经被注册';
  if (low.contains('access token')) return '令牌不对，或已经失效';
  if (low.contains('banned')) return '这个账号被封了';
  if (low.contains('rate limit') || low.contains('too many')) return '操作太频繁，等一会儿再试';
  // 兑换码：站点统一回「兑换失败」，不区分无效/已用/过期（防探测）。
  // 这里也不猜，只把性质说清楚，原始返回由 fixHint 带出。
  if (low.contains('兑换失败') || low.contains('redemption') || low.contains('topup')) {
    return '兑换码无效、已被使用，或不属于当前站点';
  }
  return s.length > 120 ? '${s.substring(0, 120)}…' : s;
}

/// 令牌补上 sk- 前缀（站点有的版本存裸 key）。
String normalizeTokenKey(String raw) {
  final k = raw.trim();
  if (k.isEmpty) return '';
  return k.startsWith('sk-') ? k : 'sk-$k';
}

/// 从登录/注册响应里拿用户对象。New API 放在 data 下，也认裸对象。
Map<String, dynamic>? userFromEnvelope(Map<String, dynamic> j) {
  final d = j['data'];
  if (d is Map) {
    final m = d.cast<String, dynamic>();
    final u = m['user'];
    if (u is Map) return u.cast<String, dynamic>();
    return m;
  }
  final u = j['user'];
  if (u is Map) return u.cast<String, dynamic>();
  return null;
}
