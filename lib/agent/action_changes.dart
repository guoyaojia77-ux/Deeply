import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/config.dart';
import '../core/settings.dart';
import '../data/characters.dart';
import '../data/chat_store.dart';
import '../data/models.dart';
import '../ext/skill_pack.dart';
import '../ext/theme_pack.dart';
import '../llm/key_profiles.dart';
import '../kernel/kernel.dart';
import '../kernel/memory_api.dart';
import '../memory/v3/codec.dart' as mem;
import '../memory/v3/consolidate.dart';
import '../plugins/host.dart';
import '../plugins/manifest.dart';
import '../plugins/store.dart';
import 'action_settings.dart';

typedef Json = Map<String, dynamic>;

class ActionChange {
  ActionChange(this.domain, this.id, this.before, this.after);
  final String domain, id;
  final Object? before, after;

  Json toJson() => {'domain': domain, 'id': id, 'before': before, 'after': after};
  factory ActionChange.fromJson(Json json) =>
      ActionChange(json['domain'] as String, json['id'] as String, json['before'], json['after']);
}

const _timestamps = {'createdAt', 'updatedAt', 'updated', 'at'};

/// 主题改动的值里附带「包内文件名 → 图片指纹」的那个键：写主题时按指纹从 [themeImageStage] 取图打进主题包；
/// 读回当前主题时按包里图片算同样的指纹，所以撤销时前后能比对上。图片字节本身不进操作记录。
const themeFilesKey = '_files';

/// AI 做主题背景用的图先存一份在这里，文件名是指纹（换了原图也不影响撤销 / 重做）。
Directory themeImageStage(Ref ref) => Directory('${ref.read(characterFileProvider).dir.path}/images/theme');

/// 图片指纹：字节数 + FNV-1a 32 位。只用来认出「是不是同一张图」，不做安全用途。
String themeImageKey(List<int> bytes) {
  var h = 0x811c9dc5;
  for (final b in bytes) {
    h = ((h ^ b) * 0x01000193) & 0xffffffff;
  }
  return '${bytes.length}-${h.toRadixString(16).padLeft(8, '0')}';
}

bool sameActionValue(Object? a, Object? b) {
  if (a is Map && b is Map) {
    return {...a.keys, ...b.keys}.every(
      (key) => _timestamps.contains(key) || sameActionValue(a[key], b[key]),
    );
  }
  if (a is List && b is List) {
    final left = _itemsById(a);
    final right = _itemsById(b);
    if (left != null && right != null) {
      return left.length == right.length && left.keys.every((id) => sameActionValue(left[id], right[id]));
    }
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!sameActionValue(a[i], b[i])) return false;
    }
    return true;
  }
  return a == b;
}

Map<String, Object?>? _itemsById(List items) {
  final indexed = <String, Object?>{};
  for (final item in items) {
    final id = item is Map ? item['id'] : item;
    if (id is! String || indexed.containsKey(id)) return null;
    indexed[id] = item;
  }
  return indexed;
}

/// Revert the fields or entries changed by this operation in the live value.
Object? restoreActionValue(Object? current, Object? after, Object? before, {required bool allowRestored}) {
  if (sameActionValue(after, before)) return current;
  if (allowRestored && sameActionValue(current, before)) return current;
  if (current is Map<String, dynamic> && after is Map && before is Map) {
    final restored = {...current};
    for (final key in {...after.keys, ...before.keys}.cast<String>()) {
      if (_timestamps.contains(key) || sameActionValue(after[key], before[key])) continue;
      final value = restoreActionValue(current[key], after[key], before[key], allowRestored: allowRestored);
      if (value == null && !before.containsKey(key)) {
        restored.remove(key);
      } else {
        restored[key] = value;
      }
    }
    return restored;
  }
  if (current is List && after is List && before is List) {
    final live = _itemsById(current);
    final applied = _itemsById(after);
    final saved = _itemsById(before);
    if (live != null && applied != null && saved != null) {
      final restored = {...live};
      for (final id in {...applied.keys, ...saved.keys}) {
        final value = restoreActionValue(live[id], applied[id], saved[id], allowRestored: allowRestored);
        if (value == null) {
          restored.remove(id);
        } else {
          restored[id] = value;
        }
      }
      final order = live.keys.where(restored.containsKey).toList();
      for (final key in saved.keys.toList().reversed) {
        if (!restored.containsKey(key) || order.contains(key)) continue;
        final next = saved.keys.skipWhile((id) => id != key).skip(1).where(order.contains).firstOrNull;
        order.insert(next == null ? order.length : order.indexOf(next), key);
      }
      return [for (final key in order) restored[key]];
    }
  }
  if (sameActionValue(current, after)) return before;
  throw const FormatException('这项内容后来改过，暂时撤销不了');
}

