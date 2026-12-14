import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/settings.dart';
import '../image/image_store.dart';
import '../ext/skill_pack.dart';
import '../ext/theme_pack.dart';
import '../llm/key_detect.dart';
import '../llm/key_profiles.dart';
import '../llm/providers_table.dart';
import '../pets/pet_pack.dart';
import '../kernel/kernel.dart';
import '../kernel/memory_api.dart';
import '../kernel/builtin/memory_store.dart';
import '../memory/v3/legacy.dart';
import '../memory/v3/messages.dart';
import '../memory/v3/codec.dart' show LegacyMemoryImport;
import 'characters.dart';
import 'chat_store.dart';
import 'models.dart';

/// 备份：对话（连同发过的图片）、角色、人设、头像、站内画图、导入的宠物、外观设置打成一个 zip。
/// 钥匙不进备份（换手机要重新粘贴），免得备份文件被别人拿到就能花你的钱。
///
/// 打包和恢复都直接走文件：图片可能很多，整份备份不在内存里攒成一块字节。
/// 应用私有目录 images/ 下的文件（对话图片、画图结果、参考图）按相对路径进包，
/// 消息和画图记录里指向它们的绝对路径换成 [_imageMark] 开头的相对写法，恢复到哪台手机都能找回。
class Backup {
  Backup(this.ref);
  final Ref ref;

  static const _settingKeys = [
    'themeMode',
    'fontSize',
    'motion',
    'aurora',
    'palette',
    'finish',
    'themeId',
    'appearance',
    'petSize',
    'petQuiet',
    'petPerch',
    'petX',
    'petHiddenUntil',
    'petOn',
    'petId',
    'petLeft',
    'petY',
    'think',
    'model',
    'memoryOn',
    'knowledgeOn',
    'globalMemory',
    'aiDirectActions',
    'defaultChatId',
  ];

  static const _imageMark = 'backup:images/';

  /// 应用私有目录下放图片的文件夹（对话图片、画图结果、参考图都在这下面）。
  Directory get _imagesDir => Directory('${ref.read(characterFileProvider).dir.path}/images');

  /// 绝对路径在 images/ 下就换成相对写法；不在（比如外部地址）原样留着。
  String _portable(String path) {
    final root = _imagesDir.path.replaceAll('\\', '/');
    final p = path.replaceAll('\\', '/');
    return p.startsWith('$root/') ? '$_imageMark${p.substring(root.length + 1)}' : path;
  }

  /// [_portable] 的反向：相对写法换回这台手机上的绝对路径。
  String _local(String path) =>
      path.startsWith(_imageMark) ? '${_imagesDir.path}/${path.substring(_imageMark.length)}' : path;

  Map<String, dynamic> _chatJson(Chat chat, String Function(String) map) {
    final j = chatBackupJson(chat);
    for (final m in (j['messages'] as List? ?? const []).whereType<Map>()) {
      if (m['images'] case final List images) m['images'] = [for (final i in images) i is String ? map(i) : i];
    }
    return j;
  }

  /// 画图记录（imageHistory）和参考图（imageRefs）里也存着图片路径。
  String? _mapHistory(String? raw, String Function(String) map) {
    if (raw == null || raw.isEmpty) return raw;
    final list = jsonDecode(raw);
    if (list is! List) return raw;
    return jsonEncode([
      for (final e in list)
        if (e is Map) {...e, if (e['path'] is String) 'path': map(e['path'] as String)} else e,
    ]);
  }

  /// 把备份写到 [path]。边打包边写盘；中途出错会删掉写了一半的文件再把原错误抛出去。
  Future<void> exportTo(String path) async {
    final zip = ZipFileEncoder()..create(path);
    try {
      await _write(zip);
      await zip.close();
    } catch (_) {
      await zip.close().catchError((_) {});
      final f = File(path);
      if (f.existsSync()) f.deleteSync();
      rethrow;
    }
  }

