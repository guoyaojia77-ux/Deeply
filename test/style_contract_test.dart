import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_tavern/kernel/slots.dart';

/// 防「接口收下了、界面没用上」的假通过：组件表里每个组件都必须真有控件在读它的样式。
void main() {
  test('组件表里每个组件都有控件在用（StyleBuilder 读取）', () {
    final src = [
      for (final f in Directory('lib').listSync(recursive: true))
        if (f is File && f.path.endsWith('.dart') && !f.path.replaceAll('\\', '/').endsWith('kernel/slots.dart')) f.readAsStringSync(),
    ].join('\n');
    final names = {
      'bubble.user': 'bubbleUser', 'bubble.assistant': 'bubbleAssistant', 'composer': 'composer', 'topbar': 'topbar',
      'sheet': 'sheet', 'card': 'card', 'button.primary': 'buttonPrimary', 'drawer': 'drawer', 'section': 'section',
      'listRow': 'listRow', 'switch': 'toggle', 'slider': 'slider', 'segmented': 'segmented', 'chip': 'chip',
      'menu': 'menu', 'toast': 'toast', 'dialog': 'dialog', 'iconButton': 'iconButton',
    };
    expect(names.keys.toSet(), StyleComponent.all);
    final unused = [
      for (final e in names.entries)
        if (!src.contains('StyleComponent.${e.value}')) e.key,
    ];
    expect(unused, isEmpty, reason: '这些组件插件能设样式，但没有任何控件读取：$unused');
  });

  test('宿主只收真有控件读取的组件：rendered 里的每个都有控件用', () {
    final src = [
      for (final f in Directory('lib').listSync(recursive: true))
        if (f is File && f.path.endsWith('.dart') && !f.path.replaceAll('\\', '/').endsWith('kernel/slots.dart')) f.readAsStringSync(),
    ].join('\n');
    const consts = {
      'bubble.user': 'bubbleUser', 'bubble.assistant': 'bubbleAssistant', 'composer': 'composer', 'topbar': 'topbar',
      'sheet': 'sheet', 'card': 'card', 'button.primary': 'buttonPrimary', 'drawer': 'drawer', 'section': 'section',
      'listRow': 'listRow', 'switch': 'toggle', 'slider': 'slider', 'segmented': 'segmented', 'chip': 'chip',
      'menu': 'menu', 'toast': 'toast', 'dialog': 'dialog', 'iconButton': 'iconButton',
    };
    for (final c in StyleComponent.rendered) {
      expect(src.contains('StyleComponent.${consts[c]}'), isTrue, reason: '$c 标成已渲染，但没有控件读取');
    }
    expect(styleProblems('drawer', {}), StyleComponent.rendered.contains('drawer') ? isEmpty : isNotEmpty);
  });

  test('未知组件、未知字段、未知子字段、非颜色都点名报错', () {
    expect(styleProblems('nope', {}).single, contains('nope'));
    expect(styleProblems('card', {'borderWidth': 2}).single, contains('borderWidth'));
    expect(styleProblems('card', {'shadow': {'dx': 2}}).single, contains('dx'));
    expect(styleProblems('card', {'bg': 'banana'}).single, contains('bg'));
    expect(styleProblems('card', {'bg': '#fff', 'border': {'width': 2, 'color': '#000'}, 'shadow': {'x': 2, 'y': 2, 'blur': 0}}), isEmpty);
    expect(tokenProblems({'pixelated': true}).single, contains('pixelated'));
    expect(tokenProblems({'cardCorner': 0, 'dark': {'bg': '#000'}}), isEmpty);
  });

  test('确认框都走 AppDialog（否则插件的 dialog 样式接不到）', () {
    final offenders = [
      for (final f in Directory('lib').listSync(recursive: true))
        if (f is File && f.path.endsWith('.dart') && !f.path.replaceAll('\\', '/').endsWith('core/widgets.dart') &&
            RegExp(r'\bAlertDialog\(').hasMatch(f.readAsStringSync()))
          f.path,
    ];
    expect(offenders, isEmpty, reason: '这些文件直接用了 AlertDialog，换成 AppDialog');
  });
}
