import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../auth/auth_store.dart';
import '../auth/login_screen.dart';
import '../core/config.dart';
import '../core/sheet.dart';
import '../llm/providers.dart';

class ModelSourcePicker extends ConsumerWidget {
  const ModelSourcePicker({super.key, required this.onOpenOfficialKey});

  final VoidCallback onOpenOfficialKey;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final session = ref.watch(authProvider);
    final usesSite = ref.watch(usesSiteProvider);
    final hasKey = ref.watch(apiKeyProvider)?.isNotEmpty ?? false;

    return SheetSection(
      padding: 0,
      children: [
        SheetListRow(
          title: '自己的钥匙',
          icon: Icons.key_outlined,
          subtitle: hasKey ? '用你自己填的 DeepSeek 钥匙' : '还没填钥匙',
          selected: !usesSite,
          selectionPill: true,
          onTap: () {
            ref.read(endpointProvider.notifier).setModelSource(ModelSourceKind.official);
            // 已经填过钥匙就直接切，不用再跳填钥匙页
            if (!hasKey) onOpenOfficialKey();
          },
        ),
        SheetListRow(
          title: ModelSourceKind.site.title,
          icon: Icons.account_circle_outlined,
          subtitle: session == null ? '登录后可用' : '用账户里的余额，账户一直保持登录',
          selected: usesSite,
          selectionPill: true,
          chevron: session == null,
          onTap: session == null
              ? () =>
                    Navigator.of(context)
                        .push(MaterialPageRoute(fullscreenDialog: true, builder: (_) => const LoginScreen()))
              : () => ref.read(endpointProvider.notifier).setModelSource(ModelSourceKind.site),
        ),
      ],
    );
  }
}
