part of 'main.dart';

class _Field {
  final String key, label, initial;
  final Map<String, String>? options;
  final bool hidden;
  final bool optional;
  final bool readOnly;
  final bool numeric;
  final bool preserveWhitespace;
  final int minLength;
  final int maxLength;
  final int maxLines;
  final bool decimal;
  final num? minValue;
  final num? maxValue;
  final String? Function(String value)? validate;

  const _Field(
    this.key,
    this.label, {
    this.initial = '',
    this.options,
    this.hidden = false,
    this.optional = false,
    this.readOnly = false,
    this.numeric = false,
    this.preserveWhitespace = false,
    this.minLength = 0,
    this.maxLength = 300,
    this.maxLines = 1,
    this.decimal = false,
    this.minValue,
    this.maxValue,
    this.validate,
  });

  /// 初始值与校验同一口径：去空白、超长截断，选项不在列表里时落到第一个有效选项。
  String get normalizedInitial {
    final opts = options;
    if (opts != null) {
      if (opts.containsKey(initial)) return initial;
      final t = initial.trim();
      if (opts.containsKey(t)) return t;
      if (optional && opts.containsKey('')) return '';
      return opts.isNotEmpty ? opts.keys.first : '';
    }
    final v = preserveWhitespace ? initial : initial.trim();
    return v.length > maxLength ? v.substring(0, maxLength) : v;
  }
}

/// form() 通过 escapeAction 按钮关闭时返回的标记键。
const formEscapeKey = '__escape';

extension Resources on _Campus {
  Future<Map<String, String>?> form(
    String title,
    List<_Field> fields, {
    String action = '保存',
    bool dismissible = true,
    String? escapeAction,
  }) async {
    final seenKeys = <String>{};
    fields = [
      for (final f in fields)
        if (seenKeys.add(f.key)) f,
    ];
    final values = {for (final f in fields) f.key: f.normalizedInitial};
    final key = GlobalKey<FormState>();
    final revealed = <String>{};
    return showGlassModal<Map<String, String>>(
      barrierDismissible: dismissible,
      builder: (c) => PopScope(
        canPop: dismissible,
        child: StatefulBuilder(
          builder: (c, setModalState) => GlassDialog(
            title: title,
            dismissible: dismissible,
            content: Form(
            key: key,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final f in fields)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: f.options == null
                        ? TextFormField(
                            initialValue: values[f.key],
                            enabled: !f.readOnly,
                            obscureText: f.hidden && !revealed.contains(f.key),
                            maxLength: f.maxLength,
                            maxLines: f.hidden ? 1 : f.maxLines,
                            keyboardType: f.decimal
                                ? const TextInputType.numberWithOptions(
                                    signed: true,
                                    decimal: true,
                                  )
                                : (f.numeric
                                      ? TextInputType.number
                                      : TextInputType.text),
                            decoration: InputDecoration(
                              labelText: f.label,
                              counterText: f.maxLength > 300 ? null : '',
                              suffixIcon: f.hidden
                                  ? IconButton(
                                      tooltip: revealed.contains(f.key)
                                          ? '隐藏密码'
                                          : '显示密码',
                                      icon: Icon(
                                        revealed.contains(f.key)
                                            ? Icons.visibility_off_outlined
                                            : Icons.visibility_outlined,
                                        size: 20,
                                      ),
                                      onPressed: () => setModalState(() {
                                        if (!revealed.remove(f.key)) {
                                          revealed.add(f.key);
                                        }
                                      }),
                                    )
                                  : null,
                            ),
                            onChanged: (v) => values[f.key] =
                                f.preserveWhitespace ? v : v.trim(),
                            validator: (v) {
                              if (f.readOnly) return null;
                              final raw = v ?? '';
                              final check =
                                  f.preserveWhitespace ? raw : raw.trim();
                              if (!f.optional && check.isEmpty) {
                                return '请填写${f.label}';
                              }
                              if (check.isNotEmpty &&
                                  f.minLength > 0 &&
                                  check.length < f.minLength) {
                                return '${f.label}至少需 ${f.minLength} 位';
                              }
                              if ((f.numeric || f.decimal) && check.isNotEmpty) {
                                final num? n = f.decimal
                                    ? double.tryParse(check)
                                    : int.tryParse(check);
                                if (n == null || !n.isFinite) {
                                  return f.decimal
                                      ? '${f.label}须为有效数字'
                                      : '${f.label}须为有效整数';
                                }
                                if (f.minValue != null && n < f.minValue!) {
                                  return '${f.label}不能小于 ${f.minValue}';
                                }
                                if (f.maxValue != null && n > f.maxValue!) {
                                  return '${f.label}不能大于 ${f.maxValue}';
                                }
                              }
                              if (f.validate != null &&
                                  (check.isNotEmpty || !f.optional)) {
                                return f.validate!(check);
                              }
                              return null;
                            },
                          )
                        : FormField<String>(
                            initialValue: values[f.key],
                            validator: (v) =>
                                (!f.optional &&
                                    (v == null ||
                                        v.isEmpty ||
                                        !f.options!.containsKey(v)))
                                ? '请选择有效的${f.label}'
                                : null,
                            builder: (fieldState) => Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                GlassSelectField(
                                  title: f.label,
                                  value: values[f.key] ?? '',
                                  choices: f.options!,
                                  expanded: true,
                                  showLabelCaption: true,
                                  onChanged: (picked) {
                                    setModalState(() => values[f.key] = picked);
                                    fieldState.didChange(picked);
                                  },
                                ),
                                if (fieldState.hasError)
                                  Padding(
                                    padding: const EdgeInsets.only(
                                      left: 12,
                                      top: 5,
                                    ),
                                    child: Text(
                                      fieldState.errorText!,
                                      style: TextStyle(
                                        color: pal.busyColor,
                                        fontSize: HigTokens.footnote,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                  ),
              ],
            ),
          ),
          actions: [
            if (dismissible)
              GlassButton(text: '取消', onPressed: () => Navigator.pop(c)),
            if (escapeAction != null)
              GlassButton(
                text: escapeAction,
                onPressed: () => Navigator.pop(c, {formEscapeKey: '1'}),
              ),
            GlassButton(
              primary: true,
              text: action,
              onPressed: () {
                if (key.currentState!.validate()) Navigator.pop(c, values);
              },
            ),
          ],
        ),
      ),
      ),
    );
  }

  Future<bool> account() async {
    if (signed) {
      // 竖屏没有个人资料浮层，个人资料在「更多」里
      if (_wasNarrow) {
        if (!settingsOpen) toggleSettingsPopover();
      } else if (!profileOpen) {
        toggleProfile(narrow: false);
      }
      return true;
    }
    return await showGlassModal<bool>(
          builder: (c) => _AuthCaptchaDialog(campus: this),
        ) ??
        false;
  }

