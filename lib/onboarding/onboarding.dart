import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/logo.dart';
import '../core/settings.dart';
import '../core/sheet.dart';
import '../core/tokens.dart';
import '../core/widgets.dart';
import '../llm/deepseek_source.dart';
import '../llm/model_source.dart';
import '../llm/providers.dart';

const _site = 'https://platform.deepseek.com';

/// 从设置里重看引导。
Future<void> showOnboarding(BuildContext context) =>
    Navigator.of(context).push(MaterialPageRoute(fullscreenDialog: true, builder: (_) => const Onboarding()));

/// 拿钥匙引导：欢迎 → 注册 → 充值 → 创建钥匙 → 粘贴检测。
/// 第一次打开 App 时是首页；从设置里进来时是一个全屏页。
class Onboarding extends ConsumerStatefulWidget {
  const Onboarding({super.key, this.first = false});
  final bool first;

  @override
  ConsumerState<Onboarding> createState() => _OnboardingState();
}

class _OnboardingState extends ConsumerState<Onboarding> {
  final _page = PageController();
  final _key = TextEditingController();
  int _i = 0;
  bool _checking = false;
  String? _ok;
  LlmError? _err;

  @override
  void dispose() {
    _page.dispose();
    _key.dispose();
    super.dispose();
  }

  void _go(int i) {
    FocusScope.of(context).unfocus();
    _page.animateToPage(i, duration: const Duration(milliseconds: 380), curve: const Cubic(.3, .7, .4, 1));
  }

  void _finish() {
    ref.read(settingsProvider.notifier).update((s) => s.copyWith(onboarded: true));
    if (!widget.first && Navigator.canPop(context)) Navigator.pop(context);
  }

