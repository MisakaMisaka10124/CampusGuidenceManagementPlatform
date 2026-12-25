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
