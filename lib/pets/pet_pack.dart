import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:archive/archive.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../core/shield_vault.dart';

/// 形象包：pack.json + 每个动作一张横向精灵图。
/// 结构兼容 dsh-Go / Clawd 的格式：canvas / anchor / animations{sheet, frameW, frameH, cols, frames[{i, ms}]}。
/// 只读图片和 JSON，不执行任何脚本。
class PetFrame {
  const PetFrame(this.i, this.ms);
  final int i, ms;
}

class PetAnim {
  PetAnim({
    required this.sheet,
    required this.frameW,
    required this.frameH,
    required this.cols,
    required this.loop,
    required this.frames,
    this.loopFrom = 0,
  });
  final String sheet;
  final int frameW, frameH, cols;
  final bool loop;
  final List<PetFrame> frames;

  /// 前 loopFrom 帧是「进场过渡」，只播一次；之后从这一帧起循环。
  final int loopFrom;
  ui.Image? image;
  int get totalMs => frames.fold(0, (a, f) => a + f.ms);
  int get introMs => frames.take(loopFrom).fold(0, (a, f) => a + f.ms);
}

class PetPack {
  PetPack({
    required this.id,
    required this.name,
    required this.description,
    required this.author,
    required this.w,
    required this.h,
    required this.pixelArt,
    required this.anims,
    required this.moods,
    this.perchLine = 1.0,
    this.scale = 1.0,
  });
  final String id, name, description, author;
  final int w, h;
  final bool pixelArt;
  final Map<String, PetAnim> anims;
  final Map<String, String> moods; // 心情名 → 动作名

  /// 趴在输入框上时，画面里哪一条横线对齐输入框上沿（0 顶 ~ 1 底）。线以下藏到框后面。
  /// pack.json 里写 `"perch": {"line": 0.8}`；不写就是脚踩在边上。
  final double perchLine;

  /// 显示倍数（pack.json 的 display.scale），宠物框 = 80×92 × scale。
  final double scale;

  /// 趴在输入框上时用的动作：先找 `perch-<动作>`，平时找 `perch-idle`，对话里安静时找 `perch-peek`；都没有就用原动作。
  String perchAct(String act, {required bool peek}) {
    bool has(String n) => anims[n]?.image != null;
    if (has('perch-$act')) return 'perch-$act';
    if (peek && has('perch-peek')) return 'perch-peek';
    if ((act == 'idle' || act == 'sleeping' || peek) && has('perch-idle')) return 'perch-idle';
    return act;
  }

  /// 要的动作没有时退回相近的，最后退回 idle。
  PetAnim anim(String name) {
    const fallback = {
      'react-drag': 'poke-left',
      'poke-right': 'poke-left',
      'poke-left': 'happy',
      'smile-hearts': 'happy',
      'waking': 'idle',
      'notification': 'idle',
      'error': 'idle',
      'idle-look': 'idle',
      'idle-wave': 'idle',
    };
    var n = name;
    for (var k = 0; k < 4; k++) {
      final a = anims[n];
      if (a != null && a.image != null) return a;
      n = fallback[n] ?? 'idle';
    }
    return anims['idle'] ?? anims.values.first;
  }

  /// 剧情里的心情（开心、害羞……）对应的动作。
  String moodAnim(String mood) => moods[mood] ?? 'idle';

  static PetPack parse(Map<String, dynamic> j) {
    final canvas = (j['canvas'] as Map?) ?? const {};
    final anims = <String, PetAnim>{};
    final raw = (j['animations'] as Map?) ?? const {};
    raw.forEach((k, v) {
      if (v is! Map) return;
      final frames = <PetFrame>[];
      for (final f in (v['frames'] as List?) ?? const []) {
        if (f is Map) {
          frames.add(PetFrame((f['i'] as num?)?.toInt() ?? 0, ((f['ms'] as num?)?.toInt() ?? 200).clamp(16, 10000)));
        }
      }
      final sheet = v['sheet'];
      if (sheet is! String || frames.isEmpty) return;
      anims['$k'] = PetAnim(
        sheet: sheet,
        frameW: (v['frameW'] as num?)?.toInt() ?? (canvas['w'] as num?)?.toInt() ?? 32,
        frameH: (v['frameH'] as num?)?.toInt() ?? (canvas['h'] as num?)?.toInt() ?? 32,
        cols: ((v['cols'] as num?)?.toInt() ?? frames.length).clamp(1, 256),
        loop: v['loop'] as bool? ?? true,
        frames: frames,
        loopFrom: ((v['loopFrom'] as num?)?.toInt() ?? 0).clamp(0, frames.length - 1),
      );
    });
    return PetPack(
      id: '${j['id'] ?? 'pack'}',
      name: '${j['name'] ?? '宠物'}',
      description: '${j['description'] ?? ''}',
      author: '${j['author'] ?? ''}',
      w: (canvas['w'] as num?)?.toInt() ?? anims.values.firstOrNull?.frameW ?? 32,
      h: (canvas['h'] as num?)?.toInt() ?? anims.values.firstOrNull?.frameH ?? 32,
      pixelArt: j['pixelArt'] as bool? ?? true,
      anims: anims,
      moods: ((j['moods'] as Map?) ?? const {}).map((k, v) => MapEntry('$k', '$v')),
      perchLine: (((j['perch'] as Map?)?['line'] as num?)?.toDouble() ?? 1.0).clamp(.2, 1.0),
      scale: (((j['display'] as Map?)?['scale'] as num?)?.toDouble() ?? 1.0).clamp(.5, 2.5),
    );
  }
}

