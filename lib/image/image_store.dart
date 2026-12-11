import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../auth/auth_store.dart';
import '../core/config.dart';
import '../core/settings.dart';
import 'image_api.dart';
import 'image_models.dart';

class ImageStudioState {
  const ImageStudioState({
    this.busy = false,
    this.startedAt,
    this.error,
    this.hint,
    this.model = kDefaultImageModel,
    this.style = ArtStyle.none,
    this.ratio = ArtRatio.square,
    this.count = 1,
    this.format = 'png',
    this.resolution = '1k',
    this.quality = '2K',
    this.transparent = false,
    this.gifFrames = 9,
    this.gifFrameMs = 200,
    this.refs = const [],
    this.history = const [],
  });

  final bool busy;
  final DateTime? startedAt;
  final String? error;
  final String? hint;
  final String model;
  final ArtStyle style;
  final ArtRatio ratio;
  final int count;
  final String format;
  final String resolution;
  final String quality;
  final bool transparent;
  final int gifFrames;
  final int gifFrameMs;

  /// 参考图：本地路径或 https 地址。
  final List<String> refs;

  /// 最新的一张排在最前面。
  final List<GenImage> history;

  ImageModelSpec get spec => specOrDefault(model);
  GenImage? get latest => history.isEmpty ? null : history.first;

  ImageStudioState copyWith({
    bool? busy,
    DateTime? startedAt,
    bool clearStarted = false,
    String? error,
    bool clearError = false,
    String? hint,
    bool clearHint = false,
    String? model,
    ArtStyle? style,
    ArtRatio? ratio,
    int? count,
    String? format,
    String? resolution,
    String? quality,
    bool? transparent,
    int? gifFrames,
    int? gifFrameMs,
    List<String>? refs,
    List<GenImage>? history,
  }) => ImageStudioState(
    busy: busy ?? this.busy,
    startedAt: clearStarted ? null : (startedAt ?? this.startedAt),
    error: clearError ? null : (error ?? this.error),
    hint: clearHint ? null : (hint ?? this.hint),
    model: model ?? this.model,
    style: style ?? this.style,
    ratio: ratio ?? this.ratio,
    count: count ?? this.count,
    format: format ?? this.format,
    resolution: resolution ?? this.resolution,
    quality: quality ?? this.quality,
    transparent: transparent ?? this.transparent,
    gifFrames: gifFrames ?? this.gifFrames,
    gifFrameMs: gifFrameMs ?? this.gifFrameMs,
    refs: refs ?? this.refs,
    history: history ?? this.history,
  );
}

class ImageStudioNotifier extends Notifier<ImageStudioState> {
  static const _kModel = 'imageModel';
  static const _kHistory = 'imageHistory';
  static const _kStyle = 'imageStyle';
  static const _kRatio = 'imageRatio';
  static const _kDraft = 'imageDraft';
  static const _kCount = 'imageCount';
  static const _kFormat = 'imageFormat';
  static const _kResolution = 'imageResolution';
  static const _kQuality = 'imageQuality';
  static const _kTransparent = 'imageTransparent';
  static const _kGifFrames = 'imageGifFrames';
  static const _kGifFrameMs = 'imageGifFrameMs';
  static const _kRefs = 'imageRefs';

  /// 本地最多留这么多张，超出的连文件一起删。
  static const maxKeep = 60;

  SharedPreferences get _p => ref.read(prefsProvider);

  @override
  ImageStudioState build() {
    final p = ref.watch(prefsProvider);
    final history = <GenImage>[];
    try {
      final raw = p.getString(_kHistory);
      if (raw != null && raw.isNotEmpty) {
        final list = jsonDecode(raw);
        if (list is List) {
          for (final e in list) {
            if (e is Map) history.add(GenImage.fromJson(e.cast<String, dynamic>()));
          }
        }
      }
    } catch (_) {
      // 历史坏了就当作没有，不影响画画
    }
    final model = p.getString(_kModel) ?? kDefaultImageModel;
    final spec = specOrDefault(model);
    final refs = (p.getStringList(_kRefs) ?? const <String>[])
        .where((r) => r.trim().isNotEmpty)
        .take(spec.maxRefs)
        .toList();
    return ImageStudioState(
      model: model,
      style: ArtStyleText.parse(p.getString(_kStyle)),
      ratio: ArtRatioText.parse(p.getString(_kRatio)),
      count: (p.getInt(_kCount) ?? 1).clamp(1, spec.maxCount),
      format: p.getString(_kFormat) ?? 'png',
      resolution: p.getString(_kResolution) ?? '1k',
      quality: p.getString(_kQuality) ?? '2K',
      transparent: p.getBool(_kTransparent) ?? false,
      gifFrames: p.getInt(_kGifFrames) ?? 9,
      gifFrameMs: p.getInt(_kGifFrameMs) ?? 200,
      refs: refs,
      history: history,
    );
  }

