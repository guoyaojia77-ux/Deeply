import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_tavern/kernel/memory_api.dart';
import 'package:pocket_tavern/kernel/builtin/models.dart'
    show UnavailableModelSource;
import 'package:pocket_tavern/memory/v3/codec.dart';
import 'package:pocket_tavern/memory/v3/consolidate.dart';

void main() {
  final files =
      Directory('test/fixtures/memory_v3')
          .listSync()
          .whereType<File>()
          .where(
            (file) => file.uri.pathSegments.last.startsWith('consolidate_'),
          )
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));
  if (files.isEmpty) throw StateError('找不到整理器 fixtures');
  for (final file in files) {
    test(file.uri.pathSegments.last, () {
      final fixture = object(jsonDecode(file.readAsStringSync()));
      final raw = fixture['raw'] as String;
      final data = object(fixture['request']);
      final expected = object(fixture['expect']);
      final scopes = strings(data['scopes']).toSet();
      final characterScope = scopes
          .where((s) => MemScope.kindOf(s) == 'character')
          .firstOrNull;
      final chatScope = scopes
          .where((s) => MemScope.kindOf(s) == 'chat')
          .firstOrNull;
      final at = DateTime.utc(2026);
      // 语料只有输出里的引用，没有原始 messages。把引用作为本次请求的消息 id。
      final ids = {
        'first',
        for (final match in RegExp(
          r'"msgs"\s*:\s*(\[[^\]]*\])',
        ).allMatches(raw))
          ...strings(jsonDecode(match[1]!)),
        'last',
      };
      final request = ConsolidateRequest(
        chatId: chatScope == null ? 'ch1' : MemScope.idOf(chatScope)!,
        mode: data['mode'] as String,
        characterId: characterScope == null
            ? null
            : MemScope.idOf(characterScope),
        reason: 'manual',
        messages: [for (final id in ids) (id: id, role: 'user', text: id)],
        related: [
          for (final item in (data['related'] as List).map(object))
            MemoryRecord(
              id: item['id'] as String,
              scope: item['scope'] as String,
              kind: item['kind'] as String,
              text: item['id'] as String,
              createdAt: at,
              origin: 'user',
            ),
        ],
        profiles: [
          for (final entry in object(data['profiles']).entries)
            Profile(
              scope: entry.key,
              text: '',
              version: entry.value as int,
              updatedAt: at,
              origin: 'user',
            ),
        ],
        source: const UnavailableModelSource(),
        provider: 'fixture',
        model: 'fixture-model',
      );
      final result = parseConsolidation(raw, request, scopes: scopes);
      expect(result.error == null, expected['episode']);
      if (result.error != null) {
        expect(result.ops, isEmpty);
        expect(result.rejected, isEmpty);
        return;
      }
      final episode = result.ops.whereType<EpisodeOp>().single;
      final allowed = requestScopes(request, scopes);
      expect(validOp(episode, request, allowed), isTrue);
      expect(episode.model, request.model);
      final rows = decodeConsolidationObject(raw)['ops'] as List;
      final applied = <int>[];
      final accepted = <Map<String, Object?>>[];
      final rejected = <Map<String, Object?>>[];
      for (final (index, row) in rows.indexed) {
        final checked = validateOperations([row], request, allowed);
        if (checked.rejected.isEmpty) {
          applied.add(index);
          accepted.add(checked.ops.single.toJson());
        } else {
          rejected.add({
            'index': index,
            'reason': checked.rejected.single.reason,
          });
        }
      }
      expect(applied, expected['applied']);
      expect(rejected, expected['rejected']);
      expect(result.ops.skip(1).map((op) => op.toJson()), accepted);
      expect(
        result.rejected.map((r) => r.reason),
        rejected.map((r) => r['reason']),
      );
    });
  }
}
