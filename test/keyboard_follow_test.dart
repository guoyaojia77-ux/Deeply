import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_tavern/kernel/api.dart';
import 'package:pocket_tavern/kernel/builtin/builtins.dart';
import 'package:pocket_tavern/kernel/kernel.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 「打字时对话跟着上移」插件：弹键盘时列表跟着底边往上挪，收起时落回；关掉插件就没有这项能力，列表原地不动。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('弹键盘列表跟着上移、收起落回，关掉插件能力就撤掉', () async {
    SharedPreferences.setMockInitialValues({});
    final kernel = KernelImpl(prefs: await SharedPreferences.getInstance());
    addTearDown(kernel.dispose);
    await kernel.register(const KeyboardFollowPlugin());

    final follow = kernel.caps.get<ChatViewportFollow>(CapKey.chatViewportFollow)!;
    expect(follow.follow(pixels: 1200, shift: 300), 1500); // 键盘弹起：底边上移 300，内容跟着上移 300
    expect(follow.follow(pixels: 1500, shift: -300), 1200); // 收起：落回原处
    expect(follow.follow(pixels: 1200, shift: .2), isNull); // 亚像素抖动不动

    await kernel.setEnabled('builtin.keyboard.follow', false);
    expect(kernel.caps.get<ChatViewportFollow>(CapKey.chatViewportFollow), isNull);
  });
}
