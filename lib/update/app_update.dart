import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/config.dart';

const _platform = MethodChannel('deeply/incoming');
const _downloadTimeout = Duration(seconds: 30);
final _sha256Pattern = RegExp(r'^[0-9a-f]{64}$');
const _redirectCodes = {301, 302, 303, 307, 308};

class UpdateInfo {
  const UpdateInfo({
    required this.versionCode,
    required this.versionName,
    required this.apk,
    required this.sha256,
    required this.resolvedUrls,
    required this.force,
    this.notes,
    this.mirrors = const [],
    this.size,
    this.minVersionCode,
  });

  final int versionCode;
  final String versionName;
  final String? notes;
  final String apk;
  final List<String> mirrors;
  final String sha256;
  final int? size, minVersionCode;
  final List<Uri> resolvedUrls;
  final bool force;
}

/// 一次查更新的结果：有更新 / 已是最新 / 查不了。
///
/// 以前 `checkUpdate` 用 null 表示后两种，调用方只能一律说「已经是最新版」，
/// 网络断了也说已是最新。现在三种情况分开，原因一路带到界面和日志。
sealed class UpdateCheck {
  const UpdateCheck();
}

/// 有更新。[source] 是拿到清单的来源（[kUpdateManifestUrls] 里的一项）。
final class UpdateAvailable extends UpdateCheck {
  const UpdateAvailable(this.info, {required this.source});

  final UpdateInfo info;
  final String source;
}

/// 已是最新：至少一个来源返回了合法清单，且版本不比本机新。
final class UpToDate extends UpdateCheck {
  const UpToDate({required this.source});

  final String source;
}

/// 查不了：所有来源都失败了。[failures] 按尝试顺序逐条保留真实原因。
final class UpdateCheckFailed extends UpdateCheck {
  UpdateCheckFailed(List<UpdateSourceFailure> failures) : failures = List.unmodifiable(failures);

  final List<UpdateSourceFailure> failures;

  /// 第一个来源的原因，给 toast 的第一句用。
  String? get firstReason => failures.isEmpty ? null : failures.first.reason;

  /// 全部来源的完整原因，一行一条。
  String get detail => failures.map((failure) => '$failure').join('\n');
}

/// 某个来源失败的真实原因。
///
/// 只准写清事实（超时 / HTTP 状态码 / 哪个字段不合法 / 跳转去了哪 / 异常原文），
/// 不要用一句「网络错误」把原因盖掉。
class UpdateSourceFailure {
  const UpdateSourceFailure({required this.source, required this.reason});

  /// 清单地址；本机版本号取不到时是「本机版本号」。
  final String source;

  final String reason;

  @override
  String toString() => '$source：$reason';
}

/// 清单解析结果：成功给 [info]，失败给 [problem]（缺哪个字段、哪个地址不对）。
class _ManifestRead {
  const _ManifestRead.ok(this.info) : problem = null;
  const _ManifestRead.bad(this.problem) : info = null;

  final UpdateInfo? info;
  final String? problem;
}

Uri? _resolveHttps(Uri base, String address) {
  final reference = Uri.tryParse(address.trim());
  if (reference == null || address.trim().isEmpty) return null;
  final url = base.resolveUri(reference);
  return url.scheme == 'https' && url.host.isNotEmpty ? url : null;
}

UpdateInfo? parseUpdate(Object? json, Uri manifestUrl, int currentBuild) {
  final info = _readManifest(json, manifestUrl, currentBuild).info;
  if (info == null || info.versionCode <= currentBuild) return null;
  return info;
}

