import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import '../core/appearance.dart';
import '../core/settings.dart';
import 'pack_files.dart';

/// 主题包：一套浅色 + 一套深色配色，可选一张背景图。纯数据，不含代码。
///
/// zip 里放 `theme.json`（和背景图，可选）：
/// ```json
/// { "type": "theme", "id": "haiyan", "name": "海盐", "author": "…",
///   "light": { "bg": "#F4F8FF", "card": "#FFFFFF", "fill": "#E3ECFB", "fill2": "#EDF3FD",
///              "label": "#14213D", "label2": "#5A6782", "label3": "#9AA6BD",
///              "accent": "#4D6BFE", "userBubble": "#E1E8FF",
///              "aurora": ["#9DB4FF", "#7FD3FF", "#C7B8FF"],
///              "background": "bg.jpg", "dim": 0.35 },
///   "dark": { …同上… },
///   "finish": "glass" }
/// ```
/// 只有 bg、label、accent 是必须的，其余缺了按同明暗的「墨」补齐；没写 dark 就用「墨」的深色配本包的点缀色。
class ThemePack {
  const ThemePack({
    required this.id,
    required this.name,
    required this.author,
    required this.light,
    required this.dark,
    this.finish,
    this.look,
  });
  final String id, name, author;
  final ThemeScheme light, dark;
  final Finish? finish; // 包作者推荐的质感，选用时顺手换上

  final ThemeLook? look;

  AppSettings apply(AppSettings s) => s.copyWith(
    themeId: id,
    finish: finish,
    palette: look?.palette,
    themeMode: look?.themeMode,
    fontSize: look?.fontSize,
    motion: look?.motion,
    aurora: look?.aurora,
    appearance: look?.appearance ?? s.appearance.copyWith(wallpaper: '', wallpaperOn: true, light: LightFeel.soft),
  );

  ThemeScheme scheme(bool isDark) => isDark ? dark : light;
}

class ThemeLook {
  const ThemeLook(this.appearance, {this.palette, this.themeMode, this.fontSize, this.motion, this.aurora});
  final Appearance appearance;
  final Palette? palette;
  final ThemeMode? themeMode;
  final double? fontSize;
  final bool? motion, aurora;

  factory ThemeLook.fromJson(Map<String, dynamic> j) {
    T? pick<T extends Enum>(List<T> values, Object? name) => values.where((value) => value.name == name).firstOrNull;
    final font = j['fontSize'];
    return ThemeLook(
      // 主题图片必须来自包内的 light/dark，不能引用设备上的图片文件名。
      Appearance.fromJson({
        ...j,
        'light': appearanceMap(j['appearance'])['light'],
        'wallpaper': '',
        if (parseColor(j['accent']) case final color?) 'accent': color.toARGB32() & 0xffffff,
      }),
      palette: pick(Palette.values, j['palette']),
      themeMode: pick(ThemeMode.values, j['themeMode']),
      fontSize: font is num && font.isFinite ? font.toDouble().clamp(15, 20) : null,
      motion: j['motion'] is bool ? j['motion'] : null,
      aurora: j['auroraEnabled'] is bool ? j['auroraEnabled'] : null,
    );
  }
}

class ThemeScheme {
  const ThemeScheme({required this.colors, required this.aurora, this.wash, this.background, this.dim, this.onAccent});

  /// 顺序同 Tok：bg, card, fill, fill2, label, label2, label3, accent, userBubble
  final List<Color> colors;
  final List<Color> aurora;
  final List<Color>? wash;
  final Color? onAccent;

  Map<String, Object?> toJson({String? imageName}) => {
    for (var i = 0; i < _keys.length; i++) _keys[i]: _hex(colors[i]),
    'aurora': aurora.map(_hex).toList(),
    if (wash case final colors?) 'wash': colors.map(_hex).toList(),
    'background': ?imageName,
    'dim': ?dim,
    if (onAccent case final color?) 'onAccent': _hex(color),
  };
  final String? background; // 背景图的完整路径
  final double? dim; // 背景图上盖一层底色，0～0.9，越大字越清楚
}

const _keys = ['bg', 'card', 'fill', 'fill2', 'label', 'label2', 'label3', 'accent', 'userBubble'];

