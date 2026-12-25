import 'dart:convert';

/// 旧版本把模板存成不分账号的 JSON 数组，暂存在该键下，等第一个登录账号读取时归到它名下。
const legacyTemplatesKey = '__legacy';

/// 存储内容无法解析时原样保留在该键下，避免下一次保存把所有账号的模板一并覆盖。
const corruptBackupKey = '__corrupt_backup';

/// 解析预约模板存储，返回按账号分组的表；[migrated] 为 true 时调用方应立即写回。
({Map<String, dynamic> store, bool migrated}) decodeBookingTemplateStore(
  String raw,
  String owner,
) {
  var store = <String, dynamic>{};
  var migrated = false;
  final text = raw.trim();
  if (text.isNotEmpty) {
    try {
      final decoded = jsonDecode(text);
      if (decoded is Map) {
        store = Map<String, dynamic>.from(decoded);
      } else if (decoded is List) {
        store = {legacyTemplatesKey: decoded};
        migrated = true;
      } else {
        store = {corruptBackupKey: text};
      }
    } catch (_) {
      store = {corruptBackupKey: text};
    }
  }
  // 旧模板只迁移一次：第一个登录账号没有记录就归它，已有记录就丢弃，之后的账号都不会再继承
  if (owner.isNotEmpty && store.containsKey(legacyTemplatesKey)) {
    final legacy = store.remove(legacyTemplatesKey);
    if (!store.containsKey(owner)) store[owner] = legacy;
    migrated = true;
  }
  return (store: store, migrated: migrated);
}

/// 账号在存储里已有记录（哪怕是删空后的空列表）就不再补默认模板。
bool shouldSeedDefaultTemplates(Map<String, dynamic> store, String owner) =>
    !store.containsKey(owner);