  Future<void> changePassword({bool forced = false}) async {
    if (!signed) return;
    var draft = const <String, String>{};
    while (true) {
      final f = await form(
        forced ? '首次登录请修改初始密码' : '修改登录密码',
        [
          _Field(
            'oldPassword',
            '当前密码',
            initial: draft['oldPassword'] ?? '',
            hidden: true,
            preserveWhitespace: true,
          ),
          _Field(
            'newPassword',
            '新密码',
            initial: draft['newPassword'] ?? '',
            hidden: true,
            preserveWhitespace: true,
            maxLength: 128,
            validate: passwordRuleError,
          ),
        ],
        action: '更新密码',
        dismissible: !forced,
        escapeAction: forced ? '退出登录' : null,
      );
      if (f != null && f[formEscapeKey] == '1') {
        await logout();
        return;
      }
      if (f == null) {
        if (forced && signed && mustChangePassword) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && signed && mustChangePassword) {
              changePassword(forced: true);
            }
          });
        }
        return;
      }
      if (await submit(ApiPaths.password, f)) {
        // 刷新失败时本地仍是「须改密」，这里直接清掉，避免改完还被反复拦截
        final cur = data;
        if (cur != null && cur['mustChangePassword'] == true) {
          updateView(() => data = {...cur, 'mustChangePassword': false});
        }
        message('密码已修改');
        if (_pendingLatestAppVersion.isNotEmpty) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && !mustChangePassword) {
              unawaited(_maybePromptAppUpdate(_pendingLatestAppVersion));
            }
          });
        }
        return;
      }
      // 失败时带着刚填的内容重开，原因已由 submit 提示
      if (!signed) return;
      draft = f;
    }
  }

  Future<void> editProfile() async {
    if (!signed) return;
    final f = await form('编辑个人资料', [
      _Field(
        'realName',
        '姓名',
        initial: safeStr(data?['realName']),
        maxLength: 64,
        validate: personNameError,
      ),
      _Field(
        'phone',
        '手机号',
        initial: safeStr(data?['phone']),
        optional: true,
        maxLength: 11,
        validate: (v) => mainlandMobileError(v, optional: true),
      ),
    ]);
    if (f != null && await submit(ApiPaths.profile, f)) {
      message('个人资料已更新');
    }
  }

  Future<void> createManagedUser() async {
    final classOpts = {
      '': '不分配',
      for (final c in classes) safeStr(c['id']): safeStr(c['name']),
    };
    var draft = const <String, String>{};
    while (true) {
      final f = await form(
        '创建校园账号',
        [
          _Field('name', '登录账号', initial: draft['name'] ?? '', minLength: 2, maxLength: 32),
          _Field(
            'password',
            '初始密码',
            initial: draft['password'] ?? '',
            hidden: true,
            preserveWhitespace: true,
            maxLength: 128,
            validate: passwordRuleError,
          ),
          _Field(
            'role',
            '账号角色',
            initial: draft['role'] ?? 'teacher',
            options: const {
              'teacher': '教师',
              'student': '学生',
              'dept_admin': '院系管理员',
              'maintainer': '维修专员',
              'observer': '只读观察员',
              'admin': '系统管理员',
            },
          ),
          _Field(
            'realName',
            '真实姓名',
            initial: draft['realName'] ?? '',
            maxLength: 64,
            validate: personNameError,
          ),
          _Field('code', '工号 / 学号', initial: draft['code'] ?? '', minLength: 2, maxLength: 64),
          _Field(
            'classId',
            '学生所属班级（学生院系由班级自动派生）',
            initial: draft['classId'] ??
                (classes.isNotEmpty ? safeStr(classes.first['id']) : ''),
            options: classOpts,
            optional: true,
          ),
          _Field(
            'departmentId',
            '教职工归属院系（非学生可选，多院系可在用户管理追加）',
            initial: draft['departmentId'] ?? '',
            options: {
              '': '暂不指定院系',
              for (final d in assignableDepartments)
                safeStr(d['id']): '${safeStr(d['name'])}（${safeStr(d['code'])}）',
            },
            optional: true,
          ),
          _Field(
            'phone',
            '手机号',
            initial: draft['phone'] ?? '',
            optional: true,
            maxLength: 11,
            validate: (v) => mainlandMobileError(v, optional: true),
          ),
        ],
        action: '创建账号',
      );
      if (f == null) return;
      if (f['role'] == 'student' && safeStr(f['classId']).trim().isEmpty) {
        message('学生账号必须选择有效的所属班级');
        draft = f;
        continue;
      }
      final pickedDeptId = safeStr(f['departmentId']).trim();
      final payload = <String, dynamic>{
        'name': f['name'],
        'password': f['password'],
        'role': f['role'],
        'realName': f['realName'],
        'code': f['code'],
        'classId': f['role'] == 'student' ? f['classId'] : '',
        'phone': f['phone'],
        if (f['role'] != 'student' && pickedDeptId.isNotEmpty)
          'departmentIds': [pickedDeptId],
      };
      if (await submit(ApiPaths.adminUser, payload)) {
        message('账号已创建（首次登录将要求修改初始密码）');
        return;
      }
      // 失败时带着刚填的内容重开，原因已由 submit 提示
      if (!signed) return;
      draft = f;
    }
  }

  Future<void> manageRoles() async {
    var keyword = '';
    var roleFilter = '';
    var statusFilter = '';
    final picked = await showGlassModal<RowData>(
      builder: (c) => GlassDialog(
        title: '用户管理',
        maxWidth: 560,
        content: ValueListenableBuilder<int>(
          valueListenable: dataRevision,
          builder: (_, __, ___) => StatefulBuilder(
          builder: (ctx, setList) {
            final users = rows('accounts');
            final unmappedDeptAdmins = users.where((u) {
              if (safeStr(u['role']) != 'dept_admin') return false;
              final dList = u['departmentIds'];
              return dList is! List || dList.isEmpty;
            }).length;
            final kw = keyword.trim().toLowerCase();
            final shown = users.where((user) {
              final role = safeStr(user['role']);
              final status = safeStr(user['status'], 'active');
              if (roleFilter.isNotEmpty && role != roleFilter) return false;
              if (statusFilter.isNotEmpty && status != statusFilter) return false;
              if (kw.isEmpty) return true;
              final rawDepts = user['departmentIds'];
              final deptStr = rawDepts is List
                  ? departmentListLabel(rawDepts.map((e) => e.toString()), emptyText: '')
                  : '';
              return [
                safeStr(user['name']),
                safeStr(user['realName']),
                safeStr(user['code']),
                safeStr(user['phone']),
                className(safeStr(user['classId'])),
                deptStr,
              ].any((v) => v.toLowerCase().contains(kw));
            }).toList();
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (unmappedDeptAdmins > 0)
                  Container(
                    margin: const EdgeInsets.only(bottom: 10),
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: pal.warnColor.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(HigTokens.rControl),
                      border: Border.all(color: pal.warnColor.withValues(alpha: 0.4)),
                    ),
                    child: label(
                      '待办提示：当前有 $unmappedDeptAdmins 名院系管理员尚未指派负责院系，点击对应账号即可绑定院系。',
                      size: 13,
                      color: pal.warnColor,
                      weight: FontWeight.w600,
                    ),
                  ),
                TextField(
                  decoration: const InputDecoration(
                    hintText: '搜索姓名、账号、学工号、班级或院系',
                    prefixIcon: Icon(Icons.search_rounded),
                  ),
                  onChanged: (v) => setList(() => keyword = v),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: GlassSelectField(
                        title: '按角色筛选',
                        value: roleFilter,
                        choices: const {
                          '': '全部角色（6类）',
                          'student': '学生',
                          'teacher': '教师',
                          'dept_admin': '院系管理员',
                          'maintainer': '维修专员',
                          'observer': '只读观察员',
                          'admin': '系统管理员',
                        },
                        expanded: true,
                        onChanged: (v) => setList(() => roleFilter = v),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: GlassSelectField(
                        title: '按账号状态',
                        value: statusFilter,
                        choices: const {
                          '': '全部状态',
                          'active': '正常启用',
                          'disabled': '已停用',
                        },
                        expanded: true,
                        onChanged: (v) => setList(() => statusFilter = v),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                if (shown.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 24),
                    child: label(
                      '没有符合条件的用户',
                      color: pal.muted,
                      align: TextAlign.center,
                    ),
                  ),
                for (final user in shown) ...[
                  Builder(
                    builder: (_) {
                      final uRole = safeStr(user['role']);
                      final uStatus = safeStr(user['status'], 'active');
                      final isDisabled = uStatus == 'disabled';
                      final uCid = safeStr(user['classId']);
                      final rawDepts = user['departmentIds'];
                      final deptIds = rawDepts is List
                          ? [for (final e in rawDepts) if (e != null) e.toString()]
                          : const <String>[];
                      final deptSummary = uRole == 'student'
                          ? (_classById.containsKey(uCid.toLowerCase())
                              ? classDepartmentName(_classById[uCid.toLowerCase()]!)
                              : '')
                          : (deptIds.isNotEmpty
                              ? departmentListLabel(deptIds, emptyText: '')
                              : (uRole == 'dept_admin' ? '待分配院系' : ''));
                      return ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(
                          isDisabled
                              ? Icons.person_off_outlined
                              : Icons.person_outline_rounded,
                          color: isDisabled ? pal.warnColor : pal.accent,
                        ),
                        title: label(
                          '${safeStr(user['realName']).isNotEmpty ? safeStr(user['realName']) : safeStr(user['name'])}'
                          '（${safeStr(user['name'])}）'
                          '${isDisabled ? '  [已停用]' : ''}',
                          weight: FontWeight.w600,
                          color: isDisabled ? pal.muted : pal.ink,
                        ),
                        subtitle: label(
                          [
                            roleLabel(uRole),
                            if (uCid.isNotEmpty) className(uCid),
                            if (deptSummary.isNotEmpty) deptSummary,
                            if (safeStr(user['code']).isNotEmpty) safeStr(user['code']),
                            if (safeStr(user['permissions']).isNotEmpty)
                              '附加权限:${safeStr(user['permissions'])}',
                          ].join(' · '),
                          size: 13.5,
                          color: uRole == 'dept_admin' && deptIds.isEmpty
                              ? pal.warnColor
                              : pal.muted,
                        ),
                        trailing: Icon(
                          Icons.chevron_right_rounded,
                          color: pal.muted,
                        ),
                        onTap: () => Navigator.pop(c, user),
                      );
                    },
                  ),
                ],
              ],
            );
          },
          ),
        ),
        actions: [
          GlassButton(
            icon: Icons.account_tree_outlined,
            text: '院系建制',
            onPressed: () {
              Navigator.pop(c);
              manageDepartments();
            },
          ),
          GlassButton(
            icon: Icons.group_add_rounded,
            text: '批量注册师生',
            onPressed: () {
              Navigator.pop(c);
              openBatchUserImportModal();
            },
          ),
          GlassButton(
            primary: true,
            icon: Icons.person_add_alt_1_rounded,
            text: '创建单个账号',
            onPressed: () {
              Navigator.pop(c);
              createManagedUser();
            },
          ),
        ],
      ),
    );
    if (picked == null) return;
    final pickedName = safeStr(picked['name']).toLowerCase();
    final chosen = rows('accounts').firstWhere(
      (u) => safeStr(u['name']).toLowerCase() == pickedName,
      orElse: () => const {},
    );
    if (chosen.isEmpty) {
      message('该账号已不存在');
      return manageRoles();
    }
    await _openSingleUserManageModal(chosen);
  }

  Future<void> _openSingleUserManageModal(RowData chosen) async {
    final targetName = safeStr(chosen['name']);
    final targetReal = safeStr(chosen['realName'], targetName);
    final isSelf = targetName.toLowerCase() == safeStr(data?['user']).toLowerCase();
    final curStatus = safeStr(chosen['status'], 'active');
    final isDisabled = curStatus == 'disabled';
    String pickedRole = const {
      'student',
      'teacher',
      'dept_admin',
      'maintainer',
      'observer',
      'admin',
    }.contains(safeStr(chosen['role']))
        ? safeStr(chosen['role'])
        : 'student';
    final activeClasses = classes.where((cl) => safeInt(cl['active'], 1) == 1).toList();
    final classOpts = {
      for (final cl in activeClasses)
        safeStr(cl['id']): '${safeStr(cl['name'])}（${classDepartmentName(cl)}）',
    };
    final existingCid = safeStr(chosen['classId']);
    if (existingCid.isNotEmpty && !classOpts.containsKey(existingCid)) {
      classOpts[existingCid] = className(existingCid);
    }
    String pickedClassId = classOpts.containsKey(existingCid)
        ? existingCid
        : (classOpts.isNotEmpty ? classOpts.keys.first : '');
    final rawDepts = chosen['departmentIds'];
    final pickedDeptIds = <String>{
      if (rawDepts is List)
        for (final e in rawDepts)
          if (e != null && e.toString().trim().isNotEmpty) e.toString().trim(),
    };
    bool busy = false;
    String errMsg = '';

    await showGlassModal<void>(
      builder: (ctx) => StatefulBuilder(
        builder: (c, setModalState) => GlassDialog(
          maxWidth: 540,
          title: '管理用户 · $targetReal（$targetName）',
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: isDisabled
                      ? pal.warnColor.withValues(alpha: 0.14)
                      : pal.cardFill,
                  borderRadius: BorderRadius.circular(HigTokens.rControl),
                  border: Border.all(
                    color: isDisabled
                        ? pal.warnColor.withValues(alpha: 0.4)
                        : pal.glassBorder,
                  ),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          label(
                            '当前账号状态：${accountStatusLabel(curStatus)}',
                            weight: FontWeight.w700,
                            color: isDisabled ? pal.warnColor : pal.ink,
                          ),
                          if (isDisabled && safeStr(chosen['disableReason']).isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: label(
                                '停用说明：${safeStr(chosen['disableReason'])}',
                                size: HigTokens.footnote,
                                color: pal.muted,
                              ),
                            )
                          else
                            Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: label(
                                '停用账号与角色已彻底解耦：停用/恢复保留原角色、班级、院系与权限不变。',
                                size: HigTokens.footnote,
                                color: pal.muted,
                              ),
                            ),
                        ],
                      ),
                    ),
                    if (!isSelf)
                      GlassButton(
                        compact: true,
                        icon: isDisabled
                            ? Icons.check_circle_outline_rounded
                            : Icons.block_rounded,
                        text: isDisabled ? '恢复启用' : '停用账号',
                        onPressed: busy
                            ? null
                            : () async {
                                Navigator.pop(c);
                                await _toggleUserStatusWithPreview(chosen);
                              },
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              GlassSelectField(
                title: isSelf ? '账号角色（当前登录管理员不可自改角色）' : '账号角色（仅6类真实身份）',
                value: pickedRole,
                expanded: true,
                showLabelCaption: true,
                choices: const {
                  'student': '学生',
                  'teacher': '教师',
                  'dept_admin': '院系管理员',
                  'maintainer': '维修专员',
                  'observer': '只读观察员',
                  'admin': '系统管理员',
                },
                onChanged: isSelf
                    ? (_) {}
                    : (v) => setModalState(() => pickedRole = v),
              ),
              if (pickedRole == 'student') ...[
                const SizedBox(height: 10),
                if (classOpts.isEmpty)
                  label('暂无在用班级，请先前往班级管理创建班级', size: 13.5, color: pal.busyColor)
                else ...[
                  GlassSelectField(
                    title: '学生所属班级',
                    value: pickedClassId,
                    choices: classOpts,
                    expanded: true,
                    showLabelCaption: true,
                    onChanged: (v) => setModalState(() => pickedClassId = v),
                  ),
                  const SizedBox(height: 6),
                  label(
                    '派生所属院系（唯一事实来源自班级）：'
                    '${_classById.containsKey(pickedClassId.toLowerCase()) ? classDepartmentName(_classById[pickedClassId.toLowerCase()]!) : '未分配院系'}',
                    size: HigTokens.footnote,
                    color: pal.muted,
                  ),
                ],
              ] else if (pickedRole != 'admin') ...[
                const SizedBox(height: 10),
                label(
                  pickedRole == 'dept_admin'
                      ? '负责院系范围（必选具体院系，未指派前无任何院系数据范围）'
                      : '归属院系（可多选）',
                  size: 13.5,
                  weight: FontWeight.w600,
                ),
                const SizedBox(height: 6),
                if (assignableDepartments.isEmpty)
                  label('暂无可指派的在用院系，请先在院系建制中添加', size: 13, color: pal.warnColor)
                else
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final d in assignableDepartments)
                        FilterChip(
                          label: Text('${safeStr(d['name'])}（${safeStr(d['code'])}）'),
                          selected: pickedDeptIds.any(
                            (x) => x.toLowerCase() == safeStr(d['id']).toLowerCase(),
                          ),
                          onSelected: (sel) => setModalState(() {
                            final id = safeStr(d['id']);
                            pickedDeptIds.removeWhere(
                              (x) => x.toLowerCase() == id.toLowerCase(),
                            );
                            if (sel) pickedDeptIds.add(id);
                          }),
                        ),
                    ],
                  ),
              ],
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (!isSelf)
                    GlassButton(
                      compact: true,
                      icon: Icons.tune_rounded,
                      text: '细粒度权限',
                      onPressed: busy
                          ? null
                          : () {
                              Navigator.pop(c);
                              _editUserPermissionsModal(chosen);
                            },
                    ),
                  GlassButton(
                    compact: true,
                    icon: Icons.key_rounded,
                    text: '重置密码',
                    onPressed: busy
                        ? null
                        : () {
                            Navigator.pop(c);
                            _resetManagedUserPassword(chosen);
                          },
                  ),
                  if (!isSelf)
                    GlassButton(
                      compact: true,
                      icon: Icons.delete_outline_rounded,
                      text: '永久删除账号',
                      onPressed: busy
                          ? null
                          : () async {
                              Navigator.pop(c);
                              final ok = await confirmAction(
                                title: '确认永久删除用户',
                                body: '确定删除账号「$targetName（$targetReal）」吗？建议常规离校/离岗优先使用「停用账号」。',
                                confirmText: '确认删除',
                              );
                              if (ok &&
                                  await submit(ApiPaths.adminUserDelete, {
                                    'id': targetName,
                                  })) {
                                message('已删除用户 $targetName');
                              }
                            },
                    ),
                ],
              ),
              if (errMsg.isNotEmpty) ...[
                const SizedBox(height: 10),
                label(errMsg, size: 13.5, color: pal.busyColor),
              ],
            ],
          ),
          actions: [
            GlassButton(
              text: '返回列表',
              onPressed: busy
                  ? null
                  : () {
                      Navigator.pop(c);
                      manageRoles();
                    },
            ),
            GlassButton(
              primary: true,
              text: busy ? '保存中…' : '保存角色与归属',
              onPressed: busy || (pickedRole == 'student' && pickedClassId.isEmpty)
                  ? null
                  : () async {
                      setModalState(() {
                        busy = true;
                        errMsg = '';
                      });
                      final ok = await submit(ApiPaths.adminRole, {
                        'name': targetName,
                        'role': pickedRole,
                        if (pickedRole == 'student') 'classId': pickedClassId,
                        if (pickedRole != 'student')
                          'departmentIds': pickedDeptIds.toList(),
                      });
                      if (!c.mounted) return;
                      setModalState(() {
                        busy = false;
                        if (!ok) errMsg = lastSubmitError;
                      });
                      if (ok) {
                        Navigator.pop(c);
                        message('已更新「$targetName」的角色与院系/班级归属');
                      }
                    },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _toggleUserStatusWithPreview(RowData chosen) async {
    final targetName = safeStr(chosen['name']);
    final targetReal = safeStr(chosen['realName'], targetName);
    final curStatus = safeStr(chosen['status'], 'active');
    final nextStatus = curStatus == 'disabled' ? 'active' : 'disabled';

    if (nextStatus == 'active') {
      final ok = await confirmAction(
        title: '确认恢复启用账号',
        body: '确定恢复启用「$targetReal（$targetName）」吗？该账号原有角色（${roleLabel(safeStr(chosen['role']))}）、班级、院系与权限将原样恢复。',
        confirmText: '恢复启用',
      );
      if (ok &&
          await submit(ApiPaths.adminUserStatus, {
            'name': targetName,
            'status': 'active',
          })) {
        message('已恢复启用账号 $targetName');
      }
      return;
    }

    RowData preview = const {};
    try {
      preview = await api.send(ApiPaths.adminUserStatus, {
        'name': targetName,
        'status': 'disabled',
        'previewOnly': true,
      });
    } catch (e) {
      message(e.toString().replaceFirst('Exception: ', ''));
      return;
    }
    if (!mounted) return;

    final reasonCtrl = TextEditingController();
    bool busy = false;
    final headClasses = preview['headTeacherClasses'] is List
        ? [for (final x in (preview['headTeacherClasses'] as List)) safeStr(x)]
        : const <String>[];
    try {
      await showGlassModal<void>(
        builder: (ctx) => StatefulBuilder(
          builder: (c, setModalState) => GlassDialog(
            maxWidth: 480,
            title: '停用账号连带影响预览 · $targetReal',
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                label(
                  '停用后账号原角色（${roleLabel(safeStr(preview['role']))}）、所属班级、院系与自定义权限均保留不变，随时可一键恢复：',
                  size: 13.5,
                  color: pal.muted,
                ),
                const SizedBox(height: 10),
                label('• 未来待审/已生效预约将自动取消并释放候补：${safeInt(preview['futureBookings'])} 条', size: 13.5),
                label('• 排队中的候补记录将自动取消：${safeInt(preview['activeWaitlists'])} 条', size: 13.5),
                if (safeInt(preview['taughtCourses']) > 0)
                  label(
                    '• 名下关联授课课程将保留并标注「授课教师已停用」：${safeInt(preview['taughtCourses'])} 门',
                    size: 13.5,
                    color: pal.warnColor,
                  ),
                if (headClasses.isNotEmpty)
                  label(
                    '• 担任班主任的班级将保留关联并标红提醒交接：${headClasses.join('、')}',
                    size: 13.5,
                    color: pal.warnColor,
                  ),
                const SizedBox(height: 12),
                TextField(
                  controller: reasonCtrl,
                  maxLength: 200,
                  decoration: const InputDecoration(
                    labelText: '停用原因（如：毕业离校 / 学术休假 / 违规停用，选填）',
                    counterText: '',
                  ),
                ),
              ],
            ),
            actions: [
              GlassButton(
                text: '取消',
                onPressed: busy ? null : () => Navigator.pop(c),
              ),
              GlassButton(
                primary: true,
                text: busy ? '停用中…' : '确认停用',
                onPressed: busy
                    ? null
                    : () async {
                        setModalState(() => busy = true);
                        final ok = await submit(ApiPaths.adminUserStatus, {
                          'name': targetName,
                          'status': 'disabled',
                          'reason': reasonCtrl.text.trim(),
                        });
                        if (!c.mounted) return;
                        setModalState(() => busy = false);
                        if (ok) {
                          Navigator.pop(c);
                          message('已停用账号 $targetName（原有角色与归属已完整保留）');
                        }
                      },
              ),
            ],
          ),
        ),
      );
    } finally {
      disposeAfterModal([reasonCtrl]);
    }
  }

  Future<void> _resetManagedUserPassword(RowData chosen) async {
    final targetName = safeStr(chosen['name']);
    final ok = await confirmAction(
      title: '确认重置用户密码',
      body: '确定重置「$targetName（${safeStr(chosen['realName'])}）」的密码吗？',
      confirmText: '确认重置',
    );
    if (!ok) return;
    final res = await submitForResult(ApiPaths.adminUserResetPassword, {
      'name': targetName,
    });
    if (res == null) return;
    final tempPwd = safeStr(res['temporaryPassword'], safeStr(res['tempPassword']));
    if (!mounted) return;
    await showGlassModal<void>(
      barrierDismissible: false,
      builder: (dc) => GlassDialog(
        title: '密码已重置 · $targetName',
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            label(
              '请立即复制并线下安全转交给该用户。该临时密码仅在此展示一次，用户下次登录时将被强制要求修改密码。',
              size: 13.5,
              color: pal.muted,
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: pal.inputFill,
                borderRadius: BorderRadius.circular(HigTokens.rControl),
                border: Border.all(color: pal.glassBorder),
              ),
              child: SelectableText(
                tempPwd,
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  fontFamily: 'monospace',
                  color: pal.ink,
                ),
              ),
            ),
          ],
        ),
        actions: [
          GlassButton(
            icon: Icons.copy_rounded,
            text: '复制临时密码',
            onPressed: () => copyText(tempPwd, '已复制临时密码到剪贴板'),
          ),
          GlassButton(
            primary: true,
            text: '我已记录',
            onPressed: () => Navigator.pop(dc),
          ),
        ],
      ),
    );
  }

  Future<void> _editUserPermissionsModal(RowData user) async {
    const allPermLabels = <String, String>{
      'course:write': '排课与调课管理',
      'booking:approve': '教室预约审批',
      'repair:manage': '报修工单接单与完工',
      'announce:write': '校园公告发布与管理',
      'analytics:read': '统计报表',
      'audit:read': '系统与 AI 审计日志查看',
      'evac:run': '应急疏散沙盘推演',
    };
    final targetName = safeStr(user['name']);
    String pickedRole = const {
      'student',
      'teacher',
      'dept_admin',
      'maintainer',
      'observer',
      'admin',
    }.contains(safeStr(user['role']))
        ? safeStr(user['role'])
        : 'student';
    final tokens = safeStr(user['permissions'])
        .split(',')
        .map((e) => e.trim().toLowerCase())
        .where((e) => e.isNotEmpty)
        .toSet();
    final selected = tokens.where(allPermLabels.containsKey).toSet();
    // 后端只接受这几项权限标识，库里遗留的其他标识保存时会被移除，先在弹窗里说明
    final unknown = tokens.difference(allPermLabels.keys.toSet());
    final classOpts = {
      for (final cl in classes) safeStr(cl['id']): safeStr(cl['name']),
    };
    String classId = classOpts.containsKey(safeStr(user['classId']))
        ? safeStr(user['classId'])
        : (classOpts.isNotEmpty ? classOpts.keys.first : '');
    bool busy = false;

    await showGlassModal<void>(
      builder: (ctx) => StatefulBuilder(
        builder: (c, setModalState) => GlassDialog(
          maxWidth: 520,
          title: '权限配置 · $targetName',
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              GlassSelectField(
                title: '基础角色模板',
                value: pickedRole,
                expanded: true,
                showLabelCaption: true,
                choices: const {
                  'student': '学生',
                  'teacher': '教师',
                  'dept_admin': '院系管理员',
                  'maintainer': '维修专员',
                  'observer': '只读观察员',
                  'admin': '系统管理员',
                },
                onChanged: (v) => setModalState(() => pickedRole = v),
              ),
              if (pickedRole == 'student') ...[
                const SizedBox(height: 10),
                if (classOpts.isEmpty)
                  label('还没有班级，学生账号须先在班级管理中添加班级', size: 13.5, color: pal.busyColor)
                else
                  GlassSelectField(
                    title: '学生所属班级',
                    value: classId,
                    choices: classOpts,
                    expanded: true,
                    showLabelCaption: true,
                    onChanged: (v) => setModalState(() => classId = v),
                  ),
              ],
              if (unknown.isNotEmpty) ...[
                const SizedBox(height: 10),
                label(
                  '以下权限标识无法识别，保存后将移除：${unknown.join('、')}',
                  size: 13.5,
                  color: pal.warnColor,
                ),
              ],
              const SizedBox(height: 10),
              for (final entry in allPermLabels.entries)
                CheckboxListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  value: pickedRole == 'admin' || selected.contains(entry.key),
                  onChanged: pickedRole == 'admin'
                      ? null
                      : (v) => setModalState(() {
                            if (v == true) {
                              selected.add(entry.key);
                            } else {
                              selected.remove(entry.key);
                            }
                          }),
                  title: label(entry.value, size: 13.5),
                ),
            ],
          ),
          actions: [
            GlassButton(
              text: '取消',
              onPressed: () => Navigator.pop(c),
            ),
            GlassButton(
              primary: true,
              text: busy ? '保存中…' : '保存权限配置',
              onPressed: busy || (pickedRole == 'student' && classId.isEmpty)
                  ? null
                  : () async {
                      setModalState(() => busy = true);
                      final ok = await submit(ApiPaths.adminUserPermissions, {
                        'name': targetName,
                        'role': pickedRole,
                        'permissions': selected.join(','),
                        if (pickedRole == 'student') 'classId': classId,
                      });
                      if (!c.mounted) return;
                      setModalState(() => busy = false);
                      if (ok) {
                        Navigator.pop(c);
                        message('已更新「$targetName」的角色与细粒度权限');
                      }
                    },
            ),
          ],
        ),
      ),
    );
  }

  /// 年级统一存成不带「级」的写法，显示时再补，避免出现「2023级级」。
  static String normalizeGrade(String raw) =>
      raw.trim().replaceFirst(RegExp(r'级+$'), '').trim();

  String gradeText(String raw) {
    final g = normalizeGrade(raw);
    return g.isEmpty ? '' : '$g级';
  }

  Future<void> manageDepartments() async {
    final picked = await showGlassModal<({bool add, String id})>(
      builder: (c) => GlassDialog(
        title: '院系建制管理',
        maxWidth: 540,
        content: ValueListenableBuilder<int>(
          valueListenable: dataRevision,
          builder: (_, __, ___) {
            final depts = departments;
            final classCntByDept = <String, int>{};
            for (final cl in classes) {
              final did = safeStr(cl['departmentId']).toLowerCase();
              classCntByDept[did] = (classCntByDept[did] ?? 0) + 1;
            }
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                label(
                  '院系为全校班级、权限范围与排课/审核的唯一院系事实来源；院系编码创建后不可更改。',
                  size: HigTokens.footnote,
                  color: pal.muted,
                ),
                const SizedBox(height: 8),
                for (final d in depts) ...[
                  Builder(
                    builder: (_) {
                      final did = safeStr(d['id']);
                      final isSystem = d['isSystem'] == true;
                      final isActive = d['active'] == true;
                      final cCnt = classCntByDept[did.toLowerCase()] ?? 0;
                      return ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(
                          isSystem
                              ? Icons.help_outline_rounded
                              : (isActive
                                    ? Icons.account_tree_rounded
                                    : Icons.domain_disabled_rounded),
                          color: isSystem
                              ? (cCnt > 0 ? pal.warnColor : pal.muted)
                              : (isActive ? pal.accent : pal.muted),
                        ),
                        title: label(
                          '${safeStr(d['name'])}（${safeStr(d['code'])}）'
                          '${!isActive ? '  [已停用]' : ''}',
                          weight: FontWeight.w600,
                          color: isActive ? pal.ink : pal.muted,
                        ),
                        subtitle: label(
                          isSystem
                              ? '系统兜底院系（不可删除/停用/作为授权范围） · 待归属班级 $cCnt 个'
                              : '排序 ${safeInt(d['sortOrder'], 100)} · 下辖班级 $cCnt 个',
                          size: 13.5,
                          color: isSystem && cCnt > 0 ? pal.warnColor : pal.muted,
                        ),
                        trailing: isSystem
                            ? null
                            : Icon(Icons.edit_outlined, size: 18, color: pal.muted),
                        onTap: isSystem
                            ? null
                            : () => Navigator.pop(c, (add: false, id: did)),
                      );
                    },
                  ),
                ],
              ],
            );
          },
        ),
        actions: [
          GlassButton(
            icon: Icons.class_outlined,
            text: '班级管理',
            onPressed: () {
              Navigator.pop(c);
              manageClasses();
            },
          ),
          GlassButton(
            primary: true,
            icon: Icons.add_rounded,
            text: '新建院系',
            onPressed: () => Navigator.pop(c, (add: true, id: '')),
          ),
        ],
      ),
    );
    if (picked == null) return;
    if (picked.add) {
      final f = await form('新建院系建制', const [
        _Field('code', '院系编码（大写字母/数字/连字符，创建后不可改）', minLength: 2, maxLength: 32),
        _Field('name', '院系名称（如：机械工程学院）', minLength: 2, maxLength: 128),
        _Field('sortOrder', '排序号（1-9000）', initial: '60', maxLength: 4),
      ], action: '创建院系');
      if (f == null) return manageDepartments();
      final sort = int.tryParse(safeStr(f['sortOrder']).trim()) ?? 100;
      if (await submit(ApiPaths.adminDepartment, {
        'code': safeStr(f['code']).trim().toUpperCase(),
        'name': safeStr(f['name']).trim(),
        'sortOrder': sort,
        'active': true,
        'isEdit': false,
      })) {
        message('院系建制已创建');
      }
      return;
    }

    final cur = departmentById(picked.id);
    if (cur.isEmpty) {
      message('该院系已不存在');
      return manageDepartments();
    }
    final wasActive = cur['active'] == true;
    final f = await form('编辑院系 · ${safeStr(cur['code'])}', [
      _Field('code', '院系编码（不可修改）', initial: safeStr(cur['code']), readOnly: true),
      _Field('name', '院系名称', initial: safeStr(cur['name']), minLength: 2, maxLength: 128),
      _Field('sortOrder', '排序号（1-9000）', initial: '${safeInt(cur['sortOrder'], 100)}', maxLength: 4),
      _Field(
        'active',
        '院系状态',
        initial: wasActive ? '1' : '0',
        options: const {
          '1': '正常启用',
          '0': '停用（保留历史归属，禁止新指派）',
        },
      ),
    ]);
    if (f == null) return manageDepartments();
    final nextActive = f['active'] != '0';
    if (wasActive && !nextActive) {
      try {
        final prev = await api.send(ApiPaths.adminDepartment, {
          'id': safeStr(cur['id']),
          'previewOnly': true,
        });
        if (!mounted) return;
        final sure = await confirmAction(
          title: '确认停用院系「${safeStr(cur['name'])}」',
          body:
              '该院系当前关联班级 ${safeInt(prev['classCount'])} 个、学生 ${safeInt(prev['studentCount'])} 人、教职工 ${safeInt(prev['staffCount'])} 人。停用后不会级联删除数据，但不可再作为新建班级或新授权的目标院系。确定停用吗？',
          confirmText: '确认停用',
        );
        if (!sure) return;
      } catch (e) {
        message(e.toString().replaceFirst('Exception: ', ''));
        return;
      }
    }
    final sort = int.tryParse(safeStr(f['sortOrder']).trim()) ?? 100;
    if (await submit(ApiPaths.adminDepartment, {
      'id': safeStr(cur['id']),
      'name': safeStr(f['name']).trim(),
      'sortOrder': sort,
      'active': nextActive,
      'isEdit': true,
    })) {
      message('院系信息已更新（全校关联班级的派生院系名已自动同步）');
    }
  }

  Future<void> manageClasses() async {
    final action = await showGlassModal<({bool add, String id})>(
      builder: (c) => GlassDialog(
        title: '班级管理',
        maxWidth: 560,
        content: ValueListenableBuilder<int>(
          valueListenable: dataRevision,
          builder: (_, __, ___) {
            final unassignedCnt = classes.where(isClassDepartmentUnassigned).length;
            final missingHtCnt = classes
                .where((cl) => safeStr(cl['headTeacherId']).isEmpty || cl['headTeacherDisabled'] == true)
                .length;
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (unassignedCnt > 0 || missingHtCnt > 0)
                  Container(
                    margin: const EdgeInsets.only(bottom: 10),
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: pal.warnColor.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(HigTokens.rControl),
                      border: Border.all(color: pal.warnColor.withValues(alpha: 0.4)),
                    ),
                    child: label(
                      [
                        if (unassignedCnt > 0) '未归属院系班级 $unassignedCnt 个（请点击对应班级划分院系）',
                        if (missingHtCnt > 0) '待指派或待交接班主任班级 $missingHtCnt 个',
                      ].join('；'),
                      size: 13,
                      color: pal.warnColor,
                      weight: FontWeight.w600,
                    ),
                  ),
                if (classes.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 20),
                    child: label('还没有班级', color: pal.muted, align: TextAlign.center),
                  ),
                for (final k in classes) ...[
                  Builder(
                    builder: (_) {
                      final unassigned = isClassDepartmentUnassigned(k);
                      final htName = safeStr(k['headTeacherName']);
                      final htDisabled = k['headTeacherDisabled'] == true;
                      final htText = htName.isEmpty
                          ? '未指派班主任'
                          : (htDisabled ? '班主任:$htName[已停用·待交接]' : '班主任:$htName');
                      return ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(
                          Icons.class_outlined,
                          color: (unassigned || htDisabled) ? pal.warnColor : pal.accent,
                        ),
                        title: label(safeStr(k['name']), weight: FontWeight.w600),
                        subtitle: label(
                          [
                            safeStr(k['id']),
                            gradeText(safeStr(k['grade'])),
                            classDepartmentName(k),
                            htText,
                          ].where((e) => e.isNotEmpty).join(' · '),
                          size: 13.5,
                          color: (unassigned || htDisabled) ? pal.warnColor : pal.muted,
                        ),
                        trailing: Icon(Icons.edit_outlined, size: 18, color: pal.muted),
                        onTap: () => Navigator.pop(c, (add: false, id: safeStr(k['id']))),
                      );
                    },
                  ),
                ],
              ],
            );
          },
        ),
        actions: [
          GlassButton(
            icon: Icons.account_tree_outlined,
            text: '院系建制',
            onPressed: () {
              Navigator.pop(c);
              manageDepartments();
            },
          ),
          GlassButton(
            icon: Icons.domain_add_rounded,
            text: '批量导入',
            onPressed: () {
              Navigator.pop(c);
              openBatchClassRoomImportModal();
            },
          ),
          GlassButton(
            primary: true,
            icon: Icons.add_rounded,
            text: '添加班级',
            onPressed: () => Navigator.pop(c, (add: true, id: '')),
          ),
        ],
      ),
    );
    if (action == null) return;

    final deptOpts = {
      for (final d in assignableDepartments)
        safeStr(d['id']): '${safeStr(d['name'])}（${safeStr(d['code'])}）',
    };
    if (deptOpts.isEmpty) {
      message('请先在「院系建制管理」中至少创建一个启用中的院系');
      return;
    }
    final teacherOpts = {
      '': '暂不指派班主任',
      for (final t in rows('teachers'))
        safeStr(t['id']): safeStr(t['code']).isEmpty
            ? '${safeStr(t['name'])}（${safeStr(t['id'])}）'
            : '${safeStr(t['name'])}（${safeStr(t['code'])}）',
    };

    if (action.add) {
      final f = await form('添加班级', [
        const _Field('id', '班级编号', minLength: 2, maxLength: 32),
        const _Field('name', '班级名称', maxLength: 128),
        const _Field('grade', '年级（如 2024）', maxLength: 64),
        _Field(
          'departmentId',
          '所属院系（必选）',
          initial: deptOpts.keys.first,
          options: deptOpts,
        ),
        _Field(
          'headTeacherId',
          '班主任（可选，限在岗教师）',
          initial: '',
          options: teacherOpts,
          optional: true,
        ),
      ]);
      if (f != null) {
        final newId = safeStr(f['id']).trim();
        final dup = classes.any(
          (x) => safeStr(x['id']).toLowerCase() == newId.toLowerCase(),
        );
        if (dup) {
          message('班级编号「$newId」已存在，请更换编号或点击原班级进行编辑');
          return;
        }
        if (await submit(ApiPaths.adminClass, {
          'id': newId,
          'name': f['name'],
          'grade': normalizeGrade(f['grade'] ?? ''),
          'departmentId': f['departmentId'],
          'headTeacherId': safeStr(f['headTeacherId']).trim(),
          'isEdit': false,
        })) {
          message('班级已添加');
        }
      }
      return;
    }

    final k = _classById[action.id.toLowerCase()] ?? const {};
    if (k.isEmpty) {
      message('该班级已不存在');
      return;
    }
    final curDeptId = safeStr(k['departmentId']);
    final editDeptOpts = <String, String>{
      if (isClassDepartmentUnassigned(k)) 'unassigned': '未分配院系（待重新划分）',
      ...deptOpts,
    };
    if (curDeptId.isNotEmpty && !editDeptOpts.containsKey(curDeptId)) {
      editDeptOpts[curDeptId] = departmentName(curDeptId);
    }
    final curHtId = safeStr(k['headTeacherId']);
    final editTeacherOpts = <String, String>{
      ...teacherOpts,
      if (curHtId.isNotEmpty && !teacherOpts.containsKey(curHtId))
        curHtId: '${safeStr(k['headTeacherName'], curHtId)}（已停用·待交接）',
    };

    final f = await form('编辑班级 · ${safeStr(k['name'])}', [
      _Field('id', '班级编号', initial: safeStr(k['id']), readOnly: true),
      _Field('name', '班级名称', initial: safeStr(k['name']), maxLength: 128),
      _Field('grade', '年级', initial: normalizeGrade(safeStr(k['grade'])), maxLength: 64),
      _Field(
        'departmentId',
        '所属院系',
        initial: editDeptOpts.containsKey(curDeptId)
            ? curDeptId
            : editDeptOpts.keys.first,
        options: editDeptOpts,
      ),
      _Field(
        'headTeacherId',
        '班主任',
        initial: editTeacherOpts.containsKey(curHtId) ? curHtId : '',
        options: editTeacherOpts,
        optional: true,
      ),
      const _Field(
        'op',
        '操作类型',
        initial: 'save',
        options: {
          'save': '保存班级修改',
          'delete': '删除此班级',
        },
      ),
    ]);
    if (f == null) return;
    if (!_classById.containsKey(action.id.toLowerCase())) {
      message('该班级已被删除');
      return;
    }
    if (f['op'] == 'delete') {
      final ok = await confirmAction(
        title: '确认删除班级',
        body: '确定要删除「${safeStr(k['name'])}（${safeStr(k['id'])}）」吗？',
        confirmText: '确认删除',
      );
      if (ok && await submit(ApiPaths.adminClassDelete, {'id': safeStr(k['id'])})) {
        message('班级已删除');
      }
      return;
    }

    final nextDeptId = safeStr(f['departmentId']).trim();
    final nextHtId = safeStr(f['headTeacherId']).trim();
    if (nextDeptId.toLowerCase() != curDeptId.toLowerCase() &&
        nextDeptId.toLowerCase() != 'unassigned') {
      try {
        final prev = await api.send(ApiPaths.adminClass, {
          'id': safeStr(k['id']),
          'name': f['name'],
          'grade': normalizeGrade(f['grade'] ?? ''),
          'departmentId': nextDeptId,
          'headTeacherId': nextHtId,
          'isEdit': true,
          'previewOnly': true,
        });
        if (!mounted) return;
        final sure = await confirmAction(
          title: '确认重新划分班级院系',
          body:
              '即将把「${safeStr(k['name'])}」从「${safeStr(prev['oldDepartmentName'])}」划入「${safeStr(prev['newDepartmentName'])}」：\n'
              '• 本班学生 ${safeInt(prev['studentCount'])} 人的派生院系将同事务自动切换\n'
              '• 关联课程 ${safeInt(prev['courseCount'])} 门、待审预约 ${safeInt(prev['pendingBookingCount'])} 条、本班公告 ${safeInt(prev['targetedAnnouncementCount'])} 条\n'
              '确认执行院系重新划分吗？',
          confirmText: '确认划分',
        );
        if (!sure) return;
      } catch (e) {
        message(e.toString().replaceFirst('Exception: ', ''));
        return;
      }
    }

    if (await submit(ApiPaths.adminClass, {
      'id': safeStr(k['id']),
      'name': f['name'],
      'grade': normalizeGrade(f['grade'] ?? ''),
      'departmentId': nextDeptId,
      'headTeacherId': nextHtId,
      'isEdit': true,
    })) {
      message('班级归属与班主任信息已更新');
    }
  }

  /// D2 / §8.5: 班主任「我的班级」弹窗（查阅学生名册与手机号自动走服务端审计，支持一键向本班发公告）。
  Future<void> openHeadTeacherClassesModal() async {
    bool loading = true;
    String errMsg = '';
    List<RowData> myClasses = const [];
    bool booted = false;

    await showGlassModal<void>(
      builder: (ctx) => StatefulBuilder(
        builder: (c, setModalState) {
          if (!booted) {
            booted = true;
            api.getJson(ApiPaths.teacherMyClasses).then((res) {
              if (!c.mounted) return;
              final raw = res['classes'];
              setModalState(() {
                myClasses = raw is List
                    ? [
                        for (final item in raw)
                          if (item is Map) Map<String, dynamic>.from(item),
                      ]
                    : const [];
                loading = false;
              });
            }).catchError((Object e) {
              if (!c.mounted) return;
              setModalState(() {
                errMsg = e.toString().replaceFirst('Exception: ', '');
                loading = false;
              });
            });
          }

          return GlassDialog(
            maxWidth: 580,
            title: '我的班级（班主任职责）',
            content: loading
                ? const Padding(
                    padding: EdgeInsets.all(24),
                    child: Center(
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  )
                : errMsg.isNotEmpty
                ? label(errMsg, color: pal.busyColor)
                : myClasses.isEmpty
                ? const GlassEmptyState(
                    icon: Icons.groups_outlined,
                    title: '当前未担任任何班级的班主任',
                    subtitle: '班主任任命由管理员在班级管理中指派，与课程表任课关系独立',
                  )
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      label(
                        '提示：仅班主任本人可查阅所负责班级的学生联系方式（查阅操作已记入安全审计）；解除任命后权限即时回收。',
                        size: HigTokens.footnote,
                        color: pal.muted,
                      ),
                      const SizedBox(height: 10),
                      for (final cls in myClasses) ...[
                        Container(
                          margin: const EdgeInsets.only(bottom: 12),
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: pal.cardFill,
                            borderRadius: BorderRadius.circular(HigTokens.rCard),
                            border: Border.all(color: pal.glassBorder),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        label(
                                          '${safeStr(cls['name'])}（${safeStr(cls['id'])}）',
                                          size: HigTokens.headline,
                                          weight: FontWeight.w700,
                                        ),
                                        label(
                                          '${safeStr(cls['departmentName'])} · ${gradeText(safeStr(cls['grade']))} · 学生 ${safeInt(cls['studentCount'])} 人 · 排课 ${safeInt(cls['courseCount'])} 门 · 待审预约 ${safeInt(cls['pendingBookings'])} 条',
                                          size: HigTokens.footnote,
                                          color: pal.muted,
                                        ),
                                      ],
                                    ),
                                  ),
                                  GlassButton(
                                    compact: true,
                                    primary: true,
                                    icon: Icons.campaign_rounded,
                                    text: '发本班公告',
                                    onPressed: () {
                                      final cid = safeStr(cls['id']);
                                      Navigator.pop(c);
                                      _openAnnouncementEditor(presetClassId: cid);
                                    },
                                  ),
                                ],
                              ),
                              const SizedBox(height: 10),
                              if (cls['students'] is List &&
                                  (cls['students'] as List).isNotEmpty)
                                for (final rawStu in (cls['students'] as List))
                                  if (rawStu is Map)
                                    Padding(
                                      padding: const EdgeInsets.symmetric(vertical: 4),
                                      child: Row(
                                        children: [
                                          Expanded(
                                            child: label(
                                              '${safeStr(rawStu['realName'], safeStr(rawStu['name']))}'
                                              '（学号：${safeStr(rawStu['code'], '--')}）'
                                              '${safeStr(rawStu['status']) == 'disabled' ? ' [已停用]' : ''}',
                                              size: 13.5,
                                              weight: FontWeight.w600,
                                            ),
                                          ),
                                          if (safeStr(rawStu['phone']).isNotEmpty)
                                            InkWell(
                                              borderRadius: BorderRadius.circular(8),
                                              onTap: () => copyText(
                                                safeStr(rawStu['phone']),
                                                '已复制 ${safeStr(rawStu['realName'])} 的手机号',
                                              ),
                                              child: Padding(
                                                padding: const EdgeInsets.symmetric(
                                                  horizontal: 6,
                                                  vertical: 2,
                                                ),
                                                child: label(
                                                  safeStr(rawStu['phone']),
                                                  size: 13,
                                                  color: pal.accent,
                                                  tabularFigures: true,
                                                ),
                                              ),
                                            )
                                          else
                                            label('未填手机', size: 13, color: pal.muted),
                                        ],
                                      ),
                                    )
                              else
                                label('本班暂无在册学生', size: 13, color: pal.muted),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
            actions: [
              GlassButton(
                primary: true,
                text: '关闭',
                onPressed: () => Navigator.pop(c),
              ),
            ],
          );
        },
      ),
    );
  }


  Widget timetablePage() {
    if (!signed) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ntpStandardClockBanner(),
          section(
            '我的课表',
            GlassEmptyState(
              icon: Icons.calendar_month_rounded,
              title: '登录后查看我的课表',
              actionText: '登录 / 学生注册',
              actionIcon: Icons.login_rounded,
              onAction: account,
            ),
          ),
        ],
      );
    }

    // Admin Full-School Timetable Switcher (by Class / by Teacher / by Room + Batch Import & Distribution)
    // 管理员与有 course:write 的管理类账号看全校课表；教师、学生即使被授予也保留本人课表
    if (admin ||
        (canWriteCourses && currentRole != 'teacher' && currentRole != 'student')) {
      final classMap = {
        for (final c in classes) safeStr(c['id']): safeStr(c['name']),
      };
      final teacherMap = {
        for (final t in rows('teachers'))
          safeStr(t['id']): safeStr(t['code']).isEmpty
              ? safeStr(t['name'])
              : '${safeStr(t['name'])}（${safeStr(t['code'])}）',
      };
      final teachingRooms = rooms.where(isTeachingRoom).toList();
      final roomMap = {
        for (final r in (teachingRooms.isNotEmpty ? teachingRooms : rooms))
          safeStr(r['id']): roomName(safeStr(r['id'])),
      };

      // Pure derived selection with auto-healing when deleted (never mutate state during build, F-37)
      final effClassId = classMap.containsKey(adminSelectedClassId)
          ? adminSelectedClassId
          : (classMap.isNotEmpty ? classMap.keys.first : '');
      final effTeacherId = teacherMap.containsKey(adminSelectedTeacherId)
          ? adminSelectedTeacherId
          : (teacherMap.isNotEmpty ? teacherMap.keys.first : '');
      final effRoomId = roomMap.containsKey(adminSelectedRoomId)
          ? adminSelectedRoomId
          : (roomMap.isNotEmpty ? roomMap.keys.first : '');

      final mode = adminTimetableMode;
      final filtered = rows('courses').where((c) {
        if (mode == 'class') {
          return safeStr(c['classId']).toLowerCase() ==
              effClassId.toLowerCase();
        }
        if (mode == 'teacher') {
          return safeStr(c['teacherId']).toLowerCase() ==
              effTeacherId.toLowerCase();
        }
        return safeStr(c['room']) == effRoomId;
      }).toList();

      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          buildWeeklyTimetableSection(
            title: '全校课表',
            allMatchedCourses: filtered,
            showClass: mode != 'class',
            showTeacher: mode != 'teacher',
            headerControls: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                GlassSegmentedControl<String>(
                  value: mode,
                  segments: const [
                    ('class', '按班级查看', Icons.groups_rounded),
                    ('teacher', '按教师查看', Icons.person_rounded),
                    ('room', '按教室查看', Icons.meeting_room_rounded),
                  ],
                  onChanged: (m) => updateView(() => adminTimetableMode = m),
                ),
                const SizedBox(height: 10),
                if (mode == 'class' && classMap.isNotEmpty)
                  GlassSelectField(
                    title: '选择班级',
                    value: effClassId,
                    choices: classMap,
                    expanded: true,
                    showLabelCaption: true,
                    onChanged: (v) =>
                        updateView(() => adminSelectedClassId = v),
                  )
                else if (mode == 'teacher' && teacherMap.isNotEmpty)
                  GlassSelectField(
                    title: '选择任课教师',
                    value: effTeacherId,
                    choices: teacherMap,
                    expanded: true,
                    showLabelCaption: true,
                    onChanged: (v) =>
                        updateView(() => adminSelectedTeacherId = v),
                  )
                else if (mode == 'room' && roomMap.isNotEmpty)
                  Row(
                    children: [
                      Expanded(
                        child: GlassSelectField(
                          title: '选择教室',
                          value: effRoomId,
                          choices: roomMap,
                          expanded: true,
                          showLabelCaption: true,
                          onChanged: (v) =>
                              updateView(() => adminSelectedRoomId = v),
                        ),
                      ),
                      const SizedBox(width: 8),
                      GlassButton(
                        compact: true,
                        icon: Icons.add_rounded,
                        text: '在此教室排课',
                        onPressed: () {
                          final rm = _roomById[effRoomId];
                          if (rm != null) editCourse(rm);
                        },
                      ),
                    ],
                  ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              GlassButton(
                compact: true,
                icon: Icons.event_available_rounded,
                text: '导出日历',
                onPressed: () => exportTimetableIcs(
                  query: {
                    if (mode == 'class' && effClassId.isNotEmpty)
                      'classId': effClassId,
                    if (mode == 'teacher' && effTeacherId.isNotEmpty)
                      'teacherId': effTeacherId,
                    if (mode == 'room' && effRoomId.isNotEmpty)
                      'roomId': effRoomId,
                  },
                  fileName: 'campus-timetable-$mode.ics',
                ),
              ),
              GlassButton(
                compact: true,
                icon: Icons.fact_check_outlined,
                text: '排课冲突',
                onPressed: openConflictAssistantModal,
              ),
              if (admin) ...[
                GlassButton(
                  compact: true,
                  primary: true,
                  icon: Icons.upload_file_rounded,
                  text: '批量导入课表',
                  onPressed: openBatchCourseImportModal,
                ),
                GlassButton(
                  compact: true,
                  icon: Icons.space_dashboard_rounded,
                  text: '工作台',
                  onPressed: () => go(7),
                ),
              ],
            ],
          ),
          const SizedBox(height: 14),
          ntpStandardClockBanner(showAdminActions: admin),
        ],
      );
    }

    final isTeacher = currentRole == 'teacher';
    final userAccount = safeStr(data?['user']);
    final realName = safeStr(data?['realName']);
    final classId = safeStr(data?['classId']);

    final mine = rows('courses').where((c) {
      if (isTeacher) {
        final tid = safeStr(c['teacherId']);
        return tid.isNotEmpty &&
            tid.toLowerCase() == userAccount.toLowerCase();
      }
      return classId.isNotEmpty &&
          safeStr(c['classId']).toLowerCase() == classId.toLowerCase();
    }).toList();

    final title = isTeacher
        ? '授课周课表 · ${realName.isNotEmpty ? realName : userAccount}'
        : '班级周课表 · ${className(classId)}';
    final myCls = !isTeacher && classId.isNotEmpty
        ? _classById[classId.toLowerCase()]
        : null;
    final htClasses = isTeacher ? myHeadTeacherClasses : const <RowData>[];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (isTeacher && htClasses.isNotEmpty)
          Container(
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
            decoration: BoxDecoration(
              color: pal.cardFill,
              borderRadius: BorderRadius.circular(HigTokens.rCard),
              border: Border.all(color: pal.glassBorder),
            ),
            child: Wrap(
              spacing: 12,
              runSpacing: 8,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    label(
                      '班主任负责班级：${htClasses.map((cl) => safeStr(cl['name'])).join('、')}',
                      size: HigTokens.subhead,
                      weight: FontWeight.w700,
                    ),
                    label(
                      '可查阅本班学生名册与联系方式，并直接向本班发布公告（与授课课表独立）',
                      size: HigTokens.footnote,
                      color: pal.muted,
                    ),
                  ],
                ),
                GlassButton(
                  compact: true,
                  primary: true,
                  icon: Icons.groups_rounded,
                  text: '我的班级（${htClasses.length}）',
                  onPressed: openHeadTeacherClassesModal,
                ),
              ],
            ),
          )
        else if (myCls != null)
          Container(
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: pal.cardFill,
              borderRadius: BorderRadius.circular(HigTokens.rCard),
              border: Border.all(color: pal.glassBorder),
            ),
            child: label(
              [
                '所属院系：${classDepartmentName(myCls)}',
                if (safeStr(myCls['grade']).isNotEmpty)
                  '年级：${gradeText(safeStr(myCls['grade']))}',
                safeStr(myCls['headTeacherName']).isNotEmpty
                    ? '班主任：${safeStr(myCls['headTeacherName'])}'
                          '${safeStr(myCls['headTeacherPhone']).isNotEmpty ? '（${safeStr(myCls['headTeacherPhone'])}）' : ''}'
                    : '班主任：暂未指派',
              ].join('  ·  '),
              size: HigTokens.subhead,
              color: pal.ink,
            ),
          ),
        buildWeeklyTimetableSection(
          title: title,
          allMatchedCourses: mine,
          showClass: isTeacher,
          showTeacher: !isTeacher,
        ),
        const SizedBox(height: 14),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            GlassButton(
              compact: true,
              icon: Icons.event_available_rounded,
              text: '导出日历',
              onPressed: () => exportTimetableIcs(
                fileName: 'campus-my-timetable.ics',
              ),
            ),
            if (isTeacher)
              GlassButton(
                compact: true,
                icon: Icons.groups_outlined,
                text: '我的班级',
                onPressed: openHeadTeacherClassesModal,
              ),
          ],
        ),
        const SizedBox(height: 14),
        ntpStandardClockBanner(),
      ],
    );
  }

  Future<void> exportTimetableIcs({
    Map<String, String>? query,
    String fileName = 'campus-timetable.ics',
  }) async {
    try {
      final ics = await api.getText(ApiPaths.timetableIcs, query);
      if (!ics.trimLeft().startsWith('BEGIN:VCALENDAR')) {
        message('导出失败：服务器返回的不是有效的 .ics 日历内容');
        return;
      }
      final saved = await downloadTextFile(
        fileName,
        ics,
        mimeType: 'text/calendar;charset=utf-8',
      );
      if (saved != null && saved.isNotEmpty) {
        message('已开始下载 $saved');
      } else {
        await Clipboard.setData(ClipboardData(text: ics));
        message('当前终端不支持直接保存文件，已将 .ics 日历内容复制到剪贴板；请在电脑上保存为 .ics 文件后导入日历');
      }
    } on ApiException catch (e) {
      message(e.message);
    } catch (_) {
      message('导出课表日历失败，请检查网络连接');
    }
  }

  Widget announcementsPage() {
    final me = safeStr(data?['user']).toLowerCase();
    return section(
      pageTitle(5),
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (rows('announcements').isEmpty)
            GlassEmptyState(
              icon: Icons.campaign_outlined,
              title: '暂无校园公告',
              actionText: canWriteAnnouncements ? '发布首条公告' : null,
              actionIcon: Icons.add_rounded,
              onAction: canWriteAnnouncements ? postAnnouncement : null,
            ),
          for (final a in rows('announcements'))
            Builder(
              builder: (_) {
                final isPinned = safeInt(a['pinned']) == 1;
                final authorId = safeStr(a['authorId']).toLowerCase();
                final targetScope = safeStr(a['targetScope'], 'all');
                final targetValue = safeStr(a['targetValue']);
                final publishAt = safeStr(a['publishAt']);
                final expiresAt = safeStr(a['expiresAt']);
                final schedStatus = safeStr(a['scheduleStatus'], '已发布');
                final scopeText = targetScope == 'grade'
                    ? '仅 ${gradeText(targetValue)}'
                    : (targetScope == 'class'
                        ? '仅 ${className(targetValue)}'
                        : '');
                final canEdit =
                    admin ||
                    (canWriteAnnouncements &&
                        me.isNotEmpty &&
                        authorId.isNotEmpty &&
                        authorId == me);
                final focused =
                    _focusAnnouncementId != null &&
                    safeStr(a['id']) == _focusAnnouncementId;
                return AnimatedContainer(
                  key: focused ? _focusAnnouncementKey : null,
                  duration: const Duration(milliseconds: 250),
                  margin: const EdgeInsets.only(bottom: 10),
                  padding: const EdgeInsets.all(15),
                  decoration: BoxDecoration(
                    color: focused
                        ? pal.accentSoft
                        : (isPinned ? pal.cardFill : pal.inputFill),
                    borderRadius: BorderRadius.circular(HigTokens.rCard),
                    border: Border.all(
                      color: focused
                          ? pal.accent
                          : (isPinned
                                ? pal.accent.withValues(alpha: 0.38)
                                : pal.glassBorder),
                      width: focused ? 1.5 : 1,
                    ),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        width: 38,
                        height: 38,
                        decoration: BoxDecoration(
                          color: pal.accentSoft,
                          borderRadius: BorderRadius.circular(11),
                        ),
                        alignment: Alignment.center,
                        child: Icon(
                          isPinned
                              ? Icons.push_pin_rounded
                              : Icons.campaign_rounded,
                          color: pal.accent,
                          size: 20,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Wrap(
                              spacing: 6,
                              runSpacing: 4,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                if (isPinned)
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 7,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: pal.busyColor.withValues(
                                        alpha: 0.14,
                                      ),
                                      borderRadius: BorderRadius.circular(7),
                                    ),
                                    child: Text(
                                      '置顶',
                                      style: TextStyle(
                                        fontSize: HigTokens.footnote,
                                        fontWeight: FontWeight.w700,
                                        color: pal.busyColor,
                                      ),
                                    ),
                                  ),
                                if (scopeText.isNotEmpty)
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 7,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: pal.accentSoft,
                                      borderRadius: BorderRadius.circular(7),
                                    ),
                                    child: Text(
                                      scopeText,
                                      style: TextStyle(
                                        fontSize: HigTokens.footnote,
                                        fontWeight: FontWeight.w600,
                                        color: pal.ink,
                                      ),
                                    ),
                                  ),
                                if (schedStatus != '已发布')
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 7,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: pal.warnColor.withValues(alpha: 0.14),
                                      borderRadius: BorderRadius.circular(7),
                                    ),
                                    child: Text(
                                      schedStatus,
                                      style: TextStyle(
                                        fontSize: HigTokens.footnote,
                                        fontWeight: FontWeight.w700,
                                        color: pal.warnColor,
                                      ),
                                    ),
                                  ),
                                label(
                                  safeStr(a['title']),
                                  size: HigTokens.headline,
                                  weight: FontWeight.w700,
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            label(safeStr(a['body']), size: 14.5),
                            if (publishAt.isNotEmpty || expiresAt.isNotEmpty) ...[
                              const SizedBox(height: 6),
                              label(
                                '${publishAt.isNotEmpty ? '定时发布：$publishAt' : ''}'
                                '${publishAt.isNotEmpty && expiresAt.isNotEmpty ? ' · ' : ''}'
                                '${expiresAt.isNotEmpty ? '自动下架：$expiresAt' : ''}',
                                size: HigTokens.footnote,
                                color: pal.muted,
                                tabularFigures: true,
                              ),
                            ],
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 8,
                              runSpacing: 6,
                              alignment: WrapAlignment.spaceBetween,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                label(
                                  '${safeStr(a['author'])} · ${formatTimestamp(a['created'])}',
                                  size: 13,
                                  color: pal.muted,
                                  tabularFigures: true,
                                ),
                                if (canEdit)
                                  Wrap(
                                    spacing: 6,
                                    children: [
                                      GlassButton(
                                        compact: true,
                                        text: isPinned ? '取消置顶' : '置顶',
                                        onPressed: () =>
                                            submit(ApiPaths.announceUpdate, {
                                              'id': a['id'],
                                              'pinned': isPinned ? 0 : 1,
                                            }),
                                      ),
                                      GlassButton(
                                        compact: true,
                                        text: '编辑',
                                        onPressed: () => editAnnouncement(a),
                                      ),
                                      GlassButton(
                                        compact: true,
                                        text: '删除',
                                        onPressed: () async {
                                          if (await confirmAction(
                                            title: '确认删除公告',
                                            body:
                                                '确定要删除公告《${safeStr(a['title'])}》吗？',
                                            confirmText: '删除',
                                          )) {
                                            await submit(ApiPaths.announceDelete, {
                                              'id': a['id'],
                                            });
                                          }
                                        },
                                      ),
                                    ],
                                  ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
        ],
      ),
      action: canWriteAnnouncements
          ? GlassButton(
              primary: true,
              compact: true,
              icon: Icons.add_rounded,
              text: '发布公告',
              onPressed: postAnnouncement,
            )
          : null,
    );
  }

  Future<void> _openAnnouncementEditor({
    RowData? existing,
    String presetClassId = '',
  }) async {
    final isEdit = existing != null;
    final titleCtrl = TextEditingController(text: safeStr(existing?['title']));
    final bodyCtrl = TextEditingController(text: safeStr(existing?['body']));
    final gradeCtrl = TextEditingController(
      text: safeStr(existing?['targetScope']) == 'grade'
          ? safeStr(existing?['targetValue'])
          : '',
    );
    // 后端存的是带时区的 ISO 时间，编辑时按校园时间显示成输入框要求的格式
    final pubCtrl = TextEditingController(
      text: formatTimestamp(existing?['publishAt']),
    );
    final expCtrl = TextEditingController(
      text: formatTimestamp(existing?['expiresAt']),
    );
    final ops = data?['opsConfig'];
    final maxBodyChars = ops is Map
        ? safeInt(ops['announcementMaxChars'], 2000).clamp(1, 100000)
        : 2000;
    int pinned = safeInt(existing?['pinned']);
    final teacherOnly = currentRole == 'teacher';
    final me = safeStr(data?['user']).toLowerCase();
    // 授课关系与班主任关系并集：不排课的班主任同样可向本班发布公告（§8.5）
    final myClassIds = {
      for (final c in rows('courses'))
        if (safeStr(c['teacherId']).toLowerCase() == me)
          safeStr(c['classId']).toLowerCase(),
      for (final cl in myHeadTeacherClasses)
        safeStr(cl['id']).toLowerCase(),
    };
    final initial = announcementEditorInitial(
      teacherOnly: teacherOnly,
      isEdit: isEdit,
      existingScope: presetClassId.isNotEmpty && !isEdit
          ? 'class'
          : safeStr(existing?['targetScope']),
      existingValue: presetClassId.isNotEmpty && !isEdit
          ? presetClassId
          : safeStr(existing?['targetValue']),
      classChoices: {
        for (final cl in classes)
          if (!teacherOnly ||
              myClassIds.contains(safeStr(cl['id']).toLowerCase()))
            safeStr(cl['id']): safeStr(cl['name']),
      },
      allClasses: {
        for (final cl in classes) safeStr(cl['id']): safeStr(cl['name']),
      },
    );
    String scope = presetClassId.isNotEmpty && !isEdit ? 'class' : initial.scope;
    final classMap = initial.classChoices;
    String selectedClassId = presetClassId.isNotEmpty &&
            !isEdit &&
            classMap.containsKey(presetClassId)
        ? presetClassId
        : initial.classId;
    String errMsg = '';
    bool busy = false;

    try {
      await showGlassModal(
        builder: (c) => StatefulBuilder(
          builder: (c, setModalState) => GlassDialog(
            maxWidth: 540,
            title: isEdit ? '编辑校园公告' : '发布校园公告',
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: titleCtrl,
                  maxLength: 300,
                  decoration: const InputDecoration(
                    labelText: '公告标题',
                    counterText: '',
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: bodyCtrl,
                  maxLength: maxBodyChars,
                  maxLines: 5,
                  minLines: 3,
                  decoration: const InputDecoration(labelText: '公告正文'),
                ),
                const SizedBox(height: 10),
                GlassSelectField(
                  title: '重要程度',
                  value: '$pinned',
                  choices: const {'0': '普通校园公告', '1': '重要置顶公告'},
                  expanded: true,
                  showLabelCaption: true,
                  onChanged: (v) =>
                      setModalState(() => pinned = int.tryParse(v) ?? 0),
                ),
                if (!teacherOnly) ...[
                const SizedBox(height: 10),
                GlassSelectField(
                  title: '投放范围',
                  value: scope,
                  choices: const {
                    'all': '全校师生',
                    'grade': '按年级定向投放',
                    'class': '按班级定向投放',
                  },
                  expanded: true,
                  showLabelCaption: true,
                  onChanged: (v) => setModalState(() => scope = v),
                ),
                ],
                if (scope == 'grade') ...[
                  const SizedBox(height: 10),
                  TextField(
                    controller: gradeCtrl,
                    maxLength: 16,
                    decoration: const InputDecoration(
                      labelText: '目标年级',
                      hintText: '输入年级数字',
                      counterText: '',
                    ),
                  ),
                ] else if (scope == 'class' && classMap.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  GlassSelectField(
                    title: '目标班级',
                    value: selectedClassId,
                    choices: classMap,
                    expanded: true,
                    showLabelCaption: true,
                    onChanged: (v) => setModalState(() => selectedClassId = v),
                  ),
                ],
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: pubCtrl,
                        decoration: const InputDecoration(
                          labelText: '定时发布',
                          hintText: 'YYYY-MM-DD HH:mm',
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: expCtrl,
                        decoration: const InputDecoration(
                          labelText: '自动下架',
                          hintText: 'YYYY-MM-DD HH:mm',
                        ),
                      ),
                    ),
                  ],
                ),
                if (errMsg.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  label(errMsg, size: 13.5, color: pal.busyColor),
                ],
              ],
            ),
            actions: [
              GlassButton(
                text: '取消',
                onPressed: busy ? null : () => Navigator.of(c).pop(),
              ),
              GlassButton(
                primary: true,
                text: busy ? '提交中…' : (isEdit ? '保存更新' : '发布公告'),
                onPressed: busy
                    ? null
                    : () async {
                        final t = titleCtrl.text.trim();
                        final b = bodyCtrl.text.trim();
                        if (t.isEmpty || b.isEmpty) {
                          setModalState(() => errMsg = '请填写公告标题与正文');
                          return;
                        }
                        final tv = scope == 'grade'
                            ? normalizeGrade(gradeCtrl.text)
                            : (scope == 'class' ? selectedClassId : '');
                        if (scope == 'class' && tv.isEmpty) {
                          setModalState(() => errMsg = '暂无可投放的授课班级');
                          return;
                        }
                        if (scope == 'grade' && tv.length < 2) {
                          setModalState(() => errMsg = '请填写目标年级（如 2023）');
                          return;
                        }
                        final timeRe = RegExp(r'^\d{4}-\d{2}-\d{2}[ T]\d{2}:\d{2}$');
                        DateTime? parseWall(String v) => timeRe.hasMatch(v)
                            ? DateTime.tryParse(v.replaceFirst(' ', 'T'))
                            : null;
                        final pubText = pubCtrl.text.trim();
                        final expText = expCtrl.text.trim();
                        final pubAt = pubText.isEmpty ? null : parseWall(pubText);
                        final expAt = expText.isEmpty ? null : parseWall(expText);
                        if ((pubText.isNotEmpty && pubAt == null) ||
                            (expText.isNotEmpty && expAt == null)) {
                          setModalState(() => errMsg = '时间请按 YYYY-MM-DD HH:mm 填写');
                          return;
                        }
                        if (pubAt != null && expAt != null && !expAt.isAfter(pubAt)) {
                          setModalState(() => errMsg = '自动下架时间须晚于定时发布时间');
                          return;
                        }
                        setModalState(() {
                          busy = true;
                          errMsg = '';
                        });
                        final payload = <String, dynamic>{
                          if (isEdit) 'id': existing['id'],
                          'title': t,
                          'body': b,
                          'pinned': pinned,
                          'targetScope': scope,
                          'targetValue': tv,
                          'publishAt': pubText,
                          'expiresAt': expText,
                        };
                        final ok = await submit(
                          isEdit ? ApiPaths.announceUpdate : ApiPaths.announce,
                          payload,
                        );
                        if (ok) {
                          if (c.mounted) Navigator.of(c).pop();
                          message(
                            isEdit
                                ? '公告已更新'
                                : (pubText.isNotEmpty
                                    ? '定时公告已创建'
                                    : '公告已发布并推送至目标通知中心'),
                          );
                        } else if (c.mounted) {
                          setModalState(() {
                            busy = false;
                            errMsg = lastSubmitError.isNotEmpty
                                ? lastSubmitError
                                : '提交失败，请稍后重试';
                          });
                        }
                      },
              ),
            ],
          ),
        ),
      );
    } finally {
      // 弹窗收起动画期间输入框仍在使用 controller，等动画结束再释放
      await Future<void>.delayed(const Duration(milliseconds: 400));
      titleCtrl.dispose();
      bodyCtrl.dispose();
      gradeCtrl.dispose();
      pubCtrl.dispose();
      expCtrl.dispose();
    }
  }

  Future<void> postAnnouncement() => _openAnnouncementEditor();

  Future<void> editAnnouncement(RowData a) =>
      _openAnnouncementEditor(existing: a);

  Future<bool> signedIn() async => signed || await account();

  /// 建筑用途选项：常用分类加上现有建筑里出现过的，保证旧数据也能原样保存。
  Map<String, String> buildingKindOptions([String current = '']) {
    final kinds = <String>[
      ..._Campus._preferredBuildingKinds,
      for (final b in buildings) safeStr(b['kind']),
      current.trim(),
    ];
    return {
      for (final k in kinds)
        if (k.isNotEmpty) k: k,
    };
  }

  /// 教室类型选项：可预约与教学类型、现有教室出现过的类型，再加上当前值。
  Map<String, String> roomKindOptions([String current = '']) {
    final kinds = <String>[
      ..._Campus.bookableRoomKinds,
      ..._Campus.teachingRoomKinds,
      for (final r in rooms) safeStr(r['kind']),
      current.trim(),
    ];
    return {
      for (final k in kinds)
        if (k.isNotEmpty) k: k,
    };
  }

  Future<void> createBuilding() async {
    final f = await form(
      '新增校园建筑',
      [
        const _Field('id', '建筑编码', minLength: 2, maxLength: 32),
        const _Field('name', '建筑名称', maxLength: 128),
        _Field(
          'kind',
          '用途分类',
          initial: '教学',
          options: buildingKindOptions(),
        ),
        const _Field(
          'floors',
          '楼层数',
          initial: '4',
          numeric: true,
          minValue: 1,
          maxValue: 99,
        ),
        const _Field(
          'x',
          '校园 X 坐标',
          initial: '0',
          optional: true,
          decimal: true,
          minValue: -600,
          maxValue: 600,
        ),
        const _Field(
          'z',
          '校园 Z 坐标',
          initial: '0',
          optional: true,
          decimal: true,
          minValue: -600,
          maxValue: 600,
        ),
      ],
      action: '创建建筑',
    );
    if (f != null) {
      double coord(String? v) {
        final d = double.tryParse((v ?? '').trim());
        return d != null && d.isFinite ? d : 0.0;
      }

      if (await submit(ApiPaths.adminBuilding, {
        'id': (f['id'] ?? '').trim(),
        'name': (f['name'] ?? '').trim(),
        'kind': (f['kind'] ?? '教学').trim(),
        'floors': int.tryParse(f['floors'] ?? '1') ?? 1,
        'x': coord(f['x']),
        'z': coord(f['z']),
        'isNew': true,
      })) {
        message('建筑已创建');
      }
    }
  }

  Future<void> editBuilding(RowData b) async {
    final bid = safeStr(b['id']);
    final live = _buildingById[bid];
    if (live == null) {
      message('该建筑已不存在');
      return;
    }
    final f = await form('编辑建筑资料', [
      _Field('name', '建筑名称', initial: safeStr(live['name']), maxLength: 128),
      _Field(
        'kind',
        '用途分类',
        initial: safeStr(live['kind']),
        options: buildingKindOptions(safeStr(live['kind'])),
      ),
      _Field(
        'floors',
        '楼层数',
        initial: '${safeInt(live['floors'], 1).clamp(1, 99)}',
        numeric: true,
        minValue: 1,
        maxValue: 99,
      ),
    ]);
    if (f != null) {
      final latest = _buildingById[bid];
      if (latest == null) {
        message('该建筑已被删除，未保存');
        return;
      }
      if (await submit(ApiPaths.adminBuilding, {
        ...latest,
        ...f,
        'floors': int.parse(f['floors']!),
      })) {
        message('建筑资料已更新');
      }
    }
  }

  Future<void> editRoom([RowData? r, Map<String, String>? draft]) async {
    String d(String key, String fallback) => draft?[key] ?? fallback;
    final f = await form(r == null ? '添加教室' : '编辑教室', [
      _Field(
        'building',
        '所属建筑',
        initial: d('building', safeStr(r?['building']).isNotEmpty
            ? safeStr(r?['building'])
            : (roomBuilding.isEmpty ? 'main' : roomBuilding)),
        options: {
          for (final b in buildings) safeStr(b['id']): safeStr(b['name']),
        },
      ),
      _Field('name', '教室编号', initial: d('name', safeStr(r?['name'])), maxLength: 64),
      _Field(
        'floor',
        '楼层',
        initial: d('floor', '${safeInt(r?['floor'], 1).clamp(1, 99)}'),
        numeric: true,
        minValue: 1,
        maxValue: 99,
      ),
      _Field(
        'capacity',
        '座位数',
        initial: d('capacity', '${safeInt(r?['capacity'], 40).clamp(1, 2000)}'),
        numeric: true,
        minValue: 1,
        maxValue: 2000,
      ),
      _Field(
        'kind',
        '教室类型',
        initial: d('kind', safeStr(r?['kind']).isNotEmpty
            ? safeStr(r?['kind'])
            : '多媒体教室'),
        options: roomKindOptions(safeStr(r?['kind'])),
      ),
      _Field(
        'equipment',
        '设备配置',
        initial: d('equipment', safeStr(r?['equipment']).isNotEmpty
            ? safeStr(r?['equipment'])
            : '白板'),
        maxLength: 300,
      ),
    ]);
    if (f != null) {
      final b = _buildingById[f['building'] ?? ''];
      final floor = int.parse(f['floor']!);
      if (b == null) {
        message('所选建筑已不存在');
        return;
      }
      if (floor > safeInt(b['floors'], 1)) {
        message('${safeStr(b['name'])}只有 ${safeInt(b['floors'], 1)} 层，楼层无效');
        return;
      }
      if (r != null && !_roomById.containsKey(safeStr(r['id']))) {
        message('该教室已被删除，未保存');
        return;
      }
      if (await submit(ApiPaths.adminRoom, {
        ...f,
        'id': safeStr(r?['id']),
        'floor': floor,
        'capacity': int.parse(f['capacity']!),
      })) {
        message(r == null ? '教室已添加' : '教室已更新');
      } else if (signed) {
        // 失败时带着刚填的内容重开，原因已由 submit 提示
        editRoom(r, f);
      }
    }
  }

  Map<String, String> get slots => {
    for (int m = 0; m <= 1440; m += 30) '$m': clock(m),
  };

  Future<void> editCourse(RowData r, [RowData? course]) async {
    final classOptions = {
      for (final c in classes) safeStr(c['id']): safeStr(c['name']),
    };
    if (classOptions.isEmpty) {
      message('请先在班级管理中添加至少一个班级');
      return;
    }
    final teacherOptions = {
      for (final t in rows('teachers'))
        safeStr(t['id']):
            '${safeStr(t['name'])}（${safeStr(t['id'])}${safeStr(t['code']).isNotEmpty ? ' · ${safeStr(t['code'])}' : ''}）',
    };
    if (teacherOptions.isEmpty) {
      message('请先在用户管理中创建至少一名教师账号');
      return;
    }
    final roomId = safeStr(r['id']);

    // 原课程引用的班级或教师已删除时保留原值并标出，不能悄悄换成列表第一项
    final existingClassId = safeStr(course?['classId']);
    final existingTeacherId = safeStr(course?['teacherId']);
    final classMissing =
        existingClassId.isNotEmpty && !classOptions.containsKey(existingClassId);
    final teacherMissing = existingTeacherId.isNotEmpty &&
        !teacherOptions.containsKey(existingTeacherId);
    final classChoices = {
      if (classMissing) existingClassId: '（已删除）$existingClassId',
      ...classOptions,
    };
    final teacherChoices = {
      if (teacherMissing)
        existingTeacherId:
            '（已删除）${safeStr(course?['teacher'], existingTeacherId)}',
      ...teacherOptions,
    };
    final origStart = safeInt(course?['start'], start).clamp(0, 1439);
    final origEnd = safeInt(course?['end'], end).clamp(1, 1440);
    Map<String, String> timeChoices(int orig, bool Function(int) keep) {
      final mins = {
        for (final k in slots.keys) int.parse(k),
        orig,
      }.where(keep).toList()
        ..sort();
      return {for (final m in mins) '$m': clock(m)};
    }

    var draft = <String, String>{
      'name': safeStr(course?['name']),
      'classId': course == null ? classOptions.keys.first : existingClassId,
      'teacherId': course == null ? teacherOptions.keys.first : existingTeacherId,
      'day': '${safeInt(course?['day'], date.weekday).clamp(1, 7)}',
      'start': '$origStart',
      'end': '$origEnd',
      'startWeek': '${safeInt(course?['startWeek'], 1).clamp(1, totalSemesterWeeks)}',
      'endWeek':
          '${safeInt(course?['endWeek'], math.min(18, totalSemesterWeeks)).clamp(1, totalSemesterWeeks)}',
      'weekType': '${safeInt(course?['weekType'], 0).clamp(0, 2)}',
    };

    while (true) {
      final f = await form(course == null ? '新增课程安排' : '编辑课程安排', [
        _Field('name', '课程名称', initial: draft['name']!, maxLength: 128),
        _Field('classId', '上课班级', initial: draft['classId']!, options: classChoices),
        _Field(
          'teacherId',
          '任课教师',
          initial: draft['teacherId']!,
          options: teacherChoices,
        ),
        _Field(
          'day',
          '星期',
          initial: draft['day']!,
          options: {for (int i = 1; i <= 7; i++) '$i': '星期${'一二三四五六日'[i - 1]}'},
        ),
        _Field(
          'start',
          '开始时间',
          initial: draft['start']!,
          options: timeChoices(origStart, (m) => m < 1440),
        ),
        _Field(
          'end',
          '结束时间',
          initial: draft['end']!,
          options: timeChoices(origEnd, (m) => m > 0),
        ),
        _Field(
          'startWeek',
          '起始教学周',
          initial: draft['startWeek']!,
          options: {
            for (int w = 1; w <= totalSemesterWeeks; w++) '$w': '第 $w 周起',
          },
        ),
        _Field(
          'endWeek',
          '结束教学周',
          initial: draft['endWeek']!,
          options: {
            for (int w = 1; w <= totalSemesterWeeks; w++) '$w': '至第 $w 周止',
          },
        ),
        _Field(
          'weekType',
          '单双周上课规则',
          initial: draft['weekType']!,
          options: const {
            '0': '每周上课',
            '1': '仅单周上课',
            '2': '仅双周上课',
          },
        ),
      ]);
      if (f == null) return;
      draft = {...draft, ...f};
      final st = int.parse(f['start']!);
      final en = int.parse(f['end']!);
      final sw = int.parse(f['startWeek']!);
      final ew = int.parse(f['endWeek']!);
      final String? problem;
      if (!_roomById.containsKey(roomId)) {
        message('该教室已被删除，未保存');
        return;
      } else if (course != null &&
          !rows('courses').any((x) => safeStr(x['id']) == safeStr(course['id']))) {
        message('该课程已被删除，未保存');
        return;
      } else if (!classOptions.containsKey(f['classId'])) {
        problem = '原上课班级已删除，请重新选择班级';
      } else if (!teacherOptions.containsKey(f['teacherId'])) {
        problem = '原任课教师已删除，请重新选择教师';
      } else if (en <= st) {
        problem = '结束时间须晚于开始时间';
      } else if (ew < sw) {
        problem = '结束教学周不能早于起始教学周';
      } else {
        problem = null;
      }
      if (problem != null) {
        message(problem);
        continue;
      }
      if (await submit(ApiPaths.adminCourse, {
        'id': safeStr(course?['id']),
        'room': roomId,
        'name': f['name'],
        'classId': f['classId'],
        'teacherId': f['teacherId'],
        'day': int.parse(f['day']!),
        'start': st,
        'end': en,
        'startWeek': sw,
        'endWeek': ew,
        'weekType': int.parse(f['weekType']!),
      })) {
        message('课程已保存');
        return;
      }
      // 失败时带着刚填的内容重开，原因已由 submit 提示
      if (!signed) return;
      draft = f;
    }
  }

  bool get isSelectedSlotInPast {
    final today = campusToday;
    final selDay = DateTime(date.year, date.month, date.day);
    if (selDay.isBefore(today)) return true;
    if (selDay.isAtSameMomentAs(today)) {
      final now = campusNow;
      return start < (now.hour * 60 + now.minute);
    }
    return false;
  }

  Future<void> _showRepeatBookingResultsModal(
    String title,
    String summary,
    List<RowData> results,
  ) async {
    await showGlassModal<void>(
      builder: (c) => GlassDialog(
        maxWidth: 500,
        title: title,
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            label(summary, size: HigTokens.body, weight: FontWeight.w700),
            const SizedBox(height: 10),
            for (final item in results)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      item['ok'] == true
                          ? Icons.check_circle_outline_rounded
                          : Icons.error_outline_rounded,
                      size: 17,
                      color: item['ok'] == true ? pal.freeColor : pal.busyColor,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: label(
                        '第 ${item['weekIndex'] ?? ''} 周 · ${safeStr(item['date'])}：${safeStr(item['message']).isNotEmpty ? safeStr(item['message']) : (item['ok'] == true ? '已提交待审核' : '提交失败')}',
                        size: 13.5,
                        color: item['ok'] == true ? pal.ink : pal.busyColor,
                        tabularFigures: true,
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
        actions: [
          GlassButton(
            primary: true,
            text: '知道了',
            onPressed: () => Navigator.pop(c),
          ),
        ],
      ),
    );
  }

  /// 表单停留期间时段可能已过去、教室可能被删或状态变化，提交前再核一遍；返回不能提交的原因。
  String? _recheckSlot(String roomId, DateTime d, int a, int e, String expectStatus) {
    final live = _roomById[roomId];
    if (live == null) return '该教室已不存在';
    if (!isBookableRoom(live)) return '该教室已不开放预约';
    final rule = bookingRuleBlock(live, d);
    if (rule != null) return rule;
    final today = campusToday;
    if (d.isBefore(today) ||
        (d.isAtSameMomentAs(today) && a < campusNow.hour * 60 + campusNow.minute)) {
      return '所选时段已开始或已过去，请重新选择';
    }
    final st = status(live, d, a, e);
    if (st != expectStatus) return '该时段当前状态为「$st」，请重新选择';
    return null;
  }

  Future<void> reserve(RowData r, {String initialPurpose = ''}) async {
    if (!isBookableRoom(r)) {
      message('只有教室、自习室、研讨室和图书馆可以预约');
      return;
    }
    if (!await signedIn()) return;
    if (mustChangePassword) {
      message('请先修改初始密码');
      changePassword(forced: true);
      return;
    }
    // Snapshot room/date/start/end at open time so midnight ticks cannot drift submitted dates (F-33)
    final snapRoomId = safeStr(r['id']);
    final snapDate = DateTime(date.year, date.month, date.day);
    final snapStart = start;
    final snapEnd = end;
    final today = campusToday;
    if (snapDate.isBefore(today) ||
        (snapDate.isAtSameMomentAs(today) &&
            snapStart < (campusNow.hour * 60 + campusNow.minute))) {
      message('不能预约今天已过去的时段，请调整预约日期或开始时间');
      return;
    }
    final ruleBlock = bookingRuleBlock(r, snapDate);
    if (ruleBlock != null) {
      message(ruleBlock);
      return;
    }
    String repeatEndStr(int weeks) =>
        day(snapDate.add(Duration(days: (weeks - 1) * 7)));

    final purposeInit = initialPurpose.isNotEmpty ? initialPurpose : _purposeDraft;
    _purposeDraft = '';
    final f = await form(
      '预约 ${roomName(snapRoomId)} · ${day(snapDate)} ${clock(snapStart)}-${clock(snapEnd)}',
      [
        _Field('purpose', '预约用途', initial: purposeInit, maxLength: 260, maxLines: 3),
        _Field(
          'repeatWeeks',
          '预约周期',
          initial: '1',
          options: {
            '1': '单次预约',
            '2': '周期预约：连续 2 周',
            '4': '周期预约：连续 4 周',
            '8': '周期预约：连续 8 周',
          },
        ),
        const _Field(
          'saveTemplate',
          '快捷模板',
          initial: '0',
          options: {
            '0': '仅提交本次申请',
            '1': '提交并保存为我的常用预约模板',
          },
        ),
      ],
      action: '提交申请',
    );
    if (f == null) return;
    final blocked = _recheckSlot(snapRoomId, snapDate, snapStart, snapEnd, '空闲');
    if (blocked != null) {
      _purposeDraft = f['purpose'] ?? '';
      message(blocked);
      return;
    }
    if (mustChangePassword) {
      message('请先修改初始密码');
      changePassword(forced: true);
      return;
    }
    if (_inFlightSubmits.contains(ApiPaths.book)) return;
    _inFlightSubmits.add(ApiPaths.book);
    final rep = int.tryParse(f['repeatWeeks'] ?? '1') ?? 1;
    String? retryPurpose;
    try {
      final res = await api.send(ApiPaths.book, {
        'room': snapRoomId,
        'date': day(snapDate),
        'start': snapStart,
        'end': snapEnd,
        'purpose': f['purpose'],
        'repeatWeeks': rep,
      });
      final synced = await refresh();
      final results = List<RowData>.from(
        (res['results'] as List? ?? const []).map(
          (e) => Map<String, dynamic>.from(e as Map),
        ),
      );
      final anyBooked = rep <= 1 ||
          results.isEmpty ||
          safeInt(res['succeeded'], results.length) > 0;
      // 至少有一周真正预约成功才存模板
      if (f['saveTemplate'] == '1' && anyBooked) {
        final pText = safeStr(f['purpose']).trim();
        final title = pText.characters.length > 10
            ? pText.characters.take(10).toString()
            : pText;
        var dropped = const <_BookingTemplate>[];
        updateView(() {
          dropped = persistBookingTemplates([
            _BookingTemplate(
              title: title,
              roomId: snapRoomId,
              start: snapStart,
              end: snapEnd,
              purpose: pText,
            ),
            ...bookingTemplates,
          ]);
        });
        if (dropped.isNotEmpty) {
          message('常用模板最多 ${_Campus.maxBookingTemplates} 个，已移除「${dropped.first.title}」');
        }
      }
      if (rep > 1 && results.isNotEmpty) {
        final okCnt = safeInt(res['succeeded'], results.length);
        final failCnt = safeInt(res['failed']);
        await _showRepeatBookingResultsModal(
          '周期预约逐周结果 · ${day(snapDate)} 至 ${repeatEndStr(rep)}',
          '共 $rep 周：成功 $okCnt 周，冲突/失败 $failCnt 周${synced ? '' : '（数据同步失败，请手动刷新）'}',
          results,
        );
      } else if (!synced) {
        message('预约申请已写入服务器，但刷新最新数据失败，请手动刷新');
      } else {
        message('预约申请已提交，审核结果将通过右上角通知中心推送');
      }
    } on ApiException catch (e) {
      final results = List<RowData>.from(
        (e.data['results'] as List? ?? const []).map(
          (x) => Map<String, dynamic>.from(x as Map),
        ),
      );
      if (rep > 1 && results.isNotEmpty) {
        await _showRepeatBookingResultsModal(
          '周期预约未通过 · ${day(snapDate)} 至 ${repeatEndStr(rep)}',
          e.message,
          results,
        );
      } else {
        message(e.message);
        retryPurpose = f['purpose'];
      }
    } catch (e) {
      message(e.toString().replaceFirst('Exception: ', ''));
      retryPurpose = f['purpose'];
    } finally {
      _inFlightSubmits.remove(ApiPaths.book);
    }
    // 被拒后带着刚填的用途重开；时段已不可约时 reserve 开头的检查会直接提示
    if (retryPurpose != null && signed) {
      reserve(r, initialPurpose: retryPurpose);
    }
  }

  Future<void> joinWaitlist(RowData r, {String initialPurpose = ''}) async {
    if (!isBookableRoom(r)) {
      message('只有教室、自习室、研讨室和图书馆可以预约');
      return;
    }
    if (!await signedIn()) return;
    if (mustChangePassword) {
      message('请先修改初始密码');
      changePassword(forced: true);
      return;
    }
    final snapRoomId = safeStr(r['id']);
    final snapDate = DateTime(date.year, date.month, date.day);
    final snapStart = start;
    final snapEnd = end;
    final today = campusToday;
    if (snapDate.isBefore(today) ||
        (snapDate.isAtSameMomentAs(today) &&
            snapStart < (campusNow.hour * 60 + campusNow.minute))) {
      message('不能候补今天已过去的时段');
      return;
    }
    final ruleBlock = bookingRuleBlock(r, snapDate);
    if (ruleBlock != null) {
      message(ruleBlock);
      return;
    }
    if (status(_roomById[snapRoomId] ?? r, snapDate, snapStart, snapEnd) != '已预约') {
      message('仅「已预约」时段开放候补；上课或维护时段不可候补');
      return;
    }
    final purposeInit = initialPurpose.isNotEmpty ? initialPurpose : _purposeDraft;
    _purposeDraft = '';
    final f = await form(
      '加入候补 · ${roomName(snapRoomId)} · ${day(snapDate)} ${clock(snapStart)}-${clock(snapEnd)}',
      [
        _Field(
          'purpose',
          '候补借用用途',
          initial: purposeInit,
          maxLength: 260,
        ),
      ],
      action: '加入候补队列',
    );
    if (f == null) return;
    final blocked = _recheckSlot(snapRoomId, snapDate, snapStart, snapEnd, '已预约');
    if (blocked != null) {
      _purposeDraft = f['purpose'] ?? '';
      message(blocked == '该时段当前状态为「空闲」，请重新选择'
          ? '该时段已空出，可以直接预约'
          : blocked);
      return;
    }
    if (await submit(ApiPaths.waitlist, {
          'room': snapRoomId,
          'date': day(snapDate),
          'start': snapStart,
          'end': snapEnd,
          'purpose': f['purpose'],
        })) {
      message('已加入候补队列，该时段空出后会自动递补并通知你');
    } else if (mounted && signed) {
      // 被拒后带着已填的用途重开，不用重打
      joinWaitlist(r, initialPurpose: f['purpose'] ?? '');
    }
  }

  Future<void> chooseDate() async {
    final today = campusToday;
    final lastDate = today.add(Duration(days: bookingAdvanceDays));
    final cur = DateTime(date.year, date.month, date.day);
    final initial = cur.isBefore(today)
        ? today
        : (cur.isAfter(lastDate) ? lastDate : cur);
    final d = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: today,
      lastDate: lastDate,
      builder: (c, child) => PointerInterceptor(
        intercepting: interceptScenePointers,
        child: child!,
      ),
    );
    if (d != null) {
      updateView(() {
        final duration = (end - start).clamp(30, 900);
        date = d;
        _userPickedSlot = true;
        if (DateTime(d.year, d.month, d.day).isAtSameMomentAs(today)) {
          // 今天已过 22:30 时没有可选的开始时间，顺延到次日 8:00
          final (slotDay, minSlot) = defaultBookingSlot(campusNow);
          if (!slotDay.isAtSameMomentAs(today)) {
            date = slotDay;
            start = minSlot;
          } else if (start < minSlot) {
            start = minSlot;
          }
        }
        start = start.clamp(0, 1410);
        end = (start + duration).clamp(start + 30, 1440);
      });
    }
  }

  Future<void> schedule(RowData r) async {
    final rid = safeStr(r['id']);
    bool week = false;
    await showGlassModal(
      builder: (c) => ValueListenableBuilder<int>(
        valueListenable: dataRevision,
        builder: (c, _, __) => StatefulBuilder(
          builder: (c, change) {
            final liveRoom = _roomById[rid];
            if (liveRoom == null) {
              return GlassDialog(
                title: roomName(rid),
                content: label('该教室已被删除', color: pal.muted),
                actions: [
                  GlassButton(text: '关闭', onPressed: () => Navigator.pop(c)),
                ],
              );
            }
            final RowData liveR = liveRoom;
            final days = List.generate(
              week ? 7 : 1,
              (i) => DateTime(date.year, date.month, date.day + i),
            );
            final curSt = status(liveR, date, start, end);
            final ruleOk = bookingRuleBlock(liveR, date) == null;
            final canBookNow =
                curSt == '空闲' && !isSelectedSlotInPast && isBookableRoom(liveR) && ruleOk;
            // Only allow waitlist when room is occupied by a cancellable booking (NOT class or maintenance, F-32)
            final canWaitlistNow =
                curSt == '已预约' && !isSelectedSlotInPast && isBookableRoom(liveR) && ruleOk;
            return GlassDialog(
              maxWidth: 530,
              title: roomName(rid),
              content: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  label(
                    '${safeInt(liveR['floor'])} 层 · ${safeInt(liveR['capacity'])} 座 · ${safeStr(liveR['kind'])} · ${safeStr(liveR['equipment'])}',
                    size: HigTokens.subhead,
                    color: pal.muted,
                  ),
                const SizedBox(height: 8),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: label('查看未来一周安排', size: HigTokens.body),
                  value: week,
                  onChanged: (v) => change(() => week = v),
                ),
                for (final d in days) ...[
                  Divider(color: pal.line),
                  Builder(
                    builder: (_) {
                      final wNum = weekOfDate(d);
                      final hol = holidayOn(d);
                      final wInfo = hol != null
                          ? '【${safeStr(hol['title'])}·停课】'
                          : (wNum >= 1 && wNum <= totalSemesterWeeks
                                ? '· 第 $wNum 周 · ${wNum.isOdd ? '单周' : '双周'}'
                                : '· 非教学周');
                      return label(
                        '${day(d)} $wInfo',
                        weight: FontWeight.w700,
                        color: hol != null ? pal.warnColor : pal.accent,
                        tabularFigures: true,
                      );
                    },
                  ),
                  for (final x in rows('courses').where(
                    (x) =>
                        x['room'] == liveR['id'] &&
                        safeInt(x['day']) == d.weekday,
                  ))
                    Builder(
                      builder: (_) {
                        final activeToday = isCourseActiveOnDate(x, d);
                        return ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: label(
                            '${safeStr(x['name'])} [${courseWeekBadge(x)}]${activeToday ? '' : ' · 本周轮空/停课'}',
                            weight: FontWeight.w600,
                            color: activeToday ? pal.ink : pal.muted,
                          ),
                          subtitle: label(
                            '${clock(safeInt(x['start']))} — ${clock(safeInt(x['end']))}'
                            ' · ${className(safeStr(x['classId']))}'
                            '${safeStr(x['teacher']).isNotEmpty ? ' · ${safeStr(x['teacher'])}' : ''}',
                            size: 13.5,
                            color: pal.muted,
                            tabularFigures: true,
                          ),
                          trailing: canWriteCourses
                              ? Wrap(
                                  spacing: 2,
                                  children: [
                                    IconButton(
                                      tooltip: '编辑课程',
                                      icon: Icon(
                                        Icons.edit_outlined,
                                        size: 19,
                                        color: pal.accent,
                                      ),
                                      onPressed: () {
                                        Navigator.pop(c);
                                        editCourse(liveR, x);
                                      },
                                    ),
                                    IconButton(
                                      tooltip: '删除课程',
                                      icon: Icon(
                                        Icons.delete_outline_rounded,
                                        size: 19,
                                        color: pal.busyColor,
                                      ),
                                      onPressed: () async {
                                        Navigator.pop(c);
                                        await confirmDeleteCourse(x);
                                      },
                                    ),
                                  ],
                                )
                              : null,
                        );
                      },
                    ),
                  for (final x in rows('busy').where(
                    (x) => x['room'] == liveR['id'] && x['date'] == day(d),
                  ))
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: label(
                        '已预约 · ${safeStr(x['status'])} · ${clock(safeInt(x['start']))} — ${clock(safeInt(x['end']))}',
                        size: 14,
                        color: pal.warnColor,
                        tabularFigures: true,
                      ),
                    ),
                  if (status(liveR, d, start, end) == '维护中')
                    label('当前时段维护中', size: 14, color: pal.warnColor),
                  if (rows('courses')
                          .where(
                            (x) =>
                                x['room'] == liveR['id'] &&
                                isCourseActiveOnDate(x, d),
                          )
                          .isEmpty &&
                      rows('busy')
                          .where(
                            (x) => x['room'] == liveR['id'] && x['date'] == day(d),
                          )
                          .isEmpty &&
                      status(liveR, d, 0, 1440) == '空闲')
                    isBookableRoom(liveR) && bookingRuleBlock(liveR, d) != null
                        ? label(bookingRuleBlock(liveR, d)!, size: 14, color: pal.warnColor)
                        : label('全天空闲', size: 14, color: pal.freeColor),
                ],
              ],
            ),
            actions: [
              GlassButton(
                text: '分享二维码',
                icon: Icons.qr_code_2_rounded,
                onPressed: () {
                  Navigator.pop(c);
                  final url = buildCampusShareUrl(
                    {
                      'share': 'room',
                      'id': rid,
                    },
                    api.resolvedOrigin,
                  );
                  showShareQrModal(
                    context: context,
                    darkMode: widget.darkMode,
                    title: roomName(rid),
                    subtitle:
                        '${safeInt(liveR['floor'])} 层 · ${safeInt(liveR['capacity'])} 座 · ${safeStr(liveR['kind'])}',
                    url: url,
                    onNotice: message,
                  );
                },
              ),
              GlassButton(
                text: '场景定位',
                icon: Icons.place_outlined,
                onPressed: () {
                  Navigator.pop(c);
                  choose(safeStr(liveR['building']), locate: true);
                  go(0);
                },
              ),
              if (admin) ...[
                GlassButton(
                  text: '删除教室',
                  onPressed: () async {
                    Navigator.pop(c);
                    if (await confirmAction(
                      title: '确认删除教室空间',
                      body:
                          '确定删除「${roomName(safeStr(liveR['id']))}」吗？',
                      confirmText: '确认删除',
                    )) {
                      if (await submit(ApiPaths.adminRoomDelete, {'id': liveR['id']})) {
                        message('教室已删除');
                      }
                    }
                  },
                ),
                GlassButton(
                  text: '编辑教室',
                  onPressed: () {
                    Navigator.pop(c);
                    editRoom(liveR);
                  },
                ),
              ],
              if (canWriteCourses)
                GlassButton(
                  text: '添加课程',
                  onPressed: () {
                    Navigator.pop(c);
                    editCourse(liveR);
                  },
                ),
              GlassButton(text: '关闭', onPressed: () => Navigator.pop(c)),
              if (canBookNow)
                GlassButton(
                  primary: true,
                  text: '预约此时段',
                  onPressed: () {
                    Navigator.pop(c);
                    reserve(liveR);
                  },
                )
              else if (canWaitlistNow)
                GlassButton(
                  primary: true,
                  icon: Icons.notifications_active_outlined,
                  text: '加入候补',
                  onPressed: () {
                    Navigator.pop(c);
                    joinWaitlist(liveR);
                  },
                ),
            ],
          );
        },
        ),
      ),
    );
  }

  Widget resourceScrollView(bool narrow) {
    final nameQ = roomQuery.trim().toLowerCase();
    final deviceQ = roomDevice.trim().toLowerCase();
    // 目录与预约同一口径：可预约教室加上教学楼里的全部房间（不可预约的标「不开放预约」）
    final matches = rooms.where((r) {
      return (admin ||
              isBookableRoom(r) ||
              safeStr(_buildingById[safeStr(r['building'])]?['kind']) ==
                  '教学') &&
          (roomBuilding == '' || r['building'] == roomBuilding) &&
          (floor == 0 || safeInt(r['floor']) == floor) &&
          safeInt(r['capacity']) >= capacity &&
          safeStr(r['name']).toLowerCase().contains(nameQ) &&
          safeStr(r['equipment']).toLowerCase().contains(deviceQ) &&
          (!onlyFree ||
              (isBookableRoom(r) &&
                  bookingRuleBlock(r, date) == null &&
                  status(r, date, start, end) == '空闲'));
    }).toList();

    final padH = narrow ? 12.0 : 28.0;
    final today = campusToday;
    final isToday = DateTime(
      date.year,
      date.month,
      date.day,
    ).isAtSameMomentAs(today);
    // 已经开始的半点不再给选；当前值不在半点上时也放进选项，避免显示成原始分钟数
    final minStartToday = isToday
        ? (((campusNow.hour * 60 + campusNow.minute + 29) ~/ 30) * 30).clamp(0, 1410)
        : 0;
    Map<String, String> withCurrent(Iterable<int> mins, int current) {
      final all = {...mins, current}.toList()..sort();
      return {for (final m in all) '$m': clock(m)};
    }

    final availableStartSlots = withCurrent(
      [
        for (final k in slots.keys)
          if (int.parse(k) < 1440 && int.parse(k) >= minStartToday) int.parse(k),
      ],
      start,
    );
    final availableEndSlots = withCurrent(
      [
        for (final k in slots.keys)
          if (int.parse(k) > start) int.parse(k),
      ],
      end,
    );

    return CustomScrollView(
      key: const ValueKey('virtualized-resource-page'),
      slivers: [
        SliverPadding(
          padding: EdgeInsets.fromLTRB(padH, 8, padH, 12),
          sliver: SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                dataVersionBar(),
                GlassSegmentedControl<bool>(
                  value: roomFinderMode,
                  segments: [
                    (true, '找空教室', Icons.bolt_rounded),
                    (false, '教室目录', Icons.list_alt_rounded),
                  ],
                  onChanged: (v) => updateView(() => roomFinderMode = v),
                ),
              ],
            ),
          ),
        ),
        if (roomFinderMode)
          buildSmartRoomFinderSliver(padH)
        else ...[
          SliverPadding(
            padding: EdgeInsets.fromLTRB(padH, 0, padH, 0),
            sliver: SliverToBoxAdapter(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  section(
                    '时段与空闲筛选',
                    Wrap(
                      spacing: 12,
                      runSpacing: 10,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        GlassButton(
                          icon: Icons.calendar_today_outlined,
                          text: day(date),
                          onPressed: chooseDate,
                        ),
                        drop(
                          '开始时间',
                          '$start',
                          availableStartSlots,
                          (s) => updateView(() {
                            _userPickedSlot = true;
                            start = math.min(int.parse(s), 1410);
                            if (end <= start) end = start + 30;
                          }),
                        ),
                        label('至', color: pal.muted),
                        drop(
                          '结束时间',
                          '$end',
                          availableEndSlots,
                          (s) => updateView(() {
                            _userPickedSlot = true;
                            end = int.parse(s);
                          }),
                        ),
                        FilterChip(
                          label: const Text('仅看空闲教室'),
                          selected: onlyFree,
                          onSelected: (v) => updateView(() => onlyFree = v),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  Container(
                    decoration: BoxDecoration(
                      color: pal.cardFill,
                      borderRadius: const BorderRadius.vertical(
                        top: Radius.circular(HigTokens.rPanel),
                      ),
                      border: Border(
                        top: BorderSide(color: pal.glassBorder),
                        left: BorderSide(color: pal.glassBorder),
                        right: BorderSide(color: pal.glassBorder),
                      ),
                    ),
                    padding: const EdgeInsets.fromLTRB(20, 20, 20, 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Wrap(
                          spacing: 8,
                          runSpacing: 10,
                          alignment: WrapAlignment.spaceBetween,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            label(
                              '教室目录',
                              size: HigTokens.title2,
                              weight: FontWeight.w700,
                            ),
                            if (admin) Wrap(spacing: 8, children: [
                              GlassButton(
                                compact: true,
                                icon: Icons.upload_file_rounded,
                                text: '批量导入',
                                onPressed: openBatchClassRoomImportModal,
                              ),
                              GlassButton(
                                primary: true,
                                compact: true,
                                icon: Icons.add_rounded,
                                text: '添加教室',
                                onPressed: () => editRoom(),
                              ),
                            ]),
                          ],
                        ),
                        const SizedBox(height: 14),
                        Wrap(
                          spacing: 12,
                          runSpacing: 10,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            drop(
                              '建筑',
                              roomBuilding,
                              {
                                '': '全部建筑',
                                for (final b in buildings)
                                  safeStr(b['id']): safeStr(b['name']),
                              },
                              (s) => updateView(() {
                                roomBuilding = s;
                                floor = 0;
                              }),
                            ),
                            drop(
                              '楼层',
                              '$floor',
                              {
                                '0': '全部楼层',
                                for (
                                  int i = 1;
                                  i <=
                                      (roomBuilding == ''
                                          ? rooms.fold<int>(
                                              1,
                                              (m, r) => math.max(
                                                m,
                                                safeInt(r['floor']),
                                              ),
                                            )
                                          : safeInt(
                                              building(roomBuilding)['floors'],
                                              1,
                                            ));
                                  i++
                                )
                                  '$i': '$i 层',
                              },
                              (s) => updateView(() => floor = int.parse(s)),
                            ),
                            drop(
                              '容量',
                              '$capacity',
                              const {
                                '0': '全部容量',
                                '36': '36 座以上',
                                '60': '60 座以上',
                                '72': '72 座以上',
                              },
                              (s) => updateView(() => capacity = int.parse(s)),
                            ),
                            drop(
                              '设备',
                              roomDevice,
                              const {
                                '': '全部设备',
                                '投影仪': '投影仪',
                                '白板': '白板',
                              },
                              (s) => updateView(() => roomDevice = s),
                            ),
                            SizedBox(
                              width: 170,
                              child: TextField(
                                controller: roomQueryCtrl,
                                decoration: const InputDecoration(
                                  hintText: '搜索教室编号',
                                  prefixIcon: Icon(Icons.search_rounded),
                                ),
                                onChanged: (v) =>
                                    updateView(() => roomQuery = v),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Divider(height: 1, color: pal.line),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (matches.isEmpty)
            SliverPadding(
              padding: EdgeInsets.symmetric(horizontal: padH),
              sliver: SliverToBoxAdapter(
                child: Container(
                  decoration: BoxDecoration(
                    color: pal.cardFill,
                    borderRadius: const BorderRadius.vertical(
                      bottom: Radius.circular(HigTokens.rPanel),
                    ),
                    border: Border(
                      bottom: BorderSide(color: pal.glassBorder),
                      left: BorderSide(color: pal.glassBorder),
                      right: BorderSide(color: pal.glassBorder),
                    ),
                  ),
                  child: GlassEmptyState(
                    icon: Icons.meeting_room_outlined,
                    title: '当前筛选条件下暂无匹配教室',
                    actionText: '重置筛选条件',
                    actionIcon: Icons.filter_alt_off_rounded,
                    onAction: () => resetRoomFilters(resetDate: true),
                  ),
                ),
              ),
            )
          else
            SliverPadding(
              padding: EdgeInsets.symmetric(horizontal: padH),
              sliver: SliverList.builder(
                itemCount: matches.length,
                itemBuilder: (ctx, idx) {
                  final r = matches[idx];
                  final isLast = idx == matches.length - 1;
                  final st = isBookableRoom(r) && bookingRuleBlock(r, date) == null
                      ? status(r, date, start, end)
                      : '不开放预约';
                  final stCol = statusColor(st);
                  return Container(
                    decoration: BoxDecoration(
                      color: pal.cardFill,
                      borderRadius: isLast
                          ? const BorderRadius.vertical(
                              bottom: Radius.circular(HigTokens.rPanel),
                            )
                          : null,
                      border: Border(
                        left: BorderSide(color: pal.glassBorder),
                        right: BorderSide(color: pal.glassBorder),
                        bottom: isLast
                            ? BorderSide(color: pal.glassBorder)
                            : BorderSide(color: pal.line, width: 0.6),
                      ),
                    ),
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    child: ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Container(
                        width: 38,
                        height: 38,
                        decoration: BoxDecoration(
                          color: pal.accentSoft,
                          borderRadius: BorderRadius.circular(11),
                        ),
                        alignment: Alignment.center,
                        child: Icon(
                          Icons.meeting_room_rounded,
                          size: 19,
                          color: pal.accent,
                        ),
                      ),
                      title: label(
                        roomName(safeStr(r['id'])),
                        weight: FontWeight.w600,
                      ),
                      subtitle: label(
                        '${safeInt(r['floor'])} 层 · ${safeInt(r['capacity'])} 座 · ${safeStr(r['kind'])} · ${safeStr(r['equipment'])}',
                        size: HigTokens.subhead,
                        color: pal.muted,
                      ),
                      trailing: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: stCol.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(HigTokens.rBadge),
                          border: Border.all(
                            color: stCol.withValues(alpha: 0.35),
                          ),
                        ),
                        child: Text(
                          st,
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: stCol,
                          ),
                        ),
                      ),
                      onTap: () => schedule(r),
                    ),
                  );
                },
              ),
            ),
        ],
        SliverPadding(
          padding: EdgeInsets.fromLTRB(padH, 16, padH, 24),
          sliver: SliverToBoxAdapter(
            child: section(
              '教学楼利用率',
              Column(
                children: [
                  label(
                    '${day(date)} · ${clock(start)} — ${clock(end)} · 占用教室占比',
                    size: HigTokens.subhead,
                    color: pal.muted,
                    tabularFigures: true,
                  ),
                  const SizedBox(height: 8),
                  // 只统计教学教室：宿舍（房间）与场地不进分母，与后端 IsTeachingRoom 口径一致
                  for (final b in buildings.where(
                    (b) =>
                        safeStr(b['kind']) == '教学' &&
                        rooms.any(
                          (r) => r['building'] == b['id'] && isTeachingRoom(r),
                        ),
                  ))
                    Builder(
                      builder: (_) {
                        final bRooms = rooms
                            .where(
                              (r) => r['building'] == b['id'] && isTeachingRoom(r),
                            )
                            .toList();
                        final used = bRooms
                            .where(
                              (r) => const [
                                '上课',
                                '已预约',
                              ].contains(status(r, date, start, end)),
                            )
                            .length;
                        final pct = bRooms.isEmpty
                            ? 0
                            : (100 * used / bRooms.length).round();
                        return bar(safeStr(b['name']), pct, 100, '%');
                      },
                    ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  bool bookingEnded(RowData b) {
    final d = DateTime.tryParse(safeStr(b['date']));
    if (d == null) return false;
    final now = campusNow;
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(d.year, d.month, d.day);
    return day.isBefore(today) ||
        (day.isAtSameMomentAs(today) &&
            safeInt(b['end']) <= now.hour * 60 + now.minute);
  }

  Future<void> reviewSelectedBookings(String status) async {
    final ids = _bookingSelection.toList();
    if (ids.isEmpty || _batchReviewing) return;
    final pass = status == '已通过';
    if (!await confirmAction(
      title: pass ? '批量通过' : '批量拒绝',
      body: '确定将选中的 ${ids.length} 条申请审核为「$status」吗？',
      confirmText: pass ? '通过' : '拒绝',
    )) {
      return;
    }
    updateView(() => _batchReviewing = true);
    try {
      final res = await submitForResult(ApiPaths.adminBookingBatch, {
        'ids': ids,
        'status': status,
      });
      if (res == null) return;
      final results = res['results'] is List ? res['results'] as List : const [];
      final okIds = <String>{};
      final errors = <String, String>{};
      for (final r in results.whereType<Map>()) {
        final id = safeStr(r['id']);
        if (r['ok'] == true) {
          okIds.add(id);
        } else {
          errors[id] = safeStr(r['error'], '未处理');
        }
      }
      // 应答里缺失的条目不能当成功，留在勾选里等再次处理
      final failedIds = ids.where((id) => !okIds.contains(id)).toList();
      updateView(() => _bookingSelection.removeAll(okIds));
      if (failedIds.isEmpty) {
        message('已处理 ${ids.length} 条申请');
      } else {
        final why = errors[failedIds.first] ?? '服务器未返回处理结果';
        message('已处理 ${okIds.length} 条，${failedIds.length} 条未处理（仍保持勾选）：$why');
      }
    } finally {
      updateView(() => _batchReviewing = false);
    }
  }

  Widget bookingsPage() {
    final waitlists = rows('waitlists');
    final bookings = rows('bookings');
    final myAccount = safeStr(data?['user']).toLowerCase();
    final pendingIds = canApproveBookings
        ? bookings
              .where((b) => safeStr(b['status']) == '待审核')
              .map((b) => safeStr(b['id']))
              .toSet()
        : <String>{};
    _bookingSelection.retainWhere(pendingIds.contains);
    final allSelected =
        pendingIds.isNotEmpty && _bookingSelection.length == pendingIds.length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (signed && bookingTemplates.isNotEmpty) ...[
          section(
            '常用预约模板',
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (i, tpl) in bookingTemplates.indexed)
                  Padding(
                    padding: EdgeInsets.only(top: i == 0 ? 0 : 10),
                    child: BookingTemplateTile(
                      title: tpl.title,
                      subtitle:
                          '${roomName(tpl.roomId)} · ${clock(tpl.start)}-${clock(tpl.end)}',
                      onLaunch: () {
                        final rm = rooms.firstWhere(
                          (r) => r['id'] == tpl.roomId,
                          orElse: () => {},
                        );
                        if (rm.isEmpty) {
                          message('模板关联教室不存在');
                          return;
                        }
                        if (!isBookableRoom(rm)) {
                          message('只有教室、自习室、研讨室和图书馆可以预约');
                          return;
                        }
                        final today = campusToday;
                        var targetDate = date.isBefore(today) ? today : date;
                        if (DateTime(
                              targetDate.year,
                              targetDate.month,
                              targetDate.day,
                            ).isAtSameMomentAs(today) &&
                            tpl.start <
                                (campusNow.hour * 60 + campusNow.minute)) {
                          targetDate = today.add(const Duration(days: 1));
                        }
                        updateView(() {
                          date = targetDate;
                          start = tpl.start;
                          end = tpl.end;
                          _userPickedSlot = true;
                        });
                        reserve(rm, initialPurpose: tpl.purpose);
                      },
                      onDelete: () => updateView(() {
                        persistBookingTemplates([
                          for (final t in bookingTemplates)
                            if (!identical(t, tpl)) t,
                        ]);
                      }),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 16),
        ],
        if (signed && waitlists.isNotEmpty) ...[
          section(
            canApproveBookings ? '全校教室候补队列' : '我的候补队列',
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final w in waitlists)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Container(
                      width: 38,
                      height: 38,
                      decoration: BoxDecoration(
                        color: pal.warnColor.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(11),
                      ),
                      alignment: Alignment.center,
                      child: Icon(
                        Icons.hourglass_top_rounded,
                        size: 19,
                        color: pal.warnColor,
                      ),
                    ),
                    title: label(
                      '${roomName(safeStr(w['room']))} · ${safeStr(w['status'])}',
                      weight: FontWeight.w600,
                    ),
                    subtitle: label(
                      '${safeStr(w['date'])} · ${clock(safeInt(w['start']))} — ${clock(safeInt(w['end']))} · ${safeStr(w['owner'])} · ${safeStr(w['purpose'])}',
                      size: 13.5,
                      color: pal.muted,
                      tabularFigures: true,
                    ),
                    trailing:
                        w['status'] == '候补中' &&
                            (admin ||
                                safeStr(w['owner']).toLowerCase() == myAccount)
                        ? GlassButton(
                            compact: true,
                            text: '取消候补',
                            onPressed: () async {
                              if (await confirmAction(
                                title: '确认取消候补',
                                body:
                                    '确定要取消「${roomName(safeStr(w['room']))}（${safeStr(w['date'])} ${clock(safeInt(w['start']))}-${clock(safeInt(w['end']))}）」的候补排队吗？',
                                confirmText: '取消候补',
                              )) {
                                if (await submit(ApiPaths.waitlistCancel, {
                                  'id': w['id'],
                                })) {
                                  message('候补已取消');
                                }
                              }
                            },
                          )
                        : null,
                  ),
              ],
            ),
          ),
          const SizedBox(height: 16),
        ],
        section(
          canApproveBookings
              ? '预约审核与记录'
              : (seesAllBookings ? '全校预约记录' : '我的预约'),
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!signed)
                GlassEmptyState(
                  icon: Icons.event_available_rounded,
                  title: '登录后可申请与管理教室预约',
                  actionText: '登录 / 学生注册',
                  actionIcon: Icons.login_rounded,
                  onAction: account,
                )
              else if (bookings.isEmpty)
                GlassEmptyState(
                  icon: Icons.event_note_rounded,
                  title: seesAllBookings ? '当前暂无待审核或历史预约' : '您还没有教室预约记录',
                  actionText: '找空教室',
                  actionIcon: Icons.bolt_rounded,
                  onAction: () {
                    roomFinderMode = true;
                    go(3);
                  },
                ),
              if (pendingIds.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      InkWell(
                        borderRadius: BorderRadius.circular(8),
                        onTap: () => updateView(() {
                          if (allSelected) {
                            _bookingSelection.clear();
                          } else {
                            _bookingSelection.addAll(pendingIds);
                          }
                        }),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Checkbox(
                              value: allSelected
                                  ? true
                                  : (_bookingSelection.isEmpty ? false : null),
                              tristate: true,
                              onChanged: (_) => updateView(() {
                                if (allSelected) {
                                  _bookingSelection.clear();
                                } else {
                                  _bookingSelection.addAll(pendingIds);
                                }
                              }),
                            ),
                            label(
                              '全选待审核（已选 ${_bookingSelection.length}）',
                              size: 13.5,
                              tabularFigures: true,
                            ),
                          ],
                        ),
                      ),
                      GlassButton(
                        compact: true,
                        primary: true,
                        text: '批量通过',
                        onPressed: _bookingSelection.isEmpty || _batchReviewing
                            ? null
                            : () => reviewSelectedBookings('已通过'),
                      ),
                      GlassButton(
                        compact: true,
                        text: '批量拒绝',
                        onPressed: _bookingSelection.isEmpty || _batchReviewing
                            ? null
                            : () => reviewSelectedBookings('已拒绝'),
                      ),
                    ],
                  ),
                ),
              for (final b in bookings.reversed)
                Builder(
                  builder: (_) {
                    final st = safeStr(b['status']);
                    final seriesId = safeStr(b['seriesId']);
                    final isMine =
                        safeStr(b['owner']).toLowerCase() == myAccount;
                    final canCancel =
                        (st == '待审核' || st == '已通过') &&
                        (isMine || admin) &&
                        !bookingEnded(b);
                    final selectable = canApproveBookings && st == '待审核';
                    final bid = safeStr(b['id']);
                    return Container(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      decoration: BoxDecoration(
                        border: Border(
                          bottom: BorderSide(color: pal.line, width: 0.6),
                        ),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (selectable)
                            SizedBox(
                              width: 38,
                              height: 38,
                              child: Checkbox(
                                value: _bookingSelection.contains(bid),
                                onChanged: (v) => updateView(() {
                                  if (v == true) {
                                    _bookingSelection.add(bid);
                                  } else {
                                    _bookingSelection.remove(bid);
                                  }
                                }),
                              ),
                            )
                          else
                            Container(
                              width: 38,
                              height: 38,
                              margin: const EdgeInsets.only(top: 2),
                              decoration: BoxDecoration(
                                color: pal.accentSoft,
                                borderRadius: BorderRadius.circular(11),
                              ),
                              alignment: Alignment.center,
                              child: Icon(
                                Icons.event_available_rounded,
                                size: 19,
                                color: pal.accent,
                              ),
                            ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                label(
                                  '${roomName(safeStr(b['room']))} · $st',
                                  weight: FontWeight.w700,
                                ),
                                const SizedBox(height: 3),
                                label(
                                  '${safeStr(b['date'])} · ${clock(safeInt(b['start']))} — ${clock(safeInt(b['end']))}\n'
                                  '${safeStr(b['owner'])} · ${safeStr(b['purpose'])}',
                                  size: 13.5,
                                  color: pal.muted,
                                  tabularFigures: true,
                                ),
                                const SizedBox(height: 8),
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 6,
                                  children: [
                                    if (canApproveBookings && st == '待审核') ...[
                                      GlassButton(
                                        compact: true,
                                        primary: true,
                                        text: '通过',
                                        onPressed: () =>
                                            submit(ApiPaths.adminBooking, {
                                              'id': b['id'],
                                              'status': '已通过',
                                            }),
                                      ),
                                      GlassButton(
                                        compact: true,
                                        text: '拒绝',
                                        onPressed: () =>
                                            submit(ApiPaths.adminBooking, {
                                              'id': b['id'],
                                              'status': '已拒绝',
                                            }),
                                      ),
                                    ],
                                    if (canCancel) ...[
                                      GlassButton(
                                        compact: true,
                                        text: '取消预约',
                                        onPressed: () async {
                                          if (await confirmAction(
                                            title: '确认取消预约',
                                            body:
                                                '确定取消 ${safeStr(b['date'])} ${clock(safeInt(b['start']))}-${clock(safeInt(b['end']))} ${roomName(safeStr(b['room']))} 的预约吗？',
                                            confirmText: '确认取消',
                                          )) {
                                            if (await submit(ApiPaths.bookCancel, {
                                              'id': b['id'],
                                              'cancelSeries': false,
                                            })) {
                                              message('预约已取消并释放空间');
                                            }
                                          }
                                        },
                                      ),
                                      if (seriesId.isNotEmpty)
                                        GlassButton(
                                          compact: true,
                                          text: '整组取消',
                                          onPressed: () async {
                                            if (await confirmAction(
                                              title: '确认整组取消周期预约',
                                              body:
                                                  '确定取消 ${roomName(safeStr(b['room']))} 这组周期预约中所有未开始的预约吗？',
                                              confirmText: '整组取消',
                                            )) {
                                              if (await submit(ApiPaths.bookCancel, {
                                                'id': b['id'],
                                                'cancelSeries': true,
                                              })) {
                                                message('本组未开始的周期预约已全部取消');
                                              }
                                            }
                                          },
                                        ),
                                    ],
                                    if (isMine) ...[
                                      GlassButton(
                                        compact: true,
                                        text: '再次预约',
                                        onPressed: () {
                                          final rm = rooms.firstWhere(
                                            (r) => r['id'] == b['room'],
                                            orElse: () => {},
                                          );
                                          if (rm.isEmpty) {
                                            message('该教室已不存在');
                                            return;
                                          }
                                          if (!isBookableRoom(rm)) {
                                            message('只有教室、自习室、研讨室和图书馆可以预约');
                                            return;
                                          }
                                          final prevD = DateTime.tryParse(
                                            safeStr(b['date']),
                                          );
                                          var nextD = prevD != null
                                              ? prevD.add(
                                                  const Duration(days: 7),
                                                )
                                              : campusToday.add(
                                                  const Duration(days: 1),
                                                );
                                          if (nextD.isBefore(campusToday)) {
                                            nextD = campusToday.add(
                                              const Duration(days: 1),
                                            );
                                          }
                                          updateView(() {
                                            date = nextD;
                                            start = safeInt(b['start'], 840);
                                            end = safeInt(b['end'], 960);
                                          });
                                          reserve(
                                            rm,
                                            initialPurpose: safeStr(
                                              b['purpose'],
                                            ),
                                          );
                                        },
                                      ),
                                      GlassButton(
                                        compact: true,
                                        text: '存为模板',
                                        onPressed: () {
                                          final pText = safeStr(
                                            b['purpose'],
                                          ).trim();
                                          var dropped =
                                              const <_BookingTemplate>[];
                                          updateView(() {
                                            dropped = persistBookingTemplates([
                                              _BookingTemplate(
                                                title: pText.characters.length > 10
                                                    ? pText.characters
                                                        .take(10)
                                                        .toString()
                                                    : (pText.isEmpty
                                                          ? '常用预约'
                                                          : pText),
                                                roomId: safeStr(b['room']),
                                                start: safeInt(
                                                  b['start'],
                                                  840,
                                                ),
                                                end: safeInt(b['end'], 960),
                                                purpose: pText,
                                              ),
                                              ...bookingTemplates,
                                            ]);
                                          });
                                          message(
                                            dropped.isEmpty
                                                ? '已保存为常用模板'
                                                : '已保存，最多 ${_Campus.maxBookingTemplates} 个，已移除「${dropped.first.title}」',
                                          );
                                        },
                                      ),
                                    ],
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
            ],
          ),
          action: GlassButton(
            compact: true,
            primary: true,
            icon: Icons.bolt_rounded,
            text: '找空教室',
            onPressed: () {
              roomFinderMode = true;
              go(3);
            },
          ),
        ),
      ],
    );
  }

  Uint8List? _decodeDataUrlImage(String dataUrl) {
    final comma = dataUrl.indexOf(',');
    if (comma <= 0 || comma >= dataUrl.length - 1) return null;
    try {
      return base64Decode(dataUrl.substring(comma + 1));
    } catch (_) {
      return null;
    }
  }

  /// App 端选择照片来源：true 拍照，false 相册，null 取消。
  Future<bool?> _choosePhotoSource() => showGlassModal<bool>(
    builder: (c) => GlassDialog(
      maxWidth: 410,
      title: '添加现场照片',
      content: const SizedBox.shrink(),
      actions: [
        GlassButton(
          icon: Icons.photo_library_outlined,
          text: '从相册选择',
          onPressed: () => Navigator.pop(c, false),
        ),
        GlassButton(
          primary: true,
          icon: Icons.photo_camera_outlined,
          text: '拍照',
          onPressed: () => Navigator.pop(c, true),
        ),
      ],
    ),
  );

  Future<void> _loadAndPreviewRepairPhoto(String repairId, String caption) async {
    try {
      final res = await api.getJson(ApiPaths.repairPhoto, {'id': repairId});
      final dataUrl = safeStr(res['photoData']);
      if (_decodeDataUrlImage(dataUrl) == null) {
        message('照片数据无法解析');
        return;
      }
      await _previewRepairPhoto(dataUrl, caption);
    } catch (e) {
      message(e.toString().replaceFirst('Exception: ', ''));
    }
  }

  Future<void> _previewRepairPhoto(String dataUrl, String caption) async {
    final bytes = _decodeDataUrlImage(dataUrl);
    if (bytes == null) return;
    await showGlassModal(
      builder: (c) => GlassDialog(
        maxWidth: 540,
        title: '报修现场照片',
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(HigTokens.rControl),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 380),
                child: Image.memory(bytes, fit: BoxFit.contain),
              ),
            ),
            if (caption.isNotEmpty) ...[
              const SizedBox(height: 10),
              label(caption, size: 13.5, color: pal.muted),
            ],
          ],
        ),
        actions: [
          GlassButton(
            primary: true,
            text: '关闭',
            onPressed: () => Navigator.of(c).pop(),
          ),
        ],
      ),
    );
  }

  Future<void> newRepair() async {
    if (!await signedIn()) return;
    final bChoices = {
      for (final b in buildings) safeStr(b['id']): safeStr(b['name']),
    };
    if (bChoices.isEmpty) {
      message('暂无建筑数据，请先刷新');
      return;
    }
    String pickedBuilding = bChoices.containsKey(selected)
        ? selected
        : bChoices.keys.first;
    String pickedRoom = '';
    String category = '多媒体设备';
    String urgency = '一般';
    String photoData = '';
    String errMsg = '';
    bool busy = false;
    final noteCtrl = TextEditingController();

    try {
      await showGlassModal(
        builder: (c) => StatefulBuilder(
          builder: (c, setModalState) {
            final roomChoices = <String, String>{
              '': '整栋建筑公共区域',
              for (final r in rooms.where((r) => r['building'] == pickedBuilding))
                safeStr(r['id']): safeStr(r['name']),
            };
            if (!roomChoices.containsKey(pickedRoom)) pickedRoom = '';
            final previewBytes =
                photoData.isNotEmpty ? _decodeDataUrlImage(photoData) : null;

            Future<void> sendTicket({required bool allowDuplicate}) async {
              // 与 submit 相同的强制改密门和防重复锁；这里要拿到 409 重复工单的详情，所以不走 submit
              if (mustChangePassword) {
                setModalState(() => errMsg = '请先修改初始密码');
                return;
              }
              const lockKey = 'repair-new';
              if (_inFlightSubmits.contains(lockKey)) return;
              _inFlightSubmits.add(lockKey);
              setModalState(() {
                busy = true;
                errMsg = '';
              });
              var released = false;
              void release() {
                if (!released) {
                  released = true;
                  _inFlightSubmits.remove(lockKey);
                }
              }

              try {
                await api.send(ApiPaths.repair, {
                  'building': pickedBuilding,
                  'room': pickedRoom,
                  'note': noteCtrl.text.trim(),
                  'category': category,
                  'urgency': urgency,
                  'photoData': photoData,
                  'allowDuplicate': allowDuplicate,
                });
                final synced = await refresh();
                if (c.mounted) Navigator.of(c).pop();
                message(
                  synced
                      ? '报修已提交'
                      : '报修工单已提交，但自动刷新失败，请稍后手动刷新',
                );
              } on ApiException catch (e) {
                if (e.statusCode == 409 && e.data['duplicate'] == true) {
                  release();
                  if (c.mounted) setModalState(() => busy = false);
                  final proceed = await confirmAction(
                    title: '检测到同位置未完成工单',
                    body: e.message,
                    confirmText: '仍然提交',
                  );
                  if (proceed && c.mounted) {
                    await sendTicket(allowDuplicate: true);
                  }
                  return;
                }
                if (c.mounted) {
                  setModalState(() {
                    busy = false;
                    errMsg = e.message;
                  });
                }
              } catch (_) {
                if (c.mounted) {
                  setModalState(() {
                    busy = false;
                    errMsg = '无法连接服务端，请检查网络后重试';
                  });
                }
              } finally {
                release();
              }
            }

            return GlassDialog(
              maxWidth: 520,
              title: '报修',
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  GlassSelectField(
                    title: '报修建筑',
                    value: pickedBuilding,
                    choices: bChoices,
                    expanded: true,
                    showLabelCaption: true,
                    onChanged: (v) => setModalState(() {
                      pickedBuilding = v;
                      pickedRoom = '';
                    }),
                  ),
                  const SizedBox(height: 10),
                  GlassSelectField(
                    title: '具体位置',
                    value: pickedRoom,
                    choices: roomChoices,
                    expanded: true,
                    showLabelCaption: true,
                    onChanged: (v) => setModalState(() => pickedRoom = v),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: GlassSelectField(
                          title: '故障分类',
                          value: category,
                          choices: const {
                            '多媒体设备': '多媒体设备',
                            '照明电气': '照明电气',
                            '门窗桌椅': '门窗桌椅',
                            '网络通信': '网络通信',
                            '空调暖通': '空调暖通',
                            '给排水': '给排水',
                            '其他': '其他',
                          },
                          expanded: true,
                          showLabelCaption: true,
                          onChanged: (v) => setModalState(() => category = v),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: GlassSelectField(
                          title: '紧急程度',
                          value: urgency,
                          choices: const {
                            '一般': '一般',
                            '加急': '加急',
                            '紧急': '紧急',
                          },
                          expanded: true,
                          showLabelCaption: true,
                          onChanged: (v) => setModalState(() => urgency = v),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: noteCtrl,
                    maxLength: 300,
                    maxLines: 3,
                    decoration: const InputDecoration(
                      labelText: '故障描述',
                      hintText: '请简要描述设备故障现象及具体位置',
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      GlassButton(
                        compact: true,
                        icon: Icons.add_a_photo_outlined,
                        text: photoData.isEmpty ? '上传现场照片' : '更换照片',
                        onPressed: busy
                            ? null
                            : () async {
                                var camera = false;
                                if (!supportsBrowserFileUpload) {
                                  final source = await _choosePhotoSource();
                                  if (source == null) return;
                                  camera = source;
                                }
                                final String? picked;
                                try {
                                  picked = await pickLocalImageDataUrl(camera: camera);
                                } on PhotoAccessDeniedException {
                                  message(camera ? '没有相机权限，请在系统设置中打开' : '没有相册权限，请在系统设置中打开');
                                  return;
                                } catch (_) {
                                  message('图片读取或压缩失败，请换一张照片');
                                  return;
                                }
                                if (picked == null) {
                                  if (photoData.isEmpty) {
                                    message('未选择照片或图片压缩失败');
                                  }
                                  return;
                                }
                                final data = picked;
                                if (c.mounted) {
                                  setModalState(() => photoData = data);
                                }
                              },
                      ),
                      if (photoData.isNotEmpty) ...[
                        const SizedBox(width: 8),
                        GlassButton(
                          compact: true,
                          text: '移除',
                          onPressed: busy
                              ? null
                              : () => setModalState(() => photoData = ''),
                        ),
                      ],
                    ],
                  ),
                  if (previewBytes != null) ...[
                    const SizedBox(height: 8),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(HigTokens.rControl),
                      child: SizedBox(
                        height: 110,
                        child: Image.memory(previewBytes, fit: BoxFit.cover),
                      ),
                    ),
                  ],
                  if (errMsg.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    label(errMsg, size: 13.5, color: pal.busyColor),
                  ],
                ],
              ),
              actions: [
                GlassButton(
                  text: '取消',
                  onPressed: busy ? null : () => Navigator.of(c).pop(),
                ),
                GlassButton(
                  primary: true,
                  text: busy ? '提交中…' : '提交工单',
                  onPressed: busy
                      ? null
                      : () async {
                          if (noteCtrl.text.trim().isEmpty) {
                            setModalState(() => errMsg = '请填写故障描述');
                            return;
                          }
                          await sendTicket(allowDuplicate: false);
                        },
                ),
              ],
            );
          },
        ),
      );
    } finally {
      noteCtrl.dispose();
    }
  }

  Future<void> rateRepair(RowData r) async {
    int stars = 5;
    final fbCtrl = TextEditingController();
    bool busy = false;
    try {
      await showGlassModal(
        builder: (c) => StatefulBuilder(
          builder: (c, setModalState) => GlassDialog(
            maxWidth: 440,
            title: '维修满意度评价',
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                label(
                  safeStr(r['note']),
                  size: 14.5,
                  weight: FontWeight.w600,
                ),
                const SizedBox(height: 12),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    for (int s = 1; s <= 5; s++)
                      IconButton(
                        tooltip: '$s 星',
                        icon: Icon(
                          s <= stars
                              ? Icons.star_rounded
                              : Icons.star_border_rounded,
                          size: 30,
                          color: s <= stars ? pal.ink : pal.muted,
                        ),
                        onPressed: () => setModalState(() => stars = s),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: fbCtrl,
                  maxLength: 500,
                  maxLines: 3,
                  decoration: const InputDecoration(
                    labelText: '评价说明',
                    hintText: '欢迎反馈维修响应速度或修复质量',
                  ),
                ),
              ],
            ),
            actions: [
              GlassButton(
                text: '取消',
                onPressed: busy ? null : () => Navigator.of(c).pop(),
              ),
              GlassButton(
                primary: true,
                text: busy ? '提交中…' : '提交评价',
                onPressed: busy
                    ? null
                    : () async {
                        setModalState(() => busy = true);
                        final ok = await submit(ApiPaths.repairRate, {
                          'id': r['id'],
                          'rating': stars,
                          'feedback': fbCtrl.text.trim(),
                        });
                        if (ok) {
                          if (c.mounted) Navigator.of(c).pop();
                          message('感谢您的 $stars 星评价');
                        } else if (c.mounted) {
                          setModalState(() => busy = false);
                        }
                      },
              ),
            ],
          ),
        ),
      );
    } finally {
      fbCtrl.dispose();
    }
  }

  Future<void> startRepairProcessing(RowData r) async {
    final now = campusNow;
    String fmt(DateTime dt) =>
        '${day(dt)}T${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}:00+08:00';
    final opts = <String, String>{
      fmt(now.add(const Duration(hours: 2))): '约 2 小时后恢复',
      fmt(now.add(const Duration(hours: 4))): '约 4 小时后恢复',
      fmt(now.add(const Duration(hours: 8))): '约 8 小时后恢复',
      fmt(now.add(const Duration(hours: 24))): '约 24 小时后恢复',
    };
    final f = await form(
      '开始维修 · 设定预计恢复时间',
      [
        _Field(
          'expectedEnd',
          '预计恢复时间',
          initial: opts.keys.elementAt(1),
          options: opts,
        ),
      ],
      action: '确认开始处理',
    );
    if (f != null) {
      await submit(ApiPaths.adminRepair, {
        'id': r['id'],
        'status': '处理中',
        'expectedEnd': f['expectedEnd'],
      });
    }
  }

  Widget repairsPage() {
    final me = safeStr(data?['user']).toLowerCase();
    return section(
      canManageRepairs
          ? '报修工单管理'
          : (seesAllRepairs ? '全校报修工单' : '我的设施报修'),
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!signed)
            GlassEmptyState(
              icon: Icons.handyman_rounded,
              title: '登录后可提交设施报修工单',
              actionText: '立即登录',
              actionIcon: Icons.login_rounded,
              onAction: account,
            )
          else if (rows('repairs').isEmpty)
            GlassEmptyState(
              icon: Icons.verified_rounded,
              title: '当前暂无报修工单',
              actionText: '新建设施报修',
              actionIcon: Icons.add_rounded,
              onAction: newRepair,
            ),
          for (final r in rows('repairs').reversed)
            Builder(
              builder: (_) {
                final st = safeStr(r['status']);
                final exp = formatTimestamp(r['expectedEnd']);
                final cat = safeStr(r['category'], '其他');
                final urg = safeStr(r['urgency'], '一般');
                final hasPhoto = r['hasPhoto'] == true;
                final rating = safeInt(r['rating']).clamp(0, 5);
                final feedback = safeStr(r['feedback']);
                final owner = safeStr(r['owner']);
                final canRate =
                    st == '已完成' &&
                    rating == 0 &&
                    (admin || (me.isNotEmpty && owner.toLowerCase() == me));
                final locText = safeStr(r['room']).isEmpty
                    ? buildingName(safeStr(r['building']))
                    : roomName(safeStr(r['room']));

                return Container(
                  margin: const EdgeInsets.only(bottom: 10),
                  padding: const EdgeInsets.all(13),
                  decoration: BoxDecoration(
                    color: pal.inputFill,
                    borderRadius: BorderRadius.circular(HigTokens.rCard),
                    border: Border.all(color: pal.glassBorder),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        width: 38,
                        height: 38,
                        decoration: BoxDecoration(
                          color: pal.accentSoft,
                          borderRadius: BorderRadius.circular(11),
                        ),
                        alignment: Alignment.center,
                        child: Icon(
                          Icons.handyman_rounded,
                          size: 19,
                          color: pal.accent,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Wrap(
                              spacing: 6,
                              runSpacing: 4,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 7,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: pal.accentSoft,
                                    borderRadius: BorderRadius.circular(7),
                                  ),
                                  child: Text(
                                    cat,
                                    style: TextStyle(
                                      fontSize: HigTokens.footnote,
                                      fontWeight: FontWeight.w600,
                                      color: pal.ink,
                                    ),
                                  ),
                                ),
                                if (urg != '一般')
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 7,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: pal.busyColor.withValues(alpha: 0.14),
                                      borderRadius: BorderRadius.circular(7),
                                    ),
                                    child: Text(
                                      urg,
                                      style: TextStyle(
                                        fontSize: HigTokens.footnote,
                                        fontWeight: FontWeight.w700,
                                        color: pal.busyColor,
                                      ),
                                    ),
                                  ),
                                label(
                                  safeStr(r['note']),
                                  weight: FontWeight.w600,
                                ),
                              ],
                            ),
                            const SizedBox(height: 5),
                            label(
                              '$locText · $st'
                              '${st == '处理中' && exp.isNotEmpty ? ' · 预计恢复 $exp' : ''}'
                              ' · ${formatTimestamp(r['created'])} · $owner',
                              size: 13,
                              color: pal.muted,
                              tabularFigures: true,
                            ),
                            if (rating > 0) ...[
                              const SizedBox(height: 5),
                              label(
                                '${'★' * rating}${'☆' * (5 - rating)} ($rating/5)${feedback.isNotEmpty ? ' · $feedback' : ''}',
                                size: 13,
                                color: pal.ink,
                                weight: FontWeight.w600,
                              ),
                            ],
                            if (hasPhoto) ...[
                              const SizedBox(height: 8),
                              GlassButton(
                                compact: true,
                                icon: Icons.photo_outlined,
                                text: '查看现场照片',
                                onPressed: () => _loadAndPreviewRepairPhoto(
                                  safeStr(r['id']),
                                  '$locText · ${safeStr(r['note'])}',
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      if (canManageRepairs && st != '已完成')
                        GlassButton(
                          compact: true,
                          primary: true,
                          text: st == '待处理' ? '开始处理' : '标记完成',
                          onPressed: () {
                            if (st == '待处理') {
                              startRepairProcessing(r);
                            } else {
                              submit(ApiPaths.adminRepair, {
                                'id': r['id'],
                                'status': '已完成',
                              });
                            }
                          },
                        )
                      else if (canRate)
                        GlassButton(
                          compact: true,
                          icon: Icons.star_outline_rounded,
                          text: '评价',
                          onPressed: () => rateRepair(r),
                        ),
                    ],
                  ),
                );
              },
            ),
        ],
      ),
      action: signed
          ? GlassButton(
              primary: true,
              compact: true,
              icon: Icons.add_rounded,
              text: '新建报修',
              onPressed: newRepair,
            )
          : null,
    );
  }
}

