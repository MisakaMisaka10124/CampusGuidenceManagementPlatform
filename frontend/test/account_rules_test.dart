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

  test('C3 强口令校验：普通账号>=8位、管理员>=10位、禁止等于账号或学工号及常见弱口令', () {
    expect(strongPasswordRuleError('Abc1234'), isNotNull);
    expect(
      strongPasswordRuleError('Abcd12345', accountName: 'stu01', userCode: '202401'),
      isNull,
    );
    expect(
      strongPasswordRuleError('Abcd12345', isAdmin: true, accountName: 'admin'),
      isNotNull,
    );
    expect(
      strongPasswordRuleError('Abcd123456', isAdmin: true, accountName: 'admin'),
      isNull,
    );
    expect(
      strongPasswordRuleError('stu202401', accountName: 'stu202401'),
      isNotNull,
    );
    expect(
      strongPasswordRuleError('S20240001', userCode: 'S20240001'),
      isNotNull,
    );
    expect(strongPasswordRuleError('password123'), isNotNull);
    expect(strongPasswordRuleError('12345678a'), isNotNull);
  });
}
