import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import '../auth/auth_store.dart';
import '../auth/entry_screen.dart';
import '../auth/login_screen.dart';
import '../core/sheet.dart';
import '../settings/entry_rows.dart';
import '../core/tokens.dart';
import '../core/widgets.dart';
import '../kernel/slots.dart';
import '../settings/settings_sheet.dart';
import 'image_models.dart';
import 'image_store.dart';

Future<void> openImageStudio(BuildContext context, {String? model, bool closeCurrent = false}) async {
  final nav = Navigator.of(context);
  if (closeCurrent) nav.pop();
  await nav.push<void>(MaterialPageRoute(fullscreenDialog: true, builder: (_) => ImageStudioScreen(model: model)));
}

/// 生图工作台：上面写描述、选风格和画幅，下面出图、存历史。
class ImageStudioScreen extends ConsumerStatefulWidget {
  const ImageStudioScreen({super.key, this.model});

  final String? model;

  @override
  ConsumerState<ImageStudioScreen> createState() => _ImageStudioScreenState();
}

class _ImageStudioScreenState extends ConsumerState<ImageStudioScreen> {
  late final ImageStudioNotifier _studio;
  late final TextEditingController _prompt;
  final _refUrl = TextEditingController();
  Timer? _tick;
  Timer? _draftTimer;
  final _scroll = ScrollController();
  final _pendingDeletes = <String>{};
  bool _more = false;

