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
    if (!signed || isPendingAccount) return;
    final meName = safeStr(data?['user']);
    final meCode = safeStr(data?['code']);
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
            admin ? '新密码（管理员至少 10 位字母+数字）' : '新密码（至少 8 位字母+数字）',
            initial: draft['newPassword'] ?? '',
            hidden: true,
            preserveWhitespace: true,
            maxLength: 128,
            validate: (v) => strongPasswordRuleError(
              v,
              isAdmin: admin,
              accountName: meName,
              userCode: meCode,
            ),
          ),
          _Field(
            'confirmPassword',
            '确认新密码（再次输入核对）',
            initial: draft['confirmPassword'] ?? '',
            hidden: true,
            preserveWhitespace: true,
            maxLength: 128,
            validate: (v) => v.isEmpty ? '请再次输入新密码确认' : null,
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
      if ((f['newPassword'] ?? '') != (f['confirmPassword'] ?? '')) {
        message('两次输入的新密码不一致，请重新核对');
        draft = f;
        continue;
      }
      if (await submit(ApiPaths.password, f)) {
        // 刷新失败时本地仍是「须改密」，这里直接清掉，避免改完还被反复拦截
        final cur = data;
        if (cur != null && cur['mustChangePassword'] == true) {
          updateView(() => data = {...cur, 'mustChangePassword': false});
        }
        message('密码已修改（其他已登录终端已同步下线）');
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
    if (!signed || isPendingAccount) return;
    final curReal = safeStr(data?['realName']);
    final curPhone = safeStr(data?['phone']);
    final f = await form(
      '编辑个人资料',
      [
        _Field(
          'realName',
          admin ? '真实姓名' : '真实姓名（修改后将提交班主任/院系审核生效）',
          initial: curReal,
          maxLength: 64,
          validate: personNameError,
        ),
        _Field(
          'reason',
          '改名原因说明（修改姓名时选填）',
          initial: '',
          optional: true,
          maxLength: 200,
        ),
        _Field(
          'phone',
          '手机号',
          initial: curPhone,
          optional: true,
          maxLength: 11,
          validate: (v) => mainlandMobileError(v, optional: true),
        ),
        _Field(
          'currentPassword',
          '当前登录密码（修改绑定手机号时必填核验）',
          initial: '',
          optional: true,
          hidden: true,
          preserveWhitespace: true,
        ),
      ],
    );
    if (f == null) return;
    final nextPhone = safeStr(f['phone']).trim();
    if (nextPhone != curPhone && safeStr(f['currentPassword']).isEmpty) {
      message('修改绑定手机号须填写当前登录密码完成身份核验');
      return;
    }
    final res = await submitForResult(ApiPaths.profile, f);
    if (res != null) {
      final serverMsg = safeStr(res['message']);
      message(serverMsg.isNotEmpty ? serverMsg : '个人资料已更新');
    }
  }

  /// C1: 待核验学生（Status=pending）专属审核状态页弹窗。
  Future<void> openPendingRegistrationStatusModal() async {
    if (!mounted || !isPendingAccount) return;
    final rawRev = data?['pendingRegistration'];
    final rev = rawRev is Map ? Map<String, dynamic>.from(rawRev) : const <String, dynamic>{};
    final isDispute = rev['isDispute'] == true;
    await showGlassModal<void>(
      builder: (c) => GlassDialog(
        maxWidth: 480,
        title: '学生注册身份核验进度',
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: pal.warnColor.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(HigTokens.rControl),
                border: Border.all(color: pal.warnColor.withValues(alpha: 0.4)),
              ),
              child: label(
                isDispute
                    ? '学号冲突申诉核验中：系统检测到您申报的学号已被其他账号认领，已转入人工申诉核验队列（原账号正常使用不受影响）。'
                    : '等待身份核验审核：您的自助注册申请已送达所属院系/管理员审核队列。审核通过前仅可浏览公开校园地图与本状态页。',
                size: 13.5,
                color: pal.warnColor,
                weight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 12),
            label('• 登录账号：${safeStr(data?['user'])}', size: 13.5),
            label('• 申报姓名：${safeStr(data?['realName'])}', size: 13.5),
            label('• 申报学号：${safeStr(rev['declaredCode'], '--')}', size: 13.5),
            label('• 申报班级：${safeStr(rev['declaredClassName'], '--')}', size: 13.5),
            if (safeStr(rev['created']).isNotEmpty)
              label('• 提交时间：${formatTimestamp(rev['created'])}', size: 13.5, color: pal.muted),
          ],
        ),
        actions: [
          GlassButton(
            text: '退出登录',
            onPressed: () async {
              Navigator.of(c).pop();
              await logout();
            },
          ),
          GlassButton(
            text: '刷新审核状态',
            onPressed: () async {
              Navigator.of(c).pop();
              final ok = await refresh();
              if (!mounted) return;
              if (!isPendingAccount && signed) {
                message('审核已通过，完整校园功能已为您开启');
              } else {
                message(ok ? '已同步最新状态：仍在等待管理员核验' : '状态刷新失败，请稍后重试');
              }
            },
          ),
          GlassButton(
            primary: true,
            text: '知道了',
            onPressed: () => Navigator.of(c).pop(),
          ),
        ],
      ),
    );
  }

  /// C3: 多端可枚举设备会话弹窗（支持单台设备下线与退出全部设备）。
  Future<void> openActiveDevicesModal() async {
    if (!signed) return;
    bool loading = true;
    bool busy = false;
    String errMsg = '';
    List<RowData> sessions = const [];
    int sessionDays = 30;
    bool booted = false;

    Future<void> loadSessions(void Function(VoidCallback) setM) async {
      setM(() {
        loading = true;
        errMsg = '';
      });
      try {
        final res = await api.session();
        final raw = res['sessions'];
        setM(() {
          sessionDays = safeInt(res['sessionDays'], 30);
          sessions = raw is List
              ? [for (final s in raw.whereType<Map>()) Map<String, dynamic>.from(s)]
              : const [];
          loading = false;
        });
      } catch (e) {
        setM(() {
          errMsg = e.toString().replaceFirst('Exception: ', '');
          loading = false;
        });
      }
    }

    await showGlassModal<void>(
      builder: (ctx) => StatefulBuilder(
        builder: (c, setModalState) {
          if (!booted) {
            booted = true;
            WidgetsBinding.instance.addPostFrameCallback(
              (_) => loadSessions((fn) {
                if (c.mounted) setModalState(fn);
              }),
            );
          }
          return GlassDialog(
            maxWidth: 540,
            title: '在线登录设备管理',
            content: loading
                ? const Padding(
                    padding: EdgeInsets.all(24),
                    child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
                  )
                : errMsg.isNotEmpty
                ? label(errMsg, color: pal.busyColor)
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      label(
                        '当前会话有效期策略：$sessionDays 天${admin ? '（系统管理员强化安全策略）' : '（滑动续期）'}。踢出其他终端不会影响当前设备登录态。',
                        size: HigTokens.footnote,
                        color: pal.muted,
                      ),
                      const SizedBox(height: 10),
                      if (sessions.isEmpty)
                        label('当前未记录其他活跃会话', size: 13.5, color: pal.muted)
                      else
                        for (final s in sessions)
                          Builder(
                            builder: (_) {
                              final sid = safeStr(s['id']);
                              final isCur = s['isCurrent'] == true;
                              return Container(
                                margin: const EdgeInsets.only(bottom: 8),
                                padding: const EdgeInsets.all(12),
                                decoration: BoxDecoration(
                                  color: isCur ? pal.cardFill : pal.inputFill,
                                  borderRadius: BorderRadius.circular(HigTokens.rControl),
                                  border: Border.all(
                                    color: isCur
                                        ? pal.accent.withValues(alpha: 0.4)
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
                                            '${safeStr(s['deviceLabel'], '登录终端')}${isCur ? ' [当前设备]' : ''}',
                                            weight: FontWeight.w700,
                                            size: 13.5,
                                          ),
                                          const SizedBox(height: 2),
                                          label(
                                            'IP：${safeStr(s['ipAddress'], '--')} · 最近活跃：${formatTimestamp(s['lastSeenAt'])}',
                                            size: HigTokens.footnote,
                                            color: pal.muted,
                                            tabularFigures: true,
                                          ),
                                        ],
                                      ),
                                    ),
                                    if (!isCur)
                                      GlassButton(
                                        compact: true,
                                        text: '下线此设备',
                                        onPressed: busy
                                            ? null
                                            : () async {
                                                setModalState(() => busy = true);
                                                try {
                                                  await api.send(ApiPaths.logout, {
                                                    'sessionId': sid,
                                                  });
                                                  message('已将该设备强制下线');
                                                  await loadSessions((fn) {
                                                    if (c.mounted) setModalState(fn);
                                                  });
                                                } catch (e) {
                                                  message(e.toString().replaceFirst('Exception: ', ''));
                                                } finally {
                                                  if (c.mounted) setModalState(() => busy = false);
                                                }
                                              },
                                      ),
                                  ],
                                ),
                              );
                            },
                          ),
                    ],
                  ),
            actions: [
              GlassButton(
                text: '退出全部设备',
                onPressed: busy
                    ? null
                    : () async {
                        final ok = await confirmAction(
                          title: '确认退出全部登录设备',
                          body: '将立即吊销包括当前设备在内的所有在线终端会话，确定继续吗？',
                          confirmText: '退出全部设备',
                        );
                        if (!ok || !c.mounted) return;
                        Navigator.of(c).pop();
                        try {
                          await api.send(ApiPaths.logout, {'allDevices': true});
                        } catch (_) {}
                        try {
                          await api.clearLocalSession();
                        } catch (_) {}
                        _clearLocalAuthView();
                        await refresh();
                        message('已退出全部登录设备');
                      },
              ),
              GlassButton(
                primary: true,
                text: '关闭',
                onPressed: () => Navigator.of(c).pop(),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> createManagedUser() async {
    final isGlobal = hasGlobalGrant('account:manage');
    final allowedDepts = grantedDepartmentIdsFor('account:manage');
    final allowedClasses = classes.where((c) {
      if (safeInt(c['active'], 1) != 1) return false;
      if (isGlobal) return true;
      return allowedDepts.contains(safeStr(c['departmentId']).toLowerCase());
    }).toList();
    final classOpts = {
      '': '不分配',
      for (final c in allowedClasses)
        safeStr(c['id']): '${safeStr(c['name'])}（${classDepartmentName(c)}）',
    };
    final deptChoices = {
      if (isGlobal) '': '暂不指定院系',
      for (final d in assignableDepartments)
        if (isGlobal || allowedDepts.contains(safeStr(d['id']).toLowerCase()))
          safeStr(d['id']): '${safeStr(d['name'])}（${safeStr(d['code'])}）',
    };
    final roleChoices = isGlobal
        ? const {
            'teacher': '教师',
            'student': '学生',
            'dept_admin': '院系管理员',
            'maintainer': '维修专员',
            'observer': '只读观察员',
            'admin': '系统管理员',
          }
        : const {
            'teacher': '教师',
            'student': '学生',
          };
    var draft = const <String, String>{};
    while (true) {
      final f = await form(
        isGlobal ? '创建校园账号' : '创建本院师生账号',
        [
          _Field('name', '登录账号', initial: draft['name'] ?? '', minLength: 2, maxLength: 32),
          _Field(
            'password',
            '初始密码（至少 8 位字母+数字，管理员至少 10 位）',
            initial: draft['password'] ?? '',
            hidden: true,
            preserveWhitespace: true,
            maxLength: 128,
            validate: (v) => strongPasswordRuleError(
              v,
              isAdmin: (draft['role'] ?? '') == 'admin',
            ),
          ),
          _Field(
            'role',
            '账号角色',
            initial: roleChoices.containsKey(draft['role']) ? draft['role']! : 'teacher',
            options: roleChoices,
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
                (allowedClasses.isNotEmpty ? safeStr(allowedClasses.first['id']) : ''),
            options: classOpts,
            optional: true,
          ),
          _Field(
            'departmentId',
            isGlobal
                ? '教职工归属院系（非学生可选，多院系可在用户管理追加）'
                : '教师归属院系（限本院管理范围）',
            initial: draft['departmentId'] ??
                (deptChoices.isNotEmpty ? deptChoices.keys.first : ''),
            options: deptChoices,
            optional: isGlobal,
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
        messageAfterSubmit('账号已创建（首次登录将要求修改初始密码）');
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
                      final rawGrants = user['permissionGrants'];
                      final manualCnt = rawGrants is List
                          ? rawGrants.where((g) => g is Map && g['source'] == 'manual' && g['deny'] != true && g['active'] == true).length
                          : 0;
                      final denyCnt = rawGrants is List
                          ? rawGrants.where((g) => g is Map && g['deny'] == true && g['expired'] != true).length
                          : 0;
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
                            if (manualCnt > 0) '自定义授权:$manualCnt项',
                            if (denyCnt > 0) '已禁用预设:$denyCnt项',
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
          if (admin)
            GlassButton(
              icon: Icons.account_tree_outlined,
              text: '院系建制',
              onPressed: () {
                Navigator.pop(c);
                manageDepartments();
              },
            ),
          if (hasPermission('account:import') || hasPermission('account:review'))
            GlassButton(
              icon: Icons.badge_outlined,
              text: '学籍白名单',
              onPressed: () {
                Navigator.pop(c);
                openStudentRosterModal();
              },
            ),
          if (hasPermission('account:import'))
            GlassButton(
              icon: Icons.group_add_rounded,
              text: '批量注册师生',
              onPressed: () {
                Navigator.pop(c);
                openBatchUserImportModal();
              },
            ),
          if (hasPermission('account:manage'))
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
    final isGlobal = hasGlobalGrant('account:manage');
    final allowedDepts = grantedDepartmentIdsFor('account:manage');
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
    final roleChoices = isGlobal || isSelf
        ? const {
            'student': '学生',
            'teacher': '教师',
            'dept_admin': '院系管理员',
            'maintainer': '维修专员',
            'observer': '只读观察员',
            'admin': '系统管理员',
          }
        : const {
            'student': '学生',
            'teacher': '教师',
          };
    final activeClasses = classes.where((cl) {
      if (safeInt(cl['active'], 1) != 1) return false;
      if (isGlobal) return true;
      return allowedDepts.contains(safeStr(cl['departmentId']).toLowerCase());
    }).toList();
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
    final visibleDepts = assignableDepartments
        .where((d) => isGlobal || allowedDepts.contains(safeStr(d['id']).toLowerCase()))
        .toList();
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
                    if (!isSelf && curStatus == 'pending' && hasPermission('account:review'))
                      Wrap(
                        spacing: 6,
                        children: [
                          GlassButton(
                            compact: true,
                            primary: true,
                            text: '核准开通',
                            onPressed: busy
                                ? null
                                : () async {
                                    Navigator.pop(c);
                                    if (await submit(ApiPaths.adminUserStatus, {
                                      'name': targetName,
                                      'status': 'active',
                                    })) {
                                      messageAfterSubmit('已核准开通学生账号 $targetName');
                                    }
                                  },
                          ),
                          GlassButton(
                            compact: true,
                            text: '驳回',
                            onPressed: busy
                                ? null
                                : () async {
                                    Navigator.pop(c);
                                    if (await submit(ApiPaths.adminUserStatus, {
                                      'name': targetName,
                                      'status': 'rejected',
                                      'reason': '身份核验未通过',
                                    })) {
                                      messageAfterSubmit('已驳回注册申请 $targetName');
                                    }
                                  },
                          ),
                        ],
                      )
                    else if (!isSelf && curStatus != 'archived' && curStatus != 'rejected' && hasPermission('account:disable'))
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
              if (chosen['credentialStatus'] is Map) ...[
                const SizedBox(height: 8),
                Builder(
                  builder: (_) {
                    final cs = Map<String, dynamic>.from(chosen['credentialStatus'] as Map);
                    final isExp = cs['expired'] == true;
                    final activated = safeStr(cs['activatedAt']).isNotEmpty;
                    return Container(
                      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
                      decoration: BoxDecoration(
                        color: isExp
                            ? pal.busyColor.withValues(alpha: 0.12)
                            : pal.inputFill,
                        borderRadius: BorderRadius.circular(HigTokens.rControl),
                        border: Border.all(
                          color: isExp
                              ? pal.busyColor.withValues(alpha: 0.4)
                              : pal.glassBorder,
                        ),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: label(
                              activated
                                  ? '凭证状态：已由本人改密激活（${formatTimestamp(cs['activatedAt'])}）'
                                  : isExp
                                      ? '凭证状态：初始/临时激活码已过期（到期 ${formatTimestamp(cs['expiresAt'])}）'
                                      : '凭证状态：待首次改密激活（有效期至 ${formatTimestamp(cs['expiresAt'])}'
                                          '${safeStr(cs['exportedAt']).isNotEmpty ? ' · 已导出CSV' : ''}）',
                              size: HigTokens.footnote,
                              color: isExp ? pal.busyColor : pal.muted,
                            ),
                          ),
                          if (!activated && hasPermission('account:reset-password') && (admin || !isSelf))
                            GlassButton(
                              compact: true,
                              primary: isExp,
                              text: '重发激活码',
                              onPressed: busy
                                  ? null
                                  : () async {
                                      Navigator.pop(c);
                                      final res = await submitForResult(
                                        ApiPaths.adminUserResetPassword,
                                        {
                                          'name': targetName,
                                          'reissueInitial': true,
                                          'verificationMethod': '重发初始激活凭证',
                                        },
                                      );
                                      if (res == null) return;
                                      if (res['pendingConfirmation'] == true) {
                                        messageAfterSubmit('已提交重发管理员凭证双人复核申请');
                                        return;
                                      }
                                      final pwd = safeStr(res['temporaryPassword']);
                                      await showOneTimeTemporaryPasswordModal(targetName, pwd);
                                    },
                            ),
                        ],
                      ),
                    );
                  },
                ),
              ],
              const SizedBox(height: 12),
              GlassSelectField(
                title: isSelf ? '账号角色（当前登录账号不可自改角色）' : '账号角色',
                value: roleChoices.containsKey(pickedRole) ? pickedRole : roleChoices.keys.first,
                expanded: true,
                showLabelCaption: true,
                choices: roleChoices,
                onChanged: isSelf || !hasPermission('account:manage')
                    ? (_) {}
                    : (v) => setModalState(() => pickedRole = v),
              ),
              if (pickedRole == 'student') ...[
                const SizedBox(height: 10),
                if (classOpts.isEmpty)
                  label('暂无可分配的在用班级，请先前往班级管理创建班级', size: 13.5, color: pal.busyColor)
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
                if (visibleDepts.isEmpty)
                  label('暂无可指派的在用院系', size: 13, color: pal.warnColor)
                else
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final d in visibleDepts)
                        FilterChip(
                          label: Text('${safeStr(d['name'])}（${safeStr(d['code'])}）'),
                          selected: pickedDeptIds.any(
                            (x) => x.toLowerCase() == safeStr(d['id']).toLowerCase(),
                          ),
                          onSelected: isSelf
                              ? null
                              : (sel) => setModalState(() {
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
                  if (hasPermission('account:manage') && curStatus != 'archived')
                    GlassButton(
                      compact: true,
                      icon: Icons.badge_outlined,
                      text: '资料纠错',
                      onPressed: busy
                          ? null
                          : () {
                              Navigator.pop(c);
                              _correctManagedUserProfileModal(chosen);
                            },
                    ),
                  if (!isSelf && hasPermission('permission:grant') && curStatus != 'archived')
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
                  if (hasPermission('account:reset-password') && (admin || !isSelf) && curStatus == 'active')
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
                  if (!isSelf && curStatus != 'archived' && hasPermission('account:disable'))
                    GlassButton(
                      compact: true,
                      icon: Icons.archive_outlined,
                      text: '归档注销',
                      onPressed: busy
                          ? null
                          : () async {
                              Navigator.pop(c);
                              await _archiveUserWithPreview(chosen);
                            },
                    ),
                  if (admin && !isSelf)
                    GlassButton(
                      compact: true,
                      icon: Icons.delete_outline_rounded,
                      text: '物理删除测试号',
                      onPressed: busy
                          ? null
                          : () async {
                              Navigator.pop(c);
                              await _physicalDeleteUserWithPreview(chosen);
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
            if (!isSelf && hasPermission('account:manage'))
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
                          messageAfterSubmit('已更新「$targetName」的角色与院系/班级归属');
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
                          messageAfterSubmit('已停用账号 $targetName（原有角色与归属已完整保留）');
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

  Future<void> showOneTimeTemporaryPasswordModal(
    String targetName,
    String tempPwd,
  ) async {
    if (!mounted || tempPwd.isEmpty) return;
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

  Future<void> _resetManagedUserPassword(RowData chosen) async {
    final targetName = safeStr(chosen['name']);
    final f = await form(
      '重置密码核验 · $targetName（${safeStr(chosen['realName'])}）',
      const [
        _Field(
          'verificationMethod',
          '身份核验方式（记入安全审计）',
          initial: '当面证件核验',
          options: {
            '当面证件核验': '当面证件核验（学生证/工牌/身份证）',
            '班主任确认': '班主任核实确认',
            '辅导员确认': '院系辅导员核实确认',
            '其他线下核验': '其他线下渠道核验',
          },
        ),
        _Field(
          'reason',
          '重置原因备注（选填）',
          initial: '',
          optional: true,
          maxLength: 200,
        ),
      ],
      action: '确认重置密码',
    );
    if (f == null) return;
    final res = await submitForResult(ApiPaths.adminUserResetPassword, {
      'name': targetName,
      'verificationMethod': safeStr(f['verificationMethod'], '当面证件核验'),
      'reason': safeStr(f['reason']).trim(),
    });
    if (res == null) return;
    if (res['pendingConfirmation'] == true) {
      messageAfterSubmit('已提交重置管理员密码双人复核申请');
      return;
    }
    final tempPwd = safeStr(res['temporaryPassword'], safeStr(res['tempPassword']));
    await showOneTimeTemporaryPasswordModal(targetName, tempPwd);
  }

  /// C7: 管理员/院系管理员资料纠错弹窗（姓名/学工号查重入审计/手机号/学生转班联动通知）。
  Future<void> _correctManagedUserProfileModal(RowData chosen) async {
    final targetName = safeStr(chosen['name']);
    final role = safeStr(chosen['role'], 'student');
    final isGlobal = hasGlobalGrant('account:manage');
    final allowedDepts = grantedDepartmentIdsFor('account:manage');
    final allowedClasses = classes.where((cl) {
      if (safeInt(cl['active'], 1) != 1) return false;
      if (isGlobal) return true;
      return allowedDepts.contains(safeStr(cl['departmentId']).toLowerCase());
    }).toList();
    final classOpts = {
      for (final cl in allowedClasses)
        safeStr(cl['id']): '${safeStr(cl['name'])}（${classDepartmentName(cl)}）',
    };
    final curCid = safeStr(chosen['classId']);
    if (curCid.isNotEmpty && !classOpts.containsKey(curCid)) {
      classOpts[curCid] = className(curCid);
    }

    final f = await form(
      '资料纠错 · $targetName',
      [
        _Field(
          'realName',
          '真实姓名（纠错后自动同步任课/公告展示名）',
          initial: safeStr(chosen['realName']),
          maxLength: 64,
          validate: personNameError,
        ),
        _Field(
          'code',
          role == 'student' ? '学号（唯一查重，旧→新记入审计）' : '工号（唯一查重，旧→新记入审计）',
          initial: safeStr(chosen['code']),
          minLength: 2,
          maxLength: 64,
        ),
        if (role == 'student' && classOpts.isNotEmpty)
          _Field(
            'classId',
            '学生所属班级（换班自动重算院系并通知新旧班主任）',
            initial: classOpts.containsKey(curCid) ? curCid : classOpts.keys.first,
            options: classOpts,
          ),
        _Field(
          'phone',
          '绑定手机号',
          initial: safeStr(chosen['phone']),
          optional: true,
          maxLength: 11,
          validate: (v) => mainlandMobileError(v, optional: true),
        ),
        _Field(
          'reason',
          '纠错说明（记入审计，选填）',
          initial: '',
          optional: true,
          maxLength: 200,
        ),
      ],
      action: '保存资料纠错',
    );
    if (f == null) return;
    if (await submit(ApiPaths.adminUserProfile, {
      'name': targetName,
      'realName': safeStr(f['realName']).trim(),
      'code': safeStr(f['code']).trim(),
      'phone': safeStr(f['phone']).trim(),
      if (role == 'student' && safeStr(f['classId']).isNotEmpty)
        'classId': safeStr(f['classId']).trim(),
      'reason': safeStr(f['reason']).trim(),
    })) {
      messageAfterSubmit('已完成账号「$targetName」资料纠错');
    }
  }

  /// C6: 归档注销预览弹窗（个人信息匿名化，不可登录，历史统计完整保留）。
  Future<void> _archiveUserWithPreview(RowData chosen) async {
    final targetName = safeStr(chosen['name']);
    final targetReal = safeStr(chosen['realName'], targetName);
    RowData preview = const {};
    try {
      preview = await api.send(ApiPaths.adminUserStatus, {
        'name': targetName,
        'status': 'archived',
        'previewOnly': true,
      });
    } catch (e) {
      message(e.toString().replaceFirst('Exception: ', ''));
      return;
    }
    if (!mounted) return;
    final reasonCtrl = TextEditingController();
    bool busy = false;
    try {
      await showGlassModal<void>(
        builder: (ctx) => StatefulBuilder(
          builder: (c, setModalState) => GlassDialog(
            maxWidth: 480,
            title: '归档注销账号 · $targetReal（$targetName）',
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                label(
                  '归档注销用于离校/离职账号的正式退出：姓名匿名化为「已归档用户」，清空手机号并释放学工号，永久禁止登录，同时完整保留历史统计与业务单据引用（共 ${safeInt(preview['totalHistory'])} 条）。',
                  size: 13.5,
                  color: pal.warnColor,
                ),
                const SizedBox(height: 8),
                label('• 将自动取消未来生效/待审预约：${safeInt(preview['futureBookings'])} 条', size: 13.5),
                label('• 将自动取消排队中候补：${safeInt(preview['activeWaitlists'])} 条', size: 13.5),
                const SizedBox(height: 10),
                TextField(
                  controller: reasonCtrl,
                  maxLength: 200,
                  decoration: const InputDecoration(
                    labelText: '归档注销原因（如：毕业注销 / 离职归档，选填）',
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
                text: busy ? '归档中…' : '确认归档注销',
                onPressed: busy
                    ? null
                    : () async {
                        setModalState(() => busy = true);
                        final ok = await submit(ApiPaths.adminUserStatus, {
                          'name': targetName,
                          'status': 'archived',
                          'reason': reasonCtrl.text.trim(),
                        });
                        if (!c.mounted) return;
                        setModalState(() => busy = false);
                        if (ok) {
                          Navigator.pop(c);
                          messageAfterSubmit('账号 $targetName 已完成归档注销与个人信息匿名化');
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

  /// C6: 物理删除连带条数预览与输入账号名二次确认（有业务历史记录时强制引导归档注销）。
  Future<void> _physicalDeleteUserWithPreview(RowData chosen) async {
    final targetName = safeStr(chosen['name']);
    final targetReal = safeStr(chosen['realName'], targetName);
    RowData preview = const {};
    try {
      preview = await api.send(ApiPaths.adminUserDelete, {
        'id': targetName,
        'previewOnly': true,
      });
    } catch (e) {
      message(e.toString().replaceFirst('Exception: ', ''));
      return;
    }
    if (!mounted) return;
    final canDelete = preview['canPhysicalDelete'] == true;
    final confirmCtrl = TextEditingController();
    bool busy = false;
    try {
      await showGlassModal<void>(
        builder: (ctx) => StatefulBuilder(
          builder: (c, setModalState) => GlassDialog(
            maxWidth: 480,
            title: '物理删除预览 · $targetReal（$targetName）',
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                label(
                  '关联历史记录统计：课程 ${safeInt(preview['taughtCourses'])} 门 · 预约 ${safeInt(preview['totalBookings'])} 条 · 候补 ${safeInt(preview['totalWaitlists'])} 条 · 报修 ${safeInt(preview['totalRepairs'])} 条 · 公告 ${safeInt(preview['authoredAnnouncements'])} 条',
                  size: 13.5,
                ),
                const SizedBox(height: 10),
                if (!canDelete)
                  label(
                    '该账号已产生 ${safeInt(preview['totalBusinessRecords'])} 条业务历史记录，系统禁止物理删除以防篡改统计与审计；请点击下方「改用归档注销」。',
                    size: 13.5,
                    color: pal.busyColor,
                    weight: FontWeight.w600,
                  )
                else ...[
                  label(
                    '该账号无任何历史业务记录（可作为误建测试号物理清理）。请输入登录账号名「$targetName」确认删除：',
                    size: 13.5,
                    color: pal.muted,
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: confirmCtrl,
                    onChanged: (_) => setModalState(() {}),
                    decoration: InputDecoration(
                      labelText: '输入 $targetName 以确认物理删除',
                    ),
                  ),
                ],
              ],
            ),
            actions: [
              GlassButton(
                text: '取消',
                onPressed: busy ? null : () => Navigator.pop(c),
              ),
              if (!canDelete)
                GlassButton(
                  primary: true,
                  text: '改用归档注销',
                  onPressed: () {
                    Navigator.pop(c);
                    _archiveUserWithPreview(chosen);
                  },
                )
              else
                GlassButton(
                  primary: true,
                  text: busy ? '提交中…' : '确认物理删除',
                  onPressed: busy ||
                          confirmCtrl.text.trim().toLowerCase() !=
                              targetName.toLowerCase()
                      ? null
                      : () async {
                          setModalState(() => busy = true);
                          final ok = await submit(ApiPaths.adminUserDelete, {
                            'id': targetName,
                            'confirmName': confirmCtrl.text.trim(),
                          });
                          if (!c.mounted) return;
                          setModalState(() => busy = false);
                          if (ok) {
                            Navigator.pop(c);
                            messageAfterSubmit('已删除无业务记录测试账号 $targetName');
                          }
                        },
                ),
            ],
          ),
        ),
      );
    } finally {
      disposeAfterModal([confirmCtrl]);
    }
  }

  /// C1: 学籍白名单管理弹窗（支持按 CSV 行批量录入 `学号,姓名,班级` 与单条移除；已认领账号从 `Users.Code` 单一真源派生展示）。
  Future<void> openStudentRosterModal() async {
    final csvCtrl = TextEditingController();
    bool busy = false;
    String errMsg = '';
    const sample = '# 学号,真实姓名,班级编号或名称\n2024101,赵敏,cs2401\n2024102,周芷若,计算机2401班';

    try {
      await showGlassModal<void>(
        builder: (ctx) => StatefulBuilder(
          builder: (c, setModalState) {
            final rosters = studentRosters;
            return GlassDialog(
              maxWidth: 620,
              title: '官方学籍白名单（自助注册自动核验）',
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  label(
                    '学生自助注册时，若「学号 + 姓名」与白名单完全匹配且学号未被占用，将自动开通并绑定白名单指定班级；不匹配则进入人工审核队列。',
                    size: HigTokens.footnote,
                    color: pal.muted,
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: csvCtrl,
                    maxLines: 4,
                    style: const TextStyle(fontSize: 13.5, fontFamily: 'monospace'),
                    decoration: const InputDecoration(
                      labelText: '批量添加/更新白名单（每行：学号,姓名,班级）',
                      hintText: sample,
                      alignLabelWithHint: true,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerRight,
                    child: GlassButton(
                      compact: true,
                      primary: true,
                      icon: Icons.playlist_add_check_rounded,
                      text: busy ? '导入中…' : '导入白名单',
                      onPressed: busy
                          ? null
                          : () async {
                              final items = <RowData>[];
                              final lines = csvCtrl.text.split(RegExp(r'\r?\n'));
                              for (int i = 0; i < lines.length; i++) {
                                final line = lines[i].trim();
                                if (line.isEmpty || line.startsWith('#')) continue;
                                final parts = line.split(',');
                                if (parts.length < 3) {
                                  setModalState(() => errMsg = '第 ${i + 1} 行格式有误，需包含：学号,姓名,班级');
                                  return;
                                }
                                items.add({
                                  'row': i + 1,
                                  'code': parts[0].trim(),
                                  'realName': parts[1].trim(),
                                  'classId': parts.sublist(2).join(',').trim(),
                                });
                              }
                              if (items.isEmpty) {
                                setModalState(() => errMsg = '请先输入至少一行学籍记录');
                                return;
                              }
                              setModalState(() {
                                busy = true;
                                errMsg = '';
                              });
                              final res = await submitForResult(
                                ApiPaths.adminStudentRoster,
                                {'items': items},
                              );
                              if (!c.mounted) return;
                              setModalState(() {
                                busy = false;
                                if (res == null) {
                                  errMsg = lastSubmitError;
                                } else {
                                  csvCtrl.clear();
                                }
                              });
                              if (res != null) {
                                message('已更新学籍白名单：成功 ${res['succeeded'] ?? 0} 条，失败 ${res['failed'] ?? 0} 条');
                              }
                            },
                    ),
                  ),
                  if (errMsg.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    label(errMsg, size: 13, color: pal.busyColor),
                  ],
                  const SizedBox(height: 10),
                  label('当前可见范围学籍名单（${rosters.length} 条）', size: 13.5, weight: FontWeight.w700),
                  const SizedBox(height: 6),
                  if (rosters.isEmpty)
                    label('暂无已录入的学籍白名单记录', size: 13, color: pal.muted)
                  else
                    for (final sr in rosters.take(30))
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 3),
                        child: Row(
                          children: [
                            Expanded(
                              child: label(
                                '${safeStr(sr['code'])} · ${safeStr(sr['realName'])} · ${safeStr(sr['className'])}'
                                '${safeStr(sr['claimedBy']).isNotEmpty ? ' [已认领：${safeStr(sr['claimedBy'])}]' : ' [待注册认领]'}',
                                size: 13,
                              ),
                            ),
                            GlassButton(
                              compact: true,
                              text: '移除',
                              onPressed: busy
                                  ? null
                                  : () async {
                                      setModalState(() => busy = true);
                                      await submit(ApiPaths.adminStudentRoster, {
                                        'deleteCode': safeStr(sr['code']),
                                      });
                                      if (c.mounted) setModalState(() => busy = false);
                                    },
                            ),
                          ],
                        ),
                      ),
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
    } finally {
      disposeAfterModal([csvCtrl]);
    }
  }

  Future<void> _editUserPermissionsModal(RowData user) async {
    final targetName = safeStr(user['name']);
    final isGlobal = hasGlobalGrant('permission:grant');
    final allowedDepts = grantedDepartmentIdsFor('permission:grant');

    final regList = permissionRegistry;
    final permLabels = <String, String>{
      if (regList.isNotEmpty)
        for (final item in regList)
          if (item['adminOnly'] != true)
            safeStr(item['key']): safeStr(item['label'], safeStr(item['key']))
      else ...const {
        'course:write': '排课与调课管理',
        'booking:approve': '教室预约审核',
        'repair:manage': '报修工单处理',
        'announce:write': '定向公告发布',
        'announce:all': '全校师生广播公告',
        'announce:public': '访客公开公告发布',
        'announce:pin': '公告置顶管理',
        'analytics:read': '运行统计报表',
        'audit:read': '操作审计查阅',
        'evac:run': '应急疏散推演',
        'class:manage': '班级建制与班主任任命',
        'account:manage': '账号开通与资料维护',
        'account:review': '注册身份核验审核',
        'account:import': '师生账号批量导入',
        'account:reset-password': '账号密码重置',
        'account:disable': '账号停用与恢复',
        'permission:grant': '权限委派与禁用',
      },
    };
    final allowedScopesByPerm = <String, List<String>>{
      for (final item in regList)
        safeStr(item['key']): [
          for (final s in (item['allowedScopes'] is List ? item['allowedScopes'] as List : const ['global']))
            s.toString(),
        ],
    };

    // 非全局委派人只显示自己持有的可委派权限子集（C8/C10 委派子集原则）
    final grantablePermChoices = <String, String>{
      for (final entry in permLabels.entries)
        if (admin || hasPermission(entry.key)) entry.key: entry.value,
    };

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
    final roleChoices = isGlobal
        ? const {
            'student': '学生',
            'teacher': '教师',
            'dept_admin': '院系管理员',
            'maintainer': '维修专员',
            'observer': '只读观察员',
            'admin': '系统管理员',
          }
        : const {
            'student': '学生',
            'teacher': '教师',
          };

    final classOpts = {
      for (final cl in classes)
        if (safeInt(cl['active'], 1) == 1 &&
            (isGlobal || allowedDepts.contains(safeStr(cl['departmentId']).toLowerCase())))
          safeStr(cl['id']): '${safeStr(cl['name'])}（${classDepartmentName(cl)}）',
    };
    String classId = classOpts.containsKey(safeStr(user['classId']))
        ? safeStr(user['classId'])
        : (classOpts.isNotEmpty ? classOpts.keys.first : '');

    final rawGrants = user['permissionGrants'] is List
        ? [
            for (final g in (user['permissionGrants'] as List))
              if (g is Map) Map<String, dynamic>.from(g),
          ]
        : <RowData>[];

    final presetRows = rawGrants
        .where((g) => safeStr(g['source']) == 'preset' || safeStr(g['source']) == 'dynamic_head_teacher')
        .toList();

    final workingManualGrants = <RowData>[
      for (final g in rawGrants)
        if (safeStr(g['source']) == 'manual')
          {
            'permission': safeStr(g['permission']),
            'scopeType': safeStr(g['scopeType'], 'global'),
            'scopeId': safeStr(g['scopeId']),
            'expiresAt': formatTimestamp(g['expiresAt']),
            'deny': g['deny'] == true,
            'reason': safeStr(g['reason']),
          },
    ];

    String addPerm = grantablePermChoices.isNotEmpty
        ? grantablePermChoices.keys.first
        : 'course:write';
    String addScopeType = isGlobal ? 'global' : 'department';
    final deptChoices = {
      for (final d in assignableDepartments)
        if (isGlobal || allowedDepts.contains(safeStr(d['id']).toLowerCase()))
          safeStr(d['id']): '${safeStr(d['name'])}（${safeStr(d['code'])}）',
    };
    final buildingChoices = {
      for (final b in buildings) safeStr(b['id']): safeStr(b['name']),
    };
    String addDeptId = deptChoices.isNotEmpty ? deptChoices.keys.first : '';
    String addClassId = classOpts.isNotEmpty ? classOpts.keys.first : '';
    String addBuildingId = buildingChoices.isNotEmpty ? buildingChoices.keys.first : '';
    bool addAsDeny = false;
    final expCtrl = TextEditingController();
    final reasonCtrl = TextEditingController();
    bool busy = false;
    String errMsg = '';

    bool isExplicitlyDenied(String perm, String scopeType, String scopeId) {
      return workingManualGrants.any(
        (m) =>
            m['deny'] == true &&
            safeStr(m['permission']).toLowerCase() == perm.toLowerCase() &&
            (safeStr(m['scopeType']).toLowerCase() == 'global' ||
                (safeStr(m['scopeType']).toLowerCase() == scopeType.toLowerCase() &&
                    safeStr(m['scopeId']).toLowerCase() == scopeId.toLowerCase())),
      );
    }

    String describeManualScope(String st, String sid) => switch (st.toLowerCase()) {
      'global' => '全校范围',
      'department' => '院系：${departmentName(sid)}',
      'class' => '班级：${className(sid)}',
      'building' => '建筑：${buildingName(sid)}',
      _ => '$st:$sid',
    };

    try {
      await showGlassModal<void>(
        builder: (ctx) => StatefulBuilder(
          builder: (c, setModalState) {
            final supportedScopes = allowedScopesByPerm[addPerm] ??
                const ['global', 'department', 'class'];
            final scopeTypeChoices = <String, String>{
              if (isGlobal && supportedScopes.contains('global'))
                'global': '全校范围（global）',
              if (supportedScopes.contains('department') && deptChoices.isNotEmpty)
                'department': '指定院系（department）',
              if (supportedScopes.contains('class') && classOpts.isNotEmpty)
                'class': '指定班级（class）',
              if (isGlobal && supportedScopes.contains('building') && buildingChoices.isNotEmpty)
                'building': '指定建筑（building）',
            };
            if (scopeTypeChoices.isNotEmpty && !scopeTypeChoices.containsKey(addScopeType)) {
              addScopeType = scopeTypeChoices.keys.first;
            }

            return GlassDialog(
              maxWidth: 580,
              title: '细粒度权限授权 · $targetName',
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  GlassSelectField(
                    title: '基础角色模板（改角色仅重算角色预设行）',
                    value: roleChoices.containsKey(pickedRole)
                        ? pickedRole
                        : roleChoices.keys.first,
                    expanded: true,
                    showLabelCaption: true,
                    choices: roleChoices,
                    onChanged: (v) => setModalState(() => pickedRole = v),
                  ),
                  if (pickedRole == 'student') ...[
                    const SizedBox(height: 10),
                    if (classOpts.isEmpty)
                      label('暂无可分配班级', size: 13.5, color: pal.busyColor)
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
                  const SizedBox(height: 12),
                  label('角色预设与动态能力（可单独显式禁用 Deny）', size: 13.5, weight: FontWeight.w700),
                  const SizedBox(height: 6),
                  if (presetRows.isEmpty)
                    label('当前角色暂无预设管理授权行', size: 13, color: pal.muted)
                  else
                    for (final pr in presetRows)
                      Builder(
                        builder: (_) {
                          final pKey = safeStr(pr['permission']);
                          final pSt = safeStr(pr['scopeType'], 'global');
                          final pSid = safeStr(pr['scopeId']);
                          final denied = isExplicitlyDenied(pKey, pSt, pSid);
                          final canToggle = admin || hasPermission(pKey);
                          return SwitchListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            value: !denied,
                            onChanged: !canToggle
                                ? null
                                : (enabled) => setModalState(() {
                                      workingManualGrants.removeWhere(
                                        (m) =>
                                            m['deny'] == true &&
                                            safeStr(m['permission']).toLowerCase() == pKey.toLowerCase() &&
                                            safeStr(m['scopeType']).toLowerCase() == pSt.toLowerCase() &&
                                            safeStr(m['scopeId']).toLowerCase() == pSid.toLowerCase(),
                                      );
                                      if (!enabled) {
                                        workingManualGrants.add({
                                          'permission': pKey,
                                          'scopeType': pSt,
                                          'scopeId': pSid,
                                          'expiresAt': '',
                                          'deny': true,
                                          'reason': reasonCtrl.text.trim(),
                                        });
                                      }
                                    }),
                            title: label(
                              '${safeStr(pr['permissionLabel'], permLabels[pKey] ?? pKey)}${denied ? '  [已显式禁用]' : ''}',
                              size: 13.5,
                              weight: FontWeight.w600,
                              color: denied ? pal.busyColor : pal.ink,
                            ),
                            subtitle: label(
                              '${safeStr(pr['scopeLabel'])} · ${safeStr(pr['source']) == 'dynamic_head_teacher' ? '班主任动态能力' : '角色预设'}',
                              size: 12.5,
                              color: pal.muted,
                            ),
                          );
                        },
                      ),
                  const SizedBox(height: 10),
                  Divider(color: pal.line),
                  label('自定义授权与禁用清单（唯一真源 PermissionGrants）', size: 13.5, weight: FontWeight.w700),
                  const SizedBox(height: 6),
                  if (workingManualGrants.isEmpty)
                    label('暂无自定义附加授权或显式禁用项', size: 13, color: pal.muted)
                  else
                    for (int idx = 0; idx < workingManualGrants.length; idx++)
                      Builder(
                        builder: (_) {
                          final g = workingManualGrants[idx];
                          final isDeny = g['deny'] == true;
                          final pKey = safeStr(g['permission']);
                          final expStr = safeStr(g['expiresAt']);
                          return Container(
                            margin: const EdgeInsets.only(bottom: 6),
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                            decoration: BoxDecoration(
                              color: isDeny
                                  ? pal.busyColor.withValues(alpha: 0.10)
                                  : pal.inputFill,
                              borderRadius: BorderRadius.circular(HigTokens.rControl),
                              border: Border.all(
                                color: isDeny
                                    ? pal.busyColor.withValues(alpha: 0.35)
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
                                        '${isDeny ? '[显式禁用 Deny] ' : '[附加授权] '}${permLabels[pKey] ?? pKey}',
                                        size: 13.5,
                                        weight: FontWeight.w600,
                                        color: isDeny ? pal.busyColor : pal.ink,
                                      ),
                                      label(
                                        '${describeManualScope(safeStr(g['scopeType']), safeStr(g['scopeId']))}'
                                        '${expStr.isNotEmpty ? ' · 到期：$expStr' : ' · 长期有效'}',
                                        size: 12.5,
                                        color: pal.muted,
                                      ),
                                    ],
                                  ),
                                ),
                                IconButton(
                                  tooltip: '移除此条配置',
                                  icon: Icon(Icons.close_rounded, size: 18, color: pal.muted),
                                  onPressed: () => setModalState(() {
                                    workingManualGrants.removeAt(idx);
                                  }),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
                  if (grantablePermChoices.isNotEmpty && scopeTypeChoices.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Container(
                      padding: const EdgeInsets.all(11),
                      decoration: BoxDecoration(
                        color: pal.cardFill,
                        borderRadius: BorderRadius.circular(HigTokens.rControl),
                        border: Border.all(color: pal.glassBorder),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          label('新增范围 / 临时权限或显式禁用项', size: 13, weight: FontWeight.w700),
                          const SizedBox(height: 8),
                          GlassSelectField(
                            title: '权限项',
                            value: addPerm,
                            choices: grantablePermChoices,
                            expanded: true,
                            showLabelCaption: true,
                            onChanged: (v) => setModalState(() => addPerm = v),
                          ),
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              Expanded(
                                child: GlassSelectField(
                                  title: '作用范围类型',
                                  value: addScopeType,
                                  choices: scopeTypeChoices,
                                  expanded: true,
                                  showLabelCaption: true,
                                  onChanged: (v) => setModalState(() => addScopeType = v),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: GlassSelectField(
                                  title: '授权性质',
                                  value: addAsDeny ? '1' : '0',
                                  choices: const {
                                    '0': '允许（Allow）',
                                    '1': '显式禁用（Deny）',
                                  },
                                  expanded: true,
                                  showLabelCaption: true,
                                  onChanged: (v) => setModalState(() => addAsDeny = v == '1'),
                                ),
                              ),
                            ],
                          ),
                          if (addScopeType == 'department' && deptChoices.isNotEmpty) ...[
                            const SizedBox(height: 8),
                            GlassSelectField(
                              title: '目标院系',
                              value: addDeptId,
                              choices: deptChoices,
                              expanded: true,
                              showLabelCaption: true,
                              onChanged: (v) => setModalState(() => addDeptId = v),
                            ),
                          ] else if (addScopeType == 'class' && classOpts.isNotEmpty) ...[
                            const SizedBox(height: 8),
                            GlassSelectField(
                              title: '目标班级',
                              value: addClassId,
                              choices: classOpts,
                              expanded: true,
                              showLabelCaption: true,
                              onChanged: (v) => setModalState(() => addClassId = v),
                            ),
                          ] else if (addScopeType == 'building' && buildingChoices.isNotEmpty) ...[
                            const SizedBox(height: 8),
                            GlassSelectField(
                              title: '目标建筑',
                              value: addBuildingId,
                              choices: buildingChoices,
                              expanded: true,
                              showLabelCaption: true,
                              onChanged: (v) => setModalState(() => addBuildingId = v),
                            ),
                          ],
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              Expanded(
                                child: TextField(
                                  controller: expCtrl,
                                  decoration: const InputDecoration(
                                    labelText: '到期时间（留空长期，YYYY-MM-DD HH:mm）',
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              GlassButton(
                                compact: true,
                                icon: Icons.add_rounded,
                                text: '加入清单',
                                onPressed: () {
                                  final sid = switch (addScopeType) {
                                    'department' => addDeptId,
                                    'class' => addClassId,
                                    'building' => addBuildingId,
                                    _ => '',
                                  };
                                  setModalState(() {
                                    workingManualGrants.removeWhere(
                                      (m) =>
                                          safeStr(m['permission']).toLowerCase() == addPerm.toLowerCase() &&
                                          safeStr(m['scopeType']).toLowerCase() == addScopeType.toLowerCase() &&
                                          safeStr(m['scopeId']).toLowerCase() == sid.toLowerCase(),
                                    );
                                    workingManualGrants.add({
                                      'permission': addPerm,
                                      'scopeType': addScopeType,
                                      'scopeId': sid,
                                      'expiresAt': expCtrl.text.trim(),
                                      'deny': addAsDeny,
                                      'reason': reasonCtrl.text.trim(),
                                    });
                                    expCtrl.clear();
                                    errMsg = '';
                                  });
                                },
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 10),
                  TextField(
                    controller: reasonCtrl,
                    maxLength: 300,
                    decoration: const InputDecoration(
                      labelText: '授权或变更原因（新增/禁用权限时必填，记入安全审计）',
                      counterText: '',
                    ),
                  ),
                  if (errMsg.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    label(errMsg, size: 13.5, color: pal.busyColor),
                  ],
                ],
              ),
              actions: [
                GlassButton(
                  text: '取消',
                  onPressed: busy ? null : () => Navigator.pop(c),
                ),
                GlassButton(
                  primary: true,
                  text: busy ? '保存中…' : '保存权限配置',
                  onPressed: busy || (pickedRole == 'student' && classId.isEmpty)
                      ? null
                      : () async {
                          final reason = reasonCtrl.text.trim();
                          final payloadGrants = [
                            for (final g in workingManualGrants)
                              {
                                'permission': g['permission'],
                                'scopeType': g['scopeType'],
                                'scopeId': g['scopeId'],
                                'expiresAt': g['expiresAt'],
                                'deny': g['deny'] == true,
                                'reason': safeStr(g['reason']).isNotEmpty
                                    ? safeStr(g['reason'])
                                    : reason,
                              },
                          ];
                          setModalState(() {
                            busy = true;
                            errMsg = '';
                          });
                          final ok = await submit(ApiPaths.adminUserPermissions, {
                            'name': targetName,
                            'role': pickedRole,
                            if (pickedRole == 'student') 'classId': classId,
                            'grants': payloadGrants,
                            'reason': reason,
                          });
                          if (!c.mounted) return;
                          setModalState(() {
                            busy = false;
                            if (!ok) errMsg = lastSubmitError;
                          });
                          if (ok) {
                            Navigator.pop(c);
                            messageAfterSubmit('已更新「$targetName」的角色与细粒度授权');
                          }
                        },
                ),
              ],
            );
          },
        ),
      );
    } finally {
      disposeAfterModal([expCtrl, reasonCtrl]);
    }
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
    final isGlobal = hasGlobalGrant('class:manage');
    final allowedDepts = grantedDepartmentIdsFor('class:manage');
    final action = await showGlassModal<({bool add, String id})>(
      builder: (c) => GlassDialog(
        title: isGlobal ? '班级管理' : '本院班级与班主任管理',
        maxWidth: 560,
        content: ValueListenableBuilder<int>(
          valueListenable: dataRevision,
          builder: (_, __, ___) {
            final shownClasses = classes
                .where((cl) => isGlobal || cl['canManage'] == true)
                .toList();
            final unassignedCnt = shownClasses.where(isClassDepartmentUnassigned).length;
            final missingHtCnt = shownClasses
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
                if (shownClasses.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 20),
                    child: label('当前范围内还没有班级', color: pal.muted, align: TextAlign.center),
                  ),
                for (final k in shownClasses) ...[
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
          if (admin)
            GlassButton(
              icon: Icons.account_tree_outlined,
              text: '院系建制',
              onPressed: () {
                Navigator.pop(c);
                manageDepartments();
              },
            ),
          if (admin)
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
        if (isGlobal || allowedDepts.contains(safeStr(d['id']).toLowerCase()))
          safeStr(d['id']): '${safeStr(d['name'])}（${safeStr(d['code'])}）',
    };
    if (deptOpts.isEmpty) {
      message('当前账号暂无可管理的在用院系');
      return;
    }
    final teacherOpts = {
      '': '暂不指派班主任',
      for (final t in rows('teachers'))
        if (isGlobal ||
            (t['departmentIds'] is List &&
                (t['departmentIds'] as List)
                    .any((x) => allowedDepts.contains(x.toString().toLowerCase()))))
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
      String detail = '确定要删除「${safeStr(k['name'])}（${safeStr(k['id'])}）」吗？';
      bool blocked = false;
      try {
        final prev = await api.send(ApiPaths.adminClassDelete, {
          'id': safeStr(k['id']),
          'previewOnly': true,
        });
        final blockers = (prev['blockers'] as List? ?? const [])
            .map((e) => e.toString())
            .toList();
        final imp = prev['impacts'] is Map ? prev['impacts'] as Map : const {};
        if (blockers.isNotEmpty) {
          blocked = true;
          detail =
              '当前无法直接删除「${safeStr(k['name'])}」：${blockers.join('；')}。\n${safeStr(prev['softDeactivateHint'])}';
        } else {
          detail =
              '删除影响预览：在册学生 ${imp['students'] ?? 0} 人、排课 ${imp['courses'] ?? 0} 门、定向公告 ${imp['announcements'] ?? 0} 条。\n确定要永久删除该班级吗？';
        }
      } catch (_) {}
      if (blocked) {
        message(detail);
        return;
      }
      final ok = await confirmAction(
        title: '确认删除班级（影响预览）',
        body: detail,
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
                              if (cls['pendingRegistrations'] is List &&
                                  (cls['pendingRegistrations'] as List).isNotEmpty) ...[
                                Container(
                                  margin: const EdgeInsets.only(bottom: 8),
                                  padding: const EdgeInsets.all(10),
                                  decoration: BoxDecoration(
                                    color: pal.warnColor.withValues(alpha: 0.12),
                                    borderRadius: BorderRadius.circular(10),
                                    border: Border.all(color: pal.warnColor.withValues(alpha: 0.35)),
                                  ),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      label('本班新生注册待院系核验提醒', size: 13, weight: FontWeight.w700, color: pal.warnColor),
                                      for (final rawReg in (cls['pendingRegistrations'] as List))
                                        if (rawReg is Map)
                                          label(
                                            '• ${safeStr(rawReg['realName'])}（账号 ${safeStr(rawReg['accountId'])} · 申报学号 ${safeStr(rawReg['declaredCode'])}'
                                            '${rawReg['isDispute'] == true ? ' · 学号冲突申诉' : ''}）',
                                            size: 12.5,
                                          ),
                                    ],
                                  ),
                                ),
                              ],
                              if (cls['pendingNameChanges'] is List &&
                                  (cls['pendingNameChanges'] as List).isNotEmpty) ...[
                                Container(
                                  margin: const EdgeInsets.only(bottom: 8),
                                  padding: const EdgeInsets.all(10),
                                  decoration: BoxDecoration(
                                    color: pal.accentSoft,
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      label('本班学生姓名更正待确认', size: 13, weight: FontWeight.w700, color: pal.accent),
                                      const SizedBox(height: 4),
                                      for (final rawPr in (cls['pendingNameChanges'] as List))
                                        if (rawPr is Map)
                                          Padding(
                                            padding: const EdgeInsets.symmetric(vertical: 3),
                                            child: Row(
                                              children: [
                                                Expanded(
                                                  child: label(
                                                    '${safeStr(rawPr['currentRealName'])}（${safeStr(rawPr['code'])}）→「${safeStr(rawPr['requestedRealName'])}」'
                                                    '${safeStr(rawPr['reason']).isNotEmpty ? '（${safeStr(rawPr['reason'])}）' : ''}',
                                                    size: 13,
                                                  ),
                                                ),
                                                GlassButton(
                                                  compact: true,
                                                  primary: true,
                                                  text: '确认改名',
                                                  onPressed: () async {
                                                    if (await submit(ApiPaths.adminUserProfile, {
                                                      'requestId': rawPr['id'],
                                                      'approve': true,
                                                    })) {
                                                      if (c.mounted) Navigator.pop(c);
                                                      message('已确认本班学生姓名更正');
                                                    }
                                                  },
                                                ),
                                                const SizedBox(width: 6),
                                                GlassButton(
                                                  compact: true,
                                                  text: '驳回',
                                                  onPressed: () async {
                                                    if (await submit(ApiPaths.adminUserProfile, {
                                                      'requestId': rawPr['id'],
                                                      'approve': false,
                                                    })) {
                                                      if (c.mounted) Navigator.pop(c);
                                                      message('已驳回该改名申请');
                                                    }
                                                  },
                                                ),
                                              ],
                                            ),
                                          ),
                                    ],
                                  ),
                                ),
                              ],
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
              text: '导出课表日历',
              onPressed: () => exportTimetableIcs(
                fileName: 'campus-my-timetable.ics',
              ),
            ),
            GlassButton(
              compact: true,
              icon: Icons.calendar_month_rounded,
              text: '导出课表+预约',
              onPressed: () => exportTimetableIcs(
                query: const {'includeBookings': 'true', 'includeWaitlists': 'true'},
                fileName: 'campus-my-schedule-with-bookings.ics',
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

  String _announcementScopeLabel(RowData a) {
    final targetsRaw = a['targets'];
    if (targetsRaw is List && targetsRaw.isNotEmpty) {
      final parts = <String>[];
      for (final raw in targetsRaw) {
        if (raw is! Map) continue;
        final kind = safeStr(raw['targetType']);
        final ids = (raw['targetIds'] is List)
            ? (raw['targetIds'] as List)
                .map((e) => safeStr(e))
                .where((e) => e.isNotEmpty)
                .toList()
            : <String>[];
        switch (kind) {
          case 'public':
            parts.add('公开访客可见');
            break;
          case 'allLoggedIn':
          case 'all':
            parts.add('全校登录师生');
            break;
          case 'department':
            parts.add('院系：${ids.map(departmentName).join('、')}');
            break;
          case 'grade':
            parts.add('年级：${ids.map(gradeText).join('、')}');
            break;
          case 'class':
            parts.add('班级：${ids.map(className).join('、')}');
            break;
          case 'role':
            parts.add('角色：${ids.map(roleLabel).join('、')}');
            break;
        }
      }
      if (parts.isNotEmpty) return parts.join(' / ');
    }
    final targetScope = safeStr(a['targetScope'], 'allLoggedIn');
    final targetValue = safeStr(a['targetValue']);
    return switch (targetScope) {
      'public' => '公开访客可见',
      'allLoggedIn' || 'all' => '全校登录师生',
      'department' => '仅 ${departmentName(targetValue)}',
      'grade' => '仅 ${gradeText(targetValue)}',
      'class' => '仅 ${className(targetValue)}',
      'role' => '仅 ${roleLabel(targetValue)}',
      _ => '',
    };
  }

  Future<void> _openAnnouncementDetailModal(RowData a) async {
    final id = safeStr(a['id']);
    if (signed && id.isNotEmpty) {
      unawaited(submit(ApiPaths.announceAction, {'action': 'read', 'id': id}));
    }
    final requireConfirm = a['requireConfirm'] == true;
    bool confirmed = a['confirmedByMe'] == true;
    bool busy = false;
    final scopeText = _announcementScopeLabel(a);
    final pinExpiresAt = safeStr(a['pinExpiresAt']);
    await showGlassModal<void>(
      builder: (c) => StatefulBuilder(
        builder: (c, setModalState) => GlassDialog(
          maxWidth: 540,
          title: safeStr(a['title']),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  if (scopeText.isNotEmpty)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: pal.accentSoft,
                        borderRadius: BorderRadius.circular(8),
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
                  if (requireConfirm)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: (confirmed ? pal.freeColor : pal.warnColor)
                            .withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        confirmed ? '已确认收到' : '需确认收到',
                        style: TextStyle(
                          fontSize: HigTokens.footnote,
                          fontWeight: FontWeight.w700,
                          color: confirmed ? pal.freeColor : pal.warnColor,
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              SelectableText(
                safeStr(a['body']),
                style: TextStyle(
                  fontSize: 15,
                  height: 1.55,
                  color: pal.ink,
                ),
              ),
              const SizedBox(height: 12),
              label(
                '发布人：${safeStr(a['author'])} · ${formatTimestamp(a['created'])}'
                '${safeInt(a['version'], 1) > 1 ? ' · v${safeInt(a['version'], 1)}' : ''}',
                size: HigTokens.footnote,
                color: pal.muted,
                tabularFigures: true,
              ),
              if (pinExpiresAt.isNotEmpty) ...[
                const SizedBox(height: 4),
                label(
                  '置顶有效期至：${formatTimestamp(pinExpiresAt)}',
                  size: HigTokens.footnote,
                  color: pal.muted,
                  tabularFigures: true,
                ),
              ],
            ],
          ),
          actions: [
            if (signed && requireConfirm && !confirmed)
              GlassButton(
                primary: true,
                text: busy ? '确认中…' : '确认收到',
                onPressed: busy
                    ? null
                    : () async {
                        setModalState(() => busy = true);
                        final ok = await submit(ApiPaths.announceAction, {
                          'action': 'confirm',
                          'id': id,
                        });
                        if (c.mounted) {
                          setModalState(() {
                            busy = false;
                            if (ok) confirmed = true;
                          });
                        }
                        if (ok) message('已登记确认收到回执');
                      },
              ),
            GlassButton(
              text: '关闭',
              onPressed: () => Navigator.of(c).pop(),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _openAnnouncementReadStatsModal(RowData a) async {
    final id = safeStr(a['id']);
    RowData? stats;
    String err = '';
    bool loading = true;
    bool reminding = false;
    bool initialized = false;

    await showGlassModal<void>(
      builder: (c) => StatefulBuilder(
        builder: (c, setModalState) {
          if (!initialized) {
            initialized = true;
            () async {
              try {
                final res = await api.send(ApiPaths.announceAction, {
                  'action': 'readStats',
                  'id': id,
                });
                if (c.mounted) {
                  setModalState(() {
                    stats = res;
                    loading = false;
                  });
                }
              } catch (e) {
                if (c.mounted) {
                  setModalState(() {
                    err = e.toString().replaceFirst('Exception: ', '');
                    loading = false;
                  });
                }
              }
            }();
          }

          final totalAud = safeInt(stats?['totalAudience']);
          final readCnt = safeInt(stats?['readCount']);
          final confirmCnt = safeInt(stats?['confirmedCount']);
          final unreadCnt = safeInt(stats?['unreadCount']);
          final reqConfirm = stats?['requireConfirm'] == true;
          final groups = (stats?['unreadByClass'] is List)
              ? (stats!['unreadByClass'] as List)
                    .whereType<Map>()
                    .map((m) => Map<String, dynamic>.from(m))
                    .toList()
              : <RowData>[];

          return GlassDialog(
            maxWidth: 540,
            title: '已读与未读回执统计',
            content: loading
                ? const Padding(
                    padding: EdgeInsets.symmetric(vertical: 28),
                    child: Center(child: CircularProgressIndicator(strokeWidth: 2.2)),
                  )
                : err.isNotEmpty
                ? label(err, size: 14, color: pal.busyColor)
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      label(
                        '《${safeStr(a['title'])}》',
                        size: HigTokens.body,
                        weight: FontWeight.w700,
                      ),
                      const SizedBox(height: 8),
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: pal.cardFill,
                          borderRadius: BorderRadius.circular(HigTokens.rCard),
                          border: Border.all(color: pal.glassBorder),
                        ),
                        child: Wrap(
                          spacing: 16,
                          runSpacing: 6,
                          children: [
                            label('受众快照：$totalAud 人', size: 13.5, weight: FontWeight.w600, tabularFigures: true),
                            label('已读详情：$readCnt 人', size: 13.5, color: pal.freeColor, weight: FontWeight.w600, tabularFigures: true),
                            if (reqConfirm)
                              label('已确认收到：$confirmCnt 人', size: 13.5, color: pal.accent, weight: FontWeight.w600, tabularFigures: true),
                            label('待读/待确认：$unreadCnt 人', size: 13.5, color: unreadCnt > 0 ? pal.warnColor : pal.muted, weight: FontWeight.w600, tabularFigures: true),
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),
                      if (groups.isEmpty)
                        const GlassEmptyState(
                          icon: Icons.verified_rounded,
                          title: '全部受众均已完成阅读/确认',
                        )
                      else ...[
                        label(
                          '未读人员（按班级分组）',
                          size: HigTokens.subhead,
                          weight: FontWeight.w700,
                          color: pal.muted,
                        ),
                        const SizedBox(height: 6),
                        for (final g in groups)
                          Container(
                            margin: const EdgeInsets.only(bottom: 8),
                            padding: const EdgeInsets.all(11),
                            decoration: BoxDecoration(
                              color: pal.inputFill,
                              borderRadius: BorderRadius.circular(11),
                              border: Border.all(color: pal.glassBorder),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                label(
                                  '${safeStr(g['className'])}（${safeInt(g['count'])} 人）',
                                  size: 13.5,
                                  weight: FontWeight.w700,
                                ),
                                const SizedBox(height: 4),
                                label(
                                  (g['members'] is List)
                                      ? (g['members'] as List)
                                            .whereType<Map>()
                                            .map((m) => safeStr(m['realName'], safeStr(m['name'])))
                                            .join('、')
                                      : '',
                                  size: 13,
                                  color: pal.muted,
                                ),
                              ],
                            ),
                          ),
                      ],
                    ],
                  ),
            actions: [
              if (!loading && err.isEmpty && unreadCnt > 0)
                GlassButton(
                  primary: true,
                  icon: Icons.notifications_active_outlined,
                  text: reminding ? '发送中…' : '催读提醒',
                  onPressed: reminding
                      ? null
                      : () async {
                          setModalState(() => reminding = true);
                          final res = await submitForResult(
                            ApiPaths.announceAction,
                            {'action': 'remind', 'id': id},
                          );
                          if (c.mounted) setModalState(() => reminding = false);
                          if (res != null) {
                            message(safeStr(res['message'], '已向未读受众发送站内通知提醒'));
                          }
                        },
                ),
              GlassButton(
                text: '关闭',
                onPressed: () => Navigator.of(c).pop(),
              ),
            ],
          );
        },
      ),
    );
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
                final publishAt = safeStr(a['publishAt']);
                final expiresAt = safeStr(a['expiresAt']);
                final pinExpiresAt = safeStr(a['pinExpiresAt']);
                final schedStatus = safeStr(a['scheduleStatus'], '已发布');
                final scopeText = _announcementScopeLabel(a);
                final requireConfirm = a['requireConfirm'] == true;
                final readByMe = a['readByMe'] == true;
                final confirmedByMe = a['confirmedByMe'] == true;
                final audCount = safeInt(a['audienceCount']);
                final readCount = safeInt(a['readCount']);
                final confirmedCount = safeInt(a['confirmedCount']);
                final isMine =
                    a['mine'] == true ||
                    (me.isNotEmpty && authorId.isNotEmpty && authorId == me);
                final canEdit = admin || isMine || a['canManage'] == true;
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
                                if (requireConfirm)
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 7,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: (confirmedByMe
                                              ? pal.freeColor
                                              : pal.warnColor)
                                          .withValues(alpha: 0.14),
                                      borderRadius: BorderRadius.circular(7),
                                    ),
                                    child: Text(
                                      confirmedByMe ? '已确认收到' : '需确认收到',
                                      style: TextStyle(
                                        fontSize: HigTokens.footnote,
                                        fontWeight: FontWeight.w700,
                                        color: confirmedByMe
                                            ? pal.freeColor
                                            : pal.warnColor,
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
                            if (publishAt.isNotEmpty ||
                                expiresAt.isNotEmpty ||
                                (isPinned && pinExpiresAt.isNotEmpty)) ...[
                              const SizedBox(height: 6),
                              label(
                                [
                                  if (publishAt.isNotEmpty)
                                    '定时发布：${formatTimestamp(publishAt)}',
                                  if (expiresAt.isNotEmpty)
                                    '自动下架：${formatTimestamp(expiresAt)}',
                                  if (isPinned && pinExpiresAt.isNotEmpty)
                                    '置顶至：${formatTimestamp(pinExpiresAt)}',
                                ].join(' · '),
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
                                  '${safeStr(a['author'])} · ${formatTimestamp(a['created'])}'
                                  '${canEdit && audCount > 0 ? ' · 已读 $readCount/$audCount${requireConfirm ? ' (已确认 $confirmedCount)' : ''}' : ''}'
                                  '${!canEdit && readByMe && !requireConfirm ? ' · 已读' : ''}',
                                  size: 13,
                                  color: pal.muted,
                                  tabularFigures: true,
                                ),
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 6,
                                  children: [
                                    GlassButton(
                                      compact: true,
                                      text: '详情',
                                      onPressed: () =>
                                          _openAnnouncementDetailModal(a),
                                    ),
                                    if (signed &&
                                        requireConfirm &&
                                        !confirmedByMe &&
                                        schedStatus == '已发布')
                                      GlassButton(
                                        primary: true,
                                        compact: true,
                                        text: '确认收到',
                                        onPressed: () async {
                                          final ok = await submit(
                                            ApiPaths.announceAction,
                                            {
                                              'action': 'confirm',
                                              'id': a['id'],
                                            },
                                          );
                                          if (ok) message('已确认收到该公告');
                                        },
                                      ),
                                    if (canEdit) ...[
                                      if (audCount > 0 ||
                                          schedStatus == '已发布')
                                        GlassButton(
                                          compact: true,
                                          text: '已读统计',
                                          onPressed: () =>
                                              _openAnnouncementReadStatsModal(
                                                a,
                                              ),
                                        ),
                                      if (isPinned ||
                                          hasPermission('announce:pin'))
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
                                      if (schedStatus != '已下架')
                                        GlassButton(
                                          compact: true,
                                          text: '下架',
                                          onPressed: () async {
                                            if (await confirmAction(
                                              title: '确认下架公告',
                                              body:
                                                  '下架后公告《${safeStr(a['title'])}》将不再展示，且所有受众的未读通知将同步标记「该公告已撤回」并清除角标。',
                                              confirmText: '确认下架',
                                            )) {
                                              final res = await submitForResult(
                                                ApiPaths.announceAction,
                                                {
                                                  'action': 'offline',
                                                  'id': a['id'],
                                                },
                                              );
                                              if (res != null) {
                                                message(
                                                  safeStr(
                                                    res['message'],
                                                    '公告已下架撤回',
                                                  ),
                                                );
                                              }
                                            }
                                          },
                                        ),
                                      GlassButton(
                                        compact: true,
                                        text: '删除',
                                        onPressed: () async {
                                          if (await confirmAction(
                                            title: '确认删除公告',
                                            body:
                                                '确定要永久删除公告《${safeStr(a['title'])}》吗？相关未读通知红点也将同步清除。',
                                            confirmText: '删除',
                                          )) {
                                            await submit(
                                              ApiPaths.announceDelete,
                                              {'id': a['id']},
                                            );
                                          }
                                        },
                                      ),
                                    ],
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
    final changeNoteCtrl = TextEditingController();
    // 后端存的是带时区的 ISO 时间，编辑时按校园时间显示成输入框要求的格式
    final pubCtrl = TextEditingController(
      text: formatTimestamp(existing?['publishAt']),
    );
    final expCtrl = TextEditingController(
      text: formatTimestamp(existing?['expiresAt']),
    );
    final pinExpCtrl = TextEditingController(
      text: formatTimestamp(existing?['pinExpiresAt']),
    );
    final ops = data?['opsConfig'];
    final maxBodyChars = ops is Map
        ? safeInt(ops['announcementMaxChars'], 2000).clamp(1, 100000)
        : 2000;
    int pinned = safeInt(existing?['pinned']);
    bool requireConfirm = existing?['requireConfirm'] == true;
    bool confirmPublicChecked = false;
    final canPin = hasPermission('announce:pin');
    final canAll = hasPermission('announce:all');
    final canPublic = hasPermission('announce:public');
    final announceDepts = grantedDepartmentIdsFor('announce:write');
    final deptMap = <String, String>{
      for (final d in assignableDepartments)
        if (admin || announceDepts.contains(safeStr(d['id']).toLowerCase()))
          safeStr(d['id']): safeStr(d['name']),
    };
    final me = safeStr(data?['user']).toLowerCase();
    // 授课关系、班主任关系与显式班级/院系授权并集
    final myClassIds = {
      for (final c in rows('courses'))
        if (safeStr(c['teacherId']).toLowerCase() == me)
          safeStr(c['classId']).toLowerCase(),
      for (final cl in myHeadTeacherClasses)
        safeStr(cl['id']).toLowerCase(),
      for (final g in myPermissionGrants)
        if (g['active'] == true &&
            g['deny'] != true &&
            safeStr(g['permission']).toLowerCase() == 'announce:write' &&
            safeStr(g['scopeType']).toLowerCase() == 'class')
          safeStr(g['scopeId']).toLowerCase(),
    };
    final allowedClassChoices = <String, String>{
      for (final cl in classes)
        if (safeInt(cl['active'], 1) == 1 &&
            (admin ||
                hasGlobalGrant('announce:write') ||
                announceDepts.contains(safeStr(cl['departmentId']).toLowerCase()) ||
                myClassIds.contains(safeStr(cl['id']).toLowerCase())))
          safeStr(cl['id']): safeStr(cl['name']),
    };
    // B16: 年级只能从现有在册班级 Grade 去重值下拉选择，禁止自由文本
    final gradeList = classes
        .where((cl) => safeInt(cl['active'], 1) == 1 && safeStr(cl['grade']).isNotEmpty)
        .map((cl) => safeStr(cl['grade']))
        .toSet()
        .toList()
      ..sort();
    final gradeMap = <String, String>{
      for (final g in gradeList) g: gradeText(g),
    };
    final roleMap = <String, String>{
      'student': '学生',
      'teacher': '教师',
      'maintainer': '维修专员',
      'dept_admin': '院系管理员',
      'observer': '只读观察员',
      'admin': '系统管理员',
    };
    final scopeChoices = <String, String>{
      if (canAll) 'allLoggedIn': '全校登录师生',
      if (canPublic) 'public': '公开访客与全校可见',
      if (deptMap.isNotEmpty) 'department': '按所属院系定向投放',
      if ((canAll || hasGlobalGrant('announce:write')) && gradeMap.isNotEmpty)
        'grade': '按年级定向投放',
      if (allowedClassChoices.isNotEmpty) 'class': '按班级定向投放',
      if (canAll || hasGlobalGrant('announce:write')) 'role': '按角色定向投放',
    };
    var existingScope = safeStr(existing?['targetScope']);
    if (existingScope == 'all') existingScope = 'allLoggedIn';
    final existingVal = safeStr(existing?['targetValue']);
    if (isEdit &&
        existingScope.isNotEmpty &&
        !scopeChoices.containsKey(existingScope)) {
      scopeChoices[existingScope] = switch (existingScope) {
        'allLoggedIn' => '全校登录师生（保持原范围）',
        'public' => '公开访客可见（保持原范围）',
        'department' => '原定向院系（保持原范围）',
        'grade' => '原定向年级（保持原范围）',
        'class' => '原定向班级（保持原范围）',
        'role' => '原定向角色（保持原范围）',
        _ => existingScope,
      };
    }
    if (isEdit &&
        existingScope == 'department' &&
        existingVal.isNotEmpty &&
        !deptMap.containsKey(existingVal)) {
      deptMap[existingVal] = departmentName(existingVal);
    }

    final initial = announcementEditorInitial(
      teacherOnly: !canAll && deptMap.isEmpty,
      isEdit: isEdit,
      existingScope: presetClassId.isNotEmpty && !isEdit
          ? 'class'
          : (existingScope == 'allLoggedIn' ? 'all' : existingScope),
      existingValue: presetClassId.isNotEmpty && !isEdit
          ? presetClassId
          : existingVal,
      classChoices: allowedClassChoices,
      allClasses: {
        for (final cl in classes) safeStr(cl['id']): safeStr(cl['name']),
      },
    );
    String scope = presetClassId.isNotEmpty && !isEdit
        ? 'class'
        : (initial.scope == 'all' ? 'allLoggedIn' : initial.scope);
    if (scopeChoices.isNotEmpty && !scopeChoices.containsKey(scope)) {
      scope = scopeChoices.keys.first;
    }
    final classMap = initial.classChoices;
    String selectedClassId = presetClassId.isNotEmpty &&
            !isEdit &&
            classMap.containsKey(presetClassId)
        ? presetClassId
        : initial.classId;
    String selectedDeptId =
        existingScope == 'department' && deptMap.containsKey(existingVal)
        ? existingVal
        : (deptMap.isNotEmpty ? deptMap.keys.first : '');
    String selectedGrade =
        existingScope == 'grade' && gradeMap.containsKey(existingVal)
        ? existingVal
        : (gradeMap.isNotEmpty ? gradeMap.keys.first : '');
    String selectedRole =
        existingScope == 'role' && roleMap.containsKey(existingVal)
        ? existingVal
        : 'student';
    String errMsg = '';
    bool busy = false;
    bool previewLoading = false;
    RowData? previewData;
    String previewErr = '';
    bool previewInitialized = false;
    int previewSeq = 0;

    String currentTargetVal() => switch (scope) {
      'grade' => selectedGrade,
      'department' => selectedDeptId,
      'class' => selectedClassId,
      'role' => selectedRole,
      _ => '',
    };

    Future<void> runPreview(
      BuildContext modalContext,
      void Function(VoidCallback) setModalState,
    ) async {
      final seq = ++previewSeq;
      final tv = currentTargetVal();
      if (scope != 'allLoggedIn' && scope != 'public' && tv.isEmpty) {
        if (modalContext.mounted) {
          setModalState(() {
            previewData = null;
            previewLoading = false;
            previewErr = '请先选择具体的投放目标';
          });
        }
        return;
      }
      if (modalContext.mounted) {
        setModalState(() {
          previewLoading = true;
          previewErr = '';
        });
      }
      try {
        final res = await api.send(ApiPaths.announceAction, {
          'action': 'preview',
          'targetScope': scope,
          'targetValue': tv,
        });
        if (!modalContext.mounted || seq != previewSeq) return;
        setModalState(() {
          previewData = res;
          previewLoading = false;
        });
      } catch (e) {
        if (!modalContext.mounted || seq != previewSeq) return;
        setModalState(() {
          previewData = null;
          previewLoading = false;
          previewErr = e.toString().replaceFirst('Exception: ', '');
        });
      }
    }

    try {
      await showGlassModal(
        builder: (c) => StatefulBuilder(
          builder: (c, setModalState) {
            if (!previewInitialized) {
              previewInitialized = true;
              unawaited(runPreview(c, setModalState));
            }
            final previewBlocked = previewData?['blocked'] == true;
            final previewWarn = safeStr(previewData?['warning']);
            final zeroTargets = (previewData?['zeroTargets'] is List)
                ? (previewData!['zeroTargets'] as List)
                      .map((e) => safeStr(e))
                      .where((e) => e.isNotEmpty)
                      .toList()
                : <String>[];
            final pinPoolHint = switch (scope) {
              'department' => '院系置顶池（上限 3 条，默认 7 天）',
              'class' => '班级置顶池（上限 2 条，默认 7 天）',
              _ => '全校置顶池（上限 5 条，默认 7 天）',
            };
            return GlassDialog(
              maxWidth: 560,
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
                  if (isEdit) ...[
                    const SizedBox(height: 8),
                    TextField(
                      controller: changeNoteCtrl,
                      maxLength: 200,
                      decoration: const InputDecoration(
                        labelText: '变更说明（修改正文后将随站内通知发送给原受众）',
                        hintText: '例如：更正活动地点为 A 座 201',
                        counterText: '',
                      ),
                    ),
                  ],
                  if (scopeChoices.length > 1) ...[
                    const SizedBox(height: 10),
                    GlassSelectField(
                      title: '投放范围',
                      value: scope,
                      choices: scopeChoices,
                      expanded: true,
                      showLabelCaption: true,
                      onChanged: (v) {
                        setModalState(() {
                          scope = v;
                          confirmPublicChecked = false;
                        });
                        unawaited(runPreview(c, setModalState));
                      },
                    ),
                  ],
                  if (scope == 'department' && deptMap.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    GlassSelectField(
                      title: '目标院系',
                      value: selectedDeptId,
                      choices: deptMap,
                      expanded: true,
                      showLabelCaption: true,
                      onChanged: (v) {
                        setModalState(() => selectedDeptId = v);
                        unawaited(runPreview(c, setModalState));
                      },
                    ),
                  ] else if (scope == 'grade' && gradeMap.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    GlassSelectField(
                      title: '目标年级（在册年级下拉）',
                      value: selectedGrade,
                      choices: gradeMap,
                      expanded: true,
                      showLabelCaption: true,
                      onChanged: (v) {
                        setModalState(() => selectedGrade = v);
                        unawaited(runPreview(c, setModalState));
                      },
                    ),
                  ] else if (scope == 'class' && classMap.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    GlassSelectField(
                      title: '目标班级',
                      value: selectedClassId,
                      choices: classMap,
                      expanded: true,
                      showLabelCaption: true,
                      onChanged: (v) {
                        setModalState(() => selectedClassId = v);
                        unawaited(runPreview(c, setModalState));
                      },
                    ),
                  ] else if (scope == 'role') ...[
                    const SizedBox(height: 10),
                    GlassSelectField(
                      title: '目标角色',
                      value: selectedRole,
                      choices: roleMap,
                      expanded: true,
                      showLabelCaption: true,
                      onChanged: (v) {
                        setModalState(() => selectedRole = v);
                        unawaited(runPreview(c, setModalState));
                      },
                    ),
                  ],
                  const SizedBox(height: 10),
                  // §8.6 + B16: 实时受众构成预览与零受众拦截卡片
                  Container(
                    padding: const EdgeInsets.all(11),
                    decoration: BoxDecoration(
                      color: previewBlocked
                          ? pal.busyColor.withValues(alpha: 0.1)
                          : pal.cardFill,
                      borderRadius: BorderRadius.circular(11),
                      border: Border.all(
                        color: previewBlocked
                            ? pal.busyColor.withValues(alpha: 0.45)
                            : pal.glassBorder,
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(
                              previewBlocked
                                  ? Icons.block_rounded
                                  : Icons.groups_rounded,
                              size: 16,
                              color: previewBlocked ? pal.busyColor : pal.accent,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: label(
                                previewLoading
                                    ? '正在计算预计受众构成…'
                                    : previewErr.isNotEmpty
                                    ? previewErr
                                    : '预计站内通知受众：${safeInt(previewData?['total'])} 人'
                                      '（学生 ${safeInt(previewData?['students'])} · 班主任 ${safeInt(previewData?['headTeachers'])} · 其他教职工 ${safeInt(previewData?['staff'])}）',
                                size: 13,
                                weight: FontWeight.w600,
                                color: previewBlocked
                                    ? pal.busyColor
                                    : pal.ink,
                                tabularFigures: true,
                              ),
                            ),
                            GlassButton(
                              compact: true,
                              text: '刷新预览',
                              onPressed: previewLoading
                                  ? null
                                  : () => runPreview(c, setModalState),
                            ),
                          ],
                        ),
                        if (zeroTargets.isNotEmpty) ...[
                          const SizedBox(height: 4),
                          label(
                            '零受众拦截：${zeroTargets.join('、')} 当前无启用中受众，不可发布',
                            size: HigTokens.footnote,
                            color: pal.busyColor,
                            weight: FontWeight.w600,
                          ),
                        ],
                        if (previewWarn.isNotEmpty) ...[
                          const SizedBox(height: 4),
                          label(
                            previewWarn,
                            size: HigTokens.footnote,
                            color: pal.warnColor,
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (scope == 'public') ...[
                    const SizedBox(height: 8),
                    InkWell(
                      onTap: () => setModalState(
                        () => confirmPublicChecked = !confirmPublicChecked,
                      ),
                      child: Row(
                        children: [
                          Checkbox(
                            value: confirmPublicChecked,
                            onChanged: (v) => setModalState(
                              () => confirmPublicChecked = v ?? false,
                            ),
                          ),
                          Expanded(
                            child: label(
                              '我确认本公告面向未登录访客公开可见，且不含内部敏感信息',
                              size: 13,
                              color: pal.warnColor,
                              weight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      if (canPin || pinned == 1)
                        Expanded(
                          child: GlassSelectField(
                            title: '重要程度',
                            value: '$pinned',
                            choices: {
                              '0': '普通校园公告',
                              if (canPin || pinned == 1) '1': '重要置顶公告',
                            },
                            expanded: true,
                            showLabelCaption: true,
                            onChanged: (v) => setModalState(
                              () => pinned = int.tryParse(v) ?? 0,
                            ),
                          ),
                        ),
                      if (canPin || pinned == 1) const SizedBox(width: 8),
                      Expanded(
                        child: InkWell(
                          onTap: () => setModalState(
                            () => requireConfirm = !requireConfirm,
                          ),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 8,
                            ),
                            decoration: BoxDecoration(
                              color: pal.inputFill,
                              borderRadius: BorderRadius.circular(11),
                              border: Border.all(color: pal.glassBorder),
                            ),
                            child: Row(
                              children: [
                                Checkbox(
                                  value: requireConfirm,
                                  onChanged: (v) => setModalState(
                                    () => requireConfirm = v ?? false,
                                  ),
                                ),
                                Expanded(
                                  child: label(
                                    '要求受众「确认收到」',
                                    size: 13,
                                    weight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (pinned == 1) ...[
                    const SizedBox(height: 8),
                    TextField(
                      controller: pinExpCtrl,
                      decoration: InputDecoration(
                        labelText: '置顶到期时间（留空默认 7 天，最长 30 天）',
                        hintText: 'YYYY-MM-DD HH:mm',
                        helperText: pinPoolHint,
                      ),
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
                  onPressed: (busy || previewBlocked)
                      ? null
                      : () async {
                          final t = titleCtrl.text.trim();
                          final b = bodyCtrl.text.trim();
                          if (t.isEmpty || b.isEmpty) {
                            setModalState(() => errMsg = '请填写公告标题与正文');
                            return;
                          }
                          if (scope == 'public' && !confirmPublicChecked) {
                            setModalState(
                              () => errMsg = '请先勾选确认本公告对未登录访客公开可见',
                            );
                            return;
                          }
                          final tv = currentTargetVal();
                          if (scope == 'department' && tv.isEmpty) {
                            setModalState(() => errMsg = '请选择要投放的目标院系');
                            return;
                          }
                          if (scope == 'class' && tv.isEmpty) {
                            setModalState(() => errMsg = '暂无可投放的班级');
                            return;
                          }
                          if (scope == 'grade' && tv.isEmpty) {
                            setModalState(() => errMsg = '请从下拉列表选择目标年级');
                            return;
                          }
                          final timeRe = RegExp(
                            r'^\d{4}-\d{2}-\d{2}[ T]\d{2}:\d{2}$',
                          );
                          DateTime? parseWall(String v) => timeRe.hasMatch(v)
                              ? DateTime.tryParse(v.replaceFirst(' ', 'T'))
                              : null;
                          final pubText = pubCtrl.text.trim();
                          final expText = expCtrl.text.trim();
                          final pinExpText = pinExpCtrl.text.trim();
                          final pubAt = pubText.isEmpty
                              ? null
                              : parseWall(pubText);
                          final expAt = expText.isEmpty
                              ? null
                              : parseWall(expText);
                          final pinExpAt = pinExpText.isEmpty
                              ? null
                              : parseWall(pinExpText);
                          if ((pubText.isNotEmpty && pubAt == null) ||
                              (expText.isNotEmpty && expAt == null) ||
                              (pinExpText.isNotEmpty && pinExpAt == null)) {
                            setModalState(
                              () => errMsg = '时间请按 YYYY-MM-DD HH:mm 填写',
                            );
                            return;
                          }
                          if (pubAt != null &&
                              expAt != null &&
                              !expAt.isAfter(pubAt)) {
                            setModalState(
                              () => errMsg = '自动下架时间须晚于定时发布时间',
                            );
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
                            'requireConfirm': requireConfirm,
                            if (pinned == 1 && pinExpText.isNotEmpty)
                              'pinExpiresAt': pinExpText,
                            if (isEdit &&
                                changeNoteCtrl.text.trim().isNotEmpty)
                              'changeNote': changeNoteCtrl.text.trim(),
                          };
                          final res = await submitForResult(
                            isEdit
                                ? ApiPaths.announceUpdate
                                : ApiPaths.announce,
                            payload,
                          );
                          if (res != null) {
                            if (c.mounted) Navigator.of(c).pop();
                            message(
                              safeStr(
                                res['message'],
                                isEdit
                                    ? '公告已更新并发送站内通知'
                                    : (pubText.isNotEmpty
                                          ? '定时公告已创建'
                                          : '公告已发布并发送站内通知'),
                              ),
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
            );
          },
        ),
      );
    } finally {
      // 弹窗收起动画期间输入框仍在使用 controller，等动画结束再释放
      await Future<void>.delayed(const Duration(milliseconds: 400));
      titleCtrl.dispose();
      bodyCtrl.dispose();
      changeNoteCtrl.dispose();
      pubCtrl.dispose();
      expCtrl.dispose();
      pinExpCtrl.dispose();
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
    if (course != null && !canWriteCourseRow(course)) {
      message('无权跨院系修改该课程');
      return;
    }
    final classOptions = {
      for (final c in classes)
        if (canWriteCourseForClassId(safeStr(c['id'])))
          safeStr(c['id']): safeStr(c['name']),
    };
    if (classOptions.isEmpty) {
      message('当前院系范围内暂无可排课的在用班级，请先在班级管理中添加班级');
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

  Future<void> reserve(RowData r, {String initialPurpose = '', int initialAttendees = 1}) async {
    if (isReadOnlyObserver) {
      message('只读观察员账号仅限浏览与统计查阅，不可提交教室预约');
      return;
    }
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
      message('不能预约今天已过去的时段，请调整预约日期或开始时间');
      return;
    }
    final ruleBlock = bookingRuleBlock(r, snapDate);
    if (ruleBlock != null && !admin) {
      message(ruleBlock);
      return;
    }
    String repeatEndStr(int weeks) =>
        day(snapDate.add(Duration(days: (weeks - 1) * 7)));

    final mode = roomBookingMode(r);
    final cap = safeInt(r['capacity'], 1).clamp(1, 2000);
    final remSeats = remainingSeatsForSlot(r, snapDate, snapStart, snapEnd);
    final scheduleHits = personalScheduleConflicts(snapDate, snapStart, snapEnd);
    final modeHint = mode == 'seat'
        ? '按座预约（剩余 $remSeats/$cap 座${seatAutoApprove ? ' · 免审自动生效' : ''}）'
        : '包场独占（容量 $cap 座）';
    final warnSuffix = scheduleHits.isNotEmpty ? '\n提醒：${scheduleHits.first}' : '';

    final purposeInit = stripBookingSystemSuffix(
      initialPurpose.isNotEmpty ? initialPurpose : _purposeDraft,
    );
    _purposeDraft = '';
    final f = await form(
      '预约 ${roomName(snapRoomId)} · ${day(snapDate)} ${clock(snapStart)}-${clock(snapEnd)}',
      [
        _Field(
          'purpose',
          '预约用途（$modeHint）$warnSuffix',
          initial: purposeInit,
          maxLength: 260,
          maxLines: 3,
        ),
        if (mode != 'seat')
          _Field(
            'attendeeCount',
            '预计使用人数（1 至 $cap 人）',
            initial: '${initialAttendees.clamp(1, cap)}',
            maxLength: 4,
          ),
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
          'allowPartial',
          '周期冲突策略',
          initial: '0',
          options: {
            '0': '全有全无（任意一周冲突则不提交）',
            '1': '自动跳过冲突周，仅提交可用周次',
          },
        ),
        const _Field(
          'saveTemplate',
          '快捷模板',
          initial: '0',
          options: {
            '0': '仅提交本次申请',
            '1': '提交并同步保存到我的云端模板',
          },
        ),
        if (admin)
          const _Field(
            'overrideReason',
            '管理员特批原因（可选，留空则按普通规则校验）',
            initial: '',
            maxLength: 200,
          ),
      ],
      action: mode == 'seat' && seatAutoApprove ? '立即预约生效' : '提交申请',
    );
    if (f == null) return;
    final overrideReason = safeStr(f['overrideReason']).trim();
    final useOverride = admin && overrideReason.isNotEmpty;
    if (!useOverride) {
      final blocked = _recheckSlot(snapRoomId, snapDate, snapStart, snapEnd, '空闲');
      if (blocked != null) {
        _purposeDraft = f['purpose'] ?? '';
        message(blocked);
        return;
      }
    }
    if (mustChangePassword) {
      message('请先修改初始密码');
      changePassword(forced: true);
      return;
    }
    final parsedAtt = mode == 'seat'
        ? 1
        : (int.tryParse(safeStr(f['attendeeCount']).trim()) ?? 0);
    if (mode != 'seat' && (parsedAtt < 1 || parsedAtt > cap)) {
      _purposeDraft = f['purpose'] ?? '';
      message('预计使用人数须为 1 至 $cap 之间的整数');
      return;
    }
    if (_inFlightSubmits.contains(ApiPaths.book)) return;
    _inFlightSubmits.add(ApiPaths.book);
    final rep = int.tryParse(f['repeatWeeks'] ?? '1') ?? 1;
    final allowPartial = f['allowPartial'] == '1';
    String? retryPurpose;
    try {
      final res = await api.send(ApiPaths.book, {
        'room': snapRoomId,
        'date': day(snapDate),
        'start': snapStart,
        'end': snapEnd,
        'purpose': f['purpose'],
        'repeatWeeks': rep,
        'attendeeCount': parsedAtt,
        'allowPartial': allowPartial,
        if (useOverride) 'adminOverride': true,
        if (useOverride) 'overrideReason': overrideReason,
      });
      final synced = await refresh();
      final results = List<RowData>.from(
        (res['results'] as List? ?? const []).map(
          (e) => Map<String, dynamic>.from(e as Map),
        ),
      );
      final createdCnt = safeInt(res['createdCount'], results.length);
      final skippedCnt = safeInt(res['skippedCount']);
      final warnings = (res['scheduleWarnings'] as List? ?? const [])
          .map((e) => e.toString())
          .toList();
      if (f['saveTemplate'] == '1' && createdCnt > 0) {
        final pText = stripBookingSystemSuffix(safeStr(f['purpose']));
        final title = pText.characters.length > 12
            ? pText.characters.take(12).toString()
            : (pText.isEmpty ? '常用预约' : pText);
        await submit(ApiPaths.bookTemplate, {
          'action': 'upsert',
          'title': title,
          'roomId': snapRoomId,
          'start': snapStart,
          'end': snapEnd,
          'purpose': pText,
          'attendeeCount': parsedAtt,
        });
      }
      if (rep > 1 && results.isNotEmpty) {
        await _showRepeatBookingResultsModal(
          '周期预约逐周结果 · ${day(snapDate)} 至 ${repeatEndStr(rep)}',
          '共 $rep 周：成功 $createdCnt 周，跳过/冲突 $skippedCnt 周${synced ? '' : '（数据同步失败，请手动刷新）'}',
          results,
        );
      } else if (!synced) {
        message('预约已写入服务器，但刷新最新数据失败，请手动刷新');
      } else if (warnings.isNotEmpty) {
        message(
          '${mode == 'seat' && seatAutoApprove ? '按座预约已自动生效' : '预约申请已提交'}（提醒：${warnings.first}）',
        );
      } else {
        message(
          mode == 'seat' && seatAutoApprove
              ? '按座预约已自动生效，请按时签到使用'
              : '预约申请已提交，审核结果将通过右上角通知中心推送',
        );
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
    if (retryPurpose != null && signed) {
      reserve(r, initialPurpose: retryPurpose, initialAttendees: parsedAtt);
    }
  }

  Future<void> joinWaitlist(RowData r, {String initialPurpose = ''}) async {
    if (isReadOnlyObserver) {
      message('只读观察员账号仅限浏览与统计查阅，不可加入教室候补队列');
      return;
    }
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
    final mode = roomBookingMode(r);
    final cap = safeInt(r['capacity'], 1).clamp(1, 2000);
    final purposeInit = stripBookingSystemSuffix(
      initialPurpose.isNotEmpty ? initialPurpose : _purposeDraft,
    );
    _purposeDraft = '';
    final f = await form(
      '加入候补 · ${roomName(snapRoomId)} · ${day(snapDate)} ${clock(snapStart)}-${clock(snapEnd)}',
      [
        _Field(
          'purpose',
          '候补借用用途（${mode == 'seat' ? '按座候补 · 1 座' : '包场独占 · 容量 $cap 座'}）',
          initial: purposeInit,
          maxLength: 260,
        ),
        if (mode != 'seat')
          _Field(
            'attendeeCount',
            '预计使用人数（1 至 $cap 人）',
            initial: '1',
            maxLength: 4,
          ),
      ],
      action: '加入候补队列',
    );
    if (f == null) return;
    final parsedAtt = mode == 'seat'
        ? 1
        : (int.tryParse(safeStr(f['attendeeCount']).trim()) ?? 0);
    if (mode != 'seat' && (parsedAtt < 1 || parsedAtt > cap)) {
      _purposeDraft = f['purpose'] ?? '';
      message('预计使用人数须为 1 至 $cap 之间的整数');
      return;
    }
    final blocked = _recheckSlot(snapRoomId, snapDate, snapStart, snapEnd, '已预约');
    if (blocked != null) {
      _purposeDraft = f['purpose'] ?? '';
      message(blocked == '该时段当前状态为「空闲」，请重新选择'
          ? '该时段已空出，可以直接预约'
          : blocked);
      return;
    }
    final res = await submitForResult(ApiPaths.waitlist, {
      'room': snapRoomId,
      'date': day(snapDate),
      'start': snapStart,
      'end': snapEnd,
      'purpose': f['purpose'],
      'attendeeCount': parsedAtt,
    });
    if (res != null) {
      final rank = safeInt(res['queueRank']);
      final total = safeInt(res['queueTotal']);
      message(
        rank > 0 && total > 0
            ? '已加入候补队列（当前排第 $rank/$total 位），空位释放后将发送限时确认通知'
            : '已加入候补队列，空位释放后将发送限时确认通知',
      );
    } else if (mounted && signed) {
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
                !isReadOnlyObserver &&
                curSt == '空闲' &&
                !isSelectedSlotInPast &&
                isBookableRoom(liveR) &&
                ruleOk;
            // Only allow waitlist when room is occupied by a cancellable booking (NOT class or maintenance, F-32)
            final canWaitlistNow =
                !isReadOnlyObserver &&
                curSt == '已预约' &&
                !isSelectedSlotInPast &&
                isBookableRoom(liveR) &&
                ruleOk;
            final mode = roomBookingMode(liveR);
            final cap = safeInt(liveR['capacity'], 1);
            final remSeats = mode == 'seat' && curSt == '空闲'
                ? remainingSeatsForSlot(liveR, date, start, end)
                : 0;
            final modeLabel = mode == 'seat'
                ? (curSt == '空闲'
                      ? '按座预约（当前时段剩 $remSeats/$cap 座）'
                      : curSt == '维护中'
                      ? '按座预约（维护暂停）'
                      : curSt == '上课'
                      ? '按座预约（课程占用）'
                      : '按座预约（已满）')
                : (mode == 'exclusive' ? '包场独占' : safeStr(liveR['kind']));
            return GlassDialog(
              maxWidth: 530,
              title: roomName(rid),
              content: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  label(
                    '${safeInt(liveR['floor'])} 层 · $cap 座 · $modeLabel · ${safeStr(liveR['equipment'])}',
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
                          trailing: canWriteCourseRow(x)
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
                    String detail = '确定删除「${roomName(safeStr(liveR['id']))}」吗？';
                    bool blocked = false;
                    try {
                      final prev = await api.send(ApiPaths.adminRoomDelete, {
                        'id': liveR['id'],
                        'previewOnly': true,
                      });
                      final blockers = (prev['blockers'] as List? ?? const [])
                          .map((e) => e.toString())
                          .toList();
                      final imp = prev['impacts'] is Map ? prev['impacts'] as Map : const {};
                      if (blockers.isNotEmpty) {
                        blocked = true;
                        detail = '无法删除「${roomName(safeStr(liveR['id']))}」：${blockers.join('；')}。';
                      } else {
                        detail =
                            '删除影响预览：将清理该教室历史预约 ${imp['historicalBookings'] ?? 0} 条及相关已完成报修记录。\n确定永久删除「${roomName(safeStr(liveR['id']))}」吗？';
                      }
                    } catch (_) {}
                    if (blocked) {
                      message(detail);
                      return;
                    }
                    if (await confirmAction(
                      title: '确认删除教室空间（影响预览）',
                      body: detail,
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
              if (canWriteCourses &&
                  classes.any((cl) => canWriteCourseForClassId(safeStr(cl['id']))))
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
                  final bookable = isBookableRoom(r) && bookingRuleBlock(r, date) == null;
                  final st = bookable
                      ? status(r, date, start, end)
                      : '不开放预约';
                  final mode = roomBookingMode(r);
                  final cap = safeInt(r['capacity'], 1);
                  final remSeats = bookable && mode == 'seat' && st == '空闲'
                      ? remainingSeatsForSlot(r, date, start, end)
                      : 0;
                  final badgeText = bookable && mode == 'seat' && st == '空闲'
                      ? '剩 $remSeats/$cap 座'
                      : st;
                  final modeTag = mode == 'seat'
                      ? '按座预约'
                      : (mode == 'exclusive' ? '包场独占' : safeStr(r['kind']));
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
                          mode == 'seat'
                              ? Icons.event_seat_rounded
                              : Icons.meeting_room_rounded,
                          size: 19,
                          color: pal.accent,
                        ),
                      ),
                      title: label(
                        roomName(safeStr(r['id'])),
                        weight: FontWeight.w600,
                      ),
                      subtitle: label(
                        '${safeInt(r['floor'])} 层 · $cap 座 · $modeTag · ${safeStr(r['equipment'])}',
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
                          badgeText,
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
    String reason = '';
    if (!pass) {
      final f = await form(
        '批量审核为「$status」（${ids.length} 条）',
        const [
          _Field('reason', '原因说明（必填，2-300字）', maxLength: 300, maxLines: 2),
        ],
        action: '确认提交',
      );
      if (f == null) return;
      reason = safeStr(f['reason']).trim();
      if (reason.length < 2) {
        message('批量拒绝或退回须填写不少于 2 字的原因说明');
        return;
      }
    } else if (!await confirmAction(
      title: '批量通过',
      body: '确定将选中的 ${ids.length} 条申请审核为「已通过」吗？',
      confirmText: '通过',
    )) {
      return;
    }
    updateView(() => _batchReviewing = true);
    try {
      final res = await submitForResult(ApiPaths.adminBookingBatch, {
        'ids': ids,
        'status': status,
        if (reason.isNotEmpty) 'reason': reason,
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

  Future<void> _reviewSingleBooking(RowData b, String targetStatus, {bool applySeries = false}) async {
    String reason = '';
    if (targetStatus != '已通过') {
      final f = await form(
        '${targetStatus == '已撤销' ? '撤销已通过预约' : '审核预约：'}$targetStatus',
        [
          _Field(
            'reason',
            '${targetStatus == '需补充说明' ? '退回补充要求' : '原因说明'}（必填，2-300字）',
            maxLength: 300,
            maxLines: 2,
          ),
        ],
        action: '确认提交',
      );
      if (f == null) return;
      reason = safeStr(f['reason']).trim();
      if (reason.length < 2) {
        message('请填写不少于 2 字的原因说明');
        return;
      }
    }
    final res = await submitForResult(ApiPaths.adminBooking, {
      'id': b['id'],
      'status': targetStatus,
      if (reason.isNotEmpty) 'reason': reason,
      if (applySeries) 'applySeries': true,
    });
    if (res != null) {
      final cnt = safeInt(res['processedCount'], 1);
      message(cnt > 1 ? '已整组处理 $cnt 条周期预约为「$targetStatus」' : '预约已更新为「$targetStatus」');
    }
  }

  Future<void> _editBookingInPlace(RowData b) async {
    final st = safeStr(b['status']);
    final rm = _roomById[safeStr(b['room'])];
    final mode = rm != null ? roomBookingMode(rm) : safeStr(b['bookingMode']);
    final cap = rm != null ? safeInt(rm['capacity'], 60) : 60;
    final f = await form(
      st == '需补充说明'
          ? '补充说明重提 · ${roomName(safeStr(b['room']))}'
          : '原地改期 / 编辑 · ${roomName(safeStr(b['room']))}',
      [
        _Field('date', '预约日期（YYYY-MM-DD）', initial: safeStr(b['date']), maxLength: 16),
        _Field('start', '开始时间（HH:MM）', initial: clock(safeInt(b['start'], 840)), maxLength: 8),
        _Field('end', '结束时间（HH:MM）', initial: clock(safeInt(b['end'], 960)), maxLength: 8),
        _Field(
          'purpose',
          '预约用途',
          initial: stripBookingSystemSuffix(safeStr(b['purpose'])),
          maxLength: 260,
          maxLines: 3,
        ),
        if (mode != 'seat')
          _Field(
            'attendeeCount',
            '预计人数（1-$cap）',
            initial: '${safeInt(b['attendeeCount'], 1).clamp(1, cap)}',
            maxLength: 4,
          ),
      ],
      action: st == '需补充说明' ? '重新提交审核' : '保存修改',
    );
    if (f == null) return;
    int? parseHhMm(String raw) {
      final parts = raw.trim().split(':');
      if (parts.length != 2) return null;
      final h = int.tryParse(parts[0]);
      final m = int.tryParse(parts[1]);
      if (h == null || m == null || h < 0 || h > 23 || m < 0 || m > 59) return null;
      return h * 60 + m;
    }
    final newStart = parseHhMm(safeStr(f['start']));
    final newEnd = parseHhMm(safeStr(f['end']));
    if (newStart == null || newEnd == null || newEnd <= newStart) {
      message('请输入有效的起止时间（格式如 14:00）');
      return;
    }
    final newAtt = mode == 'seat' ? 1 : (int.tryParse(safeStr(f['attendeeCount']).trim()) ?? 1);
    final res = await submitForResult(ApiPaths.bookUpdate, {
      'id': b['id'],
      'action': st == '需补充说明' ? 'resubmit' : 'reschedule',
      'room': b['room'],
      'date': safeStr(f['date']).trim(),
      'start': newStart,
      'end': newEnd,
      'purpose': safeStr(f['purpose']).trim(),
      'attendeeCount': newAtt,
    });
    if (res != null) {
      message(safeStr(res['message'], '预约已更新'));
    }
  }

  Future<void> _showBookingTimelineModal(RowData b) async {
    final bid = safeStr(b['id']);
    final events = rows('bookingEvents')
        .where((e) => safeStr(e['targetId']) == bid)
        .toList();
    await showGlassModal<void>(
      builder: (c) => GlassDialog(
        maxWidth: 500,
        title: '流转记录 · ${roomName(safeStr(b['room']))}',
        content: events.isEmpty
            ? label('暂无状态流转事件记录', color: pal.muted)
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final ev in events)
                    Container(
                      padding: const EdgeInsets.symmetric(vertical: 7),
                      decoration: BoxDecoration(
                        border: Border(bottom: BorderSide(color: pal.line, width: 0.6)),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          label(
                            '${safeStr(ev['eventType'])}：${safeStr(ev['fromStatus'], '新建')} → ${safeStr(ev['toStatus'])}${safeInt(ev['isOverride']) == 1 ? ' [特批]' : ''}',
                            size: 13.5,
                            weight: FontWeight.w600,
                          ),
                          label(
                            '操作人：${safeStr(ev['actor'])} · ${safeStr(ev['created']).length >= 16 ? safeStr(ev['created']).substring(0, 16).replaceFirst('T', ' ') : safeStr(ev['created'])}',
                            size: 12.5,
                            color: pal.muted,
                            tabularFigures: true,
                          ),
                          if (safeStr(ev['reason']).isNotEmpty)
                            label(
                              '说明：${safeStr(ev['reason'])}',
                              size: 12.5,
                              color: pal.ink,
                            ),
                        ],
                      ),
                    ),
                ],
              ),
        actions: [
          GlassButton(primary: true, text: '关闭', onPressed: () => Navigator.pop(c)),
        ],
      ),
    );
  }

  Widget bookingsPage() {
    final waitlists = rows('waitlists');
    final bookings = rows('bookings');
    final myAccount = safeStr(data?['user']).toLowerCase();
    final stats = data?['myBookingStats'];
    bool canReviewRow(RowData b) =>
        canApproveBookings &&
        (safeStr(b['status']) == '待审核' || safeStr(b['status']) == '需补充说明') &&
        (b['canReview'] == true ||
            (b['canReview'] == null &&
                safeStr(b['owner']).toLowerCase() != myAccount));
    final pendingIds = bookings
        .where(canReviewRow)
        .map((b) => safeStr(b['id']))
        .toSet();
    _bookingSelection.retainWhere(pendingIds.contains);
    final allSelected =
        pendingIds.isNotEmpty && _bookingSelection.length == pendingIds.length;

    // A11: 审核队列按紧迫度（待审核置顶 + 距开场时间升序）排序，非审核项按时间倒序
    final orderedBookings = List<RowData>.from(bookings);
    orderedBookings.sort((a, b) {
      final aPend = canReviewRow(a) ? 0 : 1;
      final bPend = canReviewRow(b) ? 0 : 1;
      if (aPend != bPend) return aPend.compareTo(bPend);
      if (aPend == 0) {
        return safeInt(a['minutesToStart'], 999999)
            .compareTo(safeInt(b['minutesToStart'], 999999));
      }
      return safeStr(b['created']).compareTo(safeStr(a['created']));
    });

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (signed && stats is Map) ...[
          Container(
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: safeStr(stats['cooldownUntil']).isNotEmpty
                  ? pal.busyColor.withValues(alpha: 0.12)
                  : pal.cardFill,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: safeStr(stats['cooldownUntil']).isNotEmpty
                    ? pal.busyColor.withValues(alpha: 0.45)
                    : pal.glassBorder,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                label(
                  '我的预约额度：有效 ${safeInt(stats['activeFutureCount'])}/${safeInt(stats['maxFutureBookings'], 12)} 条'
                  ' · 待审 ${safeInt(stats['pendingUnits'])}/${safeInt(stats['maxPendingBookings'], 8)} 项'
                  ' · 本周 ${safeInt(stats['weeklyMinutes'])}/${safeInt(stats['maxWeeklyBookingMinutes'], 1200)} 分钟'
                  ' · 30天爽约 ${safeInt(stats['noShowCount'])}/${safeInt(stats['noShowThreshold'], 2)} 次',
                  size: 13.0,
                  color: pal.ink,
                  tabularFigures: true,
                ),
                if (safeStr(stats['cooldownUntil']).isNotEmpty) ...[
                  const SizedBox(height: 4),
                  label(
                    '当前处于爽约冷却期（至 ${safeStr(stats['cooldownUntil'])}），冷却期内暂停提交新预约与候补。',
                    size: 12.5,
                    color: pal.busyColor,
                    weight: FontWeight.w600,
                  ),
                ],
              ],
            ),
          ),
        ],
        if (signed && !isReadOnlyObserver && bookingTemplates.isNotEmpty) ...[
          section(
            '常用预约模板（云端同步）',
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (i, tpl) in bookingTemplates.indexed)
                  Padding(
                    padding: EdgeInsets.only(top: i == 0 ? 0 : 10),
                    child: BookingTemplateTile(
                      title: tpl.title,
                      subtitle:
                          '${roomName(tpl.roomId)} · ${clock(tpl.start)}-${clock(tpl.end)} · ${tpl.attendeeCount}人',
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
                        reserve(
                          rm,
                          initialPurpose: tpl.purpose,
                          initialAttendees: tpl.attendeeCount,
                        );
                      },
                      onDelete: () async {
                        if (tpl.id.isNotEmpty) {
                          await submit(ApiPaths.bookTemplate, {
                            'action': 'delete',
                            'id': tpl.id,
                          });
                        }
                      },
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 16),
        ],
        if (signed && waitlists.isNotEmpty) ...[
          section(
            canApproveBookings ? '教室候补队列' : '我的候补队列',
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final w in waitlists)
                  Builder(
                    builder: (_) {
                      final wStatus = safeStr(w['status']);
                      final rank = safeInt(w['queueRank']);
                      final total = safeInt(w['queueTotal']);
                      final rankLabel = rank > 0 && total > 0 ? ' · 排第 $rank/$total 位' : '';
                      final skipReason = safeStr(w['skipReason']);
                      final offeredUntil = safeStr(w['offeredUntil']);
                      final canConf = w['canConfirm'] == true;
                      final canDrop = (wStatus == '候补中' || wStatus == '待确认递补') &&
                          (admin || safeStr(w['owner']).toLowerCase() == myAccount);
                      return Container(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        decoration: BoxDecoration(
                          border: Border(bottom: BorderSide(color: pal.line, width: 0.6)),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            label(
                              '${roomName(safeStr(w['room']))} · $wStatus$rankLabel',
                              weight: FontWeight.w700,
                              color: wStatus == '待确认递补' ? pal.accent : pal.ink,
                            ),
                            const SizedBox(height: 2),
                            label(
                              '${safeStr(w['date'])} · ${clock(safeInt(w['start']))} — ${clock(safeInt(w['end']))} · ${safeStr(w['owner'])} · ${safeStr(w['purpose'])}',
                              size: 13.5,
                              color: pal.muted,
                              tabularFigures: true,
                            ),
                            if (wStatus == '待确认递补' && offeredUntil.isNotEmpty)
                              label(
                                '空位已为您保留，请于 ${offeredUntil.length >= 16 ? offeredUntil.substring(0, 16).replaceFirst('T', ' ') : offeredUntil} 前确认接受',
                                size: 12.5,
                                color: pal.accent,
                                weight: FontWeight.w600,
                              ),
                            if (skipReason.isNotEmpty)
                              label(
                                '队列说明：$skipReason',
                                size: 12.5,
                                color: pal.warnColor,
                              ),
                            if (canConf || canDrop) ...[
                              const SizedBox(height: 6),
                              Wrap(
                                spacing: 6,
                                runSpacing: 6,
                                children: [
                                  if (canConf) ...[
                                    GlassButton(
                                      compact: true,
                                      primary: true,
                                      text: '确认接受递补',
                                      onPressed: () async {
                                        final res = await submitForResult(ApiPaths.waitlistConfirm, {
                                          'id': w['id'],
                                          'decision': 'confirm',
                                        });
                                        if (res != null) {
                                          message(safeStr(res['message'], '递补已确认'));
                                        }
                                      },
                                    ),
                                    GlassButton(
                                      compact: true,
                                      text: '放弃递补',
                                      onPressed: () async {
                                        final res = await submitForResult(ApiPaths.waitlistConfirm, {
                                          'id': w['id'],
                                          'decision': 'decline',
                                        });
                                        if (res != null) {
                                          message(safeStr(res['message'], '已放弃递补'));
                                        }
                                      },
                                    ),
                                  ],
                                  if (canDrop && !canConf)
                                    GlassButton(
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
                                    ),
                                ],
                              ),
                            ],
                          ],
                        ),
                      );
                    },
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
              if (signed && bookings.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final tab in const ['全部', '待审核', '需补充说明', '已通过', '历史'])
                        GlassButton(
                          compact: true,
                          primary: _bookingStatusFilter == tab,
                          text: tab,
                          onPressed: () => updateView(() => _bookingStatusFilter = tab),
                        ),
                    ],
                  ),
                ),
              for (final b in orderedBookings.where((row) {
                final s = safeStr(row['status']);
                if (_bookingStatusFilter == '全部') return true;
                if (_bookingStatusFilter == '历史') {
                  return s != '待审核' && s != '需补充说明' && s != '已通过';
                }
                return s == _bookingStatusFilter;
              }))
                Builder(
                  builder: (_) {
                    final st = safeStr(b['status']);
                    final seriesId = safeStr(b['seriesId']);
                    final isMine =
                        safeStr(b['owner']).toLowerCase() == myAccount;
                    final canCancel =
                        (st == '待审核' || st == '已通过' || st == '需补充说明') &&
                        (isMine || admin) &&
                        !bookingEnded(b);
                    final selectable = canReviewRow(b);
                    final canRevoke = b['canRevoke'] == true;
                    final canCheckIn = b['canCheckIn'] == true;
                    final canEarlyEnd = b['canEarlyEnd'] == true;
                    final canEdit = b['canEdit'] == true;
                    final canRemind = b['canRemind'] == true;
                    final checkedIn = safeStr(b['checkedInAt']).isNotEmpty;
                    final attCount = safeInt(b['attendeeCount'], 1);
                    final bMode = safeStr(b['bookingMode']);
                    final modeText = bMode == 'seat' ? '按座' : '包场 $attCount人';
                    final appName = safeStr(b['applicantName'], safeStr(b['owner']));
                    final appDept = safeStr(b['applicantDepartment']);
                    final appClass = safeStr(b['applicantClass']);
                    final orgMeta = [appDept, appClass].where((x) => x.isNotEmpty).join(' · ');
                    final reviewReason = safeStr(b['reviewReason']);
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
                                checkedIn
                                    ? Icons.verified_rounded
                                    : Icons.event_available_rounded,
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
                                  '${roomName(safeStr(b['room']))} · $st · $modeText${checkedIn ? ' · 已签到' : ''}',
                                  weight: FontWeight.w700,
                                ),
                                const SizedBox(height: 3),
                                label(
                                  '${safeStr(b['date'])} · ${clock(safeInt(b['start']))} — ${clock(safeInt(b['end']))}\n'
                                  '$appName${orgMeta.isNotEmpty ? '（$orgMeta）' : ''} · ${safeStr(b['purpose'])}',
                                  size: 13.5,
                                  color: pal.muted,
                                  tabularFigures: true,
                                ),
                                if (reviewReason.isNotEmpty) ...[
                                  const SizedBox(height: 3),
                                  label(
                                    '说明：$reviewReason',
                                    size: 12.5,
                                    color: st == '已拒绝' || st == '已撤销' || st == '未签到爽约'
                                        ? pal.busyColor
                                        : pal.warnColor,
                                  ),
                                ],
                                const SizedBox(height: 8),
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 6,
                                  children: [
                                    if (selectable) ...[
                                      GlassButton(
                                        compact: true,
                                        primary: true,
                                        text: '通过',
                                        onPressed: () => _reviewSingleBooking(b, '已通过'),
                                      ),
                                      if (seriesId.isNotEmpty)
                                        GlassButton(
                                          compact: true,
                                          text: '整组通过',
                                          onPressed: () => _reviewSingleBooking(b, '已通过', applySeries: true),
                                        ),
                                      GlassButton(
                                        compact: true,
                                        text: '退回补充',
                                        onPressed: () => _reviewSingleBooking(b, '需补充说明'),
                                      ),
                                      GlassButton(
                                        compact: true,
                                        text: '拒绝',
                                        onPressed: () => _reviewSingleBooking(b, '已拒绝'),
                                      ),
                                    ],
                                    if (canRevoke)
                                      GlassButton(
                                        compact: true,
                                        text: '撤销通过',
                                        onPressed: () => _reviewSingleBooking(b, '已撤销'),
                                      ),
                                    if (canCheckIn)
                                      GlassButton(
                                        compact: true,
                                        primary: true,
                                        text: '签到',
                                        onPressed: () async {
                                          final res = await submitForResult(ApiPaths.bookUpdate, {
                                            'id': b['id'],
                                            'action': 'checkin',
                                          });
                                          if (res != null) message(safeStr(res['message'], '签到成功'));
                                        },
                                      ),
                                    if (canEarlyEnd)
                                      GlassButton(
                                        compact: true,
                                        text: '提前结束释放',
                                        onPressed: () async {
                                          if (await confirmAction(
                                            title: '提前结束并释放剩余时段',
                                            body: '确认提前结束当前使用？剩余时间将立即释放给其他师生或候补队列。',
                                            confirmText: '确认释放',
                                          )) {
                                            final res = await submitForResult(ApiPaths.bookUpdate, {
                                              'id': b['id'],
                                              'action': 'earlyEnd',
                                            });
                                            if (res != null) message(safeStr(res['message'], '已释放剩余时段'));
                                          }
                                        },
                                      ),
                                    if (canEdit)
                                      GlassButton(
                                        compact: true,
                                        text: st == '需补充说明' ? '补充重提' : '改期/编辑',
                                        onPressed: () => _editBookingInPlace(b),
                                      ),
                                    if (canRemind)
                                      GlassButton(
                                        compact: true,
                                        text: '催办审核',
                                        onPressed: () async {
                                          final res = await submitForResult(ApiPaths.bookUpdate, {
                                            'id': b['id'],
                                            'action': 'remind',
                                          });
                                          if (res != null) message(safeStr(res['message'], '已发送催办提醒'));
                                        },
                                      ),
                                    if (canCancel && !canEarlyEnd) ...[
                                      GlassButton(
                                        compact: true,
                                        text: '取消预约',
                                        onPressed: () async {
                                          String cancelReason = '';
                                          if (!isMine) {
                                            final rf = await form(
                                              '代取消他人预约',
                                              const [
                                                _Field('reason', '取消原因（必填，2-300字）', maxLength: 300),
                                              ],
                                              action: '确认取消',
                                            );
                                            if (rf == null) return;
                                            cancelReason = safeStr(rf['reason']).trim();
                                            if (cancelReason.length < 2) {
                                              message('请填写不少于 2 字的取消原因');
                                              return;
                                            }
                                          } else if (!await confirmAction(
                                            title: '确认取消预约',
                                            body:
                                                '确定取消 ${safeStr(b['date'])} ${clock(safeInt(b['start']))}-${clock(safeInt(b['end']))} ${roomName(safeStr(b['room']))} 的预约吗？',
                                            confirmText: '确认取消',
                                          )) {
                                            return;
                                          }
                                          if (await submit(ApiPaths.bookCancel, {
                                            'id': b['id'],
                                            'cancelSeries': false,
                                            if (cancelReason.isNotEmpty) 'reason': cancelReason,
                                          })) {
                                            message('预约已取消并释放空间');
                                          }
                                        },
                                      ),
                                      if (seriesId.isNotEmpty && isMine)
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
                                            _userPickedSlot = true;
                                          });
                                          reserve(
                                            rm,
                                            initialPurpose: stripBookingSystemSuffix(
                                              safeStr(b['purpose']),
                                            ),
                                            initialAttendees: attCount,
                                          );
                                        },
                                      ),
                                      GlassButton(
                                        compact: true,
                                        text: '存为模板',
                                        onPressed: () async {
                                          final pText = stripBookingSystemSuffix(
                                            safeStr(b['purpose']),
                                          );
                                          final title = pText.characters.length > 12
                                              ? pText.characters.take(12).toString()
                                              : (pText.isEmpty ? '常用预约' : pText);
                                          if (await submit(ApiPaths.bookTemplate, {
                                            'action': 'upsert',
                                            'title': title,
                                            'roomId': safeStr(b['room']),
                                            'start': safeInt(b['start'], 840),
                                            'end': safeInt(b['end'], 960),
                                            'purpose': pText,
                                            'attendeeCount': attCount,
                                          })) {
                                            message('已同步保存到云端常用模板');
                                          }
                                        },
                                      ),
                                    ],
                                    GlassButton(
                                      compact: true,
                                      text: '流转记录',
                                      onPressed: () => _showBookingTimelineModal(b),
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
    if (isReadOnlyObserver) {
      message('只读观察员账号仅限浏览与统计查阅，不可提交设施报修工单');
      return;
    }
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
                  final existingId = safeStr(e.data['existingId']);
                  final choice = await showGlassModal<String>(
                    builder: (dc) => GlassDialog(
                      maxWidth: 440,
                      title: '检测到同位置未完成工单',
                      content: label(e.message, size: 13.5, color: pal.ink),
                      actions: [
                        GlassButton(
                          text: '取消',
                          onPressed: () => Navigator.pop(dc, 'cancel'),
                        ),
                        if (existingId.isNotEmpty)
                          GlassButton(
                            primary: true,
                            text: '关注现有工单',
                            onPressed: () => Navigator.pop(dc, 'follow'),
                          ),
                        GlassButton(
                          text: '仍然新建',
                          onPressed: () => Navigator.pop(dc, 'create'),
                        ),
                      ],
                    ),
                  );
                  if (choice == 'follow' && existingId.isNotEmpty && c.mounted) {
                    if (await submit(ApiPaths.repairAction, {
                      'id': existingId,
                      'action': 'follow',
                    })) {
                      if (c.mounted) Navigator.of(c).pop();
                      message('已关注现有报修工单，后续维修进度将同步通知您');
                    }
                  } else if (choice == 'create' && c.mounted) {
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
    // B2: 不默认预选 5 星，强制报修人主动选择星级；支持 7 天内修改已有评价
    int stars = safeInt(r['rating']).clamp(0, 5);
    final fbCtrl = TextEditingController(text: safeStr(r['feedback']));
    bool busy = false;
    try {
      await showGlassModal(
        builder: (c) => StatefulBuilder(
          builder: (c, setModalState) => GlassDialog(
            maxWidth: 440,
            title: safeInt(r['rating']) > 0 ? '修改维修满意度评价' : '维修满意度评价',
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
                if (stars == 0)
                  Center(
                    child: label('请点击星级进行评分（1-5 星）', size: 12.5, color: pal.warnColor),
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
                onPressed: busy || stars == 0
                    ? null
                    : () async {
                        setModalState(() => busy = true);
                        final res = await submitForResult(ApiPaths.repairRate, {
                          'id': r['id'],
                          'action': 'rate',
                          'rating': stars,
                          'feedback': fbCtrl.text.trim(),
                        });
                        if (res != null) {
                          if (c.mounted) Navigator.of(c).pop();
                          message(safeStr(res['message'], '感谢您的 $stars 星评价'));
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

  Future<void> startRepairProcessing(RowData r, {bool isExtend = false}) async {
    final now = campusNow;
    String fmt(DateTime dt) =>
        '${day(dt)}T${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}:00+08:00';
    final opts = <String, String>{
      fmt(now.add(const Duration(hours: 2))): '约 2 小时后恢复',
      fmt(now.add(const Duration(hours: 4))): '约 4 小时后恢复',
      fmt(now.add(const Duration(hours: 8))): '约 8 小时后恢复',
      fmt(now.add(const Duration(hours: 24))): '约 24 小时后恢复',
    };
    final hasRoom = safeStr(r['room']).isNotEmpty;
    final scopeOpts = <String, String>{
      if (hasRoom) 'room': '封锁本教室（不可预约）',
      'building': '封锁整栋楼（高危/水电主干）',
      'none': '不封锁空间（轻微故障不影响上课预约）',
    };
    final curScope = safeStr(r['impactScope'], hasRoom ? 'room' : 'building');
    final f = await form(
      isExtend ? '更新预计恢复时间（延期）' : '开始维修 · 设定恢复时间与影响范围',
      [
        _Field(
          'expectedEnd',
          '预计恢复时间',
          initial: opts.keys.elementAt(1),
          options: opts,
        ),
        _Field(
          'impactScope',
          '空间封锁影响范围',
          initial: scopeOpts.containsKey(curScope) ? curScope : scopeOpts.keys.first,
          options: scopeOpts,
        ),
        if (isExtend)
          const _Field('reason', '延期原因说明（必填，2-300字）', maxLength: 300, maxLines: 2),
      ],
      action: isExtend ? '确认延期' : '确认开始处理',
    );
    if (f != null) {
      final res = await submitForResult(ApiPaths.adminRepair, {
        'id': r['id'],
        'action': isExtend ? 'extend' : 'start',
        'expectedEnd': f['expectedEnd'],
        'impactScope': f['impactScope'],
        if (isExtend) 'reason': safeStr(f['reason']).trim(),
      });
      if (res != null) {
        message(safeStr(res['message'], isExtend ? '已更新延期' : '已开始处理'));
      }
    }
  }

  Future<void> _openRepairDetailModal(RowData r) async {
    final rid = safeStr(r['id']);
    final locText = safeStr(r['room']).isEmpty
        ? buildingName(safeStr(r['building']))
        : roomName(safeStr(r['room']));
    final msgCtrl = TextEditingController();
    bool sending = false;
    try {
      await showGlassModal<void>(
        builder: (c) => ValueListenableBuilder<int>(
          valueListenable: dataRevision,
          builder: (c, _, __) => StatefulBuilder(
            builder: (c, setM) {
              final live = rows('repairs').firstWhere(
                (x) => safeStr(x['id']) == rid,
                orElse: () => r,
              );
              final msgs = rows('repairMessages')
                  .where((m) => safeStr(m['repairId']) == rid)
                  .toList();
              final events = rows('repairEvents')
                  .where((e) => safeStr(e['repairId']) == rid)
                  .toList();
              final extraPhotos = (live['extraPhotos'] as List? ?? const [])
                  .whereType<Map>()
                  .map((e) => Map<String, dynamic>.from(e))
                  .toList();
              final actions = (live['allowedActions'] as List? ?? const [])
                  .map((e) => e.toString())
                  .toSet();
              return GlassDialog(
                maxWidth: 560,
                title: '工单详情与留言 · $locText',
                content: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    label(
                      '${safeStr(live['category'])} · ${safeStr(live['urgency'])} · ${safeStr(live['status'])}'
                      '${safeStr(live['assigneeName']).isNotEmpty ? ' · 处理人：${safeStr(live['assigneeName'])}' : ' · 待认领'}',
                      size: 13.5,
                      weight: FontWeight.w700,
                    ),
                    const SizedBox(height: 4),
                    label(safeStr(live['note']), size: 13.5, color: pal.ink),
                    if (safeStr(live['reporterPhone']).isNotEmpty) ...[
                      const SizedBox(height: 4),
                      label(
                        '报修人：${safeStr(live['reporterName'])}（${safeStr(live['reporterOrg'])}）· 联系电话：${safeStr(live['reporterPhone'])}',
                        size: 12.5,
                        color: pal.accent,
                        weight: FontWeight.w600,
                      ),
                    ],
                    if (extraPhotos.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final (idx, p) in extraPhotos.indexed)
                            GlassButton(
                              compact: true,
                              icon: Icons.photo_outlined,
                              text: safeStr(p['kind']) == 'after'
                                  ? '完工照 ${idx + 1}'
                                  : '补充照 ${idx + 1}',
                              onPressed: () async {
                                try {
                                  final res = await api.getJson(ApiPaths.repairPhoto, {
                                    'id': rid,
                                    'photoId': safeStr(p['id']),
                                  });
                                  final bytes = _decodeDataUrlImage(safeStr(res['photoData']));
                                  if (bytes == null || !mounted) return;
                                  await showGlassModal<void>(
                                    builder: (pc) => GlassDialog(
                                      maxWidth: 520,
                                      title: safeStr(p['kind']) == 'after' ? '完工现场照片' : '故障补充照片',
                                      content: ClipRRect(
                                        borderRadius: BorderRadius.circular(12),
                                        child: Image.memory(bytes, fit: BoxFit.contain),
                                      ),
                                      actions: [
                                        GlassButton(primary: true, text: '关闭', onPressed: () => Navigator.pop(pc)),
                                      ],
                                    ),
                                  );
                                } catch (e) {
                                  message(e.toString().replaceFirst('Exception: ', ''));
                                }
                              },
                            ),
                        ],
                      ),
                    ],
                    Divider(color: pal.line),
                    label('工单留言（${msgs.length}）', size: 13, weight: FontWeight.w700),
                    const SizedBox(height: 4),
                    if (msgs.isEmpty)
                      label('暂无留言', size: 12.5, color: pal.muted)
                    else
                      for (final m in msgs)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 5),
                          child: label(
                            '${safeStr(m['author'])}：${safeStr(m['body'])}（${formatTimestamp(m['created'])}）',
                            size: 12.5,
                            color: pal.ink,
                          ),
                        ),
                    if (actions.contains('message')) ...[
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: msgCtrl,
                              maxLength: 500,
                              decoration: const InputDecoration(
                                labelText: '发送留言给报修人/处理人',
                                counterText: '',
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          GlassButton(
                            compact: true,
                            primary: true,
                            text: sending ? '发送中' : '发送',
                            onPressed: sending
                                ? null
                                : () async {
                                    final body = msgCtrl.text.trim();
                                    if (body.isEmpty) return;
                                    setM(() => sending = true);
                                    final res = await submitForResult(ApiPaths.repairAction, {
                                      'id': rid,
                                      'action': 'message',
                                      'body': body,
                                    });
                                    if (!c.mounted) return;
                                    setM(() => sending = false);
                                    if (res != null) msgCtrl.clear();
                                  },
                          ),
                        ],
                      ),
                    ],
                    Divider(color: pal.line),
                    label('流转时间线（${events.length}）', size: 13, weight: FontWeight.w700),
                    const SizedBox(height: 4),
                    for (final ev in events.take(12))
                      Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: label(
                          '${formatTimestamp(ev['created'])} · ${safeStr(ev['actor'])} · ${safeStr(ev['fromStatus'], '新建')} → ${safeStr(ev['toStatus'])}'
                          '${safeStr(ev['note']).isNotEmpty ? '（${safeStr(ev['note'])}）' : ''}',
                          size: 12,
                          color: pal.muted,
                          tabularFigures: true,
                        ),
                      ),
                  ],
                ),
                actions: [
                  GlassButton(primary: true, text: '关闭', onPressed: () => Navigator.pop(c)),
                ],
              );
            },
          ),
        ),
      );
    } finally {
      msgCtrl.dispose();
    }
  }

  Future<void> _openMaintainerStatsModal() async {
    final stats = rows('maintainerStats');
    await showGlassModal<void>(
      builder: (c) => GlassDialog(
        maxWidth: 540,
        title: '维修专员个人绩效统计',
        content: stats.isEmpty
            ? label('暂无维修专员统计数据', color: pal.muted)
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final s in stats)
                    Container(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      decoration: BoxDecoration(
                        border: Border(bottom: BorderSide(color: pal.line, width: 0.6)),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          label(
                            '${safeStr(s['realName'])}（${safeStr(s['accountId'])}）',
                            weight: FontWeight.w700,
                          ),
                          label(
                            '处理中 ${safeInt(s['activeCount'])} · 完工 ${safeInt(s['completedCount'])} · 平均耗时 ${s['avgHours'] ?? 0}h'
                            ' · 均分 ${s['avgRating'] ?? 0}★（${safeInt(s['ratedCount'])}评） · 退单 ${safeInt(s['returnCount'])} · 超期 ${safeInt(s['overdueCount'])}',
                            size: 12.5,
                            color: pal.muted,
                            tabularFigures: true,
                          ),
                        ],
                      ),
                    ),
                ],
              ),
        actions: [
          GlassButton(primary: true, text: '关闭', onPressed: () => Navigator.pop(c)),
        ],
      ),
    );
  }

  Future<void> _pickMaintainerForRepair(RowData r, String action) async {
    final maintainers = rows('repairMaintainers');
    if (maintainers.isEmpty) {
      message('当前暂无可指派的启用中维修专员');
      return;
    }
    final opts = {
      for (final m in maintainers)
        safeStr(m['id']): '${safeStr(m['name'])}（${safeStr(m['id'])}）',
    };
    final f = await form(
      action == 'dispatch' ? '派单指定处理人' : '转派工单给其他处理人',
      [
        _Field('assigneeId', '目标处理人', initial: opts.keys.first, options: opts),
        if (action == 'transfer')
          const _Field('reason', '转派说明（选填）', optional: true, maxLength: 300),
      ],
      action: action == 'dispatch' ? '确认派单' : '确认转派',
    );
    if (f == null) return;
    final res = await submitForResult(ApiPaths.adminRepair, {
      'id': r['id'],
      'action': action,
      'assigneeId': f['assigneeId'],
      if (action == 'transfer') 'reason': safeStr(f['reason']).trim(),
    });
    if (res != null) {
      message(safeStr(res['message'], '操作成功'));
    }
  }

  Widget repairsPage() {
    final me = safeStr(data?['user']).toLowerCase();
    final allRepairs = rows('repairs');
    final filteredRepairs = !canManageRepairs
        ? allRepairs
        : allRepairs.where((r) {
            if (_repairViewTab == 'pool') {
              return safeStr(r['status']) == '待处理' && r['inMyScope'] == true;
            }
            if (_repairViewTab == 'mine') {
              return safeStr(r['assigneeId']).toLowerCase() == me ||
                  safeStr(r['owner']).toLowerCase() == me;
            }
            return true;
          }).toList();

    return section(
      canManageRepairs
          ? '维修专员工作台'
          : (seesAllRepairs ? '全校报修工单' : '我的设施报修'),
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (signed && canManageRepairs) ...[
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  GlassButton(
                    compact: true,
                    primary: _repairViewTab == 'pool',
                    text:
                        '待认领（${allRepairs.where((r) => safeStr(r['status']) == '待处理' && r['inMyScope'] == true).length}）',
                    onPressed: () => updateView(() => _repairViewTab = 'pool'),
                  ),
                  GlassButton(
                    compact: true,
                    primary: _repairViewTab == 'mine',
                    text:
                        '我的工单（${allRepairs.where((r) => safeStr(r['assigneeId']).toLowerCase() == me || safeStr(r['owner']).toLowerCase() == me).length}）',
                    onPressed: () => updateView(() => _repairViewTab = 'mine'),
                  ),
                  GlassButton(
                    compact: true,
                    primary: _repairViewTab == 'all',
                    text: '全部（${allRepairs.length}）',
                    onPressed: () => updateView(() => _repairViewTab = 'all'),
                  ),
                  GlassButton(
                    compact: true,
                    icon: Icons.bar_chart_rounded,
                    text: '绩效统计',
                    onPressed: _openMaintainerStatsModal,
                  ),
                ],
              ),
            ),
          ],
          if (!signed)
            GlassEmptyState(
              icon: Icons.handyman_rounded,
              title: '登录后可提交设施报修工单',
              actionText: '立即登录',
              actionIcon: Icons.login_rounded,
              onAction: account,
            )
          else if (filteredRepairs.isEmpty)
            GlassEmptyState(
              icon: Icons.verified_rounded,
              title: isReadOnlyObserver
                  ? '当前账号为只读观察员模式'
                  : (canManageRepairs && _repairViewTab == 'pool'
                        ? '您负责的工种与楼栋暂无待认领工单'
                        : '当前暂无报修工单'),
              actionText: isReadOnlyObserver ? null : '新建设施报修',
              actionIcon: isReadOnlyObserver ? null : Icons.add_rounded,
              onAction: isReadOnlyObserver ? null : newRepair,
            ),
          for (final r in filteredRepairs)
            Builder(
              builder: (_) {
                final st = safeStr(r['status']);
                final exp = formatTimestamp(r['expectedEnd']);
                final cat = safeStr(r['category'], '其他');
                final urg = safeStr(r['urgency'], '一般');
                final hasPhoto = r['hasPhoto'] == true;
                final rating = safeInt(r['rating']).clamp(0, 5);
                final feedback = safeStr(r['feedback']);
                final ratingReply = safeStr(r['ratingReply']);
                final assigneeName = safeStr(r['assigneeName']);
                final reporterName = safeStr(r['reporterName'], safeStr(r['owner']));
                final reporterOrg = safeStr(r['reporterOrg']);
                final reporterPhone = safeStr(r['reporterPhone']);
                final statusReason = safeStr(r['statusReason']);
                final overdue = r['overdue'] == true;
                final impact = safeStr(r['impactScope'], 'room');
                final impactText = impact == 'building'
                    ? '封锁整楼'
                    : (impact == 'none' ? '不封锁' : '封锁教室');
                final followerCnt = safeInt(r['followerCount']);
                final allowed = (r['allowedActions'] as List? ?? const [])
                    .map((e) => e.toString())
                    .toSet();
                final locText = safeStr(r['room']).isEmpty
                    ? buildingName(safeStr(r['building']))
                    : roomName(safeStr(r['room']));

                return Container(
                  margin: const EdgeInsets.only(bottom: 10),
                  padding: const EdgeInsets.all(13),
                  decoration: BoxDecoration(
                    color: pal.inputFill,
                    borderRadius: BorderRadius.circular(HigTokens.rCard),
                    border: Border.all(
                      color: overdue
                          ? pal.busyColor.withValues(alpha: 0.55)
                          : pal.glassBorder,
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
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
                              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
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
                          if (overdue)
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                              decoration: BoxDecoration(
                                color: pal.busyColor,
                                borderRadius: BorderRadius.circular(7),
                              ),
                              child: const Text(
                                '已超期',
                                style: TextStyle(
                                  fontSize: HigTokens.footnote,
                                  fontWeight: FontWeight.w700,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                          label(safeStr(r['note']), weight: FontWeight.w700),
                        ],
                      ),
                      const SizedBox(height: 5),
                      label(
                        '$locText · $st · $impactText'
                        '${assigneeName.isNotEmpty ? ' · 处理人：$assigneeName' : ' · 待认领'}'
                        '${exp.isNotEmpty ? ' · 预计恢复 $exp' : ''}'
                        '${followerCnt > 0 ? ' · $followerCnt人关注' : ''}',
                        size: 13,
                        color: pal.muted,
                        tabularFigures: true,
                      ),
                      label(
                        '报修人：$reporterName${reporterOrg.isNotEmpty ? '（$reporterOrg）' : ''}'
                        '${reporterPhone.isNotEmpty ? ' · 电话 $reporterPhone' : ''}'
                        ' · ${formatTimestamp(r['created'])}',
                        size: 12.5,
                        color: pal.muted,
                        tabularFigures: true,
                      ),
                      if (statusReason.isNotEmpty) ...[
                        const SizedBox(height: 3),
                        label('说明：$statusReason', size: 12.5, color: pal.warnColor),
                      ],
                      if (rating > 0) ...[
                        const SizedBox(height: 4),
                        label(
                          '${'★' * rating}${'☆' * (5 - rating)} ($rating/5)${feedback.isNotEmpty ? ' · $feedback' : ''}',
                          size: 13,
                          color: pal.ink,
                          weight: FontWeight.w600,
                        ),
                      ],
                      if (ratingReply.isNotEmpty) ...[
                        const SizedBox(height: 3),
                        label('维修方回应：$ratingReply', size: 12.5, color: pal.accent),
                      ],
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          if (allowed.contains('accept'))
                            GlassButton(
                              compact: true,
                              primary: true,
                              text: '认领接单',
                              onPressed: () async {
                                final res = await submitForResult(ApiPaths.adminRepair, {
                                  'id': r['id'],
                                  'action': 'accept',
                                });
                                if (res != null) message(safeStr(res['message'], '已认领接单'));
                              },
                            ),
                          if (allowed.contains('start'))
                            GlassButton(
                              compact: true,
                              primary: true,
                              text: '开始处理',
                              onPressed: () => startRepairProcessing(r),
                            ),
                          if (allowed.contains('complete'))
                            GlassButton(
                              compact: true,
                              primary: true,
                              text: '提交完工',
                              onPressed: () async {
                                final f = await form(
                                  '提交维修完工（等待报修人验收）',
                                  const [
                                    _Field('reason', '修复情况说明（选填）', optional: true, maxLength: 300),
                                  ],
                                  action: '确认完工',
                                );
                                if (f == null) return;
                                final res = await submitForResult(ApiPaths.adminRepair, {
                                  'id': r['id'],
                                  'action': 'complete',
                                  'reason': safeStr(f['reason']).trim(),
                                });
                                if (res != null) message(safeStr(res['message'], '已提交完工待验收'));
                              },
                            ),
                          if (allowed.contains('extend'))
                            GlassButton(
                              compact: true,
                              text: '延期',
                              onPressed: () => startRepairProcessing(r, isExtend: true),
                            ),
                          if (allowed.contains('suspend'))
                            GlassButton(
                              compact: true,
                              text: '挂起',
                              onPressed: () async {
                                final f = await form(
                                  '挂起工单',
                                  const [_Field('reason', '挂起原因（必填，如待购配件）', maxLength: 300)],
                                  action: '确认挂起',
                                );
                                if (f == null) return;
                                final res = await submitForResult(ApiPaths.adminRepair, {
                                  'id': r['id'],
                                  'action': 'suspend',
                                  'reason': safeStr(f['reason']).trim(),
                                });
                                if (res != null) message(safeStr(res['message'], '已挂起'));
                              },
                            ),
                          if (allowed.contains('resume'))
                            GlassButton(
                              compact: true,
                              primary: true,
                              text: '恢复处理',
                              onPressed: () async {
                                final res = await submitForResult(ApiPaths.adminRepair, {
                                  'id': r['id'],
                                  'action': 'resume',
                                });
                                if (res != null) message(safeStr(res['message'], '已恢复处理'));
                              },
                            ),
                          if (allowed.contains('dispatch'))
                            GlassButton(
                              compact: true,
                              text: '派单',
                              onPressed: () => _pickMaintainerForRepair(r, 'dispatch'),
                            ),
                          if (allowed.contains('transfer'))
                            GlassButton(
                              compact: true,
                              text: '转派',
                              onPressed: () => _pickMaintainerForRepair(r, 'transfer'),
                            ),
                          if (allowed.contains('return_pool'))
                            GlassButton(
                              compact: true,
                              text: '退回工单池',
                              onPressed: () async {
                                final f = await form(
                                  '退回工单池',
                                  const [_Field('reason', '退单原因（必填，计入退单统计）', maxLength: 300)],
                                  action: '确认退单',
                                );
                                if (f == null) return;
                                final res = await submitForResult(ApiPaths.adminRepair, {
                                  'id': r['id'],
                                  'action': 'return_pool',
                                  'reason': safeStr(f['reason']).trim(),
                                });
                                if (res != null) message(safeStr(res['message'], '已退回工单池'));
                              },
                            ),
                          if (allowed.contains('reject'))
                            GlassButton(
                              compact: true,
                              text: '驳回',
                              onPressed: () async {
                                final f = await form(
                                  '驳回报修工单',
                                  const [_Field('reason', '驳回原因（必填）', maxLength: 300)],
                                  action: '确认驳回',
                                );
                                if (f == null) return;
                                final res = await submitForResult(ApiPaths.adminRepair, {
                                  'id': r['id'],
                                  'action': 'reject',
                                  'reason': safeStr(f['reason']).trim(),
                                });
                                if (res != null) message(safeStr(res['message'], '已驳回'));
                              },
                            ),
                          if (allowed.contains('confirm'))
                            GlassButton(
                              compact: true,
                              primary: true,
                              text: '确认验收',
                              onPressed: () async {
                                final res = await submitForResult(ApiPaths.repairAction, {
                                  'id': r['id'],
                                  'action': 'confirm',
                                });
                                if (res != null) message(safeStr(res['message'], '已确认验收'));
                              },
                            ),
                          if (allowed.contains('reopen'))
                            GlassButton(
                              compact: true,
                              text: '重开复修',
                              onPressed: () async {
                                final f = await form(
                                  '重开工单复修',
                                  const [_Field('reason', '未彻底修复说明（必填）', maxLength: 300)],
                                  action: '确认重开',
                                );
                                if (f == null) return;
                                final res = await submitForResult(ApiPaths.repairAction, {
                                  'id': r['id'],
                                  'action': 'reopen',
                                  'reason': safeStr(f['reason']).trim(),
                                });
                                if (res != null) message(safeStr(res['message'], '已重开复修'));
                              },
                            ),
                          if (allowed.contains('cancel'))
                            GlassButton(
                              compact: true,
                              text: '撤销报修',
                              onPressed: () async {
                                if (await confirmAction(
                                  title: '确认撤销报修',
                                  body: '确定要撤销这条尚未开工的报修工单吗？',
                                  confirmText: '撤销',
                                )) {
                                  final res = await submitForResult(ApiPaths.repairAction, {
                                    'id': r['id'],
                                    'action': 'cancel',
                                  });
                                  if (res != null) message(safeStr(res['message'], '已撤销报修'));
                                }
                              },
                            ),
                          if (allowed.contains('rate'))
                            GlassButton(
                              compact: true,
                              primary: rating == 0,
                              icon: Icons.star_outline_rounded,
                              text: rating > 0 ? '修改评价' : '评价',
                              onPressed: () => rateRepair(r),
                            ),
                          if (allowed.contains('replyRating'))
                            GlassButton(
                              compact: true,
                              text: '回应评价',
                              onPressed: () async {
                                final f = await form(
                                  '维修方回应评价',
                                  const [_Field('reply', '回应内容（2-500字）', maxLength: 500, maxLines: 2)],
                                  action: '提交回应',
                                );
                                if (f == null) return;
                                final res = await submitForResult(ApiPaths.repairRate, {
                                  'id': r['id'],
                                  'action': 'reply',
                                  'reply': safeStr(f['reply']).trim(),
                                });
                                if (res != null) message(safeStr(res['message'], '已提交回应'));
                              },
                            ),
                          if (allowed.contains('voidRating'))
                            GlassButton(
                              compact: true,
                              text: '作废评价',
                              onPressed: () async {
                                final f = await form(
                                  '作废异常评价',
                                  const [_Field('reason', '作废原因（必填，报修人可重评）', maxLength: 300)],
                                  action: '确认作废',
                                );
                                if (f == null) return;
                                final res = await submitForResult(ApiPaths.repairRate, {
                                  'id': r['id'],
                                  'action': 'void',
                                  'reason': safeStr(f['reason']).trim(),
                                });
                                if (res != null) message(safeStr(res['message'], '已作废异常评价'));
                              },
                            ),
                          if (hasPhoto)
                            GlassButton(
                              compact: true,
                              icon: Icons.photo_outlined,
                              text: '现场照片',
                              onPressed: () => _loadAndPreviewRepairPhoto(
                                safeStr(r['id']),
                                '$locText · ${safeStr(r['note'])}',
                              ),
                            ),
                          GlassButton(
                            compact: true,
                            icon: Icons.forum_outlined,
                            text: '详情/留言',
                            onPressed: () => _openRepairDetailModal(r),
                          ),
                        ],
                      ),
                    ],
                  ),
                );
              },
            ),
        ],
      ),
      action: signed && !isReadOnlyObserver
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
      RowData? regRes;
      if (!submitReg) {
        await widget.campus.api.send(ApiPaths.login, {
          'name': name,
          'password': password,
          'captchaId': captchaId,
          'captchaCode': _captchaCtrl.text.trim(),
        });
      } else {
        regRes = await widget.campus.api.send(ApiPaths.register, {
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
              ? '学生注册申请已提交，但加载校园数据失败，请手动刷新'
              : '账号验证已通过，但加载校园数据失败，请手动刷新',
        );
      } else if (widget.campus.isPendingAccount) {
        final regMsg = safeStr(regRes?['message']);
        widget.campus.message(
          regMsg.isNotEmpty ? regMsg : '注册申请已提交，待身份核验通过后开通完整功能',
        );
        unawaited(widget.campus.openPendingRegistrationStatusModal());
      } else if (widget.campus.api.sessionNotPersisted) {
        widget.campus.message('登录成功，但本机安全存储写入失败，重启应用后需重新登录');
      } else {
        final regMsg = safeStr(regRes?['message']);
        widget.campus.message(
          submitReg
              ? (regMsg.isNotEmpty ? regMsg : '学生账户注册并自动核验开通成功')
              : '登录成功',
        );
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
                  if (isRegister) {
                    return strongPasswordRuleError(
                      v,
                      accountName: name,
                      userCode: code,
                    );
                  }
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
