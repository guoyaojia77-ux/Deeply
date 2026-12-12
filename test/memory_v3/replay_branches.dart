import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

import 'package:pocket_tavern/kernel/builtin/memory_store.dart';
import 'package:pocket_tavern/kernel/kernel.dart';
import 'package:pocket_tavern/kernel/memory_api.dart';
import 'package:pocket_tavern/memory/v3/import_book.dart';
import 'package:pocket_tavern/memory/v3/store.dart';

import 'replay_driver.dart';

/// 300 轮真实回放（要 DeepSeek 凭证，没凭证自动 skip）。
/// 与 v3 的区别：每整理一批后，把已提交章节同步进「剧情时间线 / 当前章节发展点」分支，
/// 让「问前面剧情能不能答对」在分支预读这套上量一次。
void main() => registerReplay(
  version: 'v3+branches',
  setup: (prefs, chat, character, source) async {
    final memory = SqliteMemoryStore(sqlite3.openInMemory());
    addTearDown(memory.close);
    final container = replayContainer(
      prefs,
      chat,
      character,
      source,
      extra: [nativeMemoryStoreProvider.overrideWith((_) async => memory)],
    );
    container.read(kernelProvider);
    await container.read(nativeMemoryStoreProvider.future);
    await Future<void>.delayed(Duration.zero);
    return container;
  },
  afterBatch: (container, chat) async {
    final memory = await container.read(nativeMemoryStoreProvider.future);
    if (memory == null) return;
    final episodes = await memory.episodes(chat.id);
    final characterId = chat.characterId;
    if (episodes.isEmpty || characterId == null) return;
    final scope = MemScope.character(characterId);
    if (await memory.profile(scope) == null) {
      await seedBranches(memory, scope: scope, template: storyBranchTemplate);
    }
    var profile = await memory.profile(scope);
    if (profile == null) return;
    final timeline = [
      for (final (index, episode) in episodes.indexed)
        '· 第${index + 1}段：${episode.text.split('\n').first}'.trim(),
    ].join('\n');
    final committed = await memory.commit([
      BranchOp(scope: scope, action: 'edit', branch: '剧情时间线', text: timeline,
        basedOnVersion: profile.version),
    ], origin: 'user');
    if (committed.rejected.isNotEmpty) {
      debugPrint('回放分支写入失败：${committed.rejected.first.reason}');
      return;
    }
    profile = await memory.profile(scope);
    if (profile == null) return;
    await memory.commit([
      BranchOp(scope: scope, action: 'edit', branch: '当前章节发展点', text: episodes.last.text,
        basedOnVersion: profile.version),
    ], origin: 'user');
  },
);
