// 用真实导出包测导入：DS_ZIP=本地 zip 路径，DS_URL=导出链接（都可选，没有就跳过）。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_tavern/data/import/deepseek_export.dart';
import 'package:pocket_tavern/data/import/zip_remote.dart';
import 'package:pocket_tavern/data/models.dart';

void main() {
  final zipPath = Platform.environment['DS_ZIP'];
  final url = Platform.environment['DS_URL'];

  void report(String tag, List<Chat> chats, Stopwatch sw) {
    final msgs = chats.fold<int>(0, (a, c) => a + c.messages.length);
    final multi = chats.fold<int>(0, (a, c) => a + c.messages.where((m) => m.versions.length > 1).length);
    final withThink = chats.fold<int>(0, (a, c) => a + c.messages.where((m) => m.reasoning.isNotEmpty).length);
    // ignore: avoid_print
    print(
      '$tag: ${chats.length} chats, $msgs msgs, $multi multi-version, $withThink with thinking, ${sw.elapsedMilliseconds} ms',
    );
  }

  test('local zip', () async {
    if (zipPath == null) return;
    final sw = Stopwatch()..start();
    final ex = await DeepSeekExport.open(FileRange(File(zipPath)));
    // ignore: avoid_print
    print('sessions ${ex.sessions.length}, images ${ex.images.length} (${ex.imageBytes ~/ 1048576} MB)');
    final chats = await ex.run();
    report('local', chats, sw);
    expect(chats.length, greaterThan(200));
    expect(chats.every((c) => c.id.startsWith('ds-')), isTrue);
    // 跳过已导入
    final again = await ex.run(skip: {for (final c in chats) c.id});
    expect(again, isEmpty);
    // 带图片：只导一段有图的
    final withImg = ex.sessions.where((e) => e.name.contains('af88e8e3')).toList();
    final skip = {
      for (final e in ex.sessions)
        if (!withImg.contains(e)) DeepSeekExport.chatId(e.name),
    };
    final dir = Directory.systemTemp.createTempSync('dsimg');
    final one = await ex.run(skip: skip, imageDir: dir.path);
    expect(one.length, 1);
    final pics = one.first.messages.expand((m) => m.images).toList();
    // ignore: avoid_print
    print(
      'image chat: ${pics.length} pics, files ${pics.where((p) => File(p).existsSync() && File(p).lengthSync() > 1000).length}',
    );
    expect(pics, isNotEmpty);
    expect(pics.every((p) => File(p).existsSync()), isTrue);
    dir.deleteSync(recursive: true);
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('link', () async {
    if (url == null) return;
    final sw = Stopwatch()..start();
    final src = HttpRange(Uri.parse(url));
    final ex = await DeepSeekExport.open(src);
    final chats = await ex.run(onProgress: (_) {});
    report('link', chats, sw);
    src.close();
    expect(chats.length, greaterThan(200));
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('expired link', () async {
    final src = HttpRange(
      Uri.parse(
        'https://deepseek-chat-history-exports-prod.obs.cn-east-3.myhuaweicloud.com/x.zip?Expires=1&AccessKeyId=A&Signature=B',
      ),
    );
    await expectLater(DeepSeekExport.open(src), throwsA(isA<ImportError>()));
    src.close();
  });
}
