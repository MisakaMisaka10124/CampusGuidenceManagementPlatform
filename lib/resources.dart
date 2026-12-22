part of 'main.dart';

class _Field {
  final String key, label, initial;
  final Map<String, String>? options;
  final bool hidden;
  final bool optional;
  const _Field(
    this.key,
    this.label, {
    this.initial = '',
    this.options,
    this.hidden = false,
    this.optional = false,
  });
}

extension Resources on _Campus {
  Future<Map<String, String>?> form(
    String title,
    List<_Field> fields, {
    String action = '保存',
  }) async {
    final values = {for (final f in fields) f.key: f.initial};
    final key = GlobalKey<FormState>();
    return showGlassModal<Map<String, String>>(
      builder: (c) => GlassDialog(
        title: title,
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
                          initialValue: f.initial,
                          obscureText: f.hidden,
                          maxLength: 300,
                          decoration: InputDecoration(
                            labelText: f.label,
                            counterText: '',
                          ),
                          onChanged: (v) => values[f.key] = v.trim(),
                          validator: (v) =>
                              (!f.optional && (v == null || v.trim().isEmpty))
                              ? '请填写${f.label}'
                              : null,
                        )
                      : DropdownButtonFormField<String>(
                          initialValue: f.options!.containsKey(f.initial)
                              ? f.initial
                              : f.options!.keys.first,
                          isExpanded: true,
                          dropdownColor: widget.darkMode
                              ? const Color(0xf0182433)
                              : const Color(0xf5f5f9fd),
                          borderRadius: BorderRadius.circular(14),
                          decoration: InputDecoration(labelText: f.label),
                          items: f.options!.entries
                              .map(
                                (e) => DropdownMenuItem(
                                  value: e.key,
                                  child: Text(e.value),
                                ),
                              )
                              .toList(),
                          onChanged: (v) => values[f.key] = v!,
                        ),
                ),
            ],
          ),
        ),
        actions: [
          GlassButton(
            text: '取消',
            onPressed: () => Navigator.pop(c),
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
    );
  }

  Future<bool> account() async {
    if (signed) {
      updateView(() => profileOpen = true);
      return true;
    }
    return await showGlassModal<bool>(
          builder: (c) => _AuthCaptchaDialog(campus: this),
        ) ??
        false;
  }

  Future<void> changePassword() async {
    if (!signed) return;
    final f = await form(
      '修改登录密码',
      const [
        _Field('oldPassword', '当前密码', hidden: true),
        _Field('newPassword', '新密码（至少 8 位）', hidden: true),
      ],
      action: '更新密码',
    );
    if (f != null && await submit('password', f)) {
      message('密码已使用哈希安全更新');
    }
  }

  Future<void> editProfile() async {
    if (!signed) return;
    final f = await form('编辑个人资料', [
      _Field(
        'realName',
        '姓名',
        initial: (data?['realName'] as String?) ?? '',
      ),
      _Field(
        'phone',
        '手机号',
        initial: (data?['phone'] as String?) ?? '',
      ),
    ]);
    if (f != null && await submit('profile', f)) {
      message('个人资料已更新');
    }
  }

  Future<void> manageRoles() async {
    final users = rows('accounts');
    final chosen = await showGlassModal<RowData>(
      builder: (c) => GlassDialog(
        title: '用户权限管理',
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final user in users)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.person_outline_rounded, color: pal.accent),
                title: label(
                  '${(user['realName'] as String? ?? '').isNotEmpty ? user['realName'] : user['name']}'
                  '（${user['name']}）',
                  weight: FontWeight.w600,
                ),
                subtitle: label(
                  '${roleLabel(user['role'])}'
                  '${(user['phone'] as String? ?? '').isNotEmpty ? ' · ${user['phone']}' : ''}',
                  size: 15,
                  color: pal.muted,
                ),
                trailing: Icon(Icons.chevron_right_rounded, color: pal.muted),
                onTap: () => Navigator.pop(c, user),
              ),
          ],
        ),
      ),
    );
    if (chosen == null) return;
    final f = await form('调整角色 · ${chosen['name']}', [
      _Field(
        'role',
        '角色',
        initial: chosen['role'],
        options: {'student': '学生', 'teacher': '教师', 'admin': '管理员'},
      ),
    ]);
    if (f != null) await submit('admin/role', {'name': chosen['name'], ...f});
  }

  Future<void> manageClasses() async {
    final action = await showGlassModal<String>(
      builder: (c) => GlassDialog(
        title: '班级管理',
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final k in classes)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.class_outlined, color: pal.accent),
                title: label(k['name'], weight: FontWeight.w600),
                subtitle: label(
                  '${k['id']} · ${k['grade']}级 · ${k['department']}',
                  size: 15,
                  color: pal.muted,
                ),
                trailing: Icon(Icons.edit_outlined, size: 18, color: pal.muted),
                onTap: () => Navigator.pop(c, k['id'] as String),
              ),
          ],
        ),
        actions: [
          GlassButton(
            primary: true,
            icon: Icons.add_rounded,
            text: '添加班级',
            onPressed: () => Navigator.pop(c, 'add'),
          ),
        ],
      ),
    );
    if (action == null) return;
    if (action == 'add') {
      final f = await form('添加班级', const [
        _Field('id', '班级编号'),
        _Field('name', '班级名称'),
        _Field('grade', '年级'),
        _Field('department', '院系'),
      ]);
      if (f != null) await submit('admin/class', f);
      return;
    }
    final k = classes.firstWhere((x) => x['id'] == action, orElse: () => {});
    if (k.isEmpty) return;
    final f = await form('编辑班级', [
      _Field('id', '班级编号', initial: k['id']),
      _Field('name', '班级名称', initial: k['name']),
      _Field('grade', '年级', initial: k['grade']),
      _Field('department', '院系', initial: k['department']),
    ]);
    if (f != null) await submit('admin/class', f);
  }

  Widget timetablePage() {
    if (!signed) {
      return section(
        '我的课表',
        Center(
          child: GlassButton(
            primary: true,
            icon: Icons.login_rounded,
            text: '登录查看个人课表',
            onPressed: account,
          ),
        ),
      );
    }
    if (currentRole == 'admin') {
      return section(
        '全校课表维护',
        Center(child: label('管理员可在「教室管理」中点击任意教室维护课程安排', color: pal.muted)),
      );
    }
    final isTeacher = currentRole == 'teacher';
    final realName = (data?['realName'] as String?) ?? '';
    final classId = (data?['classId'] as String?) ?? '';
    final mine = rows('courses')
        .where(
          (c) => isTeacher ? c['teacher'] == realName : c['classId'] == classId,
        )
        .toList();
    final title = isTeacher
        ? '授课安排 · $realName'
        : '班级课表 · ${className(classId)}';
    if (mine.isEmpty) {
      return section(
        title,
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 28),
          child: Center(child: label('暂无课程安排', color: pal.muted)),
        ),
      );
    }
    return section(
      title,
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (int d = 1; d <= 7; d++)
            if (mine.any((c) => c['day'] == d)) ...[
              const SizedBox(height: 8),
              label(
                '星期${'一二三四五六日'[d - 1]}',
                weight: FontWeight.w700,
                color: pal.accent,
              ),
              for (final c in (mine.where((c) => c['day'] == d).toList()
                ..sort(
                  (a, b) => (a['start'] as int).compareTo(b['start'] as int),
                )))
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.book_outlined, color: pal.accent),
                  title: label(c['name'], weight: FontWeight.w600),
                  subtitle: label(
                    '${clock(c['start'])} — ${clock(c['end'])} · ${roomName(c['room'])}'
                    '${isTeacher ? ' · ${className(c['classId'])}' : ' · ${c['teacher']}'}',
                    size: 15,
                    color: pal.muted,
                  ),
                ),
            ],
        ],
      ),
    );
  }

  Widget announcementsPage() => section(
    pageTitle(5),
    Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (rows('announcements').isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 28),
            child: Center(child: label('暂无校园公告', color: pal.muted)),
          ),
        for (final a in rows('announcements'))
          Container(
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: pal.inputFill,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: pal.glassBorder),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.campaign_outlined, color: pal.accent, size: 22),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      label(a['title'], size: 16.5, weight: FontWeight.w700),
                      const SizedBox(height: 6),
                      label(a['body'], size: 14.5),
                      const SizedBox(height: 6),
                      label(
                        '${a['author']} · ${(a['created'] as String).substring(0, 16).replaceFirst('T', ' ')}',
                        size: 15,
                        color: pal.muted,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
      ],
    ),
    action: (admin || teacher)
        ? GlassButton(
            primary: true,
            compact: true,
            icon: Icons.add_rounded,
            text: '发布公告',
            onPressed: postAnnouncement,
          )
        : null,
  );

  Future<void> postAnnouncement() async {
    final f = await form('发布校园公告', const [
      _Field('title', '公告标题'),
      _Field('body', '公告正文'),
    ]);
    if (f != null && await submit('announce', f)) message('公告已发布');
  }

  Future<bool> signedIn() async => signed || await account();

  Future<void> editBuilding(RowData b) async {
    final f = await form('编辑建筑资料', [
      _Field('name', '建筑名称', initial: b['name']),
      _Field('kind', '用途分类', initial: b['kind']),
      _Field('floors', '楼层数', initial: b['floors'].toString()),
    ]);
    if (f != null) {
      await submit('admin/building', {
        ...b,
        ...f,
        'floors': int.tryParse(f['floors']!) ?? 0,
      });
    }
  }

  Future<void> editRoom([RowData? r]) async {
    final f = await form(r == null ? '添加教室' : '编辑教室', [
      _Field(
        'building',
        '所属建筑',
        initial:
            r?['building'] ?? (roomBuilding.isEmpty ? 'main' : roomBuilding),
        options: {for (final b in buildings) b['id']: b['name']},
      ),
      _Field('name', '教室编号', initial: r?['name'] ?? ''),
      _Field('floor', '楼层', initial: '${r?['floor'] ?? 1}'),
      _Field('capacity', '座位数', initial: '${r?['capacity'] ?? 40}'),
      _Field('kind', '教室类型', initial: r?['kind'] ?? '多媒体教室'),
      _Field('equipment', '设备配置', initial: r?['equipment'] ?? '白板'),
    ]);
    if (f != null) {
      await submit('admin/room', {
        ...f,
        'id': r?['id'] ?? '',
        'floor': int.tryParse(f['floor']!) ?? 0,
        'capacity': int.tryParse(f['capacity']!) ?? 0,
      });
    }
  }

  Map<String, String> get slots => {
    for (int m = 0; m <= 1440; m += 30) '$m': clock(m),
  };

  Future<void> editCourse(RowData r, [RowData? course]) async {
    final classOptions = {
      for (final c in classes) c['id'] as String: c['name'] as String,
    };
    if (classOptions.isEmpty) {
      message('请先在班级管理中添加至少一个班级');
      return;
    }
    final existingClassId = (course?['classId'] as String?) ?? '';
    final initialClassId = classOptions.containsKey(existingClassId)
        ? existingClassId
        : classOptions.keys.first;
    final f = await form('课程安排', [
      _Field('name', '课程名称', initial: course?['name'] ?? ''),
      _Field(
        'classId',
        '上课班级',
        initial: initialClassId,
        options: classOptions,
      ),
      _Field('teacher', '任课教师', initial: course?['teacher'] ?? ''),
      _Field(
        'day',
        '星期',
        initial: '${course?['day'] ?? date.weekday}',
        options: {for (int i = 1; i <= 7; i++) '$i': '星期${'一二三四五六日'[i - 1]}'},
      ),
      _Field(
        'start',
        '开始时间',
        initial: '${course?['start'] ?? start}',
        options: slots,
      ),
      _Field(
        'end',
        '结束时间',
        initial: '${course?['end'] ?? end}',
        options: slots,
      ),
    ]);
    if (f != null) {
      await submit('admin/course', {
        'id': course?['id'] ?? '',
        'room': r['id'],
        'name': f['name'],
        'classId': f['classId'],
        'teacher': f['teacher'],
        'day': int.parse(f['day']!),
        'start': int.parse(f['start']!),
        'end': int.parse(f['end']!),
      });
    }
  }

  Future<void> reserve(RowData r) async {
    if (!await signedIn()) return;
    final f = await form(
      '预约 ${roomName(r['id'])}',
      const [_Field('purpose', '预约用途')],
      action: '提交申请',
    );
    if (f != null &&
        await submit('book', {
          'room': r['id'],
          'date': day(date),
          'start': start,
          'end': end,
          ...f,
        })) {
      message('预约申请已提交');
    }
  }

  Future<void> chooseDate() async {
    final d = await showDatePicker(
      context: context,
      initialDate: date,
      firstDate: DateTime(2020),
      lastDate: DateTime(2100),
      builder: (c, child) => PointerInterceptor(child: child!),
    );
    if (d != null) updateView(() => date = d);
  }

  Future<void> schedule(RowData r) async {
    bool week = false;
    await showGlassModal(
      builder: (c) => StatefulBuilder(
        builder: (c, change) {
          final days = List.generate(
            week ? 7 : 1,
            (i) => DateTime(date.year, date.month, date.day + i),
          );
          return GlassDialog(
            maxWidth: 500,
            title: roomName(r['id']),
            content: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                label(
                  '${r['floor']} 层 · ${r['capacity']} 座 · ${r['kind']} · ${r['equipment']}',
                  size: 14,
                  color: pal.muted,
                ),
                const SizedBox(height: 8),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: label('查看未来一周安排', size: 15),
                  value: week,
                  onChanged: (v) => change(() => week = v),
                ),
                for (final d in days) ...[
                  Divider(color: pal.line),
                  label(day(d), weight: FontWeight.w700, color: pal.accent),
                  for (final x in rows('courses').where(
                    (x) => x['room'] == r['id'] && x['day'] == d.weekday,
                  ))
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: label(x['name'], weight: FontWeight.w600),
                      subtitle: label(
                        '${clock(x['start'])} — ${clock(x['end'])}'
                        '${(x['teacher'] as String? ?? '').isNotEmpty ? ' · ${x['teacher']}' : ''}',
                        size: 15,
                        color: pal.muted,
                      ),
                      trailing: admin
                          ? IconButton(
                              tooltip: '编辑课程',
                              icon: Icon(Icons.edit_outlined, color: pal.accent),
                              onPressed: () {
                                Navigator.pop(c);
                                editCourse(r, x);
                              },
                            )
                          : null,
                    ),
                  for (final x in rows('busy').where(
                    (x) => x['room'] == r['id'] && x['date'] == day(d),
                  ))
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: label(
                        '已预约（${x['status']}）· ${clock(x['start'])} — ${clock(x['end'])}',
                        size: 15,
                        color: pal.warnColor,
                      ),
                    ),
                  if (status(r, d, 0, 1440) == '维护中')
                    label('维护中', size: 15, color: pal.warnColor),
                  if (status(r, d, 0, 1440) == '空闲')
                    label('全天空闲', size: 15, color: pal.freeColor),
                ],
              ],
            ),
            actions: [
              if (admin) ...[
                GlassButton(
                  text: '编辑教室',
                  onPressed: () {
                    Navigator.pop(c);
                    editRoom(r);
                  },
                ),
                GlassButton(
                  text: '添加课程',
                  onPressed: () {
                    Navigator.pop(c);
                    editCourse(r);
                  },
                ),
              ],
              GlassButton(
                text: '关闭',
                onPressed: () => Navigator.pop(c),
              ),
              if (status(r, date, start, end) == '空闲')
                GlassButton(
                  primary: true,
                  text: '预约此时段',
                  onPressed: () {
                    Navigator.pop(c);
                    reserve(r);
                  },
                ),
            ],
          );
        },
      ),
    );
  }

  Widget resourcePage() {
    final matches = rooms
        .where(
          (r) =>
              (roomBuilding == '' || r['building'] == roomBuilding) &&
              (floor == 0 || r['floor'] == floor) &&
              r['capacity'] >= capacity &&
              r['name'].contains(roomQuery) &&
              r['equipment'].contains(roomDevice) &&
              (!onlyFree || status(r, date, start, end) == '空闲'),
        )
        .toList();
    return Column(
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
                slots,
                (s) => updateView(() {
                  start = math.min(int.parse(s), 1410);
                  if (end <= start) end = start + 30;
                }),
              ),
              label('至', color: pal.muted),
              drop('结束时间', '$end', {
                for (final e in slots.entries)
                  if (int.parse(e.key) > start) e.key: e.value,
              }, (s) => updateView(() => end = int.parse(s))),
              FilterChip(
                label: const Text('仅看空闲教室'),
                selected: onlyFree,
                onSelected: (v) => updateView(() => onlyFree = v),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        section(
          '教室目录（${matches.length} 间）',
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: 12,
                runSpacing: 10,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  drop(
                    '建筑',
                    roomBuilding,
                    {'': '全部建筑', for (final b in buildings) b['id']: b['name']},
                    (s) => updateView(() {
                      roomBuilding = s;
                      floor = 0;
                    }),
                  ),
                  drop('楼层', '$floor', {
                    '0': '全部楼层',
                    for (
                      int i = 1;
                      i <=
                          (roomBuilding == ''
                              ? rooms.fold<int>(
                                  1,
                                  (m, r) => math.max(m, r['floor'] as int),
                                )
                              : (building(roomBuilding)['floors'] as int? ?? 1));
                      i++
                    )
                      '$i': '$i 层',
                  }, (s) => updateView(() => floor = int.parse(s))),
                  drop('容量', '$capacity', const {
                    '0': '全部容量',
                    '36': '36 座以上',
                    '60': '60 座以上',
                    '72': '72 座以上',
                  }, (s) => updateView(() => capacity = int.parse(s))),
                  drop('设备', roomDevice, const {
                    '': '全部设备',
                    '投影仪': '投影仪',
                    '白板': '白板',
                  }, (s) => updateView(() => roomDevice = s)),
                  SizedBox(
                    width: 165,
                    child: TextField(
                      decoration: const InputDecoration(
                        hintText: '搜索教室编号',
                        prefixIcon: Icon(Icons.search),
                      ),
                      onChanged: (v) => updateView(() => roomQuery = v),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Divider(color: pal.line),
              if (matches.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 28),
                  child: Center(child: label('没有符合筛选条件的教室', color: pal.muted)),
                ),
              for (final r in matches)
                Builder(
                  builder: (_) {
                    final st = status(r, date, start, end);
                    final stCol = statusColor(st);
                    return ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(
                        Icons.meeting_room_outlined,
                        color: pal.accent,
                      ),
                      title: label(roomName(r['id']), weight: FontWeight.w600),
                      subtitle: label(
                        '${r['floor']} 层 · ${r['capacity']} 座 · ${r['kind']} · ${r['equipment']}',
                        size: 15,
                        color: pal.muted,
                      ),
                      trailing: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: stCol.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: stCol.withValues(alpha: 0.35),
                          ),
                        ),
                        child: Text(
                          st,
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            color: stCol,
                          ),
                        ),
                      ),
                      onTap: () => schedule(r),
                    );
                  },
                ),
            ],
          ),
          action: admin
              ? GlassButton(
                  primary: true,
                  compact: true,
                  icon: Icons.add_rounded,
                  text: '添加教室',
                  onPressed: () => editRoom(),
                )
              : null,
        ),
        const SizedBox(height: 16),
        section(
          '教学楼利用率',
          Column(
            children: [
              label(
                '${day(date)} · ${clock(start)} — ${clock(end)} · 占用教室占比',
                size: 15,
                color: pal.muted,
              ),
              const SizedBox(height: 8),
              for (final b in buildings.where(
                (b) => rooms.any((r) => r['building'] == b['id']),
              ))
                bar(
                  b['name'],
                  (100 *
                          rooms
                              .where(
                                (r) =>
                                    r['building'] == b['id'] &&
                                    [
                                      '上课',
                                      '已预约',
                                    ].contains(status(r, date, start, end)),
                              )
                              .length /
                          rooms.where((r) => r['building'] == b['id']).length)
                      .round(),
                  100,
                  '%',
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget bookingsPage() => section(
    admin ? '预约审核' : '我的预约',
    Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!signed)
          Center(
            child: GlassButton(
              primary: true,
              text: '登录查看预约',
              onPressed: account,
            ),
          )
        else if (rows('bookings').isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 28),
            child: Center(child: label('暂无预约记录', color: pal.muted)),
          ),
        for (final b in rows('bookings').reversed)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.event_available_outlined, color: pal.accent),
            title: label(roomName(b['room']), weight: FontWeight.w600),
            subtitle: label(
              '${b['date']} · ${clock(b['start'])} — ${clock(b['end'])}\n${b['owner']} · ${b['purpose']} · ${b['status']}',
              size: 15,
              color: pal.muted,
            ),
            trailing: admin && b['status'] == '待审核'
                ? Wrap(
                    spacing: 6,
                    children: [
                      GlassButton(
                        compact: true,
                        primary: true,
                        text: '通过',
                        onPressed: () => submit('admin/booking', {
                          'id': b['id'],
                          'status': '已通过',
                        }),
                      ),
                      GlassButton(
                        compact: true,
                        text: '拒绝',
                        onPressed: () => submit('admin/booking', {
                          'id': b['id'],
                          'status': '已拒绝',
                        }),
                      ),
                    ],
                  )
                : null,
          ),
      ],
    ),
    action: GlassButton(
      compact: true,
      icon: Icons.search_rounded,
      text: '查空教室',
      onPressed: () {
        onlyFree = true;
        go(3);
      },
    ),
  );

  Future<void> newRepair() async {
    if (!await signedIn()) return;
    final b = await form(
      '选择报修建筑',
      [
        _Field(
          'building',
          '建筑',
          initial: selected.isEmpty ? 'main' : selected,
          options: {for (final b in buildings) b['id']: b['name']},
        ),
      ],
      action: '下一步',
    );
    if (b == null) return;
    final f = await form(
      '填写报修详情',
      [
        _Field(
          'room',
          '具体位置',
          initial: '',
          options: {
            '': '整栋建筑公共区域',
            for (final r in rooms.where((r) => r['building'] == b['building']))
              r['id']: r['name'],
          },
          optional: true,
        ),
        const _Field('note', '故障描述'),
      ],
      action: '提交工单',
    );
    if (f != null && await submit('repair', {...b, ...f})) {
      message('报修工单已提交');
    }
  }

  Widget repairsPage() => section(
    admin ? '报修工单管理' : '我的设施报修',
    Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!signed)
          Center(
            child: GlassButton(
              primary: true,
              text: '登录查看报修工单',
              onPressed: account,
            ),
          )
        else if (rows('repairs').isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 28),
            child: Center(child: label('暂无报修工单', color: pal.muted)),
          ),
        for (final r in rows('repairs').reversed)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.build_outlined, color: pal.accent),
            title: label(r['note'], weight: FontWeight.w600),
            subtitle: label(
              '${r['room'] == '' ? buildingName(r['building']) : roomName(r['room'])} · ${r['status']}\n${r['created'].toString().substring(0, 16).replaceFirst('T', ' ')} · ${r['owner']}',
              size: 15,
              color: pal.muted,
            ),
            trailing: admin && r['status'] != '已完成'
                ? GlassButton(
                    compact: true,
                    primary: true,
                    text: r['status'] == '待处理' ? '开始处理' : '标记完成',
                    onPressed: () => submit('admin/repair', {
                      'id': r['id'],
                      'status': r['status'] == '待处理' ? '处理中' : '已完成',
                    }),
                  )
                : null,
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
  String captchaId = '';
  Uint8List? captchaBytes;
  String errorText = '';

  String name = '';
  String password = '';
  String role = 'student';
  String realName = '';
  String code = '';
  String phone = '';
  late String classId = widget.campus.classes.isNotEmpty
      ? widget.campus.classes.first['id'] as String
      : '';

  @override
  void initState() {
    super.initState();
    _loadCaptcha();
  }

  @override
  void dispose() {
    _captchaCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadCaptcha() async {
    setState(() => loadingCaptcha = true);
    try {
      final res = await widget.campus.api.captcha();
      if (!mounted) return;
      setState(() {
        captchaId = (res['id'] as String?) ?? '';
        final b64 = (res['image'] as String?) ?? '';
        captchaBytes = b64.isNotEmpty ? base64Decode(b64) : null;
        loadingCaptcha = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        loadingCaptcha = false;
        errorText = '验证码获取失败，请点击刷新';
      });
    }
  }

  Future<void> _handleSubmit() async {
    if (!_formKey.currentState!.validate() || submitting) return;
    setState(() {
      submitting = true;
      errorText = '';
    });
    try {
      if (!isRegister) {
        await widget.campus.api.send('login', {
          'name': name,
          'password': password,
          'captchaId': captchaId,
          'captchaCode': _captchaCtrl.text.trim(),
        });
      } else {
        await widget.campus.api.send('register', {
          'name': name,
          'password': password,
          'role': role,
          'realName': realName,
          'code': code,
          'phone': phone,
          'classId': role == 'student' ? classId : '',
          'captchaId': captchaId,
          'captchaCode': _captchaCtrl.text.trim(),
        });
      }
      await widget.campus.refresh();
      if (!mounted) return;
      Navigator.of(context).pop(true);
      widget.campus.message(isRegister ? '注册并登录成功' : '登录成功');
    } catch (e) {
      if (!mounted) return;
      _captchaCtrl.clear();
      setState(() {
        submitting = false;
        errorText = e.toString().replaceFirst('Exception: ', '');
      });
      _loadCaptcha();
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = CampusPalette.of(context);
    return GlassDialog(
      title: isRegister ? '注册校园账户' : '校园账户登录',
      maxWidth: 440,
      content: Form(
        key: _formKey,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Apple Monochrome Segmented Pill (登录 / 注册)
            Container(
              padding: const EdgeInsets.all(4),
              decoration: BoxDecoration(
                color: p.inputFill,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: p.solidCardBorder),
              ),
              child: Row(
                children: [
                  for (final (regMode, title) in [
                    (false, '登录'),
                    (true, '注册'),
                  ])
                    Expanded(
                      child: GestureDetector(
                        onTap: () {
                          if (isRegister != regMode) {
                            setState(() {
                              isRegister = regMode;
                              errorText = '';
                            });
                          }
                        },
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 180),
                          padding: const EdgeInsets.symmetric(vertical: 9),
                          decoration: BoxDecoration(
                            color: isRegister == regMode
                                ? p.solidCardBg
                                : Colors.transparent,
                            borderRadius: BorderRadius.circular(16),
                            boxShadow: isRegister == regMode
                                ? const [
                                    BoxShadow(
                                      color: Color(0x18000000),
                                      blurRadius: 6,
                                      offset: Offset(0, 2),
                                    ),
                                  ]
                                : null,
                          ),
                          alignment: Alignment.center,
                          child: Text(
                            title,
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: isRegister == regMode
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                              color: isRegister == regMode ? p.ink : p.muted,
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            TextFormField(
              decoration: const InputDecoration(
                labelText: '登录账号',
                prefixIcon: Icon(Icons.person_outline_rounded),
              ),
              onChanged: (v) => name = v.trim(),
              validator: (v) =>
                  (v == null || v.trim().length < 2) ? '请输入 2 至 32 位账号' : null,
            ),
            const SizedBox(height: 12),
            TextFormField(
              obscureText: true,
              decoration: const InputDecoration(
                labelText: '密码（至少 8 位）',
                prefixIcon: Icon(Icons.lock_outline_rounded),
              ),
              onChanged: (v) => password = v.trim(),
              validator: (v) =>
                  (v == null || v.trim().isEmpty) ? '请输入密码' : null,
            ),
            if (isRegister) ...[
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: role,
                decoration: const InputDecoration(labelText: '注册身份'),
                items: const [
                  DropdownMenuItem(value: 'student', child: Text('学生')),
                  DropdownMenuItem(value: 'teacher', child: Text('教师')),
                ],
                onChanged: (v) => setState(() => role = v ?? 'student'),
              ),
              const SizedBox(height: 12),
              TextFormField(
                decoration: const InputDecoration(labelText: '真实姓名'),
                onChanged: (v) => realName = v.trim(),
                validator: (v) =>
                    (v == null || v.trim().isEmpty) ? '请填写真实姓名' : null,
              ),
              const SizedBox(height: 12),
              TextFormField(
                decoration: InputDecoration(
                  labelText: role == 'student' ? '学号' : '教师工号',
                ),
                onChanged: (v) => code = v.trim(),
                validator: (v) =>
                    (v == null || v.trim().isEmpty) ? '请填写编号' : null,
              ),
              const SizedBox(height: 12),
              TextFormField(
                decoration: const InputDecoration(labelText: '手机号'),
                onChanged: (v) => phone = v.trim(),
                validator: (v) =>
                    (v == null || v.trim().length < 7) ? '请填写有效手机号' : null,
              ),
              if (role == 'student' && widget.campus.classes.isNotEmpty) ...[
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: classId,
                  decoration: const InputDecoration(labelText: '所属班级'),
                  items: [
                    for (final c in widget.campus.classes)
                      DropdownMenuItem(
                        value: c['id'] as String,
                        child: Text(c['name'] as String),
                      ),
                  ],
                  onChanged: (v) => classId = v ?? classId,
                ),
              ],
            ],
            const SizedBox(height: 12),
            // Graphical Verification Captcha Row
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: TextFormField(
                    controller: _captchaCtrl,
                    maxLength: 4,
                    textCapitalization: TextCapitalization.characters,
                    decoration: const InputDecoration(
                      labelText: '图形验证码',
                      counterText: '',
                      prefixIcon: Icon(Icons.verified_user_outlined),
                    ),
                    validator: (v) =>
                        (v == null || v.trim().length != 4) ? '请输入 4 位验证码' : null,
                  ),
                ),
                const SizedBox(width: 10),
                Tooltip(
                  message: '点击更换图形验证码',
                  child: InkWell(
                    borderRadius: BorderRadius.circular(12),
                    onTap: _loadCaptcha,
                    child: Container(
                      width: 138,
                      height: 48,
                      decoration: BoxDecoration(
                        color: p.inputFill,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: p.solidCardBorder),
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
                  fontSize: 14,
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
          onPressed: () => Navigator.of(context).pop(false),
        ),
        GlassButton(
          primary: true,
          icon: submitting ? null : Icons.arrow_forward_rounded,
          text: submitting ? '验证中…' : (isRegister ? '完成注册并登录' : '登录'),
          onPressed: submitting ? null : _handleSubmit,
        ),
      ],
    );
  }
}
