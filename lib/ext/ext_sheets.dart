import 'dart:convert';

import '../core/pick_file.dart';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../chat/chat_controller.dart';
import '../chat/message_view.dart' show showMenuSheet;
import '../core/settings.dart';
import '../core/sheet.dart';
import '../core/shield_vault.dart';
import '../core/swipe_actions.dart';
import '../core/tokens.dart';
import '../core/widgets.dart';
import '../plugins/host.dart' show pluginStoreProvider;
import '../plugins/plugin_ui.dart' show PluginListSection, installPluginBytes;
import 'pack_files.dart';
import 'skill_pack.dart';
import 'self_dev_skill.dart';
import 'skill_wizard.dart';
import 'theme_pack.dart';

/// 公众号名字：关于页、主题页、技能页都用这一个。
String get officialAccount => ShieldVault.text('official_account');

void copyOfficialAccount(BuildContext context) {
  Clipboard.setData(ClipboardData(text: officialAccount));
  HapticFeedback.selectionClick();
  showToast(context, '已复制「$officialAccount」，去微信里搜一搜');
}

/// 面板底部一行小字：想要定制、想看更多 AI 小工具，就找公众号；点一下复制名字。
class CustomHint extends StatelessWidget {
  const CustomHint({super.key, required this.what});
  final String what;

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    return Pressable(
      onTap: () => copyOfficialAccount(context),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
        child: Text.rich(
          TextSpan(
            style: TextStyle(fontSize: Tok.captionSize, color: t.label2, height: 1.5),
            children: [
              TextSpan(text: '想要专属的$what，关注公众号「'),
              TextSpan(
                text: officialAccount,
                style: TextStyle(color: t.accent, fontWeight: FontWeight.w600),
              ),
              const TextSpan(text: '」。那里也会更新最新、好用的公开 AI 小工具。点这里复制名字。'),
            ],
          ),
        ),
      ),
    );
  }
}

/// 列表里的一行：左边小方块，中间标题和说明，右边一个小记号。和设置里的行一个样子。
const _skillIconTile = 36.0;

/// 启动时读不了的技能和插件（文件都还在）：名字 → 原因。
Map<String, String> _unreadable(WidgetRef ref) {
  final out = <String, String>{
    for (final e in ref.read(skillStoreProvider).unreadable.entries) '技能 ${e.key}': e.value,
  };
  try {
    for (final e in ref.read(pluginStoreProvider).unreadable.entries) {
      out['插件 ${e.key}'] = e.value;
    }
  } on UnimplementedError {
    // 测试里没有插件仓库
  }
  return out;
}

class _Row extends StatelessWidget {
  const _Row({required this.lead, required this.title, this.sub, this.trailing, this.onTap, this.enabled = true});
  final Widget lead;
  final String title;
  final String? sub;
  final Widget? trailing;
  final VoidCallback? onTap;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: enabled ? Colors.transparent : Tok.of(context).fill2,
      child: SheetListRow(
        leading: lead,
        title: title,
        subtitle: sub,
        trailing: trailing,
        onTap: onTap,
        chevron: false,
        enabled: enabled,
      ),
    );
  }
}

/// 左滑删除，删完可撤销（和对话列表一样）。
Widget _group(
  BuildContext context,
  List<Widget> rows, {
  double indent = Tok.rowInset + _skillIconTile + Tok.rowIconGap,
}) {
  final t = Tok.of(context);
  return ClipRRect(
    borderRadius: BorderRadius.circular(t.cardCorner),
    child: ColoredBox(
      color: t.card,
      child: Column(
        children: [
          for (var i = 0; i < rows.length; i++) ...[
            if (i > 0)
              Padding(
                padding: EdgeInsets.only(left: indent),
                child: Container(height: .5, color: t.sep),
              ),
            rows[i],
          ],
        ],
      ),
    ),
  );
}

Widget _foot(BuildContext context, String s) => Padding(
  padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
  child: Text(
    s,
    style: TextStyle(fontSize: Tok.captionSize, color: Tok.of(context).label3, height: 1.5),
  ),
);

// ───────────────────────── 主题 ─────────────────────────

