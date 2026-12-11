import '../plugins/plugin_ui.dart' show installPluginBytes;
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../characters/library_sheet.dart';
import '../core/app_icon.dart';
import '../core/settings.dart';
import '../core/widgets.dart';
import '../pets/pet_pack.dart';
import 'ext_sheets.dart';
import 'pack_files.dart';
import 'skill_pack.dart';

const _channel = MethodChannel('deeply/incoming');
const _unreadable = '这个文件 Deeply 读不了';
const _maxBytes = 30 * 1024 * 1024;

enum IncomingKind { skillMarkdown, skillJson, skillZip, theme, pet, card }

/// 按压缩包清单、文件签名和内容识别，分享方有时只会给一个通用文件名。
IncomingKind? detectIncomingKind(Uint8List bytes, String name) {
  final lower = name.toLowerCase();
  if (bytes.length >= 4 && const {0x504b0304, 0x504b0506}.contains(ByteData.sublistView(bytes).getUint32(0))) {
    final entries = ZipDirectory().headers(InputMemoryStream(bytes), files: false);
    final names = entries.map((f) => f.filename.split('/').last).toSet();
    if (names.any((n) => const {'skill.md', 'skill.json', 'plugin.json'}.contains(n.toLowerCase()))) {
      return IncomingKind.skillZip;
    }
    if (names.any((n) => n.toLowerCase() == 'theme.json')) {
      return IncomingKind.theme;
    }
    if (names.contains('pack.json')) return IncomingKind.pet;
    // 只有一个随便起名的 JSON：当插件 / 技能包
    if (names.any((n) => n.toLowerCase().endsWith('.json'))) return IncomingKind.skillZip;
    return null;
  }
  if (bytes.length > 8 && bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4e && bytes[3] == 0x47) {
    return IncomingKind.card;
  }
  final String text;
  try {
    text = utf8.decode(bytes).trim();
  } on FormatException {
    return null;
  }
  if (text.isEmpty) return null;
  if (lower.endsWith('.md')) return IncomingKind.skillMarkdown;
  if (text.startsWith('[')) return IncomingKind.skillJson; // 一组插件 / 技能
  if (!text.startsWith('{')) return null;
  final Map<String, dynamic> json;
  try {
    json = jsonDecode(text) as Map<String, dynamic>;
  } on FormatException {
    return null;
  }
  if (json['spec'] == 'chara_card_v2' || json['spec'] == 'chara_card_v3') {
    return IncomingKind.card;
  }
  if (lower == 'skill.json' ||
      lower == 'plugin.json' ||
      json['type'] == 'skill' ||
      json['type'] == 'plugin' ||
      json['prompt'] is String ||
      json['actions'] is List) {
    return IncomingKind.skillJson;
  }
  const cardFields = {
    'char_name',
    'description',
    'char_persona',
    'personality',
    'scenario',
    'world_scenario',
    'first_mes',
    'char_greeting',
    'mes_example',
    'example_dialogue',
    'system_prompt',
    'post_history_instructions',
  };
  if ((json['name'] is String || json['char_name'] is String) && json.keys.any(cardFields.contains)) {
    return IncomingKind.card;
  }
  return null;
}

/// 挂在首页路由下，首帧过后就有 Overlay 和 Navigator 可以用。
class IncomingImports extends ConsumerStatefulWidget {
  const IncomingImports({super.key, required this.child});
  final Widget child;

  @override
  ConsumerState<IncomingImports> createState() => _IncomingImportsState();
}

class _IncomingImportsState extends ConsumerState<IncomingImports> {
  bool _draining = false;
  bool _needsDrain = false;

