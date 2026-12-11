import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../auth/auth_store.dart';
import '../core/config.dart';
import '../core/sheet.dart';
import '../core/tokens.dart';
import '../core/widgets.dart';
import 'entry_rows.dart';

/// 改站点地址：默认值填好，清空保存就等于回到默认，不逼着填。
Future<void> showServerSheet(BuildContext context) =>
    showAppSheet(context, (ctx, scroll) => _ServerSheet(scroll: scroll), size: .48, avoidKeyboard: true);

class _ServerSheet extends ConsumerStatefulWidget {
  const _ServerSheet({required this.scroll});
  final ScrollController scroll;

  @override
  ConsumerState<_ServerSheet> createState() => _ServerSheetState();
}

class _ServerSheetState extends ConsumerState<_ServerSheet> {
  late final _ctl = TextEditingController(text: ref.read(endpointProvider).siteBase);

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  bool _changing = false;

  Future<void> _apply(String? address, {required bool save}) async {
    FocusScope.of(context).unfocus();
    final container = ProviderScope.containerOf(context, listen: false);
    final endpoint = container.read(endpointProvider);
    final next = normalizeSiteBase(address);
    if (_changing) return;
    if (container.read(authProvider) != null && next != endpoint.siteBase) {
      showToast(context, '先退出账户，再换服务器。');
      return;
    }

    setState(() => _changing = true);
    final notifier = container.read(endpointProvider.notifier);
    await notifier.setSiteBase(address);
    if (!mounted) return;
    setState(() {
      _changing = false;
      if (!save) _ctl.text = kSiteBase;
    });

    final changed = next != endpoint.siteBase;
    showToast(
      context,
      save ? '地址已保存' : '已恢复默认地址',
      action: changed ? '撤销' : null,
      onAction: changed
          ? () async {
              if (container.read(authProvider) != null || container.read(endpointProvider).siteBase != next) {
                return;
              }
              await notifier.setSiteBase(endpoint.siteBase);
              if (mounted && !save && _ctl.text == next) {
                setState(() => _ctl.text = endpoint.siteBase);
              }
            }
          : null,
    );
    if (save) Navigator.pop(context);
  }

  void _save() {
    final raw = _ctl.text.trim();
    final typed = raw.startsWith('http://') || raw.startsWith('https://') ? raw : 'https://$raw';
    final u = raw.isEmpty ? null : Uri.tryParse(normalizeSiteBase(raw));
    if (raw.isNotEmpty && (u == null || u.host.isEmpty || !u.host.contains('.'))) {
      showToast(context, '这个地址看着不太对，检查一下再存。');
      return;
    }
    _apply(raw.isEmpty ? null : typed, save: true);
  }

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = (data?.text ?? '').trim();
    if (text.isEmpty || !mounted) return;
    setState(() => _ctl.text = text);
  }

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final ep = ref.watch(endpointProvider);
    final signedIn = ref.watch(authProvider) != null;
    final changed = normalizeSiteBase(_ctl.text) != ep.siteBase;
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;

    return Column(
      children: [
        Expanded(
          child: ListView(
            controller: widget.scroll,
            padding: const EdgeInsets.fromLTRB(Tok.pageInset, 0, Tok.pageInset, 8),
            children: [
              const SheetHeader(title: '服务器', horizontalPadding: 0),
              SheetSection(
                padding: 0,
                foot: signedIn ? '先退出账户，再换服务器。' : '地址留空，会用默认服务器。',
                children: [
                  SheetListRow(
                    icon: Icons.dns_outlined,
                    title: ep.siteCustomized ? '自填地址' : '默认服务器',
                    subtitle: Uri.parse(ep.siteBase).host,
                    selected: true,
                    selectionPill: true,
                  ),
                  if (ep.siteCustomized && !signedIn)
                    ArmButton.row(
                      label: '恢复默认',
                      armedLabel: '再点一次恢复',
                      onConfirm: () => _apply(null, save: false),
                      rowBuilder: (label, onTap) => SheetListRow(
                        icon: Icons.restore_rounded,
                        title: label,
                        subtitle: Uri.parse(kSiteBase).host,
                        danger: label != '恢复默认',
                        chevron: false,
                        onTap: _changing ? null : onTap,
                      ),
                    )
                  else
                    SheetListRow(
                      icon: Icons.restore_rounded,
                      title: '恢复默认',
                      enabled: !ep.siteCustomized,
                      chevron: false,
                      onTap: _changing || ep.siteCustomized ? null : () => _apply(null, save: false),
                    ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(Tok.rowInset, 0, Tok.rowInset, Tok.rowInset),
                    child: TextField(
                      controller: _ctl,
                      autocorrect: false,
                      enableSuggestions: false,
                      keyboardType: TextInputType.url,
                      style: t.fieldStyle,
                      onChanged: (_) => setState(() {}),
                      decoration: fieldDeco(context, kSiteBase).copyWith(
                        suffixIcon: SecondaryButton(label: '粘贴', neutral: true, onTap: _paste),
                      ),
                      onSubmitted: changed && !signedIn ? null : (_) => _save(),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        if (keyboard == 0)
          SafeArea(
            top: false,
            minimum: const EdgeInsets.fromLTRB(Tok.pageInset, 0, Tok.pageInset, 16),
            child: changed && !signedIn && !_changing
                ? ArmButton.row(
                    key: ValueKey(_ctl.text),
                    label: '保存并更换服务器',
                    armedLabel: '再点一次更换',
                    rowBuilder: (label, onTap) => PrimaryPill(label: label, danger: label == '再点一次更换', onTap: onTap),
                    onConfirm: _save,
                  )
                : PrimaryPill(label: '保存', onTap: _save, busy: _changing),
          ),
      ],
    );
  }
}
