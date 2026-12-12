import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import 'models.dart';

/// 陪聊的说话风格（用户看得到、能选的那一层；底层的说话功夫是隐藏的）。
enum CompanionStyle { gentle, buddy, cool, listener }

extension CompanionStyleText on CompanionStyle {
  String get title => const {
    CompanionStyle.gentle: '温柔倾听',
    CompanionStyle.buddy: '损友',
    CompanionStyle.cool: '话少高冷',
    CompanionStyle.listener: '树洞',
  }[this]!;
  String get hint => const {
    CompanionStyle.gentle: '先接住情绪，说话软一点',
    CompanionStyle.buddy: '爱开玩笑，偶尔唱反调',
    CompanionStyle.cool: '回得短，但句句在点上',
    CompanionStyle.listener: '只听不评，不给建议',
  }[this]!;
}

/// 一个角色。字段跟酒馆角色卡（V1/V2/V3）对齐，导入导出不丢东西。
class Character {
  Character({
    required this.id,
    required this.name,
    this.avatar,
    this.description = '',
    this.personality = '',
    this.scenario = '',
    this.firstMes = '',
    List<String>? altGreetings,
    this.mesExample = '',
    this.systemPrompt = '',
    this.postHistory = '',
    this.creatorNotes = '',
    this.creator = '',
    List<String>? tags,
    this.kind = 'rp',
    this.style = CompanionStyle.gentle,
    this.chatWay = '',
    this.builtin = false,
    this.pet,
  }) : altGreetings = altGreetings ?? [],
       tags = tags ?? [];

  final String id;
  String name;
  String? avatar; // 本地图片路径
  String description, personality, scenario, firstMes, mesExample, systemPrompt, postHistory, creatorNotes, creator;
  List<String> altGreetings;
  List<String> tags;
  String kind; // rp 角色扮演 / companion 陪聊伙伴
  CompanionStyle style;
  String chatWay; // 用户写的「我喜欢的聊天方式」
  final bool builtin;
  String? pet; // Q 版形象（宠物包 id）；有的话进对话会站出来，跟着剧情变心情

  List<String> get greetings => [
    if (firstMes.trim().isNotEmpty) firstMes,
    ...altGreetings.where((g) => g.trim().isNotEmpty),
  ];

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'avatar': ?avatar,
    'description': description,
    'personality': personality,
    'scenario': scenario,
    'firstMes': firstMes,
    'altGreetings': altGreetings,
    'mesExample': mesExample,
    'systemPrompt': systemPrompt,
    'postHistory': postHistory,
    'creatorNotes': creatorNotes,
    'creator': creator,
    'tags': tags,
    'kind': kind,
    'style': style.name,
    'chatWay': chatWay,
    'builtin': builtin,
    'pet': ?pet,
  };

  factory Character.fromJson(Map<String, dynamic> j) => Character(
    id: j['id'] as String,
    name: j['name'] as String? ?? '无名',
    avatar: j['avatar'] as String?,
    description: j['description'] as String? ?? '',
    personality: j['personality'] as String? ?? '',
    scenario: j['scenario'] as String? ?? '',
    firstMes: j['firstMes'] as String? ?? '',
    altGreetings: ((j['altGreetings'] as List?) ?? const []).cast<String>().toList(),
    mesExample: j['mesExample'] as String? ?? '',
    systemPrompt: j['systemPrompt'] as String? ?? '',
    postHistory: j['postHistory'] as String? ?? '',
    creatorNotes: j['creatorNotes'] as String? ?? '',
    creator: j['creator'] as String? ?? '',
    tags: ((j['tags'] as List?) ?? const []).cast<String>().toList(),
    kind: j['kind'] as String? ?? 'rp',
    style: CompanionStyle.values.firstWhere((v) => v.name == j['style'], orElse: () => CompanionStyle.gentle),
    chatWay: j['chatWay'] as String? ?? '',
    builtin: j['builtin'] as bool? ?? false,
    pet: j['pet'] as String?,
  );
}

