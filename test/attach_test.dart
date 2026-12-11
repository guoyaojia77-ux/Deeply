import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_tavern/chat/attach.dart';
import 'package:pocket_tavern/data/models.dart';

Uint8List _fx(String name) => File('test/fixtures/attach/$name').readAsBytesSync();

Uint8List _zip(Map<String, String> files) {
  final a = Archive();
  files.forEach((k, v) => a.addFile(ArchiveFile.bytes(k, utf8.encode(v))));
  return Uint8List.fromList(ZipEncoder().encode(a));
}

void main() {
  test('Word：docx 和老版 doc 都能读出正文', () async {
    for (final name in ['sample.docx', 'sample.doc']) {
      final a = await readAttachment(_fx(name), name);
      expect(a.text, contains('夜班便利店的灯一直亮着'), reason: name);
      expect(a.text, contains('第二段'), reason: name);
    }
  });

  test('老版 PPT、Excel 也能读出文字', () async {
    final doc = await readAttachment(_fx('sample.doc'), 'sample.doc');
    expect(doc.text, '夜班便利店的灯一直亮着。\n第二段：Deeply 附件测试 English words here.');
    final ppt = await readAttachment(_fx('sample.ppt'), 'sample.ppt');
    expect(ppt.text, '第一页标题：产品介绍\n要点一：只识别文字'); // 母版占位字不要
    final xls = await readAttachment(_fx('sample.xls'), 'sample.xls');
    expect(xls.text, '区域\t销售额\n华东\t1234');
  });

  test('pptx 按页、xlsx 按行取文字', () {
    final pptx = officeText(
      _zip({
        'ppt/slides/slide2.xml': '<p:sld><a:p><a:r><a:t>第二页</a:t></a:r></a:p></p:sld>',
        'ppt/slides/slide1.xml': '<p:sld><a:p><a:r><a:t>第一</a:t></a:r><a:r><a:t>页 &amp; 标题</a:t></a:r></a:p></p:sld>',
      }),
      'pptx',
    );
    expect(pptx.indexOf('第一页 & 标题'), lessThan(pptx.indexOf('第二页')));
    final xlsx = officeText(
      _zip({
        'xl/sharedStrings.xml': '<sst><si><t>区域</t></si><si><t>华东</t></si></sst>',
        'xl/worksheets/sheet1.xml':
            '<sheetData><row r="1"><c r="A1" t="s"><v>0</v></c><c r="B1" t="inlineStr"><is><t>销售额</t></is></c></row>'
            '<row r="2"><c r="A2" t="s"><v>1</v></c><c r="B2"><v>1234</v></c></row></sheetData>',
      }),
      'xlsx',
    );
    expect(xlsx, contains('区域\t销售额'));
    expect(xlsx, contains('华东\t1234'));
  });

  test('文字文件：UTF-8、带 BOM、UTF-16 都能读；二进制和空文件说清楚', () async {
    expect(decodeText(Uint8List.fromList([0xef, 0xbb, 0xbf, ...utf8.encode('你好')])), '你好');
    expect(decodeText(Uint8List.fromList([0xff, 0xfe, 0x60, 0x4f, 0x7d, 0x59])), '你好');
    final code = await readAttachment(Uint8List.fromList(utf8.encode('void main() {}\n')), 'a.dart');
    expect(code.text, 'void main() {}');
    await expectLater(readAttachment(Uint8List.fromList([1, 0, 2, 0, 3]), 'x.bin'), throwsA(isA<AttachError>()));
    await expectLater(readAttachment(Uint8List.fromList(utf8.encode('  \n ')), 'a.txt'), throwsA(isA<AttachError>()));
  });

  test('太长的只留前面一部分并标记', () async {
    final a = await readAttachment(Uint8List.fromList(utf8.encode('字' * (attachCharLimit + 10))), 'long.txt');
    expect(a.text.length, attachCharLimit);
    expect(a.truncated, isTrue);
  });

  test('附件存进对话再读出来不丢；发给模型时文件在前、话在后', () {
    final m = Msg(
      id: '1',
      role: 'user',
      content: '帮我总结',
      files: [const Attachment(name: '合同.pdf', text: '第一条 付款', truncated: true)],
    );
    final back = Msg.fromJson(jsonDecode(jsonEncode(m.toJson())) as Map<String, dynamic>);
    expect(back.files.single.name, '合同.pdf');
    expect(back.files.single.truncated, isTrue);
    final p = back.promptContent;
    expect(p.indexOf('【文件：合同.pdf'), lessThan(p.indexOf('第一条 付款')));
    expect(p.trimRight().endsWith('帮我总结'), isTrue);
    final onlyFile = Msg(
      id: '2',
      role: 'user',
      files: [const Attachment(name: 'a.txt', text: '内容')],
    );
    expect(onlyFile.promptContent, contains('请先读一下上面的文件'));
    expect(Msg(id: '3', role: 'user', images: ['x.jpg']).promptContent, '（图片）');
  });
}
