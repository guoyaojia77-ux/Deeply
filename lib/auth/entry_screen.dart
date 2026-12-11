import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/logo.dart';
import '../core/settings.dart';
import '../core/tokens.dart';
import '../core/widgets.dart';
import '../llm/providers.dart';
import '../onboarding/onboarding.dart';
import 'login_screen.dart';

class EntryScreen extends ConsumerWidget {
  const EntryScreen({super.key});

  void _useSite(BuildContext context, WidgetRef ref) {
    ref.read(settingsProvider.notifier).update((s) => s.copyWith(guestMode: false));
    Navigator.of(context).push(MaterialPageRoute(fullscreenDialog: true, builder: (_) => const LoginScreen()));
  }

  Future<void> _useOwnKey(BuildContext context, WidgetRef ref) async {
    // 走最早那套拿钥匙教程；教程右上角可以直接跳过，跳过或走完都进聊天。
    await showOnboarding(context);
    if (ref.read(settingsProvider).onboarded || ref.read(apiKeyProvider) != null) {
      ref.read(settingsProvider.notifier).update((s) => s.copyWith(guestMode: true, onboarded: true));
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) => AccountWelcome(
    title: 'Deeply',
    subtitle: '选一种方式开始聊天，之后在设置里随时能换。',
    // 不强制选：站点偶尔连不上时，用户也能先进去
    action: SecondaryButton(
      label: '跳过',
      neutral: true,
      onTap: () => ref.read(settingsProvider.notifier).update((s) => s.copyWith(guestMode: true)),
    ),
    primary: IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: EntryOption(
              icon: Icons.storefront_outlined,
              title: '用本站站点',
              subtitle: '登录就能聊',
              onTap: () => _useSite(context, ref),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: EntryOption(
              icon: Icons.key_outlined,
              title: '用自己的 API',
              subtitle: '钱在自己手里',
              onTap: () => _useOwnKey(context, ref),
            ),
          ),
        ],
      ),
    ),
  );
}

/// 入口页的一个选项：两个并排、分量一样，谁也不淡化。
class EntryOption extends StatelessWidget {
  const EntryOption({super.key, required this.icon, required this.title, required this.subtitle, required this.onTap});

  final IconData icon;
  final String title, subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    return Semantics(
      button: true,
      child: Pressable(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.fromLTRB(16, 18, 16, 16),
          decoration: BoxDecoration(color: t.card, borderRadius: BorderRadius.circular(t.cardCorner)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(color: t.accent, borderRadius: BorderRadius.circular(t.controlCorner)),
                alignment: Alignment.center,
                child: Icon(icon, size: 22, color: t.onAccent),
              ),
              const SizedBox(height: 14),
              Text(title, style: t.fieldStyle.copyWith(fontWeight: FontWeight.w600)),
              const SizedBox(height: 4),
              Text(subtitle, style: t.rowSubtitleStyle),
            ],
          ),
        ),
      ),
    );
  }
}

/// 账户入口和需要登录的页面共用同一版式。
class AccountWelcome extends StatelessWidget {
  const AccountWelcome({
    super.key,
    required this.title,
    required this.subtitle,
    required this.primary,
    this.secondary,
    this.showBack = false,
    this.action,
  });

  final String title, subtitle;
  final Widget primary;
  final Widget? secondary;
  final bool showBack;

  /// 右上角（例如「跳过」）。
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    return Scaffold(
      backgroundColor: t.bg,
      body: SafeArea(
        child: Column(
          children: [
            if (showBack || action != null)
              Row(
                children: [
                  if (showBack)
                    SecondaryButton(
                      label: '返回',
                      icon: Icons.arrow_back_rounded,
                      neutral: true,
                      onTap: () => Navigator.pop(context),
                    ),
                  const Spacer(),
                  ?action,
                ],
              ),
            Expanded(
              child: Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(Tok.pageInset),
                  child: Column(
                    children: [
                      const AppLogo(size: 88),
                      const SizedBox(height: 20),
                      Text(title, textAlign: TextAlign.center, style: t.pageTitleStyle),
                      const SizedBox(height: 8),
                      Text(subtitle, textAlign: TextAlign.center, style: t.rowSubtitleStyle),
                    ],
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(Tok.pageInset, 8, Tok.pageInset, 16),
              child: Column(
                children: [
                  primary,
                  if (secondary != null) ...[const SizedBox(height: 6), secondary!],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