/// 「墨」的两套颜色，用来补齐主题包里没写的项。
const _inkLight = [
  0xFFF6F6F7,
  0xFFFFFFFF,
  0xFFE8E8EB,
  0xFFF0F0F2,
  0xFF1A1A1C,
  0xFF6B6B70,
  0xFFA3A3A8,
  0xFF1A1A1C,
  0xFFECECEF,
];
const _inkDark = [
  0xFF111113,
  0xFF1C1C1F,
  0xFF2A2A2E,
  0xFF222226,
  0xFFEDEDF0,
  0xFF9C9CA3,
  0xFF66666C,
  0xFFEDEDF0,
  0xFF27272B,
];
const _inkAurora = [Color(0xFFFFB08A), Color(0xFF93ADFF), Color(0xFFD6A6FF)];

String _hex(Color color) => '#${color.toARGB32().toRadixString(16).padLeft(8, '0').toUpperCase()}';

Color? parseColor(Object? v) {
  if (v is! String) return null;
  var h = v.trim().replaceFirst('#', '');
  if (h.length == 6) h = 'FF$h';
  if (h.length != 8) return null;
  final n = int.tryParse(h, radix: 16);
  return n == null ? null : Color(n);
}

ThemeScheme _scheme(
  Map<String, dynamic> j,
  List<int> base, {
  Color? accent,
  required String dir,
  required bool legacy,
  Object? commonWash,
}) {
  final colors = [
    for (var i = 0; i < _keys.length; i++)
      parseColor(j[_keys[i]]) ?? (i == 7 && accent != null ? accent : Color(base[i])),
  ];
  List<Color> list(Object? value) => [
    if (value is List)
      for (final item in value) ?parseColor(item),
  ];
  final aurora = list(j['aurora']);
  final definedWash = list(j['wash']);
  final wash = (definedWash.length >= 2 ? definedWash : list(commonWash)).take(3).toList();
  final bg = j['background'];
  final bgPath = bg is String && RegExp(r'^[\w\-. ]+\.(png|webp|jpe?g)$', caseSensitive: false).hasMatch(bg)
      ? '$dir/$bg'
      : null;
  return ThemeScheme(
    colors: colors,
    wash: wash.length >= 2 ? wash : null,
    aurora: aurora.length >= 3 ? aurora.take(3).toList() : _inkAurora,
    background: bgPath != null && File(bgPath).existsSync() ? bgPath : null,
    dim: appearanceUnit(j['dim'])?.clamp(0, .9) ?? (legacy ? .3 : null),
    onAccent: parseColor(j['onAccent']),
  );
}

/// 主题 JSON 的字段检查：不认识的字段点名报错，不悄悄丢（背景图写错层就是这样没生效的）。
List<String> themeProblems(Map<String, dynamic> j) {
  const modeKeys = {..._keys, 'aurora', 'wash', 'background', 'dim', 'onAccent'};
  final topKeys = {
    'type', 'id', 'name', 'author', 'version', 'light', 'dark', 'finish', 'wash',
    'palette', 'themeMode', 'fontSize', 'motion', 'auroraEnabled', 'accent', 'appearance',
    ...const Appearance().toJson().keys,
  };
  final out = <String>[];
  for (final k in j.keys) {
    if (!topKeys.contains(k)) {
      out.add(modeKeys.contains(k) ? '主题字段 $k 要写在 light / dark 里面' : '主题不支持字段 $k');
    }
  }
  for (final mode in ['light', 'dark']) {
    final m = j[mode];
    if (m == null) continue;
    if (m is! Map) {
      out.add('$mode 要写成对象');
      continue;
    }
    for (final k in m.keys) {
      if (!modeKeys.contains(k)) out.add('$mode 不支持字段 $k（可用：${modeKeys.join('、')}）');
    }
  }
  return out;
}

