/// 登录态。字段与站点返回解耦：站点怎么返回，由 SiteApi 映射到这里。
class Session {
  const Session({
    required this.cookie,
    this.cookieName = 'new_api_refresh',
    this.accessToken = '',
    this.userId = '',
    this.name = '',
    this.email = '',
    this.avatar,
    this.expiresAt,
    this.quota = 0,
    this.usedQuota = 0,
    this.quotaPerUnit = 500000,
    this.group = '',
    this.apiKey = '',
    this.extra = const {},
  });

  /// 会话 cookie 的**名字**：新版站点是 `new_api_refresh`，老版是 `session`。
  final String cookieName;

  /// 会话 cookie 的值。
  final String cookie;

  /// 站点 access_token：认证主用，不受 cookie Path 限制。
  final String accessToken;
  final String userId;
  final String name;
  final String email;
  final String? avatar;
  final DateTime? expiresAt;

  /// 站点额度（原始 quota 计数）。1 美元 = quotaPerUnit。
  final int quota;
  final int usedQuota;
  final double quotaPerUnit;
  final String group;

  /// 站点里可用的 sk- 令牌，登录后自动拿一个，对话直接能用。
  final String apiKey;

  final Map<String, String> extra;

  bool get expired => expiresAt != null && DateTime.now().isAfter(expiresAt!);

  /// 有 access_token 或 cookie 任一个，就算有站点凭证。
  bool get hasCredential => accessToken.isNotEmpty || cookie.isNotEmpty;

  /// 能不能直接发对话请求：站点凭证、或手填的 sk- 钥匙都算。
  bool get canTalk => hasCredential || apiKey.isNotEmpty;

  /// 剩余额度（美元）。
  double get remainingUsd => quotaPerUnit <= 0 ? 0 : quota / quotaPerUnit;

  /// 已用额度（美元）。
  double get usedUsd => quotaPerUnit <= 0 ? 0 : usedQuota / quotaPerUnit;

  /// 界面上显示的称呼：名字优先，其次邮箱前缀，最后兜底。
  String get displayName {
    if (name.trim().isNotEmpty) return name.trim();
    if (email.contains('@')) return email.split('@').first;
    if (userId.isNotEmpty) return userId;
    return '已登录';
  }

  Map<String, dynamic> toJson() => {
    'cookie': cookie,
    'cookieName': cookieName,
    if (accessToken.isNotEmpty) 'accessToken': accessToken,
    'userId': userId,
    'name': name,
    'email': email,
    if (avatar != null) 'avatar': avatar,
    if (expiresAt != null) 'expiresAt': expiresAt!.millisecondsSinceEpoch,
    'quota': quota,
    'usedQuota': usedQuota,
    'quotaPerUnit': quotaPerUnit,
    if (group.isNotEmpty) 'group': group,
    if (apiKey.isNotEmpty) 'apiKey': apiKey,
    if (extra.isNotEmpty) 'extra': extra,
  };

  factory Session.fromJson(Map<String, dynamic> j) {
    final raw = j['extra'];
    int i(Object? v) {
      if (v is int) return v;
      if (v is num) return v.toInt();
      return int.tryParse('$v') ?? 0;
    }

    return Session(
      cookie: j['cookie'] as String? ?? '',
      cookieName: j['cookieName'] as String? ?? 'new_api_refresh',
      // 老版本把 access_token 键成 'token'。只当 accessToken 用——
      // 把它塞进 cookie 会发出 `new_api_refresh=tk_...`，反而让站点判未登录。
      accessToken: j['accessToken'] as String? ?? j['token'] as String? ?? '',
      userId: j['userId'] as String? ?? '',
      name: j['name'] as String? ?? '',
      email: j['email'] as String? ?? '',
      avatar: j['avatar'] as String?,
      expiresAt: j['expiresAt'] is int ? DateTime.fromMillisecondsSinceEpoch(j['expiresAt'] as int) : null,
      quota: i(j['quota']),
      usedQuota: i(j['usedQuota']),
      quotaPerUnit: (j['quotaPerUnit'] is num) ? (j['quotaPerUnit'] as num).toDouble() : 500000,
      group: j['group'] as String? ?? '',
      apiKey: j['apiKey'] as String? ?? '',
      extra: raw is Map ? raw.map((k, v) => MapEntry('$k', '$v')) : const {},
    );
  }

  Session copyWith({
    String? cookie,
    String? cookieName,
    String? accessToken,
    String? name,
    String? email,
    DateTime? expiresAt,
    int? quota,
    int? usedQuota,
    double? quotaPerUnit,
    String? apiKey,
    bool clearExpiry = false,
  }) => Session(
    cookie: cookie ?? this.cookie,
    cookieName: cookieName ?? this.cookieName,
    accessToken: accessToken ?? this.accessToken,
    userId: userId,
    name: name ?? this.name,
    email: email ?? this.email,
    avatar: avatar,
    expiresAt: clearExpiry ? null : (expiresAt ?? this.expiresAt),
    quota: quota ?? this.quota,
    usedQuota: usedQuota ?? this.usedQuota,
    quotaPerUnit: quotaPerUnit ?? this.quotaPerUnit,
    group: group,
    apiKey: apiKey ?? this.apiKey,
    extra: extra,
  );
}