/// 「我的人设」：用户在故事里是谁。
class Persona {
  Persona({required this.id, required this.name, this.description = ''});
  final String id;
  String name;
  String description;
  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'description': description};
  factory Persona.fromJson(Map<String, dynamic> j) =>
      Persona(id: j['id'] as String, name: j['name'] as String? ?? '我', description: j['description'] as String? ?? '');
}

/// 内置的陪聊伙伴（原创，名字和设定用户都能改）。
Character defaultCompanion() => Character(
  id: 'companion-default',
  name: '小满',
  kind: 'companion',
  builtin: true,
  description: '一个说话自然、有点小幽默的朋友。会认真听你说话，也会分享自己的看法，不端着，不说教。',
  firstMes: '来啦。今天过得怎么样？',
);

/// 内置的一个故事角色（原创），开箱就能演。用户可以改，不能删。
Character defaultStory() => Character(
  id: 'story-qingxian',
  name: '清弦',
  kind: 'rp',
  builtin: true,
  pet: 'sisi',
  description:
      '{{char}}，十九岁，江南小城里一家琴坊的少东家。墨色高马尾，系一根红发带，常穿月白长衫。'
      '自小学琴，耳朵极灵，能从脚步声里听出来人的心情。待人温和守礼，被夸了会耳朵发红，但嘴上不认。'
      '最近琴坊里来了一张来历不明的古琴，夜里会自己响。',
  personality: '温和、守礼、心细；害羞时嘴硬；认定的人会护到底',
  scenario: '梅雨季的傍晚，{{user}}为了躲雨走进了琴坊。屋里只点着一盏灯，那张古琴摆在最里面。',
  firstMes:
      '*指尖停在弦上，余音还没散。抬头看见门口被雨淋湿的你，愣了一下，随即起身取了块干布。*\n'
      '「雨这么大，先进来吧。」*把布递过来，目光却不自觉地飘向屋里那张古琴。*「……你刚才，是不是也听见了什么？」',
  altGreetings: ['*夜已经深了，琴坊早该打烊。{{char}}披着外衫，提着灯站在后院，看见翻墙进来的你，灯差点脱手。*\n「你、你是来偷琴的？」'],
  mesExample: '<START>\n{{user}}：你在怕什么？\n{{char}}：*垂下眼，手指无意识地拨了一下弦。*「不是怕。只是……它响的那个调子，我小时候听娘弹过。」',
);

class CharacterBook {
  CharacterBook({required this.characters, required this.personas, this.defaultPersona});
  final List<Character> characters;
  final List<Persona> personas;
  String? defaultPersona;
}

/// 角色和人设存在一个 JSON 文件里，头像图片放在 avatars/ 目录。
class CharacterFile {
  CharacterFile(this.dir);
  final Directory dir;

  static Future<CharacterFile> open() async => CharacterFile(await getApplicationSupportDirectory());

  File get _file => File('${dir.path}/characters.json');
  Directory get avatarDir => Directory('${dir.path}/avatars');

  Future<CharacterBook> load() async {
    try {
      if (await _file.exists()) {
        final j = jsonDecode(await _file.readAsString()) as Map<String, dynamic>;
        final chars = ((j['characters'] as List?) ?? const [])
            .map((x) => Character.fromJson((x as Map).cast<String, dynamic>()))
            .toList();
        if (!chars.any((c) => c.kind == 'companion')) chars.insert(0, defaultCompanion());
        if (j['seeded'] != true && !chars.any((c) => c.id == 'story-qingxian')) chars.add(defaultStory());
        return CharacterBook(
          characters: chars,
          personas: ((j['personas'] as List?) ?? const [])
              .map((x) => Persona.fromJson((x as Map).cast<String, dynamic>()))
              .toList(),
          defaultPersona: j['defaultPersona'] as String?,
        );
      }
    } catch (_) {
      try {
        await _file.rename('${_file.path}.broken-${DateTime.now().millisecondsSinceEpoch}');
      } catch (_) {}
    }
    return CharacterBook(characters: [defaultCompanion(), defaultStory()], personas: []);
  }

