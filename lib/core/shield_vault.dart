import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 解封并持有构建期加密的资源与提示词。
/// 仅在通过原生签名与环境校验后才会在内存中释放明文。
class ShieldVault {
  ShieldVault._();

  static const _channel = MethodChannel('deeply/incoming');
  static const _kindCore = 1;
  static const _kindFox = 2;

  static const _requiredKeys = <String>[
    'ask_system',
    'companion_how_to_talk',
    'companion_style_gentle',
    'companion_style_buddy',
    'companion_style_cool',
    'companion_style_listener',
    'companion_memory_extract',
    'rp_mood_rule',
    'rp_rules_template',
    'char_wizard_prompt',
    'skill_wizard_prompt',
    'official_account',
    'brand_developer',
    'brand_copyright',
    'brand_custom_service',
    'brand_xhs',
  ];

  static Map<String, String> _entries = const {};
  static bool _verified = false;

  static bool get verified => _verified;

  static Future<void> init() async {
    if (Platform.isAndroid) {
      try {
        final raw = await rootBundle.load('assets/vault/core.dpk');
        final bytes = raw.buffer.asUint8List(raw.offsetInBytes, raw.lengthInBytes);
        final plain = await _channel.invokeMethod<Uint8List>('unseal', {
          'kind': _kindCore,
          'data': bytes,
        });
        if (plain != null) {
          final decoded = jsonDecode(utf8.decode(plain)) as Map<String, dynamic>;
          _entries = {for (final e in decoded.entries) e.key: '${e.value}'};
          _verified = _requiredKeys.every((k) => (_entries[k] ?? '').isNotEmpty);
          return;
        }
      } catch (_) {}
      _entries = const {};
      _verified = false;
      return;
    }
    if (!kReleaseMode) {
      _ensureTestLoaded();
    }
  }

  static String text(String key) {
    if (!kReleaseMode && !Platform.isAndroid && _entries.isEmpty) {
      _ensureTestLoaded();
    }
    return _entries[key] ?? '';
  }

  static Future<Map<String, Uint8List>?> loadFoxPack() async {
    if (Platform.isAndroid) {
      try {
        final raw = await rootBundle.load('assets/vault/fox.dpk');
        final bytes = raw.buffer.asUint8List(raw.offsetInBytes, raw.lengthInBytes);
        final plain = await _channel.invokeMethod<Uint8List>('unseal', {
          'kind': _kindFox,
          'data': bytes,
        });
        if (plain == null) return null;
        return parseBinaryArchive(plain);
      } catch (_) {
        return null;
      }
    }
    if (!kReleaseMode) {
      final dir = Directory('assets/pets/fox');
      if (!dir.existsSync()) return null;
      final out = <String, Uint8List>{};
      for (final f in dir.listSync().whereType<File>()) {
        out[f.uri.pathSegments.last] = f.readAsBytesSync();
      }
      return out;
    }
    return null;
  }

  static Map<String, Uint8List>? parseBinaryArchive(Uint8List plain) {
    if (plain.length < 4) return null;
    final data = ByteData.sublistView(plain);
    var offset = 0;
    final count = data.getUint32(offset, Endian.little);
    offset += 4;
    if (count > 256) return null;
    final out = <String, Uint8List>{};
    for (var i = 0; i < count; i++) {
      if (offset + 2 > plain.length) return null;
      final nameLen = data.getUint16(offset, Endian.little);
      offset += 2;
      if (offset + nameLen + 4 > plain.length) return null;
      final name = utf8.decode(plain.sublist(offset, offset + nameLen));
      offset += nameLen;
      final fileLen = data.getUint32(offset, Endian.little);
      offset += 4;
      if (offset + fileLen > plain.length) return null;
      out[name] = Uint8List.fromList(plain.sublist(offset, offset + fileLen));
      offset += fileLen;
    }
    return out;
  }

  static void _ensureTestLoaded() {
    if (_entries.isNotEmpty) return;
    final f = File('tools/vault_sources.json');
    if (!f.existsSync()) return;
    try {
      final decoded = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
      _entries = {for (final e in decoded.entries) e.key: '${e.value}'};
      _verified = _requiredKeys.every((k) => (_entries[k] ?? '').isNotEmpty);
    } catch (_) {}
  }
}
