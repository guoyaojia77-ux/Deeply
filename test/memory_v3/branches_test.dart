import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

import 'package:pocket_tavern/kernel/builtin/context_budget.dart';
import 'package:pocket_tavern/kernel/builtin/models.dart' show UnavailableModelSource;
import 'package:pocket_tavern/kernel/memory_api.dart';
import 'package:pocket_tavern/memory/v3/branches.dart';
import 'package:pocket_tavern/memory/v3/consolidate.dart';
import 'package:pocket_tavern/memory/v3/import_book.dart';
import 'package:pocket_tavern/memory/v3/legacy.dart';
import 'package:pocket_tavern/memory/v3/store.dart';

Profile branchProfile({String scope = 'character:fox', int version = 3}) => Profile(
  scope: scope,
  version: version,
  updatedAt: DateTime(2026),
  origin: 'user',
  branches: [
    const MemoryBranch(id: 'characters', name: '角色表', summary: '出场人物', text: '沈砚、沈菱', pinned: true, order: 0),
    const MemoryBranch(id: 'current', name: '当前章节发展点', summary: '停在码头', text: '雨夜，码头。', pinned: true, order: 1),
    MemoryBranch(id: 'worldview', name: '世界观', summary: '1939 年上海', text: '上海' * 400, order: 2),
    const MemoryBranch(id: 'timeline', name: '剧情时间线', summary: '从霞飞路开始', text: '霞飞路 73 号 → 百乐门', order: 3),
  ],
);

ConsolidateRequest consolidateRequest(List<Profile> profiles, {String mode = 'rp', String? characterId = 'fox'}) =>
    ConsolidateRequest(
      chatId: 'one',
      mode: mode,
      characterId: characterId,
      reason: 'auto',
      messages: const [(id: 'm1', role: 'user', text: '在码头等了一夜')],
      related: const [],
      profiles: profiles,
      source: const UnavailableModelSource(),
      provider: 'test',
      model: 'main',
    );

ConsolidateResult parseBranchOp(String op, {List<Profile>? profiles}) => parseConsolidation(
  '{"episode":"一段剧情","ops":[$op]}',
  consolidateRequest(profiles ?? [branchProfile()]),
);