Future<ThemePack> importAndApplyTheme(WidgetRef ref, Uint8List bytes) async {
  final store = ref.read(themeStoreProvider);
  final themes = ref.read(themesProvider.notifier);
  final settings = ref.read(settingsProvider.notifier);
  final p = await store.importZip(bytes);
  themes.refresh();
  settings.update(p.apply);
  return p;
}

// ───────────────────────── 技能与插件 ─────────────────────────

Future<void> showSkillSheet(BuildContext context) =>
    showAppSheet(context, (ctx, scroll) => _SkillSheet(scroll: scroll), size: .8);

/// 一次导入好几个时的提示：已导入 3 个：润色、翻译、总结（另有 1 个不是技能或插件，跳过了）
String importSummary(List<SkillPack> packs, int skipped) {
  final names = packs.take(4).map((p) => p.name).join('、');
  final more = packs.length > 4 ? ' 等' : '';
  final skip = skipped > 0 ? '\n另有 $skipped 个不是技能或插件，跳过了' : '';
  return '已导入 ${packs.length} 个：$names$more$skip';
}

void showSkillImportToast(BuildContext context, SkillPack p) => showToast(
  context,
  '已导入${p.isSkill ? '技能' : '插件'}「${p.name}」${p.promptTruncated ? '\n内容太长，只收了前面一部分' : ''}',
  action: '去看看',
  onAction: () => showSkillSheet(context),
);

class _SkillSheet extends ConsumerStatefulWidget {
  const _SkillSheet({required this.scroll});
  final ScrollController scroll;

  @override
  ConsumerState<_SkillSheet> createState() => _SkillSheetState();
}

class _SkillSheetState extends ConsumerState<_SkillSheet> {
  /// 收起来的板块（技能 / 插件）。多了才给小三角。
  final _folded = <String>{};

  // 选文件，或者粘贴文字（分身微信里的文件系统交不出来时，复制 SKILL.md 的文字也能导）
  Future<void> _import(BuildContext context, WidgetRef ref) async {
    final how = await showMenuSheet(context, [
      (Icons.folder_open_outlined, '选文件', 'file', false),
      (Icons.content_paste_rounded, '粘贴文字', 'paste', false),
    ]);
    if (!context.mounted) return;
    if (how == 'file') {
      final f = await pickOneFile(context);
      if (f == null || !context.mounted) return;
      await _importBytes(context, ref, f.bytes, f.name);
    } else if (how == 'paste') {
      final text = await _askPaste(context);
      if (text == null || !context.mounted) return;
      if (text.trim().length < 10) {
        showToast(context, '内容太短了，把技能的文字整段粘进来');
        return;
      }
      await _importBytes(context, ref, Uint8List.fromList(utf8.encode(text)), SkillStore.pastedFileName(text));
    }
  }

  Future<String?> _askPaste(BuildContext context) async {
    final clip = (await Clipboard.getData(Clipboard.kTextPlain))?.text ?? '';
    if (!context.mounted) return null;
    final ctl = TextEditingController(text: clip.trim().length >= 10 ? clip : '');
    final t = Tok.of(context);
    return showDialog<String>(
      context: context,
      builder: (ctx) => AppDialog(
        title: Text('粘贴技能', style: t.dialogTitleStyle),
        content: TextField(
          controller: ctl,
          autofocus: ctl.text.isEmpty,
          minLines: 6,
          maxLines: 10,
          style: t.fieldStyle,
          decoration: fieldDeco(context, '把 SKILL.md 的文字粘贴到这里'),
        ),
        actions: [
          SecondaryButton(label: '取消', onTap: () => Navigator.pop(ctx)),
          PrimaryButton(label: '导入', onTap: () => Navigator.pop(ctx, ctl.text)),
        ],
      ),
    );
  }

  Future<void> _importBytes(BuildContext context, WidgetRef ref, Uint8List bytes, String name) async {
    try {
      if (await installPluginBytes(context, ref, bytes)) return;
      final r = await ref.read(skillStoreProvider).importAll(bytes, name);
      ref.read(skillsProvider.notifier).refresh();
      if (!context.mounted) return;
      if (r.packs.length == 1 && r.skipped == 0) {
        final p = r.packs.single;
        final what = [if (p.isSkill) '技能', if (p.isPlugin) '${p.actions.length} 个快捷指令'].join('和');
        final note = p.promptTruncated ? '\n内容太长，只收了前面一部分' : '';
        showToast(context, '已导入「${p.name}」：$what$note');
      } else {
        showToast(context, importSummary(r.packs, r.skipped));
      }
    } on ExtError catch (e) {
      if (context.mounted) showToast(context, e.message);
    } catch (_) {
      if (context.mounted) showToast(context, '读不了这个文件');
    }
  }

