import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

import 'package:pocket_tavern/chat/context_budget.dart';
import 'package:pocket_tavern/kernel/builtin/context_budget.dart';
import 'package:pocket_tavern/kernel/memory_api.dart';
import 'package:pocket_tavern/memory/v3/branches.dart';
import 'package:pocket_tavern/memory/v3/import_book.dart';
import 'package:pocket_tavern/memory/v3/recall.dart';
import 'package:pocket_tavern/memory/v3/store.dart';

/// 300 轮回放语料的**离线**评测：不用模型、不要凭证。
///
/// 它量的不是「模型答得对不对」，而是「答对所需的材料有没有进这一轮的请求」：
/// 把每 6 轮切成一段（不走模型，保留原文），建好分支树，然后按问题走一遍
/// 召回 + `DefaultContextBudget`，看注入内容里能不能找到问题的关键词。
/// 真模型上的生成召回率看 `replay_branches.dart`（需要凭证）。
void main() {
  for (final mode in ['companion', 'rp']) {
    test('离线上下文召回 / $mode', () async {
      final fixture = jsonDecode(await File('test/fixtures/memory_v3/replay_$mode.json').readAsString()) as Map;
      final character = fixture['character'] as Map;
      final rounds = (fixture['rounds'] as List).cast<Map>();
      final questions = (fixture['questions'] as List).cast<Map>();
      final chatId = 'replay-$mode';
      final store = SqliteMemoryStore(sqlite3.openInMemory());
      addTearDown(store.close);

      final messages = <({String id, String role, String text, DateTime at})>[
        for (final (index, round) in rounds.indexed) ...[
          (id: 'u$index', role: 'user', text: round['u'] as String, at: DateTime(2026)),
          (id: 'a$index', role: 'assistant', text: round['a'] as String, at: DateTime(2026)),
        ],
      ];
      await store.indexMessages(chatId, messages);

      final chapters = <List<Map>>[];
      for (var start = 0; start < rounds.length; start += 6) {
        final end = start + 6 > rounds.length ? rounds.length : start + 6;
        chapters.add(rounds.sublist(start, end));
      }
      for (final chapter in chapters) {
        final first = (chapter.first['n'] as int) - 1;
        final last = (chapter.last['n'] as int) - 1;
        await store.commit([
          EpisodeOp(chatId: chatId, fromMsgId: 'u$first', toMsgId: 'a$last',
            text: chapter.map((round) => '${round['u']}\n${round['a']}').join('\n')),
        ], origin: 'user', chatId: chatId, advanceCursorTo: 'a$last');
      }

      final scope = MemScope.character(character['id'] as String);
      await seedBranches(store, scope: scope, template: storyBranchTemplate);
      final initial = (await store.profile(scope))!;
      await store.commit([
        BranchOp(scope: scope, action: 'edit', branch: '剧情时间线', basedOnVersion: initial.version,
          text: [for (final (index, part) in chapters.indexed) '· 第${index + 1}段：${part.first['u']}'].join('\n')),
      ], origin: 'user');
      final afterTimeline = (await store.profile(scope))!;
      await store.commit([
        BranchOp(scope: scope, action: 'edit', branch: '当前章节发展点', basedOnVersion: afterTimeline.version,
          text: chapters.last.map((round) => '${round['u']}\n${round['a']}').join('\n')),
      ], origin: 'user');
      final built = (await store.profile(scope))!;
      expect(branchDirectory(built).contains('当前章节发展点'), isTrue);

      final episodes = await store.episodes(chatId);
      final costs = [
        for (final message in messages) (id: message.id, tokens: estimateTokens(message.text).ceil()),
      ];
      final covered = messages.last.id;

      for (final budget in [kSiteWindowTokens, 100000]) {
        var found = 0;
        for (final question in questions) {
          final focus = question['q'] as String;
          final recalled = await searchMemoryStore(store, MemoryQuery(
            text: focus, scopes: {MemScope.chat(chatId)}, layers: const {'record', 'episode'}, limit: 8,
          ));
          final plan = await DefaultContextBudget().allocate(ContextRequest(
            chatId: chatId, mode: mode, characterId: character['id'] as String, provider: 'test',
            totalTokens: budget, fixedTokens: 0, messages: costs, coveredThrough: covered,
            episodes: episodes, hits: recalled, profiles: [built], focusText: focus,
          ));
          final injected = StringBuffer(renderProfile(built, fullBranchIds: plan.branchIds.toSet()));
          final selectedEpisodes = plan.episodeIds.toSet();
          for (final episode in episodes) {
            if (selectedEpisodes.contains(episode.id)) injected.writeln(episode.text);
          }
          final selectedHits = plan.hitIds.toSet();
          for (final hit in recalled) {
            if (selectedHits.contains(hit.id)) injected.writeln(hit.text);
          }
          final start = messages.indexWhere((message) => message.id == plan.rawFrom);
          for (final message in messages.skip(start < 0 ? messages.length : start)) {
            injected.writeln(message.text);
          }
          if ((question['keywords'] as List).cast<String>().any(injected.toString().contains)) found++;
        }
        // ignore: avoid_print
        print('离线上下文召回 $mode（$budget tokens）：$found/${questions.length} '
            '(${(100 * found / questions.length).toStringAsFixed(1)}%)');
        expect(found, greaterThan(0));
      }
    });
  }
}
