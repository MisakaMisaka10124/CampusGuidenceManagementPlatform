import 'package:campus_atlas/announcement_scope.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const all = {'c1': '一班', 'c2': '二班', 'c3': '三班'};
  const taught = {'c1': '一班', 'c2': '二班'};

  test('教师编辑全校公告时保持全校范围', () {
    final r = announcementEditorInitial(
      teacherOnly: true,
      isEdit: true,
      existingScope: 'all',
      existingValue: '',
      classChoices: taught,
      allClasses: all,
    );
    expect(r.scope, 'all');
  });

  test('原目标班级不在授课列表时保留并选中，不改成第一个班', () {
    final r = announcementEditorInitial(
      teacherOnly: true,
      isEdit: true,
      existingScope: 'class',
      existingValue: 'c3',
      classChoices: taught,
      allClasses: all,
    );
    expect(r.scope, 'class');
    expect(r.classId, 'c3');
    expect(r.classChoices['c3'], '三班');
  });

  test('原目标在授课列表内直接选中', () {
    final r = announcementEditorInitial(
      teacherOnly: true,
      isEdit: true,
      existingScope: 'class',
      existingValue: 'c2',
      classChoices: taught,
      allClasses: all,
    );
    expect(r.classId, 'c2');
    expect(r.classChoices.length, 2);
  });

  test('教师新建公告只能投放授课班级，默认第一个', () {
    final r = announcementEditorInitial(
      teacherOnly: true,
      isEdit: false,
      existingScope: '',
      existingValue: '',
      classChoices: taught,
      allClasses: all,
    );
    expect(r.scope, 'class');
    expect(r.classId, 'c1');
  });

  test('管理员新建默认全校', () {
    final r = announcementEditorInitial(
      teacherOnly: false,
      isEdit: false,
      existingScope: '',
      existingValue: '',
      classChoices: all,
      allClasses: all,
    );
    expect(r.scope, 'all');
  });
}
