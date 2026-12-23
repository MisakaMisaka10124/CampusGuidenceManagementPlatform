part of 'main.dart';

class _BookingTemplate {
  final String title;
  final String roomId;
  final int start;
  final int end;
  final String purpose;

  const _BookingTemplate({
    required this.title,
    required this.roomId,
    required this.start,
    required this.end,
    required this.purpose,
  });
}

extension WorkbenchAndTimetable on _Campus {
  // --- Semester, NTP Calibrated Clock & Course Week Parity Helpers ---

  String weekTypeLabel(int wt) => switch (wt) {
    1 => '单周',
    2 => '双周',
    _ => '每周',
  };

  String courseWeekBadge(RowData c) {
    final sw = safeInt(c['startWeek'], 1);
    final ew = safeInt(c['endWeek'], 18);
    final wt = safeInt(c['weekType'], 0);
    return wt == 0 ? '$sw-$ew周' : '$sw-$ew周·${weekTypeLabel(wt)}';
  }

  /// Renders the live NTP-calibrated standard clock & current teaching week status bar.
  Widget ntpStandardClockBanner({bool showAdminActions = false}) {
    return ValueListenableBuilder<int>(
      valueListenable: clockRevision,
      builder: (context, _, _) {
        final now = campusNow;
        final curWeek = currentAcademicWeek;
        final rawWeek = rawAcademicWeek;
        final parity = curWeek.isOdd ? '单周' : '双周';
        final inExam = curWeek >= examStartWeek && curWeek <= totalSemesterWeeks;
        final hh = now.hour.toString().padLeft(2, '0');
        final mm = now.minute.toString().padLeft(2, '0');
        final ss = now.second.toString().padLeft(2, '0');
        final weekStatus = rawWeek < 1
            ? '距开学还有 ${1 - rawWeek} 周'
            : rawWeek > totalSemesterWeeks
            ? '假期中（共 $totalSemesterWeeks 周）'
            : '第 $curWeek 周（$parity${inExam ? ' · 考试周' : ''}）';

        return Container(
          margin: const EdgeInsets.only(bottom: 12),
          padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 11),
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
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(
                      color: pal.accentSoft,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    alignment: Alignment.center,
                    child: Icon(
                      Icons.access_time_filled_rounded,
                      size: 18,
                      color: pal.ink,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Flexible(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        label(
                          '${day(now)} $hh:$mm:$ss · $semesterName · $weekStatus',
                          size: HigTokens.subhead,
                          weight: FontWeight.w700,
                          tabularFigures: true,
                        ),
                        label(
                          '前端授时：${timeSync.source}（偏移 ${timeSync.offsetMs}ms · 每日 00:00 自动校准）',
                          size: HigTokens.footnote,
                          color: pal.muted,
                          tabularFigures: true,
                        ),
                        if (timeSync.warning.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 3),
                            child: label(
                              '提示：${timeSync.warning}',
                              size: HigTokens.footnote,
                              color: pal.warnColor,
                              weight: FontWeight.w600,
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  GlassButton(
                    compact: true,
                    icon: Icons.sync_rounded,
                    text: timeSync.isCalibrating ? '校准中…' : '校准标准时间',
                    onPressed: timeSync.isCalibrating
                        ? null
                        : () async {
                            final clientOk = await timeSync.calibrateNow(
                              timeEndpoint: api.endpoint('time'),
                              client: api.client,
                              trigger: 'manual-ui',
                            );
                            clockRevision.value++;
                            String? backendErr;
                            bool refreshOk = true;
                            if (admin) {
                              try {
                                await api.send('admin/time/calibrate', {});
                                refreshOk = await refresh();
                              } catch (e) {
                                backendErr = e.toString().replaceFirst(
                                  'Exception: ',
                                  '',
                                );
                              }
                            }
                            if (backendErr != null) {
                              message('后端校准未成功：$backendErr');
                            } else if (!refreshOk) {
                              message('标准时间已校准，但刷新校园数据失败，请手动刷新');
                            } else if (!clientOk) {
                              message(
                                timeSync.warning.isNotEmpty
                                    ? timeSync.warning
                                    : '网络授时不可达，已回退本地时钟',
                              );
                            } else if (timeSync.warning.isNotEmpty) {
                              message('已回退同步：${timeSync.warning}');
                            } else {
                              message('已重新同步标准时间（${timeSync.source}）');
                            }
                          },
                  ),
                  if (admin && showAdminActions)
                    GlassButton(
                      compact: true,
                      primary: true,
                      icon: Icons.event_note_rounded,
                      text: '学期与校历设置',
                      onPressed: manageSemesterAndCalendar,
                    ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  // --- B6: Semester & Academic Calendar Management Modal ---

  Future<void> manageSemesterAndCalendar() async {
    await showGlassModal<void>(
      builder: (modalCtx) => ValueListenableBuilder<int>(
        valueListenable: dataRevision,
        builder: (revCtx, _, _) => StatefulBuilder(
          builder: (c, setModalState) {
            final events = rows('calendarEvents');
            return GlassDialog(
            maxWidth: 540,
            title: '学期与校历节假日管理',
            content: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: pal.cardFill,
                    borderRadius: BorderRadius.circular(HigTokens.rCard),
                    border: Border.all(color: pal.glassBorder),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: label(
                              semesterName,
                              size: HigTokens.headline,
                              weight: FontWeight.w700,
                            ),
                          ),
                          GlassButton(
                            compact: true,
                            icon: Icons.edit_calendar_rounded,
                            text: '修改学期起止',
                            onPressed: () async {
                              final f = await form(
                                '配置学期基准与总周数',
                                [
                                  _Field(
                                    'name',
                                    '学期名称',
                                    initial: semesterName,
                                    maxLength: 100,
                                  ),
                                  _Field(
                                    'startDate',
                                    '第一周开学日期（YYYY-MM-DD，自动对齐周一）',
                                    initial: day(semesterStartMonday),
                                    maxLength: 16,
                                  ),
                                  _Field(
                                    'totalWeeks',
                                    '学期总周数（4-30）',
                                    initial: '$totalSemesterWeeks',
                                    numeric: true,
                                  ),
                                  _Field(
                                    'examStartWeek',
                                    '考试周起始周次',
                                    initial: '$examStartWeek',
                                    numeric: true,
                                  ),
                                ],
                              );
                              if (f != null &&
                                  await submit('admin/semester', {
                                    'name': f['name'],
                                    'startDate': f['startDate'],
                                    'totalWeeks': int.parse(f['totalWeeks']!),
                                    'examStartWeek': int.parse(
                                      f['examStartWeek']!,
                                    ),
                                  })) {
                                updateView(() {
                                  _userPinnedWeek = false;
                                  viewingWeek = currentAcademicWeek;
                                });
                                if (c.mounted) setModalState(() {});
                                message('学期配置已更新，全校周次已重新推算');
                              }
                            },
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      label(
                        '第一周周一：${day(semesterStartMonday)} · 共 $totalSemesterWeeks 周（第 $examStartWeek 周起为考试周）\n'
                        '按当前标准时间推算：本周为第 $currentAcademicWeek 周（${currentAcademicWeek.isOdd ? '单周' : '双周'}）',
                        size: 13.5,
                        color: pal.muted,
                        tabularFigures: true,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Expanded(
                      child: label(
                        '节假日停课与校历事件（${events.length}）',
                        size: HigTokens.body,
                        weight: FontWeight.w700,
                      ),
                    ),
                    GlassButton(
                      compact: true,
                      primary: true,
                      icon: Icons.add_rounded,
                      text: '新增假期/事件',
                      onPressed: () async {
                        final f = await form('新增校历节假日或考试安排', [
                          const _Field('title', '事件名称（如：清明节停课假期）'),
                          _Field('startDate', '开始日期（YYYY-MM-DD）', initial: day(campusToday)),
                          _Field('endDate', '结束日期（YYYY-MM-DD）', initial: day(campusToday)),
                          const _Field(
                            'kind',
                            '事件效力',
                            initial: 'holiday',
                            options: {
                              'holiday': '法定节假日（自动停课并释放教室）',
                              'exam': '集中考试周标记',
                              'event': '普通校历事件（不停课）',
                            },
                          ),
                        ]);
                        if (f != null && await submit('admin/calendar', f)) {
                          if (c.mounted) setModalState(() {});
                        }
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                if (events.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 18),
                    child: Center(child: Text('暂无校历节假日安排')),
                  )
                else
                  for (final ev in events)
                    Container(
                      margin: const EdgeInsets.only(bottom: 8),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 13,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: pal.inputFill,
                        borderRadius: BorderRadius.circular(HigTokens.rControl),
                        border: Border.all(color: pal.glassBorder),
                      ),
                      child: Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: (ev['kind'] == 'holiday'
                                      ? pal.warnColor
                                      : pal.accent)
                                  .withValues(alpha: 0.16),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              switch (safeStr(ev['kind'])) {
                                'holiday' => '停课假期',
                                'exam' => '考试周',
                                _ => '校历事件',
                              },
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: ev['kind'] == 'holiday'
                                    ? pal.warnColor
                                    : pal.ink,
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                label(
                                  safeStr(ev['title']),
                                  size: HigTokens.subhead,
                                  weight: FontWeight.w700,
                                ),
                                label(
                                  '${safeStr(ev['startDate'])} 至 ${safeStr(ev['endDate'])}',
                                  size: 12.5,
                                  color: pal.muted,
                                  tabularFigures: true,
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            tooltip: '编辑此校历项',
                            icon: Icon(
                              Icons.edit_outlined,
                              size: 19,
                              color: pal.accent,
                            ),
                            onPressed: () async {
                              final f = await form(
                                '编辑校历事件',
                                [
                                  _Field(
                                    'title',
                                    '事件名称',
                                    initial: safeStr(ev['title']),
                                    maxLength: 80,
                                  ),
                                  _Field(
                                    'startDate',
                                    '开始日期（YYYY-MM-DD）',
                                    initial: safeStr(ev['startDate']),
                                    maxLength: 10,
                                  ),
                                  _Field(
                                    'endDate',
                                    '结束日期（YYYY-MM-DD）',
                                    initial: safeStr(ev['endDate']),
                                    maxLength: 10,
                                  ),
                                  _Field(
                                    'kind',
                                    '事件类型',
                                    initial: safeStr(ev['kind'], 'holiday'),
                                    options: const {
                                      'holiday': '法定节假日（全校自动停课）',
                                      'exam': '集中考试周',
                                      'event': '校级活动',
                                    },
                                  ),
                                ],
                                action: '保存修改',
                              );
                              if (f != null &&
                                  await submit('admin/calendar', {
                                    'id': ev['id'],
                                    ...f,
                                  })) {
                                message('校历事件已更新');
                                if (c.mounted) setModalState(() {});
                              }
                            },
                          ),
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            tooltip: '删除此校历项',
                            icon: Icon(
                              Icons.delete_outline_rounded,
                              size: 19,
                              color: pal.busyColor,
                            ),
                            onPressed: () async {
                              if (await submit('admin/calendar/delete', {
                                'id': ev['id'],
                              })) {
                                if (c.mounted) setModalState(() {});
                              }
                            },
                          ),
                        ],
                      ),
                    ),
              ],
            ),
            actions: [
              GlassButton(
                text: '完成',
                onPressed: () => Navigator.of(c).pop(),
              ),
            ],
          );
          },
        ),
      ),
    );
  }

  // --- B1: Classic Weekly Timetable Grid (7 Days x 5 Periods + Odd/Even Week & Holiday Suspension) ---

  Widget buildWeeklyTimetableSection({
    required String title,
    required List<RowData> allMatchedCourses,
    required bool showClass,
    required bool showTeacher,
    Widget? headerControls,
    Widget? action,
  }) {
    final activeW = (viewingWeek <= 0 ? currentAcademicWeek : viewingWeek)
        .clamp(1, totalSemesterWeeks);
    final weekMonday = semesterStartMonday.add(Duration(days: (activeW - 1) * 7));
    final weekSunday = weekMonday.add(const Duration(days: 6));
    final isCurrentW = activeW == currentAcademicWeek;
    final parityLabel = activeW.isOdd ? '单周' : '双周';
    final isExamW = activeW >= examStartWeek && activeW <= totalSemesterWeeks;

    final weekOptions = {
      for (int w = 1; w <= totalSemesterWeeks; w++)
        '$w':
            '第 $w 周（${w.isOdd ? '单周' : '双周'}${w == currentAcademicWeek ? ' · 本周' : ''}${w >= examStartWeek ? ' · 考试周' : ''}）',
    };

    // Filter courses active in `activeW` (checking StartWeek..EndWeek & Odd/Even WeekType!)
    final weekCourses = allMatchedCourses
        .where((c) => courseMatchesWeek(c, activeW))
        .toList();
    final activeEffectiveCount = weekCourses.where((c) {
      final dIdx = (safeInt(c['day'], 1) - 1).clamp(0, 6);
      return holidayOn(weekMonday.add(Duration(days: dIdx))) == null;
    }).length;
    final holidaySuspendedCount = weekCourses.length - activeEffectiveCount;

    return section(
      title,
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (headerControls != null) ...[
            headerControls,
            const SizedBox(height: 12),
          ],
          // Week switcher & Grid/List view toggle bar
          Wrap(
            spacing: 10,
            runSpacing: 10,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Wrap(
                spacing: 6,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    tooltip: '上一教学周',
                    onPressed: activeW > 1
                        ? () => updateView(() {
                            _userPinnedWeek = true;
                            viewingWeek = activeW - 1;
                          })
                        : null,
                    icon: Icon(
                      Icons.chevron_left_rounded,
                      color: activeW > 1 ? pal.ink : pal.muted,
                    ),
                  ),
                  SizedBox(
                    width: 224,
                    child: GlassSelectField(
                      title: '教学周次',
                      value: '$activeW',
                      choices: weekOptions,
                      expanded: true,
                      onChanged: (v) => updateView(() {
                        _userPinnedWeek = true;
                        viewingWeek = int.parse(v);
                      }),
                    ),
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    tooltip: '下一教学周',
                    onPressed: activeW < totalSemesterWeeks
                        ? () => updateView(() {
                            _userPinnedWeek = true;
                            viewingWeek = activeW + 1;
                          })
                        : null,
                    icon: Icon(
                      Icons.chevron_right_rounded,
                      color: activeW < totalSemesterWeeks ? pal.ink : pal.muted,
                    ),
                  ),
                  if (!isCurrentW)
                    GlassButton(
                      compact: true,
                      icon: Icons.today_rounded,
                      text: '回到本周（第$currentAcademicWeek周）',
                      onPressed: () => updateView(() {
                        _userPinnedWeek = false;
                        viewingWeek = currentAcademicWeek;
                      }),
                    ),
                ],
              ),
              SizedBox(
                width: 186,
                child: GlassSegmentedControl<bool>(
                  value: timetableGridMode,
                  segments: const [
                    (true, '周网格', Icons.grid_on_rounded),
                    (false, '列表', Icons.view_agenda_outlined),
                  ],
                  onChanged: (v) => updateView(() => timetableGridMode = v),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          label(
            '第 $activeW 周（$parityLabel${isExamW ? ' · 期末考试周' : ''}）· ${day(weekMonday)} 至 ${day(weekSunday)} · 本周生效 $activeEffectiveCount 节课${holidaySuspendedCount > 0 ? '（另有 $holidaySuspendedCount 节因节假日停课）' : ''}（共关联 ${allMatchedCourses.length} 门）',
            size: 13,
            color: pal.muted,
            tabularFigures: true,
          ),
          const SizedBox(height: 12),
          if (timetableGridMode)
            _buildSevenDayGrid(
              activeW: activeW,
              weekMonday: weekMonday,
              weekCourses: weekCourses,
              showClass: showClass,
              showTeacher: showTeacher,
            )
          else
            _renderWeekAwareCourseList(
              weekCourses,
              weekMonday: weekMonday,
              showClass: showClass,
              showTeacher: showTeacher,
            ),
        ],
      ),
      action: action,
    );
  }

  Widget _buildSevenDayGrid({
    required int activeW,
    required DateTime weekMonday,
    required List<RowData> weekCourses,
    required bool showClass,
    required bool showTeacher,
  }) {
    final todayClean = campusToday;
    final nowMin = campusNow.hour * 60 + campusNow.minute;

    // 5 standard university daily bands covering 00:00..24:00 without losing any custom-slot course
    const bands = <(String, String, int, int)>[
      ('第1-2节', '08:00-09:30', 0, 585),
      ('第3-4节', '10:00-11:30', 585, 705),
      ('午间/5-6节', '12:00-13:30', 705, 825),
      ('第7-8节', '14:00-15:30', 825, 945),
      ('第9-11节/晚', '16:00-22:00', 945, 1441),
    ];

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 780),
        child: SizedBox(
          width: math.max(780, MediaQuery.sizeOf(context).width - 104),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Header row: Time column + Mon..Sun
              Container(
                padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 6),
                decoration: BoxDecoration(
                  color: pal.inputFill,
                  borderRadius: BorderRadius.circular(HigTokens.rControl),
                  border: Border.all(color: pal.glassBorder),
                ),
                child: Row(
                  children: [
                    SizedBox(
                      width: 86,
                      child: Center(
                        child: label(
                          '节次 / 星期',
                          size: 12.5,
                          color: pal.muted,
                          weight: FontWeight.w700,
                        ),
                      ),
                    ),
                    for (int d = 1; d <= 7; d++)
                      Expanded(
                        child: Builder(
                          builder: (_) {
                            final cellDate = weekMonday.add(
                              Duration(days: d - 1),
                            );
                            final isToday = cellDate.isAtSameMomentAs(
                              todayClean,
                            );
                            final hol = holidayOn(cellDate);
                            return Container(
                              margin: const EdgeInsets.symmetric(horizontal: 3),
                              padding: const EdgeInsets.symmetric(
                                vertical: 5,
                                horizontal: 4,
                              ),
                              decoration: BoxDecoration(
                                color: isToday
                                    ? pal.ink
                                    : hol != null
                                    ? pal.warnColor.withValues(alpha: 0.14)
                                    : Colors.transparent,
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Column(
                                children: [
                                  Text(
                                    '周${'一二三四五六日'[d - 1]}${isToday ? '·今' : ''}',
                                    style: TextStyle(
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w700,
                                      color: isToday
                                          ? (widget.darkMode
                                                ? const Color(0xFF141416)
                                                : Colors.white)
                                          : pal.ink,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    hol != null
                                        ? '休·停课'
                                        : '${cellDate.month.toString().padLeft(2, '0')}/${cellDate.day.toString().padLeft(2, '0')}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: hol != null
                                          ? FontWeight.w700
                                          : FontWeight.w500,
                                      color: isToday
                                          ? (widget.darkMode
                                                ? const Color(0xCC141416)
                                                : Colors.white70)
                                          : hol != null
                                          ? pal.warnColor
                                          : pal.muted,
                                      fontFeatures: const [
                                        FontFeature.tabularFigures(),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 6),
              // 5 Period Rows
              for (final band in bands)
                Builder(
                  builder: (_) {
                    final isNowBand =
                        activeW == currentAcademicWeek &&
                        nowMin >= band.$3 &&
                        nowMin < band.$4;
                    return Container(
                      margin: const EdgeInsets.only(bottom: 6),
                      constraints: const BoxConstraints(minHeight: 88),
                      decoration: BoxDecoration(
                        color: isNowBand
                            ? pal.accentSoft.withValues(
                                alpha: widget.darkMode ? 0.22 : 0.09,
                              )
                            : pal.cardFill.withValues(alpha: 0.55),
                        borderRadius: BorderRadius.circular(HigTokens.rControl),
                        border: Border.all(
                          color: isNowBand
                              ? pal.accent.withValues(alpha: 0.35)
                              : pal.glassBorder,
                        ),
                      ),
                      child: IntrinsicHeight(
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            // Period label cell
                            Container(
                              width: 86,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 10,
                              ),
                              decoration: BoxDecoration(
                                border: Border(
                                  right: BorderSide(color: pal.line),
                                ),
                              ),
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  if (isNowBand)
                                    Container(
                                      margin: const EdgeInsets.only(bottom: 3),
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 6,
                                        vertical: 1,
                                      ),
                                      decoration: BoxDecoration(
                                        color: pal.freeColor.withValues(
                                          alpha: 0.18,
                                        ),
                                        borderRadius: BorderRadius.circular(6),
                                      ),
                                      child: Text(
                                        '当前节',
                                        style: TextStyle(
                                          fontSize: 10.5,
                                          fontWeight: FontWeight.w700,
                                          color: pal.freeColor,
                                        ),
                                      ),
                                    ),
                                  label(
                                    band.$1,
                                    size: 12.5,
                                    weight: FontWeight.w700,
                                    align: TextAlign.center,
                                  ),
                                  const SizedBox(height: 2),
                                  label(
                                    band.$2,
                                    size: 11,
                                    color: pal.muted,
                                    tabularFigures: true,
                                    align: TextAlign.center,
                                  ),
                                ],
                              ),
                            ),
                            // 7 weekday cells
                            for (int d = 1; d <= 7; d++)
                              Expanded(
                                child: Builder(
                                  builder: (_) {
                                    final cellDate = weekMonday.add(
                                      Duration(days: d - 1),
                                    );
                                    final isToday = cellDate.isAtSameMomentAs(
                                      todayClean,
                                    );
                                    final hol = holidayOn(cellDate);
                                    final cellCourses = weekCourses.where((c) {
                                      if (safeInt(c['day']) != d) return false;
                                      final st = safeInt(c['start']);
                                      final en = safeInt(c['end']);
                                      return st < band.$4 && en > band.$3;
                                    }).toList()
                                      ..sort(
                                        (a, b) => safeInt(
                                          a['start'],
                                        ).compareTo(safeInt(b['start'])),
                                      );

                                    return Container(
                                      padding: const EdgeInsets.all(4),
                                      decoration: BoxDecoration(
                                        color: isToday
                                            ? pal.accentSoft.withValues(
                                                alpha: widget.darkMode
                                                    ? 0.16
                                                    : 0.05,
                                              )
                                            : null,
                                        border: d < 7
                                            ? Border(
                                                right: BorderSide(
                                                  color: pal.line,
                                                  width: 0.6,
                                                ),
                                              )
                                            : null,
                                      ),
                                      child: cellCourses.isEmpty
                                          ? (hol != null && band == bands.first
                                                ? Center(
                                                    child: Text(
                                                      safeStr(hol['title']),
                                                      textAlign:
                                                          TextAlign.center,
                                                      style: TextStyle(
                                                        fontSize: 11,
                                                        color: pal.warnColor,
                                                        fontWeight:
                                                            FontWeight.w600,
                                                      ),
                                                    ),
                                                  )
                                                : const SizedBox.shrink())
                                          : Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.stretch,
                                              children: [
                                                for (final c in cellCourses)
                                                  Padding(
                                                    padding:
                                                        const EdgeInsets.only(
                                                          bottom: 4,
                                                        ),
                                                    child: InkWell(
                                                      borderRadius:
                                                          BorderRadius.circular(
                                                            10,
                                                          ),
                                                      onTap: () =>
                                                          showCourseCellModal(
                                                            c,
                                                            cellDate,
                                                            hol,
                                                          ),
                                                      child: Container(
                                                        padding:
                                                            const EdgeInsets.all(
                                                              7,
                                                            ),
                                                        decoration: BoxDecoration(
                                                          color: hol != null
                                                              ? pal.warnColor
                                                                    .withValues(
                                                                      alpha:
                                                                          0.12,
                                                                    )
                                                              : pal.solidCardBg
                                                                    .withValues(
                                                                      alpha:
                                                                          0.88,
                                                                    ),
                                                          borderRadius:
                                                              BorderRadius.circular(
                                                                10,
                                                              ),
                                                          border: Border.all(
                                                            color: hol != null
                                                                ? pal.warnColor
                                                                      .withValues(
                                                                        alpha:
                                                                            0.45,
                                                                      )
                                                                : pal.glassBorder,
                                                          ),
                                                        ),
                                                        child: Column(
                                                          crossAxisAlignment:
                                                              CrossAxisAlignment
                                                                  .start,
                                                          children: [
                                                            if (hol != null)
                                                              Text(
                                                                '【假期停课】',
                                                                style: TextStyle(
                                                                  fontSize:
                                                                      10.5,
                                                                  fontWeight:
                                                                      FontWeight
                                                                          .w700,
                                                                  color: pal
                                                                      .warnColor,
                                                                ),
                                                              ),
                                                            Text(
                                                              '${safeStr(c['name'])}${safeInt(c['start']) < band.$3 ? '（续）' : ''}',
                                                              maxLines: 2,
                                                              overflow:
                                                                  TextOverflow
                                                                      .ellipsis,
                                                              style: TextStyle(
                                                                fontSize: 12.5,
                                                                fontWeight:
                                                                    FontWeight
                                                                        .w700,
                                                                color: pal.ink,
                                                                decoration:
                                                                    hol != null
                                                                    ? TextDecoration
                                                                          .lineThrough
                                                                    : null,
                                                              ),
                                                            ),
                                                            const SizedBox(
                                                              height: 2,
                                                            ),
                                                            Text(
                                                              '${clock(safeInt(c['start']))}-${clock(safeInt(c['end']))}',
                                                              maxLines: 1,
                                                              overflow:
                                                                  TextOverflow
                                                                      .ellipsis,
                                                              style: TextStyle(
                                                                fontSize: 10.5,
                                                                color: pal.ink,
                                                                fontWeight:
                                                                    FontWeight
                                                                        .w600,
                                                                fontFeatures: const [
                                                                  FontFeature.tabularFigures(),
                                                                ],
                                                              ),
                                                            ),
                                                            Text(
                                                              roomName(
                                                                safeStr(
                                                                  c['room'],
                                                                ),
                                                              ),
                                                              maxLines: 1,
                                                              overflow:
                                                                  TextOverflow
                                                                      .ellipsis,
                                                              style: TextStyle(
                                                                fontSize: 11,
                                                                color:
                                                                    pal.muted,
                                                                fontWeight:
                                                                    FontWeight
                                                                        .w600,
                                                              ),
                                                            ),
                                                            if (showTeacher ||
                                                                showClass)
                                                              Text(
                                                                [
                                                                  if (showClass)
                                                                    className(
                                                                      safeStr(
                                                                        c['classId'],
                                                                      ),
                                                                    ),
                                                                  if (showTeacher)
                                                                    safeStr(
                                                                      c['teacher'],
                                                                    ),
                                                                ]
                                                                    .where(
                                                                      (s) => s
                                                                          .isNotEmpty,
                                                                    )
                                                                    .join(' · '),
                                                                maxLines: 1,
                                                                overflow:
                                                                    TextOverflow
                                                                        .ellipsis,
                                                                style: TextStyle(
                                                                  fontSize: 11,
                                                                  color:
                                                                      pal.muted,
                                                                ),
                                                              ),
                                                            const SizedBox(
                                                              height: 3,
                                                            ),
                                                            Container(
                                                              padding:
                                                                  const EdgeInsets.symmetric(
                                                                    horizontal:
                                                                        5,
                                                                    vertical: 1,
                                                                  ),
                                                              decoration: BoxDecoration(
                                                                color: pal
                                                                    .accentSoft,
                                                                borderRadius:
                                                                    BorderRadius.circular(
                                                                      5,
                                                                    ),
                                                              ),
                                                              child: Text(
                                                                courseWeekBadge(
                                                                  c,
                                                                ),
                                                                style: TextStyle(
                                                                  fontSize: 10,
                                                                  fontWeight:
                                                                      FontWeight
                                                                          .w700,
                                                                  color:
                                                                      pal.ink,
                                                                ),
                                                              ),
                                                            ),
                                                          ],
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                              ],
                                            ),
                                    );
                                  },
                                ),
                              ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _renderWeekAwareCourseList(
    List<RowData> items, {
    required DateTime weekMonday,
    required bool showClass,
    required bool showTeacher,
  }) {
    if (items.isEmpty) {
      return GlassEmptyState(
        icon: Icons.event_busy_rounded,
        title: '所选教学周暂无生效课程',
        subtitle: '可能因单双周轮空或处于课程起止周之外，可切换其他周次或查找空教室自习',
        actionText: '去智能找空教室',
        actionIcon: Icons.meeting_room_rounded,
        onAction: () {
          roomFinderMode = true;
          go(3);
        },
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (int d = 1; d <= 7; d++)
          if (items.any((c) => safeInt(c['day']) == d)) ...[
            const SizedBox(height: 8),
            Builder(
              builder: (_) {
                final cellDate = weekMonday.add(Duration(days: d - 1));
                final hol = holidayOn(cellDate);
                return Row(
                  children: [
                    label(
                      '星期${'一二三四五六日'[d - 1]}（${day(cellDate)}）',
                      weight: FontWeight.w700,
                      color: pal.accent,
                      tabularFigures: true,
                    ),
                    if (hol != null) ...[
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: pal.warnColor.withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          '${safeStr(hol['title'])} · 停课',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: pal.warnColor,
                          ),
                        ),
                      ),
                    ],
                  ],
                );
              },
            ),
            for (final c in (items.where((c) => safeInt(c['day']) == d).toList()
              ..sort(
                (a, b) => safeInt(a['start']).compareTo(safeInt(b['start'])),
              )))
              ListTile(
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
                    Icons.menu_book_rounded,
                    size: 19,
                    color: pal.accent,
                  ),
                ),
                title: label(
                  '${safeStr(c['name'])}  [${courseWeekBadge(c)}]',
                  weight: FontWeight.w600,
                ),
                subtitle: label(
                  '${clock(safeInt(c['start']))} — ${clock(safeInt(c['end']))} · ${roomName(safeStr(c['room']))}'
                  '${showClass ? ' · ${className(safeStr(c['classId']))}' : ''}'
                  '${showTeacher ? ' · ${safeStr(c['teacher'])}' : ''}',
                  size: 14,
                  color: pal.muted,
                  tabularFigures: true,
                ),
                trailing: Icon(
                  Icons.chevron_right_rounded,
                  color: pal.muted,
                  size: 19,
                ),
                onTap: () {
                  final cellDate = weekMonday.add(Duration(days: d - 1));
                  showCourseCellModal(c, cellDate, holidayOn(cellDate));
                },
              ),
          ],
      ],
    );
  }

  void showCourseCellModal(RowData c, DateTime cellDate, RowData? holiday) {
    final rm = rooms.firstWhere((r) => r['id'] == c['room'], orElse: () => {});
    final dIdx = (safeInt(c['day'], 1) - 1).clamp(0, 6);
    showGlassModal<void>(
      builder: (ctx) => GlassDialog(
        title: safeStr(c['name']),
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (holiday != null)
              Container(
                margin: const EdgeInsets.only(bottom: 10),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: pal.warnColor.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: pal.warnColor.withValues(alpha: 0.4),
                  ),
                ),
                child: label(
                  '${day(cellDate)} 处于「${safeStr(holiday['title'])}」期间，本日课程按校历停课。',
                  size: 13.5,
                  color: pal.warnColor,
                  weight: FontWeight.w700,
                ),
              ),
            label(
              '上课教室：${roomName(safeStr(c['room']))}',
              weight: FontWeight.w600,
            ),
            const SizedBox(height: 6),
            label(
              '上课时间：星期${'一二三四五六日'[dIdx]} ${clock(safeInt(c['start']))} — ${clock(safeInt(c['end']))}',
              tabularFigures: true,
            ),
            const SizedBox(height: 6),
            label(
              '教学周次：第 ${safeInt(c['startWeek'], 1)} 周 至 第 ${safeInt(c['endWeek'], 18)} 周（${weekTypeLabel(safeInt(c['weekType']))}）',
              tabularFigures: true,
            ),
            const SizedBox(height: 6),
            label('授课教师：${safeStr(c['teacher'])}（${safeStr(c['teacherId'])}）'),
            const SizedBox(height: 6),
            label('上课班级：${className(safeStr(c['classId']))}'),
          ],
        ),
        actions: [
          if (rm.isNotEmpty) ...[
            GlassButton(
              icon: Icons.place_outlined,
              text: '三维定位',
              onPressed: () {
                Navigator.pop(ctx);
                choose(safeStr(rm['building']), locate: true);
                go(0);
              },
            ),
            GlassButton(
              icon: Icons.meeting_room_outlined,
              text: '教室详情',
              onPressed: () {
                Navigator.pop(ctx);
                schedule(rm);
              },
            ),
          ],
          if (admin && rm.isNotEmpty) ...[
            GlassButton(
              icon: Icons.delete_outline_rounded,
              text: '删除课程',
              onPressed: () async {
                Navigator.pop(ctx);
                await confirmDeleteCourse(c);
              },
            ),
            GlassButton(
              primary: true,
              icon: Icons.edit_outlined,
              text: '编辑课程',
              onPressed: () {
                Navigator.pop(ctx);
                editCourse(rm, c);
              },
            ),
          ],
          GlassButton(text: '关闭', onPressed: () => Navigator.pop(ctx)),
        ],
      ),
    );
  }

  Future<void> confirmDeleteCourse(RowData c) async {
    final ok = await confirmAction(
      title: '确认删除课程',
      body: '确定要删除《${safeStr(c['name'])}》（${className(safeStr(c['classId']))} · ${roomName(safeStr(c['room']))}）吗？关联师生将收到课表变更通知。',
      confirmText: '确认删除',
    );
    if (ok && await submit('admin/course/delete', {'id': c['id']})) {
      message('课程已删除并同步通知关联师生');
    }
  }

  Future<bool> confirmAction({
    required String title,
    required String body,
    String confirmText = '确认',
  }) async {
    return await showGlassModal<bool>(
          builder: (c) => GlassDialog(
            maxWidth: 410,
            title: title,
            content: label(body, size: HigTokens.body),
            actions: [
              GlassButton(
                text: '取消',
                onPressed: () => Navigator.pop(c, false),
              ),
              GlassButton(
                primary: true,
                text: confirmText,
                onPressed: () => Navigator.pop(c, true),
              ),
            ],
          ),
        ) ??
        false;
  }

  // --- B2: Smart Empty Classroom "Room Finder" & Real-Time Free Room Board ---

  /// Computes exact minute (up to 1350 = 22:30 closing) until which `room` stays continuously free starting from `fromMin` on `d`.
  int continuousFreeUntil(RowData room, DateTime d, int fromMin) {
    const closingMin = 1350; // 22:30
    if (fromMin >= closingMin) return fromMin;
    if (status(room, d, fromMin, fromMin + 1) != '空闲') return fromMin;

    int earliestBusy = closingMin;
    final rid = safeStr(room['id']);
    final bid = safeStr(room['building']);
    final dStr = day(d);
    final slotDt = DateTime(d.year, d.month, d.day, fromMin ~/ 60, fromMin % 60);

    for (final c in _coursesByRoom[rid] ?? const <RowData>[]) {
      if (!isCourseActiveOnDate(c, d)) continue;
      final st = safeInt(c['start']);
      if (st >= fromMin && st < earliestBusy) earliestBusy = st;
    }
    for (final b in _busyByRoom[rid] ?? const <RowData>[]) {
      if (b['date'] != dStr) continue;
      final st = safeInt(b['start']);
      if (st >= fromMin && st < earliestBusy) earliestBusy = st;
    }
    for (final m in _maintByBuilding[bid] ?? const <RowData>[]) {
      final mRoom = safeStr(m['room']);
      if ((mRoom.isEmpty || mRoom == rid) && isMaintenanceActiveAt(m, slotDt)) {
        return fromMin;
      }
    }
    return earliestBusy;
  }

  Widget buildSmartRoomFinderSliver(double padH) {
    final todayStr = day(campusToday);
    final isTodaySelected = day(date) == todayStr;
    final nowMin = campusNow.hour * 60 + campusNow.minute;
    final minValidStart = (((nowMin + 29) ~/ 30) * 30).clamp(480, 1290);
    final checkStart = isTodaySelected
        ? math.max(start.clamp(480, 1290), minValidStart)
        : start.clamp(480, 1290);
    final reqEnd = (checkStart + finderDurationMin).clamp(checkStart + 30, 1410);
    final slotAlreadyPast = DateTime(
      date.year,
      date.month,
      date.day,
      checkStart ~/ 60,
      checkStart % 60,
    ).isBefore(campusNow);

    final candidates = <(RowData room, int freeUntil, int freeMinutes)>[];
    if (!slotAlreadyPast) {
      for (final r in rooms) {
        // Strictly exclude dorm rooms and outdoor sports fields from classroom finder (F-31)
        if (const ['房间', '场地'].contains(safeStr(r['kind']))) continue;
        if (finderBuilding.isNotEmpty && r['building'] != finderBuilding) {
          continue;
        }
        if (safeInt(r['capacity']) < finderMinSeats) continue;
        final equip = safeStr(r['equipment']);
        if (finderNeedProjector && !equip.contains('投影')) continue;
        if (finderNeedBoard && !equip.contains('白板')) continue;

        final until = continuousFreeUntil(r, date, checkStart);
        final avail = until - checkStart;
        if (avail >= finderDurationMin) {
          candidates.add((r, until, avail));
        }
      }
    }

    // Sort by longest continuous free window first, then best-fit seat capacity (F-31)
    candidates.sort((a, b) {
      final byFree = b.$3.compareTo(a.$3);
      if (byFree != 0) return byFree;
      final capDiffA = safeInt(a.$1['capacity']) - finderMinSeats;
      final capDiffB = safeInt(b.$1['capacity']) - finderMinSeats;
      return capDiffA.compareTo(capDiffB);
    });

    // Group by building for the Real-Time Free Classroom Board
    final grouped = <String, List<(RowData, int, int)>>{};
    for (final item in candidates) {
      final bid = safeStr(item.$1['building']);
      grouped.putIfAbsent(bid, () => []).add(item);
    }

    final validStartChoices = <String, String>{
      for (int m = isTodaySelected ? minValidStart : 480; m <= 1290; m += 30)
        '$m': '从 ${clock(m)} 起',
    };
    validStartChoices.putIfAbsent('$checkStart', () => '从 ${clock(checkStart)} 起');

    final teachingBuildingIds = {
      for (final r in rooms)
        if (!const ['房间', '场地'].contains(safeStr(r['kind'])))
          safeStr(r['building']),
    };

    return SliverPadding(
      padding: EdgeInsets.fromLTRB(padH, 0, padH, 24),
      sliver: SliverToBoxAdapter(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            section(
              '空教室智能「找房」与实时空闲榜',
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      GlassButton(
                        compact: true,
                        icon: Icons.calendar_today_outlined,
                        text: '${day(date)}（第${weekOfDate(date).clamp(1, totalSemesterWeeks)}周）',
                        onPressed: chooseDate,
                      ),
                      drop(
                        '起始时间',
                        '$checkStart',
                        validStartChoices,
                        (s) => updateView(() {
                          _userPickedSlot = true;
                          start = int.parse(s);
                          end = (start + finderDurationMin).clamp(30, 1410);
                        }),
                      ),
                      drop(
                        '连续可用时长',
                        '$finderDurationMin',
                        const {
                          '45': '至少 1 节（45分钟）',
                          '90': '连排两节（90分钟）',
                          '120': '连续 2 小时',
                          '180': '连续 3 小时（半天）',
                          '240': '连续 4 小时',
                        },
                        (s) => updateView(() {
                          finderDurationMin = int.parse(s);
                          end = (checkStart + finderDurationMin).clamp(30, 1410);
                        }),
                      ),
                      drop(
                        '人数规模',
                        '$finderMinSeats',
                        const {
                          '0': '人数不限',
                          '24': '24 人以上',
                          '36': '36 人以上',
                          '60': '60 人以上',
                          '72': '72 人以上',
                        },
                        (s) => updateView(() => finderMinSeats = int.parse(s)),
                      ),
                      drop(
                        '偏好建筑',
                        finderBuilding,
                        {
                          '': '全校教学楼宇',
                          for (final b in buildings)
                            if (teachingBuildingIds.contains(safeStr(b['id'])) ||
                                safeStr(b['id']) == finderBuilding)
                              safeStr(b['id']): safeStr(b['name']),
                        },
                        (s) => updateView(() => finderBuilding = s),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      FilterChip(
                        label: const Text('需要投影仪'),
                        selected: finderNeedProjector,
                        onSelected: (v) =>
                            updateView(() => finderNeedProjector = v),
                      ),
                      FilterChip(
                        label: const Text('需要白板'),
                        selected: finderNeedBoard,
                        onSelected: (v) =>
                            updateView(() => finderNeedBoard = v),
                      ),
                      label(
                        slotAlreadyPast
                            ? '当前所选日期及起始时段已过，请切换至明日或更晚日期'
                            : '共匹配到 ${candidates.length} 间教学教室（${clock(checkStart)} 起可连续用满 $finderDurationMin 分钟 · 按连续空闲最长优先、再按最贴合座位数排序）',
                        size: 13.5,
                        color: slotAlreadyPast ? pal.warnColor : pal.muted,
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            if (candidates.isEmpty)
              Container(
                decoration: panel(context),
                child: GlassEmptyState(
                  icon: Icons.search_off_rounded,
                  title: '未找到满足连续时长与设备要求的空教室',
                  subtitle: '建议缩短连续时长、放宽座位数或切换其他起始时间',
                  actionText: '放宽找房条件',
                  actionIcon: Icons.refresh_rounded,
                  onAction: () => updateView(() {
                    finderMinSeats = 0;
                    finderDurationMin = 90;
                    finderNeedProjector = false;
                    finderNeedBoard = false;
                    finderBuilding = '';
                  }),
                ),
              )
            else
              for (final entry in grouped.entries)
                Container(
                  margin: const EdgeInsets.only(bottom: 14),
                  padding: const EdgeInsets.all(18),
                  decoration: panel(context),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Icon(
                            Icons.apartment_rounded,
                            size: 20,
                            color: pal.accent,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: label(
                              '${buildingName(entry.key)}（可用 ${entry.value.length} 间）',
                              size: 17.5,
                              weight: FontWeight.w700,
                            ),
                          ),
                          GlassButton(
                            compact: true,
                            icon: Icons.place_outlined,
                            text: '场景查看',
                            onPressed: () {
                              choose(entry.key, locate: true);
                              go(0);
                            },
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      for (int i = 0; i < entry.value.length; i++) ...[
                        if (i > 0) Divider(height: 1, color: pal.line),
                        Builder(
                          builder: (_) {
                            final (r, until, availMin) = entry.value[i];
                            final hrs = availMin ~/ 60, mins = availMin % 60;
                            final durStr = hrs > 0
                                ? '$hrs小时${mins > 0 ? '$mins分' : ''}'
                                : '$mins分钟';
                            final untilLabel = until >= 1350
                                ? '空闲至闭馆 22:30（可用 $durStr）'
                                : '空闲至 ${clock(until)}（连续可用 $durStr）';
                            return ListTile(
                              contentPadding: const EdgeInsets.symmetric(
                                vertical: 3,
                              ),
                              leading: Container(
                                width: 40,
                                height: 40,
                                decoration: BoxDecoration(
                                  color: pal.freeColor.withValues(alpha: 0.14),
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                alignment: Alignment.center,
                                child: Text(
                                  safeStr(r['name']),
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w700,
                                    color: pal.freeColor,
                                  ),
                                ),
                              ),
                              title: Row(
                                children: [
                                  Flexible(
                                    child: label(
                                      '${safeStr(r['name'])} · ${safeStr(r['kind'])}',
                                      weight: FontWeight.w700,
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: pal.freeColor.withValues(
                                        alpha: 0.13,
                                      ),
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                    child: Text(
                                      untilLabel,
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w700,
                                        color: pal.freeColor,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              subtitle: label(
                                '${safeInt(r['floor'])} 层 · ${safeInt(r['capacity'])} 座 · 设备：${safeStr(r['equipment'])}',
                                size: 13.5,
                                color: pal.muted,
                              ),
                              trailing: GlassButton(
                                compact: true,
                                primary: true,
                                text: '一键预约',
                                onPressed: () {
                                  updateView(() {
                                    start = checkStart;
                                    end = reqEnd;
                                  });
                                  reserve(r);
                                },
                              ),
                              onTap: () => schedule(r),
                            );
                          },
                        ),
                      ],
                    ],
                  ),
                ),
          ],
        ),
      ),
    );
  }

  // --- B9: Admin Full-Control Workbench + Batch CSV/JSON Register & Course Distribution ---

  Widget adminWorkbenchPage() {
    if (!admin) {
      return section(
        '管理工作台',
        const GlassEmptyState(
          icon: Icons.admin_panel_settings_outlined,
          title: '仅系统管理员可访问全校管理工作台',
          subtitle: '请使用管理员账号登录',
        ),
      );
    }

    final today = campusToday;
    final nowM = (campusNow.hour * 60 + campusNow.minute).clamp(0, 1439);
    final todayActiveCourses = rows('courses')
        .where((c) => isCourseActiveOnDate(c, today))
        .length;
    // Exclude dorm rooms & outdoor sports fields from classroom utilization denominator (F-35)
    final teachingRooms = rooms
        .where((r) => !const ['房间', '场地'].contains(safeStr(r['kind'])))
        .toList();
    final busyRoomsNow = teachingRooms
        .where(
          (r) => const ['上课', '已预约'].contains(status(r, today, nowM, nowM + 1)),
        )
        .length;
    final utilPct = teachingRooms.isEmpty
        ? 0
        : (100 * busyRoomsNow / teachingRooms.length).round();
    final pendingBookings = rows('bookings')
        .where((b) => b['status'] == '待审核')
        .length;
    final activeWaitlists = rows('waitlists')
        .where((w) => w['status'] == '候补中')
        .length;
    final openRepairs = rows('repairs')
        .where((r) => r['status'] != '已完成')
        .length;
    final allAccounts = rows('accounts');
    final studentCnt = allAccounts.where((u) => u['role'] == 'student').length;
    final teacherCnt = allAccounts.where((u) => u['role'] == 'teacher').length;

    // Data integrity audit: check room, classId, AND teacherId foreign keys (F-35)
    final roomSet = {for (final r in rooms) safeStr(r['id']).toLowerCase()};
    final classSet = {for (final c in classes) safeStr(c['id']).toLowerCase()};
    final teaSet = {
      for (final t in rows('teachers')) safeStr(t['id']).toLowerCase(),
    };
    int missingRoomCnt = 0;
    int missingClassCnt = 0;
    int missingTeaCnt = 0;
    final danglingCourses = rows('courses').where((c) {
      final badRoom = !roomSet.contains(safeStr(c['room']).toLowerCase());
      final badClass = !classSet.contains(safeStr(c['classId']).toLowerCase());
      final badTea = !teaSet.contains(safeStr(c['teacherId']).toLowerCase());
      if (badRoom) missingRoomCnt++;
      if (badClass) missingClassCnt++;
      if (badTea) missingTeaCnt++;
      return badRoom || badClass || badTea;
    }).length;

    Widget statCard({
      required IconData icon,
      required String value,
      required String title,
      required String sub,
      required VoidCallback onTap,
      Color? highlight,
    }) => InkWell(
      borderRadius: BorderRadius.circular(HigTokens.rCard),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(15),
        decoration: BoxDecoration(
          color: pal.cardFill,
          borderRadius: BorderRadius.circular(HigTokens.rCard),
          border: Border.all(
            color: highlight != null
                ? highlight.withValues(alpha: 0.45)
                : pal.glassBorder,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, size: 20, color: highlight ?? pal.ink),
                const Spacer(),
                Icon(Icons.arrow_outward_rounded, size: 16, color: pal.muted),
              ],
            ),
            const SizedBox(height: 10),
            label(
              value,
              size: 24,
              weight: FontWeight.w700,
              color: highlight ?? pal.ink,
              tabularFigures: true,
            ),
            const SizedBox(height: 2),
            label(title, size: HigTokens.subhead, weight: FontWeight.w700),
            label(sub, size: 12, color: pal.muted),
          ],
        ),
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ntpStandardClockBanner(showAdminActions: true),
        section(
          '全校运行态势工作台（点击指标直达处置）',
          LayoutBuilder(
            builder: (ctx, box) {
              final cols = box.maxWidth > 760
                  ? 3
                  : (box.maxWidth > 460 ? 2 : 1);
              final itemW = (box.maxWidth - (cols - 1) * 12) / cols;
              return Wrap(
                spacing: 12,
                runSpacing: 12,
                children: [
                  SizedBox(
                    width: itemW,
                    child: statCard(
                      icon: Icons.calendar_month_rounded,
                      value: '$todayActiveCourses 节',
                      title: '今日生效排课',
                      sub: '第 $currentAcademicWeek 周（${currentAcademicWeek.isOdd ? '单周' : '双周'}）全校总计 ${rows('courses').length} 门',
                      onTap: () => go(2),
                    ),
                  ),
                  SizedBox(
                    width: itemW,
                    child: statCard(
                      icon: Icons.pie_chart_outline_rounded,
                      value: '$utilPct%',
                      title: '实时教室利用率',
                      sub: '使用中 $busyRoomsNow / 共 ${teachingRooms.length} 间教学教室（不含宿舍与球场）',
                      onTap: () => go(3),
                    ),
                  ),
                  SizedBox(
                    width: itemW,
                    child: statCard(
                      icon: Icons.pending_actions_rounded,
                      value: '$pendingBookings 条',
                      title: '待审核教室预约',
                      sub: '另有 $activeWaitlists 条候补排队中',
                      highlight: pendingBookings > 0 ? pal.warnColor : null,
                      onTap: () => go(4),
                    ),
                  ),
                  SizedBox(
                    width: itemW,
                    child: statCard(
                      icon: Icons.handyman_rounded,
                      value: '$openRepairs 单',
                      title: '待办报修工单',
                      sub: openRepairs > 0 ? '点击设置恢复时间或完工' : '全校设施运行正常',
                      highlight: openRepairs > 0 ? pal.warnColor : null,
                      onTap: () => go(5),
                    ),
                  ),
                  SizedBox(
                    width: itemW,
                    child: statCard(
                      icon: Icons.groups_rounded,
                      value: '${allAccounts.length} 人',
                      title: '师生与班级管理',
                      sub: '教师 $teacherCnt · 学生 $studentCnt · ${classes.length} 个班级',
                      onTap: manageRoles,
                    ),
                  ),
                  SizedBox(
                    width: itemW,
                    child: statCard(
                      icon: Icons.verified_user_outlined,
                      value: danglingCourses == 0 ? '0 异常' : '$danglingCourses 条',
                      title: '数据完整性巡检',
                      sub: danglingCourses == 0
                          ? '教室/班级/教师外键 100% 闭环'
                          : '缺教室 $missingRoomCnt · 缺班级 $missingClassCnt · 缺教师 $missingTeaCnt',
                      highlight: danglingCourses == 0
                          ? pal.freeColor
                          : pal.busyColor,
                      onTap: () => go(2),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
        const SizedBox(height: 16),
        section(
          '校园全权批量治理中心（批量导师生 / 导班级教室 / 按课程周次导课表并自动分发）',
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              GlassButton(
                primary: true,
                icon: Icons.upload_file_rounded,
                text: '批量导入课程表（含起止周/单双周 & 自动分发）',
                onPressed: openBatchCourseImportModal,
              ),
              GlassButton(
                primary: true,
                icon: Icons.group_add_rounded,
                text: '批量注册学生 / 教师（CSV）',
                onPressed: openBatchUserImportModal,
              ),
              GlassButton(
                icon: Icons.domain_add_rounded,
                text: '批量导入班级 / 教室（CSV/JSON）',
                onPressed: openBatchClassRoomImportModal,
              ),
              GlassButton(
                icon: Icons.event_note_rounded,
                text: '学期开学日与节假日配置',
                onPressed: manageSemesterAndCalendar,
              ),
              GlassButton(
                icon: Icons.class_outlined,
                text: '班级增删改（${classes.length}）',
                onPressed: manageClasses,
              ),
              GlassButton(
                icon: Icons.manage_accounts_rounded,
                text: '用户增删与角色管理',
                onPressed: manageRoles,
              ),
              GlassButton(
                icon: Icons.emergency_share_rounded,
                text: '应急疏散与封控推演',
                onPressed: openEvacuationDrillModal,
              ),
              if (lastUserImportSummary.isNotEmpty ||
                  lastCourseImportSummary.isNotEmpty ||
                  lastClassRoomImportSummary.isNotEmpty)
                GlassButton(
                  icon: Icons.receipt_long_rounded,
                  text: '查看上次导入报告',
                  onPressed: openLastImportReportsModal,
                ),
            ],
          ),
        ),
      ],
    );
  }

  // --- Batch CSV/JSON User Registration Modal ---

  String _formatUserImportReportCsv(List<RowData> rows) {
    final buf = StringBuffer('行号,账号,姓名,角色,状态,初始密码状态,说明\n');
    for (final r in rows) {
      final ok = r['ok'] == true;
      final fields = [
        '${r['row'] ?? ''}',
        safeStr(r['name']),
        safeStr(r['realName']),
        safeStr(r['role']),
        ok ? '成功' : '失败',
        ok ? safeStr(r['initialPassword']) : '',
        ok ? '' : safeStr(r['error']),
      ].map((v) => '"${v.replaceAll('"', '""')}"').join(',');
      buf.writeln(fields);
    }
    return buf.toString();
  }

  Future<bool> _fetchAndCopyOneTimePasswordCsv() async {
    if (lastUserImportCsvCache.isNotEmpty) {
      await Clipboard.setData(ClipboardData(text: lastUserImportCsvCache));
      message('已从本会话缓存复制初始密码 CSV 到剪贴板');
      return true;
    }
    if (lastUserImportExportToken.isEmpty) {
      message('一次性初始密码导出凭证已使用或已过期，如需发放请通过「用户管理 → 重置密码」单独重置');
      return false;
    }
    try {
      final csv = await api.getText(
        'admin/import-users/export/$lastUserImportExportToken',
      );
      updateView(() {
        lastUserImportCsvCache = csv;
        lastUserImportExportToken = '';
      });
      await Clipboard.setData(ClipboardData(text: csv));
      message('已获取并复制一次性初始密码 CSV 到剪贴板（服务端凭证已自动销毁）');
      return true;
    } catch (e) {
      message(e.toString().replaceFirst('Exception: ', ''));
      return false;
    }
  }

  String _formatGenericImportReportCsv(List<RowData> rows) {
    final buf = StringBuffer('类型,行号,标识,状态,说明\n');
    for (final r in rows) {
      final ok = r['ok'] == true;
      final fields = [
        safeStr(r['type']),
        '${r['row'] ?? ''}',
        safeStr(r['key']),
        ok ? '成功' : '失败',
        safeStr(r['message']),
      ].map((v) => '"${v.replaceAll('"', '""')}"').join(',');
      buf.writeln(fields);
    }
    return buf.toString();
  }

  Future<void> openLastImportReportsModal() async {
    await showGlassModal<void>(
      builder: (c) => GlassDialog(
        maxWidth: 660,
        title: '最近一次批量导入报告存档',
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (lastUserImportSummary.isNotEmpty) ...[
              Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                alignment: WrapAlignment.spaceBetween,
                children: [
                  label(
                    '批量注册报告：$lastUserImportSummary',
                    size: 13.5,
                    weight: FontWeight.w700,
                  ),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      if (lastUserImportExportToken.isNotEmpty ||
                          lastUserImportCsvCache.isNotEmpty)
                        GlassButton(
                          compact: true,
                          primary: true,
                          icon: Icons.key_rounded,
                          text: lastUserImportCsvCache.isNotEmpty
                              ? '复制初始密码 CSV'
                              : '获取一次性初始密码 CSV',
                          onPressed: _fetchAndCopyOneTimePasswordCsv,
                        ),
                      GlassButton(
                        compact: true,
                        icon: Icons.copy_all_rounded,
                        text: '复制脱敏报告',
                        onPressed: () async {
                          await Clipboard.setData(
                            ClipboardData(
                              text: _formatUserImportReportCsv(
                                lastUserImportRows,
                              ),
                            ),
                          );
                          message('已复制脱敏批量注册结果到剪贴板');
                        },
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 6),
              for (final r in lastUserImportRows)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Text(
                    r['ok'] == true
                        ? '✓ 第${r['row']}行 ${r['name']}（${r['realName']} · ${r['role']}）成功 · ${r['initialPassword']}'
                        : '✗ 第${r['row']}行 ${r['name']} 失败：${r['error']}',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: r['ok'] == true ? pal.freeColor : pal.busyColor,
                    ),
                  ),
                ),
              const SizedBox(height: 14),
            ],
            if (lastCourseImportSummary.isNotEmpty) ...[
              Row(
                children: [
                  Expanded(
                    child: label(
                      '课表导入报告：$lastCourseImportSummary',
                      size: 13.5,
                      weight: FontWeight.w700,
                    ),
                  ),
                  GlassButton(
                    compact: true,
                    icon: Icons.copy_all_rounded,
                    text: '复制 CSV 报告',
                    onPressed: () async {
                      await Clipboard.setData(
                        ClipboardData(
                          text: _formatGenericImportReportCsv(
                            lastCourseImportRows,
                          ),
                        ),
                      );
                      message('已复制最近一次课表导入结果到剪贴板');
                    },
                  ),
                ],
              ),
              const SizedBox(height: 6),
              for (final r in lastCourseImportRows)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Text(
                    r['ok'] == true
                        ? '✓ 第${r['row']}行 [${r['key']}]：${r['message']}'
                        : '✗ 第${r['row']}行 [${r['key']}] 失败：${r['message']}',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: r['ok'] == true ? pal.freeColor : pal.busyColor,
                    ),
                  ),
                ),
              const SizedBox(height: 14),
            ],
            if (lastClassRoomImportSummary.isNotEmpty) ...[
              Row(
                children: [
                  Expanded(
                    child: label(
                      '班级/教室导入报告：$lastClassRoomImportSummary',
                      size: 13.5,
                      weight: FontWeight.w700,
                    ),
                  ),
                  if (lastClassRoomImportRows.isNotEmpty)
                    GlassButton(
                      compact: true,
                      icon: Icons.copy_all_rounded,
                      text: '复制 CSV 报告',
                      onPressed: () async {
                        await Clipboard.setData(
                          ClipboardData(
                            text: _formatGenericImportReportCsv(
                              lastClassRoomImportRows,
                            ),
                          ),
                        );
                        message('已复制最近一次班级/教室导入结果到剪贴板');
                      },
                    ),
                ],
              ),
              const SizedBox(height: 6),
              for (final r in lastClassRoomImportRows)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Text(
                    r['ok'] == true
                        ? '✓ 第${r['row']}行 [${r['key']}]：${r['message']}'
                        : '✗ 第${r['row']}行 [${r['key']}] 失败：${r['message']}',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: r['ok'] == true ? pal.freeColor : pal.busyColor,
                    ),
                  ),
                ),
            ],
          ],
        ),
        actions: [
          GlassButton(text: '关闭', onPressed: () => Navigator.pop(c)),
        ],
      ),
    );
  }

  Future<void> openBatchUserImportModal() async {
    const templateCsv =
        '# 账号,姓名,角色(仅支持 student/teacher),学号或工号,班级编号或名称(教师留空),手机号,初始密码(留空自动生成12位高熵随机密码)\n'
        'stu230102,李雷,student,2023002,计算机2301班,13900139002,\n'
        'stu230103,韩梅梅,student,2023003,cs2301,13900139003,\n'
        'tea_phys01,钱教授,teacher,T099,,13800138099,';

    // Default EMPTY to prevent accidental submission of fake sample accounts (F-7)
    final ctrl = TextEditingController();
    List<RowData> reportRows = const [];
    String summary = '';
    String exportToken = '';
    bool busy = false;
    bool reportExported = false;

    await showGlassModal<void>(
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (c, setModalState) {
          final hasUnexportedPasswords =
              !reportExported && exportToken.isNotEmpty;

          Future<void> requestClose() async {
            if (busy) {
              message('正在执行批量注册，请等待完成后再关闭');
              return;
            }
            if (hasUnexportedPasswords) {
              final ok = await confirmAction(
                title: '确认关闭导入窗口？',
                body:
                    '本次注册生成的初始密码尚未通过一次性 CSV 导出（10 分钟内有效且仅可导出一次）。关闭后仍可在管理工作台点击「查看上次导入报告」获取，确定现在关闭吗？',
                confirmText: '仍要关闭',
              );
              if (!ok || !c.mounted) return;
            }
            Navigator.pop(c);
          }

          return PopScope(
            canPop: false,
            onPopInvokedWithResult: (didPop, _) {
              if (!didPop) requestClose();
            },
            child: GlassDialog(
              maxWidth: 620,
              dismissible: !busy,
              onClose: requestClose,
              title: '批量注册学生与教师账号（CSV）',
              content: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  label(
                    '格式说明：每行一条记录，字段用英文逗号分隔；仅支持批量注册 student/teacher（管理员账号须单独创建）。初始密码不随 JSON 返回，请在完成后点击「获取一次性初始密码 CSV」。',
                    size: 13,
                    color: pal.muted,
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      GlassButton(
                        compact: true,
                        icon: Icons.folder_open_outlined,
                        text: '从本地文件导入',
                        onPressed: busy
                            ? null
                            : () => _loadLocalTextIntoController(
                                ctrl,
                                accept: '.csv,.txt',
                                title: '导入本地用户 CSV 文件',
                              ),
                      ),
                      GlassButton(
                        compact: true,
                        icon: Icons.copy_outlined,
                        text: '复制 CSV 格式模板',
                        onPressed: busy
                            ? null
                            : () async {
                                await Clipboard.setData(
                                  const ClipboardData(text: templateCsv),
                                );
                                message('已复制 CSV 模板到剪贴板，请按需修改真实数据后粘贴');
                              },
                      ),
                      GlassButton(
                        compact: true,
                        icon: Icons.cleaning_services_outlined,
                        text: '清空输入',
                        onPressed: busy
                            ? null
                            : () {
                                ctrl.clear();
                                setModalState(() {
                                  summary = '';
                                  reportRows = const [];
                                  exportToken = '';
                                  reportExported = false;
                                });
                              },
                      ),
                      if (lastUserImportSummary.isNotEmpty &&
                          reportRows.isEmpty)
                        GlassButton(
                          compact: true,
                          icon: Icons.history_rounded,
                          text: '加载上次导入报告',
                          onPressed: busy
                              ? null
                              : () {
                                  setModalState(() {
                                    summary = lastUserImportSummary;
                                    reportRows = lastUserImportRows;
                                    exportToken = lastUserImportExportToken;
                                    reportExported =
                                        lastUserImportCsvCache.isNotEmpty;
                                  });
                                },
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: ctrl,
                    enabled: !busy,
                    maxLines: 8,
                    style: const TextStyle(
                      fontSize: 13.5,
                      fontFamily: 'monospace',
                    ),
                    decoration: const InputDecoration(
                      labelText: '粘贴或编辑 CSV 批量用户清单（默认为空）',
                      hintText: templateCsv,
                      alignLabelWithHint: true,
                    ),
                  ),
                  if (summary.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: pal.cardFill,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: pal.glassBorder),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Wrap(
                            spacing: 8,
                            runSpacing: 6,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            alignment: WrapAlignment.spaceBetween,
                            children: [
                              label(
                                summary,
                                size: 13.5,
                                weight: FontWeight.w700,
                              ),
                              Wrap(
                                spacing: 6,
                                runSpacing: 6,
                                children: [
                                  if (exportToken.isNotEmpty ||
                                      lastUserImportCsvCache.isNotEmpty)
                                    GlassButton(
                                      compact: true,
                                      primary: true,
                                      icon: Icons.key_rounded,
                                      text: reportExported
                                          ? '再次复制初始密码 CSV'
                                          : '获取一次性初始密码 CSV（仅一次）',
                                      onPressed: () async {
                                        final ok =
                                            await _fetchAndCopyOneTimePasswordCsv();
                                        if (ok && c.mounted) {
                                          setModalState(() {
                                            reportExported = true;
                                            exportToken = '';
                                          });
                                        }
                                      },
                                    ),
                                  if (reportRows.isNotEmpty)
                                    GlassButton(
                                      compact: true,
                                      icon: Icons.copy_all_rounded,
                                      text: '复制脱敏报告',
                                      onPressed: () async {
                                        await Clipboard.setData(
                                          ClipboardData(
                                            text: _formatUserImportReportCsv(
                                              reportRows,
                                            ),
                                          ),
                                        );
                                        message('已将脱敏导入报告（CSV）复制到剪贴板');
                                      },
                                    ),
                                ],
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          for (final r in reportRows)
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 2),
                              child: Text(
                                r['ok'] == true
                                    ? '✓ 第${r['row']}行 ${r['name']}（${r['realName']} · ${r['role']}）成功 · ${r['initialPassword']}'
                                    : '✗ 第${r['row']}行 ${r['name']} 失败：${r['error']}',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: r['ok'] == true
                                      ? pal.freeColor
                                      : pal.busyColor,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
              actions: [
                GlassButton(
                  text: '关闭',
                  onPressed: busy ? null : requestClose,
                ),
                GlassButton(
                  primary: true,
                  icon: Icons.cloud_upload_outlined,
                  text: busy ? '正在导入（请勿关闭）…' : '执行批量注册',
                  onPressed: busy
                      ? null
                      : () async {
                          final users = _parseUsersCsv(ctrl.text);
                          if (users.isEmpty) {
                            message('请先粘贴或输入有效的 CSV 用户数据');
                            return;
                          }
                          setModalState(() => busy = true);
                          try {
                            final res = await api.send('admin/import-users', {
                              'users': users,
                            });
                            final rowsList = List<RowData>.from(
                              (res['results'] as List? ?? const []).map(
                                (e) => Map<String, dynamic>.from(e as Map),
                              ),
                            );
                            final tok = safeStr(res['exportToken']);
                            final synced = await refresh();
                            final sumText = (tok.isNotEmpty
                                    ? '批量注册完成：成功 ${res['succeeded'] ?? 0} 人，失败 ${res['failed'] ?? 0} 人（请点击「获取一次性初始密码 CSV」保存初始密码，10 分钟内有效）'
                                    : '批量注册完成：成功 ${res['succeeded'] ?? 0} 人，失败 ${res['failed'] ?? 0} 人') +
                                (synced ? '' : '（提示：刷新最新数据失败，请手动刷新）');
                            updateView(() {
                              lastUserImportSummary = sumText;
                              lastUserImportRows = rowsList;
                              lastUserImportExportToken = tok;
                              lastUserImportCsvCache = '';
                            });
                            if (!c.mounted) return;
                            setModalState(() {
                              busy = false;
                              reportExported = false;
                              exportToken = tok;
                              summary = sumText;
                              reportRows = rowsList;
                            });
                          } on ApiException catch (e) {
                            final rowsList = List<RowData>.from(
                              (e.data['results'] as List? ?? const []).map(
                                (x) => Map<String, dynamic>.from(x as Map),
                              ),
                            );
                            final errSum = rowsList.isNotEmpty
                                ? '${e.message}（成功 ${e.data['succeeded'] ?? 0} 人，失败 ${e.data['failed'] ?? rowsList.length} 人）'
                                : e.message;
                            if (rowsList.isNotEmpty) {
                              updateView(() {
                                lastUserImportSummary = errSum;
                                lastUserImportRows = rowsList;
                                lastUserImportExportToken = '';
                                lastUserImportCsvCache = '';
                              });
                            }
                            if (!c.mounted) return;
                            setModalState(() {
                              busy = false;
                              exportToken = '';
                              reportExported = false;
                              summary = errSum;
                              reportRows = rowsList;
                            });
                          } catch (e) {
                            if (!c.mounted) return;
                            setModalState(() {
                              busy = false;
                              summary = e.toString().replaceFirst(
                                'Exception: ',
                                '',
                              );
                            });
                          }
                        },
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Future<void> _loadLocalTextIntoController(
    TextEditingController ctrl, {
    required String accept,
    required String title,
  }) async {
    try {
      String? content;
      if (supportsBrowserFileUpload) {
        content = await pickLocalTextFile(accept: accept);
      } else {
        final f = await form(title, const [
          _Field('path', '请输入本地文件绝对路径（如 /Users/.../import.csv）', maxLength: 400),
        ]);
        if (f == null) return;
        content = await readLocalTextFileByPath(f['path'] ?? '');
        if (content == null) {
          message('文件不存在或无法读取，请检查路径');
          return;
        }
      }
      if (content != null && content.trim().isNotEmpty) {
        ctrl.text = content;
        message('已成功载入本地文件内容（共 ${content.length} 字符）');
      }
    } catch (e) {
      message('读取本地文件失败：${e.toString().replaceFirst('Exception: ', '')}');
    }
  }

  /// RFC 4180 CSV parser supporting double-quoted fields, embedded commas, and escaped quotes (`""`).
  List<List<String>> _parseCsvRows(String raw) {
    final rowsOut = <List<String>>[];
    final row = <String>[];
    final field = StringBuffer();
    bool inQuotes = false;
    bool atFieldStart = true;

    void pushField() {
      row.add(field.toString().trim());
      field.clear();
      atFieldStart = true;
    }

    void pushRow() {
      if (row.isEmpty) return;
      final allEmpty = row.every((c) => c.isEmpty);
      if (!allEmpty && !row.first.startsWith('#')) {
        rowsOut.add(List<String>.from(row));
      }
      row.clear();
    }

    for (int i = 0; i < raw.length; i++) {
      final ch = raw[i];
      if (inQuotes) {
        if (ch == '"') {
          if (i + 1 < raw.length && raw[i + 1] == '"') {
            field.write('"');
            i++;
          } else {
            inQuotes = false;
          }
        } else {
          field.write(ch);
        }
      } else {
        if (ch == '"' && atFieldStart) {
          inQuotes = true;
          atFieldStart = false;
        } else if (ch == ',') {
          pushField();
        } else if (ch == '\r' || ch == '\n') {
          if (ch == '\r' && i + 1 < raw.length && raw[i + 1] == '\n') i++;
          pushField();
          pushRow();
        } else {
          if (atFieldStart && (ch == ' ' || ch == '\t')) continue;
          atFieldStart = false;
          field.write(ch);
        }
      }
    }
    if (inQuotes) {
      throw const FormatException('CSV 中存在未闭合的双引号');
    }
    if (field.isNotEmpty || row.isNotEmpty) {
      pushField();
      pushRow();
    }
    return rowsOut;
  }

  List<RowData> _parseUsersCsv(String raw) {
    final out = <RowData>[];
    for (final cols in _parseCsvRows(raw)) {
      if (cols.isEmpty) continue;
      if (cols.first == '账号' || cols.first.toLowerCase() == 'name') continue;
      out.add({
        'name': cols[0],
        'realName': cols.length > 1 ? cols[1] : '',
        'role': cols.length > 2 && cols[2].isNotEmpty ? cols[2] : 'student',
        'code': cols.length > 3 ? cols[3] : '',
        'classId': cols.length > 4 ? cols[4] : '',
        'phone': cols.length > 5 ? cols[5] : '',
        'password': cols.length > 6 ? cols[6] : '',
      });
    }
    return out;
  }

  // --- Batch Course Import Modal (Per-Course StartWeek, EndWeek, Odd/Even Week + Auto Distribution) ---

  int _parseClockOrMinutes(String s) {
    final clean = s.trim();
    if (clean.contains(':')) {
      final parts = clean.split(':');
      if (parts.length != 2) return -1;
      final h = int.tryParse(parts[0].trim()) ?? -1;
      final m = int.tryParse(parts[1].trim()) ?? -1;
      if (h == 24 && m == 0) return 1440;
      if (h >= 0 && h <= 23 && m >= 0 && m < 60) return h * 60 + m;
      return -1;
    }
    final v = int.tryParse(clean) ?? -1;
    return (v >= 0 && v <= 1440) ? v : -1;
  }

  Future<void> openBatchCourseImportModal() async {
    const templateCourseCsv =
        '# 课程名称,教室编号(如 main101),星期(1-7),开始时间,结束时间,班级(编号或班级名称),任课教师(账号或姓名),起始周,结束周,单双周(每周/单周/双周)\n'
        '编译原理,main101,6,08:00,09:30,计算机2301班,王老师,1,16,单周\n'
        '人工智能导论,main101,6,08:00,09:30,计算机2302班,李老师,2,16,双周\n'
        '数字孪生实践,east202,6,14:00,15:30,软件2301班,teacher03,1,18,每周';

    final semStartCtrl = TextEditingController(text: day(semesterStartMonday));
    // Default EMPTY to prevent accidental submission of fake sample courses (F-7)
    final ctrl = TextEditingController();
    List<RowData> reportRows = const [];
    String summary = '';
    bool busy = false;

    await showGlassModal<void>(
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (c, setModalState) {
          void requestClose() {
            if (busy) {
              message('正在校验并分发课表，请等待完成后再关闭');
              return;
            }
            Navigator.pop(c);
          }

          return PopScope(
            canPop: false,
            onPopInvokedWithResult: (didPop, _) {
              if (!didPop) requestClose();
            },
            child: GlassDialog(
              maxWidth: 660,
              dismissible: !busy,
              onClose: requestClose,
              title: '批量导入课程表并按名单自动分发（支持起止周与单双周）',
              content: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: pal.cardFill,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: pal.glassBorder),
                    ),
                    child: label(
                      '• 幂等与冲突规则：重复导入完全相同的课程将自动幂等跳过不产生重复项；同一教室同一时段在「单周」与「双周」可分别排入不同课程互不冲突。\n'
                      '• 安全防误点：输入框默认为空，示例格式仅作占位提示与模板复制，不会预填假课程。',
                      size: 12.5,
                      color: pal.muted,
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: semStartCtrl,
                    enabled: !busy,
                    decoration: const InputDecoration(
                      labelText: '本学期第一周开学日期（YYYY-MM-DD，由此向后推算每一教学周）',
                      prefixIcon: Icon(Icons.event_available_rounded),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      GlassButton(
                        compact: true,
                        icon: Icons.folder_open_outlined,
                        text: '从本地文件导入',
                        onPressed: busy
                            ? null
                            : () => _loadLocalTextIntoController(
                                ctrl,
                                accept: '.csv,.json,.txt',
                                title: '导入本地课表 CSV / JSON 文件',
                              ),
                      ),
                      GlassButton(
                        compact: true,
                        icon: Icons.copy_outlined,
                        text: '复制 CSV 课表模板',
                        onPressed: busy
                            ? null
                            : () async {
                                await Clipboard.setData(
                                  const ClipboardData(text: templateCourseCsv),
                                );
                                message('已复制 CSV 课表模板到剪贴板，请替换为真实课表后粘贴');
                              },
                      ),
                      GlassButton(
                        compact: true,
                        icon: Icons.cleaning_services_outlined,
                        text: '清空内容',
                        onPressed: busy
                            ? null
                            : () {
                                ctrl.clear();
                                setModalState(() {
                                  summary = '';
                                  reportRows = const [];
                                });
                              },
                      ),
                      if (lastCourseImportSummary.isNotEmpty && reportRows.isEmpty)
                        GlassButton(
                          compact: true,
                          icon: Icons.history_rounded,
                          text: '加载上次导入报告',
                          onPressed: busy
                              ? null
                              : () {
                                  setModalState(() {
                                    summary = lastCourseImportSummary;
                                    reportRows = lastCourseImportRows;
                                  });
                                },
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: ctrl,
                    enabled: !busy,
                    maxLines: 8,
                    style: const TextStyle(fontSize: 13.5, fontFamily: 'monospace'),
                    decoration: const InputDecoration(
                      labelText: '粘贴 CSV 课程表（或标准 JSON { "courses": [...] }，默认为空）',
                      hintText: templateCourseCsv,
                      alignLabelWithHint: true,
                    ),
                  ),
                  if (summary.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: pal.cardFill,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: pal.glassBorder),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: label(
                                  summary,
                                  size: 13.5,
                                  weight: FontWeight.w700,
                                ),
                              ),
                              if (reportRows.isNotEmpty)
                                GlassButton(
                                  compact: true,
                                  icon: Icons.copy_all_rounded,
                                  text: '复制报告',
                                  onPressed: () async {
                                    await Clipboard.setData(
                                      ClipboardData(
                                        text: _formatGenericImportReportCsv(
                                          reportRows,
                                        ),
                                      ),
                                    );
                                    message('已复制逐行导入报告到剪贴板');
                                  },
                                ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          for (final r in reportRows)
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 2),
                              child: Text(
                                r['ok'] == true
                                    ? '✓ 第${r['row']}行 [${r['key']}]：${r['message']}'
                                    : '✗ 第${r['row']}行 [${r['key']}] 失败：${r['message']}',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: r['ok'] == true
                                      ? pal.freeColor
                                      : pal.busyColor,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
              actions: [
                GlassButton(text: '关闭', onPressed: busy ? null : requestClose),
                GlassButton(
                  primary: true,
                  icon: Icons.send_rounded,
                  text: busy ? '校验并分发中（请勿关闭）…' : '导入并自动分发课表',
                  onPressed: busy
                      ? null
                      : () async {
                          final text = ctrl.text.trim();
                          if (text.isEmpty) {
                            message('请先粘贴或输入 CSV / JSON 课表数据');
                            return;
                          }
                          RowData payload;
                          try {
                            if (text.startsWith('{')) {
                              payload = Map<String, dynamic>.from(
                                jsonDecode(text) as Map,
                              );
                            } else {
                              final parsedCourses = <RowData>[];
                              final csvRows = _parseCsvRows(text);
                              int rowIdx = 0;
                              for (final cols in csvRows) {
                                if (cols.isEmpty) continue;
                                if (cols.first == '课程名称' ||
                                    cols.first.toLowerCase() == 'name') {
                                  continue;
                                }
                                rowIdx++;
                                if (cols.length < 7) {
                                  throw FormatException(
                                    '第 $rowIdx 行列数不足（需至少 7 列）',
                                  );
                                }
                                final dVal = int.tryParse(cols[2]) ?? -1;
                                if (dVal < 1 || dVal > 7) {
                                  throw FormatException(
                                    '第 $rowIdx 行星期无效「${cols[2]}」（须为 1-7）',
                                  );
                                }
                                final stVal = _parseClockOrMinutes(cols[3]);
                                final enVal = _parseClockOrMinutes(cols[4]);
                                if (stVal < 0 || enVal <= stVal || enVal > 1440) {
                                  throw FormatException(
                                    '第 $rowIdx 行时段无效「${cols[3]}-${cols[4]}」（须为合法 HH:MM 且开始早于结束）',
                                  );
                                }
                                final swVal = cols.length > 7 && cols[7].isNotEmpty
                                    ? (int.tryParse(cols[7]) ?? -1)
                                    : 1;
                                final ewVal = cols.length > 8 && cols[8].isNotEmpty
                                    ? (int.tryParse(cols[8]) ?? -1)
                                    : totalSemesterWeeks;
                                if (swVal < 1 ||
                                    ewVal < swVal ||
                                    ewVal > totalSemesterWeeks) {
                                  throw FormatException(
                                    '第 $rowIdx 行起止周无效「$swVal-$ewVal」（须在 1-$totalSemesterWeeks 范围内）',
                                  );
                                }
                                parsedCourses.add({
                                  'id': '',
                                  'name': cols[0],
                                  'room': cols[1],
                                  'day': dVal,
                                  'start': stVal,
                                  'end': enVal,
                                  'classId': cols[5],
                                  'teacher': cols[6],
                                  'startWeek': swVal,
                                  'endWeek': ewVal,
                                  'weekParity': cols.length > 9 ? cols[9] : '每周',
                                });
                              }
                              if (parsedCourses.isEmpty) {
                                throw const FormatException('未解析到有效课程行');
                              }
                              payload = {'courses': parsedCourses};
                            }
                            final semDate = semStartCtrl.text.trim();
                            if (semDate.isNotEmpty) {
                              payload['semesterStartDate'] = semDate;
                            }
                          } catch (e) {
                            setModalState(() => summary = '格式解析错误：$e');
                            return;
                          }

                          setModalState(() => busy = true);
                          try {
                            final res = await api.send('admin/import', payload);
                            final rowsList = List<RowData>.from(
                              (res['results'] as List? ?? const []).map(
                                (e) => Map<String, dynamic>.from(e as Map),
                              ),
                            );
                            final synced = await refresh();
                            final sumText =
                                '导入完成：成功 ${res['succeeded'] ?? 0} 条（其中幂等跳过 ${res['skippedDuplicate'] ?? 0} 条），失败 ${res['failed'] ?? 0} 条；已自动向 ${res['distributedClasses'] ?? 0} 个班级（${res['distributedStudents'] ?? 0} 名学生）与 ${res['distributedTeachers'] ?? 0} 名教师分发课表！${synced ? '' : '（提示：刷新界面失败，请手动刷新）'}';
                            updateView(() {
                              lastCourseImportSummary = sumText;
                              lastCourseImportRows = rowsList;
                            });
                            if (!c.mounted) return;
                            setModalState(() {
                              busy = false;
                              summary = sumText;
                              reportRows = rowsList;
                            });
                          } on ApiException catch (e) {
                            final rowsList = List<RowData>.from(
                              (e.data['results'] as List? ?? const []).map(
                                (x) => Map<String, dynamic>.from(x as Map),
                              ),
                            );
                            final errSum = rowsList.isNotEmpty
                                ? '${e.message}（成功 ${e.data['succeeded'] ?? 0} 条，失败 ${e.data['failed'] ?? rowsList.length} 条）'
                                : e.message;
                            if (rowsList.isNotEmpty) {
                              updateView(() {
                                lastCourseImportSummary = errSum;
                                lastCourseImportRows = rowsList;
                              });
                            }
                            if (!c.mounted) return;
                            setModalState(() {
                              busy = false;
                              summary = errSum;
                              reportRows = rowsList;
                            });
                          } catch (e) {
                            if (!c.mounted) return;
                            setModalState(() {
                              busy = false;
                              summary = e.toString().replaceFirst(
                                'Exception: ',
                                '',
                              );
                            });
                          }
                        },
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Future<void> openBatchClassRoomImportModal() async {
    const sampleJson = '''{
  "classes": [
    { "id": "cy2401", "name": "网安2401班", "grade": "2024", "department": "网络空间安全学院" }
  ],
  "rooms": [
    { "id": "", "building": "main", "floor": 1, "name": "109", "capacity": 60, "kind": "研讨室", "equipment": "投影仪、白板" }
  ]
}''';
    // Default EMPTY to prevent accidental submission of fake sample classes/rooms (F-7)
    final ctrl = TextEditingController();
    String report = '';
    List<RowData> reportRows = const [];
    bool busy = false;

    await showGlassModal<void>(
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (c, setModalState) {
          void requestClose() {
            if (busy) {
              message('正在导入班级/教室数据，请等待完成后再关闭');
              return;
            }
            Navigator.pop(c);
          }

          return PopScope(
            canPop: false,
            onPopInvokedWithResult: (didPop, _) {
              if (!didPop) requestClose();
            },
            child: GlassDialog(
              maxWidth: 580,
              dismissible: !busy,
              onClose: requestClose,
              title: '批量导入班级与教室空间（幂等更新）',
              content: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  label(
                    '按「班级 → 教室 → 课程」顺序逐条校验写入：已存在相同班级编号或同一建筑下同名教室时自动执行幂等资料更新。输入框默认为空，防止误触创建测试数据。',
                    size: 13,
                    color: pal.muted,
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      GlassButton(
                        compact: true,
                        icon: Icons.folder_open_outlined,
                        text: '从本地文件导入',
                        onPressed: busy
                            ? null
                            : () => _loadLocalTextIntoController(
                                ctrl,
                                accept: '.json,.txt',
                                title: '导入本地班级/教室 JSON 文件',
                              ),
                      ),
                      GlassButton(
                        compact: true,
                        icon: Icons.copy_outlined,
                        text: '复制 JSON 模板',
                        onPressed: busy
                            ? null
                            : () async {
                                await Clipboard.setData(
                                  const ClipboardData(text: sampleJson),
                                );
                                message('已复制 JSON 模板到剪贴板，请修改后粘贴');
                              },
                      ),
                      GlassButton(
                        compact: true,
                        icon: Icons.cleaning_services_outlined,
                        text: '清空内容',
                        onPressed: busy
                            ? null
                            : () {
                                ctrl.clear();
                                setModalState(() {
                                  report = '';
                                  reportRows = const [];
                                });
                              },
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: ctrl,
                    enabled: !busy,
                    maxLines: 9,
                    style: const TextStyle(fontSize: 13, fontFamily: 'monospace'),
                    decoration: const InputDecoration(
                      labelText: 'JSON 批量导入内容（默认为空）',
                      hintText: sampleJson,
                      alignLabelWithHint: true,
                    ),
                  ),
                  if (report.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: label(report, size: 13.5, weight: FontWeight.w600),
                        ),
                        if (reportRows.isNotEmpty)
                          GlassButton(
                            compact: true,
                            icon: Icons.copy_all_rounded,
                            text: '复制报告',
                            onPressed: () async {
                              await Clipboard.setData(
                                ClipboardData(
                                  text: _formatGenericImportReportCsv(
                                    reportRows,
                                  ),
                                ),
                              );
                              message('已复制导入报告到剪贴板');
                            },
                          ),
                      ],
                    ),
                    for (final r in reportRows)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 2),
                        child: Text(
                          r['ok'] == true
                              ? '✓ 第${r['row']}行 [${r['key']}]：${r['message']}'
                              : '✗ 第${r['row']}行 [${r['key']}] 失败：${r['message']}',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: r['ok'] == true ? pal.freeColor : pal.busyColor,
                          ),
                        ),
                      ),
                  ],
                ],
              ),
              actions: [
                GlassButton(text: '关闭', onPressed: busy ? null : requestClose),
                GlassButton(
                  primary: true,
                  text: busy ? '导入中（请勿关闭）…' : '执行导入',
                  onPressed: busy
                      ? null
                      : () async {
                          final rawText = ctrl.text.trim();
                          if (rawText.isEmpty) {
                            message('请先粘贴 JSON 批量导入内容');
                            return;
                          }
                          Map<String, dynamic> body;
                          try {
                            body = Map<String, dynamic>.from(
                              jsonDecode(rawText) as Map,
                            );
                          } catch (e) {
                            setModalState(() => report = 'JSON 格式无效：$e');
                            return;
                          }
                          setModalState(() => busy = true);
                          try {
                            final res = await api.send('admin/import', body);
                            final rowsList = List<RowData>.from(
                              (res['results'] as List? ?? const []).map(
                                (e) => Map<String, dynamic>.from(e as Map),
                              ),
                            );
                            final synced = await refresh();
                            final repText =
                                '导入完成：成功 ${res['succeeded'] ?? 0} 条，失败 ${res['failed'] ?? 0} 条${synced ? '' : '（提示：刷新界面失败，请手动刷新）'}';
                            updateView(() {
                              lastClassRoomImportSummary = repText;
                              lastClassRoomImportRows = rowsList;
                            });
                            if (c.mounted) {
                              setModalState(() {
                                busy = false;
                                report = repText;
                                reportRows = rowsList;
                              });
                            }
                          } on ApiException catch (e) {
                            final rowsList = List<RowData>.from(
                              (e.data['results'] as List? ?? const []).map(
                                (x) => Map<String, dynamic>.from(x as Map),
                              ),
                            );
                            final errRep = rowsList.isNotEmpty
                                ? '${e.message}（成功 ${e.data['succeeded'] ?? 0} 条，失败 ${e.data['failed'] ?? rowsList.length} 条）'
                                : e.message;
                            if (rowsList.isNotEmpty) {
                              updateView(() {
                                lastClassRoomImportSummary = errRep;
                                lastClassRoomImportRows = rowsList;
                              });
                            }
                            if (c.mounted) {
                              setModalState(() {
                                busy = false;
                                report = errRep;
                                reportRows = rowsList;
                              });
                            }
                          } catch (e) {
                            if (c.mounted) {
                              setModalState(() {
                                busy = false;
                                report = e.toString().replaceFirst(
                                  'Exception: ',
                                  '',
                                );
                              });
                            }
                          }
                        },
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  // --- C6: Emergency Evacuation Drill & Pre-Plan Management Modal ---

  Future<void> openEvacuationDrillModal() async {
    if (!admin && !teacher) return;
    final bChoices = {
      for (final b in buildings) safeStr(b['id']): safeStr(b['name']),
    };
    if (bChoices.isEmpty) {
      message('暂无建筑数据，请先刷新');
      return;
    }
    String pickedBuilding = bChoices.containsKey(evacIncidentId)
        ? evacIncidentId
        : (bChoices.containsKey(selected) ? selected : bChoices.keys.first);
    String pickedType = evacIncidentType;
    String pickedAssembly = evacAssemblyId;
    double radius = evacBlockRadius.clamp(20.0, 180.0);
    final nameCtrl = TextEditingController();
    final noteCtrl = TextEditingController();

    final assemblyChoices = {
      for (final p in CampusNavigator.safeAssemblyPoints)
        p['id'] as String: p['name'] as String,
    };

    try {
      await showGlassModal(
        builder: (c) => ValueListenableBuilder<int>(
          valueListenable: dataRevision,
          builder: (c, _, __) => StatefulBuilder(
            builder: (c, setModalState) {
              final incB = _buildingById[pickedBuilding] ?? buildings.first;
              final bRooms =
                  rooms.where((r) => r['building'] == pickedBuilding).toList();
              final bRoomIds = {for (final r in bRooms) safeStr(r['id'])};
              final todayDate = campusToday;
              final affectedCourses = rows('courses')
                  .where(
                    (x) =>
                        bRoomIds.contains(safeStr(x['room'])) &&
                        isCourseActiveOnDate(x, todayDate),
                  )
                  .toList();
              final estStudents = affectedCourses.isEmpty
                  ? 0
                  : affectedCourses.fold<int>(0, (acc, x) {
                      final rm = _roomById[safeStr(x['room'])];
                      final cap = safeInt(rm?['capacity'], 45);
                      return acc + math.min(cap, 50);
                    });
              final routes = CampusNavigator.buildEvacuationRoutes(
                incidentBuilding: incB,
                assemblyPointId: pickedAssembly,
                blockRadius: radius,
                buildings: buildings,
              );
              final primaryDist = routes.isNotEmpty
                  ? CampusNavigator.routeDistanceMeters(routes.first).round()
                  : 0;
              final plans = rows('evacuationPlans');

              void activateDrillOnScene({
                required String bId,
                required String incType,
                required String asmId,
                required double rad,
              }) {
                final targetB = _buildingById[bId];
                if (targetB == null) return;
                final computed = CampusNavigator.buildEvacuationRoutes(
                  incidentBuilding: targetB,
                  assemblyPointId: asmId,
                  blockRadius: rad,
                  buildings: buildings,
                );
                updateView(() {
                  evacActive = true;
                  evacIncidentId = bId;
                  evacIncidentType = incType;
                  evacAssemblyId = asmId;
                  evacBlockRadius = rad;
                  evacRoutes = computed;
                  evacFocusCount++;
                });
                Navigator.of(c).pop();
                if (page != 0) go(0);
                message(
                  '已启动「${safeStr(targetB['name'])}」$incType三维疏散推演（${computed.length} 条避险通道）',
                );
              }

              return GlassDialog(
                maxWidth: 640,
                title: '应急疏散与封控沙盘推演',
                content: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: GlassSelectField(
                            title: '事发建筑',
                            value: pickedBuilding,
                            choices: bChoices,
                            expanded: true,
                            showLabelCaption: true,
                            onChanged: (v) =>
                                setModalState(() => pickedBuilding = v),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: GlassSelectField(
                            title: '应急场景类型',
                            value: pickedType,
                            choices: const {
                              '火情演练': '火情演练',
                              '道路封控': '道路封控',
                              '地震应急': '地震应急',
                              '综合演练': '综合演练',
                            },
                            expanded: true,
                            showLabelCaption: true,
                            onChanged: (v) =>
                                setModalState(() => pickedType = v),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    GlassSelectField(
                      title: '安全应急集结点',
                      value: pickedAssembly,
                      choices: assemblyChoices,
                      expanded: true,
                      showLabelCaption: true,
                      onChanged: (v) =>
                          setModalState(() => pickedAssembly = v),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        label(
                          '警戒封控半径：${radius.round()} 米',
                          size: 13.5,
                          weight: FontWeight.w600,
                          tabularFigures: true,
                        ),
                        Expanded(
                          child: Slider(
                            min: 20,
                            max: 180,
                            divisions: 16,
                            value: radius,
                            onChanged: (v) => setModalState(() => radius = v),
                          ),
                        ),
                      ],
                    ),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: pal.cardFill,
                        borderRadius: BorderRadius.circular(HigTokens.rControl),
                        border: Border.all(color: pal.glassBorder),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          label(
                            '今日受影响教学评估 · ${safeStr(incB['name'])}',
                            size: 13.5,
                            weight: FontWeight.w700,
                          ),
                          const SizedBox(height: 4),
                          label(
                            '涉及教室 ${bRooms.length} 间 · 今日活跃课程 ${affectedCourses.length} 门 · 估算需疏散约 $estStudents 人 · 已生成 ${routes.length} 条避险通道${primaryDist > 0 ? '（主通道约 $primaryDist 米）' : ''}',
                            size: 13,
                            color: pal.muted,
                            tabularFigures: true,
                          ),
                          if (affectedCourses.isNotEmpty) ...[
                            const SizedBox(height: 6),
                            for (final cr in affectedCourses.take(4))
                              Padding(
                                padding: const EdgeInsets.only(top: 2),
                                child: label(
                                  '• ${safeStr(cr['name'])} · ${roomName(safeStr(cr['room']))} · ${className(safeStr(cr['classId']))} · ${clock(safeInt(cr['start']))}-${clock(safeInt(cr['end']))}',
                                  size: 12.5,
                                  color: pal.ink,
                                  tabularFigures: true,
                                ),
                              ),
                            if (affectedCourses.length > 4)
                              label(
                                '… 另有 ${affectedCourses.length - 4} 门课程受影响',
                                size: 12.5,
                                color: pal.muted,
                              ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: nameCtrl,
                            maxLength: 80,
                            decoration: const InputDecoration(
                              labelText: '保存为预案名称（可选）',
                              hintText: '如：主楼秋季消防演练',
                              counterText: '',
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        GlassButton(
                          compact: true,
                          icon: Icons.save_outlined,
                          text: '保存预案',
                          onPressed: () async {
                            final pname = nameCtrl.text.trim().isNotEmpty
                                ? nameCtrl.text.trim()
                                : '${safeStr(incB['name'])} $pickedType预案';
                            if (await submit('evacuation/plan', {
                              'name': pname,
                              'incidentType': pickedType,
                              'buildingId': pickedBuilding,
                              'assemblyPoint': pickedAssembly,
                              'blockRadius': radius.roundToDouble(),
                              'note': noteCtrl.text.trim(),
                            })) {
                              nameCtrl.clear();
                              noteCtrl.clear();
                              message('应急疏散预案已保存');
                              if (c.mounted) setModalState(() {});
                            }
                          },
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: noteCtrl,
                      maxLength: 200,
                      decoration: const InputDecoration(
                        labelText: '演练说明 / 指挥备注（可选）',
                        counterText: '',
                      ),
                    ),
                    if (plans.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      label(
                        '已保存应急预案（${plans.length}）',
                        size: 13.5,
                        weight: FontWeight.w700,
                      ),
                      const SizedBox(height: 6),
                      for (final pl in plans)
                        Container(
                          margin: const EdgeInsets.only(bottom: 6),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: pal.inputFill,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: pal.glassBorder),
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    label(
                                      '${safeStr(pl['name'])}（${safeStr(pl['incidentType'])}）',
                                      size: 13.5,
                                      weight: FontWeight.w600,
                                    ),
                                    label(
                                      '${buildingName(safeStr(pl['buildingId']))} → ${assemblyChoices[safeStr(pl['assemblyPoint'])] ?? safeStr(pl['assemblyPoint'])} · 半径 ${((pl['blockRadius'] as num?) ?? 60).round()}m',
                                      size: 12,
                                      color: pal.muted,
                                    ),
                                  ],
                                ),
                              ),
                              GlassButton(
                                compact: true,
                                text: '推演',
                                onPressed: () => activateDrillOnScene(
                                  bId: safeStr(pl['buildingId']),
                                  incType: safeStr(pl['incidentType'], '火情演练'),
                                  asmId: safeStr(pl['assemblyPoint'], 'track'),
                                  rad: ((pl['blockRadius'] as num?) ?? 60)
                                      .toDouble(),
                                ),
                              ),
                              IconButton(
                                visualDensity: VisualDensity.compact,
                                tooltip: '删除预案',
                                icon: Icon(
                                  Icons.delete_outline_rounded,
                                  size: 18,
                                  color: pal.busyColor,
                                ),
                                onPressed: () async {
                                  if (await submit('evacuation/delete', {
                                    'id': pl['id'],
                                  })) {
                                    if (c.mounted) setModalState(() {});
                                  }
                                },
                              ),
                            ],
                          ),
                        ),
                    ],
                  ],
                ),
                actions: [
                  if (evacActive)
                    GlassButton(
                      text: '清除沙盘推演',
                      onPressed: () {
                        updateView(() {
                          evacActive = false;
                          evacRoutes = const [];
                        });
                        Navigator.of(c).pop();
                        message('已清除三维疏散推演覆盖层');
                      },
                    ),
                  GlassButton(
                    text: '关闭',
                    onPressed: () => Navigator.of(c).pop(),
                  ),
                  GlassButton(
                    primary: true,
                    icon: Icons.play_arrow_rounded,
                    text: '三维沙盘推演',
                    onPressed: () => activateDrillOnScene(
                      bId: pickedBuilding,
                      incType: pickedType,
                      asmId: pickedAssembly,
                      rad: radius,
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      );
    } finally {
      nameCtrl.dispose();
      noteCtrl.dispose();
    }
  }
}