class _AuthCaptchaDialog extends StatefulWidget {
  final _Campus campus;
  const _AuthCaptchaDialog({required this.campus});
  @override
  State<_AuthCaptchaDialog> createState() => _AuthCaptchaDialogState();
}

class _AuthCaptchaDialogState extends State<_AuthCaptchaDialog> {
  final _formKey = GlobalKey<FormState>();
  final _captchaCtrl = TextEditingController();
  bool isRegister = false;
  bool loadingCaptcha = true;
  bool submitting = false;
  int _captchaReqSeq = 0;
  String captchaId = '';
  Uint8List? captchaBytes;
  String errorText = '';

  String name = '';
  String password = '';
  bool showPassword = false;
  String realName = '';
  String code = '';
  String phone = '';
  late String classId = widget.campus.classes.isNotEmpty
      ? safeStr(widget.campus.classes.first['id'])
      : '';

  @override
  void initState() {
    super.initState();
    _loadCaptcha(clearError: true);
  }

  @override
  void dispose() {
    _captchaCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadCaptcha({bool clearError = false}) async {
    final seq = ++_captchaReqSeq;
    final previousId = captchaId;
    final purpose = isRegister ? 'register' : 'login';
    _captchaCtrl.clear();
    setState(() {
      loadingCaptcha = true;
      if (clearError) errorText = '';
    });
    try {
      final res = await widget.campus.api.captcha(
        purpose: purpose,
        replaceId: previousId,
      );
      if (!mounted || seq != _captchaReqSeq) return;
      final nextId = safeStr(res['id']);
      final b64 = safeStr(res['image']);
      Uint8List? decodedBytes;
      if (b64.isNotEmpty) {
        decodedBytes = base64Decode(b64);
      }
      setState(() {
        captchaId = nextId;
        captchaBytes = decodedBytes;
        loadingCaptcha = false;
      });
    } catch (e) {
      if (!mounted || seq != _captchaReqSeq) return;
      setState(() {
        captchaId = '';
        captchaBytes = null;
        loadingCaptcha = false;
        errorText = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  int _submitSeq = 0;

  String get _effectiveClassId {
    final ids = [for (final c in widget.campus.classes) safeStr(c['id'])];
    return ids.contains(classId) ? classId : (ids.isNotEmpty ? ids.first : '');
  }

  Future<void> _handleSubmit() async {
    if (!_formKey.currentState!.validate() || submitting) return;
    if (loadingCaptcha || captchaId.isEmpty) {
      setState(() => errorText = '验证码尚未加载完成，请稍候或点击图片刷新');
      return;
    }
    if (isRegister && _effectiveClassId.isEmpty) {
      setState(() => errorText = '当前暂无可选班级，请联系管理员');
      return;
    }
    final seq = ++_submitSeq;
    final submitReg = isRegister;
    setState(() {
      submitting = true;
      errorText = '';
    });
    try {
      if (!submitReg) {
        await widget.campus.api.send(ApiPaths.login, {
          'name': name,
          'password': password,
          'captchaId': captchaId,
          'captchaCode': _captchaCtrl.text.trim(),
        });
      } else {
        await widget.campus.api.send(ApiPaths.register, {
          'name': name,
          'password': password,
          'role': 'student',
          'realName': realName,
          'code': code,
          'phone': phone,
          'classId': _effectiveClassId,
          'captchaId': captchaId,
          'captchaCode': _captchaCtrl.text.trim(),
        });
      }
      final synced = await widget.campus.refresh();
      if (!mounted || seq != _submitSeq) return;
      if (synced && widget.campus.data?['user'] == null) {
        // The server accepted the credentials but the follow-up state is still anonymous,
        // typically because the browser/proxy dropped the session cookie.
        setState(() {
          submitting = false;
          errorText = '服务器已验证账号，但登录状态未能保存（Cookie 被浏览器或代理拦截），请检查浏览器 Cookie 设置后重试';
        });
        _loadCaptcha(clearError: false);
        return;
      }
      final signedAs = safeStr(widget.campus.data?['user']);
      if (synced && signedAs.toLowerCase() != name.trim().toLowerCase()) {
        // 刷新期间别处换了账号（另一窗口登录或登出），当前状态不属于刚提交的账号
        setState(() {
          submitting = false;
          errorText = '当前登录的是其他账号（$signedAs），请重新登录';
        });
        _loadCaptcha(clearError: false);
        return;
      }
      Navigator.of(context).pop(true);
      if (!synced) {
        widget.campus.message(
          submitReg
              ? '学生账号已注册，但加载校园数据失败，请手动刷新'
              : '账号验证已通过，但加载校园数据失败，请手动刷新',
        );
      } else if (widget.campus.api.sessionNotPersisted) {
        widget.campus.message('登录成功，但本机安全存储写入失败，重启应用后需重新登录');
      } else {
        widget.campus.message(submitReg ? '学生账户注册并登录成功' : '登录成功');
      }
    } catch (e) {
      if (!mounted || seq != _submitSeq) return;
      setState(() {
        submitting = false;
        errorText = e.toString().replaceFirst('Exception: ', '');
      });
      _loadCaptcha(clearError: false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = CampusPalette.of(context);
    final classMap = {
      for (final c in widget.campus.classes)
        safeStr(c['id']): safeStr(c['name']),
    };
    final effectiveClassId = _effectiveClassId;

    return PopScope(
      canPop: !submitting,
      child: GlassDialog(
        title: isRegister ? '注册学生账户' : '校园账户登录',
        maxWidth: 440,
        dismissible: !submitting,
        content: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AbsorbPointer(
                absorbing: submitting,
                child: Opacity(
                  opacity: submitting ? 0.55 : 1.0,
                  child: GlassSegmentedControl<bool>(
                    value: isRegister,
                    segments: const [
                      (false, '登录', Icons.login_rounded),
                      (true, '学生注册', Icons.person_add_alt_1_rounded),
                    ],
                    onChanged: (regMode) {
                      if (submitting) return;
                      setState(() {
                        isRegister = regMode;
                        errorText = '';
                      });
                      _loadCaptcha(clearError: true);
                    },
                  ),
                ),
              ),
              const SizedBox(height: 12),
              TextFormField(
                enabled: !submitting,
                decoration: const InputDecoration(
                  labelText: '登录账号',
                  prefixIcon: Icon(Icons.person_outline_rounded),
                ),
                onChanged: (v) => name = v.trim(),
                validator: (v) =>
                    (v == null || v.trim().length < 2 || v.trim().length > 32)
                    ? '请输入 2 至 32 位账号'
                    : null,
              ),
              const SizedBox(height: 12),
              TextFormField(
                enabled: !submitting,
                obscureText: !showPassword,
                decoration: InputDecoration(
                  labelText: '密码',
                  prefixIcon: const Icon(Icons.lock_outline_rounded),
                  suffixIcon: IconButton(
                    tooltip: showPassword ? '隐藏密码' : '显示密码',
                    icon: Icon(
                      showPassword
                          ? Icons.visibility_off_outlined
                          : Icons.visibility_outlined,
                      size: 20,
                    ),
                    onPressed: () =>
                        setState(() => showPassword = !showPassword),
                  ),
                ),
                onChanged: (v) => password = v,
                validator: (v) {
                  if (v == null || v.isEmpty) return '请输入密码';
                  if (isRegister) return passwordRuleError(v);
                  return null;
                },
              ),
              if (isRegister) ...[
                const SizedBox(height: 12),
                TextFormField(
                  enabled: !submitting,
                  decoration: const InputDecoration(labelText: '真实姓名'),
                  onChanged: (v) => realName = v.trim(),
                  validator: (v) => personNameError(v ?? ''),
                ),
                const SizedBox(height: 12),
                TextFormField(
                  enabled: !submitting,
                  decoration: const InputDecoration(labelText: '学号'),
                  onChanged: (v) => code = v.trim(),
                  validator: (v) =>
                      (v == null || v.trim().length < 2) ? '请填写有效学号' : null,
                ),
                const SizedBox(height: 12),
                TextFormField(
                  enabled: !submitting,
                  decoration: const InputDecoration(labelText: '手机号'),
                  onChanged: (v) => phone = v.trim(),
                  validator: (v) => mainlandMobileError(v ?? ''),
                ),
                const SizedBox(height: 12),
                if (classMap.isNotEmpty)
                  AbsorbPointer(
                    absorbing: submitting,
                    child: GlassSelectField(
                      title: '所属班级',
                      value: effectiveClassId,
                      choices: classMap,
                      expanded: true,
                      showLabelCaption: true,
                      onChanged: (v) => setState(() => classId = v),
                    ),
                  )
                else
                  Text(
                    '正在加载班级目录，请稍后重试…',
                    style: TextStyle(color: p.warnColor, fontSize: 13.5),
                  ),
              ],
              const SizedBox(height: 12),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: TextFormField(
                      controller: _captchaCtrl,
                      enabled: !submitting,
                      maxLength: 4,
                      textCapitalization: TextCapitalization.characters,
                      decoration: const InputDecoration(
                        labelText: '图形验证码',
                        counterText: '',
                        prefixIcon: Icon(Icons.verified_user_outlined),
                      ),
                      validator: (v) => (v == null || v.trim().length != 4)
                          ? '请输入 4 位验证码'
                          : null,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Tooltip(
                    message: '点击更换图形验证码',
                    child: InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: submitting
                          ? null
                          : () => _loadCaptcha(clearError: true),
                      child: Container(
                        width: 138,
                        height: 48,
                        decoration: BoxDecoration(
                          color: p.inputFill,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: p.glassBorder),
                        ),
                        clipBehavior: Clip.antiAlias,
                        alignment: Alignment.center,
                        child: loadingCaptcha
                            ? SizedBox(
                                width: 20,
                                height: 20,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: p.ink,
                                ),
                              )
                            : captchaBytes != null
                            ? Image.memory(
                                captchaBytes!,
                                width: 136,
                                height: 46,
                                fit: BoxFit.cover,
                                gaplessPlayback: true,
                                errorBuilder: (_, __, ___) => Icon(
                                  Icons.broken_image_outlined,
                                  color: p.muted,
                                ),
                              )
                            : Icon(Icons.refresh_rounded, color: p.muted),
                      ),
                    ),
                  ),
                ],
              ),
              if (errorText.isNotEmpty) ...[
                const SizedBox(height: 10),
                Text(
                  errorText,
                  style: TextStyle(
                    fontSize: HigTokens.subhead,
                    fontWeight: FontWeight.w600,
                    color: p.busyColor,
                  ),
                ),
              ],
            ],
          ),
        ),
        actions: [
          GlassButton(
            text: '取消',
            onPressed: submitting
                ? null
                : () => Navigator.of(context).pop(false),
          ),
          GlassButton(
            primary: true,
            icon: submitting ? null : Icons.arrow_forward_rounded,
            text: submitting ? '验证中…' : (isRegister ? '完成注册并登录' : '登录'),
            onPressed: submitting ? null : _handleSubmit,
          ),
        ],
      ),
    );
  }
}