  Future<void> save(CharacterBook b) async {
    final tmp = File('${_file.path}.tmp');
    await tmp.writeAsString(
      jsonEncode({
        'characters': b.characters.map((c) => c.toJson()).toList(),
        'personas': b.personas.map((p) => p.toJson()).toList(),
        'defaultPersona': b.defaultPersona,
        'seeded': true,
      }),
    );
    await tmp.rename(_file.path);
  }

  /// 存一张头像，返回路径。
  Future<String> saveAvatar(String id, Uint8List bytes) async {
    await avatarDir.create(recursive: true);
    final f = File('${avatarDir.path}/$id-${DateTime.now().millisecondsSinceEpoch}.png');
    await f.writeAsBytes(bytes);
    return f.path;
  }
}

final characterFileProvider = Provider<CharacterFile>((ref) => throw UnimplementedError());
final initialBookProvider = Provider<CharacterBook>(
  (ref) => CharacterBook(characters: [defaultCompanion(), defaultStory()], personas: []),
);

class BookNotifier extends Notifier<CharacterBook> {
  Timer? _t;
  Future<void>? _writing;

  @override
  CharacterBook build() {
    ref.onDispose(() => _t?.cancel());
    return ref.watch(initialBookProvider);
  }

  Character? char(String? id) {
    if (id == null) return null;
    for (final c in state.characters) {
      if (c.id == id) return c;
    }
    return null;
  }

  Persona? persona(String? id) {
    if (id == null) return null;
    for (final p in state.personas) {
      if (p.id == id) return p;
    }
    return null;
  }

  Character get companion => state.characters.firstWhere((c) => c.kind == 'companion');

  void upsert(Character c) {
    final i = state.characters.indexWhere((x) => x.id == c.id);
    if (i < 0) {
      state.characters.add(c);
    } else {
      state.characters[i] = c;
    }
    _changed();
  }

  void remove(String id) {
    state.characters.removeWhere((c) => c.id == id);
    _changed();
  }

  void insertAt(int i, Character c) {
    state.characters.insert(i.clamp(0, state.characters.length), c);
    _changed();
  }

  void upsertPersona(Persona p) {
    final i = state.personas.indexWhere((x) => x.id == p.id);
    if (i < 0) {
      state.personas.add(p);
    } else {
      state.personas[i] = p;
    }
    _changed();
  }

  void removePersona(String id) {
    state.personas.removeWhere((p) => p.id == id);
    if (state.defaultPersona == id) state.defaultPersona = null;
    _changed();
  }

  void setDefaultPersona(String? id) {
    state.defaultPersona = id;
    _changed();
  }

  /// 从备份恢复：整本替换。
  void replace(CharacterBook b) {
    state = b;
    _changed();
  }

  void touch() => _changed();

  Future<void> checkpoint() {
    _t?.cancel();
    final file = ref.read(characterFileProvider);
    final snapshot = state;
    final prev = _writing;
    final write = prev == null ? Future<void>.sync(() => file.save(snapshot)) : prev.then((_) => file.save(snapshot));
    late final Future<void> tail;
    tail = write.then<void>((_) {}, onError: (Object _, StackTrace _) {}).whenComplete(() {
      if (identical(_writing, tail)) _writing = null;
    });
    _writing = tail;
    return write;
  }

  void _changed() {
    state = CharacterBook(characters: state.characters, personas: state.personas, defaultPersona: state.defaultPersona);
    _t?.cancel();
    _t = Timer(const Duration(milliseconds: 300), () => checkpoint().catchError((_) {}));
  }
}

final bookProvider = NotifierProvider<BookNotifier, CharacterBook>(BookNotifier.new);

/// 给新对话起名字用：角色扮演用角色名，陪聊用伙伴名。
String chatTitleFor(Chat c, Character? ch) =>
    (c.alias?.trim().isNotEmpty ?? false) ? c.alias!.trim() : ch?.name ?? (c.title.isEmpty ? '新对话' : c.title);
