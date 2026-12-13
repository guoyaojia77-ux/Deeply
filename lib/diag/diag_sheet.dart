import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/config.dart';
import '../core/sheet.dart';
import '../core/tokens.dart';
import '../core/widgets.dart';
import 'diag_log.dart';
import 'diag_report.dart';

const _diag = MethodChannel('deeply/diag');
const _files = MethodChannel('deeply/incoming');

Future<void> showDiagSheet(BuildContext context) =>
    showAppSheet<void>(context, (ctx, scroll) => _DiagSheet(scroll: scroll));

/// 关于 → 报错检测：生成报告 → 先给用户看全文 → 发邮件 / 保存 / 复制。
class _DiagSheet extends ConsumerStatefulWidget {
  const _DiagSheet({required this.scroll});
  final ScrollController scroll;

  @override
  ConsumerState<_DiagSheet> createState() => _DiagSheetState();
}

class _DiagSheetState extends ConsumerState<_DiagSheet> {
  String? _report;
  bool _busy = false;

  Future<void> _run() async {
    setState(() => _busy = true);
    try {
      final text = await buildDiagReport(ref.read);
      if (mounted) setState(() => _report = text);
    } catch (e) {
      // 生成报告本身出错：如实说，并记进记录本，下次报告里能看到
      DiagLog.instance?.error('生成报告', e, StackTrace.current);
      if (mounted) showToast(context, '生成报告失败：${e.runtimeType}：${DiagLog.scrub('$e', max: 120)}');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String get _fileName {
    final d = DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    return 'Deeply-报错检测-${d.year}${two(d.month)}${two(d.day)}-${two(d.hour)}${two(d.minute)}.txt';
  }

  Future<File> _writeTemp() async {
    final dir = await Directory.systemTemp.createTemp('deeply-diag-');
    final f = File('${dir.path}/$_fileName');
    await f.writeAsString(_report!);
    return f;
  }

  Future<void> _send() async {
    final f = await _writeTemp();
    try {
      await _diag.invokeMethod<void>('share', {
        'path': f.path,
        'email': kFeedbackEmail,
        'subject': 'Deeply 报错检测（$kAppVersion）',
        'text': '你好，这是我的 Deeply 报错检测报告（附件）。我遇到的问题是：',
      });
    } on PlatformException catch (e) {
      if (mounted) showToast(context, '打不开分享：${e.message ?? e.code}');
    } on MissingPluginException {
      if (mounted) showToast(context, '这台设备不支持系统分享，请用「保存到手机」');
    }
  }

  Future<void> _save() async {
    final f = await _writeTemp();
    try {
      final result = await _files.invokeMethod<Object?>('saveFile', {'path': f.path, 'name': _fileName, 'mime': 'text/plain'});
      if (!mounted || result == null) return; // 用户取消
      final m = result as Map;
      showToast(context, m['saved'] == true ? '已保存，可以从文件管理里发给我们' : '保存失败：${m['error']}');
    } on PlatformException catch (e) {
      if (mounted) showToast(context, '保存失败：${e.message ?? e.code}');
    } on MissingPluginException {
      if (mounted) showToast(context, '这台设备不支持系统保存页，请用「复制全文」');
    } finally {
      await f.parent.delete(recursive: true).catchError((_) => f.parent);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final hint = t.rowSubtitleStyle.copyWith(color: t.label2, height: 1.55);
    final report = _report;
    return ListView(
      controller: widget.scroll,
      padding: const EdgeInsets.fromLTRB(Tok.pageInset, 0, Tok.pageInset, 24),
      children: [
        const SheetHeader(title: '报错检测', horizontalPadding: 0),
        Text(
          '遇到闪退、聊天框卡住、一直转圈时，生成一份报告发给我们，帮我们找到原因。\n'
          '只检测手机和 App 的运行状况：机型与系统、内存和存储、省电与后台限制、系统记下的闪退/卡死原因、'
          'App 自己记下的异常与卡顿、回复耗时、网络能不能连上。\n'
          '不看任何聊天记录、角色、记忆、钥匙或账户信息。生成后你可以先看全文，再决定发不发。',
          style: hint,
        ),
        const SizedBox(height: 14),
        if (report == null)
          Align(
            alignment: Alignment.centerLeft,
            child: PrimaryButton(label: _busy ? '检测中…' : '开始检测', onTap: _busy ? null : _run),
          )
        else ...[
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              PrimaryButton(label: '发送给我们', onTap: _send),
              SecondaryButton(label: '保存到手机', onTap: _save),
              SecondaryButton(
                label: '复制全文',
                onTap: () {
                  Clipboard.setData(ClipboardData(text: report));
                  HapticFeedback.selectionClick();
                  showToast(context, '已复制，可以粘贴到交流群或邮件里');
                },
              ),
              SecondaryButton(label: _busy ? '检测中…' : '重新检测', onTap: _busy ? null : _run),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            kFeedbackEmail.isEmpty
                ? '「发送给我们」会打开系统分享，可以选邮箱、QQ 或微信发到交流群。'
                : '「发送给我们」会打开系统分享，选邮箱时收件人已填好（$kFeedbackEmail）；也可以选 QQ、微信发到交流群。',
            style: hint,
          ),
          const SizedBox(height: 12),
          SheetSection(
            title: '报告全文（发出去的就是这些）',
            children: [
              SelectableText(report, style: TextStyle(fontSize: 11.5, height: 1.45, color: t.label, fontFamily: 'monospace')),
            ],
          ),
        ],
        const SizedBox(height: 16),
        SheetListRow(
          title: '清空之前的记录',
          subtitle: '问题解决后清掉，下次报告只看新情况',
          chevron: false,
          onTap: () {
            DiagLog.instance?.clear();
            setState(() => _report = null);
            showToast(context, '已清空');
          },
        ),
      ],
    );
  }
}