/// 解析并校验清单。与 [parseUpdate] 的区别：版本不比本机新不算错（返回 info，
/// 由调用方判成「已是最新」），字段不合法要说清是哪个字段。
_ManifestRead _readManifest(Object? json, Uri manifestUrl, int currentBuild) {
  if (manifestUrl.scheme != 'https') {
    return _ManifestRead.bad('清单地址不是 https：$manifestUrl');
  }
  if (json is! Map<String, dynamic>) {
    return const _ManifestRead.bad('顶层不是 JSON 对象');
  }
  final versionCode = json['versionCode'];
  if (versionCode is! int) return const _ManifestRead.bad('versionCode 不是整数');
  final versionName = json['versionName'];
  if (versionName is! String || versionName.trim().isEmpty) {
    return const _ManifestRead.bad('versionName 不是非空字符串');
  }
  final notes = json['notes'];
  if (notes != null && notes is! String) return const _ManifestRead.bad('notes 不是字符串');
  final apk = json['apk'];
  if (apk is! String) return const _ManifestRead.bad('apk 不是字符串');
  final mirrors = json['mirrors'];
  if (mirrors != null && mirrors is! List) return const _ManifestRead.bad('mirrors 不是数组');
  final sha256 = json['sha256'];
  if (sha256 is! String || !_sha256Pattern.hasMatch(sha256)) {
    return const _ManifestRead.bad('sha256 缺失或不是 64 位小写十六进制');
  }
  final size = json['size'];
  if (size != null && (size is! int || size <= 0)) {
    return const _ManifestRead.bad('size 不是正整数');
  }
  final minVersionCode = json['minVersionCode'];
  if (minVersionCode != null && (minVersionCode is! int || minVersionCode < 0)) {
    return const _ManifestRead.bad('minVersionCode 不是非负整数');
  }
  final primary = _resolveHttps(manifestUrl, apk);
  if (primary == null) return _ManifestRead.bad('apk 不是 https 地址：$apk');
  final mirrorAddresses = <String>[];
  final urls = {primary};
  if (mirrors is List) {
    for (final mirror in mirrors.whereType<String>()) {
      final url = _resolveHttps(manifestUrl, mirror);
      if (url != null && urls.add(url)) mirrorAddresses.add(mirror);
    }
  }
  return _ManifestRead.ok(
    UpdateInfo(
      versionCode: versionCode,
      versionName: versionName.trim(),
      notes: notes as String?,
      apk: apk,
      mirrors: List.unmodifiable(mirrorAddresses),
      sha256: sha256,
      size: size as int?,
      minVersionCode: minVersionCode as int?,
      resolvedUrls: List.unmodifiable(urls),
      force: minVersionCode is int && currentBuild < minVersionCode,
    ),
  );
}

Future<int?> appBuild() => _platform.invokeMethod<int>('appBuild');

Future<bool> canInstallApk() async => await _platform.invokeMethod<bool>('canInstallApk') ?? false;

Future<void> openInstallPermission() => _platform.invokeMethod<void>('openInstallPermission');

Future<void> installApk(String path) => _platform.invokeMethod<void>('installApk', {'path': path});

Future<String?> _sha256File(String path) => _platform.invokeMethod<String>('sha256File', {'path': path});

Future<({Uri url, http.StreamedResponse response})> _getHttps(
  http.Client client,
  Uri url,
  Future<void> abortTrigger,
) async {
  if (url.scheme != 'https' || url.host.isEmpty) throw http.ClientException('更新地址不是 https：$url', url);
  for (var redirects = 0; redirects <= 5; redirects++) {
    final request = http.AbortableRequest('GET', url, abortTrigger: abortTrigger)..followRedirects = false;
    final response = await client.send(request);
    if (!_redirectCodes.contains(response.statusCode)) return (url: url, response: response);
    await response.stream.listen(null).cancel();
    final location = response.headers['location'];
    if (location == null || location.trim().isEmpty) {
      throw http.ClientException('HTTP ${response.statusCode} 跳转没有 Location 头', url);
    }
    final next = _resolveHttps(url, location);
    if (next == null) throw http.ClientException('跳转目标不是 https：$location', url);
    url = next;
  }
  throw http.ClientException('连续跳转超过 5 次', url);
}

/// 单个来源的失败，[reason] 就是给用户/日志看的那句话。
class _SourceFailure implements Exception {
  const _SourceFailure(this.reason);

  final String reason;