  Future<void> _check() async {
    final k = _key.text.trim();
    if (k.isEmpty) {
      setState(() => _err = const LlmError('还没有粘贴钥匙', fixHint: '在网页上复制钥匙后，点「粘贴」'));
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _checking = true;
      _ok = null;
      _err = null;
    });
    try {
      final r = await DeepSeekSource(k).checkKey();
      await ref.read(apiKeyProvider.notifier).set(k);
      setState(() => _ok = r);
    } on LlmError catch (e) {
      if (e.message.contains('余额')) await ref.read(apiKeyProvider.notifier).set(k);
      setState(() => _err = e);
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final pages = [
      _welcome(t),
      _step(
        t,
        no: 1,
        title: '注册 DeepSeek 开放平台',
        lines: const ['用浏览器打开下面的网址', '用手机号登录（没有账号会自动注册）', '这是 DeepSeek 官方的网站，钱和账号都在你自己手里'],
        action: SecondaryButton(label: '打开网页', icon: Icons.open_in_new_rounded, onTap: _open),
        extra: _copyRow(t),
      ),
      _step(t, no: 2, title: '充一点钱', lines: const ['在网页左边找到「充值」', '先充几块钱就够聊很久，用多少扣多少', '没有月费，不用也不扣']),
      _step(
        t,
        no: 3,
        title: '创建钥匙',
        lines: const ['左边点「API keys」', '点「创建 API key」，名字随便写，比如「Deeply」', '复制那一串 sk- 开头的字（它只显示一次）'],
      ),
      _paste(t),
    ];

    return Scaffold(
      backgroundColor: t.bg,
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 4, 12, 0),
              child: Row(
                children: [
                  if (_i > 0)
                    CircleBtn(icon: Icons.arrow_back_rounded, size: 44, tooltip: '上一步', onTap: () => _go(_i - 1))
                  else if (!widget.first)
                    CircleBtn(icon: Icons.close_rounded, size: 44, tooltip: '关闭', onTap: () => Navigator.pop(context))
                  else
                    const SizedBox(height: 44),
                  const Spacer(),
                  // 每一页右上角都能直接跳过（最后一页也能）
                  SecondaryButton(label: widget.first ? '先逛逛' : '跳过', onTap: _finish),
                ],
              ),
            ),
            Expanded(
              child: PageView(controller: _page, onPageChanged: (i) => setState(() => _i = i), children: pages),
            ),
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  for (var k = 0; k < pages.length; k++)
                    AnimatedContainer(
                      duration: const Duration(milliseconds: 240),
                      margin: const EdgeInsets.symmetric(horizontal: 4),
                      width: k == _i ? 18 : 6,
                      height: 6,
                      decoration: BoxDecoration(
                        color: k == _i ? t.label : t.fill,
                        borderRadius: BorderRadius.circular(Tok.chipRadius),
                      ),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
              child: SizedBox(width: double.infinity, child: _bigButton()),
            ),
          ],
        ),
      ),
    );
  }

  Widget _bigButton() {
    final last = _i == 4;
    final String label;
    final VoidCallback? onTap;
    if (_i == 0) {
      label = '开始，三步拿到钥匙';
      onTap = () => _go(1);
    } else if (!last) {
      label = _i == 3 ? '复制好了，下一步' : '做好了，下一步';
      onTap = () => _go(_i + 1);
    } else if (_ok != null) {
      label = '开始聊天';
      onTap = _finish;
    } else {
      label = _checking ? '检测中…' : '检测钥匙';
      onTap = _checking ? null : _check;
    }
    return PrimaryButton(label: label, onTap: onTap);
  }

  Future<void> _open() async {
    final ok = await launchUrl(Uri.parse(_site), mode: LaunchMode.externalApplication).catchError((_) => false);
    if (!ok && mounted) {
      await Clipboard.setData(const ClipboardData(text: _site));
      if (mounted) showToast(context, '打不开浏览器，网址已复制');
    }
  }

  Widget _copyRow(Tok t) => Pressable(
    onTap: () {
      Clipboard.setData(const ClipboardData(text: _site));
      showToast(context, '网址已复制');
    },
    child: Container(
      margin: const EdgeInsets.only(top: 16),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(color: t.fill2, borderRadius: BorderRadius.circular(t.controlCorner)),
      child: Row(
        children: [
          Expanded(
            child: Text(
              'platform.deepseek.com',
              style: TextStyle(fontSize: Tok.actionSize, color: t.label, fontFamily: 'monospace'),
            ),
          ),
          Icon(Icons.content_copy_rounded, size: 18, color: t.label3),
        ],
      ),
    ),
  );

  Widget _welcome(Tok t) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 20),
    child: Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        const AppLogo(size: 72),
        const SizedBox(height: 28),
        Text(
          'Deeply',
          style: TextStyle(fontSize: Tok.titleSize, fontWeight: FontWeight.w600, color: t.label),
        ),
        const SizedBox(height: 14),
        Text(
          '随便问问、找人陪聊、演一段故事，\n还有一只会跟着你聊天变表情的小宠物。',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: Tok.bodySize, color: t.label2, height: 1.7),
        ),
        const SizedBox(height: 26),
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: t.card,
            border: Border.all(color: t.sep, width: .5),
            borderRadius: BorderRadius.circular(t.cardCorner),
          ),
          child: Text(
            '它用的是你自己的 DeepSeek 钥匙：去官网拿一把，粘贴进来就能用。'
            '用自己的钥匙时，对话只留在手机里，登录账户后，我们的站点只转发对话，不保存。',
            style: TextStyle(fontSize: Tok.actionSize, color: t.label2, height: 1.65),
          ),
        ),
      ],
    ),
  );

  Widget _step(
    Tok t, {
    required int no,
    required String title,
    required List<String> lines,
    Widget? action,
    Widget? extra,
  }) => ListView(
    padding: const EdgeInsets.fromLTRB(20, 40, 20, 20),
    children: [
      Text(
        '第 $no 步',
        style: TextStyle(fontSize: Tok.actionSize, color: t.seal, fontWeight: FontWeight.w500),
      ),
      const SizedBox(height: 8),
      Text(
        title,
        style: TextStyle(fontSize: Tok.titleSize, fontWeight: FontWeight.w600, color: t.label),
      ),
      const SizedBox(height: 24),
      Container(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
        decoration: BoxDecoration(
          color: t.card,
          border: Border.all(color: t.sep, width: .5),
          borderRadius: BorderRadius.circular(t.cardCorner),
        ),
        child: Column(
          children: [
            for (var i = 0; i < lines.length; i++)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 22,
                      height: 22,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(color: t.fill2, shape: BoxShape.circle),
                      child: Text(
                        '${i + 1}',
                        style: TextStyle(fontSize: Tok.captionSize, color: t.label2),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        lines[i],
                        style: TextStyle(fontSize: Tok.actionSize, color: t.label, height: 1.45),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
      ?extra,
      if (action != null) ...[const SizedBox(height: 16), Align(alignment: Alignment.centerLeft, child: action)],
    ],
  );

  Widget _paste(Tok t) => ListView(
    padding: const EdgeInsets.fromLTRB(20, 40, 20, 20),
    children: [
      Text(
        '最后一步',
        style: TextStyle(fontSize: Tok.actionSize, color: t.seal, fontWeight: FontWeight.w500),
      ),
      const SizedBox(height: 8),
      Text(
        '粘贴钥匙',
        style: TextStyle(fontSize: Tok.titleSize, fontWeight: FontWeight.w600, color: t.label),
      ),
      const SizedBox(height: 24),
      TextField(
        controller: _key,
        autocorrect: false,
        enableSuggestions: false,
        style: TextStyle(color: t.label, fontFamily: 'monospace', fontSize: Tok.actionSize),
        decoration: fieldDeco(context, 'sk-……'),
      ),
      const SizedBox(height: 12),
      Align(
        alignment: Alignment.centerLeft,
        child: SecondaryButton(
          label: '粘贴',
          icon: Icons.content_paste_rounded,
          onTap: () async {
            final d = await Clipboard.getData('text/plain');
            if (d?.text != null) {
              _key.text = d!.text!.trim();
              _check();
            }
          },
        ),
      ),
      const SizedBox(height: 16),
      if (_ok != null)
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: Tok.success.withValues(alpha: .1),
            borderRadius: BorderRadius.circular(t.controlCorner),
          ),
          child: Text(
            '可以用了 · $_ok',
            style: const TextStyle(color: Tok.success, fontSize: Tok.actionSize, fontWeight: FontWeight.w500),
          ),
        ),
      if (_err != null)
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: t.seal.withValues(alpha: .08),
            borderRadius: BorderRadius.circular(t.controlCorner),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                _err!.message,
                style: TextStyle(color: t.seal, fontSize: Tok.actionSize, fontWeight: FontWeight.w500),
              ),
              if (_err!.fixHint != null) ...[
                const SizedBox(height: 4),
                Text(
                  _err!.fixHint!,
                  style: TextStyle(color: t.label2, fontSize: Tok.actionSize, height: 1.5),
                ),
              ],
            ],
          ),
        ),
      const SizedBox(height: 12),
      Text(
        '钥匙只存在这台手机的系统钥匙串里，不会发给除 DeepSeek 以外的任何地方。',
        style: TextStyle(fontSize: Tok.captionSize, color: t.label3, height: 1.5),
      ),
    ],
  );
}
