import 'package:campus_atlas/account_rules.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('姓名只接受中文或英文字母', () {
    expect(personNameError('张三'), isNull);
    expect(personNameError('Alice'), isNull);
    expect(personNameError('Alice Zhang'), isNull);
    expect(personNameError('张三1'), isNotNull);
    expect(personNameError('张_三'), isNotNull);
    expect(personNameError(''), isNotNull);
  });

  test('手机号须符合大陆号码', () {
    expect(mainlandMobileError('13800138000'), isNull);
    expect(mainlandMobileError('12800138000'), isNotNull);
    expect(mainlandMobileError('1380013800'), isNotNull);
    expect(mainlandMobileError('', optional: true), isNull);
    expect(mainlandMobileError(''), isNotNull);
  });

  test('密码须同时包含英文字母和数字', () {
    expect(passwordRuleError('abc123'), isNull);
    expect(passwordRuleError('A1!@#'), isNull);
    expect(passwordRuleError('abcdef'), isNotNull);
    expect(passwordRuleError('12345678'), isNotNull);
    expect(passwordRuleError(''), isNotNull);
  });
}
