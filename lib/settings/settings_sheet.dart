import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../agent/action_view.dart';
import '../auth/auth_store.dart';
import '../auth/login_screen.dart';
import '../diag/diag_sheet.dart';
import '../chat/chat_controller.dart';
import '../ext/self_dev_skill.dart';
import '../core/config.dart';
import '../core/seg.dart';
import '../core/settings.dart';
import '../memory/ui/entry.dart';
import '../core/sheet.dart';
import '../core/shield_vault.dart';
import '../core/tokens.dart';
import '../core/widgets.dart';
import '../data/backup.dart';
import '../ext/ext_sheets.dart' show officialAccount;
import '../ext/theme_pack.dart';
import '../image/image_studio.dart';
import '../kernel/api.dart';
import '../kernel/builtin/memory_store.dart';
import '../kernel/kernel.dart';
import 'memory_recovery.dart';
import '../kernel/slots.dart';
import '../llm/model_catalog.dart';
import '../llm/providers.dart';
import '../onboarding/onboarding.dart';
import '../pets/pet_layer.dart' show petName;
import '../pets/pet_pack.dart';
import '../pets/pet_sheet.dart';
import '../update/app_update.dart';
import '../update/update_sheet.dart';
import 'account_sheet.dart';
import 'appearance_studio.dart';
import 'community_sheet.dart';
import 'import_sheet.dart';
import 'key_profiles_panel.dart';
import 'model_source_sheet.dart';
import 'promo_sheet.dart';
import 'recharge_sheet.dart';
import 'server_sheet.dart';

Future<void> showSettings(BuildContext context) => showModalBottomSheet(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  enableDrag: false,
  backgroundColor: Colors.transparent,
  sheetAnimationStyle: Tok.of(context).motion ? null : AnimationStyle.noAnimation,
  builder: (_) => const _SettingsSheet(),
);

enum _Page {
  account('自己的钥匙'),
  model('默认模型与思考'),
  source('模型来源'),
  search('联网搜索'),
  memory('记忆与操作'),
  appearance('外观'),
  pet('宠物'),
  move('从 DeepSeek 搬家'),
  backup('备份与恢复'),
  about('关于 Deeply');

  const _Page(this.title);
  final String title;
}

class _SettingsSheet extends ConsumerStatefulWidget {
  const _SettingsSheet();

  @override
  ConsumerState<_SettingsSheet> createState() => _SettingsSheetState();
}

class _SettingsSheetState extends ConsumerState<_SettingsSheet> {
  final _rootScroll = ScrollController();
  _Page? _page;
  bool _importing = false;

  static const _accountNote = '钥匙只存在这台手机的系统钥匙串里。点「粘贴钥匙」可以添加多个配置。';
  static const _importNote = '在 DeepSeek 里导出对话记录，把下载链接贴进来就行。导进来的对话可以接着聊。';
  static const _backupNote = '备份里有对话、角色、人设、头像、导入的宠物、主题、技能和外观设置。钥匙不放进备份，换手机后重新粘贴。恢复会替换现在的内容。';
  static const _platform = MethodChannel('deeply/incoming');

  void _openLogin() {
    FocusScope.of(context).unfocus();
    Navigator.of(context).push(MaterialPageRoute(fullscreenDialog: true, builder: (_) => const LoginScreen()));
  }

