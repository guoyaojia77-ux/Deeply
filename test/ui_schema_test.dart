import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pocket_tavern/core/tokens.dart';
import 'package:pocket_tavern/core/widgets.dart';
import 'package:pocket_tavern/kernel/ui_schema.dart';
import 'package:pocket_tavern/kernel/ui_sheet.dart';
import 'package:pocket_tavern/plugins/plugin_ui.dart';

const _font = 'V2 Chinese';
const _svgSample =
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24"><circle cx="12" cy="12" r="10" fill="#4D6BFE"/></svg>';

Future<Uint8List> _makeSamplePng() async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  const rect = Rect.fromLTWH(0, 0, 240, 128);
  canvas.drawRect(
    rect,
    Paint()
      ..shader = ui.Gradient.linear(
        Offset.zero,
        const Offset(240, 128),
        const [Color(0xFF8AA8FF), Color(0xFF9DD6D8)],
      ),
  );
  canvas.drawCircle(const Offset(180, 38), 22, Paint()..color = const Color(0x66FFFFFF));
  canvas.drawPath(
    Path()
      ..moveTo(0, 96)
      ..quadraticBezierTo(75, 56, 150, 92)
      ..quadraticBezierTo(205, 114, 240, 82)
      ..lineTo(240, 128)
      ..lineTo(0, 128)
      ..close(),
    Paint()..color = const Color(0xFF4D6BFE),
  );
  final pic = recorder.endRecording();
  final img = await pic.toImage(240, 128);
  final data = (await img.toByteData(format: ui.ImageByteFormat.png))!;
  img.dispose();
  pic.dispose();
  return data.buffer.asUint8List();
}

