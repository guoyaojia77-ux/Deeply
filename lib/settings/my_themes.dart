import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/page_backdrop.dart';
import '../core/pick_file.dart';
import '../core/settings.dart';
import '../core/sheet.dart';
import '../core/tokens.dart';
import '../core/widgets.dart';
import '../ext/ext_sheets.dart';
import '../ext/pack_files.dart';
import '../ext/theme_pack.dart';

class MyThemes extends ConsumerWidget {
  const MyThemes({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Tok.of(context);
    final packs = ref.watch(themesProvider);
    final s = ref.watch(settingsProvider);

    return SheetSection(
      title: '我的主题',
      foot: packs.isEmpty ? null : '左滑删除，长按重命名。',
      padding: 0,
      children: [
        SheetListRow(title: '存为我的主题', icon: Icons.bookmark_add_outlined, onTap: () => _save(context, ref)),
        _divider(t),
        SheetListRow(title: '导入', icon: Icons.file_download_outlined, onTap: () => _import(context, ref)),
        for (final pack in packs.values) ...[
          _divider(t),
          Dismissible(
            key: ValueKey(pack.id),
            direction: DismissDirection.endToStart,
            background: ColoredBox(
              color: t.seal,
              child: const Align(
                alignment: Alignment.centerRight,
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: 16),
                  child: Icon(Icons.delete_outline_rounded, color: Tok.white),
                ),
              ),
            ),
            confirmDismiss: (_) async {
              await _delete(context, ref, pack);
              return false;
            },
            child: GestureDetector(
              onLongPress: () => _rename(context, ref, pack),
              child: SheetListRow(
                title: pack.name,
                subtitle: pack.author.isEmpty ? null : pack.author,
                leading: _ThemeThumbnail(pack),
                selected: s.themeId == pack.id,
                onTap: () => ref.read(settingsProvider.notifier).update(pack.apply),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (s.themeId == pack.id) Icon(Icons.check_rounded, color: t.accent, size: Tok.rowIconSize),
                    CircleBtn(icon: Icons.share_outlined, tooltip: '分享', onTap: () => _share(context, ref, pack)),
                  ],
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _divider(Tok t) => Divider(height: .5, thickness: .5, indent: 64, color: t.sep);

  Future<void> _save(BuildContext context, WidgetRef ref) async {
    final name = await _askName(context, '存为我的主题');
    if (name == null || !context.mounted) return;
    final store = ref.read(themeStoreProvider);
    final packs = ref.read(themesProvider);
    final state = ref.read(settingsProvider);
    final themes = ref.read(themesProvider.notifier);
    final file = state.appearance.wallpaper;
    final path = file.isEmpty ? null : store.wallpaperFile(file).path;
    // 固定色槽保留原本的强调色。自定义强调色和跟随壁纸分别写入设置。
    final base = state.copyWith(
      appearance: state.appearance.copyWith(wallpaperOn: true, followWallpaper: false, resetAccent: true),
    );
    try {
      await store.saveLook(
        name,
        state,
        Tok.forSettings(base, packs, dark: false, wallpaper: path).asScheme(),
        Tok.forSettings(base, packs, dark: true, wallpaper: path).asScheme(),
      );
      themes.refresh();
      if (context.mounted) showToast(context, '已保存「$name」');
    } catch (_) {
      if (context.mounted) showToast(context, '没能保存主题');
    }
  }

  Future<void> _import(BuildContext context, WidgetRef ref) async {
    try {
      final file = await pickOneFile(context);
      if (file == null || !context.mounted) return;
      final p = await importAndApplyTheme(ref, file.bytes);
      if (context.mounted) showToast(context, '已导入并换上「${p.name}」');
    } on ExtError catch (e) {
      if (context.mounted) showToast(context, e.message);
    } catch (_) {
      if (context.mounted) showToast(context, '读不了这个文件');
    }
  }

  Future<void> _rename(BuildContext context, WidgetRef ref, ThemePack pack) async {
    final name = await _askName(context, '重命名', initial: pack.name);
    if (name == null || name == pack.name || !context.mounted) return;
    final store = ref.read(themeStoreProvider);
    final themes = ref.read(themesProvider.notifier);
    try {
      await store.rename(pack.id, name);
      themes.refresh();
    } catch (_) {
      if (context.mounted) showToast(context, '没能重命名主题');
    }
  }

  Future<void> _delete(BuildContext context, WidgetRef ref, ThemePack pack) async {
    final container = ProviderScope.containerOf(context, listen: false);
    final store = ref.read(themeStoreProvider);
    final themes = ref.read(themesProvider.notifier);
    final settings = ref.read(settingsProvider.notifier);
    try {
      await store.remove(pack.id);
      themes.refresh();
      final previous = container.read(settingsProvider);
      final wasActive = previous.themeId == pack.id;
      if (wasActive) settings.update((x) => x.copyWith(themeId: ''));
      final after = container.read(settingsProvider);
      if (!context.mounted) return;
      showToast(
        context,
        '已删除「${pack.name}」',
        action: '撤销',
        onAction: () async {
          await store.undoRemove(pack.id);
          themes.refresh();
          if (wasActive && identical(after, container.read(settingsProvider))) {
            settings.update((x) => x.copyWith(themeId: pack.id));
          }
        },
      );
    } catch (_) {
      if (context.mounted) showToast(context, '没能删除主题');
    }
  }

  Future<void> _share(BuildContext context, WidgetRef ref, ThemePack pack) async {
    final store = ref.read(themeStoreProvider);
    try {
      final bytes = await store.exportZip(pack.id);
      final name = pack.name.replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1f]'), '_');
      final saved = await FilePicker.saveFile(fileName: 'Deeply-$name.zip', bytes: bytes, mimeType: 'application/zip');
      if (saved != null && context.mounted) showToast(context, '已导出');
    } catch (_) {
      if (context.mounted) showToast(context, '没能导出主题');
    }
  }
}

class _ThemeThumbnail extends StatelessWidget {
  const _ThemeThumbnail(this.pack);
  final ThemePack pack;

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final settings = pack.apply(const AppSettings());
    final tokens = Tok.forSettings(settings, {pack.id: pack}, dark: t.dark);
    return ClipRRect(
      borderRadius: BorderRadius.circular(t.controlCorner),
      child: SizedBox(
        width: 36,
        height: 36,
        child: Stack(
          fit: StackFit.expand,
          children: [
            PageBackdrop(tokens: tokens),
            Positioned(
              left: 6,
              bottom: 6,
              child: Container(
                width: 12,
                height: 12,
                decoration: BoxDecoration(color: tokens.accent, shape: BoxShape.circle),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

Future<String?> _askName(BuildContext context, String title, {String initial = ''}) =>
    showDialog<String>(context: context, builder: (_) => _NameDialog(title, initial));

class _NameDialog extends StatefulWidget {
  const _NameDialog(this.title, this.initial);
  final String title, initial;

  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final _name = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    void submit() {
      final text = _name.text.trim();
      if (text.isNotEmpty) Navigator.pop(context, text);
    }

    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(t.cardCorner)),
      backgroundColor: t.card,
      title: Text(widget.title, style: t.dialogTitleStyle),
      content: TextField(
        controller: _name,
        autofocus: true,
        maxLength: 64,
        textInputAction: TextInputAction.done,
        style: t.fieldStyle,
        decoration: fieldDeco(context, '主题名字'),
        onChanged: (_) => setState(() {}),
        onSubmitted: (_) => submit(),
      ),
      actions: [
        SecondaryButton(label: '取消', onTap: () => Navigator.pop(context)),
        PrimaryButton(label: '保存', onTap: _name.text.trim().isEmpty ? null : submit),
      ],
    );
  }
}
