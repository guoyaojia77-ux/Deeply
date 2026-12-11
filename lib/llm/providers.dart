import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../auth/auth_store.dart';
import '../core/config.dart';
import '../core/settings.dart';
import 'deepseek_source.dart';
import 'demo_source.dart';
import 'key_detect.dart';
import 'key_profiles.dart';
import 'providers_table.dart';

export 'key_profiles.dart';
import 'model_catalog.dart';
import 'model_groups.dart';
import 'model_source.dart';

/// 旧入口仍读当前配置的当前钥匙。
class ApiKeyNotifier extends Notifier<String?> {
  @override
  String? build() => ref.watch(activeKeyProfileProvider)?.activeKey;

  Future<void> set(String? key) async {
    final store = ref.read(keyProfilesProvider.notifier);
    final profile = ref.read(activeKeyProfileProvider);
    final k = key?.trim();
    if (k == null || k.isEmpty) {
      if (profile != null) await store.remove(profile.id);
      return;
    }
    final imported = await store.importKey(describeKey(k, url: keyPlatforms['deepseek']!.baseUrl));
    await store.put(imported.profile.edit({'provider': 'deepseek', 'name': 'DeepSeek'}));
    await store.use(imported.profile.id);
  }
}

final apiKeyProvider = NotifierProvider<ApiKeyNotifier, String?>(ApiKeyNotifier.new);

/// 当前是否在用站点账户聊天：用户选了「站点账户」且已登录拿到站点令牌。
///
/// 登录只是「可以用」站点，不等于「必须用」：登录后照样能切回自己的钥匙，
/// 账户保持登录，随时再切回来。
final usesSiteProvider = Provider<bool>((ref) {
  final siteKey = ref.watch(authProvider.select((s) => s?.apiKey ?? ''));
  final ep = ref.watch(endpointProvider.select((e) => e.modelSource));
  return ep == ModelSourceKind.site && siteKey.isNotEmpty;
});

final rechargeUriProvider = Provider<Uri?>((ref) {
  if (ref.watch(usesSiteProvider)) {
    ref.watch(endpointProvider);
    return siteWebUri('');
  }
  return ref.watch(activeKeyProfileProvider)?.rechargeUri;
});

/// 模型源：完全按用户选的「接口来源」决定（登录时会默认切到站点一次）。
///
///   1. 选了「站点账户」且已登录 → 站点的 sk- 令牌 + 站点 /v1
///   2. 其余（包括登录了但切回自己的钥匙）→ 本机填的官方钥匙；没有钥匙就是演示模式
final modelSourceProvider = Provider<ModelSource>((ref) {
  if (ref.watch(usesSiteProvider)) return ref.watch(siteModelSourceProvider) ?? DemoSource();
  return ref.watch(officialModelSourceProvider) ?? DemoSource();
});

final siteModelSourceProvider = Provider<ModelSource?>((ref) {
  final siteKey = ref.watch(authProvider)?.apiKey ?? '';
  ref.watch(endpointProvider);
  if (siteKey.isEmpty) return null;
  final base = siteModelBase;
  final auth = ref.read(authProvider.notifier);
  return DeepSeekSource(siteKey, base: base, repairApiKeyAfter403: () async {
    if (base != siteModelBase || auth.session?.apiKey != siteKey) return null;
    final key = await auth.repairApiKeyAfter403();
    return base == siteModelBase && auth.session?.apiKey == key ? key : null;
  });
});

/// 用户自己的钥匙。只在没选站点时用；站点模式下聊天和后台整理都不碰它。
final officialModelSourceProvider = Provider<ModelSource?>((ref) {
  final profile = ref.watch(activeKeyProfileProvider);
  final key = ref.watch(apiKeyProvider);
  if (key == null || key.isEmpty) return null;
  if (profile == null) return DeepSeekSource(key);
  final active = profile.activeKeyIndex.clamp(0, profile.keys.length - 1);
  final store = ref.read(keyProfilesProvider.notifier);
  return DeepSeekSource(
    key,
    base: profile.deepSeek ? kOfficialModelBase : profile.baseUrl,
    platform: profile.deepSeek
        ? 'deepseek'
        : profile.provider == 'deepseek'
        ? 'compatible'
        : profile.provider,
    alternatives: [
      for (var offset = 1; offset < profile.keys.length; offset++)
        (index: (active + offset) % profile.keys.length, key: profile.keys[(active + offset) % profile.keys.length]),
    ],
    onRotation: (index) async {
      final next = await store.rotate(profile.id, key, profile.keyIdAt(index), profile.baseUrl);
      if (ref.mounted && next != null) ref.read(keyRotationProvider.notifier).show((from: active + 1, to: next + 1));
    },
  );
});

typedef KeyRotation = ({int from, int to});

class KeyRotationNotifier extends Notifier<KeyRotation?> {
  @override
  KeyRotation? build() => null;
  void show(KeyRotation value) => state = value;
}