ThemePack parseTheme(Map<String, dynamic> j, {required String id, required String dir}) {
  final l = appearanceMap(j['light']);
  final d = appearanceMap(j['dark']);
  final legacy = j['version'] != 2;
  if (parseColor(l['bg']) == null || parseColor(l['label']) == null || parseColor(l['accent']) == null) {
    throw const ExtError('theme.json 里的 light 至少要写 bg、label、accent 三个颜色');
  }
  final light = _scheme(l, _inkLight, dir: dir, legacy: legacy, commonWash: j['wash']);
  return ThemePack(
    id: id,
    name: '${j['name'] ?? '主题'}',
    author: '${j['author'] ?? ''}',
    light: light,
    // 没写深色：用「墨」的深色，点缀色沿用本包的
    dark: _scheme(
      d,
      _inkDark,
      accent: j['dark'] is Map ? null : light.colors[7],
      dir: dir,
      legacy: legacy,
      commonWash: j['wash'],
    ),
    look: legacy ? null : ThemeLook.fromJson(j),
    finish: Finish.values.where((f) => f.name == j['finish']).firstOrNull,
  );
}

class ThemeStore {
  ThemeStore(this.dir, this.packs);
  final Directory dir;
  final Map<String, ThemePack> packs;
  Future<void>? _pending;

  Future<T> _serialize<T>(Future<T> Function() operation) {
    final prev = _pending;
    final next = prev == null ? Future<T>.sync(operation) : prev.then((_) => operation());
    late final Future<void> tail;
    tail = next.then<void>((_) {}, onError: (Object _, StackTrace _) {}).whenComplete(() {
      if (identical(_pending, tail)) _pending = null;
    });
    _pending = tail;
    return next;
  }

  Directory get wallpapers => Directory('${dir.path}/.wallpapers');

  File wallpaperFile(String name) => File('${wallpapers.path}/$name');

  Future<String> saveWallpaper(Uint8List bytes, String extension) async {
    await wallpapers.create(recursive: true);
    final name = 'wallpaper_${DateTime.now().microsecondsSinceEpoch}.$extension';
    await wallpaperFile(name).writeAsBytes(bytes, flush: true);
    return name;
  }

  Future<ThemePack> saveLook(String name, AppSettings settings, ThemeScheme light, ThemeScheme dark) async {
    final a = Archive();
    final images = <String, String>{};
    String? addImage(String? path) {
      if (path == null || !File(path).existsSync()) return null;
      return images.putIfAbsent(path, () {
        final name = 'background_${images.length}.${path.split('.').last.toLowerCase()}';
        final bytes = File(path).readAsBytesSync();
        a.addFile(ArchiveFile(name, bytes.length, bytes));
        return name;
      });
    }

    final id = 'saved_${DateTime.now().microsecondsSinceEpoch}';
    final j = {
      ...settings.appearance.toJson()
        ..remove('wallpaper')
        ..remove('light'),
      'version': 2,
      'type': 'theme',
      'id': id,
      'name': name,
      'palette': settings.palette.name,
      'themeMode': settings.themeMode.name,
      'fontSize': settings.fontSize,
      'motion': settings.motion,
      'auroraEnabled': settings.aurora,
      'finish': settings.finish.name,
      // 顶层 light 已经用于浅色配色。
      'appearance': {'light': settings.appearance.light.name},
      if (settings.appearance.accent case final rgb?) 'accent': _hex(Color(0xff000000 | rgb)),
      'light': light.toJson(imageName: addImage(light.background)),
      'dark': dark.toJson(imageName: addImage(dark.background)),
    };
    final manifest = utf8.encode(const JsonEncoder.withIndent('  ').convert(j));
    a.addFile(ArchiveFile('theme.json', manifest.length, manifest));
    return importZip(Uint8List.fromList(ZipEncoder().encode(a)));
  }

  Future<Uint8List> exportZip(String id) => _serialize(() async {
    final a = Archive();
    await for (final f in Directory('${dir.path}/$id').list()) {
      if (f is! File) continue;
      final bytes = await f.readAsBytes();
      a.addFile(ArchiveFile(f.uri.pathSegments.last, bytes.length, bytes));
    }
    return Uint8List.fromList(ZipEncoder().encode(a));
  });

  Future<void> rename(String id, String name) => _serialize(() async {
    final d = Directory('${dir.path}/$id');
    final file = File('${d.path}/theme.json');
    final j = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    j['name'] = name;
    final temp = await File('${d.path}/.theme.tmp')
        .writeAsString(const JsonEncoder.withIndent('  ').convert(j), flush: true);
    await temp.rename(file.path);
    packs[id] = parseTheme(j, id: id, dir: d.path);
  });

