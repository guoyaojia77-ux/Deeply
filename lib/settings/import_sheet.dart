import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import '../core/sheet.dart';
import '../core/tokens.dart';
import '../core/widgets.dart';
import '../data/chat_store.dart';
import '../data/import/deepseek_export.dart';
import '../data/import/zip_remote.dart';

/// 从 DeepSeek 搬家：粘贴官方导出的下载链接，或选下载好的压缩包。
/// 链接只读开头的对话部分和末尾的目录，几百 MB 的图片默认不下载。
Future<void> showDsImport(BuildContext context) =>
    showAppSheet(context, (ctx, scroll) => DsImport(scroll: scroll), size: .92);

enum _Step { input, reading, ready, importing, done }

class DsImport extends ConsumerStatefulWidget {
  const DsImport({super.key, this.scroll, this.heading, this.onDone, this.onImporting});
  final ScrollController? scroll;
  final Widget? heading;
  final VoidCallback? onDone;
  final ValueChanged<bool>? onImporting;

  @override
  ConsumerState<DsImport> createState() => _DsImportState();
}

class _DsImportState extends ConsumerState<DsImport> {
  final _link = TextEditingController();
  _Step _step = _Step.input;
  RangeSource? _src;
  String? _tempFile; // 选文件时 file_picker 复制到缓存的那份，用完删掉
  DeepSeekExport? _ex;
  String? _error;
  bool _withImages = false;
  double _p = 0;
  int _imported = 0;

  Set<String> get _existing => {for (final c in ref.read(chatsProvider)) c.id};
  int get _newCount => _ex!.sessions.where((e) => !_existing.contains(DeepSeekExport.chatId(e.name))).length;

  @override
  void dispose() {
    _link.dispose();
    _cleanup();
    super.dispose();
  }

  void _cleanup() {
    _src?.close();
    _src = null;
    final f = _tempFile;
    if (f != null && f.contains('/cache/')) File(f).delete().catchError((_) => File(f));
    _tempFile = null;
  }

  Future<void> _paste() async {
    final d = await Clipboard.getData(Clipboard.kTextPlain);
    final s = d?.text?.trim() ?? '';
    if (s.isEmpty) {
      if (mounted) showToast(context, '剪贴板里没有内容');
      return;
    }
    _link.text = s;
    _open();
  }

  Future<void> _open({String? file}) async {
    FocusScope.of(context).unfocus();
    final text = _link.text.trim();
    final m = RegExp(r'https?://\S+').firstMatch(text);
    if (file == null && m == null) {
      setState(() => _error = '没认出链接。要以 https:// 开头的那一整串');
      return;
    }
    _cleanup();
    setState(() {
      _step = _Step.reading;
      _error = null;
    });
    try {
      _tempFile = file;
      _src = file != null ? FileRange(File(file)) : HttpRange(Uri.parse(m!.group(0)!));
      final ex = await DeepSeekExport.open(_src!);
      if (!mounted) return;
      setState(() {
        _ex = ex;
        _step = _Step.ready;
      });
    } catch (e) {
      _cleanup();
      if (!mounted) return;
      setState(() {
        _step = _Step.input;
        _error = e is ImportError ? e.message : '读不出来：这可能不是 DeepSeek 导出的压缩包';
      });
    }
  }

  Future<void> _pickFile() async {
    final files = await FilePicker.pickFiles();
    if (files.isEmpty || !mounted) return;
    final path = files.first.path;
    if (path == null) {
      showToast(context, '读不到这个文件，换个位置再试');
      return;
    }
    _open(file: path);
  }

