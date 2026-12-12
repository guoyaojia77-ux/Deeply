import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/settings.dart';
import '../core/sheet.dart';
import '../core/tokens.dart';
import '../core/widgets.dart';
import '../settings/entry_rows.dart';
import 'app_update.dart';

bool _updateSheetOpen = false;

/// 进度条下面那行字：百分比，知道包多大时再带上「已下载 / 总共」。
String downloadProgressText(double progress, int? size) {
  final percent = '下载中 ${(progress * 100).floor()}%';
  if (size == null || size <= 0) return percent;
  String mb(num bytes) => (bytes / (1024 * 1024)).toStringAsFixed(1);
  return '$percent · ${mb(size * progress)} / ${mb(size)} MB';
}

Future<void> showUpdateSheet(BuildContext context, UpdateInfo info) async {
  if (_updateSheetOpen) return;
  _updateSheetOpen = true;
  try {
    await showAppSheet<void>(
      context,
      (ctx, scroll) => PopScope(
        canPop: !info.force,
        child: _UpdateSheet(info: info, scroll: scroll),
      ),
      size: .7,
      dismissible: !info.force,
    );
  } finally {
    _updateSheetOpen = false;
  }
}

class _UpdateSheet extends ConsumerStatefulWidget {
  const _UpdateSheet({required this.info, required this.scroll});

  final UpdateInfo info;
  final ScrollController scroll;

  @override
  ConsumerState<_UpdateSheet> createState() => _UpdateSheetState();
}

class _UpdateSheetState extends ConsumerState<_UpdateSheet> with WidgetsBindingObserver {
  bool _busy = false;
  bool _needsPermission = false;
  bool _waitingForPermission = false;
  bool _cancelling = false;
  double _progress = 0;
  String? _error;
  File? _apk;
  UpdateDownloadCancellation? _download;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _download?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed || !_waitingForPermission) return;
    setState(() => _waitingForPermission = false);
    unawaited(_continueUpdate());
  }

  Future<void> _grantPermission() async {
    setState(() {
      _error = null;
      _waitingForPermission = true;
    });
    try {
      await openInstallPermission();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _waitingForPermission = false;
        _error = '打不开安装权限设置，请重试';
      });
    }
  }

  Future<void> _continueUpdate() async {
    if (_busy || _waitingForPermission) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    var openingInstaller = false;
    try {
      final allowed = await canInstallApk();
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      setState(() => _needsPermission = !allowed);
      if (!allowed) return;

      var apk = _apk;
      if (apk == null || !await apk.exists()) {
        if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
        final download = UpdateDownloadCancellation();
        setState(() {
          _apk = null;
          _progress = 0;
          _download = download;
        });
        apk = await downloadUpdate(widget.info, (progress) {
          if (mounted && !_cancelling) setState(() => _progress = progress);
        }, cancellation: download);
        if (!mounted || _cancelling) return;
        setState(() {
          _download = null;
          _apk = apk;
        });
      }
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      openingInstaller = true;
      await installApk(apk.path);
    } on UpdateDownloadCancelled {
      // 取消后回到初始操作。
    } on UpdateDownloadException catch (error) {
      if (mounted && !_cancelling) setState(() => _error = error.message);
    } catch (_) {
      if (!mounted || _cancelling) return;
      setState(() {
        _error = openingInstaller ? '没能打开安装程序，请重试' : '没能开始更新，请重试';
      });
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _cancelling = false;
          _download = null;
        });
      }
    }
  }

  void _cancelDownload() {
    setState(() => _cancelling = true);
    _download?.cancel();
  }

  void _later() {
    unawaited(snoozeUpdate(ref.read(prefsProvider), widget.info).catchError((_) {}));
    Navigator.pop(context);
  }

  String get _actionLabel {
    if (_error != null) return '重试';
    if (_needsPermission) return '去允许';
    if (_apk != null) return '下载好了 · 安装';
    return '立即更新';
  }

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final info = widget.info;
    final size = info.size;
    final sizeLabel = size == null ? '' : '约 ${(size / (1024 * 1024)).ceil()} MB · ';
    final downloading = _download != null;
    final notes = info.notes;
    final error = _error;
    return Column(
      children: [
        Expanded(
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height / 2),
              child: ListView(
                controller: widget.scroll,
                padding: const EdgeInsets.symmetric(horizontal: Tok.pageInset),
                children: [
                  SheetHeader(
                    title: '有新版本 ${info.versionName}',
                    showHandle: !info.force,
                    horizontalPadding: 0,
                  ),
                  Text('$sizeLabel覆盖安装，数据不会丢', style: t.rowSubtitleStyle),
                  if (info.force) ...[
                    const SizedBox(height: 6),
                    Text('这次更新修了重要问题，更新后才能继续用', style: t.rowSubtitleStyle),
                  ],
                  if (notes != null && notes.isNotEmpty) ...[
                    const SizedBox(height: 16),
                    Text('更新内容', style: t.rowSubtitleStyle.copyWith(color: t.label2)),
                    const SizedBox(height: 6),
                    Text(notes, style: t.rowTitleStyle.copyWith(height: 1.6)),
                  ],
                ],
              ),
            ),
          ),
        ),
        SafeArea(
          top: false,
          minimum: const EdgeInsets.fromLTRB(Tok.pageInset, 8, Tok.pageInset, 16),
          child: Column(
            children: [
              if (_needsPermission) Text('需要允许 Deeply 安装应用，打开后返回这里', style: t.rowSubtitleStyle),
              if (error != null) Text(error, style: t.rowSubtitleStyle.copyWith(color: t.seal)),
              if (downloading) ...[
                const SizedBox(height: 8),
                LinearProgressIndicator(
                  value: _progress == 0 ? null : _progress,
                  color: t.accent,
                  backgroundColor: t.fill2,
                ),
                const SizedBox(height: 8),
                Text(_cancelling ? '正在取消…' : downloadProgressText(_progress, size), style: t.rowSubtitleStyle),
                SecondaryButton(label: '取消', neutral: true, onTap: _cancelling ? null : _cancelDownload),
              ] else ...[
                if (!info.force && !_busy && !_waitingForPermission)
                  SecondaryButton(label: '以后再说', neutral: true, onTap: _later),
                PrimaryPill(
                  label: _actionLabel,
                  busy: _busy || _waitingForPermission,
                  onTap: _needsPermission ? _grantPermission : _continueUpdate,
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}
