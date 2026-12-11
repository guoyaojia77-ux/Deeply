import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_tavern/chat/chat_search.dart';
import 'package:pocket_tavern/core/settings.dart';
import 'package:pocket_tavern/data/characters.dart';
import 'package:pocket_tavern/data/chat_store.dart';
import 'package:pocket_tavern/data/folders.dart';
import 'package:pocket_tavern/data/models.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('合集：新建重名加序号、改名带走对话、删除后对话留着、撤销放回', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final a = Chat(id: 'a', title: '甲');
    final c = ProviderContainer(
      overrides: [
        prefsProvider.overrideWithValue(prefs),
        initialChatsProvider.overrideWithValue([a]),
      ],
    );
    addTearDown(c.dispose);
    final f = c.read(foldersProvider.notifier);
    expect(f.add(' 工作 '), '工作');
    expect(f.add('工作'), '工作 2');
    a.folder = '工作';
    f.rename('工作', '上班');
    expect(a.folder, '上班');
    expect(c.read(foldersProvider), ['上班', '工作 2']);
    final moved = f.remove('上班');
    expect(a.folder, isNull);
    expect(c.read(foldersProvider), ['工作 2']);
    f.restore(0, '上班', moved);
    expect(a.folder, '上班');
    expect(prefs.getStringList('chatFolders'), ['上班', '工作 2']);
  });

  test('改名优先：角色对话用 alias', () {
    final ch = Chat(id: 'r', mode: 'rp', alias: '我的江湖');
    expect(chatTitleFor(ch, null), '我的江湖');
  });

  test('搜索命中内容时带消息 id', () {
    final ch = Chat(
      id: 'x',
      messages: [Msg(id: 'm1', role: 'user', content: '今天吃火锅')],
    );
    expect(matchChat(ch, '新对话', '火锅')!.msgId, 'm1');
  });
}
