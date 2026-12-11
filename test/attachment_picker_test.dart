import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart' show XFile;
import 'package:material_ui/material_ui.dart';
import 'package:pocket_tavern/chat/attach.dart';
import 'package:pocket_tavern/chat/composer.dart';
import 'package:pocket_tavern/chat/message_view.dart';
import 'package:pocket_tavern/core/pick_file.dart';
import 'package:pocket_tavern/core/settings.dart';
import 'package:pocket_tavern/core/tokens.dart';
import 'package:pocket_tavern/data/models.dart';
import 'package:pocket_tavern/ext/skill_pack.dart';
import 'package:shared_preferences/shared_preferences.dart';

final class _Document extends PlatformFile {
  _Document(this.name, this.bytes);

  factory _Document.text(String name, String text) => _Document(name, Uint8List.fromList(utf8.encode(text)));

  @override
  final String name;
  final Uint8List bytes;
  @override
  Uri get uri => Uri.file(name);
  @override
  XFile get xFile => XFile.fromData(bytes, name: name);
  @override
  int lengthSync() => bytes.length;
  @override
  Future<int> length() async => bytes.length;
  @override
  Future<Uint8List> readAsBytes() async => bytes;
  @override
  Stream<Uint8List> readAsByteStream() => Stream.value(bytes);
}

class _Picker extends FilePickerPlatform {
  List<PlatformFile> items = [];

  @override
  Future<List<PlatformFile>> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async => items;
}

Future<void> _mountComposer(WidgetTester tester) async {
  SharedPreferences.setMockInitialValues({'motion': false});
  final prefs = await SharedPreferences.getInstance();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        prefsProvider.overrideWithValue(prefs),
        skillStoreProvider.overrideWithValue(SkillStore(Directory('.'), {})),
      ],
      child: MaterialApp(
        theme: buildTheme(Tok.light, 16),
        home: const Scaffold(body: Composer()),
      ),
    ),
  );
}

Future<void> _openPickerMenu(WidgetTester tester) async {
  await tester.tap(find.byIcon(Icons.attach_file_rounded));
  await tester.pumpAndSettle();
}

Future<void> _chooseFiles(WidgetTester tester, _Picker picker, List<PlatformFile> items) async {
  picker.items = items;
  await _openPickerMenu(tester);
  await tester.tap(find.text('文件'));
  await tester.pumpAndSettle();
}

Future<void> _clearToast(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 5));
  await tester.pumpAndSettle();
}

Iterable<FileChip> _fileChips(WidgetTester tester) => tester.widgetList<FileChip>(find.byType(FileChip));

