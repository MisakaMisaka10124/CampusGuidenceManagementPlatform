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
                        String? backendErr;
                        if (admin) {
                          try {
                            await api.send('admin/time/calibrate', {});
                            await refresh();
                          } catch (e) {
                            backendErr = e.toString().replaceFirst(
                              'Exception: ',
                              '',
                            );
                          }
                        }
                        if (backendErr != null) {
                          message('后端校准未成功：$backendErr');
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
  }

  // --- B6: Semester & Academic Calendar Management Modal ---

  Future<void> manageSemesterAndCalendar() async {
    await showGlassModal<void>(
      builder: (modalCtx) => StatefulBuilder(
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
                                updateView(
                                  () => viewingWeek = currentAcademicWeek,
                                );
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
                        ? () => updateView(() => viewingWeek = activeW - 1)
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
                      onChanged: (v) =>
                          updateView(() => viewingWeek = int.parse(v)),
                    ),
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    tooltip: '下一教学周',
                    onPressed: activeW < totalSemesterWeeks
                        ? () => updateView(() => viewingWeek = activeW + 1)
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
                      onPressed: () =>
                          updateView(() => viewingWeek = currentAcademicWeek),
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
            '第 $activeW 周（$parityLabel${isExamW ? ' · 期末考试周' : ''}）· ${day(weekMonday)} 至 ${day(weekSunday)} · 本周生效 ${weekCourses.length} 节课（共关联 ${allMatchedCourses.length} 门）',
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
                                      return st >= band.$3 && st < band.$4;
                                    }).toList();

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
                                                              safeStr(
                                                                c['name'],
                                                              ),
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
                                                                showClass
                                                                    ? className(
                                                                        safeStr(
                                                                          c['classId'],
                                                                        ),
                                                                      )
                                                                    : safeStr(
                                                                        c['teacher'],
                                                                      ),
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

    for (final c in rows('courses')) {
      if (c['room'] != rid || !isCourseActiveOnDate(c, d)) continue;
      final st = safeInt(c['start']);
      if (st >= fromMin && st < earliestBusy) earliestBusy = st;
    }
    for (final b in rows('busy')) {
      if (b['room'] != rid || b['date'] != dStr) continue;
      final st = safeInt(b['start']);
      if (st >= fromMin && st < earliestBusy) earliestBusy = st;
    }
    for (final m in rows('maintenance')) {
      if (m['building'] == bid &&
          (safeStr(m['room']).isEmpty || m['room'] == rid)) {
        return fromMin;
      }
    }
    return earliestBusy;
  }

  Widget buildSmartRoomFinderSliver(double padH) {
    final checkStart = start.clamp(480, 1320);
    final reqEnd = (checkStart + finderDurationMin).clamp(checkStart + 30, 1410);

    final candidates = <(RowData room, int freeUntil, int freeMinutes)>[];
    for (final r in rooms) {
      if (safeStr(r['kind']) == '房间' || safeStr(r['kind']) == '场地') {
        if (finderBuilding.isEmpty && finderMinSeats > 25 && safeStr(r['kind']) == '房间') {
          continue;
        }
      }
      if (finderBuilding.isNotEmpty && r['building'] != finderBuilding) continue;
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

    // Sort by preferred fit: sufficient capacity without huge waste, then longest continuous free window
    candidates.sort((a, b) {
      final capDiffA = safeInt(a.$1['capacity']) - finderMinSeats;
      final capDiffB = safeInt(b.$1['capacity']) - finderMinSeats;
      final byFree = b.$3.compareTo(a.$3);
      if (byFree != 0) return byFree;
      return capDiffA.compareTo(capDiffB);
    });

    // Group by building for the Real-Time Free Classroom Board
    final grouped = <String, List<(RowData, int, int)>>{};
    for (final item in candidates) {
      final bid = safeStr(item.$1['building']);
      grouped.putIfAbsent(bid, () => []).add(item);
    }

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
                        {
                          for (int m = 480; m <= 1290; m += 30) '$m': '从 ${clock(m)} 起',
                        },
                        (s) => updateView(() {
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
                          end = (start + finderDurationMin).clamp(30, 1410);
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
                          '': '全校所有建筑',
                          for (final b in buildings)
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
                        '共匹配到 ${candidates.length} 间「现在可用且能连续用满 $finderDurationMin 分钟」的空间',
                        size: 13.5,
                        color: pal.muted,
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
    final busyRoomsNow = rooms
        .where(
          (r) => const ['上课', '已预约'].contains(status(r, today, nowM, nowM + 1)),
        )
        .length;
    final utilPct = rooms.isEmpty
        ? 0
        : (100 * busyRoomsNow / rooms.length).round();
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

    // Data integrity check (dangling classId or teacherId)
    final classSet = {for (final c in classes) safeStr(c['id']).toLowerCase()};
    final teaSet = {
      for (final t in rows('teachers')) safeStr(t['id']).toLowerCase(),
    };
    final danglingCourses = rows('courses').where((c) {
      return !classSet.contains(safeStr(c['classId']).toLowerCase()) ||
          !teaSet.contains(safeStr(c['teacherId']).toLowerCase());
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
                      title: '实时空间利用率',
                      sub: '使用中 $busyRoomsNow / 共 ${rooms.length} 间空间',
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
                          ? '班级/教师/教室外键 100% 闭环'
                          : '发现悬空课程引用，请核查',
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
                            final sumText = tok.isNotEmpty
                                ? '批量注册完成：成功 ${res['succeeded'] ?? 0} 人，失败 ${res['failed'] ?? 0} 人（请点击「获取一次性初始密码 CSV」保存初始密码，10 分钟内有效）'
                                : '批量注册完成：成功 ${res['succeeded'] ?? 0} 人，失败 ${res['failed'] ?? 0} 人';
                            updateView(() {
                              lastUserImportSummary = sumText;
                              lastUserImportRows = rowsList;
                              lastUserImportExportToken = tok;
                              lastUserImportCsvCache = '';
                            });
                            await refresh();
                            if (!c.mounted) return;
                            setModalState(() {
                              busy = false;
                              reportExported = false;
                              exportToken = tok;
                              summary = sumText;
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

  List<RowData> _parseUsersCsv(String raw) {
    final out = <RowData>[];
    for (final rawLine in raw.split(RegExp(r'\r?\n'))) {
      final line = rawLine.trim();
      if (line.isEmpty || line.startsWith('#')) continue;
      final cols = line.split(',').map((s) => s.trim()).toList();
      if (cols.first == '账号' || cols.first.toLowerCase() == 'name') continue;
      out.add({
        'name': cols.isNotEmpty ? cols[0] : '',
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
      final h = int.tryParse(parts[0]) ?? -1;
      final m = parts.length > 1 ? (int.tryParse(parts[1]) ?? -1) : 0;
      if (h >= 0 && h <= 24 && m >= 0 && m < 60) return h * 60 + m;
    }
    return int.tryParse(clean) ?? -1;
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
                              for (final rawLine in text.split(RegExp(r'\r?\n'))) {
                                final line = rawLine.trim();
                                if (line.isEmpty || line.startsWith('#')) continue;
                                final cols = line
                                    .split(',')
                                    .map((s) => s.trim())
                                    .toList();
                                if (cols.first == '课程名称' ||
                                    cols.first.toLowerCase() == 'name') {
                                  continue;
                                }
                                if (cols.length < 7) {
                                  throw FormatException('列数不足（需至少7列）：$line');
                                }
                                parsedCourses.add({
                                  'id': '',
                                  'name': cols[0],
                                  'room': cols[1],
                                  'day': int.tryParse(cols[2]) ?? 0,
                                  'start': _parseClockOrMinutes(cols[3]),
                                  'end': _parseClockOrMinutes(cols[4]),
                                  'classId': cols[5],
                                  'teacher': cols[6],
                                  'startWeek': cols.length > 7
                                      ? (int.tryParse(cols[7]) ?? 1)
                                      : 1,
                                  'endWeek': cols.length > 8
                                      ? (int.tryParse(cols[8]) ?? 18)
                                      : 18,
                                  'weekParity': cols.length > 9 ? cols[9] : '每周',
                                });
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
                            final sumText =
                                '导入完成：成功 ${res['succeeded'] ?? 0} 条（其中幂等跳过 ${res['skippedDuplicate'] ?? 0} 条），失败 ${res['failed'] ?? 0} 条；已自动向 ${res['distributedClasses'] ?? 0} 个班级（${res['distributedStudents'] ?? 0} 名学生）与 ${res['distributedTeachers'] ?? 0} 名教师分发课表！';
                            updateView(() {
                              lastCourseImportSummary = sumText;
                              lastCourseImportRows = rowsList;
                            });
                            await refresh();
                            if (!c.mounted) return;
                            setModalState(() {
                              busy = false;
                              summary = sumText;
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
                            final repText =
                                '导入完成：成功 ${res['succeeded'] ?? 0} 条，失败 ${res['failed'] ?? 0} 条';
                            updateView(() {
                              lastClassRoomImportSummary = repText;
                              lastClassRoomImportRows = rowsList;
                            });
                            await refresh();
                            if (c.mounted) {
                              setModalState(() {
                                busy = false;
                                report = repText;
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
}
