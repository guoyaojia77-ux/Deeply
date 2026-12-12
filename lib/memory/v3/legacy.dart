import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../data/models.dart';
import '../../kernel/memory_api.dart';
import 'codec.dart';
import 'store.dart';

const legacyPrefs = <String, String>{
  'globalMemoryEntries': 'memory.json',
  'characterMemoryEntries': 'character_memory.json',
  'recentChatTopics': 'recent_chats.json',
  'knowledgeBases': 'knowledge_bases.json',
};

Map<String, Map<String, Json>> mapLegacy(List<Chat>? chats, Map<String, String> files) {
  final records = <String, Json>{};
  final episodes = <String, Json>{};
  final cursors = <String, Json>{};
  final scopes = <String, Json>{};
  final profiles = <String, Json>{};
  final libraries = <String, Json>{};
  final quarantine = <String, Json>{};
  final now = DateTime.now();
  String id(String key) => 'legacy:${base64Url.encode(utf8.encode(key))}';

  void record(String key, String scope, String kind, String text, DateTime at,
      {String? title, String? source, int importance = 1}) {
    if (text.trim().isEmpty) return;
    final record = MemoryRecord(id: id(key), scope: scope, kind: kind, text: text, title: title, createdAt: at,
      sources: source == null ? [] : [MemSource(chatId: source)], origin: 'migrate', importance: importance);
    records[record.id] = record.toJson();
  }

  for (final chat in chats ?? const <Chat>[]) {
    final scope = MemScope.chat(chat.id);
    final messages = chat.messages;
    final legacy = chat.legacyMemory;
    final memory = strings(legacy['memory']);
    final summary = legacy['summary'] as String? ?? '';
    final summaryUpTo = legacy['summaryUpTo'] as int? ?? 0;
    final kbIds = strings(legacy['kbIds']);
    final kbAutoSync = legacy['kbAutoSync'] as String?;
    final kbSyncedThrough = legacy['kbSyncedThrough'] as String?;
    final rememberedThrough = legacy['rememberedThrough'] as String?;
    for (var i = 0; i < memory.length; i++) {
      record('$scope:$i:${memory[i]}', scope, MemKind.fact, memory[i], chat.updated, source: chat.id);
    }
    if (summary.trim().isNotEmpty && messages.isNotEmpty && summaryUpTo > 0) {
      final i = summaryUpTo.clamp(1, messages.length) - 1;
      final episode = Episode(id: id('$scope:summary'), chatId: chat.id, fromMsgId: messages.first.id,
        toMsgId: messages[i].id, text: summary, createdAt: chat.updated, legacy: true);
      episodes[episode.id] = episode.toJson();
    } else if (summary.trim().isNotEmpty) {
      quarantine[id('$scope:summary')] = {'table': 'legacy', 'chatId': chat.id, 'text': summary,
        'error': '旧摘要缺少可核对的原文范围'};
    }
    if (kbIds.isNotEmpty || kbAutoSync != null) {
      scopes[chat.id] = {'ids': {...kbIds, if (kbAutoSync case final String id) id}.toList()};
    }
    final positions = [
      summaryUpTo - 1,
      messages.indexWhere((m) => m.id == rememberedThrough),
      if (kbAutoSync != null || kbSyncedThrough != null)
        messages.indexWhere((m) => m.id == kbSyncedThrough),
    ];
    final first = positions.reduce((a, b) => a < b ? a : b);
    if (first >= 0 && first < messages.length) cursors[chat.id] = {'msgId': messages[first].id};
  }

  Object? file(String name) => files[name] == null ? null : jsonDecode(files[name]!);
  DateTime at(Json row, String key) =>
      row[key] is int ? DateTime.fromMillisecondsSinceEpoch(row[key] as int) : now;

  final about = <String>[];
  for (final raw in file('memory.json') as List? ?? const []) {
    final row = object(raw);
    final text = row['text'] as String;
    if (row['kind'] == 'me') {
      if (text.trim().isNotEmpty) about.add(text);
    } else {
      record('user:${row['id']}', MemScope.user, MemKind.fact, text, at(row, 'createdAt'),
        source: row['sourceChatId'] as String?);
    }
  }
  if (about.isNotEmpty) {
    profiles['user:1'] = Profile(scope: MemScope.user, text: about.join('\n'), version: 1, updatedAt: now, origin: 'migrate').toJson();
  }
  for (final entry in object(file('character_memory.json') ?? const {}).entries) {
    final row = object(entry.value);
    final scope = MemScope.character(entry.key);
    final items = strings(row['items']);
    for (var i = 0; i < items.length; i++) {
      record('$scope:$i:${items[i]}', scope, MemKind.event, items[i], at(row, 'updatedAt'));
    }
    record('$scope:summary', scope, MemKind.event, row['summary'] as String? ?? '', at(row, 'updatedAt'), title: '旧摘要');
  }
  for (final raw in file('recent_chats.json') as List? ?? const []) {
    final row = object(raw);
    final chat = row['chatId'] as String;
    record('recent:$chat', MemScope.user, MemKind.event, row['text'] as String, at(row, 'at'), source: chat, importance: 0);
  }
  for (final raw in file('knowledge_bases.json') as List? ?? const []) {
    final row = object(raw);
    final library = Library(id: row['id'] as String, name: row['name'] as String, createdAt: at(row, 'createdAt'));
    libraries[library.id] = library.toJson();
    for (final raw in row['entries'] as List) {
      final entry = object(raw);
      record('library:${library.id}:${entry['id']}', MemScope.library(library.id), MemKind.setting,
        entry['content'] as String, at(entry, 'updatedAt'), title: entry['title'] as String,
        source: entry['sourceChatId'] as String?);
    }
  }
  return {'records': records, 'episodes': episodes, 'cursors': cursors,
    'chat_scopes': scopes, 'profiles': profiles, 'libraries': libraries, 'quarantine': quarantine};
}