  Future<void> _write(ZipFileEncoder zip) async {
    void addText(String name, String text) {
      final b = utf8.encode(text);
      zip.addArchiveFile(ArchiveFile(name, b.length, b));
    }

    final chats = ref.read(chatsProvider);
    final book = ref.read(bookProvider);
    addText(
      'key_profiles.json',
      jsonEncode([
        for (final profile in ref.read(keyProfilesProvider).profiles)
          if (profile.baseUrl.isNotEmpty)
            {'name': redactKeys(profile.name), 'baseUrl': profile.baseUrl, 'siteUrl': profile.siteUrl},
      ]),
    );
    addText('chats.json', jsonEncode([for (final c in chats) _chatJson(c, _portable)]));
    final memory = await _memoryStore();
    if (memory == null && ref.read(kernelProvider).isEnabled('builtin.memory.store')) {
      throw const FormatException('记忆存储暂不可用');
    }
    if (memory != null) {
      // memory.db 这一个包就是整个记忆库：档案分支树、记忆卡、章节、游标，
      // 以及图片记忆的附件字节（attachments 表）。导出 / 恢复都走这一条，不另开文件。
      final bytes = await memory.export();
      zip.addArchiveFile(ArchiveFile('memory.db', bytes.length, bytes));
    }
    addText(
      'characters.json',
      jsonEncode({
        'characters': book.characters.map((c) => c.toJson()..['avatar'] = _base(c.avatar)).toList(),
        'personas': book.personas.map((p) => p.toJson()).toList(),
        'defaultPersona': book.defaultPersona,
        'seeded': true,
      }),
    );
    for (final c in book.characters) {
      final p = c.avatar;
      if (p == null) continue;
      final f = File(p);
      if (f.existsSync()) await zip.addFile(f, 'avatars/${_base(p)}');
    }
    final wallpaper = ref.read(settingsProvider).appearance.wallpaper;
    // 导入的宠物、主题、技能：按文件夹原样放进去（回收站不放）
    for (final (name, dir) in [
      ('pets', ref.read(petStoreProvider).dir),
      ('themes', ref.read(themeStoreProvider).dir),
      ('wallpapers', ref.read(themeStoreProvider).wallpapers),
      ('skills', ref.read(skillStoreProvider).dir),
      ('images', _imagesDir),
    ]) {
      if (!dir.existsSync()) continue;
      for (final f in dir.listSync(recursive: true).whereType<File>()) {
        final rel = f.path.substring(dir.path.length + 1).replaceAll('\\', '/');
        if (rel.split('/').any((part) => part.startsWith('.'))) continue;
        if (name == 'wallpapers' && rel != wallpaper) continue;
        await zip.addFile(f, '$name/$rel');
      }
    }
    final prefs = ref.read(prefsProvider);
    addText(
      'settings.json',
      jsonEncode({
        for (final k in _settingKeys)
          if (prefs.get(k) != null) k: prefs.get(k),
        if (_mapHistory(prefs.getString(_imageHistoryKey), _portable) case final String h) _imageHistoryKey: h,
        if (prefs.getStringList(_imageRefsKey) case final List<String> refs) _imageRefsKey: [for (final r in refs) _portable(r)],
      }),
    );
    addText('backup.json', jsonEncode({'app': 'pocket-tavern', 'version': 2, 'at': DateTime.now().toIso8601String()}));
  }

  static const _imageHistoryKey = 'imageHistory';
  static const _imageRefsKey = 'imageRefs';

  /// 从备份文件恢复：按需逐个读包里的文件，不把整份备份读进内存。
  Future<(int, int)> restoreFile(String path) async {
    final input = InputFileStream(path);
    try {
      final Archive a;
      try {
        a = ZipDecoder().decodeStream(input);
      } catch (_) {
        throw const FormatException('这不是 Deeply 的备份文件');
      }
      return await _restore(a);
    } finally {
      await input.close();
    }
  }

  /// 从内存里的备份字节恢复（小包、测试用；界面走 [restoreFile]）。
  Future<(int, int)> restore(Uint8List bytes) async {
    final Archive a;
    try {
      a = ZipDecoder().decodeBytes(bytes);
    } catch (_) {
      throw const FormatException('这不是 Deeply 的备份文件');
    }
    return _restore(a);
  }