Map<String, dynamic> _showcaseNode() => {
  'type': 'column',
  'props': {'gap': 14},
  'children': [
    {
      'type': 'row',
      'props': {'gap': 8, 'align': 'center'},
      'children': [
        {'type': 'icon', 'props': {'name': 'sparkle', 'size': 22, 'color': 'accent'}},
        {'type': 'text', 'props': {'text': '界面描述组件总览', 'style': 'title'}},
        {'type': 'spacer'},
        {'type': 'badge', 'props': {'text': 'v2', 'tone': 'accent'}},
      ],
    },
    {'type': 'text', 'props': {'text': '正文样式跟随 Tok 深浅色与字号。', 'style': 'body'}},
    {'type': 'text', 'props': {'text': '辅助说明 caption 与等宽代码 mono：', 'style': 'caption'}},
    {'type': 'text', 'props': {'text': 'deeply.slots.contribute("message.footer", fn)', 'style': 'mono'}},
    {'type': 'divider'},
    {
      'type': 'card',
      'props': {'title': '卡片与富文本', 'subtitle': '复用 MarkdownLite，样式自动跟随主题'},
      'children': [
        {
          'type': 'markdown',
          'props': {'text': '支持 **粗体**、`inline_code` 与列表：\n- 自动跟浅色与深色\n- 自动读 `card` 组件样式'},
        },
        {
          'type': 'row',
          'props': {'gap': 8, 'wrap': true},
          'children': [
            {'type': 'badge', 'props': {'text': '默认', 'tone': 'neutral'}},
            {'type': 'badge', 'props': {'text': '强调', 'tone': 'accent'}},
            {'type': 'badge', 'props': {'text': '正常', 'tone': 'success'}},
            {'type': 'badge', 'props': {'text': '警示', 'tone': 'danger'}},
            {'type': 'badge', 'props': {'dot': true, 'tone': 'success'}},
          ],
        },
      ],
    },
    {
      'type': 'row',
      'props': {'gap': 8, 'wrap': true},
      'children': [
        {'type': 'button', 'props': {'label': '主按钮', 'kind': 'primary', 'icon': 'check'}, 'on': {'tap': 'primary'}},
        {'type': 'button', 'props': {'label': '次按钮', 'kind': 'secondary', 'icon': 'bolt'}, 'on': {'tap': 'secondary'}},
        {'type': 'button', 'props': {'label': '文字按钮', 'kind': 'plain'}, 'on': {'tap': 'plain'}},
        {'type': 'iconButton', 'props': {'icon': 'star', 'active': true, 'tooltip': '收藏'}, 'on': {'tap': 'star'}},
        {'type': 'iconButton', 'props': {'icon': 'send', 'filled': true, 'tooltip': '发送'}, 'on': {'tap': 'send'}},
      ],
    },
    {
      'type': 'row',
      'props': {'gap': 8, 'wrap': true},
      'children': [
        {'type': 'chip', 'props': {'label': '联网', 'icon': 'language', 'selected': true}, 'on': {'tap': 'chip1'}},
        {'type': 'chip', 'props': {'label': '摘要', 'icon': 'note', 'selected': false}, 'on': {'tap': 'chip2'}},
        {'type': 'icon', 'props': {'name': 'icon.svg', 'size': 20}},
        {'type': 'icon', 'props': {'name': 'dot.png', 'size': 20}},
      ],
    },
    {
      'type': 'card',
      'props': {'title': '输入与选择'},
      'children': [
        {'type': 'switch', 'props': {'label': '自动翻译回复', 'value': true}, 'on': {'change': 'sw'}},
        {'type': 'slider', 'props': {'label': '创意度', 'value': 0.6, 'min': 0, 'max': 1, 'step': 0.1, 'showValue': true}, 'on': {'change': 'sl'}},
        {'type': 'input', 'props': {'label': '关键词', 'value': '江南春雨', 'placeholder': '输入内容'}, 'on': {'change': 'in1'}},
        {'type': 'input', 'props': {'label': '备注（多行）', 'value': '', 'placeholder': '写点补充说明…', 'multiline': true, 'minLines': 2}, 'on': {'change': 'in2'}},
        {
          'type': 'select',
          'props': {
            'label': '输出语言',
            'value': 'zh',
            'options': [
              {'value': 'zh', 'label': '简体中文'},
              {'value': 'en', 'label': 'English'},
              {'value': 'ja', 'label': '日本語'},
            ],
          },
          'on': {'change': 'sel'},
        },
      ],
    },
    {
      'type': 'list',
      'props': {'title': '列表与列表行', 'foot': '列表行复用 SheetListRow，遵循单一列表风格。'},
      'children': [
        {
          'type': 'listRow',
          'props': {'leading': 'database', 'title': '本地词库', 'subtitle': '已加载 1,240 条', 'trailing': '正常'},
          'on': {'tap': 'row1'},
        },
        {
          'type': 'listRow',
          'props': {
            'leading': 'shield',
            'title': '隐私保护',
            'subtitle': '只在本地处理',
            'trailing': {'type': 'badge', 'props': {'text': '已开启', 'tone': 'success'}},
          },
        },
      ],
    },
    {
      'type': 'card',
      'props': {'title': '进度、图片、叠层与内嵌页'},
      'children': [
        {'type': 'progress', 'props': {'label': '索引构建中', 'value': 0.72}},
        {'type': 'progress', 'props': {'label': '同步中', 'variant': 'circular', 'value': 0.5, 'size': 20}},
        {
          'type': 'stack',
          'children': [
            {'type': 'image', 'props': {'src': 'dot.png', 'width': 120, 'height': 64, 'fit': 'cover', 'alt': '示例图'}},
            {
              'type': 'badge',
              'props': {'text': '图注', 'tone': 'accent', 'right': 6, 'bottom': 6},
            },
          ],
        },
        {'type': 'webview', 'props': {'page': 'panel.html', 'height': 72}},
      ],
    },
  ],
};

Future<void> _loadFonts() async {
  final font = File(
    Platform.environment['M3_FONT'] ??
        (Platform.isWindows
            ? r'C:\Windows\Fonts\msyh.ttc'
            : '/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc'),
  );
  if (font.existsSync()) {
    final bytes = ByteData.sublistView(font.readAsBytesSync());
    final loader = FontLoader(_font)..addFont(Future.value(bytes));
    await loader.load();
    final monoFile = File(Platform.isWindows ? r'C:\Windows\Fonts\consola.ttf' : '');
    final monoBytes = monoFile.existsSync() ? ByteData.sublistView(monoFile.readAsBytesSync()) : bytes;
    final mono = FontLoader('monospace')
      ..addFont(Future.value(monoBytes))
      ..addFont(Future.value(bytes));
    await mono.load();
  }
  final icons = FontLoader('MaterialIcons')..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
  await icons.load();
}