/// 导入宠物包时给用户看的话。
class PackError implements Exception {
  const PackError(this.message);
  final String message;
  @override
  String toString() => message;
}

class PetInfo {
  const PetInfo(this.id, this.name, {this.builtin = false});
  final String id, name;
  final bool builtin;
}

/// 已删掉的内置小动物换成思思。
String resolvePetId(String id) => PetStore.removedBuiltins.contains(id) ? 'sisi' : id;

/// 思思有黑白两只，都是代码画的，不是形象包。
bool isSisiId(String id) => id == 'sisi' || id == 'sisi-white';

/// 宠物包仓库：内置的在 assets 里，导入的在 App 目录 `pets/<id>/`。
class PetStore {
  PetStore(this.dir);
  final Directory dir;

  static const builtins = {'fox': 'vault/fox'};
  static const builtinNames = {'fox': '狐'};

  /// 以前内置、现在删掉的小动物。存档里还是这些 id 的，一律当思思。
  static const removedBuiltins = {'tuanzi', 'mianhua', 'doudou', 'jiujiu', 'momo'};
  static const knownActions = ['idle', 'thinking', 'typing', 'happy', 'error', 'sleeping', 'notification', 'poke-left'];

  static Future<PetStore> open() async {
    final dir = Directory('${(await getApplicationSupportDirectory()).path}/pets');
    final trash = Directory('${dir.path}/.trash');
    if (await trash.exists()) await trash.delete(recursive: true).catchError((_) => trash);
    return PetStore(dir);
  }

  final _cache = <String, Future<PetPack?>>{};

  /// 插件提供的宠物：id → (名字, 包目录)。插件停用时由宿主撤回。
  final _provided = <String, ({String name, String dir})>{};

  /// 登记一只插件提供的宠物（目录里是标准宠物包：pack.json + 动画表）。返回撤回函数。
  void Function() provide(String id, String name, String dir) {
    _provided[id] = (name: name, dir: dir);
    _cache.remove(id);
    return () {
      _provided.remove(id);
      _cache.remove(id);
    };
  }

  bool isProvided(String id) => _provided.containsKey(id);

  Future<List<PetInfo>> list() async {
    final out = <PetInfo>[
      // 思思是默认宠物，排第一
      const PetInfo('sisi', '思思', builtin: true),
      const PetInfo('sisi-white', '白思思', builtin: true),
      for (final e in builtinNames.entries) PetInfo(e.key, e.value, builtin: true),
      for (final e in _provided.entries) PetInfo(e.key, e.value.name),
    ];
    if (await dir.exists()) {
      await for (final d in dir.list()) {
        if (d is! Directory || d.uri.pathSegments.where((s) => s.isNotEmpty).last.startsWith('.')) continue;
        try {
          final j = jsonDecode(await File('${d.path}/pack.json').readAsString()) as Map<String, dynamic>;
          out.add(PetInfo(d.uri.pathSegments.where((s) => s.isNotEmpty).last, '${j['name'] ?? '宠物'}'));
        } catch (_) {}
      }
    }
    return out;
  }

  Future<PetPack?> load(String id) => _cache[id] ??= _load(id);

  Future<PetPack?> _load(String id) async {
    try {
      final String json;
      Future<Uint8List> Function(String) read;
      if (id == 'fox') {
        final files = await ShieldVault.loadFoxPack();
        if (files == null) return null;
        final packBytes = files['pack.json'];
        if (packBytes == null) return null;
        json = utf8.decode(packBytes);
        read = (f) async {
          final b = files[f];
          if (b == null) throw StateError('missing $f');
          return b;
        };
      } else {
        final asset = builtins[id];
        final provided = _provided[id];
        if (provided != null) {
          json = await File('${provided.dir}/pack.json').readAsString();
          read = (f) => File('${provided.dir}/$f').readAsBytes();
        } else if (asset != null) {
          json = await rootBundle.loadString('$asset/pack.json');
          read = (f) async => (await rootBundle.load('$asset/$f')).buffer.asUint8List();
        } else {
          final d = '${dir.path}/$id';
          json = await File('$d/pack.json').readAsString();
          read = (f) => File('$d/$f').readAsBytes();
        }
      }
      final pack = PetPack.parse(jsonDecode(json) as Map<String, dynamic>);
      final images = <String, ui.Image>{};
      for (final a in pack.anims.values) {
        try {
          a.image = images[a.sheet] ??= await _decode(await read(a.sheet));
        } catch (_) {}
      }
      if (!pack.anims.values.any((a) => a.image != null)) return null;
      return pack;
    } catch (_) {
      return null;
    }
  }