  Future<void> _setEnabled(SkillPack p, bool on) async {
    try {
      await ref.read(skillStoreProvider).setEnabled(p.id, on);
      if (!mounted) return;
      ref.read(skillsProvider.notifier).refresh();
      showToast(context, on ? '已开启「${p.name}」' : '已关闭「${p.name}」');
    } catch (_) {
      if (mounted) showToast(context, '没改成功，再试一次');
    }
  }

  Future<void> _setGlobal(SkillPack p, bool on) async {
    try {
      await ref.read(skillStoreProvider).setGlobal(p.id, on);
      if (!mounted) return;
      ref.read(skillsProvider.notifier).refresh();
      showToast(context, on ? '「${p.name}」已设为全局，所有对话都会带上它' : '已取消「${p.name}」的全局');
    } catch (_) {
      if (mounted) showToast(context, '没改成功，再试一次');
    }
  }

  Future<void> _delete(SkillPack p) async {
    final done = ref.read(skillStoreProvider).remove(p.id);
    ref.read(skillsProvider.notifier).refresh();
    await done;
    if (!mounted) return;
    showToast(
      context,
      '已删除「${p.name}」',
      action: '撤销',
      onAction: () async {
        await ref.read(skillStoreProvider).undoRemove(p);
        ref.read(skillsProvider.notifier).refresh();
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final packs = ref.watch(skillsProvider).values.toList();
    final skills = packs.where((p) => p.isSkill).toList();
    final plugins = packs.where((p) => !p.isSkill).toList();

    Widget lead(IconData icon) => Container(
      width: _skillIconTile,
      height: _skillIconTile,
      decoration: BoxDecoration(color: t.fill2, borderRadius: BorderRadius.circular(t.controlCorner)),
      child: Icon(icon, size: Tok.rowIconSize, color: t.label2),
    );

    // 往左或往右滑：开启 / 关闭、删除（删完能撤销）
    Widget item(SkillPack p) => SwipeActions(
      key: ValueKey('skill-${p.id}-${p.enabled}-${p.global}'),
      actions: [
        if (p.isSkill && p.enabled)
          SwipeAction(
            icon: p.global ? Icons.public_off_rounded : Icons.public_rounded,
            label: p.global ? '取消全局' : '设为全局',
            color: p.global ? t.label3 : t.accent,
            onTap: () => _setGlobal(p, !p.global),
          ),
        SwipeAction(
          icon: p.enabled ? Icons.pause_circle_outline_rounded : Icons.play_circle_outline_rounded,
          label: p.enabled ? '关闭' : '开启',
          color: p.enabled ? t.label3 : t.accent,
          onTap: () => _setEnabled(p, !p.enabled),
        ),
        SwipeAction(icon: Icons.delete_outline_rounded, label: '删除', color: t.seal, onTap: () => _delete(p)),
      ],
      child: _Row(
        lead: lead(p.isSkill ? Icons.auto_awesome_outlined : Icons.bolt_outlined),
        title: p.name,
        sub: p.isSkill
            ? [p.description, if (p.isPlugin) '另带 ${p.actions.length} 个快捷指令'].where((x) => x.isNotEmpty).join(' · ')
            : p.actions.map((a) => a.name).join('、'),
        enabled: p.enabled,
        trailing: !p.enabled
            ? Text(
                '已关闭',
                style: TextStyle(fontSize: Tok.captionSize, color: t.label3),
              )
            : p.global
            ? Text(
                '全局',
                style: TextStyle(fontSize: Tok.captionSize, color: t.accent),
              )
            : p.isSkill
            ? Icon(Icons.chevron_right_rounded, size: Tok.rowIconSize, color: t.label3)
            : null,
        onTap: () {
          if (!p.enabled) {
            showToast(context, '已关闭。滑一下这一行，点「开启」');
          } else if (p.isSkill) {
            Navigator.pop(context);
            ref.read(genProvider.notifier).startSkill(p);
          } else {
            showToast(context, '在对话输入框左边的 ＋ 里用');
          }
        },
      ),
    );

    // 板块标题：超过 3 个时右边给小三角，点标题收起 / 展开
    Widget section(String id, String title, int count) {
      final foldable = count > 3;
      final folded = foldable && _folded.contains(id);
      final label = Padding(
        padding: const EdgeInsets.fromLTRB(8, 20, 8, 8),
        child: Row(
          children: [
            Text(
              foldable ? '$title · $count' : title,
              style: TextStyle(fontSize: Tok.captionSize, color: t.label2),
            ),
            const Spacer(),
            if (foldable)
              AnimatedRotation(
                turns: folded ? -.25 : 0,
                duration: const Duration(milliseconds: 180),
                child: Icon(Icons.arrow_drop_down_rounded, size: 22, color: t.label3),
              ),
          ],
        ),
      );
      if (!foldable) return label;
      return Pressable(onTap: () => setState(() => folded ? _folded.remove(id) : _folded.add(id)), child: label);
    }

    bool open(String id, int count) => count <= 3 || !_folded.contains(id);

    return ListView(
      controller: widget.scroll,
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 32),
      children: [
        SheetHeader(
          horizontalPadding: 0,
          title: '技能与插件',
          trailing: [
            SecondaryButton(label: '导入', icon: Icons.file_download_outlined, onTap: () => _import(context, ref)),
          ],
        ),
        SheetSection(
          padding: 0,
          children: [
            SheetListRow(
              icon: Icons.auto_awesome_outlined,
              title: '和 AI 聊着做技能',
              subtitle: '说说想让它帮你做什么',
              onTap: () {
                Navigator.pop(context);
                ref.read(genProvider.notifier).startSkill(skillWizard);
              },
            ),
            SheetListRow(
              icon: Icons.construction_outlined,
              title: '让 AI 改造 Deeply',
              subtitle: '写插件、改界面、查卡顿，都可以直接说',
              onTap: () {
                Navigator.pop(context);
                ref.read(genProvider.notifier).startSkill(selfDevSkill);
              },
            ),
          ],
        ),
        section('skills', '技能', skills.length),
        if (open('skills', skills.length)) ...[
          _group(context, [
            if (skills.isEmpty)
              _Row(lead: lead(Icons.auto_awesome_outlined), title: '还没有', sub: '技能让它专门做一件事，比如写小红书文案、陪你练口语'),
            for (final p in skills) item(p),
          ]),
          _foot(context, '点一个技能，就用它开一段新对话。往左或往右滑，可以把它设为「全局」——所有对话都会自动带上它。'),
        ],
        // 快捷指令插件、内置功能、扩展插件合成一组「插件」（以前「扩展插件」单列一组，看着像重复）
        PluginListSection(
          header: section('plugins', '插件', plugins.length),
          leading: [if (open('plugins', plugins.length)) for (final p in plugins) item(p)],
          footer: '快捷指令插件在输入框的 ＋ 里，任何对话都能一键用，比如润色、翻译、总结上一条；内置功能可随时开关；'
              '扩展插件点开能看设置和权限。往左或往右滑一下，可以开启、关闭或删除，删完能撤销。',
        ),
        if (_unreadable(ref) case final broken when broken.isNotEmpty) ...[
          section('unreadable', '读不了的', broken.length),
          _group(context, [
            for (final MapEntry(key: name, value: why) in broken.entries)
              _Row(lead: lead(Icons.error_outline_rounded), title: name, sub: '文件还在，没有删。原因：$why'),
          ]),
          _foot(context, '多半是这个版本对格式检查更严了。可以把原文件发给作者，或者重新导入一份。'),
        ],
        _foot(
          context,
          '可以导入 zip、JSON 或 SKILL.md，zip 里有几个 JSON 就导入几个，也可以在微信里点文件，选「用其他应用打开」再选 Deeply（分身微信里的文件读不到时，可以复制技能文字，点「导入 › 粘贴文字」）。往左或往右滑一下，可以开启、关闭或删除，删完能撤销。',
        ),
        const CustomHint(what: '技能、插件或角色设定'),
      ],
    );
  }
}