/// Maps persisted changes back to their existing stores. Chat edits use
/// individual fields so undo never replaces messages added afterwards.
class ActionChanges {
  ActionChanges(this.ref);
  final Ref ref;

  ChatsNotifier get chats => ref.read(chatsProvider.notifier);
  BookNotifier get book => ref.read(bookProvider.notifier);
  KeyProfilesNotifier get keys => ref.read(keyProfilesProvider.notifier);

  MemoryStore get memory => ref.read(kernelProvider).caps.get<MemoryStore>(MemCap.store) ??
      (throw const FormatException('记忆存储暂不可用'));

  ActionChange memoryChange(List<MemoryOp> ops, {Library? library, String? archiveLibraryId,
      String? chatId, List<String>? libraryIds}) => ActionChange('memoryCommit', newId(), null, {
    'ops': [for (final op in ops) op.toJson()], 'library': library?.toJson(),
    'archiveLibraryId': archiveLibraryId, 'chatId': chatId, 'libraryIds': libraryIds,
  });

  mem.MemoryActionJournal get _journal {
    final store = memory;
    if (store is mem.MemoryActionJournal) return store as mem.MemoryActionJournal;
    throw const FormatException('当前记忆插件不支持操作卡回执');
  }

  Future<void> applyMemoryChange(ActionChange change) async {
    final data = mem.object(change.after);
    final ops = [for (final op in data['ops'] as List) decodeOp(mem.object(op))];
    if (ops.isEmpty && data['library'] == null && data['archiveLibraryId'] == null && data['libraryIds'] == null) return;
    if (data['library'] == null && data['archiveLibraryId'] == null && data['libraryIds'] == null) {
      final store = memory;
      final saved = await store.receipt(change.id);
      if (saved != null) {
        final rejected = saved['rejected'];
        if (rejected is List && rejected.isNotEmpty) {
          throw FormatException(mem.object(rejected.first)['reason'] as String);
        }
        return;
      }
      final result = await store.commit(ops, origin: 'user', receiptKey: change.id, receipt: {'actionId': change.id});
      if (result.rejected.isNotEmpty) throw FormatException(result.rejected.first.reason);
      return;
    }
    await _journal.commitAction(change.id, ops,
      library: data['library'] == null ? null : mem.decodeLibrary(mem.object(data['library'])),
      archiveLibraryId: data['archiveLibraryId'] as String?, chatId: data['chatId'] as String?,
      libraryIds: (data['libraryIds'] as List?)?.cast<String>());
  }

  Future<void> undoMemoryChange(ActionChange change) async {
    final data = mem.object(change.after);
    final store = memory;
    final bool complete;
    if (data['library'] != null || data['archiveLibraryId'] != null || data['libraryIds'] != null) {
      complete = await _journal.undoAction(change.id);
    } else {
      final receipt = await store.receipt(change.id);
      final token = receipt?['token'] as String?;
      if (receipt != null && !receipt.containsKey('token')) {
        throw const FormatException('记忆回执没有撤销信息');
      }
      complete = token == null || await store.undo(token);
    }
    if (!complete) throw const FormatException('这项内容后来改过，暂时撤销不了');
  }

  ActionChange change(String domain, String id, Object? after) =>
      ActionChange(domain, id, _copy(read(domain, id)), _copy(after));

  Object? _copy(Object? value) => jsonDecode(jsonEncode(value));

