import 'dart:convert';

typedef ActionCard = ({String fence, String? op, Map<String, dynamic>? json, int start, int end, bool closed});

final _fence = RegExp(r'\x60{3}([^\r\n\x60]*)\r?\n([\s\S]*?)(?:(?<=\n)[ \t]*(\x60{3})[ \t]*(?=\r?\n|$)|$)');
const actionFences = {'memory', 'kb', 'skill', 'plugin', 'character', 'persona', 'settings', 'theme', 'chat', 'key'};

List<ActionCard> parseActionCards(String text) {
  final result = <ActionCard>[];
  for (final match in _fence.allMatches(text)) {
    final label = match[1]!.trim().toLowerCase().replaceAll('_', '-');
    final named = label.startsWith('deeply-') ? label.substring(7) : '';
    final raw = match[2]!;
    final json = _normalize(repairCardJson(raw));
    final inferred = _infer(json) ?? (json == null ? _inferBroken(raw) : null);
    final kind = actionFences.contains(named) ? named : inferred;
    if (kind == null) continue;
    final op =
        json?['op'] ??
        switch (kind) {
          'memory' => 'add',
          'skill' || 'plugin' || 'character' => 'create',
          _ => null,
        };
    result.add((
      fence: kind,
      op: op is String ? op : null,
      json: json,
      start: match.start,
      end: match.end,
      closed: match[3] != null,
    ));
  }
  return result;
}

/// 模型偶尔会写成 {"tool":"deeply-kb","action":"get","name":"…"}，按正式格式改回来。
Map<String, dynamic>? _normalize(Map<String, dynamic>? json) {
  if (json == null) return null;
  final tool = json['tool'];
  if (tool is! String || json.containsKey('type')) return json;
  final out = {...json}..remove('tool');
  out['type'] = tool.toLowerCase().replaceAll('_', '-');
  final action = out.remove('action');
  if (action is String && !out.containsKey('op')) out['op'] = action;
  if (out['type'] == 'deeply-kb') {
    if (const {'get', 'read', 'open', 'fetch', 'show', 'view', 'use'}.contains(out['op'])) out['op'] = 'load';
    if (!out.containsKey('kb') && out['name'] is String) out['kb'] = out.remove('name');
  }
  return out;
}

String? _infer(Map<String, dynamic>? json) {
  if (json == null) return null;
  final type = json['type'];
  if (type is String && type.startsWith('deeply-') && actionFences.contains(type.substring(7))) {
    return type.substring(7);
  }
  if (json['op'] == 'set' && json.containsKey('field')) return 'settings';
  if (json['op'] == 'new' && json.containsKey('firstMessage')) return 'chat';
  if (json['op'] == 'set_model' && json.containsKey('model')) return 'chat';
  if (json['theme'] is Map || json['light'] is Map) return 'theme';
  if (json['manifest'] is Map || (json['api'] is int && (json['main'] is String || json['code'] is String))) {
    return 'plugin';
  }
  if (json['actions'] is List && json['name'] is String) return 'plugin';
  if (json['kb'] is String && json['op'] is String) return 'kb';
  if (json['provider'] is String && json['name'] is String && json['op'] == 'add') return 'key';
  if (json['scope'] is String && (json.containsKey('items') || json.containsKey('op'))) return 'memory';
  if (json['name'] is String && json['prompt'] is String) return 'skill';
  if (json['name'] is String &&
      const ['first_mes', 'alternate_greetings', 'personality', 'scenario'].any(json.containsKey)) {
    return 'character';
  }
  return null;
}

String? _inferBroken(String raw) {
  final normalized = raw.replaceAll(RegExp('[“”]'), '"');
  if (RegExp(r'"name"\s*:').hasMatch(normalized) && RegExp(r'"actions"\s*:\s*\[').hasMatch(normalized)) {
    return 'plugin';
  }
  return null;
}

Map<String, dynamic>? repairCardJson(String raw) {
  // Keep valid JSON verbatim, including curly quotes inside strings.
  Map<String, dynamic>? decode(String text) {
    try {
      final value = jsonDecode(text);
      return value is Map<String, dynamic> ? value : null;
    } on FormatException {
      return null;
    }
  }

  final json = raw.trim().replaceAll(RegExp(r'\r\n?'), '\n');
  final valid = decode(json);
  if (valid != null) return valid;
  final start = json.indexOf('{');
  if (start < 0) return null;

  final out = StringBuffer();
  final stack = <String>[];
  String? quote;
  var escaped = false;
  var comma = false;
  for (var i = start; i < json.length; i++) {
    final char = json[i];
    if (quote != null) {
      if (escaped) {
        out.write(char);
        escaped = false;
      } else if (char == r'\') {
        out.write(char);
        escaped = true;
      } else if (char == quote) {
        out.write('"');
        quote = null;
      } else {
        out.write(switch (char) {
          '\n' => r'\n',
          '\t' => r'\t',
          '"' => r'\"',
          _ => char,
        });
      }
      continue;
    }
    if (char.trim().isEmpty) {
      if (!comma) out.write(char);
      continue;
    }
    if (char == ',') {
      if (comma) return null;
      comma = true;
      continue;
    }
    if (comma && char != '}' && char != ']') out.write(',');
    comma = false;
    switch (char) {
      case '{':
      case '[':
        stack.add(char == '{' ? '}' : ']');
        out.write(char);
      case '}':
      case ']':
        if (stack.isEmpty || stack.removeLast() != char) return null;
        out.write(char);
        if (stack.isEmpty) return decode(out.toString());
      case '"':
      case '“':
      case '‘':
        quote = switch (char) {
          '“' => '”',
          '‘' => '’',
          _ => '"',
        };
        out.write('"');
      default:
        out.write(char);
    }
  }
  // Recover a missing closing delimiter, without completing a cut-off value.
  if (quote != null) return null;
  for (final delimiter in stack.reversed) {
    out.write(delimiter);
  }
  return decode(out.toString());
}

String actionCardId(String replyId, int version, ActionCard card, String text) {
  Object? canonical(Object? value) {
    if (value is Map<String, dynamic>) {
      final fields = value.keys.toList()..sort();
      return {for (final field in fields) field: canonical(value[field])};
    }
    if (value is List) return value.map(canonical).toList();
    return value;
  }

  final value = card.json == null ? text.substring(card.start, card.end) : jsonEncode(canonical(card.json));
  var hash = 0x811c9dc5;
  for (final byte in utf8.encode('${card.fence}:$value')) {
    hash = ((hash ^ byte) * 0x01000193) & 0xffffffff;
  }
  return '$replyId/$version/${hash.toRadixString(16)}';
}

bool isActionConfirmation(String text) {
  final value = text.trim();
  if (value.runes.length > 10) return false;
  return RegExp(r'^(确认|可以|导入吧|好|好的|好吧|就这样|行|行吧|同意|确定|可以导入|确认导入|(?:好|可以|确认)[，,]\s*导入吧)[。！!，,\s]*$').hasMatch(value);
}
