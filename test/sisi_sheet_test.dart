import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pocket_tavern/pets/sisi.dart';

// 生成一张各状态对照图（不进 CI，手动跑：SISI_SHEET=1 flutter test test/sisi_sheet_test.dart）
void main() {
  testWidgets('对照图', (tester) async {
    final keys = sisiStates.keys.toList();
    final key = GlobalKey();
    const cell = 110.0;
    tester.view.physicalSize = const Size(cell * 8, cell * 5 * 2);
    tester.view.devicePixelRatio = 1;
    Widget grid(bool dark, SisiEdge? edge) => Container(
          color: dark ? const Color(0xFF1A1B1E) : const Color(0xFFF2F3F5),
          child: Wrap(children: [
            for (final k in keys)
              SizedBox(width: cell, height: cell, child: Center(child: Sisi2(act: k, size: 72, dark: dark, edge: edge, idleMoods: false))),
          ]),
        );
    await tester.pumpWidget(MaterialApp(
      debugShowCheckedModeBanner: false,
      home: RepaintBoundary(key: key, child: Column(children: [grid(false, null), grid(true, null)])),
    ));
    for (final ms in [1200, 2600]) {
      for (var i = 0; i < (ms == 1200 ? 75 : 88); i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      await tester.runAsync(() async {
        final img = await (key.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage();
        final png = await img.toByteData(format: ui.ImageByteFormat.png);
        File('.redesign-verification/sisi-sheet-$ms.png').writeAsBytesSync(png!.buffer.asUint8List());
      });
    }
    // 状态名顺序
    File('.redesign-verification/sisi-sheet-order.txt').writeAsStringSync(keys.join('\n'));
  }, skip: !Platform.environment.containsKey('SISI_SHEET'));
}
