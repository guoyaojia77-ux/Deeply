import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import '../core/config.dart';
import '../core/settings.dart';
import '../data/characters.dart';
import '../data/chat_store.dart';
import '../kernel/kernel.dart';
import '../llm/providers.dart';
import 'diag_log.dart';

const _diag = MethodChannel('deeply/diag');

/// 拼一份报错检测报告（纯文本）。
///
/// 只收「后台状况」：手机型号与系统、内存/存储/省电/后台限制、系统记下的退出原因、
/// 本 App 记下的异常与卡顿、回复的耗时统计、开了哪些显示效果和插件、数据量（只有个数和大小）、
/// 两个服务器连不连得上。不收：任何消息、角色、记忆、知识库内容，钥匙，账户名，自定义服务器地址。
/// [read] 传 `ref.read`（界面里的 WidgetRef 或模块里的 Ref 都行）。
Future<String> buildDiagReport(T Function<T>(ProviderListenable<T>) read) async {
  final b = StringBuffer();
  final now = DateTime.now();
  void h(String title) => b
    ..writeln()
    ..writeln('══ $title ══');
  void kv(String k, Object? v) => b.writeln('$k：${v ?? '—'}');

  b.writeln('Deeply 报错检测报告');
  kv('生成时间', '${now.year}-${now.month}-${now.day} ${DiagLog.fmtTime(now).split(' ').last}（UTC${_tz(now)}）');
  kv('App 版本', kAppVersion);
  b.writeln('本报告只含手机与 App 的运行状况，不含任何聊天内容、角色、记忆、钥匙或账户信息。');

  // ── 手机与系统（原生读）
  h('手机与系统');
  try {
    final env = await _diag.invokeMapMethod<String, Object?>('environment') ?? const {};
    for (final e in env.entries) {
      kv(_envLabel[e.key] ?? e.key, e.value);
    }
  } on MissingPluginException {
    b.writeln('这台设备读不到（没有原生检测通道）');
  } on PlatformException catch (e) {
    b.writeln('读不到：${e.message ?? e.code}');
  }

  // ── 系统记下的退出原因
  h('最近几次 App 退出（系统记录，Android 11 起才有）');
  try {
    final list = await _diag.invokeListMethod<Object?>('exitReasons') ?? const [];
    if (list.isEmpty) b.writeln('系统没有记录（Android 11 以下，或刚装好还没退出过）');
    for (final raw in list) {
      final m = (raw as Map).cast<String, Object?>();
      final at = DateTime.fromMillisecondsSinceEpoch(m['time'] as int);
      b.writeln('· ${DiagLog.fmtTime(at)}  ${m['reason']}  当时${m['importance']}  内存 ${m['pssMb']} MB'
          '${m['description'] == null ? '' : '  说明：${DiagLog.scrub('${m['description']}')}'}');
      if (m['trace'] case final String trace when trace.isNotEmpty) {
        b.writeln('  ANR 堆栈（前 120 行）：');
        for (final line in trace.split('\n')) {
          b.writeln('    $line');
        }
      }
    }
  } on MissingPluginException {
    b.writeln('这台设备读不到（没有原生检测通道）');
  } on PlatformException catch (e) {
    b.writeln('读不到：${e.message ?? e.code}');
  }

  // ── 本次运行
  final log = DiagLog.instance;
  h('本次运行');
  if (log == null) {
    b.writeln('记录本没装上：${DiagLog.installError ?? '原因不明'}（下面的记录会是空的）');
  } else {
    final s = log.stats;
    final up = DiagLog.uptime;
    kv('已运行', '${up.inMinutes} 分 ${up.inSeconds % 60} 秒');
    kv('冷启动到首屏', log.coldStartMs == null ? null : '${log.coldStartMs} ms');
    kv('画面帧', '${s.frames} 帧，慢帧（>33ms）${s.frames == 0 ? 0 : (s.slowFrames * 100 / s.frames).toStringAsFixed(1)}%，'
        '卡住（>0.7s）${s.frozenFrames} 帧，最长 ${s.worstFrameMs} ms');
    kv('回复', '正常 ${s.turnsOk} 轮，异常 ${s.turnsBad} 轮，'
        '平均首字 ${s.firstTokenCount == 0 ? '—' : '${(s.firstTokenSum / s.firstTokenCount / 1000).toStringAsFixed(1)} s'}，'
        '最慢首字 ${s.worstFirstMs == 0 ? '—' : '${(s.worstFirstMs / 1000).toStringAsFixed(1)} s'}');
    kv('本次异常', '${s.errors} 次');
  }

  // ── App 状态（只有开关、个数、大小）
  h('App 设置与数据量（不含内容）');
  final st = read(settingsProvider);
  final a = st.appearance;
  kv('模型来源', read(usesSiteProvider) ? '站点账户' : (read(apiKeyProvider) != null ? '自己的钥匙' : '未设置'));
  kv('服务器', siteBase == kSiteBase ? Uri.parse(siteBase).host : '自定义服务器（地址不收集）');
  kv('默认模型 / 思考', '${st.model} / ${st.think.name}');
  kv('联网搜索', st.webSearch);
  kv('记忆', st.memoryOn);
  kv('知识库', st.knowledgeOn);
  kv('全局记忆', st.globalMemory);
  kv('深浅色 / 字号', '${st.themeMode.name} / ${st.fontSize}');
  kv('配色 / 材质', '${st.palette.name} / ${st.finish.name}');
  kv('动效 / 氛围光 / 光感', '${st.motion} / ${st.aurora} / ${a.light.name}');
  kv('壁纸', a.wallpaper.isEmpty || !a.wallpaperOn ? '没开' : '开着（模糊 ${a.wallpaperBlur}）');
  kv('主题包', st.themeId.isEmpty ? '内置' : '已用主题包');
  kv('宠物', st.petOn ? '开（${st.petId}）' : '关');
  final chats = read(chatsProvider);
  kv('对话数 / 消息总数', '${chats.length} / ${chats.fold<int>(0, (n, c) => n + c.messages.length)}');
  kv('最长一段对话', '${chats.fold<int>(0, (n, c) => c.messages.length > n ? c.messages.length : n)} 条消息');
  final book = read(bookProvider);
  kv('角色数', book.characters.length);
  final plugins = read(kernelProvider).plugins;
  kv('开着的插件', plugins.where((p) => p.enabled).map((p) => '${p.id}${p.version == null ? '' : '@${p.version}'}').join('、'));
  kv('关着的插件', plugins.where((p) => !p.enabled).map((p) => p.id).join('、'));
  try {
    final support = await getApplicationSupportDirectory();
    b.writeln('数据文件（只列名字和大小）：');
    final entries = support.listSync()..sort((x, y) => x.path.compareTo(y.path));
    for (final e in entries) {
      final name = e.path.split(Platform.pathSeparator).last;
      final size = e is File ? e.lengthSync() : _dirSize(e);
      b.writeln('  $name  ${_size(size)}');
    }
  } catch (e) {
    b.writeln('数据文件读不到：${e.runtimeType}');
  }
  try {
    // 记忆库在文档目录（不在上面的支持目录里）：长对话的检索索引都在这
    final memory = Directory('${(await getApplicationDocumentsDirectory()).path}/memory');
    if (memory.existsSync()) {
      for (final f in memory.listSync().whereType<File>()) {
        b.writeln('  memory/${f.path.split(Platform.pathSeparator).last}  ${_size(f.lengthSync())}');
      }
    }
  } catch (e) {
    b.writeln('记忆库文件读不到：${e.runtimeType}');
  }

  // ── 连通性（只看能不能连、多快，不带任何身份）
  h('网络连通（现在测一次）');
  final client = http.Client();
  try {
    for (final (label, url) in [
      ('站点', siteBase == kSiteBase ? '$kSiteBase/api/status' : '$siteBase/api/status'),
      ('DeepSeek 官方', '$kOfficialModelBase/models'),
      ('GitHub 更新', kReleaseUrl),
    ]) {
      final t0 = DateTime.now();
      try {
        final r = await client.get(Uri.parse(url)).timeout(const Duration(seconds: 8));
        b.writeln('$label：HTTP ${r.statusCode}，${DateTime.now().difference(t0).inMilliseconds} ms');
      } catch (e) {
        b.writeln('$label：连不上（${e.runtimeType}：${DiagLog.scrub('$e', max: 120)}），${DateTime.now().difference(t0).inMilliseconds} ms');
      }
    }
  } finally {
    client.close();
  }
  b.writeln('（站点或官方返回 401 只说明「连得上、没带钥匙」，是正常的；我们测试时故意不带钥匙。）');

  // ── 记录
  h('记录（旧 → 新，最多 400 条）');
  final entries = log?.entries() ?? const [];
  if (entries.isEmpty) b.writeln('没有记录。');
  for (final e in entries) {
    final at = DateTime.fromMillisecondsSinceEpoch(e['t'] as int);
    if (e['k'] == 'error') {
      b.writeln('${DiagLog.fmtTime(at)}  [异常·${e['w']}] ${e['type']}：${e['m']}');
      for (final f in (e['s'] as List? ?? const [])) {
        b.writeln('      $f');
      }
    } else {
      b.writeln('${DiagLog.fmtTime(at)}  [${_kind[e['k']] ?? e['k']}] ${e['m']}');
    }
  }
  return b.toString();
}

