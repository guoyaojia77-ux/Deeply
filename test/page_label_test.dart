import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pocket_tavern/core/settings.dart';
import 'package:pocket_tavern/core/sheet.dart';
import 'package:pocket_tavern/core/tokens.dart';
import 'package:pocket_tavern/kernel/slots.dart';

// 背景面上的字色：默认和原来一模一样，插件单独设时只改背景上的字、不动卡片里的字。
void main() {
  test('默认 pageLabel / pageLabel2 就是 label / label2（不设就一像素不变）', () {
    for (final dark in [false, true]) {
      final t = Tok.forSettings(const AppSettings(), {}, dark: dark);
      expect(t.pageLabel, t.label);
      expect(t.pageLabel2, t.label2);
      expect(t.pageTitleStyle.color, t.label);
      expect(t.pageSectionStyle.color, t.label2);
    }
  });

  test('外观令牌接受 pageLabel / pageLabel2，写错颜色点名报错', () {
    expect(tokenProblems({'light': {'pageLabel': '#FFFFFF', 'pageLabel2': '#CCCCCC'}}), isEmpty);
    expect(tokenProblems({'pageLabel': 'white'}).single, contains('pageLabel'));
  });

  testWidgets('设了 pageLabel2：面板分组标题变色，卡片里的字不变', (tester) async {
    final base = Tok.forSettings(const AppSettings(), {}, dark: false);
    const page2 = Color(0xFFCFC6EE);
    final tok = Tok(
      bg: base.bg, card: base.card, label: base.label, label2: base.label2, label3: base.label3,
      fill: base.fill, fill2: base.fill2, sep: base.sep, accent: base.accent, onAccent: base.onAccent,
      seal: base.seal, userBubble: base.userBubble, shadow: base.shadow, dark: false,
      pageLabel2Override: page2,
    );
    await tester.pumpWidget(MaterialApp(
      theme: buildTheme(tok, 16),
      home: const Scaffold(
        body: SheetSection(title: '分组', children: [SheetListRow(title: '卡片里的字')]),
      ),
    ));
    final title = tester.widget<Text>(find.text('分组'));
    expect(title.style?.color, page2);
    final row = tester.widget<Text>(find.text('卡片里的字'));
    expect(row.style?.color, isNot(page2));
  });
}
