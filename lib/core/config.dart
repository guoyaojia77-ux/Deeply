import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'settings.dart';

// 自建时改这里：站点默认地址和兑换码商店。
const kSiteBase = 'https://newapi.gaoruoheng.top';

/// 应用内更新的清单地址，顺序就是尝试顺序：第一个拿到合法清单的生效。
///
/// GitHub 在国内常连不上，所以站点地址放第一，GitHub Release 第二。
const kUpdateManifestUrls = <String>[
  '$kSiteBase/deeply/update.json',
  'https://github.com/guoyaojia77-ux/Deeply/releases/latest/download/update.json',
];

const kShopUrl = 'https://catfk.com/shop/G7YMYGWZ';

/// 报错检测报告的收件邮箱。空 = 发送时不预填收件人，用户自己在分享里选邮箱 / QQ / 微信。
const kFeedbackEmail = '2658044968@qq.com';

/// 当前版本号。修报错的小更新按 0.0.0.1 往上加（作者 12-13 定，如 2.3.3 → 2.3.3.1）。
/// pubspec 只认三段，所以 pubspec 写前三段 + versionCode，安装包里显示的版本名由
/// tools/build_release.ps1 从这里读出来传 --build-name，这里是唯一来源。
///
/// 界面要显示「我是哪一版」时不引 package_info，少一个插件少一次构建风险；
/// 发版时改这里和 pubspec 两处，settings 的「关于」会跟着变。
const kAppVersion = '2.3.3.1';

/// 版本下载页：用户换手机 / 重装时来这里拿最新包，数据靠备份包搬。
const kReleaseUrl = 'https://github.com/guoyaojia77-ux/Deeply/releases';

/// 仓库首页：看更新说明用。
const kRepoUrl = 'https://github.com/guoyaojia77-ux/Deeply';

/// 运行时生效的站点地址。用户在「服务器」里填过就用他填的。
///
/// 做成全局可变值，是因为接口层（SiteApi / 模型源 / 生图）到处都在拼地址，
/// 让每处都去 watch 一个 provider 既啰嗦又容易漏；改地址就在这一处生效。
String siteBase = kSiteBase;

/// 规整用户填的地址：补协议、去掉尾部斜杠。空或看不懂 → 回到默认地址。
///
/// 「不逼用户必填」靠的就是这个兜底：清空保存等于恢复默认，不会把 App 指丢。
String normalizeSiteBase(String? raw) {
  var s = (raw ?? '').trim();
  if (s.isEmpty) return kSiteBase;
  if (!s.startsWith('http://') && !s.startsWith('https://')) s = 'https://$s';
  while (s.endsWith('/')) {
    s = s.substring(0, s.length - 1);
  }
  final u = Uri.tryParse(s);
  // 主机名必须是 ASCII 字母数字 / 连字符 / 点，且带点。光「不是地址」这种
  // 中文串 Uri 也会认，存下去就把 App 指到一个不存在的站上，所以在这里挡掉。
  final host = u?.host ?? '';
  if (host.isEmpty || !host.contains('.') || !_hostOk.hasMatch(host)) return kSiteBase;
  return s;
}

final _hostOk = RegExp(r'^[A-Za-z0-9.\-]+$');

void applySiteBase(String? raw) => siteBase = normalizeSiteBase(raw);

/// 站点名：模型面板那组的标题用，比一长串地址好读。
String get siteName {
  try {
    final h = Uri.parse(siteBase).host;
    return h.isEmpty ? '站点' : h;
  } catch (_) {
    return '站点';
  }
}

/// 站点模型接口（OpenAI 兼容）。对话与额度都走它。
String get siteModelBase => '$siteBase/v1';

/// 官方模型接口。
const kOfficialModelBase = 'https://api.deepseek.com';

/// 兼容旧名字：默认走官方。
const kDefaultModelBase = kOfficialModelBase;

/// 站点接口（/api/...）：登录、注册、用户资料、额度。
Uri siteUri(String path) {
  final p = path.startsWith('/') ? path : '/$path';
  return Uri.parse('$siteBase$p');
}

/// 兑换码里 1 美元 = 50 万 quota（站点 quota_per_unit）。
const kQuotaPerUsd = 500000;

/// 站点网页：充值、令牌管理。
Uri siteWebUri(String path) {
  final p = path.startsWith('/') ? path : '/$path';
  return Uri.parse('$siteBase$p');
}

/// 模型接口来自哪一边。
///
/// 官方 = 用户自己填 DeepSeek 官方钥匙；deeply API = 站点账户的额度。
enum ModelSourceKind { official, site }

extension ModelSourceKindText on ModelSourceKind {
  String get title => switch (this) {
    ModelSourceKind.official => '我的 Key',
    ModelSourceKind.site => '站点账户',
  };

