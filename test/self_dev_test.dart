import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pocket_tavern/kernel/builtin/self_dev.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('文档目录覆盖每份打包文档，SDK 能按章节取', () async {
    final catalog = await readDoc('', 1);
    for (final name in selfDevDocs.keys) {
      expect(catalog, contains('■ $name：'));
    }
    final slots = await readDoc('SDK#插槽', 1);
    expect(slots, contains('message.footer'));
    expect(await readDoc('SDK#没有这章', 1), contains('没有章节'));
  });

  test('每个示例都打包进来了，能读到代码', () async {
    final list = await readExample('');
    for (final id in selfDevExamples) {
      expect(list, contains('- $id：'));
    }
    final code = await readExample('reply-tools');
    expect(code, contains('===== main.js ====='));
    expect(code, contains("deeply.slots.contribute('message.footer'"));
  });

  test('长文本分页，页尾说明还有几页', () {
    final text = 'a' * 30000;
    expect(paged(text, 1), endsWith('（第 1/3 页，要看下一页传 page=2）'));
    expect(paged(text, 3), endsWith('（第 3/3 页）'));
    expect(paged('短', 1), '短');
  });

  test('读网页：去掉脚本和标签；拒绝内网和非 http 地址', () async {
    final client = MockClient((request) async => http.Response.bytes(
      utf8.encode('<html><script>bad()</script><h1>插件仓库</h1><p>main.js 写法</p></html>'), 200,
      headers: {'content-type': 'text/html; charset=utf-8'}));
    final text = await webFetch(client, 'https://example.com/x', 1);
    expect(text, contains('插件仓库'));
    expect(text, contains('main.js 写法'));
    expect(text, isNot(contains('bad()')));
    await expectLater(webFetch(client, 'http://192.168.1.2/', 1), throwsFormatException);
    await expectLater(webFetch(client, 'file:///etc/passwd', 1), throwsFormatException);
  });
}
