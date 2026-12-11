import 'dart:async';

import 'package:http/http.dart' as http;

import 'providers_table.dart';

typedef DetectedKey = ({
  String key,
  String? provider,
  String? baseUrl,
  String? siteUrl,
  String? name,
  bool webCredential,
});

final _url = RegExp(r'https?://[^\s<>"“”「」。，；、]+', caseSensitive: false);
final _key = RegExp(r'(?<![\w-])(?:sk-[\w-]{3,}|AIza[\w-]{8,})(?![\w-])');
final _jwt = RegExp(r'\beyJ[\w-]+\.[\w-]+(?:\.[\w-]+)?');
final _zhipu = RegExp(r'\b[a-fA-F0-9]{16,}\.[A-Za-z0-9_-]{6,}\b');
final _session = RegExp(
  r'(?:__Secure-next-auth\.session-token|__Secure-authjs\.session-token|session[_ -]?token|access[_ -]?token)\s*["”]?\s*[:=]\s*["“]?[^\s,"”;}]{8,}',
  caseSensitive: false,
);

Uri? keyEndpoint(String text) {
  final uri = Uri.tryParse(text.trim());
  if (uri == null ||
      uri.scheme != 'https' ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment ||
      keyMatches(text).isNotEmpty) {
    return null;
  }
  return uri;
}

String? normalizeKeyBase(String text) {
  final uri = keyEndpoint(text);
  if (uri == null) return null;
  var path = uri.path.replaceFirst(RegExp(r'/(?:chat/completions|models)/?$'), '').replaceFirst(RegExp(r'/+$'), '');
  if (!RegExp(r'/(?:v\d+[\w]*|v1beta/openai)$').hasMatch(path)) path += '/v1';
  return uri.replace(path: path).toString();
}

Iterable<RegExpMatch> keyMatches(String text) sync* {
  // Ignore matches inside a larger credential, e.g. sk- inside a JWT.
  final matches = [
    ..._session.allMatches(text),
    ..._jwt.allMatches(text),
    ..._key.allMatches(text),
    ..._zhipu.allMatches(text),
  ]..sort((a, b) => a.start == b.start ? b.end.compareTo(a.end) : a.start.compareTo(b.start));
  var end = 0;
  for (final match in matches) {
    if (match.start < end) continue;
    end = match.end;
    yield match;
  }
}

DetectedKey? detectKey(String text) {
  final match = keyMatches(text).firstOrNull;
  if (match == null) return null;
  final key = match[0]!;
  if (_session.hasMatch(key) || _jwt.hasMatch(key)) {
    return (key: key, provider: null, baseUrl: null, siteUrl: null, name: null, webCredential: true);
  }
  return keyWithContext(key, text);
}

DetectedKey keyWithContext(String key, String text) {
  final urls = _url.allMatches(text).map((match) => match[0]!.replaceFirst(RegExp(r'[),;]+$'), '')).toSet();
  return describeKey(key, url: urls.length == 1 ? urls.single : null);
}

bool isWebCredential(String value) => _session.hasMatch(value) || _jwt.hasMatch(value);

String redactKeys(String text, [Iterable<String> known = const []]) {
  for (final key in known) {
    if (key.isNotEmpty) text = text.replaceAll(key, '［已隐藏钥匙］');
  }
  final matches = keyMatches(text).toList();
  if (matches.isEmpty) return text;
  final buffer = StringBuffer();
  var end = 0;
  for (final m in matches) {
    buffer
      ..write(text.substring(end, m.start))
      ..write('［已隐藏凭证］');
    end = m.end;
  }
  return (buffer..write(text.substring(end))).toString();
}

DetectedKey describeKey(String key, {String? url}) {
  if (url != null) {
    final root = keyEndpoint(url);
    final base = normalizeKeyBase(url);
    for (final entry in keyPlatforms.entries) {
      final platform = entry.value;
      if (platform.baseUrl == base) {
        return (
          key: key,
          provider: entry.key,
          baseUrl: base,
          siteUrl: platform.rechargeUrl,
          name: platform.name,
          webCredential: false,
        );
      }
    }
    return (
      key: key,
      provider: 'compatible',
      baseUrl: base,
      siteUrl: root?.origin,
      name: root?.host,
      webCredential: false,
    );
  }
  final provider = switch (key) {
    final k when k.startsWith('sk-ant-') => 'anthropic',
    final k when k.startsWith('AIza') => 'gemini',
    final k when k.startsWith('sk-or-') => 'openrouter',
    final k when k.startsWith('sk-proj-') || k.startsWith('sk-svcacct-') => 'openai',
    final k when _zhipu.hasMatch(k) => 'zhipu',
    _ => null,
  };
  final platform = keyPlatforms[provider];
  return (
    key: key,
    provider: provider,
    baseUrl: platform?.baseUrl,
    siteUrl: platform?.rechargeUrl,
    name: platform?.name,
    webCredential: false,
  );
}

const webCredentialHint = '这是网页登录用的，不是 API 钥匙；会员订阅不能直接接进来，可以去平台申请 API 钥匙，或用支持你订阅的中转站。';
const unknownKeyHint = '没认出来，填一下地址试试';

String maskKey(String key) => key.length < 8 ? '••••' : '${key.substring(0, 3)}…${key.substring(key.length - 4)}';

Future<String?> probeKey(String key, http.Client client) async {
  final result = Completer<String?>();
  var remaining = ambiguousKeyPlatforms.length;
  for (final name in ambiguousKeyPlatforms) {
    unawaited(() async {
      try {
        final request = http.Request('GET', Uri.parse('${keyPlatforms[name]!.baseUrl}/models'))
          ..followRedirects = false
          ..headers['Authorization'] = 'Bearer $key';
        final response = await client.send(request).timeout(const Duration(seconds: 6));
        if (response.statusCode == 200 && !result.isCompleted) result.complete(name);
        await response.stream.listen(null).cancel();
      } catch (_) {
        // The other platforms can still respond.
      } finally {
        if (--remaining == 0 && !result.isCompleted) result.complete(null);
      }
    }());
  }
  return result.future;
}