final keyRotationProvider = NotifierProvider<KeyRotationNotifier, KeyRotation?>(KeyRotationNotifier.new);

/// 走的是 DeepSeek 接口（站点 / 自己的官方钥匙）：图片要换 Flash 模型时用。
final deepSeekRouteProvider = Provider<bool>((ref) {
  if (ref.watch(usesSiteProvider)) return true;
  return ref.watch(activeKeyProfileProvider)?.deepSeek ?? true;
});

/// DeepSeek 原生联网：只有自己的官方钥匙有。中转站没有原生联网，联网交给插件。
final canSearchWebProvider = Provider<bool>((ref) {
  if (ref.watch(usesSiteProvider)) return false;
  return ref.watch(activeKeyProfileProvider)?.deepSeek ?? true;
});

/// 未登录 / 价格表拉取失败时的兜底：DeepSeek 官方公开价。
///
/// ratio 口径与站点一致：$/1M 输入 = ratio * 2。
///   V4.1-Flash 输入 ¥0.13/M 量级（ratio 0.065），输出按 completion 4.1538 倍
///   V4-Pro     输入更高，输出也更高
const _deepSeekFallback = [
  ModelPrice(name: 'deepseek-flash', ratio: 0.065, completionRatio: 4.1538),
  ModelPrice(name: 'deepseek-v4-pro', ratio: 0.12, completionRatio: 4.1667),
];

/// 站点模型价格表。未登录时只保留 DeepSeek 官方兜底，不请求站点。
///
/// 登录后拉取失败（网络 / 非 200 / JSON 异常 / 解析后为空）同样回落兜底，
/// 绝不返回空列表 —— 否则模型面板会全空，用户以为模型没了。
final modelPricingProvider = FutureProvider<List<ModelPrice>>((ref) async {
  final base = ref.watch(endpointProvider.select((ep) => ep.siteBase));
  final logged = ref.watch(authProvider.select((session) => session != null));
  if (!logged) return _deepSeekFallback;
  final cacheKey = 'sitePricing:$base';
  SharedPreferences? prefs;
  try {
    prefs = ref.read(prefsProvider);
  } catch (_) {}
  try {
    final client = http.Client();
    try {
      final resp = await client.get(siteUri('/api/pricing')).timeout(const Duration(seconds: 20));
      if (resp.statusCode == 200) {
        final j = jsonDecode(resp.body);
        final data = (j is Map ? j['data'] : null);
        final parsed = data is List ? parsePricing(data) : const <ModelPrice>[];
        if (parsed.isNotEmpty) {
          await prefs?.setString(cacheKey, jsonEncode(data));
          return parsed;
        }
      }
    } finally {
      client.close();
    }
  } catch (_) {}
  // 这次没拉到（网络抖、开机还没联网）：先用上次拉到的价格，过一会儿自己再拉一次，
  // 不能让整个会话都只剩兜底价，否则模型列表和「本轮消耗」都看不到价格。
  final timer = Timer(const Duration(seconds: 20), ref.invalidateSelf);
  ref.onDispose(timer.cancel);
  try {
    final cached = prefs?.getString(cacheKey);
    if (cached != null) {
      final parsed = parsePricing(jsonDecode(cached) as List);
      if (parsed.isNotEmpty) return parsed;
    }
  } catch (_) {}
  return _deepSeekFallback;
});

/// 分组后的模型表，供模型选择面板直接用。
final groupedModelsProvider = Provider<Map<ModelGroup, List<ModelPrice>>>((ref) {
  final all = ref.watch(modelPricingProvider).value ?? const <ModelPrice>[];
  return groupModels(all);
});

/// 可选模型列表：换钥匙/登录后重新拉；拉不到就用内置的两个，不报错打扰。
///
/// 站点会把图片模型也放在 /v1/models 里，聊天面板只留对话模型，
/// 否则「DeepSeek-V4.1-Flash」和「seedream」混在一起，选错就发不出消息。
final modelListProvider = FutureProvider<List<String>>((ref) async {
  final source = ref.watch(modelSourceProvider);
  final site = ref.watch(usesSiteProvider);
  final profile = ref.watch(activeKeyProfileProvider);
  final thirdParty = site || profile == null || profile.deepSeek || source.isDemo ? null : profile;
  final fallback = thirdParty == null
      ? fallbackModels
      : thirdParty.models.isNotEmpty
      ? chatModelsOf(thirdParty.models)
      : [if (keyPlatforms[thirdParty.provider] case final platform?) platform.cheapModel];
  try {
    final all = await source.listModels();
    if (thirdParty == null) {
      final chat = all.where((id) => !isImageModel(id)).toList();
      if (chat.isNotEmpty) return chat;
      return all.isEmpty ? fallbackModels : all;
    }
    final chat = chatModelsOf(all);
    return chat.isEmpty ? fallback : chat;
  } catch (_) {
    return fallback;
  }
});