  /// 上一次写了一半的描述。空串表示没写过。
  String get draft => _p.getString(_kDraft) ?? '';

  void saveDraft(String text) => _p.setString(_kDraft, text);

  /// 重新开始写了，上一次的报错就不用一直挂在页面上。
  void clearError() {
    if (state.error == null) return;
    state = state.copyWith(clearError: true, clearHint: true);
  }

  ({String base, String key}) get endpoint => (
    base: '${ref.read(endpointProvider).siteBase}/v1',
    key: ref.read(authTokenProvider) ?? '',
  );

  Future<void> setModel(String id) async {
    final m = id.trim();
    if (m.isEmpty || m == state.model) return;
    final spec = specOrDefault(m);
    final refs = state.refs.take(spec.maxRefs).toList();
    final count = state.count.clamp(1, spec.maxCount);
    state = state.copyWith(model: m, refs: refs, count: count);
    await _p.setString(_kModel, m);
    await _p.setStringList(_kRefs, refs);
    await _p.setInt(_kCount, count);
  }

  Future<void> setStyle(ArtStyle s) async {
    if (s == state.style) return;
    state = state.copyWith(style: s);
    await _p.setString(_kStyle, s.name);
  }

  Future<void> setRatio(ArtRatio r) async {
    if (r == state.ratio) return;
    state = state.copyWith(ratio: r);
    await _p.setString(_kRatio, r.name);
  }

  Future<void> setCount(int n) async {
    final v = n.clamp(1, state.spec.maxCount);
    if (v == state.count) return;
    state = state.copyWith(count: v);
    await _p.setInt(_kCount, v);
  }

  Future<void> setFormat(String f) async {
    if (!state.spec.formats.contains(f) || f == state.format) return;
    state = state.copyWith(format: f);
    await _p.setString(_kFormat, f);
  }

  Future<void> setResolution(String r) async {
    if (!state.spec.resolutions.contains(r) || r == state.resolution) return;
    state = state.copyWith(resolution: r);
    await _p.setString(_kResolution, r);
  }

  Future<void> setQuality(String q) async {
    if (!state.spec.qualities.contains(q) || q == state.quality) return;
    state = state.copyWith(quality: q);
    await _p.setString(_kQuality, q);
  }

  Future<void> setTransparent(bool v) async {
    if (v == state.transparent) return;
    state = state.copyWith(transparent: v);
    await _p.setBool(_kTransparent, v);
  }

  Future<void> setGif({int? frames, int? ms}) async {
    final f = (frames ?? state.gifFrames).clamp(2, 64);
    final d = (ms ?? state.gifFrameMs).clamp(20, 2000);
    if (f == state.gifFrames && d == state.gifFrameMs) return;
    state = state.copyWith(gifFrames: f, gifFrameMs: d);
    await _p.setInt(_kGifFrames, f);
    await _p.setInt(_kGifFrameMs, d);
  }

  /// 加参考图。超出这个模型上限的部分直接丢掉，并给出提示。
  Future<int> addRefs(Iterable<String> paths) async {
    final spec = state.spec;
    if (!spec.supportsRefs) return 0;
    final free = spec.maxRefs - state.refs.length;
    if (free <= 0) return 0;
    final adding = <String>[];
    for (final p in paths) {
      final s = p.trim();
      if (s.isEmpty || state.refs.contains(s) || adding.contains(s)) continue;
      adding.add(s);
      if (adding.length >= free) break;
    }
    if (adding.isEmpty) return 0;
    final refs = [...state.refs, ...adding];
    state = state.copyWith(refs: refs);
    await _p.setStringList(_kRefs, refs);
    return adding.length;
  }

