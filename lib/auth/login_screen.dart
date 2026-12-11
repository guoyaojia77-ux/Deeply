import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/config.dart';
import '../core/logo.dart';
import '../core/sheet.dart';
import '../core/tokens.dart';
import '../core/widgets.dart';
import '../settings/entry_rows.dart';
import 'auth_store.dart';

/// 登录 / 注册页。
///
/// 站点是 New API：登录用账号+密码换 httpOnly cookie；
/// 注册要先发邮箱验证码，再带验证码提交。
class LoginScreen extends ConsumerStatefulWidget {
  const LoginScreen({super.key, this.showRegisterFirst = false});

  final bool showRegisterFirst;

  @override
  ConsumerState<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends ConsumerState<LoginScreen> {
  final _user = TextEditingController();
  final _pass = TextEditingController();
  final _pass2 = TextEditingController();
  final _email = TextEditingController();
  final _code = TextEditingController();
  final _scroll = ScrollController();

  bool _busy = false;
  bool _obscure = true;
  bool _register = false;
  bool _sendingCode = false;

  /// 发送成功后的重发冷却：>0 时按钮显示「N 秒后重发」并置灰。
  int _codeCooldown = 0;
  Timer? _codeTimer;

  String? _err;
  String? _ok;

  @override
  void initState() {
    super.initState();
    _register = widget.showRegisterFirst;
  }

  @override
  void dispose() {
    // 页面销毁后若计时器还在跑，setState 会抛「setState() called after dispose()」
    _codeTimer?.cancel();
    _scroll.dispose();
    _user.dispose();
    _pass.dispose();
    _pass2.dispose();
    _email.dispose();
    _code.dispose();
    super.dispose();
  }

  /// 启动 60 秒重发冷却，每秒减一，归零后按钮恢复可点。
  void _startCodeCooldown() {
    _codeTimer?.cancel();
    setState(() => _codeCooldown = 60);
    _codeTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      if (_codeCooldown <= 1) {
        timer.cancel();
        setState(() => _codeCooldown = 0);
      } else {
        setState(() => _codeCooldown--);
      }
    });
  }

  /// 报错时把顶部提示条滚回视野内，否则用户可能正在下方输入法弹层里看不见。
  void _revealTop() {
    if (!_scroll.hasClients) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      _scroll.animateTo(0, duration: const Duration(milliseconds: 220), curve: Curves.easeOut);
    });
  }

  /// 忘记密码：站点的密码重置在网页端，这里直接带过去，不在 App 内做。
  Future<void> _openForgotPassword() async {
    final uri = siteWebUri('/login');
    try {
      final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!ok && mounted) {
        setState(() => _err = '没打开浏览器。在浏览器访问 $siteBase 找「忘记密码」');
        _revealTop();
      }
    } catch (_) {
      if (mounted) {
        setState(() => _err = '没打开浏览器。在浏览器访问 $siteBase 找「忘记密码」');
        _revealTop();
      }
    }
  }

  Future<void> _sendCode() async {
    if (_sendingCode || _codeCooldown > 0) return;
    final email = _email.text.trim();
    if (!email.contains('@')) {
      setState(() => _err = '先填一个正确的邮箱');
      _revealTop();
      return;
    }
    setState(() {
      _sendingCode = true;
      _err = null;
      _ok = null;
    });
    final err = await ref.read(authProvider.notifier).sendCode(email);
    if (!mounted) return;
    setState(() {
      _sendingCode = false;
      if (err != null) {
        _err = err;
      } else {
        _ok = '验证码已发到 $email，去邮箱看一下';
      }
    });
    if (err != null) _revealTop();
    // 只有真发出去了才上冷却；失败可以立刻重试
    if (err == null && mounted) _startCodeCooldown();
  }

  Future<void> _submit() async {
    if (_busy) return;
    FocusScope.of(context).unfocus();

    if (_register && _pass.text != _pass2.text) {
      setState(() => _err = '两次输入的密码不一样');
      _revealTop();
      return;
    }

    setState(() {
      _busy = true;
      _err = null;
      _ok = null;
    });

    String? err;
    try {
      final n = ref.read(authProvider.notifier);
      err = _register
          ? await n.register(
              username: _user.text.trim(),
              password: _pass.text,
              email: _email.text.trim(),
              code: _code.text.trim(),
            )
          : await n.login(username: _user.text.trim(), password: _pass.text);
    } finally {
      if (mounted) setState(() => _busy = false);
    }

    if (!mounted) return;
    if (err != null) {
      setState(() => _err = err);
      HapticFeedback.mediumImpact();
      _revealTop();
      return;
    }
    if (Navigator.canPop(context)) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    return Localizations.override(
      context: context,
      locale: const Locale('zh', 'CN'),
      delegates: GlobalMaterialLocalizations.delegates,
      child: Builder(builder: _buildBody),
    );
  }

  Widget _buildBody(BuildContext context) {
    final t = Tok.of(context);
    Widget field(
      TextEditingController controller,
      String hint, {
      bool obscure = false,
      TextInputType? keyboardType,
      Widget? suffix,
    }) => TextField(
      controller: controller,
      obscureText: obscure,
      autocorrect: false,
      enableSuggestions: false,
      keyboardType: keyboardType,
      style: t.fieldStyle,
      decoration: fieldDeco(context, hint).copyWith(suffixIcon: suffix),
    );

    return Scaffold(
      backgroundColor: t.bg,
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
                padding: const EdgeInsets.fromLTRB(Tok.pageInset, 24, Tok.pageInset, 8),
                keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                children: [
                  const Center(child: AppLogo(size: 64)),
                  const SizedBox(height: 16),
                  Text(_register ? '注册账户' : '登录账户', textAlign: TextAlign.center, style: t.pageTitleStyle),
                  const SizedBox(height: 8),
                  Text(
                    _register ? '用邮箱开一个账户。' : '用账户里的余额聊天、画图。',
                    textAlign: TextAlign.center,
                    style: t.rowSubtitleStyle,
                  ),
                  const SizedBox(height: 24),
                  SheetSection(
                    children: [
                      if ((_err ?? _ok) case final message?) ...[
                        Text(message, style: t.rowSubtitleStyle.copyWith(color: _err == null ? t.label2 : t.seal)),
                        const SizedBox(height: 12),
                      ],
                      field(_user, '用户名'),
                      const SizedBox(height: 12),
                      field(
                        _pass,
                        '密码',
                        obscure: _obscure,
                        suffix: IconButton(
                          tooltip: _obscure ? '显示密码' : '隐藏密码',
                          icon: Icon(
                            _obscure ? Icons.visibility_off_outlined : Icons.visibility_outlined,
                            color: t.label3,
                            size: Tok.rowIconSize,
                          ),
                          onPressed: () => setState(() => _obscure = !_obscure),
                        ),
                      ),
                      if (!_register)
                        Align(
                          alignment: Alignment.centerRight,
                          child: SecondaryButton(label: '忘记密码？', neutral: true, onTap: _openForgotPassword),
                        ),
                      if (_register) ...[
                        const SizedBox(height: 12),
                        field(_pass2, '再输一次密码', obscure: _obscure),
                        const SizedBox(height: 12),
                        field(_email, '邮箱', keyboardType: TextInputType.emailAddress),
                        const SizedBox(height: 12),
                        Row(
                          children: [
                            Expanded(child: field(_code, '邮箱验证码', keyboardType: TextInputType.number)),
                            const SizedBox(width: 8),
                            SecondaryButton(
                              label: _sendingCode ? '发送中…' : (_codeCooldown > 0 ? '$_codeCooldown 秒后重发' : '发验证码'),
                              neutral: true,
                              onTap: _sendingCode || _codeCooldown > 0 ? null : _sendCode,
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text('没收到？看看垃圾邮件，或换个邮箱。', style: t.rowSubtitleStyle),
                      ],
                    ],
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(Tok.pageInset, 8, Tok.pageInset, 12),
              child: Column(
                children: [
                  SecondaryButton(
                    label: _register ? '已有账户？去登录' : '注册新账户',
                    neutral: true,
                    onTap: () => setState(() {
                      _register = !_register;
                      _err = null;
                      _ok = null;
                    }),
                  ),
                  PrimaryPill(
                    label: _busy ? (_register ? '注册中…' : '登录中…') : (_register ? '注册并登录' : '登录'),
                    busy: _busy,
                    onTap: _submit,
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