  @override
  void initState() {
    super.initState();
    if (!Platform.isAndroid) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'pendingChanged') await _drain();
      });
      _drain();
      _syncAppIcon();
    });
  }

  /// 桌面图标以系统为准（恢复备份、重装后设置里的值可能和桌面不一致），首页标志跟着对齐。
  Future<void> _syncAppIcon() async {
    final now = await currentAppIcon();
    if (!mounted || now == null || ref.read(settingsProvider).appIcon == now) return;
    ref.read(settingsProvider.notifier).update((x) => x.copyWith(appIcon: now));
  }

  @override
  void dispose() {
    if (Platform.isAndroid) _channel.setMethodCallHandler(null);
    super.dispose();
  }

  Future<void> _drain() async {
    _needsDrain = true;
    if (_draining) return;
    _draining = true;
    try {
      while (mounted && _needsDrain) {
        _needsDrain = false;
        final items = await _channel.invokeListMethod<Map<Object?, Object?>>('getPending');
        for (final item in items ?? const <Map<Object?, Object?>>[]) {
          await _import(item);
        }
      }
    } on PlatformException {
      if (mounted) showToast(context, _unreadable);
    } on MissingPluginException {
      // 某些调试运行没有原生通道。
    } finally {
      _draining = false;
    }
  }

  Future<void> _import(Map<Object?, Object?> item) async {
    final path = item['path'];
    if (path is! String) {
      if (mounted) showToast(context, item['error'] as String? ?? _unreadable);
      return;
    }
    final file = File(path);
    try {
      if (!mounted) return;
      if (await file.length() > _maxBytes) {
        throw const ExtError('文件太大了（超过 30 MB）');
      }
      final bytes = await file.readAsBytes();
      if (!mounted) return;
      final name = item['name'] as String;
      final kind = detectIncomingKind(bytes, name);
      if (kind == null) {
        showToast(context, _unreadable);
      } else {
        await importPackFile(context, ref, bytes, name, kind);
      }
    } on ExtError catch (e) {
      if (mounted) showToast(context, e.message);
    } catch (_) {
      if (mounted) showToast(context, _unreadable);
    } finally {
      try {
        await file.delete();
        await file.parent.delete();
      } on FileSystemException {
        // 缓存可能已被系统清理。
      }
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// 技能 / 插件 / 主题 / 宠物 / 角色卡：按类型导入并提示。微信「用其他应用打开」和输入框里附上的文件共用。
/// 出错抛 [ExtError]，由调用方提示。
Future<void> importPackFile(
  BuildContext context,
  WidgetRef ref,
  Uint8List bytes,
  String name,
  IncomingKind kind,
) async {
  switch (kind) {
    case IncomingKind.skillMarkdown:
    case IncomingKind.skillJson:
    case IncomingKind.skillZip:
      // 带 "api" 的 plugin.json：运行时插件，征求权限后安装
      if (kind == IncomingKind.skillZip && await installPluginBytes(context, ref, bytes)) return;
      if (!context.mounted) return;
      final extension = switch (kind) {
        IncomingKind.skillMarkdown => '.md',
        IncomingKind.skillJson => '.json',
        _ => '.zip',
      };
      final importName = name.toLowerCase().endsWith(extension) ? name : '$name$extension';
      final r = await ref.read(skillStoreProvider).importAll(bytes, importName);
      if (!context.mounted) return;
      ref.read(skillsProvider.notifier).refresh();
      if (r.packs.length == 1 && r.skipped == 0) {
        showSkillImportToast(context, r.packs.single);
      } else {
        showToast(context, importSummary(r.packs, r.skipped), action: '去看看', onAction: () => showSkillSheet(context));
      }
    case IncomingKind.theme:
      final pack = await importAndApplyTheme(ref, bytes);
      if (context.mounted) showToast(context, '已导入并换上「${pack.name}」');
    case IncomingKind.pet:
      final pack = await ref.read(petStoreProvider).importZip(bytes);
      if (!context.mounted) return;
      ref.invalidate(petListProvider);
      ref.invalidate(petPackProvider(pack.id));
      final missing = pack.missing.map((a) => actionNames[a] ?? a).join('、');
      showToast(context, pack.missing.isEmpty ? '已导入 ${pack.name}' : '已导入 ${pack.name}，缺：$missing（会用发呆代替）');
    case IncomingKind.card:
      final card = await saveImportedCard(ref, bytes, name);
      if (context.mounted) showToast(context, '已导入角色「${card.name}」');
  }
}

/// 给人看的类型名。
String incomingKindName(IncomingKind k) => switch (k) {
  IncomingKind.skillMarkdown || IncomingKind.skillJson || IncomingKind.skillZip => '技能或插件',
  IncomingKind.theme => '主题包',
  IncomingKind.pet => '宠物包',
  IncomingKind.card => '角色卡',
};