  /// 恢复，会替换现在的对话和角色。返回 (对话数, 角色数)。
  Future<(int, int)> _restore(Archive a) async {
    ArchiveFile? file(String n) => a.files.where((f) => f.isFile && f.name == n).firstOrNull;
    final meta = file('backup.json');
    if (meta == null || file('chats.json') == null) throw const FormatException('这不是 Deeply 的备份文件');
    final publicKeys = file('key_profiles.json');
    final profiles = publicKeys == null ? const [] : jsonDecode(utf8.decode(publicKeys.content as List<int>));
    final memoryFile = file('memory.db');
    final chats = (jsonDecode(utf8.decode(file('chats.json')!.content as List<int>)) as List)
        .map((j) => Chat.fromJson(_unmapChat((j as Map).cast<String, dynamic>())))
        .toList();
    final legacy = <String, String>{
      for (final name in legacyPrefs.values)
        if (file(name) case final ArchiveFile input) name: utf8.decode(input.content as List<int>),
    };
    final legacyTables = memoryFile == null && (legacy.isNotEmpty || (jsonDecode(utf8.decode(meta.content as List<int>)) as Map)['version'] == 1)
        ? mapLegacy(chats, legacy) : null;
    final store = await _memoryStore();
    if (memoryFile != null) {
      if (store == null) throw const FormatException('记忆存储暂不可用');
      await store.restore(memoryFile.content as List<int>);
    } else if (legacyTables != null && legacyTables.values.any((table) => table.isNotEmpty)) {
      if (store is! LegacyMemoryImport) throw const FormatException('当前记忆插件无法导入旧备份');
      await (store as LegacyMemoryImport).importLegacy(legacyTables, firstRun: false);
    }

    final cfile = ref.read(characterFileProvider);
    final avatarDir = cfile.avatarDir;
    await avatarDir.create(recursive: true);
    final safe = RegExp(r'^[\w\-. ]+$');
    for (final f in a.files.where((f) => f.isFile && f.name.startsWith('avatars/'))) {
      final n = f.name.substring('avatars/'.length);
      if (!safe.hasMatch(n)) continue;
      await File('${avatarDir.path}/$n').writeAsBytes(f.content as List<int>);
    }
    // 宠物、主题是「文件夹/文件」两层，技能是一层
    for (final (name, dir, depth) in [
      ('pets', ref.read(petStoreProvider).dir, 2),
      ('themes', ref.read(themeStoreProvider).dir, 2),
      ('wallpapers', ref.read(themeStoreProvider).wallpapers, 1),
      ('skills', ref.read(skillStoreProvider).dir, 1),
      ('images', _imagesDir, 0),
    ]) {
      for (final f in a.files.where((f) => f.isFile && f.name.startsWith('$name/'))) {
        final parts = f.name.substring(name.length + 1).split('/');
        // depth 0 = 层数不限（images/ 下有 gen/、refs/ 等子目录）
        if ((depth != 0 && parts.length != depth) || !parts.every((part) => safe.hasMatch(part) && !part.startsWith('.'))) continue;
        final out = File('${dir.path}/${parts.join('/')}');
        await out.parent.create(recursive: true);
        await out.writeAsBytes(f.content as List<int>);
      }
    }
    await ref.read(themeStoreProvider).reload();
    await ref.read(skillStoreProvider).reload();
    ref.read(themesProvider.notifier).refresh();
    ref.read(skillsProvider.notifier).refresh();

    var nChars = 0;
    final cj = file('characters.json');
    if (cj != null) {
      final j = jsonDecode(utf8.decode(cj.content as List<int>)) as Map<String, dynamic>;
      final chars = ((j['characters'] as List?) ?? const []).map((x) {
        final m = (x as Map).cast<String, dynamic>();
        final av = m['avatar'] as String?;
        m['avatar'] = av == null ? null : '${avatarDir.path}/$av';
        return Character.fromJson(m);
      }).toList();
      if (!chars.any((c) => c.kind == 'companion')) chars.insert(0, defaultCompanion());
      nChars = chars.where((c) => !c.builtin).length;
      ref
          .read(bookProvider.notifier)
          .replace(
            CharacterBook(
              characters: chars,
              personas: ((j['personas'] as List?) ?? const [])
                  .map((x) => Persona.fromJson((x as Map).cast<String, dynamic>()))
                  .toList(),
              defaultPersona: j['defaultPersona'] as String?,
            ),
          );
    }
    ref.read(chatsProvider.notifier).replaceAll(chats);
    await ref.read(chatsProvider.notifier).checkpoint();
    if (store != null) {
      for (final chat in chats) {
        await store.indexMessages(chat.id, memoryIndex(chat));
      }
    }

    if (profiles is List && profiles.isNotEmpty) {
      await ref.read(keyProfilesProvider.notifier).change((current) {
        final merged = [...current.profiles];
        for (final item in profiles.whereType<Map>()) {
          final name = item['name'];
          final address = item['baseUrl'];
          if (name is! String || name.trim().isEmpty || address is! String) continue;
          final base = normalizeKeyBase(address);
          if (base == null || merged.any((p) => p.baseUrl == base && p.name == name)) continue;
          final site = item['siteUrl'];
          final provider = keyPlatforms.entries.where((entry) => entry.value.baseUrl == base).firstOrNull?.key;
          merged.add(
            KeyProfile(
              id: newId(),
              name: redactKeys(name),
              baseUrl: base,
              createdAt: DateTime.now(),
              provider: provider ?? 'compatible',
              siteUrl: (site is String ? keyEndpoint(site)?.toString() : null) ??
                  defaultKeySite(provider ?? 'compatible', base),
            ),
          );
        }
        return ((profiles: merged, active: current.active), null);
      });
    }

    final sj = file('settings.json');
    if (sj != null) {
      final prefs = ref.read(prefsProvider);
      final m = jsonDecode(utf8.decode(sj.content as List<int>)) as Map<String, dynamic>;
      if (!m.containsKey('appearance')) await prefs.remove('appearance');
      if (_mapHistory(m[_imageHistoryKey] as String?, _local) case final String h) await prefs.setString(_imageHistoryKey, h);
      if (m[_imageRefsKey] case final List refs) {
        await prefs.setStringList(_imageRefsKey, [for (final r in refs.whereType<String>()) _local(r)]);
      }
      if (m.containsKey(_imageHistoryKey) || m.containsKey(_imageRefsKey)) ref.invalidate(imageStudioProvider);
      for (final e in m.entries) {
        if (!_settingKeys.contains(e.key)) continue;
        final v = e.value;
        if (v is bool) await prefs.setBool(e.key, v);
        if (v is int) await prefs.setInt(e.key, v);
        if (v is double) await prefs.setDouble(e.key, v);
        if (v is String) await prefs.setString(e.key, v);
      }
      ref.invalidate(settingsProvider);
    }
    ref.invalidate(petListProvider);
    return (chats.length, nChars);
  }

  Future<MemoryStore?> _memoryStore() async {
    final kernel = ref.read(kernelProvider);
    final active = kernel.caps.get<MemoryStore>(MemCap.store);
    if (active != null || !kernel.isEnabled('builtin.memory.store')) return active;
    await ref.read(nativeMemoryStoreProvider.future);
    return kernel.caps.get<MemoryStore>(MemCap.store);
  }

  Map<String, dynamic> _unmapChat(Map<String, dynamic> j) {
    for (final m in (j['messages'] as List? ?? const []).whereType<Map>()) {
      if (m['images'] case final List images) m['images'] = [for (final i in images) i is String ? _local(i) : i];
    }
    return j;
  }

  static String? _base(String? p) => p?.split(RegExp(r'[\\/]')).last;
}

final backupProvider = Provider<Backup>(Backup.new);
