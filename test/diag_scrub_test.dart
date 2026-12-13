import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_tavern/diag/diag_log.dart';

void main() {
  test('钥匙、Bearer、邮箱、手机号、网址参数被抹掉', () {
    final s = DiagLog.scrub('key sk-abcdef1234567890 Authorization: Bearer xyz.123 a.b@qq.com 13812345678 '
        'https://x.com/v1/chat?token=abc');
    expect(s, isNot(contains('abcdef1234567890')));
    expect(s, isNot(contains('xyz.123')));
    expect(s, isNot(contains('a.b@qq.com')));
    expect(s, isNot(contains('13812345678')));
    expect(s, isNot(contains('token=abc')));
    expect(s, contains('https://x.com/v1/chat?***'));
  });

  test('引号里的长文本和成段中文被省略，短的错误说明保留', () {
    final quoted = DiagLog.scrub('Invalid argument: "今天我想和你聊聊我最近的心事，其实我一直在想一件很重要的事情"');
    expect(quoted, contains('‹已省略'));
    expect(quoted, isNot(contains('心事')));
    final long = DiagLog.scrub('出错：${'这是一段很长的用户聊天内容' * 5}');
    expect(long, contains('‹已省略'));
    expect(DiagLog.scrub('余额不足，请充值'), '余额不足，请充值');
    expect(DiagLog.scrub("Null check operator used on a null value"), "Null check operator used on a null value");
  });

  test('FormatException 只留说明不留 source', () {
    final d = DiagLog.describe(const FormatException('Unexpected character', '{"content":"我的秘密聊天"}', 3));
    expect(d, 'Unexpected character');
  });
}
