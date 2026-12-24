/// 公告编辑器的投放范围初值。
///
/// 编辑已有公告时保持原范围与目标：教师编辑在授课范围限制之前发布的公告，原目标班级不在授课列表里时
/// 作为选项保留并选中，不静默改成第一个授课班级。新建公告时教师只能投放到授课班级。
({String scope, String classId, Map<String, String> classChoices})
announcementEditorInitial({
  required bool teacherOnly,
  required bool isEdit,
  required String existingScope,
  required String existingValue,
  required Map<String, String> classChoices,
  required Map<String, String> allClasses,
}) {
  final scope = isEdit
      ? (existingScope.isEmpty ? 'all' : existingScope)
      : (teacherOnly ? 'class' : 'all');
  final choices = Map<String, String>.from(classChoices);
  if (isEdit &&
      scope == 'class' &&
      existingValue.isNotEmpty &&
      !choices.containsKey(existingValue)) {
    choices[existingValue] = allClasses[existingValue] ?? existingValue;
  }
  final classId = scope == 'class' && choices.containsKey(existingValue)
      ? existingValue
      : (choices.isNotEmpty ? choices.keys.first : '');
  return (scope: scope, classId: classId, classChoices: choices);
}