  @override
  String toString() => reason;
}

/// 把时间写得让人看懂，同时不抹掉毫秒级的上限。
String _durationText(Duration duration) {
  final ms = duration.inMilliseconds;
  if (ms < 1000) return '$ms 毫秒';
  final seconds = (ms / 1000).toStringAsFixed(1);
  return '${seconds.endsWith('.0') ? seconds.substring(0, seconds.length - 2) : seconds} 秒';
}

/// 异常原文：保留能定位问题的那部分，不要统一换成「网络错误」。
String _failureText(Object error) {
  if (error is http.ClientException) {
    final uri = error.uri;
    return '请求失败：${error.message}${uri == null ? '' : '（$uri）'}';
  }
  return '异常：$error';
}

/// 请求一个清单地址并校验内容。
///
/// 网络层失败（HTTP 状态码、跳转不合法）抛 [_SourceFailure] 或
/// [http.ClientException]；清单内容不合法返回 [_ManifestRead.bad]。
Future<_ManifestRead> _fetchManifest(
  http.Client client,
  Uri manifestUrl,
  int build,
  Future<void> abortTrigger,
) async {
  final result = await _getHttps(client, manifestUrl, abortTrigger);
  final response = result.response;
  if (response.statusCode != 200) {
    await response.stream.listen(null).cancel();
    final phrase = response.reasonPhrase;
    throw _SourceFailure('HTTP ${response.statusCode}${phrase == null || phrase.isEmpty ? '' : ' $phrase'}');
  }
  Object? json;
  try {
    json = jsonDecode(await response.stream.bytesToString(utf8));
  } on FormatException catch (error) {
    return _ManifestRead.bad('不是合法 JSON：${error.message}');
  }
  return _readManifest(json, result.url, build);
}

/// 把配置里的来源字符串变成带时间戳（防缓存）的清单地址。
({Uri? url, String? problem}) _sourceUri(String source) {
  final base = Uri.tryParse(source);
  if (base == null) return (url: null, problem: '来源地址不合法：$source');
  if (base.scheme != 'https' || base.host.isEmpty) {
    return (url: null, problem: '来源地址不是 https：$source');
  }
  return (
    url: base.replace(
      queryParameters: {...base.queryParameters, 't': DateTime.now().millisecondsSinceEpoch.toString()},
    ),
    problem: null,
  );
}

