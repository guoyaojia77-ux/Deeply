import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_tavern/characters/char_wizard.dart';
import 'package:pocket_tavern/core/shield_vault.dart';
import 'package:pocket_tavern/data/characters.dart';
import 'package:pocket_tavern/ext/ext_sheets.dart';
import 'package:pocket_tavern/ext/skill_wizard.dart';
import 'package:pocket_tavern/llm/model_source.dart';
import 'package:pocket_tavern/prompts/ask_prompt.dart';
import 'package:pocket_tavern/prompts/companion_prompt.dart';
import 'package:pocket_tavern/prompts/rp_prompt.dart';

import '../tools/shield_pack.dart' as packer;

void main() {
  test('SHA-256 与 RFC 8439 ChaCha20-Poly1305 标准测试向量匹配', () {
    final sha = packer.sha256Bytes(Uint8List.fromList(utf8.encode('abc')));
    final shaHex = sha.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    expect(shaHex, 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad');

    // RFC 8439 Section 2.8.2 AEAD test vector
    final key = packer.hexToBytes(
      '808182838485868788898a8b8c8d8e8f'
      '909192939495969798999a9b9c9d9e9f',
    );
    final nonce = packer.hexToBytes('070000004041424344454647');
    final aad = packer.hexToBytes('50515253c0c1c2c3c4c5c6c7');
    final plaintext = Uint8List.fromList(
      utf8.encode("Ladies and Gentlemen of the class of '99: If I could offer you only one tip for the future, sunscreen would be it."),
    );

    final (:ciphertext, :tag) = packer.chacha20Poly1305Encrypt(key, nonce, plaintext, aad);
    final ctHex = ciphertext.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    final tagHex = tag.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    expect(
      ctHex,
      'd31a8d34648e60db7b86afbc53ef7ec2a4aded51296e08fea9e2b5a736ee62d6'
      '3dbea45e8ca9671282fafb69da92728b1a71de0a9e060b2905d6a5b67ecd3b36'
      '92ddbd7f2d778b8c9803aee328091b58fab324e4fad675945585808b4831d7bc'
      '3ff4def08e4b7a9de576d26586cec64b6116',
    );
    expect(tagHex, '1ae10b594f09e26a7e902ecbd0600691');

    final decrypted = packer.chacha20Poly1305Decrypt(key, nonce, ciphertext, aad, tag);
    expect(decrypted, plaintext);

    // Tampered tag must fail
    final badTag = Uint8List.fromList(tag)..[0] ^= 0x01;
    expect(packer.chacha20Poly1305Decrypt(key, nonce, ciphertext, aad, badTag), isNull);
  });

  test('加密仓库文件不包含任何明文提示词、品牌或 PNG 文件头', () {
    final coreBytes = File('assets/vault/core.dpk').readAsBytesSync();
    final foxBytes = File('assets/vault/fox.dpk').readAsBytesSync();

    expect(coreBytes.length, greaterThan(100));
    expect(foxBytes.length, greaterThan(1000));
    expect(utf8.decode(coreBytes.sublist(0, 4)), 'DPK1');
    expect(utf8.decode(foxBytes.sublist(0, 4)), 'DPK1');
    expect(coreBytes[4], packer.kindCore);
    expect(foxBytes[4], packer.kindFox);

    bool containsBytes(Uint8List hay, List<int> needle) {
      for (var i = 0; i <= hay.length - needle.length; i++) {
        var ok = true;
        for (var j = 0; j < needle.length; j++) {
          if (hay[i + j] != needle[j]) {
            ok = false;
            break;
          }
        }
        if (ok) return true;
      }
      return false;
    }

    for (final s in ['奉孝', '小郭奉孝', 'Deeply', 'pack.json', '不要揣测用户的身份']) {
      final needle = utf8.encode(s);
      expect(containsBytes(coreBytes, needle), isFalse, reason: 'core.dpk leaked "$s"');
      expect(containsBytes(foxBytes, needle), isFalse, reason: 'fox.dpk leaked "$s"');
    }
    // PNG magic bytes: 89 50 4E 47 0D 0A 1A 0A
    expect(containsBytes(foxBytes, [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]), isFalse);
  });

  test('测试模式下提示词、向导、品牌文案与狐狸形象包可正常解析', () async {
    await ShieldVault.init();
    expect(ShieldVault.verified, isTrue);
    expect(officialAccount, '奉孝的AI工具箱');
    expect(ShieldVault.text('brand_developer'), '开发者：小郭奉孝');

    final ask = buildAskMessages([const LlmMessage('user', '你好')]);
    expect(ask.first.content, contains('Deeply'));
    expect(ask.first.content, contains('不要揣测用户的身份'));

    final companion = buildCompanionMessages(
      ch: defaultCompanion(),
      history: const [],
    );
    expect(companion.first.content, contains('固定的聊天伙伴'));

    final rp = buildRpMessages(
      ch: Character(id: 'c1', name: '沈砚'),
      persona: null,
      history: const [],
      withMood: true,
    );
    expect(rp.first.content, contains('你扮演「沈砚」'));
    expect(rp.last.content, contains('【心情：X】'));

    expect(charWizard.prompt, contains('```deeply-character'));
    expect(skillWizard.prompt, contains('```deeply-skill'));

    final foxFiles = await ShieldVault.loadFoxPack();
    expect(foxFiles, isNotNull);
    expect(foxFiles!.containsKey('pack.json'), isTrue);
    expect(foxFiles.containsKey('idle.png'), isTrue);
  });
}