  @override
  void initState() {
    super.initState();
    // 先把 notifier 拿在手里：dispose() 里不能再碰 ref（Riverpod 会判为已卸载）。
    _studio = ref.read(imageStudioProvider.notifier);
    _prompt = TextEditingController(text: _studio.draft);
    final model = widget.model;
    if (model != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && ref.read(authProvider) != null) _studio.setModel(model);
      });
    }
    _prompt.addListener(_onPromptChanged);
    // 生成时只为了刷新「已等几秒」，其他时候空转不做任何事。
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && ref.read(imageStudioProvider).busy) setState(() {});
    });
  }

  /// 边打字边落盘太频繁，停手 400ms 再存；光标移动也会触发这里，一起收进去。
  void _onPromptChanged() {
    _studio.clearError();
    _draftTimer?.cancel();
    _draftTimer = Timer(const Duration(milliseconds: 400), () {
      _studio.saveDraft(_prompt.text);
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    _draftTimer?.cancel();
    // 还没到 400ms 就退出了：最后一次输入别丢
    _studio.saveDraft(_prompt.text);
    _prompt.removeListener(_onPromptChanged);
    _prompt.dispose();
    _refUrl.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _generate() {
    FocusScope.of(context).unfocus();
    _studio.generate(text: _prompt.text);
  }

  void _useExample(String text) {
    _prompt.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }

  /// 本地参考图复制到应用目录，避免相册里的原图被挪走后失效。
  Future<void> _pickRefs() async {
    final s = ref.read(imageStudioProvider);
    final free = s.spec.maxRefs - s.refs.length;
    if (!s.spec.supportsRefs) return;
    if (free <= 0) {
      showToast(context, '最多 ${s.spec.maxRefs} 张参考图');
      return;
    }
    try {
      final picked = await ImagePicker().pickMultiImage(maxWidth: 1280, maxHeight: 1280, imageQuality: 82, limit: free);
      if (picked.isEmpty || !mounted) return;
      final base = await getApplicationSupportDirectory();
      final dir = Directory('${base.path}${Platform.pathSeparator}images${Platform.pathSeparator}refs');
      await dir.create(recursive: true);
      final paths = <String>[];
      for (final x in picked) {
        final dest = File(
          '${dir.path}${Platform.pathSeparator}${DateTime.now().microsecondsSinceEpoch}_${paths.length}.jpg',
        );
        await File(x.path).copy(dest.path);
        paths.add(dest.path);
      }
      final added = await _studio.addRefs(paths);
      if (mounted && added < picked.length) {
        showToast(context, '只加了 $added 张，最多 ${s.spec.maxRefs} 张');
      }
    } catch (_) {
      if (mounted) showToast(context, '打不开相册');
    }
  }

  Future<void> _addRefUrl() async {
    final u = _refUrl.text.trim();
    if (!u.startsWith('https://')) {
      showToast(context, '请粘贴 https:// 开头的图片地址');
      return;
    }
    final added = await _studio.addRefs([u]);
    if (!mounted) return;
    if (added > 0) {
      _refUrl.clear();
      FocusScope.of(context).unfocus();
      showToast(context, '已加参考图');
    } else {
      showToast(context, '已经有了，或超过上限');
    }
  }

  void _openViewer(GenImage item) => Navigator.of(context).push(
    MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => _ImageViewer(item: item, onAgain: () => _again(item), onDelete: () => _deleteHistory([item])),
    ),
  );

  /// 再画一张：先把输入框同步回这张的描述，画的时候给一句提示。
  void _again(GenImage item) {
    if (ref.read(imageStudioProvider).busy) {
      showToast(context, '正在画，等这张出来');
      return;
    }
    _prompt.value = TextEditingValue(
      text: item.prompt,
      selection: TextSelection.collapsed(offset: item.prompt.length),
    );
    ref.read(imageStudioProvider.notifier).again(item);
  }

  Future<void> _pickModel() async {
    final current = ref.read(imageStudioProvider).model;
    final id = await showAppSheet<String>(
      context,
      (context, scroll) => ListView(
        controller: scroll,
        padding: const EdgeInsets.symmetric(horizontal: Tok.pageInset),
        children: [
          const SheetHeader(title: '画图模型', horizontalPadding: 0),
          SheetSection(
            padding: 0,
            foot: '按张计费，实际扣款以站点账单为准。',
            children: [
              for (final spec in kImageModelSpecs)
                SheetListRow(
                  icon: Icons.memory_rounded,
                  title: spec.id,
                  subtitle: '${spec.hint} · ${spec.priceText()}',
                  selected: spec.id == current,
                  selectionPill: true,
                  chevron: false,
                  onTap: () => Navigator.pop(context, spec.id),
                ),
            ],
          ),
        ],
      ),
      size: .64,
    );
    if (id == null || id.isEmpty || !mounted) return;
    await _studio.setModel(id);
  }

  Future<T?> _pick<T>(String title, IconData icon, Iterable<T> values, T current, String Function(T) label) =>
      showAppSheet<T>(
        context,
        (context, scroll) => ListView(
          controller: scroll,
          padding: const EdgeInsets.symmetric(horizontal: Tok.pageInset),
          children: [
            SheetHeader(title: title, horizontalPadding: 0),
            SheetSection(
              padding: 0,
              children: [
                for (final value in values)
                  SheetListRow(
                    icon: icon,
                    title: label(value),
                    selected: value == current,
                    selectionPill: true,
                    chevron: false,
                    onTap: () => Navigator.pop(context, value),
                  ),
              ],
            ),
          ],
        ),
        size: .56,
      );

  void _deleteHistory(List<GenImage> items, {bool clear = false}) {
    final container = ProviderScope.containerOf(context, listen: false);
    final ids = items.map((item) => item.id).toSet();
    void reveal() {
      _pendingDeletes.removeAll(ids);
      if (mounted) setState(() {});
    }

    setState(() => _pendingDeletes.addAll(ids));
    showToast(
      context,
      clear ? '已清空画图记录' : '已删除图片',
      action: '撤销',
      onAction: reveal,
      onExpire: () async {
        try {
          final history = container.read(imageStudioProvider).history;
          if (clear && history.every((item) => ids.contains(item.id))) {
            await _studio.clearHistory();
          } else {
            for (final item in history.where((item) => ids.contains(item.id))) {
              await _studio.remove(item);
            }
          }
        } finally {
          reveal();
        }
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final s = ref.watch(imageStudioProvider);
    final session = ref.watch(authProvider);
    final ready = session?.apiKey.isNotEmpty ?? false;
    final history = s.history.where((item) => !_pendingDeletes.contains(item.id)).toList();

    if (session == null) {
      return AccountWelcome(
        title: '画图工作台',
        subtitle: '登录站点账户后就能画图',
        showBack: Navigator.canPop(context),
        primary: PrimaryPill(
          label: '去登录',
          onTap: () =>
              Navigator.of(context)
                  .push(MaterialPageRoute(fullscreenDialog: true, builder: (_) => const LoginScreen())),
        ),
      );
    }

    return Scaffold(
      backgroundColor: t.bg,
      floatingActionButtonLocation: FloatingActionButtonLocation.centerFloat,
      floatingActionButton: SizedBox(
        width: MediaQuery.sizeOf(context).width - 2 * Tok.pageInset,
        child: ListenableBuilder(
          listenable: _prompt,
          builder: (context, _) => PrimaryPill(
            label: s.busy ? _batchLabel(s) : '生成',
            busy: s.busy,
            onTap: ready && _prompt.text.trim().isNotEmpty ? _generate : null,
          ),
        ),
      ),
      body: SafeArea(
        child: Column(
          children: [
            if (Navigator.canPop(context))
              Align(
                alignment: Alignment.centerLeft,
                child: SecondaryButton(
                  label: '返回',
                  icon: Icons.arrow_back_rounded,
                  neutral: true,
                  onTap: () => Navigator.pop(context),
                ),
              ),
            Expanded(
              child: ListView(
                controller: _scroll,
                keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                padding: const EdgeInsets.fromLTRB(Tok.pageInset, 8, Tok.pageInset, 84),
                children: [
                  const SheetHeader(title: '画图工作台', showHandle: false, horizontalPadding: 0),
                  _promptCard(t, s),
                  if (!ready) Text('账户暂时无法画图，可以到账户里刷新资料。', style: t.rowSubtitleStyle),
                  if (s.error != null) _errorNote(t, s),
                  if (history.isEmpty && ready && !s.busy && s.error == null) _emptyHint(t),
                  if (history.isNotEmpty) ...[
                    Row(
                      children: [
                        Expanded(child: Text('画图记录', style: t.sectionLabelStyle)),
                        if (s.history.length > 1 && _pendingDeletes.isEmpty)
                          ArmButton(
                            label: '清空记录',
                            armedLabel: '再点一次清空',
                            onConfirm: () => _deleteHistory(history, clear: true),
                          ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    _historyGrid(t, history),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _promptCard(Tok t, ImageStudioState s) => SheetSection(
    padding: 0,
    foot: '${s.spec.priceText()} · 图片存这台手机，最多 ${ImageStudioNotifier.maxKeep} 张。',
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(Tok.rowInset, Tok.rowInset, Tok.rowInset, 0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text('描述画面', style: t.fieldStyle.copyWith(fontWeight: FontWeight.w500)),
                ),
                ListenableBuilder(
                  listenable: _prompt,
                  builder: (context, _) => Text('${_prompt.text.length}/800', style: t.sectionLabelStyle),
                ),
              ],
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _prompt,
              minLines: 3,
              maxLines: 7,
              maxLength: 800,
              buildCounter: (_, {required currentLength, required isFocused, maxLength}) => null,
              textInputAction: TextInputAction.newline,
              keyboardType: TextInputType.multiline,
              style: t.fieldStyle.copyWith(height: 1.5),
              decoration: fieldDeco(context, '比如：雨后的青石板巷子，一盏暖黄的灯笼'),
            ),
          ],
        ),
      ),
      SheetListRow(
        icon: Icons.aspect_ratio_rounded,
        title: '尺寸',
        value: s.ratio.label,
        onTap: () async {
          final ratio = await _pick('尺寸', Icons.aspect_ratio_rounded, s.spec.ratios, s.ratio, (value) => value.label);
          if (ratio != null && mounted) _studio.setRatio(ratio);
        },
      ),
      SheetListRow(
        icon: Icons.layers_outlined,
        title: '张数',
        value: '${s.count} 张',
        onTap: !s.spec.supportsBatch
            ? null
            : () async {
                final count = await _pick(
                  '张数',
                  Icons.layers_outlined,
                  Iterable<int>.generate(s.spec.maxCount, (index) => index + 1),
                  s.count,
                  (value) => '$value 张',
                );
                if (count != null && mounted) _studio.setCount(count);
              },
      ),
      SheetListRow(icon: Icons.memory_rounded, title: '模型', value: s.model, onTap: _pickModel),
      SheetListRow(
        icon: Icons.tune_rounded,
        title: '更多',
        trailing: Icon(
          _more ? Icons.expand_less_rounded : Icons.expand_more_rounded,
          size: Tok.rowIconSize,
          color: t.label3,
        ),
        onTap: () => setState(() => _more = !_more),
      ),
      if (_more)
        Padding(
          padding: const EdgeInsets.fromLTRB(Tok.rowInset, 0, Tok.rowInset, Tok.rowInset),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _label(t, '风格'),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final style in ArtStyle.values)
                    _chip(t, style.label, style == s.style, onTap: () => _studio.setStyle(style)),
                ],
              ),
              if (s.spec.supportsRefs) ...[const SizedBox(height: 12), _refSection(t, s)],
              _modelOptions(t, s),
            ],
          ),
        ),
    ],
  );

  Widget _refSection(Tok t, ImageStudioState s) {
    final spec = s.spec;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            _label(t, '参考图 · ${s.refs.length}/${spec.maxRefs}'),
            const Spacer(),
            SecondaryButton(neutral: true, label: '加图片', icon: Icons.add_photo_alternate_rounded, onTap: _pickRefs),
          ],
        ),
        const SizedBox(height: 8),
        if (s.refs.isNotEmpty) ...[
          Wrap(spacing: 8, runSpacing: 8, children: [for (final r in s.refs) _refThumb(t, r)]),
          const SizedBox(height: 8),
        ],
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _refUrl,
                style: t.fieldStyle,
                decoration: fieldDeco(context, '粘贴图片网址'),
                onSubmitted: (_) => _addRefUrl(),
              ),
            ),
            const SizedBox(width: 8),
            SecondaryButton(neutral: true, label: '加网址', onTap: _addRefUrl),
          ],
        ),
        if (spec.needsHttpsRefs) ...[
          const SizedBox(height: 6),
          Text('豆包只收 HTTPS 参考图；本地图片请换 gpt-image 或 gemini。', style: t.rowSubtitleStyle),
        ],
      ],
    );
  }

  Widget _refThumb(Tok t, String path) => Pressable(
    onTap: () => _studio.removeRef(path),
    child: Stack(
      children: [
        Container(
          width: 58,
          height: 58,
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(color: t.fill2, borderRadius: BorderRadius.circular(t.controlCorner)),
          child: path.startsWith('http')
              ? Image.network(
                  path,
                  fit: BoxFit.cover,
                  errorBuilder: (_, _, _) => Icon(Icons.image_outlined, color: t.label3),
                )
              : Image.file(
                  File(path),
                  fit: BoxFit.cover,
                  errorBuilder: (_, _, _) => Icon(Icons.image_outlined, color: t.label3),
                ),
        ),
        Positioned(
          right: 1,
          top: 1,
          child: Icon(Icons.cancel_rounded, size: Tok.smallIconSize, color: t.label),
        ),
      ],
    ),
  );

  Widget _modelOptions(Tok t, ImageStudioState s) {
    final spec = s.spec;
    final n = ref.read(imageStudioProvider.notifier);
    final w = <Widget>[];

    if (spec.supportsFormat) {
      w.add(const SizedBox(height: 14));
      w.add(_label(t, '输出格式'));
      w.add(const SizedBox(height: 8));
      w.add(
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [for (final f in spec.formats) _chip(t, f, f == s.format, onTap: () => n.setFormat(f))],
        ),
      );
      if (s.format == 'gif') {
        w.add(const SizedBox(height: 10));
        w.add(_label(t, 'GIF 帧数 · 2–64'));
        w.add(const SizedBox(height: 8));
        w.add(
          Wrap(
            spacing: 8,
            children: [
              for (final f in const [9, 16, 32, 64]) _chip(t, '$f', f == s.gifFrames, onTap: () => n.setGif(frames: f)),
            ],
          ),
        );
        w.add(const SizedBox(height: 10));
        w.add(_label(t, '每帧毫秒 · 20–2000'));
        w.add(const SizedBox(height: 8));
        w.add(
          Wrap(
            spacing: 8,
            children: [
              for (final d in const [100, 200, 500, 1000])
                _chip(t, '$d', d == s.gifFrameMs, onTap: () => n.setGif(ms: d)),
            ],
          ),
        );
      }
      w.add(
        SheetListRow(
          title: '透明背景',
          horizontalPadding: 0,
          trailing: AppSwitch(value: s.transparent, onChanged: n.setTransparent),
          onTap: () => n.setTransparent(!s.transparent),
        ),
      );
    }

    if (spec.supportsResolution) {
      w.add(const SizedBox(height: 14));
      w.add(_label(t, '分辨率 · 1k / 2k 同价'));
      w.add(const SizedBox(height: 8));
      w.add(
        Wrap(
          spacing: 8,
          children: [
            for (final r in spec.resolutions)
              _chip(t, r.toUpperCase(), r == s.resolution, onTap: () => n.setResolution(r)),
          ],
        ),
      );
      w.add(const SizedBox(height: 6));
      w.add(Text('按比例换算像素，不保证精确尺寸；比例可选 3:2 / 2:3 / 21:9 / 9:21。', style: t.rowSubtitleStyle));
    }

    if (spec.supportsQuality) {
      w.add(const SizedBox(height: 14));
      w.add(_label(t, '输出质量'));
      w.add(const SizedBox(height: 8));
      w.add(
        Wrap(
          spacing: 8,
          children: [for (final q in spec.qualities) _chip(t, q, q == s.quality, onTap: () => n.setQuality(q))],
        ),
      );
    }

    if (w.isEmpty) return const SizedBox.shrink();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: w);
  }

  Widget _errorNote(Tok t, ImageStudioState s) {
    final text = s.error ?? '';
    final needSetup = text.contains('钥匙') || text.contains('额度') || text.contains('余额') || text.contains('接口');
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(text, style: t.rowSubtitleStyle.copyWith(color: t.seal)),
          if (s.hint case final hint?) Text(hint, style: t.rowSubtitleStyle),
          if (needSetup) SecondaryButton(label: '去设置', neutral: true, onTap: () => showSettings(context)),
        ],
      ),
    );
  }

  Widget _emptyHint(Tok t) => SheetSection(
    title: '试试这些描述',
    padding: 0,
    children: [
      for (final example in _examples)
        SheetListRow(title: example, icon: Icons.auto_awesome_outlined, onTap: () => _useExample(example)),
    ],
  );

  Widget _historyGrid(Tok t, List<GenImage> history) => GridView.builder(
    shrinkWrap: true,
    padding: EdgeInsets.zero,
    physics: const NeverScrollableScrollPhysics(),
    gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
      crossAxisCount: 2,
      childAspectRatio: 1.6,
      mainAxisSpacing: 8,
      crossAxisSpacing: 8,
    ),
    itemCount: history.length,
    itemBuilder: (context, i) {
      final item = history[i];
      return Dismissible(
        key: ValueKey(item.id),
        direction: DismissDirection.endToStart,
        onDismissed: (_) => _deleteHistory([item]),
        background: DecoratedBox(
          decoration: BoxDecoration(
            color: t.seal.withValues(alpha: .12),
            borderRadius: BorderRadius.circular(t.controlCorner),
          ),
          child: Align(
            alignment: Alignment.centerRight,
            child: Padding(
              padding: const EdgeInsets.all(Tok.rowInset),
              child: Icon(Icons.delete_outline_rounded, size: Tok.rowIconSize, color: t.seal),
            ),
          ),
        ),
        child: Semantics(
          label: item.prompt,
          button: true,
          child: Pressable(
            onTap: () => _openViewer(item),
            onLongPress: () => _deleteHistory([item]),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(t.controlCorner),
              child: Image.file(
                File(item.path),
                width: double.infinity,
                height: double.infinity,
                fit: BoxFit.cover,
                cacheWidth: 360,
                errorBuilder: (_, _, _) => ColoredBox(
                  color: t.fill2,
                  child: Center(
                    child: Icon(Icons.broken_image_outlined, size: Tok.rowIconSize, color: t.label3),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    },
  );

  Widget _label(Tok t, String text) => Text(text, style: t.sectionLabelStyle);

  Widget _chip(Tok t, String label, bool selected, {required VoidCallback onTap}) => StyleBuilder(
    component: StyleComponent.chip,
    builder: (context, style) {
      final fg = style?.fg ?? (selected ? t.label : t.label2);
      return Semantics(
        button: true,
        selected: selected,
        child: Pressable(
          onTap: onTap,
          child: Container(
            padding: style?.padding ?? const EdgeInsets.symmetric(horizontal: Tok.chipInset, vertical: 8),
            decoration: BoxDecoration(
              color: style?.bg ?? (selected ? t.fill : null),
              borderRadius: style?.radius ?? BorderRadius.circular(Tok.chipRadius),
              border: style != null && style.hasBorder ? style.border : null,
              boxShadow: style != null && style.hasShadow ? style.shadow : null,
              image: style?.image,
            ),
            child: Text(label, style: t.rowValueStyle.copyWith(color: fg)),
          ),
        ),
      );
    },
  );

  /// 按钮上的进度：一张就看秒数，一批就看「已出 3/10」。
  String _batchLabel(ImageStudioState s) {
    final (done, total) = _studio.progress;
    if (total <= 1) return '正在画… ${_elapsedText(s)}';
    return '正在画 $done/$total… ${_elapsedText(s)}';
  }

  String _elapsedText(ImageStudioState s) {
    final start = s.startedAt;
    if (start == null) return '0 秒';
    final sec = DateTime.now().difference(start).inSeconds;
    if (sec < 60) return '$sec 秒';
    return '${sec ~/ 60} 分 ${(sec % 60).toString().padLeft(2, '0')} 秒';
  }
}

const _examples = <String>['雨后的青石板巷子，一盏暖黄的灯笼', '一只橘猫趴在窗台看雨，玻璃上有水珠', '深夜的便利店，一个人坐在窗边吃关东煮', '山顶的旧书店，云从门口飘进来'];

String _when(DateTime d) {
  final diff = DateTime.now().difference(d);
  if (diff.inMinutes < 1) return '刚刚';
  if (diff.inHours < 1) return '${diff.inMinutes} 分钟前';
  if (diff.inDays < 1) return '${diff.inHours} 小时前';
  if (diff.inDays < 7) return '${diff.inDays} 天前';
  return '${d.month} 月 ${d.day} 日';
}

class _ImageViewer extends StatelessWidget {
  const _ImageViewer({required this.item, required this.onAgain, required this.onDelete});

  final GenImage item;
  final VoidCallback onAgain, onDelete;

  /// 导出到用户选的位置（相册由系统文件选择器接管）。
  Future<void> _export(BuildContext context) async {
    try {
      final f = File(item.path);
      final bytes = await f.readAsBytes();
      final ext = item.path.split('.').last.toLowerCase();
      final safeExt = const {'jpg', 'jpeg', 'png', 'webp'}.contains(ext) ? ext : 'png';
      final d = DateTime.now();
      final name =
          'Deeply-${d.year}${d.month.toString().padLeft(2, '0')}${d.day.toString().padLeft(2, '0')}-${d.hour.toString().padLeft(2, '0')}${d.minute.toString().padLeft(2, '0')}.$safeExt';
      final path = await FilePicker.saveFile(
        fileName: name,
        bytes: bytes,
        mimeType: safeExt == 'jpg' || safeExt == 'jpeg' ? 'image/jpeg' : 'image/$safeExt',
      );
      if (!context.mounted) return;
      if (path != null) showToast(context, '已导出图片');
    } catch (e) {
      debugPrint('导出生图失败: $e');
      if (context.mounted) showToast(context, '导出失败，换个目录再试一次');
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    return Scaffold(
      backgroundColor: t.bg,
      body: SafeArea(
        child: Column(
          children: [
            Align(
              alignment: Alignment.centerLeft,
              child: SecondaryButton(
                label: '返回',
                icon: Icons.arrow_back_rounded,
                neutral: true,
                onTap: () => Navigator.pop(context),
              ),
            ),
            Expanded(
              child: InteractiveViewer(
                maxScale: 4,
                child: Center(
                  child: Image.file(
                    File(item.path),
                    fit: BoxFit.contain,
                    errorBuilder: (_, _, _) => Text('图片被移走了', style: t.rowSubtitleStyle),
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(Tok.pageInset),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(item.prompt, maxLines: 4, overflow: TextOverflow.ellipsis, style: t.fieldStyle),
                  const SizedBox(height: 4),
                  Text('${item.model} · ${item.ratio.label} · ${_when(item.at)}', style: t.rowSubtitleStyle),
                  Wrap(
                    spacing: 8,
                    children: [
                      SecondaryButton(
                        label: '复制提示词',
                        neutral: true,
                        onTap: () {
                          Clipboard.setData(ClipboardData(text: item.prompt));
                          showToast(context, '提示词已复制');
                        },
                      ),
                      SecondaryButton(label: '导出图片', neutral: true, onTap: () => _export(context)),
                      ArmButton(
                        label: '删除',
                        armedLabel: '再点一次删除',
                        onConfirm: () {
                          Navigator.pop(context);
                          onDelete();
                        },
                      ),
                    ],
                  ),
                  PrimaryPill(
                    label: '再画一张',
                    onTap: () {
                      Navigator.pop(context);
                      onAgain();
                    },
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