  /// 启动时把所有主题读进内存（每个只有一个小 JSON），这样首帧就能用上。
  static Future<ThemeStore> open() async {
    final dir = Directory('${(await getApplicationSupportDirectory()).path}/themes');
    final store = ThemeStore(dir, {});
    final bin = Directory('${dir.path}/.trash');
    if (await bin.exists()) await bin.delete(recursive: true).catchError((_) => bin);
    await store.reload();
    return store;
  }

  Future<void> reload() => _serialize(() async {
    final found = <String, ThemePack>{};
    if (await dir.exists()) {
      await for (final d in dir.list()) {
        if (d is! Directory) continue;
        final id = d.uri.pathSegments.where((s) => s.isNotEmpty).last;
        if (id.startsWith('.')) continue;
        try {
          final j = jsonDecode(await File('${d.path}/theme.json').readAsString()) as Map<String, dynamic>;
          found[id] = parseTheme(j, id: id, dir: d.path);
        } catch (_) {}
      }
    }
    packs
      ..clear()
      ..addAll(found);
  });

  Future<ThemePack> importZip(Uint8List bytes) => _serialize(() async {
    final r = readPackZip(bytes, manifests: const ['theme.json']);
    final j = r.manifest!;
    final base = 'theme_${safeId(j['id'] ?? j['name'], DateTime.now().microsecondsSinceEpoch.toString())}';
    final duplicate = j['version'] == 2 && Directory('${dir.path}/$base').existsSync();
    final inTrash = Directory('${dir.path}/.trash/$base').existsSync();
    final id = duplicate || inTrash ? '${base}_${DateTime.now().microsecondsSinceEpoch}' : base;
    final d = Directory('${dir.path}/$id');
    final tmp = Directory('${dir.path}/.$id.tmp');
    final previous = Directory('${dir.path}/.$id.previous');
    if (await tmp.exists()) await tmp.delete(recursive: true);
    await tmp.create(recursive: true);
    try {
      for (final e in r.files.entries) {
        if (e.key.toLowerCase() == 'theme.json') continue;
        await File('${tmp.path}/${e.key}').writeAsBytes(e.value);
      }
      await File('${tmp.path}/theme.json').writeAsString(jsonEncode(j));
      parseTheme(j, id: id, dir: tmp.path);
      if (await d.exists()) {
        if (await previous.exists()) await previous.delete(recursive: true);
        await d.rename(previous.path);
      }
      try {
        await tmp.rename(d.path);
      } catch (_) {
        if (await previous.exists()) await previous.rename(d.path);
        rethrow;
      }
      if (await previous.exists()) await previous.delete(recursive: true).catchError((_) => previous);
    } finally {
      if (await tmp.exists()) await tmp.delete(recursive: true);
    }
    final pack = parseTheme(j, id: id, dir: d.path);
    packs[id] = pack;
    return pack;
  });

  /// 删除先挪进回收站（文件夹 .trash），撤销时挪回来；下次启动时清空回收站。
  Future<void> remove(String id) => _serialize(() async {
    final d = Directory('${dir.path}/$id');
    if (!await d.exists()) {
      packs.remove(id);
      return;
    }
    final bin = Directory('${dir.path}/.trash/$id');
    if (await bin.exists()) await bin.delete(recursive: true);
    await bin.parent.create(recursive: true);
    await d.rename(bin.path);
    packs.remove(id);
  });

  Future<void> undoRemove(String id) => _serialize(() async {
    final bin = Directory('${dir.path}/.trash/$id');
    if (!await bin.exists()) return;
    final d = Directory('${dir.path}/$id');
    if (await d.exists()) return;
    await bin.rename(d.path);
    packs[id] = parseTheme(
      jsonDecode(await File('${d.path}/theme.json').readAsString()) as Map<String, dynamic>,
      id: id,
      dir: d.path,
    );
  });
}

final themeStoreProvider = Provider<ThemeStore>((ref) => throw UnimplementedError());

/// 已导入的主题列表；导入、删除、恢复备份后 bump 一下让界面刷新。
class ThemesNotifier extends Notifier<Map<String, ThemePack>> {
  @override
  Map<String, ThemePack> build() => Map.of(ref.watch(themeStoreProvider).packs);
  void refresh() => state = Map.of(ref.read(themeStoreProvider).packs);
}

final themesProvider = NotifierProvider<ThemesNotifier, Map<String, ThemePack>>(ThemesNotifier.new);
