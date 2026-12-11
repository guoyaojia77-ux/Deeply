import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'widgets.dart';

const _channel = MethodChannel('deeply/incoming');

class PickedDocument {
  const PickedDocument._(this.name, {this.read, this.error, this._cache});

  final String name;
  final Future<Uint8List> Function()? read;
  final String? error;
  final File? _cache;

  Future<void> discardCache() async {
    if (_cache case final file?) await _discardCache(file);
  }
}

/// 安卓单个 data 和多个 clipData 都由原生端统一成列表。
@visibleForTesting
List<PickedDocument> parsePickedFiles(List<Object?> items) => [
  for (final item in items)
    if (item case {'path': final String path, 'name': final String name})
      PickedDocument._(name, read: File(path).readAsBytes, cache: File(path))
    else if (item case {'error': final String error, 'name': final String name})
      PickedDocument._(name, error: error)
    else
      const PickedDocument._('文件', error: '读不了这个文件'),
];

/// 按选择器的顺序返回结果。聊天按名额逐个读取，缓存由调用方清理。
Future<List<PickedDocument>> pickManyFiles(BuildContext context) async {
  try {
    if (Platform.isAndroid) {
      return parsePickedFiles(await _channel.invokeListMethod<Object?>('pickMany') ?? []);
    }
    // file_picker 13 把多选和单选拆成了 pickFiles 和 pickFile。
    return [for (final file in await FilePicker.pickFiles()) PickedDocument._(file.name, read: file.readAsBytes)];
  } catch (_) {
    if (context.mounted) showToast(context, '打不开文件选择器');
    return [];
  }
}

/// 选一个文件并读出来（技能、主题、宠物包、角色卡用）。取消返回 null。
///
/// 安卓上自己开系统选择器、自己读：分身微信等别的空间里的文件，
/// 第三方选择插件读不到时会悄悄返回空，用户就觉得「点了没反应」。
/// 读不了时这里会明确提示原因。
Future<({Uint8List bytes, String name})?> pickOneFile(BuildContext context) async {
  if (!Platform.isAndroid) {
    final files = await FilePicker.pickFiles();
    if (files.isEmpty) return null;
    return (bytes: await files.first.readAsBytes(), name: files.first.name);
  }
  final Map<Object?, Object?>? r;
  try {
    r = await _channel.invokeMapMethod<Object?, Object?>('pick');
  } on PlatformException {
    if (context.mounted) showToast(context, '打不开文件选择器');
    return null;
  }
  if (r == null) return null;
  final path = r['path'];
  if (path is! String) {
    if (context.mounted) showToast(context, '${r['error'] ?? '读不了这个文件'}');
    return null;
  }
  final file = File(path);
  try {
    return (bytes: await file.readAsBytes(), name: '${r['name'] ?? file.uri.pathSegments.last}');
  } finally {
    await _discardCache(file);
  }
}

Future<void> _discardCache(File file) async {
  try {
    await file.delete();
    await file.parent.delete();
  } on FileSystemException {
    // 缓存可能已被系统清理
  }
}