  Object? read(String domain, String id) {
    final (chatId, field) = domain == 'chatField' ? _chatField(id) : ('', '');
    final chat = domain == 'chatField' ? chats.byId(chatId) : null;
    return switch (domain) {
      'settings' => actionSettings(ref.read(settingsProvider))[id],
      'palette' => ref.read(settingsProvider).palette.name,
      'pack' => ref.read(skillsProvider)[id]?.toJson(),
      'character' => book.char(id)?.toJson(),
      'persona' => book.persona(id)?.toJson(),
      'defaultPersona' => ref.read(bookProvider).defaultPersona,
      'chat' => chats.byId(id)?.toJson(),
      'chatField' => chat == null ? null : _readChatField(chat, field),
      'theme' => _themeManifest(id),
      'runtimePlugin' => _readRuntimePlugin(id),
      'keyProfile' => _publicProfile(id),
      'activeKey' => ref.read(keyProfilesProvider).active,
      'modelSource' => ref.read(endpointProvider).modelSource.name,
      _ => throw StateError('Unknown action domain $domain'),
    };
  }

  Future<void> write(ActionChange change, Object? value) async {
    final id = change.id;
    switch (change.domain) {
      case 'settings':
        ref.read(settingsProvider.notifier).update((s) => setActionSetting(s, id, value));
        final prefs = ref.read(prefsProvider);
        final saved = await switch (value) {
          final bool value => prefs.setBool(id, value),
          final int value => prefs.setInt(id, value),
          final double value => prefs.setDouble(id, value),
          final String value => prefs.setString(id, value),
          null => prefs.remove(id),
          _ => Future.value(false),
        };
        if (!saved) throw const FormatException('设置没存好，再试一次');
      case 'palette':
        final palette = Palette.values.byName(value as String);
        ref.read(settingsProvider.notifier).update((s) => s.copyWith(palette: palette));
        if (!await ref.read(prefsProvider).setString('palette', palette.name)) {
          throw const FormatException('设置没存好，再试一次');
        }
      case 'pack':
        final store = ref.read(skillStoreProvider);
        if (value == null) {
          await store.remove(id);
        } else {
          await store.undoRemove(SkillPack.fromJson(value as Json, id: id));
        }
        ref.read(skillsProvider.notifier).refresh();
      case 'character':
        if (value == null) {
          book.remove(id);
        } else {
          book.upsert(Character.fromJson(value as Json));
        }
        await book.checkpoint();
      case 'persona':
        if (value == null) {
          book.removePersona(id);
        } else {
          book.upsertPersona(Persona.fromJson(value as Json));
        }
        await book.checkpoint();
      case 'defaultPersona':
        book.setDefaultPersona(value as String?);
        await book.checkpoint();
      case 'chat':
        final old = chats.byId(id);
        if (value == null) {
          if (old != null) chats.remove(old);
        } else if (old == null) {
          chats.addAll([Chat.fromJson(value as Json)]);
        }
        await chats.checkpoint();
      case 'chatField':
        final (chatId, field) = _chatField(id);
        final chat = chats.byId(chatId);
        if (chat == null) throw const FormatException('找不到这段对话');
        _writeChatField(chat, field, value);
        chats.save(chat);
        await chats.checkpoint();
      case 'theme':
        final store = ref.read(themeStoreProvider);
        if (value == null) {
          await store.remove(id);
        } else {
          // themeFilesKey：包内文件名 → 图片指纹，按指纹取暂存的图一起打进主题包，不写进 theme.json。
          final manifest = Map<String, dynamic>.of(value as Json);
          final files = (manifest.remove(themeFilesKey) as Map?)?.cast<String, String>() ?? const {};
          final archive = Archive();
          final bytes = utf8.encode(jsonEncode(manifest));
          archive.addFile(ArchiveFile('theme.json', bytes.length, bytes));
          for (final MapEntry(key: name, value: key) in files.entries) {
            final image = File('${themeImageStage(ref).path}/$key.${name.split('.').last}');
            if (!image.existsSync()) throw FormatException('做背景的图片已经不在了：${image.path}');
            final data = image.readAsBytesSync();
            archive.addFile(ArchiveFile(name, data.length, data));
          }
          await store.importZip(Uint8List.fromList(ZipEncoder().encode(archive)));
        }
        ref.read(themesProvider.notifier).refresh();
      case 'runtimePlugin':
        await _writeRuntimePlugin(id, value);
      case 'keyProfile':
        final existing = ref.read(keyProfilesProvider).profiles.where((p) => p.id == id).firstOrNull;
        if (value == null) {
          if (existing?.keys.isNotEmpty == true) throw const FormatException('配置已添加钥匙，请先在设置里移除');
          await keys.remove(id);
        } else {
          await keys.put(KeyProfile.fromJson({...value as Json, 'keys': existing?.keys ?? const <String>[]}));
        }
      case 'activeKey':
        await keys.use(value as String?);
      case 'modelSource':
        await ref.read(endpointProvider.notifier).setModelSource(ModelSourceKind.values.byName(value as String));
      default:
        throw StateError('Unknown action domain ${change.domain}');
    }
  }

