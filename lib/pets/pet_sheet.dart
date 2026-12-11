import '../core/pick_file.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/seg.dart';
import '../core/settings.dart';
import '../core/sheet.dart';
import '../core/tokens.dart';
import '../core/widgets.dart';
import '../settings/appearance_preview.dart';
import 'pet_pack.dart';
import 'pet_view.dart';

/// 宠物设置：开关、选一只、导入宠物包。
Future<void> showPetSheet(BuildContext context) =>
    showAppSheet(context, (ctx, scroll) => PetSheet(scroll: scroll), size: .8);

/// 导入宠物包 zip，成功返回 id。
Future<String?> importPetPack(BuildContext context) async {
  final container = ProviderScope.containerOf(context, listen: false);
  final f = await pickOneFile(context);
  if (f == null || !context.mounted) return null;
  try {
    final r = await container.read(petStoreProvider).importZip(f.bytes);
    container.invalidate(petListProvider);
    container.invalidate(petPackProvider(r.id));
    if (context.mounted) {
      final miss = r.missing.map((a) => actionNames[a] ?? a).join('、');
      showToast(context, r.missing.isEmpty ? '已导入 ${r.name}' : '已导入 ${r.name}，缺：$miss（会用发呆代替）');
    }
    return r.id;
  } on PackError catch (e) {
    if (context.mounted) showToast(context, e.message);
  } catch (_) {
    if (context.mounted) showToast(context, '读不了这个文件');
  }
  return null;
}

void hidePetForHour(BuildContext context, SettingsNotifier settings) {
  final until = DateTime.now().add(const Duration(hours: 1)).millisecondsSinceEpoch;
  settings.update((s) => s.copyWith(petHiddenUntil: until));
  showToast(
    context,
    '藏起来一小时',
    action: '撤销',
    onAction: () {
      settings.update((s) => s.petHiddenUntil == until ? s.copyWith(petHiddenUntil: 0) : s);
    },
  );
}

class PetSheet extends ConsumerWidget {
  const PetSheet({super.key, this.scroll, this.heading});
  final ScrollController? scroll;
  final Widget? heading;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Tok.of(context);
    final s = ref.watch(settingsProvider);
    final list = ref.watch(petListProvider).value ?? const [PetInfo('sisi', '思思', builtin: true)];
    final set = ref.read(settingsProvider.notifier);
    final pack = s.petOn && s.petId != 'sisi' ? ref.watch(petPackProvider(s.petId)).value : null;
    final about = [
      if (pack != null && pack.author.isNotEmpty) pack.author,
      if (pack != null && pack.description.isNotEmpty) pack.description,
    ].join(' · ');