void main() {
  late Directory pluginDir;

  setUpAll(() async {
    pluginDir = Directory.systemTemp.createTempSync('deeply-ui-schema-');
    File('${pluginDir.path}/dot.png').writeAsBytesSync(await _makeSamplePng());
    File('${pluginDir.path}/icon.svg').writeAsStringSync(_svgSample);
    File('${pluginDir.path}/panel.html').writeAsStringSync('<html><body>Hello Panel</body></html>');
  });

  tearDownAll(() {
    try {
      if (pluginDir.existsSync()) pluginDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('图标映射表包含至少 60 个常用 Material 图标名', () {
    expect(pluginIconNames.length, greaterThanOrEqualTo(60));
    expect(pluginIconData('language'), Icons.language_rounded);
    expect(pluginIconData('sparkle'), Icons.auto_awesome_outlined);
    expect(pluginIconData('nonexistent-icon'), Icons.extension_outlined);
  });

  testWidgets('非滚动 page 放得下保持居中/spacer/flex，矮屏或 1.3 倍字号自动可滚不溢出', (tester) async {
    addTearDown(tester.view.reset);

    // 1. 直接子项含 spacer 与 flex：高屏保弹性，矮屏/大字号自动滚动不溢出
    final flexPage = <String, dynamic>{
      'type': 'page',
      'props': {'padding': 16},
      'children': [
        {'type': 'text', 'props': {'text': '页头标题', 'style': 'title'}},
        {'type': 'spacer'},
        {
          'type': 'card',
          'props': {'flex': 1, 'title': '弹性主体'},
          'children': [
            for (var i = 0; i < 6; i++)
              {'type': 'text', 'props': {'text': '主体内容第 $i 行，用于检验矮屏与大字号下不会溢出'}},
          ],
        },
        {'type': 'spacer'},
        {'type': 'button', 'props': {'label': '底部确认', 'kind': 'primary'}, 'on': {'tap': 'ok'}},
      ],
    };

    for (final (label, size) in [
      ('800x600', const Size(800, 600)),
      ('360x640', const Size(360, 640)),
      ('390x844', const Size(390, 844)),
    ]) {
      for (final scale in [1.0, 1.3]) {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = size;
        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              theme: buildTheme(Tok.light, 16),
              home: MediaQuery(
                data: MediaQueryData(size: size, textScaler: TextScaler.linear(scale)),
                child: Scaffold(
                  body: UiNodeView(node: flexPage, onAction: (_, _) {}),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull, reason: 'flexPage size=$label scale=$scale');
        expect(find.text('页头标题'), findsOneWidget);
        expect(find.text('底部确认'), findsOneWidget);
      }
    }

    // 验证放得下时（390x844, 1.0x）spacer 把底部按钮推到底部附近、居中页保持居中
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(390, 844);
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: buildTheme(Tok.light, 16),
          home: MediaQuery(
            data: const MediaQueryData(size: Size(390, 844)),
            child: Scaffold(
              body: UiNodeView(
                node: const {
                  'type': 'page',
                  'props': {'justify': 'center', 'align': 'center'},
                  'children': [
                    {'type': 'text', 'props': {'text': '居中文本'}},
                    {'type': 'button', 'props': {'label': '居中按钮'}},
                  ],
                },
                onAction: (_, _) {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    final centerY = tester.getCenter(find.text('居中文本')).dy;
    expect(centerY, inInclusiveRange(350, 470));

    // 验证放得下时 spacer 生效：顶/底两端拉开距离
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: buildTheme(Tok.light, 16),
          home: MediaQuery(
            data: const MediaQueryData(size: Size(390, 844)),
            child: Scaffold(
              body: UiNodeView(
                node: const {
                  'type': 'page',
                  'props': {'padding': 16},
                  'children': [
                    {'type': 'text', 'props': {'text': '顶部锚点'}},
                    {'type': 'spacer'},
                    {'type': 'text', 'props': {'text': '底部锚点'}},
                  ],
                },
                onAction: (_, _) {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(tester.getTopLeft(find.text('顶部锚点')).dy, lessThan(60));
    expect(tester.getBottomLeft(find.text('底部锚点')).dy, greaterThan(780));
  });

  testWidgets('横排里放不下的长文字换行显示，不被截断也不溢出', (tester) async {
    const long = '累计 输入 12.3k（命中 45%）· 输出 1.6k · 8 轮 · 近 20 轮均值 52%';
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Tok.light, 16),
        home: Scaffold(
          body: SizedBox(
            width: 240,
            child: UiNodeView(
              node: const {
                'type': 'row',
                'props': {'gap': 8},
                'children': [
                  {'type': 'text', 'props': {'text': long}},
                  {'type': 'button', 'props': {'label': '重置'}, 'on': {'tap': 'reset'}},
                ],
              },
              onAction: (_, _) {},
            ),
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    final text = tester.getSize(find.text(long));
    final button = tester.getRect(find.text('重置'));
    expect(text.height, greaterThan(30), reason: '长文字要换成多行');
    expect(button.right, lessThanOrEqualTo(240), reason: '按钮留在可见范围里');
  });

  testWidgets('未知 type 或空节点渲染为空且不崩溃', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Tok.light, 16),
        home: Scaffold(
          body: Column(
            children: [
              UiNodeView(node: const {}, onAction: (_, _) {}),
              UiNodeView(node: const {'type': 'totally_unknown'}, onAction: (_, _) {}),
              UiNodeView(
                node: const {'type': 'text', 'props': {'text': '隐藏', 'visible': false}},
                onAction: (_, _) {},
              ),
            ],
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    expect(find.text('隐藏'), findsNothing);
  });

  testWidgets('所有交互控件和输入控件正确回调 onAction（on.tap 传 data，on.change 合并 data 与 value）', (tester) async {
    final events = <(String, Object?)>[];
    final node = {
      'type': 'column',
      'props': {'gap': 8},
      'children': [
        {
          'type': 'button',
          'props': {'label': '提交', 'kind': 'primary', 'data': {'src': 'btn'}},
          'on': {'tap': 'tap_btn'},
        },
        {
          'type': 'iconButton',
          'props': {'icon': 'star', 'tooltip': '加星', 'data': {'n': 42}},
          'on': {'tap': 'tap_icon'},
        },
        {
          'type': 'chip',
          'props': {'label': '筛选', 'selected': false, 'data': {'tag': 'f'}},
          'on': {'change': 'chip_change'},
        },
        {
          'type': 'switch',
          'props': {'label': '开关项', 'value': false, 'data': {'k': 'sw'}},
          'on': {'change': 'sw_change'},
        },
        {
          'type': 'slider',
          'props': {'value': 0.2, 'min': 0, 'max': 1, 'step': 0.1, 'data': {'k': 'sl'}},
          'on': {'change': 'sl_change'},
        },
        {
          'type': 'input',
          'props': {'value': '', 'placeholder': '输入文字', 'data': {'k': 'in'}},
          'on': {'change': 'in_change'},
        },
        {
          'type': 'select',
          'props': {
            'value': 'a',
            'data': {'k': 'sel'},
            'options': [
              {'value': 'a', 'label': '选项甲'},
              {'value': 'b', 'label': '选项乙'},
            ],
          },
          'on': {'change': 'sel_change'},
        },
        {
          'type': 'listRow',
          'props': {'title': '点这一行', 'data': {'id': 'r1'}},
          'on': {'tap': 'row_tap'},
        },
      ],
    };

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: buildTheme(Tok.light, 16),
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: UiNodeView(
                node: node,
                baseDir: pluginDir.path,
                onAction: (id, data) => events.add((id, data)),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('提交'));
    await tester.pump();
    expect(events.last.$1, 'tap_btn');
    expect(events.last.$2, {'src': 'btn'});

    await tester.tap(find.byIcon(Icons.star_outline_rounded));
    await tester.pump();
    expect(events.last.$1, 'tap_icon');
    expect(events.last.$2, {'n': 42});

    await tester.tap(find.text('筛选'));
    await tester.pump();
    expect(events.last.$1, 'chip_change');
    expect(events.last.$2, {'tag': 'f', 'value': true});

    await tester.tap(find.byType(Switch));
    await tester.pump();
    expect(events.last.$1, 'sw_change');
    expect(events.last.$2, {'k': 'sw', 'value': true});

    final slider = tester.widget<Slider>(find.byType(Slider));
    expect(slider.divisions, 10);
    slider.onChanged!(0.8);
    await tester.pump();
    expect(events.last.$1, 'sl_change');
    expect(events.last.$2, {'k': 'sl', 'value': 0.8});

    await tester.enterText(find.byType(TextField), '测试输入');
    await tester.pump();
    expect(events.last.$1, 'in_change');
    expect(events.last.$2, {'k': 'in', 'value': '测试输入'});

    await tester.tap(find.text('选项甲'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('选项乙'));
    await tester.pumpAndSettle();
    expect(events.last.$1, 'sel_change');
    expect(events.last.$2, {'k': 'sel', 'value': 'b'});
    expect(find.text('选项乙'), findsOneWidget);

    await tester.tap(find.text('点这一行'));
    await tester.pump();
    expect(events.last.$1, 'row_tap');
    expect(events.last.$2, {'id': 'r1'});
  });

  testWidgets('d.ts 字段一致性：全部 22 种组件严格按 deeply.d.ts 字段名渲染不报错', (tester) async {
    final dtsTree = <String, dynamic>{
      'type': 'column',
      'id': 'root',
      'props': {'gap': 8, 'padding': 12, 'align': 'stretch'},
      'children': [
        {
          'type': 'row',
          'id': 'r1',
          'props': {'gap': 6, 'padding': 4, 'align': 'stretch', 'justify': 'spaceBetween'},
          'children': [
            {'type': 'text', 'props': {'text': '标题', 'style': 'title', 'maxLines': 1}},
            {'type': 'badge', 'props': {'text': 'v2.1', 'tone': 'accent'}},
          ],
        },
        {'type': 'text', 'props': {'text': '正文', 'style': 'body'}},
        {'type': 'text', 'props': {'text': '说明', 'style': 'caption'}},
        {'type': 'text', 'props': {'text': 'code()', 'style': 'mono'}},
        {'type': 'markdown', 'props': {'text': '**粗体** 与 `code`'}},
        {'type': 'spacer', 'props': {'size': 12}},
        {'type': 'divider'},
        {'type': 'icon', 'props': {'name': 'sparkle', 'size': 20}},
        {
          'type': 'stack',
          'props': {'height': 80, 'padding': 4},
          'children': [
            {'type': 'image', 'props': {'src': 'dot.png', 'height': 72, 'fit': 'contain', 'radius': 10}},
            {'type': 'badge', 'props': {'text': '中性', 'tone': 'neutral'}},
          ],
        },
        {'type': 'button', 'props': {'label': '主要按钮', 'kind': 'primary', 'icon': 'check', 'disabled': false, 'data': {'a': 1}}, 'on': {'tap': 'b1'}},
        {'type': 'button', 'props': {'label': '次要按钮', 'kind': 'secondary', 'disabled': true}, 'on': {'tap': 'b2'}},
        {'type': 'button', 'props': {'label': '纯文按钮', 'kind': 'plain'}, 'on': {'tap': 'b3'}},
        {'type': 'iconButton', 'props': {'icon': 'star', 'tooltip': '星标', 'disabled': false, 'data': {'i': 1}}, 'on': {'tap': 'ib'}},
        {'type': 'chip', 'props': {'label': '标签', 'selected': true, 'data': {'c': 1}}, 'on': {'tap': 'ch'}},
        {'type': 'switch', 'props': {'value': true, 'label': '启用开关'}, 'on': {'change': 'sw'}},
        {'type': 'slider', 'props': {'value': 1.0, 'min': 0, 'max': 2, 'step': 0.5}, 'on': {'change': 'sl'}},
        {'type': 'input', 'props': {'value': '初始', 'placeholder': '占位', 'multiline': true}, 'on': {'change': 'in'}},
        {
          'type': 'select',
          'props': {
            'value': 'x',
            'options': [
              {'value': 'x', 'label': '选项 X'},
              {'value': 'y', 'label': '选项 Y'},
            ],
          },
          'on': {'change': 'sel'},
        },
        {
          'type': 'list',
          'children': [
            {'type': 'listRow', 'props': {'title': '行一', 'subtitle': '说明', 'leading': 'check', 'trailing': '已启用', 'data': {'r': 1}}, 'on': {'tap': 'lr1'}},
            {'type': 'listRow', 'props': {'title': '行二', 'leading': 'star', 'trailing': 'bolt'}},
          ],
        },
        {
          'type': 'card',
          'props': {'title': '卡片标题', 'padding': 14},
          'children': [
            {'type': 'progress', 'props': {'value': 0.5, 'label': '进度'}},
          ],
        },
        {'type': 'webview', 'props': {'page': 'panel.html', 'height': 80, 'data': {'k': 'v'}}},
      ],
    };

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: buildTheme(Tok.light, 16),
          home: Scaffold(
            body: SingleChildScrollView(
              child: UiNodeView(node: dtsTree, baseDir: pluginDir.path, onAction: (_, _) {}),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(tester.takeException(), isNull);
    expect(find.byType(PrimaryButton), findsOneWidget);
    expect(find.byIcon(Icons.check_rounded), findsWidgets);
    expect(find.text('已启用'), findsOneWidget);
    expect(find.byIcon(Icons.bolt_outlined), findsOneWidget);
    final slider = tester.widget<Slider>(find.byType(Slider));
    expect(slider.divisions, 4);
    final headerRow = tester.widgetList<Row>(find.byType(Row)).firstWhere((r) => r.mainAxisAlignment == MainAxisAlignment.spaceBetween);
    expect(headerRow.mainAxisSize, MainAxisSize.max);
  });

  testWidgets('props.bind 读初始值并写回 onSettingChanged（有无 on.change 均支持）', (tester) async {
    final settings = <String, Object?>{
      'auto': true,
      'temp': 0.5,
      'nick': '小满',
      'lang': 'en',
      'pinned': false,
    };
    final changed = <(String, Object?)>[];
    final actions = <(String, Object?)>[];

    final node = {
      'type': 'column',
      'props': {'gap': 8},
      'children': [
        {'type': 'switch', 'props': {'label': '自动', 'bind': 'auto'}},
        {'type': 'slider', 'props': {'min': 0, 'max': 2, 'step': 0.5, 'bind': 'temp'}},
        {
          'type': 'input',
          'props': {'placeholder': '昵称', 'bind': 'nick', 'data': {'src': 'form'}},
          'on': {'change': 'nick_changed'},
        },
        {
          'type': 'select',
          'props': {
            'bind': 'lang',
            'options': [
              {'value': 'zh', 'label': '中文'},
              {'value': 'en', 'label': '英文'},
            ],
          },
        },
        {'type': 'chip', 'props': {'label': '置顶', 'bind': 'pinned'}},
      ],
    };

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: buildTheme(Tok.light, 16),
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: UiNodeView(
                node: node,
                onAction: (id, data) => actions.add((id, data)),
                settingsValue: (k) => settings[k],
                onSettingChanged: (k, v) {
                  settings[k] = v;
                  changed.add((k, v));
                },
              ),
            ),
          ),
        ),
      ),
    );

    expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);
    expect(tester.widget<Slider>(find.byType(Slider)).value, 0.5);
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, '小满');
    expect(find.text('英文'), findsOneWidget);

    await tester.tap(find.byType(Switch));
    await tester.pump();
    expect(changed.last, ('auto', false));

    tester.widget<Slider>(find.byType(Slider)).onChanged!(1.5);
    await tester.pump();
    expect(changed.last, ('temp', 1.5));

    await tester.enterText(find.byType(TextField), '谷雨');
    await tester.pump();
    expect(changed.last, ('nick', '谷雨'));
    expect(actions.last.$1, 'nick_changed');
    expect(actions.last.$2, {'src': 'form', 'value': '谷雨'});

    await tester.tap(find.text('英文'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('中文'));
    await tester.pumpAndSettle();
    expect(changed.last, ('lang', 'zh'));

    await tester.tap(find.text('置顶'));
    await tester.pump();
    expect(changed.last, ('pinned', true));
  });

  testWidgets('节点带 id 作为稳定 key：刷新并插入兄弟节点后输入框保留焦点与输入值、滑块保留拖动值', (tester) async {
    late StateSetter setHostState;
    var showBanner = false;
    var inputProp = '';
    var sliderProp = 0.4;

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: buildTheme(Tok.light, 16),
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                setHostState = setState;
                return UiNodeView(
                  node: {
                    'type': 'column',
                    'props': {'gap': 8},
                    'children': [
                      if (showBanner) {'type': 'text', 'props': {'text': '新插入的提示行'}},
                      {
                        'type': 'input',
                        'id': 'query-input',
                        'props': {'value': inputProp, 'placeholder': '输入关键词'},
                        'on': {'change': 'q'},
                      },
                      {
                        'type': 'slider',
                        'id': 'temp-slider',
                        'props': {'value': sliderProp, 'min': 0, 'max': 2, 'step': 0.1},
                        'on': {'change': 't'},
                      },
                    ],
                  },
                  onAction: (_, _) {},
                );
              },
            ),
          ),
        ),
      ),
    );

    // 聚焦输入框并输入文字
    await tester.tap(find.byType(TextField));
    await tester.pump();
    await tester.enterText(find.byType(TextField), '正在输入');
    await tester.pump();
    final tfBefore = tester.widget<TextField>(find.byType(TextField));
    expect(tfBefore.focusNode!.hasFocus, isTrue);
    expect(tfBefore.controller!.text, '正在输入');

    // 开始拖动滑块到 1.3
    final sliderBefore = tester.widget<Slider>(find.byType(Slider));
    sliderBefore.onChangeStart!(0.4);
    sliderBefore.onChanged!(1.3);
    await tester.pump();
    expect(tester.widget<Slider>(find.byType(Slider)).value, 1.3);

    // 刷新整个节点树：前方插入新兄弟节点，同时传入滞后的 props.value
    setHostState(() {
      showBanner = true;
      inputProp = '正';
      sliderProp = 0.7;
    });
    await tester.pump();

    expect(find.text('新插入的提示行'), findsOneWidget);
    final tfAfter = tester.widget<TextField>(find.byType(TextField));
    expect(tfAfter.focusNode!.hasFocus, isTrue);
    expect(tfAfter.controller!.text, '正在输入');
    expect(tester.widget<Slider>(find.byType(Slider)).value, 1.3);

    // 失焦与结束拖动后，外部重置值可正常生效
    tfAfter.focusNode!.unfocus();
    tester.widget<Slider>(find.byType(Slider)).onChangeEnd!(1.3);
    await tester.pump();
    setHostState(() {
      inputProp = '已重置';
      sliderProp = 0.2;
    });
    await tester.pump();
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, '已重置');
    expect(tester.widget<Slider>(find.byType(Slider)).value, 0.2);
  });

  testWidgets('showUiSheet / closeUiSheet 返回关闭结果，showUiConfirm 返回 bool', (tester) async {
    final nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          navigatorKey: nav,
          theme: buildTheme(Tok.light, 16),
          home: const Scaffold(body: Center(child: Text('主页面'))),
        ),
      ),
    );

    // 1. 通过 closeUiSheet(外层 context, result) 返回结果
    final hostCtx = nav.currentContext!;
    final sheetFuture = showUiSheet(
      hostCtx,
      node: const {
        'type': 'column',
        'props': {'gap': 12},
        'children': [
          {'type': 'text', 'props': {'text': '插件弹层标题', 'style': 'title'}},
          {'type': 'button', 'props': {'label': '保存并关闭', 'kind': 'primary', 'data': {'count': 3}}, 'on': {'tap': 'save'}},
        ],
      },
      onAction: (actionId, data) {
        if (actionId == 'save') closeUiSheet(hostCtx, data);
      },
    );
    await tester.pumpAndSettle();
    expect(find.text('插件弹层标题'), findsOneWidget);
    await tester.tap(find.text('保存并关闭'));
    await tester.pumpAndSettle();
    expect(await sheetFuture, {'count': 3});

    // 2. 点遮罩关闭返回 null
    final cancelSheet = showUiSheet(
      hostCtx,
      node: const {'type': 'text', 'props': {'text': '可取消弹层'}},
      onAction: (_, _) {},
    );
    await tester.pumpAndSettle();
    expect(find.text('可取消弹层'), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(await cancelSheet, isNull);

    // 3. showUiConfirm：确定 → true，取消 → false
    final okFuture = showUiConfirm(hostCtx, '确定要清空缓存吗？');
    await tester.pumpAndSettle();
    expect(find.text('确定要清空缓存吗？'), findsOneWidget);
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(await okFuture, isTrue);

    final noFuture = showUiConfirm(hostCtx, '确定要删除吗？');
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(await noFuture, isFalse);
  });

  for (final dark in [false, true]) {
    final mode = dark ? 'dark' : 'light';
    testWidgets('UiNodeView 全组件渲染（$mode）', (tester) async {
      final shots = Platform.environment['V2_SHOTS'] == '1';
      if (shots) await _loadFonts();
      const size = Size(412, 1620);
      tester.view.physicalSize = size * 2;
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final key = GlobalKey();
      final base = buildTheme(dark ? Tok.darkTok : Tok.light, 17);
      final theme = shots ? base.copyWith(textTheme: base.textTheme.apply(fontFamily: _font)) : base;

      if (shots) {
        PaintingBinding.instance.imageCache.clear();
        await tester.pumpWidget(
          MaterialApp(theme: theme, home: const Scaffold()),
        );
        await tester.runAsync(() async {
          final ctx = tester.element(find.byType(Scaffold));
          await precacheImage(FileImage(File('${pluginDir.path}/dot.png')), ctx)
              .timeout(const Duration(seconds: 5), onTimeout: () {});
        });
      }

      await tester.pumpWidget(
        RepaintBoundary(
          key: key,
          child: ProviderScope(
            child: MaterialApp(
              theme: theme,
              debugShowCheckedModeBanner: false,
              locale: zhLocale,
              supportedLocales: const [zhLocale],
              localizationsDelegates: GlobalMaterialLocalizations.delegates,
              home: Scaffold(
                body: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(20, 20, 20, 32),
                  child: UiNodeView(
                    node: _showcaseNode(),
                    baseDir: pluginDir.path,
                    onAction: (_, _) {},
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(tester.takeException(), isNull);
      expect(find.text('界面描述组件总览'), findsOneWidget);
      expect(find.text('主按钮'), findsOneWidget);
      expect(find.text('本地词库'), findsOneWidget);
      expect(find.text('简体中文'), findsOneWidget);
      expect(find.text('panel.html'), findsOneWidget);

      if (shots) {
        final outDir = Directory('docs/整合/截图-v2')..createSync(recursive: true);
        await tester.runAsync(() async {
          final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
          final img = await boundary.toImage(pixelRatio: 2);
          try {
            final png = (await img.toByteData(format: ui.ImageByteFormat.png))!;
            File('${outDir.path}/01-ui-schema-$mode.png').writeAsBytesSync(png.buffer.asUint8List());
          } finally {
            img.dispose();
          }
        });
      }
    });
  }
}
