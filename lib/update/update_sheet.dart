import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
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

/// 后台下载时进度条下面那行字：暂停 / 校验中会说原因。
String backgroundProgressText(BackgroundDownload d) => switch (d.state) {
  'pending' => '排队中，马上开始…',
  'paused' => '暂停了：${d.reason ?? '系统暂停了下载'}',
  'verifying' => '下载完了，正在核对安装包…',
  _ => downloadProgressText(d.progress ?? 0, d.total),
};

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

  /// App 内下载（系统下载服务用不了时的退路）。
  UpdateDownloadCancellation? _download;

  /// 系统下载服务里这一版的状态；关掉弹窗下载也不停，重新打开弹窗会接上。
  BackgroundDownload? _bg;
  Timer? _poll;

  bool get _bgActive => _bg?.active == true;
  bool get _bgReady => _bg?.state == 'verified';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_attach());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _poll?.cancel();
    _download?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    if (_waitingForPermission) {
      setState(() => _waitingForPermission = false);
      unawaited(_continueUpdate());
    } else if (_bgActive) {
      unawaited(_refresh());
    }
  }

  /// 打开弹窗时看看这一版是不是已经在后台下 / 已经下好。
  Future<void> _attach() async {
    final BackgroundDownload now;
    try {
      now = await backgroundDownloadStatus();
    } catch (_) {
      return; // 系统下载服务用不了：等点「立即更新」时走 App 内下载
    }
    if (!mounted || now.versionCode != widget.info.versionCode) return;
    if (now.active || now.state == 'verified') {
      setState(() => _bg = now);
      if (now.active) _startPolling();
    }
  }

  void _startPolling() {
    _poll?.cancel();
    _poll = Timer.periodic(const Duration(milliseconds: 700), (_) => _refresh());
  }

  Future<void> _refresh() async {
    final BackgroundDownload now;
    try {
      now = await backgroundDownloadStatus();
    } catch (e) {
      _poll?.cancel();
      if (mounted) setState(() => _error = '读不到下载进度：$e');
      return;
    }
    if (!mounted) return;
    setState(() => _bg = now);
    if (now.active) return;
    _poll?.cancel();
    if (now.state == 'verified') {
      // 下好且校验过了：弹窗还在最前面就直接拉起安装
      if (ModalRoute.of(context)?.isCurrent == true) await _installBackground();
    } else if (now.state == 'failed') {
      setState(() => _error = now.reason ?? '下载失败');
    }
  }

  Future<void> _installBackground() async {
    try {
      // false = 系统里已经没有校验过的包（被清理了），重新下
      if (!await installBackgroundDownload() && mounted) {
        setState(() {
          _bg = null;
          _error = '下载好的安装包找不到了，再点一次会重新下载';
        });
      }
    } on PlatformException catch (e) {
      if (mounted) setState(() => _error = e.message ?? e.code);
    }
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

      if (_bgReady) {
        openingInstaller = true;
        await _installBackground();
        return;
      }
      // 先交给系统下载服务（切走、关弹窗都照常下）；它用不了才在 App 里下。
      BackgroundDownload? started;
      try {
        started = await startBackgroundDownload(widget.info);
      } on MissingPluginException {
        started = null;
      } on PlatformException {
        started = null;
      }
      if (!mounted) return;
      if (started != null && (started.active || started.state == 'verified')) {
        setState(() => _bg = started);
        if (started.active) {
          _startPolling();
        } else {
          openingInstaller = true;
          await _installBackground();
        }
        return;
      }
      if (started?.reason case final String why) debugPrint('[update] 改走 App 内下载：$why');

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
    if (_bgActive) {
      _poll?.cancel();
      setState(() => _bg = null);
      unawaited(cancelBackgroundDownload().catchError((Object e) {
        if (mounted) setState(() => _error = e is PlatformException ? (e.message ?? e.code) : '$e');
      }));
      return;
    }
    setState(() => _cancelling = true);
    _download?.cancel();
  }

  /// 「本版本不再提示」小对勾。
  bool _skipThisVersion = false;

  /// 「以后再说」：没勾小对勾只关这一次（下次冷启动还会弹）；勾了就记下这一版，不再提示。
  void _later() {
    if (_skipThisVersion) unawaited(skipUpdate(ref.read(prefsProvider), widget.info).catchError((_) {}));
    Navigator.pop(context);
  }

  /// 「在后台下载」：只是收起弹窗，下载照常，不算跳过。
  void _hide() => Navigator.pop(context);

  String get _actionLabel {
    if (_error != null) return '重试';
    if (_needsPermission) return '去允许';
    if (_apk != null || _bgReady) return '下载好了 · 安装';
    return '立即更新';
  }

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final info = widget.info;
    final size = info.size;
    final sizeLabel = size == null ? '' : '约 ${(size / (1024 * 1024)).ceil()} MB · ';
    final downloading = _download != null || _bgActive;
    final bg = _bg;
    final progress = _bgActive ? bg?.progress : _progress;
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
                  value: progress == null || progress == 0 ? null : progress,
                  color: t.accent,
                  backgroundColor: t.fill2,
                ),
                const SizedBox(height: 8),
                Text(
                  _cancelling
                      ? '正在取消…'
                      : bg != null && _bgActive
                      ? backgroundProgressText(bg)
                      : downloadProgressText(_progress, size),
                  style: t.rowSubtitleStyle,
                ),
                if (_bgActive) SecondaryButton(label: '在后台下载，好了通知我', onTap: _hide),
                SecondaryButton(label: '取消下载', neutral: true, onTap: _cancelling ? null : _cancelDownload),
              ] else ...[
                if (!info.force && !_busy && !_waitingForPermission) ...[
                  Semantics(
                    checked: _skipThisVersion,
                    button: true,
                    label: '本版本不再提示',
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => setState(() => _skipThisVersion = !_skipThisVersion),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              _skipThisVersion ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded,
                              size: 18,
                              color: _skipThisVersion ? t.accent : t.label3,
                            ),
                            const SizedBox(width: 6),
                            Text('本版本不再提示', style: t.rowSubtitleStyle),
                          ],
                        ),
                      ),
                    ),
                  ),
                  SecondaryButton(label: '以后再说', neutral: true, onTap: _later),
                ],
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