Future<void> migrateLegacy(SqliteMemoryStore store, Directory directory, SharedPreferences prefs, List<Chat> chats) async {
  if (store.metadata('legacy')?['done'] == true) return;
  final files = <String, String>{
    for (final entry in legacyPrefs.entries)
      if (prefs.getString(entry.key) case final String value) entry.value: value,
  };
  final archive = Archive();
  void add(String name, String value) {
    final bytes = utf8.encode(value);
    archive.addFile(ArchiveFile(name, bytes.length, bytes));
  }
  add('chats.json', jsonEncode([for (final chat in chats) chat.toJson()]));
  files.forEach(add);
  final backup = File('${directory.path}/legacy-backup-${DateTime.now().microsecondsSinceEpoch}.zip');
  final temporary = File('${backup.path}.tmp');
  await temporary.writeAsBytes(ZipEncoder().encode(archive), flush: true);
  await temporary.rename(backup.path);
  store.importLegacy(mapLegacy(chats, files), firstRun: true);
}


Map<String, dynamic> chatBackupJson(Chat chat) => chat.toJson()
  ..remove('memory')
  ..remove('summary')
  ..remove('summaryUpTo')
  ..remove('summaryHistory')
  ..remove('kbIds')
  ..remove('kbAutoSync')
  ..remove('kbSyncedThrough')
  ..remove('kbFollowFrom')
  ..remove('rememberedThrough');

/// 迁移可回退（v1.4）：旧档案迁成「概要」分支后，需要时可以退回迁移前的平铺档案。
/// 做法是归档除「概要」外的所有分支，再把最早一版（迁移前的原文）写回概要；每一步都是新版本，仍可再撤销。
Future<bool> rollbackProfileBranches(MemoryStore store, String scope) async {
  final history = await store.profileHistory(scope);
  if (history.isEmpty) return false;
  final original = history.last.text;
  var profile = history.first;
  for (final branch in profile.activeBranches.where((branch) => branch.id != MemoryBranch.overviewId).toList()) {
    final result = await store.commit([
      BranchOp(scope: scope, action: 'archive', branch: branch.id, basedOnVersion: profile.version),
    ], origin: 'user');
    if (result.rejected.isNotEmpty) return false;
    final next = await store.profile(scope);
    if (next == null) return false;
    profile = next;
  }
  final result = await store.commit([
    ProfileOp(scope: scope, text: original, basedOnVersion: profile.version),
  ], origin: 'user');
  return result.rejected.isEmpty;
}
