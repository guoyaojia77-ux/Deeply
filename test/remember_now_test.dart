import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_tavern/kernel/builtin/memory_pipeline.dart';

void main() {
  test('明确要求记住时当轮提取记忆', () {
    expect(wantsRememberNow('以后所有对话如果遇到小郭奉孝，说的就是我'), isTrue);
    expect(wantsRememberNow('记住我喜欢猫'), isTrue);
    expect(wantsRememberNow('叫我阿佳就行'), isTrue);
    expect(wantsRememberNow('小郭奉孝是谁？'), isFalse);
    expect(wantsRememberNow('今天天气怎么样'), isFalse);
  });
}