  Json? _themeManifest(String id) {
    final store = ref.read(themeStoreProvider);
    if (!store.packs.containsKey(id)) return null;
    final manifest = jsonDecode(File('${store.dir.path}/$id/theme.json').readAsStringSync()) as Json;
    final files = <String, String>{};
    for (final mode in ['light', 'dark']) {
      if (manifest[mode] case {'background': final String name}) {
        final image = File('${store.dir.path}/$id/$name');
        if (image.existsSync()) files[name] = themeImageKey(image.readAsBytesSync());
      }
    }
    return {...manifest, if (files.isNotEmpty) themeFilesKey: files};
  }

  Json? _readRuntimePlugin(String id) {
    final InstalledPlugin? plugin;
    try {
      plugin = ref.read(pluginHostProvider).plugins[id];
    } catch (_) {
      return null;
    }
    if (plugin == null) return null;
    final dir = Directory(plugin.dir);
    if (!dir.existsSync()) return null;
    final files = <String, String>{};
    final rootPath = dir.path.replaceAll('\\', '/');
    final entries = dir.listSync(recursive: true).whereType<File>().toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    for (final file in entries) {
      final norm = file.path.replaceAll('\\', '/');
      if (!norm.startsWith('$rootPath/')) continue;
      final rel = safePath(norm.substring(rootPath.length + 1));
      if (rel == null) continue;
      files[rel] = base64Encode(file.readAsBytesSync());
    }
    return {
      'id': plugin.id,
      'enabled': plugin.enabled,
      'granted': plugin.granted,
      'files': files,
    };
  }

  Future<void> _writeRuntimePlugin(String id, Object? value) async {
    final host = ref.read(pluginHostProvider.notifier);
    if (value == null) {
      await host.remove(id);
      return;
    }
    if (value is! Map) throw const FormatException('插件快照格式有误');
    final snap = Map<String, dynamic>.from(value);
    final enabled = snap['enabled'] != false;
    final rawFiles = snap['files'];
    if (rawFiles is! Map || rawFiles['plugin.json'] is! String) {
      throw const FormatException('插件包缺少 plugin.json');
    }
    final existing = _readRuntimePlugin(id);
    if (existing != null && sameActionValue(existing['files'], rawFiles)) {
      await host.setEnabled(id, enabled);
      return;
    }
    final files = <String, Uint8List>{};
    for (final entry in rawFiles.entries) {
      final rel = safePath('${entry.key}');
      if (rel == null || entry.value is! String) {
        throw FormatException('插件文件路径不合法：${entry.key}');
      }
      files[rel] = Uint8List.fromList(base64Decode(entry.value as String));
    }
    final manifestJson = jsonDecode(utf8.decode(files['plugin.json']!));
    if (manifestJson is! Map<String, dynamic>) throw const FormatException('plugin.json 格式有误');
    final manifest = PluginManifest.parse(manifestJson);
    final granted = snap['granted'] is List ? (snap['granted'] as List).whereType<String>().toList() : const <String>[];
    await host.install(PluginPackage(manifest, files), granted: granted);
    if (!enabled) await host.setEnabled(manifest.id, false);
  }

  Json? _publicProfile(String id) =>
      ref.read(keyProfilesProvider).profiles.where((p) => p.id == id).firstOrNull?.toJson()
        ?..remove('keys')
        ..remove('keyIds')
        ..remove('activeKeyIndex')
        ..remove('models');
}

(String, String) _chatField(String id) {
  final i = id.indexOf('/');
  return (id.substring(0, i), id.substring(i + 1));
}

Object? _readChatField(Chat chat, String field) => switch (field) {
  'alias' => chat.alias,
  'model' => chat.model,
  'personaId' => chat.personaId,
  _ => throw StateError('Unknown chat field $field'),
};

void _writeChatField(Chat chat, String field, Object? value) {
  switch (field) {
    case 'alias':
      chat.alias = value as String?;
    case 'model':
      chat.model = value as String;
    case 'personaId':
      chat.personaId = value as String?;
    default:
      throw StateError('Unknown chat field $field');
  }
}