  Future<void> _run() async {
    widget.onImporting?.call(true);
    setState(() {
      _step = _Step.importing;
      _p = 0;
    });
    try {
      final dir = _withImages ? '${(await getApplicationSupportDirectory()).path}/images' : null;
      final chats = await _ex!.run(
        skip: _existing,
        imageDir: dir,
        onProgress: (p) {
          if (mounted) setState(() => _p = p);
        },
      );
      ref.read(chatsProvider.notifier).addAll(chats);
      _cleanup();
      if (!mounted) return;
      HapticFeedback.mediumImpact();
      setState(() {
        _imported = chats.length;
        _step = _Step.done;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _step = _Step.ready;
        _error = e is ImportError ? e.message : '导入中断了，再试一次';
      });
    } finally {
      if (mounted) widget.onImporting?.call(false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final busy = _step == _Step.reading || _step == _Step.importing;

    Widget step(String n, String text) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 22,
            height: 22,
            alignment: Alignment.center,
            decoration: BoxDecoration(color: t.fill2, shape: BoxShape.circle),
            child: Text(
              n,
              style: TextStyle(fontSize: Tok.captionSize, color: t.label2, fontWeight: FontWeight.w500),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: TextStyle(fontSize: Tok.actionSize, color: t.label, height: 1.45),
            ),
          ),
        ],
      ),
    );

    final body = switch (_step) {
      _Step.input || _Step.reading => [
        SheetSection(
          title: '先在 DeepSeek 里导出',
          children: [
            step('1', '打开 DeepSeek 官网或 App，进「设置」，找到导出数据 / 导出对话记录'),
            step('2', '等它准备好，复制下载链接；或者直接把压缩包下载到手机'),
            step('3', '回到这里粘贴链接，或者选下载好的文件'),
          ],
        ),
        SheetSection(
          title: '下载链接',
          foot: '链接一般几天后会过期，过期了重新导出一次就行。只读对话文字，图片默认不下载。',
          children: [
            TextField(
              controller: _link,
              minLines: 2,
              maxLines: 4,
              enabled: !busy,
              keyboardType: TextInputType.url,
              autocorrect: false,
              enableSuggestions: false,
              style: TextStyle(fontSize: Tok.captionSize, color: t.label, height: 1.45),
              decoration: fieldDeco(context, 'https://…zip?…'),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                SecondaryButton(label: '粘贴', icon: Icons.content_paste_rounded, onTap: busy ? null : _paste),
                const SizedBox(width: 10),
                PrimaryButton(label: '读取', onTap: busy ? null : _open),
                const Spacer(),
                if (busy) const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.2)),
              ],
            ),
          ],
        ),
        SheetSection(
          title: '已经下载好了',
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '选手机里的 deepseek_data 压缩包',
                    style: TextStyle(fontSize: Tok.actionSize, color: t.label),
                  ),
                ),
                SecondaryButton(label: '选文件', icon: Icons.folder_open_outlined, onTap: busy ? null : _pickFile),
              ],
            ),
          ],
        ),
      ],
      _Step.ready => [
        SheetSection(
          title: '找到了',
          children: [
            Text(
              '${_ex!.sessions.length} 段对话',
              style: TextStyle(fontSize: Tok.groupSize, fontWeight: FontWeight.w600, color: t.label),
            ),
            const SizedBox(height: 4),
            Text(
              _newCount == _ex!.sessions.length
                  ? '导进来都是「问问」对话，可以接着聊。'
                  : '其中 ${_ex!.sessions.length - _newCount} 段以前导入过，会跳过；新的 $_newCount 段。',
              style: TextStyle(fontSize: Tok.actionSize, color: t.label2, height: 1.5),
            ),
          ],
        ),
        if (_ex!.images.isNotEmpty)
          SheetSection(
            foot: '不带图片的话，发过图的地方会写「〔图片 ×N〕」。',
            children: [
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '连图片一起导入',
                          style: TextStyle(fontSize: Tok.bodySize, color: t.label),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${_ex!.images.length} 张，约 ${_mb(_ex!.imageBytes)}，要多等一会儿，也占手机空间',
                          style: TextStyle(fontSize: Tok.captionSize, color: t.label2),
                        ),
                      ],
                    ),
                  ),
                  AppSwitch(value: _withImages, onChanged: (v) => setState(() => _withImages = v)),
                ],
              ),
            ],
          ),
      ],
      _Step.importing => [
        SheetSection(
          title: '正在导入',
          children: [
            Text(
              '${(_p * 100).floor()}%',
              style: TextStyle(fontSize: Tok.titleSize, fontWeight: FontWeight.w600, color: t.label),
            ),
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(Tok.chipRadius),
              child: LinearProgressIndicator(value: _p, minHeight: 6, backgroundColor: t.fill2, color: t.accent),
            ),
            const SizedBox(height: 10),
            Text(
              _withImages ? '图片比较大，保持亮屏、别切走' : '马上就好',
              style: TextStyle(fontSize: Tok.captionSize, color: t.label2),
            ),
          ],
        ),
      ],
      _Step.done => [
        SheetSection(
          children: [
            Icon(Icons.check_circle_outline_rounded, size: 40, color: t.accent),
            const SizedBox(height: 10),
            Text(
              _imported == 0 ? '没有新的对话' : '搬过来了 $_imported 段对话',
              style: TextStyle(fontSize: Tok.groupSize, fontWeight: FontWeight.w600, color: t.label),
            ),
            const SizedBox(height: 4),
            Text(
              '都在左侧对话列表里，按原来的时间排好了。',
              style: TextStyle(fontSize: Tok.actionSize, color: t.label2, height: 1.5),
            ),
          ],
        ),
      ],
    };

    return PopScope(
      canPop: _step != _Step.importing,
      child: Column(
        children: [
          if (widget.heading == null) const SheetHeader(title: '从 DeepSeek 搬家'),
          Expanded(
            child: ListView(
              controller: widget.scroll,
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
              children: [
                ?widget.heading,
                ...body,
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
                    child: Text(
                      _error!,
                      style: TextStyle(fontSize: Tok.actionSize, color: t.seal, height: 1.5),
                    ),
                  ),
              ],
            ),
          ),
          if (_step == _Step.ready || _step == _Step.done)
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
                child: SizedBox(
                  width: double.infinity,
                  child: PrimaryButton(
                    label: _step == _Step.done ? '好' : (_newCount == 0 ? '都导入过了' : '导入 $_newCount 段对话'),
                    onTap: _step == _Step.done
                        ? (widget.onDone ?? () => Navigator.pop(context))
                        : (_newCount == 0 ? null : _run),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

String _mb(int b) => b >= 1 << 30 ? '${(b / (1 << 30)).toStringAsFixed(1)} GB' : '${(b / (1 << 20)).round()} MB';
