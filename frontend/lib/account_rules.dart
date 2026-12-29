/// 账号资料校验：姓名、大陆手机号、密码。前后端口径保持一致。
library;

final _personName = RegExp(r'^[A-Za-z\u4e00-\u9fff]+(?: [A-Za-z\u4e00-\u9fff]+)*$');
final _mainlandMobile = RegExp(r'^1[3-9]\d{9}$');

/// 姓名只能是中文或英文字母，词之间可留一个空格。
String? personNameError(String value) {
  final name = value.trim();
  if (name.isEmpty) return '请填写姓名';
  if (name.length > 64) return '姓名不能超过 64 字';
  if (!_personName.hasMatch(name)) return '姓名只能使用中文或英文字母';
  return null;
}

/// 大陆手机号：1 开头，第二位 3–9，共 11 位。空值是否允许由调用方决定。
String? mainlandMobileError(String value, {bool optional = false}) {
  final phone = value.trim();
  if (phone.isEmpty) return optional ? null : '请填写手机号';
  if (!_mainlandMobile.hasMatch(phone)) return '请填写有效的大陆手机号';
  return null;
}

/// 密码须同时包含英文字母和数字，其余字符不限制，最长 128 位。
String? passwordRuleError(String value) {
  if (value.isEmpty) return '请填写密码';
  if (value.length > 128) return '密码不能超过 128 位';
  final hasLetter = RegExp(r'[A-Za-z]').hasMatch(value);
  final hasDigit = RegExp(r'[0-9]').hasMatch(value);
  if (!hasLetter || !hasDigit) return '密码须同时包含英文字母和数字';
  return null;
}

const Set<String> _commonWeakPasswords = {
  '12345678',
  '12345678a',
  'a1234567',
  'a12345678',
  'abc12345',
  'abcd1234',
  'abcdef12',
  'password1',
  'password12',
  'password123',
  'qwerty12',
  'qwerty123',
  'qazwsx12',
  'admin123',
  'admin1234',
  'admin12345',
  'admin123456',
  'pass1234',
  'pass12345',
  '1111111a',
  '0000000a',
  '8888888a',
  '6666666a',
};

/// C3 强口令规则（与后端 `Store.ValidateStrongPassword` 严格一致）：
/// 普通账号至少 8 位、系统管理员至少 10 位，同时包含字母与数字，禁止等于登录账号/学工号及常见弱口令。
String? strongPasswordRuleError(
  String value, {
  bool isAdmin = false,
  String accountName = '',
  String userCode = '',
}) {
  final minLen = isAdmin ? 10 : 8;
  if (value.isEmpty) return '请填写密码';
  if (value.length < minLen || value.length > 128) {
    return '密码长度须为 $minLen 至 128 位';
  }
  final baseErr = passwordRuleError(value);
  if (baseErr != null) return baseErr;
  final lower = value.toLowerCase();
  if (accountName.trim().isNotEmpty &&
      lower == accountName.trim().toLowerCase()) {
    return '密码不能与登录账号相同';
  }
  if (userCode.trim().isNotEmpty && lower == userCode.trim().toLowerCase()) {
    return '密码不能与学号或工号相同';
  }
  if (_commonWeakPasswords.contains(lower)) {
    return '密码过于简单（属于常见弱口令），请更换更复杂的字母数字组合';
  }
  return null;
}