/// 依次尝试 [sources] 里的清单地址，返回有更新 / 已是最新 / 查不了。
///
/// 单个来源最多等 [timeout]（沿用 10 秒）；整次检查最多 [totalTimeout]，
/// 默认 20 秒（够两个来源各等满 10 秒，再多就报「没轮到」）。第一个拿到
/// 合法清单的来源就定结果：即使版本不比本机新，也不再试后面的来源。
Future<UpdateCheck> checkUpdate({
  http.Client? client,
  Duration timeout = const Duration(seconds: 10),
  Duration totalTimeout = const Duration(seconds: 20),
  List<String> sources = kUpdateManifestUrls,
}) async {
  int? build;
  Object? buildError;
  try {
    build = await appBuild();
  } catch (error) {
    buildError = error;
  }
  final currentBuild = build;
  if (currentBuild == null) {
    // 连本机版本号都拿不到，没法判断新旧；原因照样留下。
    return UpdateCheckFailed([
      UpdateSourceFailure(
        source: '本机版本号',
        reason: buildError == null ? '原生通道没有返回版本号' : '拿不到本机版本号：$buildError',
      ),
    ]);
  }
  if (sources.isEmpty) {
    return UpdateCheckFailed(const [
      UpdateSourceFailure(source: '更新来源', reason: '没有配置任何更新清单地址'),
    ]);
  }
  final failures = <UpdateSourceFailure>[];
  final connection = client ?? http.Client();
  final deadline = DateTime.now().add(totalTimeout);
  try {
    for (final source in sources) {
      final remaining = deadline.difference(DateTime.now());
      if (remaining <= Duration.zero) {
        failures.add(
          UpdateSourceFailure(
            source: source,
            reason: '整次检查超过 ${_durationText(totalTimeout)}，没轮到检查这个来源',
          ),
        );
        continue;
      }
      final located = _sourceUri(source);
      final manifestUrl = located.url;
      if (manifestUrl == null) {
        failures.add(UpdateSourceFailure(source: source, reason: located.problem ?? '来源地址不可用'));
        continue;
      }
      final budget = remaining < timeout ? remaining : timeout;
      final abort = Completer<void>();
      try {
        final read = await _fetchManifest(connection, manifestUrl, currentBuild, abort.future).timeout(budget);
        final info = read.info;
        if (info != null) {
          if (info.versionCode > currentBuild) return UpdateAvailable(info, source: source);
          return UpToDate(source: source);
        }
        failures.add(
          UpdateSourceFailure(source: source, reason: '清单不合法：${read.problem ?? '原因未知'}'),
        );
      } on TimeoutException {
        failures.add(
          UpdateSourceFailure(source: source, reason: '超时：${_durationText(budget)}内没有响应'),
        );
      } on _SourceFailure catch (error) {
        failures.add(UpdateSourceFailure(source: source, reason: error.reason));
      } catch (error, stack) {
        failures.add(UpdateSourceFailure(source: source, reason: _failureText(error)));
        debugPrint('[update] 检查 $source 时出现未预期异常：$error\n${stack.toString().split('\n').first}');
      } finally {
        if (!abort.isCompleted) abort.complete();
      }
    }
  } finally {
    if (client == null) connection.close();
  }
  return UpdateCheckFailed(failures);
}

/// 用户勾了「本版本不再提示」再点「以后再说」时记下的版本号。更新的版本照常提示；强制更新不看它。
const _skipKey = 'updateSkipVersion';

/// 启动时要不要弹：这一版没被勾过「本版本不再提示」就弹。
/// 没勾直接「以后再说」不记任何东西，从后台划掉 App 再打开还会弹（作者 2026-12-12 定）。
bool isUpdateSkipped(SharedPreferences prefs, UpdateInfo info) =>
    !info.force && prefs.getInt(_skipKey) == info.versionCode;

Future<void> skipUpdate(SharedPreferences prefs, UpdateInfo info) async {
  if (info.force) return;
  await prefs.setInt(_skipKey, info.versionCode);
}

/// 系统下载服务里这次更新的状态（见原生 UpdateDownloads）。
/// [state]：none / running / pending / paused / verifying / verified / failed / unavailable（系统下载服务用不了）。
class BackgroundDownload {
  const BackgroundDownload({required this.state, this.versionCode, this.downloaded, this.total, this.reason});

  factory BackgroundDownload.fromMap(Map<Object?, Object?> m) => BackgroundDownload(
    state: '${m['state'] ?? 'none'}',
    versionCode: (m['versionCode'] as num?)?.toInt(),
    downloaded: (m['downloaded'] as num?)?.toInt(),
    total: (m['total'] as num?)?.toInt(),
    reason: m['reason'] as String?,
  );

  final String state;
  final int? versionCode;
  final int? downloaded, total;
  final String? reason;

  bool get active => const {'running', 'pending', 'paused', 'verifying'}.contains(state);

  /// 0~1；总大小未知时为 null。
  double? get progress {
    final d = downloaded, t = total;
    if (d == null || t == null || t <= 0) return null;
    return (d / t).clamp(0.0, 1.0).toDouble();
  }
}

/// 交给系统下载服务开始下（同一版本已在下或已下好不会重开）。下完原生侧核对 sha256 并发通知。
Future<BackgroundDownload> startBackgroundDownload(UpdateInfo info) async {
  final m = await _platform.invokeMethod<Map<Object?, Object?>>('updateDownloadStart', {
    'urls': [for (final u in info.resolvedUrls) u.toString()],
    'sha256': info.sha256,
    'versionCode': info.versionCode,
    'versionName': info.versionName,
  });
  return BackgroundDownload.fromMap(m ?? const {});
}

