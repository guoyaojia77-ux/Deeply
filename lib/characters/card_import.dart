import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../data/characters.dart';
import '../data/models.dart';

/// 导入失败时给用户看的话。
class CardError implements Exception {
  const CardError(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 解析一张酒馆角色卡。PNG（图里藏着 chara / ccv3 数据）或 JSON；V1 / V2 / V3 都认。
/// 只读数据，不执行卡里的任何脚本。
({Character character, Uint8List? image}) parseCard(Uint8List bytes, String fileName) {
  final isPng = bytes.length > 8 && bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E && bytes[3] == 0x47;
  Map<String, dynamic> json;
  if (isPng) {
    final text = _pngCardText(bytes);
    if (text == null) throw const CardError('这张图片里没有角色卡数据，可能只是普通图片');
    try {
      json = jsonDecode(utf8.decode(base64.decode(text.trim()))) as Map<String, dynamic>;
    } catch (_) {
      throw const CardError('卡里的数据坏了，读不出来');
    }
  } else {
    try {
      json = jsonDecode(utf8.decode(bytes, allowMalformed: true)) as Map<String, dynamic>;
    } catch (_) {
      throw const CardError('这不是角色卡文件（需要 PNG 或 JSON）');
    }
  }
  final c = _fromJson(json);
  if (c.name.trim().isEmpty) throw const CardError('卡里没有角色名字');
  return (character: c, image: isPng ? bytes : null);
}

/// AI「捏角色」生成的卡（V1 字段）也走这里。
Character characterFromCardJson(Map<String, dynamic> j) => _fromJson(j);

Character _fromJson(Map<String, dynamic> j) {
  final spec = j['spec'] as String?;
  final d = (spec == 'chara_card_v2' || spec == 'chara_card_v3') && j['data'] is Map
      ? (j['data'] as Map).cast<String, dynamic>()
      : j; // V1：字段直接在最外层
  String s(List<String> keys) {
    for (final k in keys) {
      final v = d[k];
      if (v is String && v.trim().isNotEmpty) return v;
    }
    return '';
  }

  List<String> list(String k) => ((d[k] as List?) ?? const []).whereType<String>().toList();

  return Character(
    id: 'c${newId()}',
    name: s(['name', 'char_name']).trim(),
    description: s(['description', 'char_persona']),
    personality: s(['personality']),
    scenario: s(['scenario', 'world_scenario']),
    firstMes: s(['first_mes', 'char_greeting']),
    altGreetings: list('alternate_greetings'),
    mesExample: s(['mes_example', 'example_dialogue']),
    systemPrompt: s(['system_prompt']),
    postHistory: s(['post_history_instructions']),
    creatorNotes: s(['creator_notes', 'creatorcomment']),
    creator: s(['creator']),
    tags: list('tags'),
  );
}

/// 从 PNG 的文本块里找角色卡。V3 的 ccv3 优先，其次 chara。
String? _pngCardText(Uint8List b) {
  final bd = ByteData.sublistView(b);
  var p = 8;
  String? chara, ccv3;
  while (p + 8 <= b.length) {
    final len = bd.getUint32(p);
    final type = ascii.decode(b.sublist(p + 4, p + 8), allowInvalid: true);
    final start = p + 8, end = start + len;
    if (end > b.length) break;
    final data = b.sublist(start, end);
    if (type == 'tEXt' || type == 'iTXt') {
      final z = data.indexOf(0);
      if (z > 0) {
        final key = latin1.decode(data.sublist(0, z)).toLowerCase();
        String? text;
        if (type == 'tEXt') {
          text = latin1.decode(data.sublist(z + 1));
        } else {
          // iTXt：关键字\0 压缩标记 压缩方法 语言\0 翻译关键字\0 正文
          final compressed = data.length > z + 1 && data[z + 1] == 1;
          var q = z + 3;
          q = data.indexOf(0, q) + 1;
          q = data.indexOf(0, q) + 1;
          if (q > 0 && q <= data.length) {
            final body = data.sublist(q);
            text = utf8.decode(compressed ? zlib.decode(body) : body, allowMalformed: true);
          }
        }
        if (key == 'ccv3') ccv3 = text;
        if (key == 'chara') chara = text;
      }
    }
    if (type == 'IEND') break;
    p = end + 4; // 跳过 CRC
  }
  return ccv3 ?? chara;
}

/// 把 {{char}} / {{user}} 等宏换成名字。
String fillMacros(String s, String charName, String userName) => s
    .replaceAll(RegExp(r'\{\{char\}\}', caseSensitive: false), charName)
    .replaceAll(RegExp(r'\{\{user\}\}', caseSensitive: false), userName)
    .replaceAll(RegExp(r'<BOT>', caseSensitive: false), charName)
    .replaceAll(RegExp(r'<USER>', caseSensitive: false), userName);