  Future<void> removeRef(String path) async {
    final refs = state.refs.where((r) => r != path).toList();
    if (refs.length == state.refs.length) return;
    state = state.copyWith(refs: refs);
    await _p.setStringList(_kRefs, refs);
    try {
      if (!path.startsWith('http')) await File(path).delete();
    } catch (_) {
      // 文件可能已经被系统清掉
    }
  }

  /// 画一张。成功后会落到本地并插到历史最前面。
  Future<void> generate({required String text}) async {
    if (state.busy) return;
    final prompt = text.trim();
    if (prompt.isEmpty) {
      state = state.copyWith(error: '先写一句想画什么', hint: '比如：雨后的青石板巷子，一盏暖黄灯笼', clearStarted: true);
      return;
    }
    final ep = endpoint;
    if (ep.key.isEmpty) {
      _fail(
        const ImageError(
          '还没有可用的钥匙',
          fixHint: '登录站点账户后就能画图，已经登录的话可以到账户里刷新资料',
        ),
      );
      return;
    }
    state = state.copyWith(busy: true, startedAt: DateTime.now(), clearError: true, clearHint: true);
    final s = state;
    final images = await _refValues(s.refs);
    GenRequest request() => GenRequest(
      prompt: imagePromptFor(prompt, s.style),
      model: s.model,
      ratio: s.ratio,
      count: s.count,
      format: s.format,
      resolution: s.resolution,
      quality: s.quality,
      transparent: s.transparent,
      gifFrames: s.gifFrames,
      gifFrameMs: s.gifFrameMs,
      images: images,
    );
    final req = request();
    _progress = (0, s.spec.supportsBatch ? s.count.clamp(1, s.spec.maxCount) : 1);
    try {
      await _paint(ep: ep, req: req, stateAtStart: s, prompt: prompt);
    } on ImageError catch (e) {
      // 额度类 403：先修一次令牌再重试一次（和对话页同一套自救）。
      if (e.quota && (ref.read(authProvider)?.hasCredential ?? false)) {
        final fixed = await ref.read(authProvider.notifier).repairApiKeyAfter403();
        if (fixed != null && fixed.isNotEmpty) {
          try {
            await _paint(ep: endpoint, req: req, stateAtStart: s, prompt: prompt);
            return;
          } on ImageError catch (e2) {
            _fail(e2);
            return;
          }
        }
      }
      _fail(e);
    } catch (_) {
      _fail(const ImageError('这次没画成', fixHint: '再试一次；一直这样就换个模型'));
    }
  }

  /// 本批进度 (已完成, 总数)，界面用它在按钮上显示「3/10」。
  (int, int) _progress = (0, 1);
  (int, int) get progress => _progress;

  /// 本地参考图读出来做 data URI；网址原样带过去。
  Future<List<String>> _refValues(List<String> refs) async {
    final out = <String>[];
    for (final r in refs) {
      if (r.startsWith('http') || r.startsWith('data:')) {
        out.add(r);
        continue;
      }
      try {
        final bytes = await File(r).readAsBytes();
        final mime = r.toLowerCase().endsWith('.png') ? 'image/png' : 'image/jpeg';
        out.add('data:$mime;base64,${base64Encode(bytes)}');
      } catch (_) {
        // 读不到的参考图直接跳过，不因为一张图毁掉整次生成
      }
    }
    return out;
  }

  /// 用同一段描述和参考图再画一张。
  Future<void> again(GenImage item) async {
    if (state.busy) return;
    if (state.model != item.model) await setModel(item.model);
    state = state.copyWith(
      style: item.style,
      ratio: item.ratio,
      count: item.count.clamp(1, state.spec.maxCount),
      format: item.format,
      resolution: item.resolution,
      quality: item.quality,
      transparent: item.transparent,
      gifFrames: item.gifFrames ?? state.gifFrames,
      gifFrameMs: item.gifFrameMs ?? state.gifFrameMs,
      refs: item.refs.take(state.spec.maxRefs).toList(),
    );
    await _p.setString(_kStyle, item.style.name);
    await _p.setString(_kRatio, item.ratio.name);
    await _p.setStringList(_kRefs, state.refs);
    await generate(text: item.prompt);
  }