Future<BackgroundDownload> backgroundDownloadStatus() async =>
    BackgroundDownload.fromMap(await _platform.invokeMethod<Map<Object?, Object?>>('updateDownloadStatus') ?? const {});

Future<void> cancelBackgroundDownload() => _platform.invokeMethod<void>('updateDownloadCancel');

/// 安装已校验通过的后台下载包；没有可装的返回 false。
Future<bool> installBackgroundDownload() async =>
    await _platform.invokeMethod<bool>('updateDownloadInstall') ?? false;

class UpdateDownloadCancellation {
  final _cancelled = Completer<void>();

  void cancel() {
    if (!_cancelled.isCompleted) _cancelled.complete();
  }

  void _check() {
    if (_cancelled.isCompleted) throw const UpdateDownloadCancelled();
  }
}

class UpdateDownloadCancelled implements Exception {
  const UpdateDownloadCancelled();
}

class UpdateDownloadException implements Exception {
  const UpdateDownloadException(this.message);

  final String message;

  @override
  String toString() => message;
}

bool _downloading = false;

Future<File> downloadUpdate(
  UpdateInfo info,
  void Function(double) onProgress, {
  http.Client? client,
  Future<Directory> Function()? temporaryDirectory,
  Future<String?> Function(String)? sha256File,
  UpdateDownloadCancellation? cancellation,
}) async {
  if (_downloading) throw const UpdateDownloadException('正在清理上一次下载，请稍后重试');
  _downloading = true;
  try {
    final temp = await (temporaryDirectory ?? getTemporaryDirectory)();
    final directory = Directory('${temp.path}/update');
    await directory.create(recursive: true);
    await for (final entry in directory.list(followLinks: false)) {
      if (entry is File || entry is Link) await entry.delete();
    }
    final file = File('${directory.path}/Deeply-${info.versionCode}.apk');
    final hash = sha256File ?? _sha256File;
    final connection = client ?? http.Client();
    try {
      for (final url in info.resolvedUrls) {
        cancellation?._check();
        final abort = Completer<void>();
        if (cancellation != null) {
          unawaited(
            Future.any([cancellation._cancelled.future, abort.future]).then((_) {
              if (!abort.isCompleted) abort.complete();
            }),
          );
        }
        var verified = false;
        try {
          onProgress(0);
          final request = _getHttps(connection, url, abort.future).timeout(_downloadTimeout);
          final result = cancellation == null
              ? await request
              : await Future.any([
                  request,
                  cancellation._cancelled.future.then((_) => throw const UpdateDownloadCancelled()),
                ]);
          final response = result.response;
          if (response.statusCode != 200) {
            await response.stream.listen(null).cancel();
            continue;
          }
          final size = response.contentLength ?? info.size;
          var received = 0;
          final output = await file.open(mode: FileMode.write);
          try {
            await for (final chunk in response.stream.timeout(_downloadTimeout)) {
              cancellation?._check();
              await output.writeFrom(chunk);
              received += chunk.length;
              if (size != null && size > 0) {
                onProgress((received / size).clamp(0.0, 1.0).toDouble());
              }
            }
          } finally {
            await output.close();
          }
          cancellation?._check();
          final actual = await hash(file.path);
          cancellation?._check();
          if (actual != info.sha256) {
            throw const UpdateDownloadException('安装包校验没通过，再试一次');
          }
          onProgress(1);
          verified = true;
          return file;
        } on UpdateDownloadException {
          rethrow;
        } on UpdateDownloadCancelled {
          rethrow;
        } catch (_) {
          cancellation?._check();
        } finally {
          if (!abort.isCompleted) abort.complete();
          if (!verified && await file.exists()) await file.delete();
        }
      }
    } finally {
      if (client == null) connection.close();
    }
    cancellation?._check();
    throw const UpdateDownloadException('没能下载更新，请检查网络后重试');
  } finally {
    _downloading = false;
  }
}