void main() {
  test('pickMany 解析原生 clipData 多个结果、单个 data 和错误项', () async {
    final dir = Directory.systemTemp.createTempSync('deeply-pick-many-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final cache = Directory('${dir.path}/cache')..createSync();
    final file = File('${cache.path}/first.txt')..writeAsStringSync('第一份');
    final first = {'path': file.path, 'name': 'first.txt'};
    final second = {'path': '${dir.path}/second.txt', 'name': 'second.txt'};
    final error = {'error': '文件太大了', 'name': 'broken.pdf'};
    final batch = parsePickedFiles([first, error, second]);
    expect(batch.map((item) => item.name), ['first.txt', 'broken.pdf', 'second.txt']);
    expect(batch[1].error, '文件太大了');
    expect(batch[1].read, isNull);
    final single = parsePickedFiles([first]).single;
    expect(utf8.decode(await single.read!()), '第一份');
    await single.discardCache();
    expect(cache.existsSync(), isFalse);
  });

  testWidgets('文件名额按草稿累计，单独移除后可补选', (tester) async {
    final oldPicker = FilePickerPlatform.instance;
    final picker = _Picker();
    FilePickerPlatform.instance = picker;
    addTearDown(() => FilePickerPlatform.instance = oldPicker);
    await _mountComposer(tester);
    await _chooseFiles(tester, picker, [for (var i = 1; i <= 3; i++) _Document.text('$i.txt', '内容')]);
    await _chooseFiles(tester, picker, [for (var i = 4; i <= 6; i++) _Document.text('$i.txt', '内容')]);
    expect(_fileChips(tester).map((chip) => chip.name), [for (var i = 1; i <= 5; i++) '$i.txt']);
    expect(find.text('加了 2 个，最多 5 个文件，多的没加'), findsOneWidget);
    await _clearToast(tester);
    await tester.tap(
      find.descendant(of: find.widgetWithText(FileChip, '1.txt'), matching: find.byIcon(Icons.close_rounded)),
    );
    await tester.pumpAndSettle();
    await _chooseFiles(tester, picker, [_Document.text('6.txt', '内容')]);
    expect(_fileChips(tester).map((chip) => chip.name), [for (var i = 2; i <= 6; i++) '$i.txt']);
    await _clearToast(tester);
  });

  testWidgets('文件共用字数额度，超出的截断或跳过', (tester) async {
    final oldPicker = FilePickerPlatform.instance;
    final picker = _Picker();
    FilePickerPlatform.instance = picker;
    addTearDown(() => FilePickerPlatform.instance = oldPicker);
    await _mountComposer(tester);
    await _chooseFiles(tester, picker, [_Document.text('已有.txt', '字' * (attachCharLimit - 10))]);
    await _chooseFiles(tester, picker, [_Document.text('过长.txt', '字' * 15), _Document.text('放不下.txt', '字')]);
    final chips = _fileChips(tester).toList();
    expect(chips.map((chip) => chip.name), ['已有.txt', '过长.txt']);
    expect(chips.map((chip) => chip.chars), [attachCharLimit - 10, 10]);
    expect(chips.last.truncated, isTrue);
    expect(find.textContaining('文件合计最多 6 万字'), findsOneWidget);
    await _clearToast(tester);
  });

  testWidgets('混选只读附件并汇总失败项，单选技能仍可导入或阅读', (tester) async {
    final oldPicker = FilePickerPlatform.instance;
    final picker = _Picker();
    FilePickerPlatform.instance = picker;
    addTearDown(() => FilePickerPlatform.instance = oldPicker);
    await _mountComposer(tester);
    final skill = _Document.text('SKILL.md', '# 技能');
    final card = _Document.text('角色.json', '{"spec":"chara_card_v2","data":{}}');
    const readLabel = '当成普通文件，发给 AI 读';
    await _chooseFiles(tester, picker, [skill, card, _Document('坏文件.bin', Uint8List(3))]);
    expect(find.text(readLabel), findsNothing);
    expect(_fileChips(tester).map((chip) => chip.name), [skill.name, card.name]);
    expect(find.text('加了 2 个，1 个读不了：坏文件.bin'), findsOneWidget);
    await _clearToast(tester);
    await _chooseFiles(tester, picker, [skill]);
    expect(find.text(readLabel), findsOneWidget);
    await tester.tap(find.text(readLabel));
    await tester.pumpAndSettle();
    expect(_fileChips(tester).where((chip) => chip.name == skill.name).length, 2);
    await _clearToast(tester);
  });

  testWidgets('相册按剩余名额选择，旧选择器多返回时只收前面的，拍照仍是单选', (tester) async {
    final dir = Directory.systemTemp.createTempSync('deeply-pick-images-');
    addTearDown(() async {
      // Windows 的图片解码可能在 Widget 卸载后短时间内继续占用文件。
      for (var attempt = 0; ; attempt++) {
        try {
          await dir.delete(recursive: true);
          return;
        } on PathAccessException {
          if (attempt == 9) rethrow;
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      }
    });
    final photo = File('${dir.path}/photo.png')
      ..writeAsBytesSync(
        base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jV64AAAAASUVORK5CYII='),
      );
    final calls = <MethodCall>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    const imagesChannel = MethodChannel('plugins.flutter.io/image_picker');
    const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
    messenger.setMockMethodCallHandler(imagesChannel, (call) async {
      calls.add(call);
      return call.method == 'pickMultiImage' ? List.filled(4, photo.path) : photo.path;
    });
    messenger.setMockMethodCallHandler(pathChannel, (_) async => dir.path);
    addTearDown(() {
      messenger.setMockMethodCallHandler(imagesChannel, null);
      messenger.setMockMethodCallHandler(pathChannel, null);
    });
    await _mountComposer(tester);
    tester
        .state<ComposerState>(find.byType(Composer))
        .editWithdrawn(Msg(id: 'draft', role: 'user', images: List.filled(7, photo.path)));
    await tester.pumpAndSettle();
    final output = Directory('${dir.path}/images');
    int photoCount() => tester.widget<ListView>(find.byType(ListView)).childrenDelegate.estimatedChildCount!;
    Future<void> choosePhotos(String label, int copied) async {
      await _openPickerMenu(tester);
      await tester.tap(find.text(label));
      final start = Stopwatch()..start();
      while (start.elapsed < const Duration(seconds: 3)) {
        await tester.pump(const Duration(milliseconds: 16));
        if (photoCount() == 9) break;
        // 文件复制走真实 I/O，Widget 更新和路由动画由测试时钟推进。
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      }
      await tester.pumpAndSettle();
      expect(output.existsSync() ? output.listSync().length : 0, copied);
      expect(photoCount(), 9);
    }

    await choosePhotos('图片', 2);
    expect(calls.single.method, 'pickMultiImage');
    expect(calls.single.arguments, containsPair('limit', 2));
    expect(calls.single.arguments, containsPair('maxWidth', 1600.0));
    expect(calls.single.arguments, containsPair('maxHeight', 1600.0));
    expect(calls.single.arguments, containsPair('imageQuality', 82));
    expect(find.text('最多 9 张，多的没加'), findsOneWidget);
    await _clearToast(tester);
    await tester.tap(find.byIcon(Icons.close_rounded).first);
    await tester.pumpAndSettle();
    expect(photoCount(), 8);
    await choosePhotos('拍照', 3);
    expect(calls.last.method, 'pickImage');
    final decoding = Stopwatch()..start();
    while (tester.binding.imageCache.pendingImageCount > 0 && decoding.elapsed < const Duration(seconds: 3)) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await tester.pumpWidget(const SizedBox.shrink());
    tester.binding.imageCache.clear();
    tester.binding.imageCache.clearLiveImages();
  });
}