  static Future<ui.Image> _decode(Uint8List bytes) async {
    final codec = await ui.instantiateImageCodec(bytes);
    return (await codec.getNextFrame()).image;
  }

  /// 导入 zip。返回 (id, 名字, 缺了哪些常用动作)。
  Future<({String id, String name, List<String> missing})> importZip(Uint8List bytes) async {
    if (bytes.length > 30 * 1024 * 1024) throw const PackError('文件太大了（超过 30 MB）');
    Archive zip;
    try {
      zip = ZipDecoder().decodeBytes(bytes);
    } catch (_) {
      throw const PackError('这不是 zip 压缩包');
    }
    final files = zip.files.where((f) => f.isFile).toList();
    final packEntry = files.where((f) => f.name.split('/').last == 'pack.json').firstOrNull;
    if (packEntry == null) throw const PackError('压缩包里没有 pack.json，不是宠物包');
    final prefix = packEntry.name.substring(0, packEntry.name.length - 'pack.json'.length);
    Map<String, dynamic> j;
    try {
      j = jsonDecode(utf8.decode(packEntry.content as List<int>)) as Map<String, dynamic>;
    } catch (_) {
      throw const PackError('pack.json 写坏了，读不出来');
    }
    final pack = PetPack.parse(j);
    if (pack.anims.isEmpty) throw const PackError('pack.json 里没有任何动作');

    // 只收图片和 JSON；不允许 ../ 之类跳出目录
    final ok = RegExp(r'^[\w\-. ]+\.(png|webp|json)$', caseSensitive: false);
    var total = 0;
    final keep = <String, List<int>>{};
    for (final f in files) {
      if (!f.name.startsWith(prefix)) continue;
      final rel = f.name.substring(prefix.length);
      if (rel.contains('/') || rel.contains('\\') || !ok.hasMatch(rel)) continue;
      total += f.size;
      if (total > 40 * 1024 * 1024) throw const PackError('解压后太大了');
      keep[rel] = f.content as List<int>;
    }
    final sheets = pack.anims.values.map((a) => a.sheet).toSet();
    final lost = sheets.where((s) => !keep.containsKey(s)).toList();
    if (lost.length == sheets.length) throw const PackError('包里找不到 pack.json 提到的图片');

    var id = pack.id.replaceAll(RegExp(r'[^\w\-]'), '_');
    if (id.isEmpty || isSisiId(id) || builtins.containsKey(id)) id = 'pet_$id';
    final d = Directory('${dir.path}/$id');
    if (await d.exists()) await d.delete(recursive: true);
    await d.create(recursive: true);
    for (final e in keep.entries) {
      await File('${d.path}/${e.key}').writeAsBytes(e.value);
    }
    _cache.remove(id);
    final missing = [
      for (final a in knownActions)
        if (!pack.anims.containsKey(a) || lost.contains(pack.anims[a]!.sheet)) a,
    ];
    return (id: id, name: pack.name, missing: missing);
  }

  Future<String?> remove(String id) async {
    if (isSisiId(id) || builtins.containsKey(id)) return null;
    final source = Directory('${dir.path}/$id');
    if (!await source.exists()) return null;
    final token = '${id}_${DateTime.now().microsecondsSinceEpoch}';
    final trash = Directory('${dir.path}/.trash/$token');
    await trash.parent.create(recursive: true);
    await source.rename(trash.path);
    _cache.remove(id);
    return token;
  }

  Future<bool> undoRemove(String id, String token) async {
    final trash = Directory('${dir.path}/.trash/$token');
    final target = Directory('${dir.path}/$id');
    if (!await trash.exists() || await target.exists()) return false;
    await trash.rename(target.path);
    _cache.remove(id);
    return true;
  }
}

final petStoreProvider = Provider<PetStore>((ref) => throw UnimplementedError());

/// 所有能选的宠物（思思是代码画的，排第一个）。
final petListProvider = FutureProvider<List<PetInfo>>((ref) => ref.watch(petStoreProvider).list());

final petPackProvider = FutureProvider.family<PetPack?, String>((ref, id) => ref.watch(petStoreProvider).load(id));

/// 动作名的中文说法（导入报告里用）。
const actionNames = {
  'idle': '发呆',
  'thinking': '思考',
  'typing': '打字',
  'happy': '开心',
  'error': '出错',
  'sleeping': '睡觉',
  'notification': '举手',
  'poke-left': '被戳',
};