    return ListView(
      controller: scroll,
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 32),
      children: [
        heading ?? const SheetHeader(horizontalPadding: 0, title: '宠物'),
        SheetSection(
          foot: [
            if (about.isNotEmpty) about,
            '长按导入的宠物可以删除。',
            '它会跟着聊天变化：思考、打字、答完开心、太久没人理就睡着。轻点逗它，拖动换位置，长按打开菜单。',
            '演故事时，角色设了「Q 版形象」就换成角色自己的形象，还会跟着剧情变心情。',
            '宠物包是一个 zip：里面有 pack.json 和每个动作的图片（兼容常见桌宠的格式）。',
          ].join('\n'),
          children: [
            GridView.count(
              crossAxisCount: 3,
              shrinkWrap: true,
              padding: EdgeInsets.zero,
              physics: const NeverScrollableScrollPhysics(),
              mainAxisSpacing: 12,
              crossAxisSpacing: 8,
              childAspectRatio: .74,
              children: [
                for (final p in list)
                  LayoutBuilder(
                    builder: (context, box) => PreviewChoice(
                      label: p.name,
                      aspectRatio: 1,
                      selected: s.petOn && s.petId == p.id,
                      onTap: () => set.update((x) => x.copyWith(petId: p.id, petOn: true, petHiddenUntil: 0)),
                      onLongPress: p.builtin ? null : () => _delete(context, ref, p),
                      preview: ColoredBox(
                        color: t.fill2,
                        child: Center(
                          child: PetView(
                            id: p.id,
                            act: 'idle',
                            height: box.maxWidth * .76,
                            motion: false,
                            dark: t.dark,
                          ),
                        ),
                      ),
                    ),
                  ),
                PreviewChoice(
                  label: '不显示',
                  aspectRatio: 1,
                  selected: !s.petOn,
                  onTap: () => set.update((x) => x.copyWith(petOn: false, petHiddenUntil: 0)),
                  preview: ColoredBox(
                    color: t.fill2,
                    child: Icon(Icons.visibility_off_outlined, color: t.label3),
                  ),
                ),
                PreviewChoice(
                  label: '导入',
                  aspectRatio: 1,
                  selected: false,
                  onTap: () async {
                    final id = await importPetPack(context);
                    if (id != null) set.update((x) => x.copyWith(petId: id, petOn: true, petHiddenUntil: 0));
                  },
                  preview: Icon(Icons.add_rounded, color: t.label2),
                ),
              ],
            ),
          ],
        ),
        SheetSection(
          padding: 0,
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '大小',
                    style: TextStyle(fontSize: Tok.bodySize, color: t.label),
                  ),
                  const SizedBox(height: 8),
                  Seg<PetSize>(
                    items: [for (final size in PetSize.values) (size, size.title)],
                    value: s.petSize,
                    onChanged: (v) => set.update((x) => x.copyWith(petSize: v)),
                  ),
                ],
              ),
            ),
            Divider(height: .5, thickness: .5, indent: 16, color: t.sep),
            SheetListRow(
              title: '安静模式',
              subtitle: '只做动作，不冒气泡和心心',
              trailing: AppSwitch(
                value: s.petQuiet,
                onChanged: (v) => set.update((x) => x.copyWith(petQuiet: v)),
              ),
            ),
          ],
        ),
        SheetSection(
          padding: 0,
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '位置',
                    style: TextStyle(fontSize: Tok.bodySize, color: t.label),
                  ),
                  const SizedBox(height: 8),
                  Seg<bool>(
                    items: const [(true, '趴在输入框上'), (false, '贴屏幕边')],
                    value: s.petPerch,
                    onChanged: (v) => set.update((x) => x.copyWith(petPerch: v)),
                  ),
                ],
              ),
            ),
            Divider(height: .5, thickness: .5, indent: 16, color: t.sep),
            SheetListRow(
              title: '藏起来 1 小时',
              enabled: s.petOn,
              chevron: false,
              onTap: s.petOn ? () => hidePetForHour(context, set) : null,
            ),
          ],
        ),
      ],
    );
  }

  Future<void> _delete(BuildContext context, WidgetRef ref, PetInfo pet) async {
    final t = Tok.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: t.card,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(t.cardCorner)),
        title: Text('删除「${pet.name}」？'),
        actions: [
          SecondaryButton(label: '取消', onTap: () => Navigator.pop(ctx)),
          SecondaryButton(label: '删除', onTap: () => Navigator.pop(ctx, true)),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    final container = ProviderScope.containerOf(context, listen: false);
    final store = ref.read(petStoreProvider);
    final set = ref.read(settingsProvider.notifier);
    void refresh() {
      container.invalidate(petListProvider);
      container.invalidate(petPackProvider(pet.id));
    }

    try {
      final token = await store.remove(pet.id);
      if (token == null) return;
      final previous = container.read(settingsProvider);
      refresh();
      if (previous.petId == pet.id) set.update((x) => x.copyWith(petId: 'sisi'));
      final after = container.read(settingsProvider);
      if (!context.mounted) return;
      showToast(
        context,
        '已删除 ${pet.name}',
        action: '撤销',
        onAction: () async {
          if (!await store.undoRemove(pet.id, token)) return;
          refresh();
          final current = container.read(settingsProvider);
          if (previous.petId == pet.id &&
              current.petId == after.petId &&
              current.petOn == after.petOn &&
              current.petHiddenUntil == after.petHiddenUntil) {
            set.update((x) => x.copyWith(petId: pet.id));
          }
        },
      );
    } catch (_) {
      if (context.mounted) showToast(context, '没能删除宠物');
    }
  }
}