void main() {
  late Database database;
  late SqliteMemoryStore store;

  setUp(() {
    database = sqlite3.openInMemory();
    store = SqliteMemoryStore(database);
  });
  tearDown(() => store.close());

  Future<Profile> current([String scope = 'character:fox']) async => (await store.profile(scope))!;

  test('分支增删改与撤销，整篇 ProfileOp 不再压平分支树', () async {
    await store.commit([
      const BranchOp(scope: 'character:fox', action: 'add', branch: 'characters', name: '角色表',
        summary: '出场人物', text: '沈砚', pinned: true, order: 0, basedOnVersion: 0),
    ], origin: 'user');
    var profile = await current();
    expect(profile.activeBranches.map((b) => (b.name, b.text, b.pinned)), [('角色表', '沈砚', true)]);

    final edit = await store.commit([
      BranchOp(scope: 'character:fox', action: 'edit', branch: '角色表', summary: '出场人物与关系',
        text: '沈砚、沈菱', basedOnVersion: profile.version),
    ], origin: 'auto');
    expect(edit.rejected, isEmpty);
    profile = await current();
    expect(profile.activeBranches.single.text, '沈砚、沈菱');
    expect(profile.activeBranches.single.history.map((v) => v.text), ['沈砚']);

    await store.commit([
      BranchOp(scope: 'character:fox', action: 'rename', branch: '角色表', name: '人物',
        basedOnVersion: profile.version),
    ], origin: 'user');
    profile = await current();
    expect(profile.activeBranches.single.name, '人物');
    expect(profile.activeBranches.single.history, hasLength(2));

    // 整篇档案写入只换「概要」分支，不把已有分支冲掉。
    await store.commit([ProfileOp(scope: 'character:fox', text: '整篇概要', basedOnVersion: profile.version)],
        origin: 'user');
    profile = await current();
    expect(findBranch(profile, '人物')?.text, '沈砚、沈菱');
    expect(findBranch(profile, '概要')?.text, '整篇概要');
    expect(profile.text, contains('整篇概要'));

    // 常驻分支不能归档（提交被拒，不吞错）。
    final rejected = await store.commit([
      BranchOp(scope: 'character:fox', action: 'archive', branch: '人物', basedOnVersion: profile.version),
    ], origin: 'user');
    expect(rejected.rejected.single.reason, isNotEmpty);

    await store.commit([
      BranchOp(scope: 'character:fox', action: 'add', branch: 'timeline', name: '剧情时间线',
        summary: '起点', text: '两位在码头碰面', basedOnVersion: profile.version),
    ], origin: 'user');
    profile = await current();
    final archived = await store.commit([
      BranchOp(scope: 'character:fox', action: 'archive', branch: '剧情时间线', basedOnVersion: profile.version),
    ], origin: 'user');
    profile = await current();
    expect(profile.activeBranches.map((b) => b.name), isNot(contains('剧情时间线')));
    expect(await store.undo(archived.undoToken!), isTrue);
    profile = await current();
    expect(profile.activeBranches.map((b) => b.name), contains('剧情时间线'));
  });

  test('旧档案迁移成「概要」分支，可回退到迁移前的平铺档案', () async {
    store.importLegacy(mapLegacy(null, {
      'memory.json': jsonEncode([
        {'id': 'me', 'kind': 'me', 'text': '我叫小禾\n在成都读研', 'createdAt': 1},
      ]),
    }), firstRun: true);
    final migrated = await current('user');
    expect(migrated.activeBranches.single.id, MemoryBranch.overviewId);
    expect(migrated.activeBranches.single.name, '概要');
    expect(migrated.text, '我叫小禾\n在成都读研');

    await store.commit([
      BranchOp(scope: 'user', action: 'add', branch: 'prefs', name: '偏好', summary: '口味',
        text: '爱喝美式', basedOnVersion: migrated.version),
    ], origin: 'user');
    final withBranch = await current('user');
    await store.commit([
      BranchOp(scope: 'user', action: 'rename', branch: '概要', name: '迁移前', basedOnVersion: withBranch.version),
    ], origin: 'user');

    expect(await rollbackProfileBranches(store, 'user'), isTrue);
    final rolled = await current('user');
    expect(rolled.activeBranches.single.id, MemoryBranch.overviewId);
    expect(rolled.text, '我叫小禾\n在成都读研');
    expect(findBranch(rolled, '偏好'), isNull);
    expect(await store.profileHistory('user'), isNotEmpty);
  });

  test('预读：目录必带、常驻必带、预算不足退摘要、点名分支无条件带全文', () async {
    final profile = branchProfile();
    final request = ContextRequest(
      chatId: 'one',
      mode: 'rp',
      provider: 'test',
      totalTokens: 6000,
      fixedTokens: 0,
      messages: const [(id: 'm1', tokens: 50)],
      coveredThrough: 'm1',
      episodes: const [],
      hits: const [],
      profiles: [profile],
      focusText: '码头 上海',
    );
    final plan = await DefaultContextBudget().allocate(request);
    expect(plan.branchIds, contains('worldview'));
    final rendered = renderProfile(profile, fullBranchIds: plan.branchIds.toSet());
    expect(rendered, contains('【记忆目录】'));
    for (final name in ['角色表', '当前章节发展点', '世界观', '剧情时间线']) {
      expect(rendered, contains(name));
    }
    expect(rendered, contains('沈砚、沈菱'));
    expect(rendered, contains('上海' * 400));

    // 预算极小：非常驻分支只留目录摘要，目录和常驻全文仍在。
    final tight = ContextRequest(
      chatId: 'one',
      mode: 'rp',
      provider: 'site',
      totalTokens: 100,
      fixedTokens: 0,
      messages: const [(id: 'm1', tokens: 50)],
      coveredThrough: 'm1',
      episodes: const [],
      hits: const [],
      profiles: [profile],
      focusText: '上海',
    );
    final tightPlan = await DefaultContextBudget().allocate(tight);
    expect(tightPlan.branchIds, isEmpty);
    final tightText = renderProfile(profile, fullBranchIds: tightPlan.branchIds.toSet());
    expect(tightText, contains('【记忆目录】'));
    expect(tightText, contains('沈砚、沈菱'));
    expect(tightText, isNot(contains('上海' * 400)));

    // 上一轮点名要「世界观」：再紧也要带全文。
    final asked = ContextRequest(
      chatId: 'one',
      mode: 'rp',
      provider: 'site',
      totalTokens: 100,
      fixedTokens: 0,
      messages: const [(id: 'm1', tokens: 50)],
      coveredThrough: 'm1',
      episodes: const [],
      hits: const [],
      profiles: [profile],
      requestedBranches: const {'世界观'},
    );
    final askedPlan = await DefaultContextBudget().allocate(asked);
    expect(askedPlan.branchIds, contains('worldview'));
    expect(renderProfile(profile, fullBranchIds: askedPlan.branchIds.toSet()), contains('上海' * 400));
  });

  test('无 tools 的约定标记与整理文本剥离', () {
    expect(requestedBranchNames('说到这。[[记忆分支:世界观]]'), {'世界观'});
    expect(requestedBranchNames('[[记忆分支：角色表]]'), {'角色表'});
    expect(requestedBranchNames('没有标记'), isEmpty);
    expect(stripBranchMarkers('正文\n[[记忆分支:世界观]]'), '正文');
    expect(branchFullText(findBranch(branchProfile(), '角色表')!), contains('沈砚、沈菱'));
  });

  test('BranchOp 解析白名单：动作、版本、目标、范围、常驻、附图逐条拒绝', () {
    final valid = parseBranchOp('{"op":"branch","scope":"character:fox","action":"edit",'
        '"branch":"世界观","summary":"上海","text":"新的世界观","basedOnVersion":3}');
    expect(valid.error, isNull);
    expect(valid.ops.last, isA<BranchOp>());
    expect(valid.rejected, isEmpty);

    final cases = <String, String>{
      '{"op":"branch","scope":"character:fox","action":"delete","branch":"世界观","basedOnVersion":3}': 'op_invalid',
      '{"op":"branch","scope":"character:fox","action":"edit","branch":"世界观","text":"x","basedOnVersion":2}':
          'profile_version',
      '{"op":"branch","scope":"character:fox","action":"edit","branch":"没有这个","text":"x","basedOnVersion":3}':
          'target_unknown',
      '{"op":"branch","scope":"character:fox","action":"archive","branch":"角色表","basedOnVersion":3}': 'op_invalid',
      '{"op":"branch","scope":"character:fox","action":"add","name":"世界观","text":"x","basedOnVersion":3}':
          'op_invalid',
      '{"op":"branch","scope":"chat:one","action":"add","name":"新分支","text":"x","basedOnVersion":3}': 'scope_denied',
      '{"op":"branch","scope":"character:fox","action":"edit","branch":"世界观","text":"x","pinned":true,'
          '"basedOnVersion":3}': 'op_invalid',
    };
    for (final entry in cases.entries) {
      final parsed = parseBranchOp(entry.key);
      expect(parsed.rejected.single.reason, entry.value, reason: entry.key);
      expect(parsed.ops.whereType<BranchOp>(), isEmpty, reason: entry.key);
    }

    // 附图只能由宿主挂：整理器给出的 attachments 一律拒绝。
    final withImage = parseBranchOp('{"op":"add","scope":"character:fox","kind":"event","text":"半枚铜钱",'
        '"attachments":[{"id":"a1","name":"a.png","mime":"image/png","description":"铜钱"}]}');
    expect(withImage.rejected.single.reason, 'op_invalid');
  });

  test('图片附件随整库导出恢复', () async {
    final attachmentId = await store.putAttachment(const [1, 2, 3, 4],
        name: 'coin.png', mime: 'image/png', description: '半枚铜钱，边缘有缺口');
    await store.commit([
      AddOp(scope: 'character:fox', kind: 'event', text: '沈砚亮出半枚铜钱', attachments: [
        MemAttachment(id: attachmentId, name: 'coin.png', mime: 'image/png',
            description: '半枚铜钱，边缘有缺口', bytes: 4),
      ]),
    ], origin: 'user');
    final exported = await store.export();

    final restoredDatabase = sqlite3.openInMemory();
    final restored = SqliteMemoryStore(restoredDatabase);
    addTearDown(restored.close);
    await restored.restore(exported);
    expect(await restored.attachmentBytes(attachmentId), [1, 2, 3, 4]);
    final record = (await restored.records()).single;
    expect(record.attachments.single.description, '半枚铜钱，边缘有缺口');
    expect(record.text, '沈砚亮出半枚铜钱');
  });

  test('导入一本书：先按目录模板建树，再逐章补发展点', () async {
    expect(await seedBranches(store, scope: 'library:k1', template: bookBranchTemplate), isTrue);
    var profile = await current('library:k1');
    expect(profile.activeBranches.map((b) => b.name),
        ['作者喜好', '角色表', '世界观', '世界设定', '剧情时间线', '当前章节发展点']);
    expect(profile.activeBranches.where((b) => b.pinned).map((b) => b.name), ['角色表', '当前章节发展点']);
    final version = profile.version;
    expect(await seedBranches(store, scope: 'library:k1', template: bookBranchTemplate), isTrue);
    expect((await current('library:k1')).version, version);

    expect(await appendChapter(store, scope: 'library:k1',
        chapter: (title: '第一章', summary: '沈砚收到半枚铜钱')), isTrue);
    expect(await appendChapter(store, scope: 'library:k1',
        chapter: (title: '第二章', summary: '名单藏在留声机唱片夹层')), isTrue);
    profile = await current('library:k1');
    expect(findBranch(profile, '剧情时间线')!.text, allOf(contains('第一章'), contains('第二章')));
    expect(findBranch(profile, '当前章节发展点')!.text, contains('留声机'));
  });
}