String _tz(DateTime d) {
  final o = d.timeZoneOffset;
  return '${o.isNegative ? '-' : '+'}${o.inHours.abs()}';
}

int _dirSize(FileSystemEntity e) {
  if (e is! Directory) return 0;
  var n = 0;
  try {
    for (final f in e.listSync(recursive: true, followLinks: false)) {
      if (f is File) n += f.lengthSync();
    }
  } catch (_) {}
  return n;
}

String _size(int bytes) => bytes >= 1 << 20
    ? '${(bytes / (1 << 20)).toStringAsFixed(1)} MB'
    : '${(bytes / 1024).toStringAsFixed(0)} KB';

const _kind = {
  'start': '启动', 'ready': '首屏', 'pause': '后台', 'resume': '前台', 'detach': '销毁',
  'jank': '卡顿', 'turn': '回复', 'turn.stall': '回复卡住', 'turn.lost': '回复中断', 'clear': '清空', 'memory': '记忆',
};

const _envLabel = {
  'manufacturer': '厂商', 'brand': '品牌', 'model': '型号', 'device': '设备代号',
  'androidRelease': 'Android 版本', 'sdkInt': 'SDK', 'securityPatch': '安全补丁', 'romDisplay': '系统版本号',
  'romIncremental': '系统构建', 'abis': 'CPU 架构', 'hardware': '硬件', 'socModel': '芯片',
  'appVersion': '安装的版本', 'installer': '安装来源',
  'ramTotalMb': '内存总量 MB', 'ramAvailMb': '可用内存 MB', 'ramLowThresholdMb': '低内存线 MB', 'ramLowNow': '现在内存吃紧',
  'heapClassMb': '单应用堆上限 MB', 'heapLargeClassMb': '大堆上限 MB', 'lowRamDevice': '低内存机型',
  'processPssMb': '本 App 占用 MB', 'javaHeapUsedMb': 'Java 堆已用 MB', 'nativeHeapUsedMb': '原生堆已用 MB',
  'storageFreeMb': '剩余存储 MB', 'storageTotalMb': '存储总量 MB', 'appFilesMb': 'App 数据 MB', 'appCacheMb': 'App 缓存 MB',
  'powerSaveMode': '省电模式', 'ignoringBatteryOptimizations': '已允许不受电池优化', 'backgroundRestricted': '后台被限制',
  'standbyBucket': '待机分组', 'thermalStatus': '发热等级(0正常)', 'batteryPercent': '电量 %',
  'webViewPackage': 'WebView', 'refreshRateHz': '刷新率 Hz', 'screen': '屏幕', 'fontScale': '系统字体缩放',
  'animatorScale': '系统动画缩放', 'darkUi': '系统深色', 'network': '网络',
};
