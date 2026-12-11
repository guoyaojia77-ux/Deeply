import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_tavern/chat/context_budget.dart';

void main() {
  test('中文及全角字符各计一，其他字符按四分之一计', () {
    expect(estimateTokens(''), 0);
    expect(estimateTokens('中Ａ，𠀀Ab🙂'), 4.75);
    expect(estimateTokens('hello world'), 2.75);
  });


}
