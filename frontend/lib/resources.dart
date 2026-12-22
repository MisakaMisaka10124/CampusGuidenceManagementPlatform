part of 'main.dart';

class _Field {
  final String key, label, initial;
  final Map<String, String>? options;
  final bool hidden;
  const _Field(
    this.key,
    this.label, {
    this.initial = '',
    this.options,
    this.hidden = false,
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
    return showDialog<Map<String, String>>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(title),
        content: SizedBox(
          width: 400,
          child: Form(
            key: key,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final f in fields)
                    Padding(
                      padding: const EdgeInsets.only(top: 14),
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
                              validator: (v) => v == null || v.trim().isEmpty
                                  ? '请填写${f.label}'
                                  : null,
                            )
                          : DropdownButtonFormField<String>(
                              initialValue: f.initial,
                              isExpanded: true,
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
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              if (key.currentState!.validate()) Navigator.pop(c, values);
            },
            child: Text(action),
          ),
        ],
      ),
    );
  }

  Future<bool> account() async {
    if (data?['user'] != null) {
      final me = data!;
      final classId = (me['classId'] as String?) ?? '';
      final yes = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text((me['realName'] as String? ?? '').isNotEmpty ? me['realName'] : me['user']),
          content: label(
            '${roleLabel(me['role'])}'
            '${classId.isNotEmpty ? ' · ${className(classId)}' : ''}'
            '${(me['code'] as String? ?? '').isNotEmpty ? ' · ${me['code']}' : ''}',
          ),
          actions: [
            if (admin) ...[
              TextButton(
                onPressed: () {
                  Navigator.pop(c);
                  manageRoles();
                },
                child: const Text('用户权限'),
              ),
              TextButton(
                onPressed: () {
                  Navigator.pop(c);
                  manageClasses();
                },
                child: const Text('班级管理'),
              ),
            ],
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: const Text('关闭'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(c, true),
              child: const Text('退出登录'),
            ),
          ],
        ),
      );
      if (yes == true) await submit('logout', {});
      return false;
    }
    final f = await form('校园账户', [
      const _Field(
        'mode',
        '操作',
        initial: 'login',
        options: {'login': '登录', 'register': '注册'},
      ),
      const _Field('name', '账号'),
      const _Field('password', '密码', hidden: true),
    ], action: '继续');
    if (f == null) return false;
    if (f['mode'] == 'login')
      return submit('login', {'name': f['name'], 'password': f['password']});
    final r = await form('注册身份', [
      const _Field(
        'role',
        '身份',
        initial: 'student',
        options: {'student': '学生', 'teacher': '教师'},
      ),
      const _Field('realName', '姓名'),
      const _Field('code', '学号或工号'),
      _Field(
        'classId',
        '班级',
        initial: '',
        options: {
          '': '无（教师）',
          for (final c in classes) c['id'] as String: c['name'] as String,
        },
      ),
    ], action: '注册');
    if (r == null) return false;
    if (!await submit('register', {
      'name': f['name'],
      'password': f['password'],
      ...r,
    }))
      return false;
    return submit('login', {'name': f['name'], 'password': f['password']});
  }

  Future<void> manageRoles() async {
    final users = rows('accounts');
    final chosen = await showDialog<RowData>(
      context: context,
      builder: (c) => SimpleDialog(
        title: const Text('用户权限'),
        children: [
          for (final user in users)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(c, user),
              child: label(
                '${user['realName'] ?? user['name']} · ${roleLabel(user['role'])}',
              ),
            ),
        ],
      ),
    );
    if (chosen == null) return;
    final f = await form(chosen['name'], [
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
    final action = await showDialog<String>(
      context: context,
      builder: (c) => SimpleDialog(
        title: const Text('班级管理'),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.pop(c, 'add'),
            child: label('添加班级'),
          ),
          for (final k in classes)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(c, k['id']),
              child: label('${k['name']} · ${k['grade']} · ${k['department']}'),
            ),
        ],
      ),
    );
    if (action == null) return;
    if (action == 'add') {
      final f = await form('添加班级', [
        const _Field('id', '编号'),
        const _Field('name', '名称'),
        const _Field('grade', '年级'),
        const _Field('department', '院系'),
      ]);
      if (f != null) await submit('admin/class', f);
      return;
    }
    final k = classes.firstWhere((x) => x['id'] == action, orElse: () => {});
    if (k.isEmpty) return;
    final f = await form('编辑班级', [
      _Field('id', '编号', initial: k['id']),
      _Field('name', '名称', initial: k['name']),
      _Field('grade', '年级', initial: k['grade']),
      _Field('department', '院系', initial: k['department']),
    ]);
    if (f != null) await submit('admin/class', f);
  }

  Widget timetablePage() {
    final role = (data?['role'] as String?) ?? '';
    if (data?['user'] == null)
      return section(
        '我的课表',
        Center(
          child: TextButton(onPressed: account, child: const Text('登录查看课表')),
        ),
      );
    if (role == 'admin')
      return section(
        '我的课表',
        Center(
          child: label('管理员查看全校课程，可在教室详情中维护'),
        ),
      );
    final isTeacher = role == 'teacher';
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
    if (mine.isEmpty)
      return section(title, Center(child: label('暂无课程安排')));
    return section(
      title,
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (int d = 1; d <= 7; d++)
            if (mine.any((c) => c['day'] == d)) ...[
              const SizedBox(height: 6),
              label('星期${'一二三四五六日'[d - 1]}', weight: FontWeight.bold),
              for (final c in (mine.where((c) => c['day'] == d).toList()
                ..sort(
                  (a, b) => (a['start'] as int).compareTo(b['start'] as int),
                )))
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.book_outlined, color: green),
                  title: label(c['name']),
                  subtitle: label(
                    '${clock(c['start'])} — ${clock(c['end'])} · ${roomName(c['room'])}'
                    '${isTeacher ? ' · ${className(c['classId'])}' : ' · ${c['teacher']}'}',
                    color: muted,
                  ),
                ),
            ],
        ],
      ),
    );
  }

  Widget announcementsPage() => section(
    '公告',
    Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (rows('announcements').isEmpty) label('暂无公告'),
        for (final a in rows('announcements'))
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.campaign_outlined, color: green),
            title: label(a['title'], weight: FontWeight.bold),
            subtitle: label(
              '${a['body']}\n${a['author']} · ${(a['created'] as String).substring(0, 16).replaceFirst('T', ' ')}',
              color: muted,
            ),
          ),
      ],
    ),
    action: (admin || teacher)
        ? TextButton(
            onPressed: postAnnouncement,
            child: const Text('发布公告'),
          )
        : null,
  );

  Future<void> postAnnouncement() async {
    final f = await form('发布公告', [
      const _Field('title', '标题'),
      const _Field('body', '内容'),
    ]);
    if (f != null && await submit('announce', f)) message('公告已发布');
  }

  Future<bool> signedIn() async => data?['user'] != null || await account();
  Future<void> editBuilding(RowData b) async {
    final f = await form('建筑资料', [
      _Field('name', '建筑名称', initial: b['name']),
      _Field('kind', '用途', initial: b['kind']),
      _Field('floors', '楼层数', initial: b['floors'].toString()),
    ]);
    if (f != null)
      await submit('admin/building', {
        ...b,
        ...f,
        'floors': int.tryParse(f['floors']!) ?? 0,
      });
  }

  Future<void> editRoom([RowData? r]) async {
    final f = await form(r == null ? '添加教室' : '编辑教室', [
      _Field(
        'building',
        '建筑',
        initial:
            r?['building'] ?? (roomBuilding.isEmpty ? 'main' : roomBuilding),
        options: {for (final b in buildings) b['id']: b['name']},
      ),
      _Field('name', '教室编号', initial: r?['name'] ?? ''),
      _Field('floor', '楼层', initial: '${r?['floor'] ?? 1}'),
      _Field('capacity', '容量', initial: '${r?['capacity'] ?? 40}'),
      _Field('kind', '类型', initial: r?['kind'] ?? '多媒体教室'),
      _Field('equipment', '设备', initial: r?['equipment'] ?? '白板'),
    ]);
    if (f != null)
      await submit('admin/room', {
        ...f,
        'id': r?['id'] ?? '',
        'floor': int.tryParse(f['floor']!) ?? 0,
        'capacity': int.tryParse(f['capacity']!) ?? 0,
      });
  }

  Map<String, String> get slots => {
    for (int m = 0; m <= 1440; m += 30) '$m': clock(m),
  };
  Future<void> editCourse(RowData r, [RowData? course]) async {
    final f = await form('课程安排', [
      _Field('name', '课程名称', initial: course?['name'] ?? ''),
      _Field(
        'day',
        '星期',
        initial: '${course?['day'] ?? date.weekday}',
        options: {for (int i = 1; i <= 7; i++) '$i': '星期${'一二三四五六日'[i - 1]}'},
      ),
      _Field(
        'start',
        '开始',
        initial: '${course?['start'] ?? start}',
        options: slots,
      ),
      _Field('end', '结束', initial: '${course?['end'] ?? end}', options: slots),
    ]);
    if (f != null)
      await submit('admin/course', {
        'id': course?['id'] ?? '',
        'room': r['id'],
        'name': f['name'],
        'day': int.parse(f['day']!),
        'start': int.parse(f['start']!),
        'end': int.parse(f['end']!),
      });
  }

  Future<void> reserve(RowData r) async {
    if (!await signedIn()) return;
    final f = await form('预约 ${roomName(r['id'])}', [
      const _Field('purpose', '用途'),
    ], action: '提交申请');
    if (f != null &&
        await submit('book', {
          'room': r['id'],
          'date': day(date),
          'start': start,
          'end': end,
          ...f,
        }))
      message('预约已提交');
  }

  Future<void> chooseDate() async {
    final d = await showDatePicker(
      context: context,
      initialDate: date,
      firstDate: DateTime(2020),
      lastDate: DateTime(2100),
    );
    if (d != null) updateView(() => date = d);
  }

  Future<void> schedule(RowData r) async {
    bool week = false;
    await showDialog(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, change) {
          final days = List.generate(
            week ? 7 : 1,
            (i) => DateTime(date.year, date.month, date.day + i),
          );
          return AlertDialog(
            title: Text(roomName(r['id'])),
            content: SizedBox(
              width: 460,
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    label(
                      '${r['floor']} 层 · ${r['capacity']} 座 · ${r['equipment']}',
                    ),
                    const SizedBox(height: 12),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('一周安排'),
                      value: week,
                      onChanged: (v) => change(() => week = v),
                    ),
                    for (final d in days) ...[
                      const Divider(),
                      label(day(d), weight: FontWeight.bold),
                      for (final x in rows('courses').where(
                        (x) => x['room'] == r['id'] && x['day'] == d.weekday,
                      ))
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(x['name']),
                          subtitle: Text(
                            '${clock(x['start'])} — ${clock(x['end'])}',
                          ),
                          trailing: admin
                              ? IconButton(
                                  tooltip: '编辑课程',
                                  icon: const Icon(Icons.edit_outlined),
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
                        label(
                          '已预约 · ${clock(x['start'])} — ${clock(x['end'])}',
                        ),
                      if (status(r, d, 0, 1440) == '维护中') label('维护中'),
                      if (status(r, d, 0, 1440) == '空闲') label('全天空闲'),
                    ],
                  ],
                ),
              ),
            ),
            actions: [
              if (admin) ...[
                TextButton(
                  onPressed: () {
                    Navigator.pop(c);
                    editRoom(r);
                  },
                  child: const Text('编辑教室'),
                ),
                TextButton(
                  onPressed: () {
                    Navigator.pop(c);
                    editCourse(r);
                  },
                  child: const Text('添加课程'),
                ),
              ],
              TextButton(
                onPressed: () => Navigator.pop(c),
                child: const Text('关闭'),
              ),
              if (status(r, date, start, end) == '空闲')
                FilledButton(
                  onPressed: () {
                    Navigator.pop(c);
                    reserve(r);
                  },
                  child: const Text('预约'),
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
          '教室查询 · 演示课表',
          Wrap(
            spacing: 16,
            runSpacing: 10,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              OutlinedButton.icon(
                onPressed: chooseDate,
                icon: const Icon(Icons.calendar_today_outlined),
                label: Text(day(date)),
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
              label('至'),
              drop('结束时间', '$end', {
                for (final e in slots.entries)
                  if (int.parse(e.key) > start) e.key: e.value,
              }, (s) => updateView(() => end = int.parse(s))),
              FilterChip(
                label: const Text('仅看空闲'),
                selected: onlyFree,
                onSelected: (v) => updateView(() => onlyFree = v),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        section(
          '教室目录',
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: 15,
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
                              : building(roomBuilding)['floors']);
                      i++
                    )
                      '$i': '$i 层',
                  }, (s) => updateView(() => floor = int.parse(s))),
                  drop('容量', '$capacity', {
                    '0': '全部容量',
                    '36': '36 座以上',
                    '60': '60 座以上',
                    '72': '72 座以上',
                  }, (s) => updateView(() => capacity = int.parse(s))),
                  drop('设备', roomDevice, {
                    '': '全部设备',
                    '投影仪': '投影仪',
                    '白板': '白板',
                  }, (s) => updateView(() => roomDevice = s)),
                  SizedBox(
                    width: 155,
                    child: TextField(
                      decoration: const InputDecoration(
                        hintText: '教室编号',
                        prefixIcon: Icon(Icons.search),
                      ),
                      onChanged: (v) => updateView(() => roomQuery = v),
                    ),
                  ),
                ],
              ),
              const Divider(),
              if (matches.isEmpty) label('没有符合条件的教室'),
              for (final r in matches)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(
                    Icons.meeting_room_outlined,
                    color: green,
                  ),
                  title: label(roomName(r['id'])),
                  subtitle: label(
                    '${r['floor']} 层 · ${r['capacity']} 座 · ${r['kind']}',
                    color: muted,
                  ),
                  trailing: label(status(r, date, start, end), color: green),
                  onTap: () => schedule(r),
                ),
            ],
          ),
          action: admin
              ? IconButton(
                  onPressed: () => editRoom(),
                  tooltip: '添加教室',
                  icon: const Icon(Icons.add),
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
                color: muted,
              ),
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
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (data?['user'] == null)
          TextButton(onPressed: account, child: const Text('登录查看预约'))
        else if (rows('bookings').isEmpty)
          label('暂无预约'),
        for (final b in rows('bookings').reversed)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: label(roomName(b['room'])),
            subtitle: label(
              '${b['date']} · ${clock(b['start'])} — ${clock(b['end'])}\n${b['owner']} · ${b['purpose']} · ${b['status']}',
              color: muted,
            ),
            trailing: admin && b['status'] == '待审核'
                ? Wrap(
                    children: [
                      IconButton(
                        tooltip: '通过',
                        icon: const Icon(Icons.check),
                        onPressed: () => submit('admin/booking', {
                          'id': b['id'],
                          'status': '已通过',
                        }),
                      ),
                      IconButton(
                        tooltip: '拒绝',
                        icon: const Icon(Icons.close),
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
    action: TextButton(
      onPressed: () {
        onlyFree = true;
        go(3);
      },
      child: const Text('查空教室'),
    ),
  );
  Future<void> newRepair() async {
    if (!await signedIn()) return;
    final b = await form('报修位置', [
      _Field(
        'building',
        '建筑',
        initial: selected.isEmpty ? 'main' : selected,
        options: {for (final b in buildings) b['id']: b['name']},
      ),
    ], action: '下一步');
    if (b == null) return;
    final f = await form('设施报修', [
      _Field(
        'room',
        '位置',
        options: {
          '': '整栋建筑',
          for (final r in rooms.where((r) => r['building'] == b['building']))
            r['id']: r['name'],
        },
      ),
      const _Field('note', '故障描述'),
    ], action: '提交');
    if (f != null && await submit('repair', {...b, ...f})) message('工单已提交');
  }

  Widget repairsPage() => section(
    admin ? '报修工单' : '我的报修',
    Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (data?['user'] == null)
          TextButton(onPressed: account, child: const Text('登录查看工单'))
        else if (rows('repairs').isEmpty)
          label('暂无工单'),
        for (final r in rows('repairs').reversed)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: label(r['note']),
            subtitle: label(
              '${r['room'] == '' ? buildingName(r['building']) : roomName(r['room'])} · ${r['status']}\n${r['created'].toString().substring(0, 16).replaceFirst('T', ' ')} · ${r['owner']}',
              color: muted,
            ),
            trailing: admin && r['status'] != '已完成'
                ? TextButton(
                    onPressed: () => submit('admin/repair', {
                      'id': r['id'],
                      'status': r['status'] == '待处理' ? '处理中' : '已完成',
                    }),
                    child: Text(r['status'] == '待处理' ? '开始处理' : '完成'),
                  )
                : null,
          ),
      ],
    ),
    action: FilledButton(onPressed: newRepair, child: const Text('提交报修')),
  );
}
