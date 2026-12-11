import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_tavern/chat/chat_search.dart';
import 'package:pocket_tavern/data/models.dart';

void main() {
  final c = Chat(
    id: 'a',
    title: '周末去哪玩',
    messages: [
      Msg(id: '1', role: 'user', content: '推荐一家杭州的火锅店'),
      Msg(id: '2', role: 'assistant', content: '可以试试西湖边那家，\n锅底很香。'),
    ],
  );

  test('空关键词全部显示', () => expect(matchChat(c, c.title, '  ')?.snippet, isNull));
  test('标题命中不带摘录', () {
    final m = matchChat(c, c.title, '周末');
    expect(m, isNotNull);
    expect(m!.snippet, isNull);
  });
  test('内容命中带一小段原文，换行压成空格', () {
    expect(matchChat(c, c.title, '锅底')!.snippet, '可以试试西湖边那家， 锅底很香。');
    expect(matchChat(c, c.title, '火锅')!.snippet, contains('火锅店'));
  });
  test('英文不分大小写', () {
    final d = Chat(
      id: 'b',
      messages: [Msg(id: '1', role: 'user', content: 'Hello DeepSeek')],
    );
    expect(matchChat(d, '新对话', 'deepseek'), isNotNull);
  });
  test('没找到返回 null', () => expect(matchChat(c, c.title, '天气'), isNull));
}