  @override
  void initState() {
    super.initState();
    // 每次打开设置都把站点余额重新拉一次：启动时那次没拉到也能自己好，聊过之后余额也是新的。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) ref.read(authProvider.notifier).refreshQuota();
    });
  }

  @override
  void dispose() {
    _rootScroll.dispose();
    super.dispose();
  }

  void _open(_Page page) {
    FocusScope.of(context).unfocus();
    setState(() => _page = page);
  }

  void _back() {
    if (_page == null || _importing) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _page = null;
    });
  }

  void _help(String label, String text) {
    showAppSheet<void>(
      context,
      (ctx, scroll) => ListView(
        controller: scroll,
        padding: const EdgeInsets.only(bottom: 20),
        children: [
          SheetHeader(title: label),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Text(text, style: const TextStyle(fontSize: Tok.actionSize, height: 1.5)),
          ),
        ],
      ),
      size: .48,
    );
  }

  Widget _question(String label, String text) =>
      CircleBtn(icon: Icons.help_outline_rounded, tooltip: label, onTap: () => _help(label, text));

  Widget _group(List<Widget> rows, {String? title, double indent = Tok.rowTextInset}) => SheetSection(
    title: title,
    padding: 0,
    children: [
      for (var i = 0; i < rows.length; i++) ...[
        if (i > 0) Divider(height: .5, thickness: .5, indent: indent, color: Tok.of(context).sep),
        rows[i],
      ],
    ],
  );

  Widget _root(AppSettings s, bool hasKey, ThemePack? pack) {
    final session = ref.watch(authProvider);
    final hasAccount = session?.hasCredential ?? false;
    final syncError = ref.watch(authSyncErrorProvider);
    final endpoint = ref.watch(endpointProvider);
    final usesSite = ref.watch(usesSiteProvider);
    final pets = ref.watch(petListProvider).value;
    final hidden = !s.petOn || ref.watch(petHiddenProvider);
    Widget entry(_Page page, IconData icon, {String? title, String? value}) =>
        SheetListRow(title: title ?? page.title, icon: icon, value: value, onTap: () => _open(page));

    return Column(
      children: [
        const SheetHandle(),
        Expanded(
          child: ListView(
            key: const PageStorageKey('settings-list'),
            controller: _rootScroll,
            padding: const EdgeInsets.fromLTRB(Tok.pageInset, 0, Tok.pageInset, 24),
            children: [
              const _SettingsHeading(title: '设置', top: 16),
              _group(title: '站点账户', [
                SheetListRow(
                  title: '账户',
                  icon: Icons.account_circle_outlined,
                  value: session?.displayName ?? '去登录',
                  onTap: session == null ? _openLogin : () => showAccountSheet(context),
                ),
                SheetListRow(
                  title: '余额与充值',
                  icon: Icons.account_balance_wallet_outlined,
                  subtitle: syncError == null ? null : '余额没同步上，可以刷新再试。',
                  value: hasAccount ? '余额 ${session!.remainingUsd.toStringAsFixed(2)}' : '登录后可用',
                  onTap: () => showRechargeSheet(context),
                ),
                SheetListRow(
                  title: '服务器',
                  icon: Icons.dns_outlined,
                  subtitle: Uri.parse(endpoint.siteBase).host,
                  onTap: () => showServerSheet(context),
                ),
              ]),
              _group(title: '自己的钥匙', [
                SheetListRow(
                  title: '自己的钥匙',
                  icon: Icons.key_outlined,
                  subtitle: hasKey ? '已连接' : '未设置',
                  onTap: () => _open(_Page.account),
                ),
              ]),
              _group(title: '聊天', [
                entry(
                  _Page.model,
                  Icons.tune_rounded,
                  title: '模型',
                  value:
                      '${describeModel(s.model).name.replaceFirst('DeepSeek-', '')} · ${s.think == ThinkLevel.off ? '不思考' : '思考${s.think.title}'}',
                ),
                entry(
                  _Page.source,
                  Icons.swap_horiz_rounded,
                  value: (usesSite ? ModelSourceKind.site : ModelSourceKind.official).title,
                ),
                entry(_Page.search, Icons.language_rounded, value: s.webSearch ? '开' : '关'),
                entry(_Page.memory, Icons.bookmark_border_rounded),
              ]),
              _group(title: '个性化', [
                entry(
                  _Page.appearance,
                  Icons.palette_outlined,
                  value: '${pack?.name ?? s.palette.title} · ${s.finish.title}',
                ),
                entry(_Page.pet, Icons.pets_outlined, value: hidden ? '已隐藏' : petName(s.petId, pets)),
              ]),
              _group([
                SheetListRow(
                  title: '画图工作台',
                  icon: Icons.image_outlined,
                  onTap: () => openImageStudio(context),
                ),
                if (!DateTime.now().isAfter(kPromoEnd))
                  SheetListRow(
                    title: '限时活动',
                    icon: Icons.local_fire_department_outlined,
                    onTap: () => showPromoSheet(context),
                  ),
              ]),
              _group(title: '数据', [
                entry(_Page.move, Icons.move_to_inbox_outlined),
                entry(_Page.backup, Icons.inventory_2_outlined),
              ]),
              _group([entry(_Page.about, Icons.info_outline_rounded)]),
              const SlotHost(slot: SlotId.settingsSections),
            ],
          ),
        ),
      ],
    );
  }

  Widget _detail(_Page page, AppSettings s) => _SettingsDetail(
    title: page == _Page.appearance ? '外观工作室' : page.title,
    onBack: _back,
    trailing: page == _Page.move ? _question(page.title, _importNote) : null,
    builder: (scroll, heading) => _detailContent(page, s, scroll, heading),
  );

  Widget _detailContent(_Page page, AppSettings s, ScrollController scroll, Widget heading) {
    final Widget content = switch (page) {
      _Page.pet => PetSheet(scroll: scroll, heading: heading),
      _Page.appearance => AppearanceStudio(scroll: scroll, heading: heading),
      _Page.move => DsImport(
        scroll: scroll,
        heading: heading,
        onDone: _back,
        onImporting: (value) => _importing = value,
      ),
      _ => ListView(
        controller: scroll,
        padding: const EdgeInsets.fromLTRB(Tok.pageInset, 0, Tok.pageInset, 24),
        children: [
          heading,
          ...switch (page) {
            _Page.account => _account(),
            _Page.model => _model(s),
            _Page.source => [
              ModelSourcePicker(onOpenOfficialKey: () => _open(_Page.account)),
            ],
            _Page.search => [
              _group(indent: 16, [
                SheetListRow(
                  title: '联网搜索',
                  subtitle: ref.watch(canSearchWebProvider) ? null : '当前平台暂时不支持联网搜索',
                  enabled: ref.watch(canSearchWebProvider),
                  trailing: ref.watch(canSearchWebProvider)
                      ? AppSwitch(value: s.webSearch, onChanged: ref.read(settingsProvider.notifier).setWebSearch)
                      : null,
                ),
              ]),
            ],
            _Page.backup => _backup(),
            _Page.memory => _memory(s),
            _Page.about => _about(),
            _ => const <Widget>[],
          },
        ],
      ),
    };
    return content;
  }

  List<Widget> _memory(AppSettings settings) {
    final store = ref.read(settingsProvider.notifier);
    final failed = ref.read(kernelProvider).isEnabled('builtin.memory.store') &&
        ref.watch(memoryMigrationFailedProvider);
    return [
      if (failed) const SheetSection(padding: 0, children: [SheetListRow(title: '记忆升级没完成')]),
      const MemoryRecoveryEntry(),
      _group(indent: 16, [
        SheetListRow(title: '关于我', onTap: () => openMemoryCenter(context, tab: 'profile', scope: 'user')),
        SheetListRow(title: '最近聊过', onTap: () => openMemoryCenter(context, tab: 'records', scope: 'user')),
      ]),
      SheetSection(
        padding: 0,
        children: [
          SheetListRow(
            title: '让 AI 直接动手',
            icon: Icons.auto_awesome_outlined,
            trailing: AppSwitch(
              value: settings.aiDirectActions,
              onChanged: (value) => store.update((s) => s.copyWith(aiDirectActions: value)),
            ),
          ),
          SheetListRow(title: 'AI 做过的事', icon: Icons.history_rounded, onTap: () => showAgentHistory(context)),
        ],
      ),
      SheetSection(
        padding: 0,
        foot: '全局记忆打开后，对话将不再是独立分散的，所以慎重选择，尤其是多个角色扮演的话。',
        children: [
          SheetListRow(
            icon: Icons.public_rounded,
            title: '全局记忆',
            trailing: AppSwitch(
              value: settings.globalMemory,
              onChanged: (value) => store.update((s) => s.copyWith(globalMemory: value)),
            ),
          ),
        ],
      ),
      SheetSection(
        padding: 0,
        foot: '记忆：聊多了会在后台把内容整理成记忆和前情摘要，要额外调用模型；回答时带上相关记忆，输入会变多。'
            '关掉后不整理也不带，长对话只发最近放得下的部分，更早的内容 AI 会忘。\n'
            '知识库：回答前按问题查对话关联的知识库，带上相关资料，输入会变多、缓存命中可能变低。关掉后所有对话都不查。\n'
            '两个都会影响扣费，按需要自己取舍。',
        children: [
          SheetListRow(
            icon: Icons.bookmark_border_rounded,
            title: '记忆',
            trailing: AppSwitch(
              value: settings.memoryOn,
              onChanged: (value) => store.update((s) => s.copyWith(memoryOn: value)),
            ),
          ),
          SheetListRow(
            icon: Icons.menu_book_outlined,
            title: '知识库',
            trailing: AppSwitch(
              value: settings.knowledgeOn,
              onChanged: (value) => store.update((s) => s.copyWith(knowledgeOn: value)),
            ),
          ),
        ],
      ),
      _group(indent: 16, [
        if (settings.globalMemory)
          SheetListRow(title: '全局记忆', onTap: () => openMemoryCenter(context, tab: 'records', scope: 'user')),
        SheetListRow(title: '角色记忆', onTap: () => openMemoryCenter(context, tab: 'records')),
        SheetListRow(title: '知识库', onTap: () => openMemoryCenter(context, tab: 'library')),
      ]),
    ];
  }

  List<Widget> _account() => [
    const KeyProfilesPanel(),
    _group(indent: 16, [
      SheetListRow(title: '怎么拿钥匙', onTap: () => showOnboarding(context)),
      SheetListRow(title: '说明', trailing: _question('说明', _accountNote)),
    ]),
  ];

  List<Widget> _model(AppSettings s) {
    final models = chatModelsOf(ref.watch(modelListProvider).value ?? fallbackModels);
    final ids = models.isEmpty ? fallbackModels : models;
    final current = resolveModel(s.model, ids);
    final set = ref.read(settingsProvider.notifier);
    return [
      _group(title: '默认模型', indent: 16, [
        for (final id in ids)
          SheetListRow(
            title: describeModel(id).name,
            subtitle: describeModel(id).hint.isEmpty ? id : describeModel(id).hint,
            selected: id == current,
            chevron: false,
            onTap: () => set.update((x) => x.copyWith(model: id)),
          ),
      ]),
      SheetSection(
        title: '思考等级',
        children: [
          Seg<ThinkLevel>(
            items: [for (final level in ThinkLevel.values) (level, level.title)],
            value: s.think,
            onChanged: (v) => set.update((x) => x.copyWith(think: v)),
          ),
        ],
      ),
    ];
  }

  List<Widget> _backup() => [
    _group(indent: 16, [
      SheetListRow(title: '导出备份', onTap: _export),
      SheetListRow(title: '从备份恢复', onTap: _restore),
      SheetListRow(title: '说明', trailing: _question('说明', _backupNote)),
    ]),
  ];

  /// 导出：先在缓存里打好包，再交给系统「保存到」按流拷过去。
  /// 三种结果都说清楚：保存成功、用户取消（不提示）、失败（带原因原文）。
  Future<void> _export() async {
    final d = DateTime.now();
    final name = 'Deeply-备份-${d.year}${d.month.toString().padLeft(2, '0')}${d.day.toString().padLeft(2, '0')}.zip';
    final dir = await Directory.systemTemp.createTemp('deeply-backup-');
    final path = '${dir.path}/$name';
    try {
      try {
        await ref.read(backupProvider).exportTo(path);
      } catch (e) {
        if (mounted) showToast(context, '打包备份失败：$e');
        return;
      }
      if (!mounted) return;
      final Object? result;
      try {
        result = await _platform.invokeMethod<Object?>('saveFile', {'path': path, 'name': name, 'mime': 'application/zip'});
      } on PlatformException catch (e) {
        if (mounted) showToast(context, '导出失败：${e.message ?? e.code}');
        return;
      } on MissingPluginException {
        if (mounted) showToast(context, '导出失败：这台设备不支持系统保存页');
        return;
      }
      if (!mounted || result == null) return; // 用户在保存页按了取消
      final m = result as Map;
      if (m['saved'] == true) {
        showToast(context, '已导出（${_sizeText(File(path).lengthSync())}）');
      } else {
        showToast(context, '导出失败：${m['error']}');
      }
    } finally {
      await dir.delete(recursive: true).catchError((_) => dir);
    }
  }

  static String _sizeText(int bytes) =>
      bytes >= 1 << 20 ? '${(bytes / (1 << 20)).toStringAsFixed(1)} MB' : '${(bytes / 1024).ceil()} KB';

  /// 恢复：自家的系统选择器拷到缓存（备份不限大小），再按文件逐个读。
  Future<void> _restore() async {
    final Object? picked;
    try {
      picked = await _platform.invokeMethod<Object?>('pick', {'noLimit': true});
    } on PlatformException catch (e) {
      if (mounted) showToast(context, '打不开文件选择器：${e.message ?? e.code}');
      return;
    }
    if (picked == null || !mounted) return;
    final m = picked as Map;
    if (m['error'] case final String error) {
      showToast(context, error);
      return;
    }
    final path = m['path'] as String;
    try {
      final (n, c) = await ref.read(backupProvider).restoreFile(path);
      if (mounted) showToast(context, '已恢复 $n 段对话、$c 个角色');
    } catch (e) {
      if (mounted) showToast(context, e is FormatException ? e.message : '恢复失败：$e');
    } finally {
      final f = File(path);
      if (f.existsSync()) await f.parent.delete(recursive: true).catchError((_) => f.parent);
    }
  }

  Future<String?> _version() async {
    try {
      return await _platform.invokeMethod<String>('appVersion');
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  bool _checkingUpdate = false;

  Future<void> _checkForUpdate() async {
    if (_checkingUpdate) return;
    setState(() => _checkingUpdate = true);
    final result = await checkUpdate();
    if (!mounted) return;
    setState(() => _checkingUpdate = false);
    if (_page != _Page.about || ModalRoute.of(context)?.isCurrent != true) return;
    switch (result) {
      case UpdateAvailable(:final info):
        await showUpdateSheet(context, info);
      case UpToDate():
        showToast(context, '已经是最新版');
      case UpdateCheckFailed(:final failures):
        // 查不了：先说第一个来源的原因，点「详情」看全部来源的原文。
        final first = failures.isEmpty ? null : failures.first;
        showToast(
          context,
          first == null ? '没查到更新：没有可用的更新来源' : '没查到更新：${first.reason}',
          action: '详情',
          onAction: () {
            if (!mounted) return;
            showDialog<void>(
              context: context,
              useRootNavigator: true,
              builder: (ctx) => AppDialog(
                title: const Text('没查到更新'),
                content: SingleChildScrollView(
                  child: Text(
                    failures.isEmpty
                        ? '没有可用的更新来源。'
                        : failures.map((failure) => '$failure').join('\n\n'),
                  ),
                ),
                actions: [
                  TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('知道了')),
                ],
              ),
            );
          },
        );
    }
  }

  List<Widget> _about() {
    final t = Tok.of(context);
    return [
      SheetSection(
        children: [
          FutureBuilder(
            future: _appVersion ??= _version(),
            builder: (context, snapshot) => snapshot.hasData
                ? Text(
                    '版本 ${snapshot.data}',
                    style: TextStyle(fontSize: Tok.captionSize, color: t.label2),
                  )
                : const SizedBox.shrink(),
          ),
          SheetListRow(
            title: '检查更新',
            icon: Icons.system_update_rounded,
            value: _checkingUpdate ? '检查中…' : null,
            onTap: _checkingUpdate ? null : _checkForUpdate,
          ),
          Text(
            'Deeply',
            style: TextStyle(fontSize: Tok.bodySize, color: t.label, fontWeight: FontWeight.w500),
          ),
          Text(
            ShieldVault.text('brand_developer'),
            style: TextStyle(fontSize: Tok.captionSize, color: t.label2),
          ),
          const SizedBox(height: 8),
          Text(
            '支持 DeepSeek 的聊天小工具。用自己的钥匙时，对话只留在手机里，登录账户后，我们的站点只转发对话，不保存。'
            '角色和宠物形象均为原创；你导入的角色卡归原作者所有。',
            style: TextStyle(fontSize: Tok.captionSize, color: t.label2, height: 1.55),
          ),
          const SizedBox(height: 10),
          SheetListRow(
            title: '报错检测（帮助我们优化）',
            icon: Icons.monitor_heart_outlined,
            subtitle: '闪退、卡住时生成报告发给我们；不看聊天记录和钥匙',
            onTap: () => showDiagSheet(context),
          ),
          SheetListRow(
            title: '让 AI 查问题、改软件',
            icon: Icons.construction_outlined,
            subtitle: '它会看这台手机的运行报告，能改的直接写插件改',
            onTap: () {
              Navigator.of(context).popUntil((route) => route.isFirst);
              ref.read(genProvider.notifier).startSkill(selfDevSkill);
            },
          ),
          SheetListRow(
            title: '加入 Deeply 交流群',
            icon: Icons.forum_outlined,
            subtitle: '${communityGroupsLabel()}，用法交流、问题反馈、充值帮助',
            onTap: () => showWechatGroupSheet(context),
          ),
          const SizedBox(height: 14),
          Text(
            '定制服务',
            style: TextStyle(fontSize: Tok.actionSize, color: t.label, fontWeight: FontWeight.w500),
          ),
          const SizedBox(height: 4),
          Text(
            ShieldVault.text('brand_custom_service'),
            style: TextStyle(fontSize: Tok.captionSize, color: t.label2, height: 1.55),
          ),
          const SizedBox(height: 10),
          Align(
            alignment: Alignment.centerLeft,
            child: SecondaryButton(
              label: '复制公众号名',
              onTap: () {
                Clipboard.setData(ClipboardData(text: officialAccount));
                HapticFeedback.selectionClick();
                showToast(context, '已复制「$officialAccount」，去微信里搜一搜');
              },
            ),
          ),
          const SizedBox(height: 14),
          Text(
            '小红书',
            style: TextStyle(fontSize: Tok.actionSize, color: t.label, fontWeight: FontWeight.w500),
          ),
          const SizedBox(height: 4),
          Text(
            ShieldVault.text('brand_xhs'),
            style: TextStyle(fontSize: Tok.captionSize, color: t.label2, height: 1.55),
          ),
          const SizedBox(height: 10),
          Align(
            alignment: Alignment.centerLeft,
            child: SecondaryButton(
              label: '复制小红书号名',
              onTap: () {
                final xhs = ShieldVault.text('brand_xhs');
                Clipboard.setData(ClipboardData(text: xhs));
                HapticFeedback.selectionClick();
                showToast(context, '已复制「$xhs」，去小红书里搜一搜');
              },
            ),
          ),
          const SizedBox(height: 16),
          Text(
            ShieldVault.text('brand_copyright'),
            style: TextStyle(fontSize: Tok.captionSize, color: t.label2, height: 1.5),
          ),
        ],
      ),
    ];
  }

  Future<String?>? _appVersion;

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(settingsProvider);
    final hasKey = ref.watch(apiKeyProvider) != null;
    final pack = ref.watch(themesProvider)[s.themeId];
    final page = _page;
    final duration = s.motion ? const Duration(milliseconds: 240) : Duration.zero;

    return PopScope(
      canPop: page == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: AnimatedPadding(
        duration: duration,
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: FractionallySizedBox(
          heightFactor: .9,
          child: SheetSurface(
            backdrop: true,
            child: Material(
              type: MaterialType.transparency,
              child: SafeArea(
                top: false,
                child: AnimatedSwitcher(
                  duration: duration,
                  switchInCurve: Curves.easeOutCubic,
                  switchOutCurve: Curves.easeInCubic,
                  transitionBuilder: (child, animation) {
                    final from = child.key == const ValueKey('settings') ? -1.0 : 1.0;
                    return SlideTransition(
                      position: Tween(begin: Offset(from, 0), end: Offset.zero).animate(animation),
                      child: child,
                    );
                  },
                  layoutBuilder: (current, previous) => Stack(
                    fit: StackFit.expand,
                    children: [
                      ...previous.map((child) => IgnorePointer(child: child)),
                      ?current,
                    ],
                  ),
                  child: KeyedSubtree(
                    key: ValueKey(page ?? 'settings'),
                    child: page == null ? _root(s, hasKey, pack) : _detail(page, s),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SettingsDetail extends StatefulWidget {
  const _SettingsDetail({required this.title, required this.onBack, required this.builder, this.trailing});

  final String title;
  final VoidCallback onBack;
  final Widget Function(ScrollController, Widget) builder;
  final Widget? trailing;

  @override
  State<_SettingsDetail> createState() => _SettingsDetailState();
}

class _SettingsDetailState extends State<_SettingsDetail> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final heading = _SettingsHeading(title: widget.title);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(Tok.pageInset, 8, Tok.pageInset, 0),
          child: Stack(
            children: [
              Positioned.fill(
                left: 88,
                right: 88,
                child: ListenableBuilder(
                  listenable: _scroll,
                  builder: (context, _) => Center(
                    child: _scroll.hasClients && _scroll.offset >= heading.height(context)
                        ? Text(widget.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.compactTitleStyle)
                        : null,
                  ),
                ),
              ),
              Row(
                children: [
                  Pressable(
                    onTap: widget.onBack,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: Tok.touchSize, minWidth: Tok.touchSize),
                      child: Row(
                        children: [
                          Icon(Icons.chevron_left_rounded, size: Tok.backIconSize, color: t.accent),
                          Text(
                            '设置',
                            style: TextStyle(fontSize: Tok.bodySize, fontWeight: FontWeight.w500, color: t.accent),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const Spacer(),
                  ?widget.trailing,
                ],
              ),
            ],
          ),
        ),
        Expanded(child: widget.builder(_scroll, heading)),
      ],
    );
  }
}

class _SettingsHeading extends StatelessWidget {
  const _SettingsHeading({required this.title, this.top = 4});

  final String title;
  final double top;

  double height(BuildContext context) => top + MediaQuery.textScalerOf(context).scale(Tok.titleSize) * 1.2 + 12;

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final position = Scrollable.of(context).position;
    final titleHeight = height(context);
    final fadeDistance = titleHeight / 2;
    return SizedBox(
      height: titleHeight,
      child: ListenableBuilder(
        listenable: position,
        child: Align(
          alignment: Alignment.topLeft,
          child: Padding(
            padding: EdgeInsets.only(top: top),
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: t.pageTitleStyle.copyWith(height: 1.2),
            ),
          ),
        ),
        builder: (context, child) {
          final offset = position.hasPixels ? position.pixels.clamp(0.0, fadeDistance) : 0.0;
          return Opacity(
            opacity: 1 - offset / fadeDistance,
            child: Transform.translate(offset: Offset(0, offset), child: child),
          );
        },
      ),
    );
  }
}
