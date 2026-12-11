import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/sheet.dart';
import '../core/widgets.dart';
import '../kernel/kernel.dart';
import '../kernel/memory_api.dart';

typedef _QuarantineRow = ({String table, String id, String raw, String error});

final _quarantine = FutureProvider.autoDispose((ref) async {
  final kernel = ref.watch(kernelProvider);
  void refresh() => ref.invalidateSelf();
  kernel.caps.changes.addListener(refresh);
  ref.onDispose(() => kernel.caps.changes.removeListener(refresh));
  final store = kernel.caps.get<MemoryStore>(MemCap.store);
  final changes = store?.changes.listen((_) => refresh());
  if (changes != null) ref.onDispose(changes.cancel);
  return (store: store, rows: await store?.quarantined() ?? <_QuarantineRow>[]);
});

class MemoryRecoveryEntry extends ConsumerWidget {
  const MemoryRecoveryEntry({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = ref.watch(_quarantine);
    if (data.hasError) {
      return SheetSection(
        padding: 0,
        children: [
          SheetListRow(
            title: '没能读取隔离记录',
            subtitle: data.error.toString(),
            onTap: () => ref.invalidate(_quarantine),
          ),
        ],
      );
    }
    final loaded = data.value;
    if (loaded == null || loaded.rows.isEmpty) return const SizedBox.shrink();
    return SheetSection(
      padding: 0,
      children: [
        SheetListRow(
          icon: Icons.info_outline_rounded,
          title: '有 ${loaded.rows.length} 条记忆读不出来',
          onTap: () => showAppSheet(
            context,
            (context, scroll) => _RecoverySheet(scroll: scroll),
          ),
        ),
      ],
    );
  }
}

class _RecoverySheet extends ConsumerWidget {
  const _RecoverySheet({required this.scroll});
  final ScrollController scroll;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = ref.watch(_quarantine);
    final rows = data.value?.rows ?? const <_QuarantineRow>[];
    return ListView(
      controller: scroll,
      padding: const EdgeInsets.all(16),
      children: [
        SheetSection(
          title: '读不出来的记忆',
          padding: 0,
          children: [
            if (data.isLoading && rows.isEmpty)
              const SheetListRow(title: '正在读取…'),
            if (data.hasError)
              SheetListRow(title: '读取失败', subtitle: data.error.toString()),
            if (!data.isLoading && !data.hasError && rows.isEmpty)
              const SheetListRow(title: '没有隔离记录'),
            for (final row in rows)
              SheetListRow(
                title: row.id,
                subtitle: row.error,
                onTap: () => _showRow(context, data.value!.store!, row),
              ),
          ],
        ),
      ],
    );
  }
}

Future<void> _showRow(
  BuildContext context,
  MemoryStore store,
  _QuarantineRow row,
) => showAppSheet<void>(
  context,
  (context, scroll) => ListView(
    controller: scroll,
    padding: const EdgeInsets.all(16),
    children: [
      SheetSection(
        title: '隔离记录',
        children: [
          SelectableText(
            '${row.table} / ${row.id}\n${row.error}\n\n${row.raw}',
          ),
        ],
      ),
      SheetSection(
        padding: 0,
        children: [
          SheetListRow(
            icon: Icons.file_download_outlined,
            title: '导出',
            onTap: () async {
              try {
                final bytes = utf8.encode(
                  jsonEncode({
                    'table': row.table,
                    'id': row.id,
                    'error': row.error,
                    'raw': row.raw,
                  }),
                );
                final saved = await FilePicker.saveFile(
                  fileName: 'deeply-memory-recovery.json',
                  bytes: Uint8List.fromList(bytes),
                );
                if (saved != null && context.mounted) showToast(context, '已导出');
              } catch (error) {
                if (context.mounted) showToast(context, error.toString());
              }
            },
          ),
        ],
      ),
      SheetSection(
        children: [
          ArmButton(
            icon: Icons.delete_outline_rounded,
            label: '删除',
            armedLabel: '再点一次，永久删除',
            onConfirm: () async {
              try {
                await store.dropQuarantined(row.table, row.id);
                if (context.mounted) Navigator.pop(context);
              } catch (error) {
                if (context.mounted) showToast(context, error.toString());
              }
            },
          ),
        ],
      ),
    ],
  ),
);
