import 'dart:convert';

/// 旧版本把模板存成不分账号的 JSON 数组，暂存在该键下，等第一个登录账号读取时归到它名下。
const legacyTemplatesKey = '__legacy';

/// 解析预约模板存储，返回按账号分组的表；[migrated] 为 true 时调用方应立即写回。
({Map<String, dynamic> store, bool migrated}) decodeBookingTemplateStore(
  String raw,
  String owner,
) {
  var store = <String, dynamic>{};
  var migrated = false;
  try {
    final decoded = jsonDecode(raw.trim());
    if (decoded is Map) {
      store = Map<String, dynamic>.from(decoded);
    } else if (decoded is List) {
      store = {legacyTemplatesKey: decoded};
      migrated = true;
    }
  } catch (_) {}
  if (owner.isNotEmpty &&
      store.containsKey(legacyTemplatesKey) &&
      !store.containsKey(owner)) {
    store[owner] = store.remove(legacyTemplatesKey);
    migrated = true;
  }
  return (store: store, migrated: migrated);
}

/// 账号在存储里已有记录（哪怕是删空后的空列表）就不再补默认模板。
bool shouldSeedDefaultTemplates(Map<String, dynamic> store, String owner) =>
    !store.containsKey(owner);
