import 'dart:convert';

import 'package:campus_atlas/booking_template_store.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final legacy = jsonEncode([
    {'title': '组会', 'roomId': 'A101', 'start': 840, 'end': 960},
  ]);

  test('旧版数组格式归到第一个登录账号名下，模板不丢', () {
    final r = decodeBookingTemplateStore(legacy, 'alice');
    expect(r.migrated, isTrue);
    expect(r.store.containsKey(legacyTemplatesKey), isFalse);
    expect((r.store['alice'] as List).single['title'], '组会');
  });

  test('未登录时读到旧格式先暂存，不归给匿名账号', () {
    final r = decodeBookingTemplateStore(legacy, '');
    expect(r.store.keys, [legacyTemplatesKey]);

    final later = decodeBookingTemplateStore(jsonEncode(r.store), 'bob');
    expect(later.migrated, isTrue);
    expect((later.store['bob'] as List).length, 1);
  });

  test('账号已有记录时不被旧数据覆盖，旧数据随即清除', () {
    final raw = jsonEncode({
      legacyTemplatesKey: jsonDecode(legacy),
      'alice': <dynamic>[],
    });
    final r = decodeBookingTemplateStore(raw, 'alice');
    expect(r.migrated, isTrue);
    expect(r.store['alice'], isEmpty);
    expect(r.store.containsKey(legacyTemplatesKey), isFalse);
  });

  test('旧模板只给第一个登录账号，之后的账号不再继承', () {
    final first = decodeBookingTemplateStore(legacy, 'alice');
    final second = decodeBookingTemplateStore(jsonEncode(first.store), 'bob');
    expect(second.store.containsKey('bob'), isFalse);
    expect(shouldSeedDefaultTemplates(second.store, 'bob'), isTrue);
  });

  test('删空后不再补默认模板，新账号才补', () {
    final store = {'alice': <dynamic>[]};
    expect(shouldSeedDefaultTemplates(store, 'alice'), isFalse);
    expect(shouldSeedDefaultTemplates(store, 'carol'), isTrue);
  });

  test('空存储返回空表，损坏内容保留备份', () {
    expect(decodeBookingTemplateStore('', 'alice').store, isEmpty);
    final r = decodeBookingTemplateStore('{oops', 'alice');
    expect(r.store[corruptBackupKey], '{oops');
    expect(shouldSeedDefaultTemplates(r.store, 'alice'), isTrue);
  });
}