  Future<void> remove(GenImage item) async {
    final list = state.history.where((e) => e.id != item.id).toList();
    state = state.copyWith(history: list);
    await _write(list);
    try {
      await File(item.path).delete();
    } catch (_) {
      // 文件可能已经被系统清掉了
    }
  }

  Future<void> clearHistory() async {
    final old = state.history;
    state = state.copyWith(history: const [], clearError: true, clearHint: true);
    await _p.remove(_kHistory);
    for (final e in old) {
      try {
        await File(e.path).delete();
      } catch (_) {
        // 同上：删不掉就让它留在磁盘上
      }
    }
  }

  Future<void> _paint({
    required ({String base, String key}) ep,
    required GenRequest req,
    required ImageStudioState stateAtStart,
    required String prompt,
  }) async {
    final batch = _newId();
    final total = req.spec.supportsBatch ? req.count.clamp(1, req.spec.maxCount) : 1;
    var done = 0;
    await ImageApi(base: ep.base, key: ep.key).createBatch(
      req,
      onEach: (bytes, index) async {
        await _save(
          req: req,
          stateAtStart: stateAtStart,
          prompt: prompt,
          batch: batch,
          bytes: bytes,
          index: index,
          total: total,
        );
        done += 1;
        _progress = (done, total);
        // 每出一张就推一次状态，界面不用等整批结束才看到图
        state = state.copyWith();
      },
    );
  }

  Future<void> _save({
    required GenRequest req,
    required ImageStudioState stateAtStart,
    required String prompt,
    required String batch,
    required ImageBytes bytes,
    required int index,
    required int total,
  }) async {
    // 图片落在应用私有目录下（和 chats 同一层），不属于用户可见相册
    final base = await getApplicationSupportDirectory();
    final root = base.path;
    final dir = Directory('$root${Platform.pathSeparator}images${Platform.pathSeparator}gen');
    await dir.create(recursive: true);
    final id = _newId();
    final f = File('${dir.path}${Platform.pathSeparator}$id.${bytes.ext}');
    await f.writeAsBytes(bytes.bytes, flush: true);

    final item = GenImage(
      id: id,
      prompt: prompt,
      model: req.model,
      path: f.path,
      at: DateTime.now(),
      style: stateAtStart.style,
      ratio: req.ratio,
      refs: stateAtStart.refs,
      batch: batch,
      count: total,
      format: req.format,
      resolution: req.resolution,
      quality: req.quality,
      transparent: req.transparent,
      gifFrames: req.gifFrames,
      gifFrameMs: req.gifFrameMs,
    );
    final all = [item, ...state.history];
    final kept = all.length > maxKeep ? all.sublist(0, maxKeep) : all;
    final dropped = all.length > maxKeep ? all.sublist(maxKeep) : const <GenImage>[];

    final last = index + 1 >= total;
    state = state.copyWith(
      busy: !last,
      clearStarted: last,
      history: kept,
      clearError: true,
      clearHint: true,
    );
    await _write(kept);
    for (final d in dropped) {
      try {
        await File(d.path).delete();
      } catch (_) {
        // 同上
      }
    }
  }

  Future<void> _write(List<GenImage> list) =>
      _p.setString(_kHistory, jsonEncode([for (final e in list) e.toJson()]));

  void _fail(ImageError e) {
    state = state.copyWith(
      busy: false,
      clearStarted: true,
      error: e.message,
      hint: e.fixHint,
    );
  }
}

/// 站点 / 钥匙能用的图片模型；拉不到就返回空表（界面只显示常用预设）。
final imageModelListProvider = FutureProvider<List<String>>((ref) async {
  final site = ref.watch(endpointProvider.select((ep) => ep.siteBase));
  final key = ref.watch(authTokenProvider);
  if (key == null || key.isEmpty) return const [];
  final all = await ImageApi(base: '$site/v1', key: key).listModels();
  final seen = <String>{};
  final out = [
    for (final m in all)
      if (isImageModelName(m) && seen.add(m)) m,
  ];
  out.sort();
  return out;
});

final imageStudioProvider = NotifierProvider<ImageStudioNotifier, ImageStudioState>(ImageStudioNotifier.new);

String _newId() => DateTime.now().microsecondsSinceEpoch.toRadixString(36);