  String get base => switch (this) {
    ModelSourceKind.official => kOfficialModelBase,
    ModelSourceKind.site => siteModelBase,
  };
}

/// 拼接口地址：基址 + 路径，路径自带前导斜杠。
Uri apiUri(String base, String path) {
  var b = base.trim();
  if (b.isEmpty) return Uri.parse(path);
  if (!b.startsWith('http://') && !b.startsWith('https://')) b = 'https://$b';
  while (b.endsWith('/')) {
    b = b.substring(0, b.length - 1);
  }
  final p = path.startsWith('/') ? path : '/$path';
  return Uri.parse('$b$p');
}

/// 接口配置：来源开关 + 站点地址。
///
/// 地址默认就是 [kSiteBase]，用户没改过时字段里存空串（表示「默认」），
/// 这样默认地址换版本后跟着走，不会把老地址卡在本地。
class EndpointConfig {
  const EndpointConfig({
    this.modelSource = ModelSourceKind.official,
    this.sourceChosen = false,
    this.siteBaseUrl = '',
  });

  final ModelSourceKind modelSource;

  /// 用户有没有手动点过「接口来源」。没点过时，登录后默认走 deeply API。
  final bool sourceChosen;

  /// 用户自己填的站点地址；空串 = 用默认的 [kSiteBase]。
  final String siteBaseUrl;

  /// 实际生效的站点地址。
  String get siteBase => siteBaseUrl.isEmpty ? kSiteBase : siteBaseUrl;

  /// 界面上要不要显示成「已改过」。
  bool get siteCustomized => siteBaseUrl.isNotEmpty && siteBaseUrl != kSiteBase;

  /// 当前模型接口基址：官方 api.deepseek.com，deeply API 站点/v1。
  String get modelBase => modelSource == ModelSourceKind.site ? '$siteBase/v1' : kOfficialModelBase;

  /// 站点接口基址，登录与额度都用它。
  String get apiBase => siteBase;

  /// 站点网页（充值 / 注册 / 令牌），给旧调用点用。
  String get site => siteBase;

  EndpointConfig copyWith({ModelSourceKind? modelSource, bool? sourceChosen, String? siteBaseUrl}) =>
      EndpointConfig(
        modelSource: modelSource ?? this.modelSource,
        sourceChosen: sourceChosen ?? this.sourceChosen,
        siteBaseUrl: siteBaseUrl ?? this.siteBaseUrl,
      );

  @override
  bool operator ==(Object other) =>
      other is EndpointConfig &&
      other.modelSource == modelSource &&
      other.sourceChosen == sourceChosen &&
      other.siteBaseUrl == siteBaseUrl;

  @override
  int get hashCode => Object.hash(modelSource, sourceChosen, siteBaseUrl);
}

class EndpointNotifier extends Notifier<EndpointConfig> {
  static const _kSource = 'modelSource';
  static const _kSite = 'siteBaseUrl';

  late SharedPreferences _p;

  @override
  EndpointConfig build() {
    _p = ref.watch(prefsProvider);
    final stored = _p.getString(_kSite) ?? '';
    // 启动时就把地址生效，第一帧的网络请求才不会打到默认站上
    applySiteBase(stored);
    return EndpointConfig(modelSource: _parse(_p.getString(_kSource)), siteBaseUrl: stored);
  }

  static ModelSourceKind _parse(String? raw) =>
      raw == 'site' ? ModelSourceKind.site : ModelSourceKind.official;

  Future<void> setModelSource(ModelSourceKind kind) async {
    state = state.copyWith(modelSource: kind, sourceChosen: true);
    await _p.setString(_kSource, kind == ModelSourceKind.site ? 'site' : 'official');
  }

  /// 存下站点地址。填空 / 填成默认值都当「恢复默认」处理，不写死一份旧地址。
  Future<void> setSiteBase(String? raw) async {
    final norm = normalizeSiteBase(raw);
    final stored = norm == kSiteBase ? '' : norm;
    applySiteBase(stored);
    state = state.copyWith(siteBaseUrl: stored);
    if (stored.isEmpty) {
      await _p.remove(_kSite);
    } else {
      await _p.setString(_kSite, stored);
    }
  }

  /// 恢复默认（只用官方 API，站点地址回默认）。
  Future<void> reset() async {
    state = const EndpointConfig();
    applySiteBase(null);
    await _p.remove(_kSource);
    await _p.remove(_kSite);
  }
}

/// prefsProvider 在 settings.dart 里定义；这里不 watch 具体实例，由 main() 注入。
final endpointProvider =
    NotifierProvider<EndpointNotifier, EndpointConfig>(EndpointNotifier.new);
