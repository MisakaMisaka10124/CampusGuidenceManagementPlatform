part of 'main.dart';

/// 弹窗关闭（StatefulBuilder 卸载）后丢弃异步回调里的 setState。
void Function(VoidCallback) guardSetter(BuildContext c, StateSetter set) =>
    (fn) {
      if (c.mounted) set(fn);
    };

class _BookingTemplate {
  final String id;
  final String title;
  final String roomId;
  final int start;
  final int end;
  final String purpose;
  final int attendeeCount;

  const _BookingTemplate({
    this.id = '',
    required this.title,
    required this.roomId,
    required this.start,
    required this.end,
    required this.purpose,
    this.attendeeCount = 1,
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
        final inExam = isExamWeek(curWeek);
        final hh = now.hour.toString().padLeft(2, '0');
        final mm = now.minute.toString().padLeft(2, '0');
        final ss = now.second.toString().padLeft(2, '0');
        final weekStatus = rawWeek < 1
            ? '距开学还有 ${1 - rawWeek} 周'
            : rawWeek > totalSemesterWeeks
            ? '假期中'
            : '第 $curWeek 周 · $parity${inExam ? ' · 考试周' : ''}';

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
                              timeEndpoint: api.endpoint(ApiPaths.time),
                              client: api.client,
                              trigger: 'manual-ui',
                            );
                            clockRevision.value++;
                            String? backendErr;
                            bool refreshOk = true;
                            if (admin) {
                              try {
                                await api.send(ApiPaths.adminTimeCalibrate, {});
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
            title: '学期与节假日',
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
                                    '第一周开学日期',
                                    initial: day(semesterStartMonday),
                                    maxLength: 16,
                                  ),
                                  _Field(
                                    'totalWeeks',
                                    '学期总周数',
                                    initial: '$totalSemesterWeeks',
                                    numeric: true,
                                    minValue: 4,
                                    maxValue: 30,
                                  ),
                                  _Field(
                                    'examStartWeek',
                                    '考试周起始周次',
                                    initial: '$examStartWeek',
                                    numeric: true,
                                    minValue: 1,
                                    maxValue: 31,
                                  ),
                                ],
                              );
                              if (f == null) return;
                              final weeks = int.tryParse(f['totalWeeks'] ?? '');
                              final examW = int.tryParse(f['examStartWeek'] ?? '');
                              final startText = (f['startDate'] ?? '').trim();
                              if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(startText) ||
                                  DateTime.tryParse(startText) == null) {
                                message('开学日期请按 YYYY-MM-DD 填写');
                                return;
                              }
                              if (weeks == null || examW == null || examW > weeks + 1) {
                                message('考试周起始周须在 1 至 ${(weeks ?? 30) + 1} 之间');
                                return;
                              }
                              if (await submit(ApiPaths.adminSemester, {
                                    'name': f['name'],
                                    'startDate': startText,
                                    'totalWeeks': weeks,
                                    'examStartWeek': examW,
                                  })) {
                                updateView(() {
                                  _userPinnedWeek = false;
                                  viewingWeek = currentAcademicWeek;
                                });
                                if (c.mounted) setModalState(() {});
                                message('学期设置已更新');
                              }
                            },
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      label(
                        '第一周周一：${day(semesterStartMonday)} · 共 $totalSemesterWeeks 周 · 第 $examStartWeek 周起为考试周\n'
                        '本周为第 $currentAcademicWeek 周 · ${currentAcademicWeek.isOdd ? '单周' : '双周'}',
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
                        '节假日停课与校历事件',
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
                          const _Field('title', '事件名称', maxLength: 100),
                          _Field('startDate', '开始日期', initial: day(campusToday)),
                          _Field('endDate', '结束日期', initial: day(campusToday)),
                          const _Field(
                            'kind',
                            '事件效力',
                            initial: 'holiday',
                            options: {
                              'holiday': '法定节假日',
                              'exam': '集中考试周标记',
                              'event': '普通校历事件',
                            },
                          ),
                        ]);
                        if (f != null && await submit(ApiPaths.adminCalendar, f)) {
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
                                fontSize: HigTokens.footnote,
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
                                  size: HigTokens.footnote,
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
                                    maxLength: 100,
                                  ),
                                  _Field(
                                    'startDate',
                                    '开始日期',
                                    initial: safeStr(ev['startDate']),
                                    maxLength: 10,
                                  ),
                                  _Field(
                                    'endDate',
                                    '结束日期',
                                    initial: safeStr(ev['endDate']),
                                    maxLength: 10,
                                  ),
                                  _Field(
                                    'kind',
                                    '事件类型',
                                    // 未知类型按校级活动编辑，不能悄悄变成停课假期
                                    initial: const {'holiday', 'exam', 'event'}
                                            .contains(safeStr(ev['kind']))
                                        ? safeStr(ev['kind'])
                                        : 'event',
                                    options: const {
                                      'holiday': '法定节假日',
                                      'exam': '集中考试周',
                                      'event': '校级活动',
                                    },
                                  ),
                                ],
                                action: '保存修改',
                              );
                              if (f != null &&
                                  await submit(ApiPaths.adminCalendar, {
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
                              final sure = await confirmAction(
                                title: '删除校历项',
                                body: '确定删除「${safeStr(ev['title'])}」吗？',
                                confirmText: '删除',
                              );
                              if (!sure) return;
                              if (await submit(ApiPaths.adminCalendarDelete, {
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
    final isExamW = isExamWeek(activeW);

    final weekOptions = {
      for (int w = 1; w <= totalSemesterWeeks; w++)
        '$w':
            '第 $w 周 · ${w.isOdd ? '单周' : '双周'}${w == currentAcademicWeek ? ' · 本周' : ''}${isExamWeek(w) ? ' · 考试周' : ''}',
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
                      text: '回到本周',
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
            '第 $activeW 周 · $parityLabel${isExamW ? ' · 期末考试周' : ''} · ${day(weekMonday)} 至 ${day(weekSunday)} · 本周生效 $activeEffectiveCount 节课${holidaySuspendedCount > 0 ? ' · 另有 $holidaySuspendedCount 节因节假日停课' : ''}',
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
                          size: HigTokens.footnote,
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
                                                              '${safeStr(c['name'])}${safeInt(c['start']) < band.$3 ? ' · 续' : ''}',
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
                                                                    courseTeacherLabel(
                                                                      c,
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
        actionText: '找空教室',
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
                            fontSize: HigTokens.footnote,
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
                  '${showTeacher ? ' · ${courseTeacherLabel(c)}' : ''}',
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
                  '${day(cellDate)} 为「${safeStr(holiday['title'])}」，停课',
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
              '教学周次：第 ${safeInt(c['startWeek'], 1)} 周 至 第 ${safeInt(c['endWeek'], 18)} 周 · ${weekTypeLabel(safeInt(c['weekType']))}',
              tabularFigures: true,
            ),
            const SizedBox(height: 6),
            label('授课教师：${courseTeacherLabel(c)}'),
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
          if (canWriteCourseRow(c) && rm.isNotEmpty) ...[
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
      body: '确定删除《${safeStr(c['name'])}》吗？',
      confirmText: '确认删除',
    );
    if (ok && await submit(ApiPaths.adminCourseDelete, {'id': c['id']})) {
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
    final rawValidStart = ((nowMin + 29) ~/ 30) * 30;
    final todayOver = isTodaySelected && rawValidStart > 1290;
    final minValidStart = rawValidStart.clamp(480, 1290);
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
        if (!isBookableRoom(r)) continue;
        if (bookingRuleBlock(r, date) != null) continue;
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
        if (isBookableRoom(r)) safeStr(r['building']),
    };

    return SliverPadding(
      padding: EdgeInsets.fromLTRB(padH, 0, padH, 24),
      sliver: SliverToBoxAdapter(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            section(
              '找空教室',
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
                        text: '${day(date)} · 第${weekOfDate(date).clamp(1, totalSemesterWeeks)}周',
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
                          '45': '至少 1 节',
                          '90': '连排两节',
                          '120': '连续 2 小时',
                          '180': '连续 3 小时',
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
                        todayOver
                            ? '今天的可用时段已结束，可查看明天'
                            : slotAlreadyPast
                            ? '所选时段已过，请换个日期'
                            : '共匹配到 ${candidates.length} 间教室',
                        size: 13.5,
                        color: slotAlreadyPast ? pal.warnColor : pal.muted,
                      ),
                    ],
                  ),
                  if (!slotAlreadyPast && checkStart != start.clamp(480, 1290)) ...[
                    const SizedBox(height: 8),
                    label(
                      '${clock(start.clamp(480, 1290))} 已过，按 ${clock(checkStart)} 起查询',
                      size: 13,
                      color: pal.muted,
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 16),
            if (candidates.isEmpty)
              Container(
                decoration: panel(context),
                child: todayOver
                    ? GlassEmptyState(
                        icon: Icons.nights_stay_outlined,
                        title: '今天的可用时段已结束',
                        actionText: '查看明天',
                        actionIcon: Icons.arrow_forward_rounded,
                        onAction: () => updateView(() {
                          date = campusToday.add(const Duration(days: 1));
                          _userPickedSlot = true;
                          start = 480;
                          end = (start + finderDurationMin).clamp(30, 1410);
                        }),
                      )
                    : GlassEmptyState(
                  icon: Icons.search_off_rounded,
                  title: '没有符合条件的空教室',
                  actionText: '放宽条件',
                  actionIcon: Icons.refresh_rounded,
                  onAction: () => updateView(() {
                    date = campusToday;
                    _applyCurrentSlot();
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
                              '${buildingName(entry.key)} · 可用 ${entry.value.length} 间',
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
                                ? '空闲至闭馆 22:30 · 可用 $durStr'
                                : '空闲至 ${clock(until)} · 连续可用 $durStr';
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
                                padding: const EdgeInsets.all(3),
                                child: FittedBox(
                                  child: Text(
                                    safeStr(r['name']),
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w700,
                                      color: pal.freeColor,
                                    ),
                                  ),
                                ),
                              ),
                              title: label(
                                '${safeStr(r['name'])} · ${safeStr(r['kind'])}',
                                weight: FontWeight.w700,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              subtitle: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const SizedBox(height: 4),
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
                                        fontSize: HigTokens.footnote,
                                        fontWeight: FontWeight.w700,
                                        color: pal.freeColor,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  label(
                                    '${safeInt(r['floor'])} 层 · ${safeInt(r['capacity'])} 座 · 设备：${safeStr(r['equipment'])}',
                                    size: 13.5,
                                    color: pal.muted,
                                  ),
                                ],
                              ),
                              trailing: GlassButton(
                                compact: true,
                                primary: true,
                                text: '预约',
                                onPressed: () {
                                  updateView(() {
                                    start = checkStart;
                                    end = reqEnd;
                                  });
                                  reserve(r);
                                },
                              ),
                              onTap: () {
                                // 列表上显示与判定的是 checkStart，打开房间时也用同一个时段
                                updateView(() {
                                  start = checkStart;
                                  end = reqEnd;
                                });
                                schedule(r);
                              },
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

  Future<void> _decidePendingAdminAction(RowData item, String decision) async {
    final id = safeStr(item['id']);
    final summary = safeStr(item['summary']);
    final actionKind = safeStr(item['actionKind']);
    final isConfirm = decision == 'confirm';
    final sure = await confirmAction(
      title: isConfirm ? '确认复核通过并立即执行' : '确认撤回/作废该高危申请',
      body: isConfirm
          ? '即将作为第二名系统管理员复核通过并立即执行：\n「$summary」${actionKind == 'backup.restore' ? '\n（执行快照回滚后全员需重新登录）' : ''}'
          : '确定要作废该双人确认单「$summary」吗？',
      confirmText: isConfirm ? '复核通过执行' : '确认作废',
    );
    if (!sure) return;

    if (isConfirm && actionKind == 'backup.restore') {
      try {
        final res = await api.send(ApiPaths.adminPendingAction, {
          'id': id,
          'decision': 'confirm',
        });
        try {
          await api.clearLocalSession();
        } catch (_) {}
        _clearLocalAuthView();
        final synced = await refresh();
        message('${safeStr(res['message'], '双人复核通过：已完成快照回滚')}；请重新登录${synced ? '' : '（公开数据刷新失败）'}');
      } catch (e) {
        message(e.toString().replaceFirst('Exception: ', ''));
      }
      return;
    }

    final res = await submitForResult(ApiPaths.adminPendingAction, {
      'id': id,
      'decision': decision,
    });
    if (res == null) return;
    message(safeStr(res['message'], isConfirm ? '双人复核通过，操作已生效' : '已作废该双人确认单'));
    final tempPwd = safeStr(res['temporaryPassword']);
    if (isConfirm && tempPwd.isNotEmpty) {
      await showOneTimeTemporaryPasswordModal(safeStr(res['name'], safeStr(item['targetId'])), tempPwd);
    }
  }

  Widget _buildPendingAdminActionsBanner() {
    final activePending = pendingAdminActions
        .where((p) => safeStr(p['status']) == 'pending')
        .toList();
    if (activePending.isEmpty) return const SizedBox.shrink();
    final me = safeStr(data?['user']).toLowerCase();
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: section(
        '高危操作双人复核待办（${activePending.length}）',
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final item in activePending)
              Builder(
                builder: (_) {
                  final reqBy = safeStr(item['requestedBy']);
                  final isMine = reqBy.toLowerCase() == me;
                  return Container(
                    margin: const EdgeInsets.only(bottom: 8),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: pal.warnColor.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(HigTokens.rControl),
                      border: Border.all(
                        color: pal.warnColor.withValues(alpha: 0.4),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        label(
                          safeStr(item['summary']),
                          weight: FontWeight.w700,
                        ),
                        const SizedBox(height: 3),
                        label(
                          '发起人：$reqBy · 到期作废：${formatTimestamp(item['expiresAt'])}'
                          '${isMine ? ' · 等待另一名系统管理员复核' : ''}',
                          size: HigTokens.footnote,
                          color: pal.muted,
                          tabularFigures: true,
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          runSpacing: 6,
                          children: [
                            if (!isMine)
                              GlassButton(
                                compact: true,
                                primary: true,
                                icon: Icons.verified_user_outlined,
                                text: '复核确认执行',
                                onPressed: () =>
                                    _decidePendingAdminAction(item, 'confirm'),
                              ),
                            GlassButton(
                              compact: true,
                              text: isMine ? '撤回申请' : '驳回作废',
                              onPressed: () =>
                                  _decidePendingAdminAction(item, 'cancel'),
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
      ),
    );
  }

  /// C1 + C7: 注册身份核验与真实姓名变更待办面板（按院系或全校权限自动隔离展示）。
  Widget _buildLifecycleReviewsBanner() {
    final pendingRegs = registrationReviews
        .where((r) => safeStr(r['status']) == 'pending')
        .toList();
    final pendingNames = profileChangeRequests
        .where((r) => safeStr(r['status']) == 'pending')
        .toList();
    if (pendingRegs.isEmpty && pendingNames.isEmpty) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: section(
        '注册身份核验与改名审核待办（${pendingRegs.length + pendingNames.length}）',
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final r in pendingRegs)
              Container(
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.all(11),
                decoration: BoxDecoration(
                  color: r['isDispute'] == true
                      ? pal.busyColor.withValues(alpha: 0.12)
                      : pal.cardFill,
                  borderRadius: BorderRadius.circular(HigTokens.rControl),
                  border: Border.all(
                    color: r['isDispute'] == true
                        ? pal.busyColor.withValues(alpha: 0.4)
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
                            '[新生注册待核验${r['isDispute'] == true ? ' · 学号占用冲突申诉' : ''}] '
                            '${safeStr(r['realName'])}（账号 ${safeStr(r['accountId'])}）',
                            weight: FontWeight.w700,
                            size: 13.5,
                            color: r['isDispute'] == true ? pal.busyColor : pal.ink,
                          ),
                          const SizedBox(height: 2),
                          label(
                            '申报学号：${safeStr(r['declaredCode'])} · 申报班级：${safeStr(r['declaredClassName'])}'
                            '${safeStr(r['disputedAccountId']).isNotEmpty ? ' · 当前占用账号：${safeStr(r['disputedAccountId'])}' : ''}',
                            size: HigTokens.footnote,
                            color: pal.muted,
                          ),
                        ],
                      ),
                    ),
                    Wrap(
                      spacing: 6,
                      children: [
                        GlassButton(
                          compact: true,
                          primary: true,
                          text: '核准开通',
                          onPressed: () async {
                            if (await submit(ApiPaths.adminUserStatus, {
                              'name': safeStr(r['accountId']),
                              'status': 'active',
                            })) {
                              message('已核准开通账号 ${safeStr(r['accountId'])}');
                            }
                          },
                        ),
                        GlassButton(
                          compact: true,
                          text: '驳回',
                          onPressed: () async {
                            if (await submit(ApiPaths.adminUserStatus, {
                              'name': safeStr(r['accountId']),
                              'status': 'rejected',
                              'reason': '身份核验未通过',
                            })) {
                              message('已驳回注册申请 ${safeStr(r['accountId'])}');
                            }
                          },
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            for (final pr in pendingNames)
              Container(
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.all(11),
                decoration: BoxDecoration(
                  color: pal.cardFill,
                  borderRadius: BorderRadius.circular(HigTokens.rControl),
                  border: Border.all(color: pal.glassBorder),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          label(
                            '[姓名更正申请] ${safeStr(pr['currentRealName'])}（${safeStr(pr['accountId'])}） → 「${safeStr(pr['requestedRealName'])}」',
                            weight: FontWeight.w700,
                            size: 13.5,
                          ),
                          if (safeStr(pr['reason']).isNotEmpty ||
                              safeStr(pr['className']).isNotEmpty)
                            label(
                              '${safeStr(pr['className']).isNotEmpty ? '${safeStr(pr['className'])} · ' : ''}'
                              '${safeStr(pr['reason'], '申请更正真实姓名')}',
                              size: HigTokens.footnote,
                              color: pal.muted,
                            ),
                        ],
                      ),
                    ),
                    Wrap(
                      spacing: 6,
                      children: [
                        GlassButton(
                          compact: true,
                          primary: true,
                          text: '通过',
                          onPressed: () async {
                            if (await submit(ApiPaths.adminUserProfile, {
                              'requestId': pr['id'],
                              'approve': true,
                            })) {
                              message('已审核通过姓名变更申请');
                            }
                          },
                        ),
                        GlassButton(
                          compact: true,
                          text: '驳回',
                          onPressed: () async {
                            if (await submit(ApiPaths.adminUserProfile, {
                              'requestId': pr['id'],
                              'approve': false,
                            })) {
                              message('已驳回姓名变更申请');
                            }
                          },
                        ),
                      ],
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget adminWorkbenchPage() {
    if (!admin) {
      if (!canOpenWorkbench) {
        return section(
          '管理工作台',
          const GlassEmptyState(
            icon: Icons.admin_panel_settings_outlined,
            title: '当前账号没有工作台权限',
          ),
        );
      }
      final isDeptAdmin = currentRole == 'dept_admin';
      final scopeHeader = isDeptAdmin
          ? (myDepartmentIds.isEmpty
              ? '院系工作台 · 待分配院系'
              : '${departmentListLabel(myDepartmentIds)} · 管理工作台')
          : '工作台';
      return section(
        scopeHeader,
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (isDeptAdmin)
              Container(
                margin: const EdgeInsets.only(bottom: 12),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                decoration: BoxDecoration(
                  color: myDepartmentIds.isEmpty
                      ? pal.warnColor.withValues(alpha: 0.14)
                      : pal.cardFill,
                  borderRadius: BorderRadius.circular(HigTokens.rControl),
                  border: Border.all(
                    color: myDepartmentIds.isEmpty
                        ? pal.warnColor.withValues(alpha: 0.4)
                        : pal.glassBorder,
                  ),
                ),
                child: label(
                  myDepartmentIds.isEmpty
                      ? '当前账号状态：待分配院系（只读保护中，请联系系统管理员分配负责院系后再操作）'
                      : '当前管理院系范围：${departmentListLabel(myDepartmentIds)}（所有排课、预约代审、班级、师生与公告均已按本院范围隔离）',
                  size: 13.5,
                  weight: FontWeight.w600,
                  color: myDepartmentIds.isEmpty ? pal.warnColor : pal.ink,
                ),
              ),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                if (canWriteCourses)
                  GlassButton(
                    primary: true,
                    icon: Icons.calendar_month_rounded,
                    text: isDeptAdmin ? '本院课表' : '排课管理',
                    onPressed: () => go(2),
                  ),
                if (canApproveBookings)
                  GlassButton(
                    icon: Icons.pending_actions_rounded,
                    text: isDeptAdmin ? '本院预约审核' : '预约审核',
                    onPressed: () => go(4),
                  ),
                if (canWriteAnnouncements)
                  GlassButton(
                    icon: Icons.campaign_outlined,
                    text: isDeptAdmin ? '发布本院公告' : '发布公告',
                    onPressed: postAnnouncement,
                  ),
                if (hasPermission('class:manage'))
                  GlassButton(
                    icon: Icons.class_outlined,
                    text: isDeptAdmin ? '本院班级与班主任' : '班级管理',
                    onPressed: manageClasses,
                  ),
                if (hasPermission('account:manage') ||
                    hasPermission('permission:grant') ||
                    hasPermission('account:review'))
                  GlassButton(
                    icon: Icons.manage_accounts_rounded,
                    text: isDeptAdmin ? '本院师生管理' : '用户管理',
                    onPressed: manageRoles,
                  ),
                if (hasPermission('account:import') || hasPermission('account:review'))
                  GlassButton(
                    icon: Icons.badge_outlined,
                    text: isDeptAdmin ? '本院学籍白名单' : '学籍白名单',
                    onPressed: openStudentRosterModal,
                  ),
                if (canWriteCourses && isDeptAdmin)
                  GlassButton(
                    icon: Icons.upload_file_rounded,
                    text: '批量导入本院课表',
                    onPressed: openBatchCourseImportModal,
                  ),
                if (hasPermission('account:import'))
                  GlassButton(
                    icon: Icons.group_add_rounded,
                    text: isDeptAdmin ? '批量注册本院师生' : '批量注册账号',
                    onPressed: openBatchUserImportModal,
                  ),
                GlassButton(
                  primary: !canWriteCourses,
                  icon: Icons.auto_awesome_outlined,
                  text: '问答助手',
                  onPressed: openAiAssistantModal,
                ),
                if (teacher)
                  GlassButton(
                    icon: Icons.groups_rounded,
                    text: '我的班级',
                    onPressed: openHeadTeacherClassesModal,
                  ),
                if (hasPermission('analytics:read'))
                  GlassButton(
                    icon: Icons.bar_chart_rounded,
                    text: isDeptAdmin ? '本院统计报表' : '统计报表',
                    onPressed: openAnalyticsModal,
                  ),
                if (hasPermission('audit:read'))
                  GlassButton(
                    icon: Icons.policy_outlined,
                    text: isDeptAdmin ? '本院操作日志' : '操作日志',
                    onPressed: openAuditLogsModal,
                  ),
                if (canWriteCourses || teacher)
                  GlassButton(
                    icon: Icons.fact_check_outlined,
                    text: '排课冲突',
                    onPressed: openConflictAssistantModal,
                  ),
                if (hasPermission('evac:run'))
                  GlassButton(
                    icon: Icons.emergency_share_rounded,
                    text: '应急疏散推演',
                    onPressed: openEvacuationDrillModal,
                  ),
              ],
            ),
            const SizedBox(height: 14),
            _buildLifecycleReviewsBanner(),
          ],
        ),
      );
    }

    final today = campusToday;
    final nowM = (campusNow.hour * 60 + campusNow.minute).clamp(0, 1439);
    final todayActiveCourses = rows('courses')
        .where((c) => isCourseActiveOnDate(c, today))
        .length;
    final teachingRooms = rooms.where(isTeachingRoom).toList();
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
            label(sub, size: HigTokens.footnote, color: pal.muted),
          ],
        ),
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: GlassButton(
            primary: true,
            icon: Icons.calendar_month_rounded,
            text: '全校课表',
            onPressed: () => go(2),
          ),
        ),
        const SizedBox(height: 14),
        ntpStandardClockBanner(showAdminActions: true),
        _buildPendingAdminActionsBanner(),
        _buildLifecycleReviewsBanner(),
        section(
          '运行概况',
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
                      sub: '第 $currentAcademicWeek 周 · ${currentAcademicWeek.isOdd ? '单周' : '双周'} · 全校总计 ${rows('courses').length} 门',
                      onTap: () => go(2),
                    ),
                  ),
                  SizedBox(
                    width: itemW,
                    child: statCard(
                      icon: Icons.pie_chart_outline_rounded,
                      value: '$utilPct%',
                      title: '教室利用率',
                      sub: '使用中 $busyRoomsNow / 共 ${teachingRooms.length} 间教学教室',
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
          '批量管理',
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              GlassButton(
                primary: true,
                icon: Icons.upload_file_rounded,
                text: '批量导入课表',
                onPressed: openBatchCourseImportModal,
              ),
              GlassButton(
                primary: true,
                icon: Icons.group_add_rounded,
                text: '批量注册账号',
                onPressed: openBatchUserImportModal,
              ),
              GlassButton(
                icon: Icons.domain_add_rounded,
                text: '批量导入班级和教室',
                onPressed: openBatchClassRoomImportModal,
              ),
              GlassButton(
                icon: Icons.event_note_rounded,
                text: '学期与节假日',
                onPressed: manageSemesterAndCalendar,
              ),
              GlassButton(
                icon: Icons.account_tree_outlined,
                text: '院系建制管理',
                onPressed: manageDepartments,
              ),
              GlassButton(
                icon: Icons.class_outlined,
                text: '班级管理',
                onPressed: manageClasses,
              ),
              GlassButton(
                icon: Icons.manage_accounts_rounded,
                text: '用户管理',
                onPressed: manageRoles,
              ),
              GlassButton(
                icon: Icons.emergency_share_rounded,
                text: '应急疏散推演',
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
        const SizedBox(height: 16),
        section(
          '教务与运维',
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              GlassButton(
                primary: true,
                icon: Icons.auto_awesome_outlined,
                text: '问答助手',
                onPressed: openAiAssistantModal,
              ),
              GlassButton(
                icon: Icons.fact_check_outlined,
                text: '排课冲突',
                onPressed: openConflictAssistantModal,
              ),
              GlassButton(
                icon: Icons.bar_chart_rounded,
                text: '统计报表',
                onPressed: openAnalyticsModal,
              ),
              GlassButton(
                icon: Icons.policy_outlined,
                text: '操作日志',
                onPressed: openAuditLogsModal,
              ),
              GlassButton(
                icon: Icons.backup_outlined,
                text: '数据备份',
                onPressed: openBackupManagerModal,
              ),
              GlassButton(
                icon: Icons.archive_outlined,
                text: '学期归档与换期初始化',
                onPressed: openSemesterArchiveModal,
              ),
              GlassButton(
                icon: Icons.vpn_key_outlined,
                text: '接口密钥与单点登录',
                onPressed: openOpenSyncSsoModal,
              ),
              GlassButton(
                icon: Icons.tune_rounded,
                text: '运营规则与大模型',
                onPressed: openOpsConfigModal,
              ),
            ],
          ),
        ),
      ],
    );
  }

  // --- Batch CSV/JSON User Registration Modal ---

  // Same rule as the backend's CsvSafeCell: cells starting with = + - @ tab or CR run as spreadsheet formulas.
  static String _csvCell(String v) {
    final safe = v.isNotEmpty && '=+-@\t\r'.contains(v[0]) ? "'$v" : v;
    return '"${safe.replaceAll('"', '""')}"';
  }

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
      ].map(_csvCell).join(',');
      buf.writeln(fields);
    }
    return buf.toString();
  }

  Future<bool> _fetchAndCopyOneTimePasswordCsv() async {
    if (lastUserImportExportToken.isEmpty) {
      message('一次性初始激活密码仅可在导入当次窗口领取一次；若已关闭或已领取，请通过「用户管理 → 重发激活码/重置密码」单独发放');
      return false;
    }
    final sure = await confirmAction(
      title: '二次确认：导出初始激活密码 CSV',
      body:
          '本次导出操作将记入安全审计台账，且明文密码仅在此刻复制一次（前端不留存缓存，关闭导入弹窗后不可再次查看）。确定立即领取并复制吗？',
      confirmText: '确认导出并复制',
    );
    if (!sure) return false;
    final epoch = _authEpoch;
    final tok = lastUserImportExportToken;
    try {
      final csv = await api.getText(
        ApiPaths.adminImportUsersExport(tok),
      );
      // 等待期间账号已切换/登出：这份初始密码不属于现在的使用者，丢弃且不写剪贴板
      if (epoch != _authEpoch) return false;
      updateView(() {
        lastUserImportExportToken = '';
      });
      return await copyText(csv, '已复制初始激活密码 CSV（一次性令牌已销毁，请立即妥善保存）');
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
      ].map(_csvCell).join(',');
      buf.writeln(fields);
    }
    return buf.toString();
  }

  Future<void> openLastImportReportsModal() async {
    await showGlassModal<void>(
      builder: (ctx) => StatefulBuilder(
        builder: (c, setModalState) => GlassDialog(
        maxWidth: 660,
        title: '上次导入报告',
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
                      GlassButton(
                        compact: true,
                        icon: Icons.copy_all_rounded,
                        text: '复制脱敏报告',
                        onPressed: () async {
                          await copyText(_formatUserImportReportCsv(
                                lastUserImportRows,
                              ), '已复制脱敏批量注册结果到剪贴板');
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
                      fontSize: HigTokens.footnote,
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
                    text: '复制报告',
                    onPressed: () async {
                      await copyText(_formatGenericImportReportCsv(
                            lastCourseImportRows,
                          ), '已复制最近一次课表导入结果到剪贴板');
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
                      fontSize: HigTokens.footnote,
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
                      text: '复制报告',
                      onPressed: () async {
                        await copyText(_formatGenericImportReportCsv(
                              lastClassRoomImportRows,
                            ), '已复制最近一次班级/教室导入结果到剪贴板');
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
                      fontSize: HigTokens.footnote,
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
    bool updateExisting = false;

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
                title: '确认放弃一次性初始密码并关闭？',
                body:
                    '为保护凭证安全，初始激活密码明文在关闭本窗口后将立即销毁且不可再次查看（后续仅可对单账号重发激活码）。确定关闭吗？',
                confirmText: '销毁并关闭',
              );
              if (!ok || !c.mounted) return;
            }
            // C2: 关弹窗立即清掉未消费的导出令牌，杜绝关窗后再从别处反复复制明文
            lastUserImportExportToken = '';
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
              title: '批量注册账号',
              content: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  label(
                    '每行一个账号，字段用英文逗号分隔，只能导入学生和教师',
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
                                title: '导入用户文件',
                              ),
                      ),
                      GlassButton(
                        compact: true,
                        icon: Icons.copy_outlined,
                        text: '复制模板',
                        onPressed: busy
                            ? null
                            : () async {
                                await copyText(templateCsv, '已复制模板');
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
                                    exportToken = '';
                                    reportExported = true;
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
                      labelText: '粘贴用户清单',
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
                                  if (!reportExported && exportToken.isNotEmpty)
                                    GlassButton(
                                      compact: true,
                                      primary: true,
                                      icon: Icons.key_rounded,
                                      text: '导出一次性初始密码 CSV',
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
                                        await copyText(_formatUserImportReportCsv(
                                              reportRows,
                                            ), '导入报告已复制到剪贴板');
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
                                  fontSize: HigTokens.footnote,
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
                  CheckboxListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    value: updateExisting,
                    onChanged: busy
                        ? null
                        : (v) => setModalState(() => updateExisting = v ?? false),
                    title: label('允许更新已存在学生/教师资料（沿用原密码，不破坏激活凭证）', size: 13),
                  ),
                ],
              ),
              actions: [
                GlassButton(
                  text: '关闭',
                  onPressed: busy ? null : requestClose,
                ),
                GlassButton(
                  icon: Icons.preview_rounded,
                  text: '预览差异',
                  onPressed: busy
                      ? null
                      : () async {
                          final List<RowData> users;
                          try {
                            users = _parseUsersCsv(ctrl.text);
                          } on FormatException catch (e) {
                            setModalState(() => summary = 'CSV 格式错误：${e.message}');
                            return;
                          }
                          if (users.isEmpty) {
                            message('请先粘贴或输入有效的 CSV 用户数据');
                            return;
                          }
                          setModalState(() => busy = true);
                          try {
                            final res = await api.send(ApiPaths.adminImportUsers, {
                              'users': users,
                              'previewOnly': true,
                              'updateExisting': updateExisting,
                            });
                            final rowsList = _mapRows(res['results']);
                            if (!c.mounted) return;
                            setModalState(() {
                              busy = false;
                              summary =
                                  '【差异预览 · 未写库】预计新建 ${res['willCreate'] ?? 0} 人 · 更新 ${res['willUpdate'] ?? 0} 人 · 跳过 ${res['willSkip'] ?? 0} 人 · 失败 ${res['failed'] ?? 0} 人';
                              reportRows = rowsList;
                            });
                          } catch (e) {
                            if (c.mounted) {
                              setModalState(() {
                                busy = false;
                                summary = e.toString().replaceFirst('Exception: ', '');
                              });
                            }
                          }
                        },
                ),
                GlassButton(
                  primary: true,
                  icon: Icons.cloud_upload_outlined,
                  text: busy ? '正在导入…' : '执行批量注册',
                  onPressed: busy
                      ? null
                      : () async {
                          final List<RowData> users;
                          try {
                            users = _parseUsersCsv(ctrl.text);
                          } on FormatException catch (e) {
                            setModalState(() => summary = 'CSV 格式错误：${e.message}');
                            return;
                          }
                          if (users.isEmpty) {
                            message('请先粘贴或输入有效的 CSV 用户数据');
                            return;
                          }
                          // 上一批的一次性密码凭证要等这一批成功后才替换，失败时仍可找回
                          List<RowData> parseRows(dynamic raw) => raw is List
                              ? [
                                  for (final e in raw.whereType<Map>())
                                    Map<String, dynamic>.from(e),
                                ]
                              : const [];
                          if (lastUserImportExportToken.isNotEmpty) {
                            final go = await confirmAction(
                              title: '上一批初始密码尚未导出',
                              body: '这一批导入成功后，上一批的一次性激活密码将立即销毁。确定继续吗？',
                              confirmText: '继续导入',
                            );
                            if (!go || !c.mounted) return;
                          }
                          setModalState(() => busy = true);
                          final epoch = _authEpoch;
                          try {
                            final res = await api.send(ApiPaths.adminImportUsers, {
                              'users': users,
                              'updateExisting': updateExisting,
                            });
                            final rowsList = parseRows(res['results']);
                            final tok = safeStr(res['exportToken']);
                            final synced = await refresh();
                            if (epoch != _authEpoch) {
                              // 导入期间账号已切换：结果与一次性凭证不再展示给新的使用者
                              if (c.mounted) setModalState(() => busy = false);
                              return;
                            }
                            final sumText = (tok.isNotEmpty
                                    ? '批量注册完成：成功 ${res['succeeded'] ?? 0} 人，失败 ${res['failed'] ?? 0} 人（请点击「获取初始密码」保存初始密码，10 分钟内有效）'
                                    : '批量注册完成：成功 ${res['succeeded'] ?? 0} 人，失败 ${res['failed'] ?? 0} 人') +
                                (synced ? '' : '（提示：刷新最新数据失败，请手动刷新）');
                            updateView(() {
                              lastUserImportSummary = sumText;
                              lastUserImportRows = rowsList;
                              lastUserImportExportToken = tok;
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
                            final rowsList = parseRows(e.data['results']);
                            final errSum = rowsList.isNotEmpty
                                ? '${e.message}（成功 ${e.data['succeeded'] ?? 0} 人，失败 ${e.data['failed'] ?? rowsList.length} 人）'
                                : e.message;
                            // 这一批没有建出账号，上一批的报告与凭证保持不动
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
    disposeAfterModal([ctrl]);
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
          _Field('path', '请输入本地文件绝对路径', maxLength: 400),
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
  /// [lineNumbers] receives the physical (1-based) line each returned row starts on, so error
  /// reports match what the user sees in the file even with comments, a header or blank lines.
  List<List<String>> _parseCsvRows(String raw, [List<int>? lineNumbers]) {
    final rowsOut = <List<String>>[];
    int line = 1;
    int rowStartLine = 1;
    final row = <String>[];
    final field = StringBuffer();
    bool inQuotes = false;
    bool atFieldStart = true;
    bool quoted = false;
    if (raw.startsWith('\uFEFF')) raw = raw.substring(1);

    void pushField() {
      // 引号内的内容原样保留（如密码首尾空格），未加引号的字段才去掉首尾空白
      row.add(quoted ? field.toString() : field.toString().trim());
      field.clear();
      atFieldStart = true;
      quoted = false;
    }

    void pushRow() {
      if (row.isEmpty) return;
      final allEmpty = row.every((c) => c.isEmpty);
      if (!allEmpty && !row.first.startsWith('#')) {
        rowsOut.add(List<String>.from(row));
        lineNumbers?.add(rowStartLine);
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
          if (ch == '\n') line++;
          field.write(ch);
        }
      } else {
        if (ch == '"' && atFieldStart) {
          inQuotes = true;
          quoted = true;
          atFieldStart = false;
        } else if (ch == ',') {
          pushField();
        } else if (ch == '\r' || ch == '\n') {
          if (ch == '\r' && i + 1 < raw.length && raw[i + 1] == '\n') i++;
          pushField();
          pushRow();
          line++;
          rowStartLine = line;
        } else if (quoted) {
          if (ch == ' ' || ch == '\t') continue;
          throw FormatException('第 $line 行的引号字段闭合后还有多余字符');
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
    final lines = <int>[];
    final parsed = _parseCsvRows(raw, lines);
    for (int i = 0; i < parsed.length; i++) {
      final cols = parsed[i];
      if (cols.isEmpty) continue;
      if (cols.first == '账号' || cols.first.toLowerCase() == 'name') continue;
      if (cols.length > 7) {
        throw FormatException(
          '第 ${lines[i]} 行有 ${cols.length} 列，最多 7 列；密码或姓名里有英文逗号时请用双引号括起来',
        );
      }
      out.add({
        'row': lines[i],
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

  static List<RowData> _mapRows(Object? raw) => [
    if (raw is List)
      for (final e in raw)
        if (e is Map) Map<String, dynamic>.from(e),
  ];

  Future<void> openBatchCourseImportModal() async {
    const templateCourseCsv =
        '# 课程名称,教室编号(如 main101),星期(1-7),开始时间,结束时间,班级(编号或班级名称),任课教师(账号或姓名),起始周,结束周,单双周(每周/单周/双周)\n'
        '编译原理,main101,6,08:00,09:30,计算机2301班,王老师,1,16,单周\n'
        '人工智能导论,main101,6,08:00,09:30,计算机2302班,李老师,2,16,双周\n'
        '数字孪生实践,west401,6,14:00,15:30,软件2301班,teacher03,1,18,每周';

    final semStartCtrl = TextEditingController(text: day(semesterStartMonday));
    // Default EMPTY to prevent accidental submission of fake sample courses (F-7)
    final ctrl = TextEditingController();
    List<RowData> reportRows = const [];
    String summary = '';
    bool busy = false;
    bool fullSyncCourses = false;
    bool atomicImport = false;

    try {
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
              title: '批量导入课表',
              content: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: semStartCtrl,
                    enabled: !busy,
                    decoration: const InputDecoration(
                      labelText: '本学期第一周开学日期',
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
                                title: '导入课表文件',
                              ),
                      ),
                      GlassButton(
                        compact: true,
                        icon: Icons.copy_outlined,
                        text: '复制模板',
                        onPressed: busy
                            ? null
                            : () async {
                                await copyText(templateCourseCsv, '已复制模板');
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
                      labelText: '粘贴课表内容',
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
                                    await copyText(_formatGenericImportReportCsv(
                                          reportRows,
                                        ), '已复制逐行导入报告到剪贴板');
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
                                  fontSize: HigTokens.footnote,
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
                  const SizedBox(height: 6),
                  CheckboxListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    value: fullSyncCourses,
                    onChanged: busy
                        ? null
                        : (v) => setModalState(() => fullSyncCourses = v ?? false),
                    title: label('全表同步模式：清理本次覆盖班级中缺失的幽灵课程', size: 13),
                  ),
                  CheckboxListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    value: atomicImport,
                    onChanged: busy
                        ? null
                        : (v) => setModalState(() => atomicImport = v ?? false),
                    title: label('整批原子校验：若任一行校验失败则中止且不发通知', size: 13),
                  ),
                ],
              ),
              actions: [
                GlassButton(text: '关闭', onPressed: busy ? null : requestClose),
                GlassButton(
                  icon: Icons.preview_rounded,
                  text: '差异预览',
                  onPressed: busy
                      ? null
                      : () async {
                          final raw = ctrl.text.trim();
                          if (raw.isEmpty) {
                            message('请先粘贴 CSV 或 JSON 课表内容');
                            return;
                          }
                          Map<String, dynamic> payload;
                          try {
                            if (raw.startsWith('{') || raw.startsWith('[')) {
                              final decoded = jsonDecode(raw);
                              if (decoded is List) {
                                payload = {'courses': decoded};
                              } else if (decoded is Map) {
                                payload = Map<String, dynamic>.from(decoded);
                              } else {
                                throw const FormatException('JSON 需为课程数组或包含 courses 的对象');
                              }
                            } else {
                              final lines = raw
                                  .split(RegExp(r'\r?\n'))
                                  .map((l) => l.trim())
                                  .toList();
                              final parsedCourses = <Map<String, dynamic>>[];
                              for (int i = 0; i < lines.length; i++) {
                                final line = lines[i];
                                if (line.isEmpty ||
                                    line.startsWith('#') ||
                                    line.startsWith('课程名')) {
                                  continue;
                                }
                                final rowIdx = i + 1;
                                final cols = line
                                    .split(RegExp(r'[,，\t]'))
                                    .map((e) => e.trim())
                                    .toList();
                                if (cols.length < 7) {
                                  throw FormatException('第 $rowIdx 行列数不足 7 列');
                                }
                                final dVal = int.tryParse(cols[2]) ?? -1;
                                final stVal = _parseClockOrMinutes(cols[3]);
                                final enVal = _parseClockOrMinutes(cols[4]);
                                final swVal = cols.length > 7 && cols[7].isNotEmpty
                                    ? (int.tryParse(cols[7]) ?? -1)
                                    : 1;
                                final ewVal = cols.length > 8 && cols[8].isNotEmpty
                                    ? (int.tryParse(cols[8]) ?? -1)
                                    : totalSemesterWeeks;
                                parsedCourses.add({
                                  'row': rowIdx,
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
                              payload = {'courses': parsedCourses};
                            }
                            payload['previewOnly'] = true;
                            payload['fullSyncCourses'] = fullSyncCourses;
                          } catch (e) {
                            setModalState(() => summary = '格式解析错误：$e');
                            return;
                          }
                          setModalState(() => busy = true);
                          try {
                            final res = await api.send(ApiPaths.adminImport, payload);
                            final rowsList = _mapRows(res['results']);
                            final ghosts = _mapRows(res['ghostCoursesToDelete']);
                            if (!c.mounted) return;
                            setModalState(() {
                              busy = false;
                              summary =
                                  '【差异预览 · 未写库】预计变更 ${res['actualMutations'] ?? 0} 条 · 跳过 ${res['skippedDuplicate'] ?? 0} 条 · 失败 ${res['failed'] ?? 0} 条${ghosts.isNotEmpty ? ' · 预计清理幽灵课 ${ghosts.length} 门' : ''}';
                              reportRows = [
                                ...rowsList,
                                for (final g in ghosts)
                                  {
                                    'row': 0,
                                    'key': safeStr(g['id']),
                                    'ok': true,
                                    'message':
                                        '全表同步将删除幽灵课《${safeStr(g['name'])}》（${safeStr(g['className'])} · ${safeStr(g['room'])}）',
                                  },
                              ];
                            });
                          } catch (e) {
                            if (c.mounted) {
                              setModalState(() {
                                busy = false;
                                summary = e.toString().replaceFirst('Exception: ', '');
                              });
                            }
                          }
                        },
                ),
                GlassButton(
                  primary: true,
                  icon: Icons.send_rounded,
                  text: busy ? '校验并分发中…' : '导入并自动分发课表',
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
                            if (text.startsWith('{') || text.startsWith('[')) {
                              final decoded = jsonDecode(text);
                              if (decoded is List) {
                                payload = {'courses': decoded};
                              } else if (decoded is Map) {
                                payload = Map<String, dynamic>.from(decoded);
                              } else {
                                throw const FormatException('JSON 需为课程数组或包含 courses 的对象');
                              }
                            } else {
                              final parsedCourses = <RowData>[];
                              final csvLines = <int>[];
                              final csvRows = _parseCsvRows(text, csvLines);
                              for (int ci = 0; ci < csvRows.length; ci++) {
                                final cols = csvRows[ci];
                                if (cols.isEmpty) continue;
                                if (cols.first == '课程名称' ||
                                    cols.first.toLowerCase() == 'name') {
                                  continue;
                                }
                                final rowIdx = csvLines[ci];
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
                                  'row': rowIdx,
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
                            if (semDate.isNotEmpty &&
                                (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(semDate) ||
                                    DateTime.tryParse(semDate) == null)) {
                              throw const FormatException('开学日期请按 YYYY-MM-DD 填写');
                            }
                            if (semDate.isNotEmpty && semDate != day(semesterStartMonday)) {
                              payload['semesterStartDate'] = semDate;
                            } else if (payload.containsKey('semesterStartDate') &&
                                safeStr(payload['semesterStartDate']) != day(semesterStartMonday)) {
                              final ok = await confirmAction(
                                title: '修改开学日期',
                                body: '导入内容会把开学日期改为 ${safeStr(payload['semesterStartDate'])}，确定继续吗？',
                                confirmText: '继续导入',
                              );
                              if (!ok || !c.mounted) return;
                            }
                          } catch (e) {
                            setModalState(() => summary = '格式解析错误：$e');
                            return;
                          }

                          payload['fullSyncCourses'] = fullSyncCourses;
                          payload['atomic'] = atomicImport;
                          setModalState(() => busy = true);
                          final epoch = _authEpoch;
                          try {
                            final res = await api.send(ApiPaths.adminImport, payload);
                            if (epoch != _authEpoch) {
                              if (c.mounted) Navigator.pop(c);
                              return;
                            }
                            final rowsList = _mapRows(res['results']);
                            final synced = await refresh();
                            final ghostDel = safeInt(res['deletedGhostCourses']);
                            final sumText =
                                '导入完成：成功 ${res['succeeded'] ?? 0} 条（幂等跳过 ${res['skippedDuplicate'] ?? 0} 条${ghostDel > 0 ? '，清理幽灵课 $ghostDel 门' : ''}），失败 ${res['failed'] ?? 0} 条；已向 ${res['distributedClasses'] ?? 0} 个班级（${res['distributedStudents'] ?? 0} 名学生）与 ${res['distributedTeachers'] ?? 0} 名教师发送站内通知${synced ? '' : '（提示：刷新界面失败，请手动刷新）'}';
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
                            if (epoch != _authEpoch) {
                              if (c.mounted) Navigator.pop(c);
                              return;
                            }
                            final rowsList = _mapRows(e.data['results']);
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
    } finally {
      disposeAfterModal([semStartCtrl, ctrl]);
    }
  }

  Future<void> openBatchClassRoomImportModal() async {
    const sampleJson = '''{
  "classes": [
    { "id": "cs2501", "name": "计算机2501班", "grade": "2025", "departmentCode": "CS", "headTeacherId": "teacher01" }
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
              title: '批量导入班级和教室',
              content: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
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
                                title: '导入班级和教室文件',
                              ),
                      ),
                      GlassButton(
                        compact: true,
                        icon: Icons.copy_outlined,
                        text: '复制模板',
                        onPressed: busy
                            ? null
                            : () async {
                                await copyText(sampleJson, '已复制模板');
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
                      labelText: '粘贴导入内容',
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
                              await copyText(_formatGenericImportReportCsv(
                                    reportRows,
                                  ), '已复制导入报告到剪贴板');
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
                            fontSize: HigTokens.footnote,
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
                  text: busy ? '导入中…' : '执行导入',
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
                            final decoded = jsonDecode(rawText);
                            if (decoded is! Map ||
                                (decoded['classes'] == null && decoded['rooms'] == null)) {
                              setModalState(() => report = '内容需为包含 classes 或 rooms 的 JSON 对象');
                              return;
                            }
                            body = Map<String, dynamic>.from(decoded);
                          } catch (e) {
                            setModalState(() => report = 'JSON 格式无效：$e');
                            return;
                          }
                          setModalState(() => busy = true);
                          final epoch = _authEpoch;
                          try {
                            final res = await api.send(ApiPaths.adminImport, body);
                            if (epoch != _authEpoch) {
                              if (c.mounted) Navigator.pop(c);
                              return;
                            }
                            final rowsList = _mapRows(res['results']);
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
                            if (epoch != _authEpoch) {
                              if (c.mounted) Navigator.pop(c);
                              return;
                            }
                            final rowsList = _mapRows(e.data['results']);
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
    disposeAfterModal([ctrl]);
  }

  // --- C6: Emergency Evacuation Drill & Pre-Plan Management Modal ---

  static double _planRadius(RowData pl) =>
      (num.tryParse('${pl['blockRadius'] ?? ''}') ?? 60).toDouble().clamp(20.0, 180.0);

  Future<void> openEvacuationDrillModal() async {
    if (!hasPermission('evac:run')) return;
    final epoch = _authEpoch;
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
    var savingPlan = false;

    final assemblyChoices = {
      for (final p in CampusNavigator.safeAssemblyPoints)
        p['id'] as String: p['name'] as String,
    };

    try {
      await showFloatingPanel(
        'evac',
        (c) => ValueListenableBuilder<int>(
          valueListenable: dataRevision,
          builder: (c, _, __) => StatefulBuilder(
            builder: (c, setModalState) {
              final bChoices = {
                for (final b in buildings) safeStr(b['id']): safeStr(b['name']),
              };
              if (!bChoices.containsKey(pickedBuilding) && bChoices.isNotEmpty) {
                pickedBuilding = bChoices.keys.first;
              }
              final incB = _buildingById[pickedBuilding] ?? const <String, dynamic>{};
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
              // 同一教室一天多节课是同一批座位，按教室取峰值（班级人数不超过教室容量）再求和
              final sizes = data?['classSizes'] is Map
                  ? Map<String, dynamic>.from(data!['classSizes'] as Map)
                  : const <String, dynamic>{};
              final peakByRoom = <String, int>{};
              for (final x in affectedCourses) {
                final roomId = safeStr(x['room']);
                final cap = safeInt(_roomById[roomId]?['capacity'], 45);
                final clsSize = safeInt(sizes[safeStr(x['classId'])], cap);
                final n = math.min(cap, clsSize > 0 ? clsSize : cap);
                peakByRoom[roomId] = math.max(peakByRoom[roomId] ?? 0, n);
              }
              final estStudents =
                  peakByRoom.values.fold<int>(0, (acc, n) => acc + n);
              final routes = incB.isEmpty
                  ? const <List<List<double>>>[]
                  : CampusNavigator.buildEvacuationRoutes(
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
                // 弹窗打开期间换了账号或被收回权限，不能再挂上覆盖层
                if (epoch != _authEpoch || !hasPermission('evac:run')) {
                  closeFloating(c);
                  return;
                }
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
                closeFloating(c);
                if (page != 0) go(0);
                message(
                  '已启动「${safeStr(targetB['name'])}」$incType三维疏散推演（${computed.length} 条避险通道）',
                );
              }

              return GlassDialog(
                maxWidth: 640,
                title: '应急疏散推演',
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
                          Builder(
                            builder: (_) {
                              final bRoomIds = {
                                for (final r in bRooms) safeStr(r['id']),
                              };
                              final todayStr = day(campusToday);
                              int bookedAttendees = 0;
                              for (final bk in rows('bookings')) {
                                if (safeStr(bk['status']) == '已通过' &&
                                    safeStr(bk['date']) == todayStr &&
                                    bRoomIds.contains(safeStr(bk['room']))) {
                                  bookedAttendees += safeInt(
                                    bk['attendeeCount'],
                                    1,
                                  );
                                }
                              }
                              final totalEst = estStudents + bookedAttendees;
                              // C24: 集结点额定容量与负载评估（如实说明为非传感器理论估算）
                              final asmCap = pickedAssembly
                                      .toLowerCase()
                                      .contains('track')
                                  ? 1500
                                  : 800;
                              final loadPct = asmCap > 0
                                  ? (totalEst * 100 / asmCap).round()
                                  : 0;
                              final crowdWarn = loadPct >= 85;
                              return Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  label(
                                    '涉及教室 ${bRooms.length} 间 · 今日活跃课程 ${affectedCourses.length} 门 · 理论估算需疏散约 $totalEst 人（排课 $estStudents + 预约 $bookedAttendees，非实时传感器）',
                                    size: 13,
                                    color: pal.muted,
                                    tabularFigures: true,
                                  ),
                                  const SizedBox(height: 3),
                                  label(
                                    '已生成 ${routes.length} 条避险通道${primaryDist > 0 ? '（主通道约 $primaryDist 米）' : ''} · 集结点额定容量约 $asmCap 人（预计负载 $loadPct%${crowdWarn ? '，建议启用备用分流集结点！' : ''}）',
                                    size: HigTokens.footnote,
                                    color: crowdWarn ? pal.busyColor : pal.ink,
                                    weight: crowdWarn
                                        ? FontWeight.w700
                                        : FontWeight.w500,
                                    tabularFigures: true,
                                  ),
                                ],
                              );
                            },
                          ),
                          if (affectedCourses.isNotEmpty) ...[
                            const SizedBox(height: 6),
                            for (final cr in affectedCourses.take(4))
                              Padding(
                                padding: const EdgeInsets.only(top: 2),
                                child: label(
                                  '• ${safeStr(cr['name'])} · ${roomName(safeStr(cr['room']))} · ${className(safeStr(cr['classId']))} · ${clock(safeInt(cr['start']))}-${clock(safeInt(cr['end']))}',
                                  size: HigTokens.footnote,
                                  color: pal.ink,
                                  tabularFigures: true,
                                ),
                              ),
                            if (affectedCourses.length > 4)
                              label(
                                '… 另有 ${affectedCourses.length - 4} 门课程受影响',
                                size: HigTokens.footnote,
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
                              labelText: '保存为预案名称',
                              hintText: '如：主楼秋季消防演练',
                              counterText: '',
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        GlassButton(
                          compact: true,
                          icon: Icons.save_outlined,
                          text: savingPlan ? '保存中…' : '保存预案',
                          // 提交期间改了名称也不能再发一份：submit 的去重只认完全相同的请求体
                          onPressed: savingPlan
                              ? null
                              : () async {
                                  final pname = nameCtrl.text.trim().isNotEmpty
                                      ? nameCtrl.text.trim()
                                      : '${safeStr(incB['name'])} $pickedType预案';
                                  setModalState(() => savingPlan = true);
                                  try {
                                    if (await submit(ApiPaths.evacuationPlan, {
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
                                    }
                                  } finally {
                                    savingPlan = false;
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
                        labelText: '演练说明 / 指挥备注',
                        counterText: '',
                      ),
                    ),
                    if (plans.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      label(
                        '已保存应急预案',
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
                                      '${buildingName(safeStr(pl['buildingId']))} → ${assemblyChoices[safeStr(pl['assemblyPoint'])] ?? safeStr(pl['assemblyPoint'])} · 半径 ${_planRadius(pl).round()}m',
                                      size: HigTokens.footnote,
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
                                  rad: _planRadius(pl),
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
                                  final sure = await confirmAction(
                                    title: '删除疏散预案',
                                    body: '确定删除预案「${safeStr(pl['name'])}」吗？',
                                    confirmText: '删除',
                                  );
                                  if (!sure) return;
                                  if (await submit(ApiPaths.evacuationDelete, {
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
                        closeFloating(c);
                        message('已清除三维疏散推演覆盖层');
                      },
                    ),
                  GlassButton(
                    text: '关闭',
                    onPressed: () => closeFloating(c),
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

  // ===========================================================================
  // Stage 4: Read-Only AI Assistant (D4/D5/D6, T-AI1~5) & D1 Conflict Assistant
  // ===========================================================================

  Future<void> openAiAssistantModal() async {
    final qCtrl = TextEditingController();
    final minSeatsCtrl = TextEditingController(text: '30');
    String tab = 'qa';
    bool qaBusy = false, recBusy = false;
    bool localOnly = false;
    String qaError = '';
    RowData? qaResult;
    final opsCfg = data?['opsConfig'];
    final llmOutboundEnabled =
        opsCfg is Map && opsCfg['llmOutboundEnabled'] == true;
    final llmOutboundHost = opsCfg is Map
        ? safeStr(opsCfg['llmOutboundHost'])
        : '';

    String recFromBld = '';
    bool recProj = true;
    bool recBoard = false;
    List<RowData> recItems = const [];
    String recNote = '';

    RowData? insightsData;
    bool loadingInsights = false;
    String insightsErr = '';
    final canViewInsights = admin ||
        teacher ||
        hasPermission('analytics:read');
    // 弹窗关闭后不再 setState；每类请求只采纳最后一次发出的响应
    bool closed = false;
    int qaSeq = 0, recSeq = 0;

    Future<void> runQa(String question, void Function(VoidCallback) setM) async {
      final q = question.trim();
      if (q.isEmpty || qaBusy || closed) return;
      final mySeq = ++qaSeq;
      setM(() {
        qaBusy = true;
        qaError = '';
      });
      try {
        final res = await api.send(ApiPaths.aiQuery, {
          'question': q,
          'localOnly': localOnly,
        });
        if (closed || mySeq != qaSeq) return;
        setM(() {
          qaResult = res;
          qaBusy = false;
        });
      } catch (e) {
        if (closed || mySeq != qaSeq) return;
        setM(() {
          qaError = e.toString().replaceFirst('Exception: ', '');
          qaBusy = false;
        });
      }
    }

    Future<void> runRecommend(void Function(VoidCallback) setM) async {
      if (recBusy || closed) return;
      final seatsText = minSeatsCtrl.text.trim();
      final seats = seatsText.isEmpty ? 0 : int.tryParse(seatsText);
      if (seats == null || seats < 0 || seats > 1000) {
        setM(() {
          recItems = const [];
          recNote = '最少座位数请填 0 到 1000 的整数';
        });
        return;
      }
      final mySeq = ++recSeq;
      setM(() {
        recBusy = true;
        recNote = '';
      });
      try {
        final res = await api.send(ApiPaths.aiRecommendRooms, {
          'date': day(date),
          'start': start,
          'end': end,
          'minSeats': seats,
          'needProjector': recProj,
          'needBoard': recBoard,
          'fromBuildingId': recFromBld,
          'limit': 8,
          'includeWaitlist': true,
        });
        final list = _mapRows(res['items']);
        if (closed || mySeq != recSeq) return;
        setM(() {
          recItems = list;
          recNote = safeStr(res['notice']);
          recBusy = false;
        });
      } catch (e) {
        if (closed || mySeq != recSeq) return;
        setM(() {
          recNote = e.toString().replaceFirst('Exception: ', '');
          recBusy = false;
        });
      }
    }

    Future<void> loadInsights(void Function(VoidCallback) setM) async {
      if (!canViewInsights || loadingInsights || closed) return;
      setM(() {
        loadingInsights = true;
        insightsErr = '';
      });
      try {
        final res = await api.getJson(ApiPaths.aiInsights);
        if (closed) return;
        setM(() {
          insightsData = res;
          loadingInsights = false;
        });
      } catch (e) {
        if (closed) return;
        setM(() {
          insightsErr = e.toString().replaceFirst('Exception: ', '');
          loadingInsights = false;
        });
      }
    }

    Widget buildResultCard(RowData it, BuildContext dialogCtx) {
      final bId = safeStr(it['buildingId']);
      final rId = safeStr(it['roomId']);
      final reasons = (it['reasons'] as List? ?? const [])
          .map((e) => e.toString())
          .toList();
      final score = (it['score'] as num?)?.toDouble() ?? 0;
      return Container(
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
            Row(
              children: [
                Expanded(
                  child: label(
                    safeStr(it['title']),
                    size: 13.5,
                    weight: FontWeight.w700,
                  ),
                ),
                if (score > 0 && score <= 100 && safeStr(it['kind']) == 'room')
                  label(
                    '匹配 ${score.round()}分',
                    size: HigTokens.footnote,
                    color: pal.muted,
                    weight: FontWeight.w600,
                  ),
              ],
            ),
            if (safeStr(it['subtitle']).isNotEmpty) ...[
              const SizedBox(height: 3),
              label(safeStr(it['subtitle']), size: HigTokens.footnote, color: pal.muted),
            ],
            if (reasons.isNotEmpty) ...[
              const SizedBox(height: 5),
              label(
                '依据：${reasons.join(' · ')}',
                size: HigTokens.footnote,
                color: pal.ink,
              ),
            ],
            if (bId.isNotEmpty || rId.isNotEmpty) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  if (bId.isNotEmpty)
                    GlassButton(
                      compact: true,
                      icon: Icons.my_location_rounded,
                      text: '三维定位',
                      onPressed: () {
                        closeFloating(dialogCtx);
                        if (page != 0) go(0);
                        choose(bId, locate: true);
                      },
                    ),
                  if (rId.isNotEmpty && _roomById.containsKey(rId))
                    GlassButton(
                      compact: true,
                      primary: true,
                      icon: it['waitlistOnly'] == true
                          ? Icons.hourglass_top_rounded
                          : Icons.meeting_room_outlined,
                      text: it['waitlistOnly'] == true ? '查看 / 加入候补' : '查看教室 / 预约',
                      onPressed: () {
                        final rm = _roomById[rId]!;
                        final qDate = DateTime.tryParse(safeStr(it['queryDate']));
                        final qStart = safeInt(it['queryStart']);
                        final qEnd = safeInt(it['queryEnd']);
                        if (qDate != null && qStart > 0 && qEnd > qStart) {
                          updateView(() {
                            date = qDate;
                            start = qStart;
                            end = qEnd;
                            _userPickedSlot = true;
                          });
                        }
                        closeFloating(dialogCtx);
                        schedule(rm);
                      },
                    ),
                ],
              ),
            ],
          ],
        ),
      );
    }

    try {
      await showFloatingPanel(
        'ai',
        (ctx) => StatefulBuilder(
          builder: (c, setModalState) {
            final bChoices = <String, String>{
              '': '不限出发建筑',
              for (final b in buildings) safeStr(b['id']): safeStr(b['name']),
            };
            final segments = <(String, String, IconData)>[
              ('qa', '问答', Icons.chat_bubble_outline_rounded),
              ('recommend', '空房推荐', Icons.meeting_room_outlined),
              if (canViewInsights) ('insights', '预警与优化', Icons.insights_rounded),
            ];
            return GlassDialog(
              maxWidth: 660,
              title: '问答助手',
              content: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  GlassSegmentedControl<String>(
                    value: tab,
                    segments: segments,
                    onChanged: (v) {
                      setModalState(() => tab = v);
                      if (v == 'recommend' && recItems.isEmpty && !recBusy) {
                        runRecommend(setModalState);
                      } else if (v == 'insights' &&
                          insightsData == null &&
                          !loadingInsights) {
                        loadInsights(setModalState);
                      }
                    },
                  ),
                  const SizedBox(height: 12),
                  if (tab == 'qa') ...[
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: qCtrl,
                            maxLength: 200,
                            onSubmitted: (v) => runQa(v, setModalState),
                            decoration: const InputDecoration(
                              labelText: '用自然语言提问',
                              counterText: '',
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        GlassButton(
                          primary: true,
                          text: qaBusy ? '检索中…' : '提问',
                          onPressed: qaBusy
                              ? null
                              : () => runQa(qCtrl.text, setModalState),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    if (llmOutboundEnabled)
                      Container(
                        margin: const EdgeInsets.only(bottom: 8),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: pal.cardFill,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: pal.glassBorder),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: label(
                                localOnly
                                    ? '已切换为仅本地只读规则引擎（不向外部大模型外发任何数据）'
                                    : '外部大模型已启用（${llmOutboundHost.isNotEmpty ? llmOutboundHost : '已配置端点'}）：提问与脱敏只读摘要将外发润色',
                                size: HigTokens.footnote,
                                color: localOnly ? pal.freeColor : pal.muted,
                              ),
                            ),
                            Checkbox(
                              value: localOnly,
                              onChanged: (v) => setModalState(
                                () => localOnly = v ?? false,
                              ),
                            ),
                            label('仅本地', size: HigTokens.footnote),
                          ],
                        ),
                      ),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final preset in const [
                          'A座下午有投影的空教室',
                          '王老师本周有哪些课',
                          '当前有哪些校园公告',
                          '全校资源概况',
                        ])
                          GlassButton(
                            compact: true,
                            text: preset,
                            onPressed: qaBusy
                                ? null
                                : () {
                                    qCtrl.text = preset;
                                    runQa(preset, setModalState);
                                  },
                          ),
                      ],
                    ),
                    if (qaError.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      label(qaError, size: 13, color: pal.busyColor),
                    ],
                    if (qaResult != null) ...[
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
                              spacing: 6,
                              runSpacing: 4,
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
                                    switch (safeStr(
                                      qaResult!['answerSource'],
                                      safeStr(qaResult!['mode']),
                                    )) {
                                      'llm-cli' => '来源：外部大模型经只读命令查库（已核验）',
                                      'llm-polished' || 'llm' => '来源：本地规则事实 + 外部大模型润色',
                                      _ => '来源：本地只读规则引擎',
                                    },
                                    style: TextStyle(
                                      fontSize: HigTokens.footnote,
                                      fontWeight: FontWeight.w600,
                                      color: pal.ink,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            if (safeStr(qaResult!['outboundDisclosure']).isNotEmpty) ...[
                              label(
                                safeStr(qaResult!['outboundDisclosure']),
                                size: HigTokens.footnote,
                                color: pal.muted,
                              ),
                              const SizedBox(height: 6),
                            ],
                            if (qaResult!['degraded'] == true &&
                                safeStr(qaResult!['degradeReason']).isNotEmpty) ...[
                              label(
                                safeStr(qaResult!['degradeReason']),
                                size: HigTokens.footnote,
                                color: pal.warnColor,
                              ),
                              const SizedBox(height: 8),
                            ],
                            label(
                              safeStr(qaResult!['answer']),
                              size: 14,
                              weight: FontWeight.w600,
                            ),
                            const SizedBox(height: 6),
                            for (final cite
                                in (qaResult!['citations'] as List? ?? const []))
                              label(
                                '• $cite',
                                size: HigTokens.footnote,
                                color: pal.muted,
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 10),
                      for (final rawItem
                          in (qaResult!['items'] as List? ?? const []))
                        buildResultCard(
                          Map<String, dynamic>.from(rawItem as Map),
                          c,
                        ),
                    ],
                  ] else if (tab == 'recommend') ...[
                    label(
                      '时段：${day(date)} ${clock(start)}–${clock(end)}（与首页所选时段一致）',
                      size: 13.5,
                      color: pal.muted,
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: minSeatsCtrl,
                            keyboardType: TextInputType.number,
                            decoration: const InputDecoration(
                              labelText: '最少座位数',
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          flex: 2,
                          child: GlassSelectField(
                            title: '出发建筑',
                            value: recFromBld,
                            choices: bChoices,
                            expanded: true,
                            showLabelCaption: true,
                            onChanged: (v) => setModalState(() => recFromBld = v),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    if (llmOutboundEnabled)
                      Container(
                        margin: const EdgeInsets.only(bottom: 8),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: pal.cardFill,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: pal.glassBorder),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: label(
                                localOnly
                                    ? '已切换为仅本地只读规则引擎（不向外部大模型外发任何数据）'
                                    : '外部大模型已启用（${llmOutboundHost.isNotEmpty ? llmOutboundHost : '已配置端点'}）：提问与脱敏只读摘要将外发润色',
                                size: HigTokens.footnote,
                                color: localOnly ? pal.freeColor : pal.muted,
                              ),
                            ),
                            Checkbox(
                              value: localOnly,
                              onChanged: (v) => setModalState(
                                () => localOnly = v ?? false,
                              ),
                            ),
                            label('仅本地', size: HigTokens.footnote),
                          ],
                        ),
                      ),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        FilterChip(
                          label: const Text('需投影仪'),
                          selected: recProj,
                          onSelected: (v) => setModalState(() => recProj = v),
                        ),
                        FilterChip(
                          label: const Text('需白板'),
                          selected: recBoard,
                          onSelected: (v) => setModalState(() => recBoard = v),
                        ),
                        GlassButton(
                          compact: true,
                          primary: true,
                          text: recBusy ? '查询中…' : '重新推荐',
                          onPressed: recBusy ? null : () => runRecommend(setModalState),
                        ),
                      ],
                    ),
                    if (recNote.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      label(recNote, size: HigTokens.footnote, color: pal.muted),
                    ],
                    const SizedBox(height: 8),
                    if (recItems.isEmpty && !recBusy)
                      label('没有空闲教室', size: HigTokens.subhead, color: pal.muted),
                    for (final item in recItems) buildResultCard(item, c),
                  ] else if (tab == 'insights') ...[
                    if (loadingInsights)
                      const Padding(
                        padding: EdgeInsets.all(24),
                        child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
                      )
                    else if (insightsErr.isNotEmpty)
                      label(insightsErr, size: 13, color: pal.busyColor)
                    else if (insightsData != null) ...[
                      label('异常状态预警', size: 13.5, weight: FontWeight.w700),
                      const SizedBox(height: 6),
                      if ((insightsData!['alerts'] as List? ?? const []).isEmpty)
                        label('暂无预警', size: HigTokens.subhead, color: pal.muted),
                      for (final rawA in (insightsData!['alerts'] as List? ?? const []))
                        Builder(
                          builder: (_) {
                            final a = Map<String, dynamic>.from(rawA as Map);
                            final bId = safeStr(a['buildingId']);
                            return Container(
                              margin: const EdgeInsets.only(bottom: 7),
                              padding: const EdgeInsets.all(10),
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
                                        label('[${safeStr(a['category'])}] ${safeStr(a['title'])}', size: 13, weight: FontWeight.w700),
                                        label(safeStr(a['detail']), size: HigTokens.footnote, color: pal.muted),
                                      ],
                                    ),
                                  ),
                                  if (bId.isNotEmpty)
                                    GlassButton(
                                      compact: true,
                                      text: '定位',
                                      onPressed: () {
                                        closeFloating(c);
                                        if (page != 0) go(0);
                                        choose(bId, locate: true);
                                      },
                                    ),
                                ],
                              ),
                            );
                          },
                        ),
                      const SizedBox(height: 10),
                      label('学期资源优化建议', size: 13.5, weight: FontWeight.w700),
                      const SizedBox(height: 6),
                      for (final rawO in (insightsData!['optimizations'] as List? ?? const []))
                        Builder(
                          builder: (_) {
                            final o = Map<String, dynamic>.from(rawO as Map);
                            return Container(
                              margin: const EdgeInsets.only(bottom: 7),
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: pal.cardFill,
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(color: pal.glassBorder),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  label('[${safeStr(o['category'])}] ${safeStr(o['title'])}', size: 13, weight: FontWeight.w700),
                                  label(safeStr(o['detail']), size: HigTokens.footnote, color: pal.muted),
                                ],
                              ),
                            );
                          },
                        ),
                      const SizedBox(height: 10),
                      label('建筑课程估算日人流与周利用率', size: 13.5, weight: FontWeight.w700),
                      if (safeStr(insightsData!['estimationNotice']).isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 2, bottom: 6),
                          child: label(safeStr(insightsData!['estimationNotice']), size: HigTokens.footnote, color: pal.muted),
                        ),
                      for (final rawB in (insightsData!['buildingUtilization'] as List? ?? const []))
                        Builder(
                          builder: (_) {
                            final b = Map<String, dynamic>.from(rawB as Map);
                            return Padding(
                              padding: const EdgeInsets.only(bottom: 5),
                              child: label(
                                '${safeStr(b['buildingName'])} · 利用率 ${b['utilizationPct']}% · 课表门次 ${b['courseCount']} · 估算日人流 ${b['estimatedDailyVisits']} 人次',
                                size: HigTokens.footnote,
                                color: pal.ink,
                                tabularFigures: true,
                              ),
                            );
                          },
                        ),
                    ],
                  ],
                ],
              ),
              actions: [
                GlassButton(
                  text: '关闭',
                  onPressed: () => closeFloating(c),
                ),
              ],
            );
          },
        ),
      );
    } finally {
      closed = true;
      qCtrl.dispose();
      minSeatsCtrl.dispose();
    }
  }

  // --- D1 / T-AI4: 4-Way Course Conflict Detection & Human-Confirmed Reschedule Assistant ---
  Future<void> openConflictAssistantModal() async {
    final teachingRooms = rooms.where(isTeachingRoom).toList();
    if (teachingRooms.isEmpty || classes.isEmpty || rows('teachers').isEmpty) {
      message('缺少可用教室、班级或教师数据，无法运行排课冲突检测');
      return;
    }
    final nameCtrl = TextEditingController(text: '数字孪生专题研讨');
    final equipCtrl = TextEditingController(text: '投影');
    String pickedRoom = safeStr(teachingRooms.first['id']);
    String pickedClass = safeStr(classes.first['id']);
    String pickedTeacher = safeStr(rows('teachers').first['id']);
    int pickedDay = 1;
    int pickedStart = 480;
    int pickedEnd = 570;
    int startW = 1;
    int endW = math.min(16, totalSemesterWeeks);
    int weekType = 0;
    bool busy = false;
    bool closed = false;
    RowData? analysis;
    // 采纳方案时使用检测当时的参数，避免检测后改了表单导致写入与方案不符
    RowData analyzedParams = const {};
    String errMsg = '';

    final roomChoices = {
      for (final r in teachingRooms) safeStr(r['id']): roomName(safeStr(r['id'])),
    };
    final classChoices = {
      for (final cl in classes) safeStr(cl['id']): safeStr(cl['name']),
    };
    final teacherChoices = {
      for (final t in rows('teachers')) safeStr(t['id']): safeStr(t['name']),
    };
    const dayChoices = {
      '1': '星期一',
      '2': '星期二',
      '3': '星期三',
      '4': '星期四',
      '5': '星期五',
      '6': '星期六',
      '7': '星期日',
    };
    const slotChoices = {
      '480-570': '第1-2节 · 08:00-09:30',
      '600-690': '第3-4节 · 10:00-11:30',
      '840-930': '第5-6节 · 14:00-15:30',
      '960-1050': '第7-8节 · 16:00-17:30',
      '1140-1230': '第9-10节 · 19:00-20:30',
    };

    try {
      await showGlassModal<void>(
        builder: (ctx) => StatefulBuilder(
          builder: (c, setModalState) {
            RowData currentParams() => {
              'room': pickedRoom,
              'day': pickedDay,
              'start': pickedStart,
              'end': pickedEnd,
              'name': nameCtrl.text.trim().isEmpty ? '拟排课程' : nameCtrl.text.trim(),
              'classId': pickedClass,
              'teacherId': pickedTeacher,
              'startWeek': startW,
              'endWeek': endW,
              'weekType': weekType,
              'requiredEquipment': equipCtrl.text.trim(),
            };

            Future<void> runCheck() async {
              if (busy || closed) return;
              final params = currentParams();
              setModalState(() {
                busy = true;
                errMsg = '';
              });
              try {
                final res = await api.send(ApiPaths.aiCourseConflicts, params);
                if (closed) return;
                setModalState(() {
                  analysis = res;
                  analyzedParams = params;
                  busy = false;
                });
              } catch (e) {
                if (closed) return;
                setModalState(() {
                  errMsg = e.toString().replaceFirst('Exception: ', '');
                  busy = false;
                });
              }
            }

            final conflicts = _mapRows(analysis?['conflicts']);
            final proposals = _mapRows(analysis?['proposals']);
            final now = currentParams();
            final stale = analysis != null &&
                now.entries.any((e) => analyzedParams[e.key] != e.value);
            final weekChoices = {
              for (int w = 1; w <= totalSemesterWeeks; w++) '$w': '第$w周',
            };

            return GlassDialog(
              maxWidth: 640,
              title: '排课冲突',
              content: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Expanded(
                        flex: 2,
                        child: TextField(
                          controller: nameCtrl,
                          onChanged: (_) => setModalState(() {}),
                          decoration: const InputDecoration(labelText: '课程名称'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: equipCtrl,
                          onChanged: (_) => setModalState(() {}),
                          decoration: const InputDecoration(labelText: '所需设备'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  GlassSelectField(
                    title: '拟排教室',
                    value: pickedRoom,
                    choices: roomChoices,
                    expanded: true,
                    showLabelCaption: true,
                    onChanged: (v) => setModalState(() => pickedRoom = v),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: GlassSelectField(
                          title: '上课班级',
                          value: pickedClass,
                          choices: classChoices,
                          expanded: true,
                          showLabelCaption: true,
                          onChanged: (v) => setModalState(() => pickedClass = v),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: GlassSelectField(
                          title: '任课教师',
                          value: pickedTeacher,
                          choices: teacherChoices,
                          expanded: true,
                          showLabelCaption: true,
                          onChanged: (v) => setModalState(() => pickedTeacher = v),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: GlassSelectField(
                          title: '星期',
                          value: '$pickedDay',
                          choices: dayChoices,
                          expanded: true,
                          showLabelCaption: true,
                          onChanged: (v) => setModalState(() => pickedDay = int.tryParse(v) ?? 1),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        flex: 2,
                        child: GlassSelectField(
                          title: '标准节次',
                          value: '$pickedStart-$pickedEnd',
                          choices: slotChoices,
                          expanded: true,
                          showLabelCaption: true,
                          onChanged: (v) {
                            final p = v.split('-');
                            if (p.length == 2) {
                              setModalState(() {
                                pickedStart = int.tryParse(p[0]) ?? 480;
                                pickedEnd = int.tryParse(p[1]) ?? 570;
                              });
                            }
                          },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: GlassSelectField(
                          title: '起始周',
                          value: '$startW',
                          choices: weekChoices,
                          expanded: true,
                          showLabelCaption: true,
                          onChanged: (v) => setModalState(() {
                            startW = int.tryParse(v) ?? 1;
                            if (endW < startW) endW = startW;
                          }),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: GlassSelectField(
                          title: '结束周',
                          value: '$endW',
                          choices: weekChoices,
                          expanded: true,
                          showLabelCaption: true,
                          onChanged: (v) => setModalState(() {
                            endW = int.tryParse(v) ?? totalSemesterWeeks;
                            if (startW > endW) startW = endW;
                          }),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: GlassSelectField(
                          title: '单双周',
                          value: '$weekType',
                          choices: const {'0': '每周', '1': '单周', '2': '双周'},
                          expanded: true,
                          showLabelCaption: true,
                          onChanged: (v) => setModalState(() => weekType = int.tryParse(v) ?? 0),
                        ),
                      ),
                    ],
                  ),
                  if (errMsg.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    label(errMsg, size: HigTokens.footnote, color: pal.busyColor),
                  ],
                  if (stale) ...[
                    const SizedBox(height: 8),
                    label('条件已修改，下方结果是修改前的，请重新检测', size: 13, color: pal.warnColor),
                  ],
                  if (analysis != null) ...[
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.all(11),
                      decoration: BoxDecoration(
                        color: pal.cardFill,
                        borderRadius: BorderRadius.circular(11),
                        border: Border.all(
                          color: conflicts.isEmpty ? pal.freeColor : pal.busyColor,
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          label(
                            conflicts.isEmpty
                                ? '校验通过：教室 / 教师 / 班级 / 设备 / 预约 / 维护均无冲突！'
                                : '检出 ${conflicts.length} 项排课冲突：',
                            size: 13.5,
                            weight: FontWeight.w700,
                            color: conflicts.isEmpty ? pal.freeColor : pal.busyColor,
                          ),
                          for (final cf in conflicts)
                            Padding(
                              padding: const EdgeInsets.only(top: 4),
                              child: label(
                                '• [${safeStr(cf['type'])}] ${safeStr(cf['detail'])}',
                                size: HigTokens.footnote,
                                color: pal.ink,
                              ),
                            ),
                        ],
                      ),
                    ),
                    if (proposals.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      label('推荐零冲突替代方案', size: 13, weight: FontWeight.w700),
                      const SizedBox(height: 6),
                      for (final p in proposals)
                        Container(
                          margin: const EdgeInsets.only(bottom: 7),
                          padding: const EdgeInsets.all(10),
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
                                    label(safeStr(p['label']), size: 13, weight: FontWeight.w700),
                                    label(safeStr(p['reason']), size: HigTokens.footnote, color: pal.muted),
                                  ],
                                ),
                              ),
                              if (hasPermission('course:write'))
                                GlassButton(
                                  compact: true,
                                  primary: true,
                                  text: '采纳并排课',
                                  onPressed: stale ? null : () async {
                                    final ok = await confirmAction(
                                      title: '确认采纳调课方案',
                                      body: '将《${safeStr(analyzedParams['name'])}》正式排入 ${safeStr(p['roomLabel'])}（星期${'一二三四五六日'[(safeInt(p['day'], 1) - 1).clamp(0, 6)]} ${clock(safeInt(p['start']))}-${clock(safeInt(p['end']))}），确定写入课表吗？',
                                      confirmText: '确认写入',
                                    );
                                    if (!ok) return;
                                    if (await submit(ApiPaths.adminCourse, {
                                      'name': analyzedParams['name'],
                                      'room': safeStr(p['room']),
                                      'day': safeInt(p['day'], 1),
                                      'start': safeInt(p['start'], 480),
                                      'end': safeInt(p['end'], 570),
                                      'classId': analyzedParams['classId'],
                                      'teacherId': analyzedParams['teacherId'],
                                      // 方案按考试周前收窄过周次，采纳时以方案为准
                                      'startWeek': p['startWeek'] ?? analyzedParams['startWeek'],
                                      'endWeek': p['endWeek'] ?? analyzedParams['endWeek'],
                                      'weekType': analyzedParams['weekType'],
                                    })) {
                                      if (c.mounted) Navigator.of(c).pop();
                                      message('已按推荐方案完成排课并通知相关师生');
                                    }
                                  },
                                ),
                            ],
                          ),
                        ),
                    ],
                  ],
                ],
              ),
              actions: [
                GlassButton(
                  text: '关闭',
                  onPressed: () => Navigator.of(c).pop(),
                ),
                GlassButton(
                  primary: true,
                  icon: Icons.fact_check_outlined,
                  text: busy ? '校验中…' : '运行四维冲突检测',
                  onPressed: busy ? null : runCheck,
                ),
              ],
            );
          },
        ),
      );
    } finally {
      closed = true;
      nameCtrl.dispose();
      equipCtrl.dispose();
    }
  }

  // ===========================================================================
  // Stage 4: Enterprise Operations Modals (E1, E2, E4, E5, E6, E7)
  // ===========================================================================

  // E1: Analytics Dashboard & CSV Export
  Future<void> openAnalyticsModal() async {
    RowData? report;
    bool loading = true;
    bool requested = false;
    bool exporting = false;
    String err = '';

    await showGlassModal<void>(
      builder: (ctx) => StatefulBuilder(
        builder: (c, setModalState) {
          if (!requested) {
            requested = true;
            api.getJson(ApiPaths.adminAnalytics).then((res) {
              if (c.mounted) {
                setModalState(() {
                  report = res;
                  loading = false;
                });
              }
            }).catchError((e) {
              if (c.mounted) {
                setModalState(() {
                  err = e.toString().replaceFirst('Exception: ', '');
                  loading = false;
                });
              }
            });
          }
          final sum = report?['summary'] is Map
              ? Map<String, dynamic>.from(report!['summary'] as Map)
              : const <String, dynamic>{};
          final bStats = _mapRows(report?['buildingStats']);
          final repCats = _mapRows(report?['repairByCategory']);

          return GlassDialog(
            maxWidth: 660,
            title: '统计报表',
            content: loading
                ? const Padding(
                    padding: EdgeInsets.all(28),
                    child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
                  )
                : err.isNotEmpty
                    ? label(err, color: pal.busyColor)
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          label(
                            [
                              safeStr(report?['semesterName']),
                              '预约通过率 ${sum['approvalRatePct']}%',
                              if (safeInt(sum['ratedRepairs']) > 0) '报修满意度 ${sum['avgRepairRating']}/5',
                            ].join(' · '),
                            size: 13,
                            color: pal.muted,
                          ),
                          const SizedBox(height: 10),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              for (final kv in [
                                ('建筑/空间', '${sum['buildings']}/${sum['rooms']}'),
                                ('总课程门次', '${sum['courses']}'),
                                ('预约总数/已通过', '${sum['totalBookings']}/${sum['approvedBookings']}'),
                                ('报修总数/待处理', '${sum['totalRepairs']}/${sum['openRepairs']}'),
                              ])
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                                  decoration: BoxDecoration(
                                    color: pal.cardFill,
                                    borderRadius: BorderRadius.circular(10),
                                    border: Border.all(color: pal.glassBorder),
                                  ),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      label(kv.$1, size: HigTokens.footnote, color: pal.muted),
                                      label(kv.$2, size: 16, weight: FontWeight.w700, tabularFigures: true),
                                    ],
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          label(
                            bStats.length > 10
                                ? '各建筑利用率与运维（前 10 栋，共 ${bStats.length} 栋，完整数据见导出报表）'
                                : '各建筑利用率与运维（共 ${bStats.length} 栋）',
                            size: 13.5,
                            weight: FontWeight.w700,
                          ),
                          const SizedBox(height: 6),
                          for (final b in bStats.take(10))
                            Padding(
                              padding: const EdgeInsets.only(bottom: 6),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Expanded(
                                        child: label(
                                          '${safeStr(b['buildingName'])}（${b['roomCount']}间 · ${b['courseCount']}门课 · ${b['bookingCount']}预约 · ${b['openRepairs']}未结报修）',
                                          size: HigTokens.footnote,
                                        ),
                                      ),
                                      label(
                                        '${b['utilizationPct']}%',
                                        size: HigTokens.footnote,
                                        weight: FontWeight.w700,
                                        tabularFigures: true,
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 3),
                                  LinearProgressIndicator(
                                    value: (((b['utilizationPct'] as num?) ?? 0) / 100.0).clamp(0.0, 1.0),
                                    minHeight: 5,
                                    backgroundColor: pal.inputFill,
                                    color: pal.ink,
                                    borderRadius: BorderRadius.circular(4),
                                  ),
                                ],
                              ),
                            ),
                          if (repCats.isNotEmpty) ...[
                            const SizedBox(height: 10),
                            label('报修故障分类分布', size: 13.5, weight: FontWeight.w700),
                            const SizedBox(height: 4),
                            Wrap(
                              spacing: 8,
                              runSpacing: 6,
                              children: [
                                for (final rc in repCats)
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                                    decoration: BoxDecoration(
                                      color: pal.inputFill,
                                      borderRadius: BorderRadius.circular(8),
                                      border: Border.all(color: pal.glassBorder),
                                    ),
                                    child: label(
                                      '${safeStr(rc['category'])}：${rc['total']} 单 · 未结 ${rc['open']}',
                                      size: HigTokens.footnote,
                                    ),
                                  ),
                              ],
                            ),
                          ],
                        ],
                      ),
            actions: [
              GlassButton(
                text: '关闭',
                onPressed: () => Navigator.of(c).pop(),
              ),
              GlassButton(
                primary: true,
                icon: Icons.download_rounded,
                text: exporting ? '导出中…' : '导出报表',
                onPressed: exporting ? null : () async {
                  setModalState(() => exporting = true);
                  try {
                    final csv = await api.getText(ApiPaths.adminAnalyticsExport);
                    final saved = await downloadTextFile(
                      'campus-analytics-report.csv',
                      csv,
                      mimeType: 'text/csv;charset=utf-8',
                    );
                    if (saved != null) {
                      message('已开始下载统计报表：$saved');
                    } else {
                      await copyText(csv, '无法保存文件，报表已复制到剪贴板');
                    }
                  } catch (e) {
                    message(e.toString().replaceFirst('Exception: ', ''));
                  } finally {
                    if (c.mounted) setModalState(() => exporting = false);
                  }
                },
              ),
            ],
          );
        },
      ),
    );
  }

  // E2: Operation & AI Query Audit Logs
  Future<void> openAuditLogsModal() async {
    final qCtrl = TextEditingController();
    String actionFilter = '';
    List<RowData> items = const [];
    bool loading = true;
    bool hasMore = false;
    int pageNum = 1;
    int totalCount = 0;
    String err = '';
    int fetchSeq = 0;

    Future<void> fetch(void Function(VoidCallback) setM, {bool reset = true}) async {
      final seq = ++fetchSeq;
      final targetPage = reset ? 1 : pageNum + 1;
      setM(() {
        loading = true;
        err = '';
      });
      try {
        final res = await api.getJson(ApiPaths.adminAudit, {
          if (qCtrl.text.trim().isNotEmpty) 'q': qCtrl.text.trim(),
          if (actionFilter.isNotEmpty) 'action': actionFilter,
          'page': '$targetPage',
          'pageSize': '50',
        });
        if (seq != fetchSeq) return;
        final batch = (res['items'] as List? ?? const [])
            .map((e) => Map<String, dynamic>.from(e as Map))
            .toList();
        setM(() {
          pageNum = targetPage;
          totalCount = safeInt(res['total'], batch.length);
          hasMore = res['hasMore'] == true;
          items = reset ? batch : [...items, ...batch];
          loading = false;
        });
      } catch (e) {
        if (seq != fetchSeq) return;
        setM(() {
          err = e.toString().replaceFirst('Exception: ', '');
          loading = false;
        });
      }
    }

    try {
      bool booted = false;
      await showGlassModal<void>(
        builder: (ctx) => StatefulBuilder(
          builder: (c, setModalState) {
            if (!booted) {
              booted = true;
              WidgetsBinding.instance.addPostFrameCallback(
                (_) => fetch(guardSetter(c, setModalState)),
              );
            }
            return GlassDialog(
              maxWidth: 680,
              title: '操作日志',
              content: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: qCtrl,
                          onSubmitted: (_) => fetch(guardSetter(c, setModalState)),
                          decoration: const InputDecoration(
                            labelText: '按操作人 / 动作 / 摘要检索',
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      GlassButton(
                        compact: true,
                        primary: true,
                        text: '检索',
                        onPressed: () => fetch(guardSetter(c, setModalState)),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final pair in const [
                        ('', '全部'),
                        ('ai.query', 'AI问答'),
                        ('booking', '预约'),
                        ('repair', '报修'),
                        ('course', '课表'),
                        ('user', '账号权限'),
                        ('backup', '备份回滚'),
                        ('config', '配置'),
                      ])
                        ChoiceChip(
                          label: Text(pair.$2),
                          selected: actionFilter == pair.$1,
                          onSelected: (_) {
                            actionFilter = pair.$1;
                            fetch(guardSetter(c, setModalState));
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  if (loading && items.isEmpty)
                    const Padding(
                      padding: EdgeInsets.all(20),
                      child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
                    )
                  else if (err.isNotEmpty)
                    label(err, color: pal.busyColor)
                  else if (items.isEmpty)
                    label('暂无日志', size: HigTokens.subhead, color: pal.muted)
                  else ...[
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: label(
                        '共 $totalCount 条日志 · 当前已加载 ${items.length} 条（高危安全与管理审计独立长保留）',
                        size: HigTokens.footnote,
                        color: pal.muted,
                        tabularFigures: true,
                      ),
                    ),
                    for (final row in items)
                      Container(
                        margin: const EdgeInsets.only(bottom: 6),
                        padding: const EdgeInsets.all(9),
                        decoration: BoxDecoration(
                          color: pal.inputFill,
                          borderRadius: BorderRadius.circular(9),
                          border: Border.all(color: pal.glassBorder),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: label(
                                    '[${safeStr(row['action'])}] ${safeStr(row['actor'])} (${safeStr(row['actorRole'])})',
                                    size: HigTokens.footnote,
                                    weight: FontWeight.w700,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                const SizedBox(width: 8),
                                label(
                                  formatTimestamp(row['created']),
                                  size: HigTokens.footnote,
                                  color: pal.muted,
                                  tabularFigures: true,
                                ),
                              ],
                            ),
                            const SizedBox(height: 3),
                            label(safeStr(row['summary']), size: HigTokens.footnote, color: pal.ink),
                          ],
                        ),
                      ),
                    if (hasMore)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Center(
                          child: GlassButton(
                            compact: true,
                            text: loading ? '加载中…' : '加载更多日志',
                            onPressed: loading
                                ? null
                                : () => fetch(
                                    guardSetter(c, setModalState),
                                    reset: false,
                                  ),
                          ),
                        ),
                      ),
                  ],
                ],
              ),
              actions: [
                GlassButton(
                  text: '关闭',
                  onPressed: () => Navigator.of(c).pop(),
                ),
              ],
            );
          },
        ),
      );
    } finally {
      qCtrl.dispose();
    }
  }

  // E4: SQLite WAL-Safe Snapshot Backup & Rollback Manager
  Future<void> openBackupManagerModal() async {
    final labelCtrl = TextEditingController(text: 'manual');
    List<RowData> items = const [];
    bool supports = true;
    String note = '';
    bool loading = true;
    bool busy = false;
    String err = '';

    int fetchSeq = 0;
    Future<void> fetch(void Function(VoidCallback) setM) async {
      final seq = ++fetchSeq;
      setM(() {
        loading = true;
        err = '';
      });
      try {
        final res = await api.getJson(ApiPaths.adminBackups);
        if (seq != fetchSeq) return;
        setM(() {
          supports = res['supportsSnapshot'] == true;
          note = safeStr(res['note']);
          items = (res['items'] as List? ?? const [])
              .map((e) => Map<String, dynamic>.from(e as Map))
              .toList();
          loading = false;
        });
      } catch (e) {
        if (seq != fetchSeq) return;
        setM(() {
          err = e.toString().replaceFirst('Exception: ', '');
          loading = false;
        });
      }
    }

    try {
      bool booted = false;
      await showGlassModal<void>(
        builder: (ctx) => StatefulBuilder(
          builder: (c, setModalState) {
            if (!booted) {
              booted = true;
              WidgetsBinding.instance.addPostFrameCallback(
                (_) => fetch(guardSetter(c, setModalState)),
              );
            }
            return GlassDialog(
              maxWidth: 620,
              title: '数据备份',
              content: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (note.isNotEmpty) label(note, size: HigTokens.footnote, color: pal.muted),
                  const SizedBox(height: 10),
                  if (supports)
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: labelCtrl,
                            maxLength: 24,
                            decoration: const InputDecoration(
                              labelText: '快照标签',
                              counterText: '',
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        GlassButton(
                          primary: true,
                          icon: Icons.add_to_drive_rounded,
                          text: busy ? '创建中…' : '创建在线快照',
                          onPressed: busy
                              ? null
                              : () async {
                                  setModalState(() => busy = true);
                                  try {
                                    final res = await api.send(ApiPaths.adminBackup, {
                                      'label': labelCtrl.text.trim(),
                                    });
                                    message('已生成快照：${safeStr(res['name'])}');
                                    await fetch(guardSetter(c, setModalState));
                                  } catch (e) {
                                    message(e.toString().replaceFirst('Exception: ', ''));
                                  } finally {
                                    if (c.mounted) setModalState(() => busy = false);
                                  }
                                },
                        ),
                      ],
                    ),
                  const SizedBox(height: 10),
                  if (loading)
                    const Padding(
                      padding: EdgeInsets.all(20),
                      child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
                    )
                  else if (err.isNotEmpty)
                    label(err, color: pal.busyColor)
                  else if (items.isEmpty)
                    label('暂无快照', size: HigTokens.subhead, color: pal.muted)
                  else
                    for (final snap in items)
                      Container(
                        margin: const EdgeInsets.only(bottom: 7),
                        padding: const EdgeInsets.all(10),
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
                                  label(safeStr(snap['name']), size: 13, weight: FontWeight.w700),
                                  label(
                                    '${(safeInt(snap['sizeBytes']) / 1024).toStringAsFixed(1)} KB · ${formatTimestamp(snap['createdAt'])}',
                                    size: HigTokens.footnote,
                                    color: pal.muted,
                                    tabularFigures: true,
                                  ),
                                ],
                              ),
                            ),
                            GlassButton(
                              compact: true,
                              text: '复制下载链接',
                              onPressed: () async {
                                if (!supportsBrowserFileUpload) {
                                  message('仅支持在 Web 管理端下载');
                                  return;
                                }
                                final url = api
                                    .endpoint(ApiPaths.adminBackupDownload(safeStr(snap['name'])))
                                    .toString();
                                await copyText(url, '已复制快照下载链接（需保持管理员登录态访问）');
                              },
                            ),
                            const SizedBox(width: 6),
                            GlassButton(
                              compact: true,
                              primary: true,
                              text: '回滚',
                              onPressed: busy
                                  ? null
                                  : () async {
                                      final ok = await confirmAction(
                                        title: '确认执行数据库事务回滚',
                                        body: '将恢复到快照「${safeStr(snap['name'])}」，恢复后所有人需要重新登录。确定继续吗？',
                                        confirmText: '确认回滚',
                                      );
                                      if (!ok || !c.mounted) return;
                                      setModalState(() => busy = true);
                                      try {
                                        final res = await api.send(ApiPaths.adminBackupRestore, {
                                          'name': safeStr(snap['name']),
                                        });
                                        if (c.mounted) Navigator.of(c).pop();
                                        if (res['pendingConfirmation'] == true) {
                                          await refresh();
                                          message(safeStr(res['message'], '已提交快照回滚双管理员复核申请'));
                                        } else {
                                          // 回滚后服务端已吊销全部会话，刷新失败也不能保留旧的管理员视图
                                          try {
                                            await api.clearLocalSession();
                                          } catch (_) {}
                                          _clearLocalAuthView();
                                          final synced = await refresh();
                                          message('${safeStr(res['message'], '回滚已完成')}；请重新登录${synced ? '' : '（公开数据刷新失败）'}');
                                        }
                                      } catch (e) {
                                        message(e.toString().replaceFirst('Exception: ', ''));
                                      } finally {
                                        if (c.mounted) setModalState(() => busy = false);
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
                  text: '关闭',
                  onPressed: () => Navigator.of(c).pop(),
                ),
              ],
            );
          },
        ),
      );
    } finally {
      labelCtrl.dispose();
    }
  }

  // E5: Semester Archive & New Semester Rollover
  String _nextSemesterName() {
    final m = RegExp(r'(\d{4})\s*-\s*(\d{4})\s*学年\s*第\s*([一二12])\s*学期').firstMatch(semesterName);
    if (m != null) {
      final y1 = int.parse(m.group(1)!);
      final first = m.group(3) == '一' || m.group(3) == '1';
      return first ? '$y1-${y1 + 1}学年第二学期' : '${y1 + 1}-${y1 + 2}学年第一学期';
    }
    final start = semesterStartMonday;
    final y = start.month >= 7 ? start.year : start.year - 1;
    return start.month >= 7 ? '$y-${y + 1}学年第二学期' : '${y + 1}-${y + 2}学年第一学期';
  }

  Future<void> openSemesterArchiveModal() async {
    // 默认值按当前学期推导：本学期结束后留 4 周假期，取周一开学
    final nextStart = semesterStartMonday.add(
      Duration(days: 7 * (totalSemesterWeeks + 4)),
    );
    final nextNameCtrl = TextEditingController(text: _nextSemesterName());
    final nextDateCtrl = TextEditingController(text: day(nextStart));
    final nextWeeksCtrl = TextEditingController(text: '$totalSemesterWeeks');
    final nextExamCtrl = TextEditingController(text: '$examStartWeek');
    bool clearData = false;
    bool loading = true;
    bool busy = false;
    String err = '';
    String loadErr = '';
    List<RowData> archives = const [];

    int fetchSeq = 0;
    Future<void> fetch(void Function(VoidCallback) setM) async {
      final seq = ++fetchSeq;
      setM(() {
        loading = true;
        loadErr = '';
      });
      try {
        final res = await api.getJson(ApiPaths.adminArchives);
        if (seq != fetchSeq) return;
        setM(() {
          archives = _mapRows(res['items']);
          loading = false;
        });
      } catch (e) {
        if (seq != fetchSeq) return;
        setM(() {
          loadErr = '历史归档读取失败：${e.toString().replaceFirst('Exception: ', '')}';
          loading = false;
        });
      }
    }

    try {
      bool booted = false;
      await showGlassModal<void>(
        builder: (ctx) => StatefulBuilder(
          builder: (c, setModalState) {
            if (!booted) {
              booted = true;
              WidgetsBinding.instance.addPostFrameCallback(
                (_) => fetch(guardSetter(c, setModalState)),
              );
            }
            return GlassDialog(
              maxWidth: 600,
              title: '学期归档与新学期初始化',
              content: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  label(
                    '当前学期：$semesterName',
                    size: HigTokens.footnote,
                    color: pal.muted,
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: nextNameCtrl,
                    decoration: const InputDecoration(labelText: '新学期名称'),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: nextDateCtrl,
                          decoration: const InputDecoration(labelText: '开学日期'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: nextWeeksCtrl,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(labelText: '总周数'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: nextExamCtrl,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(labelText: '考试周起始周'),
                        ),
                      ),
                    ],
                  ),
                  CheckboxListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    value: clearData,
                    onChanged: (v) => setModalState(() => clearData = v ?? false),
                    title: label('归档后清空当前课表、预约、候补与校历事件', size: 13),
                  ),
                  if (err.isNotEmpty)
                    label(err, size: 13, color: pal.busyColor),
                  if (loadErr.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        Expanded(child: label(loadErr, size: 13, color: pal.warnColor)),
                        GlassButton(
                          compact: true,
                          text: '重试',
                          onPressed: () => fetch(guardSetter(c, setModalState)),
                        ),
                      ],
                    ),
                  ],
                  if (!loading && archives.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    label('历史归档记录', size: 13, weight: FontWeight.w700),
                    const SizedBox(height: 6),
                    for (final a in archives.take(6))
                      Container(
                        margin: const EdgeInsets.only(bottom: 6),
                        padding: const EdgeInsets.all(9),
                        decoration: BoxDecoration(
                          color: pal.inputFill,
                          borderRadius: BorderRadius.circular(9),
                          border: Border.all(color: pal.glassBorder),
                        ),
                        child: label(
                          '${safeStr(a['semesterName'])} · 课程${a['courseCount']} · 预约${a['bookingCount']} · 报修${a['repairCount']} · 归档人 ${safeStr(a['archivedBy'])} (${formatTimestamp(a['created'])})',
                          size: HigTokens.footnote,
                          color: pal.ink,
                        ),
                      ),
                  ],
                ],
              ),
              actions: [
                GlassButton(
                  text: '取消',
                  onPressed: () => Navigator.of(c).pop(),
                ),
                GlassButton(
                  primary: true,
                  text: busy ? '执行中…' : '执行学期归档与换期',
                  onPressed: busy
                      ? null
                      : () async {
                          final name = nextNameCtrl.text.trim();
                          final dateText = nextDateCtrl.text.trim();
                          final weeks = int.tryParse(nextWeeksCtrl.text.trim());
                          final examW = int.tryParse(nextExamCtrl.text.trim());
                          final problem = name.isEmpty
                              ? '请填写新学期名称'
                              : name.length > 100
                              ? '新学期名称不能超过 100 字'
                              : !RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(dateText) ||
                                    DateTime.tryParse(dateText) == null
                              ? '开学日期请按 YYYY-MM-DD 填写'
                              : weeks == null || weeks < 4 || weeks > 30
                              ? '总周数需在 4 至 30 之间'
                              : examW == null || examW < 1 || examW > weeks + 1
                              ? '考试周起始周需在 1 至 ${weeks + 1} 之间'
                              : '';
                          setModalState(() => err = problem);
                          if (problem.isNotEmpty) return;
                          final ok = await confirmAction(
                            title: '二次确认：归档当前学期',
                            body: '确定将「$semesterName」封存入历史档案并切换为「${nextNameCtrl.text.trim()}」吗？${clearData ? '注意：已勾选清空当前课表与预约数据！' : ''}',
                            confirmText: '确认归档',
                          );
                          if (!ok || !c.mounted) return;
                          setModalState(() => busy = true);
                          try {
                            final res = await api.send(ApiPaths.adminSemesterArchive, {
                              'nextSemesterName': name,
                              'nextStartDate': dateText,
                              'nextTotalWeeks': weeks,
                              'nextExamStartWeek': examW,
                              'clearCurrentSemesterData': clearData,
                              'confirm': true,
                            });
                            final synced = await refresh();
                            message('已完成学期归档（保护快照：${safeStr(res['preArchiveSnapshot'], '无')}）${synced ? '' : '，界面刷新失败，请手动刷新'}');
                            await fetch(guardSetter(c, setModalState));
                          } catch (e) {
                            final text = e.toString().replaceFirst('Exception: ', '');
                            if (c.mounted) setModalState(() => err = text);
                            message(text);
                          } finally {
                            if (c.mounted) setModalState(() => busy = false);
                          }
                        },
                ),
              ],
            );
          },
        ),
      );
    } finally {
      nextNameCtrl.dispose();
      nextDateCtrl.dispose();
      nextWeeksCtrl.dispose();
      nextExamCtrl.dispose();
    }
  }

  // E6 + C26: Open Sync API Keys (scoped least-privilege, expiry, IP allowlist & usage audit) & SSO Status
  Future<void> openOpenSyncSsoModal() async {
    final keyNameCtrl = TextEditingController();
    final expiresDaysCtrl = TextEditingController(text: '90');
    final allowedIpsCtrl = TextEditingController();
    String scope = 'read:facilities';
    List<RowData> keys = const [];
    RowData? ssoInfo;
    String freshPlainKey = '';
    String freshKeyId = '';
    String keysError = '';
    bool loading = true;
    bool busy = false;

    int fetchSeq = 0;
    Future<void> fetch(void Function(VoidCallback) setM) async {
      final seq = ++fetchSeq;
      setM(() {
        loading = true;
        keysError = '';
      });
      // 密钥列表与单点登录状态分开取，一边失败不影响另一边，也不能把读取失败显示成「暂无密钥」
      List<RowData>? nextKeys;
      String nextError = '';
      try {
        final kRes = await api.getJson(ApiPaths.adminApiKeys);
        final items = kRes['items'];
        nextKeys = items is List
            ? [for (final e in items.whereType<Map>()) Map<String, dynamic>.from(e)]
            : const [];
      } catch (e) {
        nextError = '读取密钥列表失败：${e.toString().replaceFirst('Exception: ', '')}';
      }
      RowData? nextSso;
      try {
        nextSso = await api.getJson(ApiPaths.ssoStatus);
      } catch (_) {}
      if (seq != fetchSeq) return;
      setM(() {
        if (nextKeys != null) keys = nextKeys;
        keysError = nextError;
        if (nextSso != null) ssoInfo = nextSso;
        loading = false;
      });
    }

    try {
      bool booted = false;
      await showGlassModal<void>(
        builder: (ctx) => StatefulBuilder(
          builder: (c, setModalState) {
            if (!booted) {
              booted = true;
              WidgetsBinding.instance.addPostFrameCallback(
                (_) => fetch(guardSetter(c, setModalState)),
              );
            }
            return GlassDialog(
              maxWidth: 620,
              title: '接口密钥与单点登录',
              content: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (ssoInfo != null)
                    Container(
                      padding: const EdgeInsets.all(11),
                      decoration: BoxDecoration(
                        color: pal.cardFill,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: pal.glassBorder),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          label(
                            '统一身份认证 · ${safeStr(ssoInfo!['provider'])}：${ssoInfo!['implemented'] == true ? '已接入' : ssoInfo!['configured'] == true ? '已登记，票据校验未实现' : '未实现'}',
                            size: 13,
                            weight: FontWeight.w700,
                          ),
                          const SizedBox(height: 3),
                          label(safeStr(ssoInfo!['note']), size: HigTokens.footnote, color: pal.muted),
                        ],
                      ),
                    ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: keyNameCtrl,
                    maxLength: 64,
                    decoration: const InputDecoration(
                      labelText: '新建同步密钥名称',
                      counterText: '',
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: GlassSelectField(
                          title: '范围',
                          value: scope,
                          choices: const {
                            'read:all': '全部只读',
                            'read:schedule': '仅课表校历',
                            'read:facilities': '仅建筑教室',
                          },
                          expanded: true,
                          onChanged: (v) => setModalState(() => scope = v),
                        ),
                      ),
                      const SizedBox(width: 8),
                      GlassButton(
                        primary: true,
                        compact: true,
                        text: busy ? '签发中…' : '签发',
                        onPressed: busy
                            ? null
                            : () async {
                                if (keyNameCtrl.text.trim().isEmpty) {
                                  message('请输入密钥名称');
                                  return;
                                }
                                setModalState(() => busy = true);
                                try {
                                  final expDays = int.tryParse(expiresDaysCtrl.text.trim()) ?? 90;
                                  final res = await submitForResult(ApiPaths.adminApiKey, {
                                    'name': keyNameCtrl.text.trim(),
                                    'scope': scope,
                                    'expiresDays': expDays,
                                    if (allowedIpsCtrl.text.trim().isNotEmpty)
                                      'allowedIps': allowedIpsCtrl.text.trim(),
                                  });
                                  if (res == null || !c.mounted) return;
                                  keyNameCtrl.clear();
                                  final plain = safeStr(res['apiKey']);
                                  setModalState(() {
                                    freshPlainKey = plain;
                                    freshKeyId = safeStr(res['id']);
                                  });
                                  if (plain.isEmpty) {
                                    message('密钥已签发，但服务器没有返回明文；如需使用请吊销后重新签发');
                                  }
                                  await fetch(guardSetter(c, setModalState));
                                } finally {
                                  if (c.mounted) setModalState(() => busy = false);
                                }
                              },
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: expiresDaysCtrl,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            labelText: '有效期天数（1–365）',
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        flex: 2,
                        child: TextField(
                          controller: allowedIpsCtrl,
                          decoration: const InputDecoration(
                            labelText: '允许 IP 白名单（可选，逗号分隔）',
                            hintText: '留空不限来源 IP',
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (freshPlainKey.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: pal.cardFill,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: pal.ink),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: SelectableText(
                              freshPlainKey,
                              style: TextStyle(
                                fontFamily: 'monospace',
                                fontWeight: FontWeight.w700,
                                color: pal.ink,
                              ),
                            ),
                          ),
                          GlassButton(
                            compact: true,
                            text: '复制密钥',
                            onPressed: () async {
                              await copyText(freshPlainKey, '已复制密钥，只显示这一次');
                            },
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 10),
                  label('已签发只读密钥', size: HigTokens.footnote, color: pal.muted),
                  const SizedBox(height: 6),
                  if (loading)
                    const Center(child: CircularProgressIndicator(strokeWidth: 2))
                  else if (keysError.isNotEmpty)
                    Row(
                      children: [
                        Expanded(
                          child: label(keysError, size: HigTokens.subhead, color: pal.busyColor),
                        ),
                        GlassButton(
                          compact: true,
                          text: '重试',
                          onPressed: () => fetch(guardSetter(c, setModalState)),
                        ),
                      ],
                    )
                  else if (keys.isEmpty)
                    label('暂无密钥', size: HigTokens.subhead, color: pal.muted)
                  else
                    for (final k in keys)
                      Container(
                        margin: const EdgeInsets.only(bottom: 6),
                        padding: const EdgeInsets.all(9),
                        decoration: BoxDecoration(
                          color: pal.inputFill,
                          borderRadius: BorderRadius.circular(9),
                          border: Border.all(color: pal.glassBorder),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  label('${safeStr(k['name'])} (${safeStr(k['keyPrefix'])})', size: 13, weight: FontWeight.w700),
                                  label(
                                    '范围 ${safeStr(k['scope'])} · 次数 ${safeInt(k['useCount'])}'
                                    '${safeStr(k['expiresAt']).isNotEmpty ? ' · 到期 ${formatTimestamp(k['expiresAt'])}' : ''}'
                                    '${k['expired'] == true ? '（已过期）' : ''}'
                                    '${safeStr(k['allowedIps']).isNotEmpty ? ' · IP白名单 ${safeStr(k['allowedIps'])}' : ''}'
                                    '${safeStr(k['lastUsed']).isNotEmpty ? ' · 最近使用 ${formatTimestamp(k['lastUsed'])}' : ''}',
                                    size: HigTokens.footnote,
                                    color: k['expired'] == true ? pal.busyColor : pal.muted,
                                  ),
                                ],
                              ),
                            ),
                            GlassButton(
                              compact: true,
                              text: '吊销',
                              onPressed: () async {
                                final name = safeStr(k['name']);
                                final sure = await confirmAction(
                                  title: '吊销接口密钥',
                                  body: '确定吊销「$name」吗？使用该密钥的同步程序将立即失效。',
                                  confirmText: '吊销',
                                );
                                if (!sure || !c.mounted) return;
                                if (await submit(ApiPaths.adminApiKeyDelete, {'id': k['id']})) {
                                  message('已吊销密钥 $name');
                                  final prefix = safeStr(k['keyPrefix']).replaceAll('…', '');
                                  final kid = safeStr(k['id']);
                                  // 吊销的正是刚签发的那把时，不再展示它的明文
                                  if (c.mounted &&
                                      freshPlainKey.isNotEmpty &&
                                      ((freshKeyId.isNotEmpty && freshKeyId == kid) ||
                                          (prefix.isNotEmpty && freshPlainKey.startsWith(prefix)))) {
                                    setModalState(() {
                                      freshPlainKey = '';
                                      freshKeyId = '';
                                    });
                                  }
                                  await fetch(guardSetter(c, setModalState));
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
                  text: '关闭',
                  onPressed: () => Navigator.of(c).pop(),
                ),
              ],
            );
          },
        ),
      );
    } finally {
      disposeAfterModal([keyNameCtrl, expiresDaysCtrl, allowedIpsCtrl]);
    }
  }

  // E7: Dynamic Operational Configuration Center (incl. Encrypted Read-Only LLM)
  Future<void> openOpsConfigModal() async {
    final advCtrl = TextEditingController();
    final quotaCtrl = TextEditingController();
    final expCtrl = TextEditingController();
    final annCtrl = TextEditingController();
    final aiRateCtrl = TextEditingController();
    final llmEpCtrl = TextEditingController();
    final llmModelCtrl = TextEditingController();
    final llmKeyCtrl = TextEditingController();
    final weatherCityCtrl = TextEditingController();
    final weatherLatCtrl = TextEditingController();
    final weatherLonCtrl = TextEditingController();
    final latestVerCtrl = TextEditingController();
    final maxFutureCtrl = TextEditingController();
    final maxWeeklyMinCtrl = TextEditingController();
    final maxDailyRoomsCtrl = TextEditingController();
    final openStartCtrl = TextEditingController();
    final openEndCtrl = TextEditingController();
    final minDurCtrl = TextEditingController();
    final maxDurCtrl = TextEditingController();
    final waitlistConfirmCtrl = TextEditingController();
    final noShowThresholdCtrl = TextEditingController();
    final noShowCooldownCtrl = TextEditingController();
    bool seatAutoApproveFlag = true;
    int loadedConfigVersion = 1;
    String effectiveLatestVer = '';
    bool llmEnabled = false;
    String keySource = '';
    bool loading = true;
    bool busy = false;
    String errMsg = '';
    // 后端把经纬度当数字返回，按数字格式化回填，否则输入框永远是空的
    String numText(dynamic v) {
      if (v is num) {
        if (!v.isFinite) return '';
        return v == v.roundToDouble() ? v.toInt().toString() : v.toString();
      }
      return safeStr(v);
    }

    try {
      bool booted = false;
      await showGlassModal<void>(
        builder: (ctx) => StatefulBuilder(
          builder: (c, setModalState) {
            if (!booted) {
              booted = true;
              api.getJson(ApiPaths.adminConfig).then((res) {
                if (!c.mounted) return;
                advCtrl.text = '${safeInt(res['bookingAdvanceDays'], 180)}';
                quotaCtrl.text = '${safeInt(res['maxPendingBookings'], 8)}';
                expCtrl.text = '${safeInt(res['pendingExpireHours'], 24)}';
                maxFutureCtrl.text = '${safeInt(res['maxFutureBookings'], 12)}';
                maxWeeklyMinCtrl.text = '${safeInt(res['maxWeeklyBookingMinutes'], 1200)}';
                maxDailyRoomsCtrl.text = '${safeInt(res['maxDailyBookingRooms'], 3)}';
                openStartCtrl.text = '${safeInt(res['openStartMin'], 480)}';
                openEndCtrl.text = '${safeInt(res['openEndMin'], 1350)}';
                minDurCtrl.text = '${safeInt(res['minBookingMinutes'], 30)}';
                maxDurCtrl.text = '${safeInt(res['maxBookingMinutes'], 240)}';
                waitlistConfirmCtrl.text = '${safeInt(res['waitlistConfirmMinutes'], 30)}';
                noShowThresholdCtrl.text = '${safeInt(res['noShowThreshold'], 2)}';
                noShowCooldownCtrl.text = '${safeInt(res['noShowCooldownDays'], 7)}';
                annCtrl.text = '${safeInt(res['announcementMaxChars'], 2000)}';
                aiRateCtrl.text = '${safeInt(res['aiRatePerMin'], 20)}';
                llmEpCtrl.text = safeStr(res['llmEndpoint']);
                llmModelCtrl.text = safeStr(res['llmModel']);
                weatherCityCtrl.text = safeStr(res['weatherCity']);
                weatherLatCtrl.text = numText(res['weatherLat']);
                weatherLonCtrl.text = numText(res['weatherLon']);
                latestVerCtrl.text = safeStr(res['configuredLatestAppVersion']);
                setModalState(() {
                  seatAutoApproveFlag = res['seatAutoApprove'] != false;
                  loadedConfigVersion = safeInt(res['configVersion'], 1);
                  effectiveLatestVer = safeStr(res['latestAppVersion']);
                  llmEnabled = res['llmEnabled'] == true;
                  keySource = safeStr(res['llmKeySource']);
                  loading = false;
                });
              }).catchError((Object e) {
                if (!c.mounted) return;
                Navigator.of(c).pop();
                message('读取运营配置失败，未打开编辑以免用空值覆盖：${e.toString().replaceFirst('Exception: ', '')}');
              });
            }

            return GlassDialog(
              maxWidth: 580,
              title: '运营规则与大模型',
              content: loading
                  ? const Padding(
                      padding: EdgeInsets.all(24),
                      child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: advCtrl,
                                keyboardType: TextInputType.number,
                                decoration: const InputDecoration(labelText: '预约提前天数上限'),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: TextField(
                                controller: quotaCtrl,
                                keyboardType: TextInputType.number,
                                decoration: const InputDecoration(labelText: '单人待审配额'),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: expCtrl,
                                keyboardType: TextInputType.number,
                                decoration: const InputDecoration(labelText: '待审自动过期小时'),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: TextField(
                                controller: annCtrl,
                                keyboardType: TextInputType.number,
                                decoration: const InputDecoration(labelText: '公告正文字数上限'),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: openStartCtrl,
                                keyboardType: TextInputType.number,
                                decoration: const InputDecoration(labelText: '开放起始(分,480=8:00)'),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: TextField(
                                controller: openEndCtrl,
                                keyboardType: TextInputType.number,
                                decoration: const InputDecoration(labelText: '开放结束(分,1350=22:30)'),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: minDurCtrl,
                                keyboardType: TextInputType.number,
                                decoration: const InputDecoration(labelText: '最短预约时长(分)'),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: TextField(
                                controller: maxDurCtrl,
                                keyboardType: TextInputType.number,
                                decoration: const InputDecoration(labelText: '最长预约时长(分)'),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: TextField(
                                controller: maxDailyRoomsCtrl,
                                keyboardType: TextInputType.number,
                                decoration: const InputDecoration(labelText: '单日最多房数'),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: maxFutureCtrl,
                                keyboardType: TextInputType.number,
                                decoration: const InputDecoration(labelText: '单人有效预约总上限'),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: TextField(
                                controller: maxWeeklyMinCtrl,
                                keyboardType: TextInputType.number,
                                decoration: const InputDecoration(labelText: '每周总时长上限(分)'),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: waitlistConfirmCtrl,
                                keyboardType: TextInputType.number,
                                decoration: const InputDecoration(labelText: '候补确认窗口(分)'),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: TextField(
                                controller: noShowThresholdCtrl,
                                keyboardType: TextInputType.number,
                                decoration: const InputDecoration(labelText: '30天爽约冷却次数'),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: TextField(
                                controller: noShowCooldownCtrl,
                                keyboardType: TextInputType.number,
                                decoration: const InputDecoration(labelText: '爽约冷却天数'),
                              ),
                            ),
                          ],
                        ),
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          value: seatAutoApproveFlag,
                          onChanged: (v) => setModalState(() => seatAutoApproveFlag = v),
                          title: label('按座空间（图书馆/自习室）免审自动生效', size: 13.5, weight: FontWeight.w600),
                        ),
                        const SizedBox(height: 4),
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: aiRateCtrl,
                                keyboardType: TextInputType.number,
                                decoration: const InputDecoration(labelText: '智能问答每分钟限流次数'),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: TextField(
                                controller: latestVerCtrl,
                                decoration: InputDecoration(
                                  labelText: '客户端最新正式版（如 1.2.1）',
                                  hintText: effectiveLatestVer.isNotEmpty
                                      ? '留空默认 $effectiveLatestVer'
                                      : '留空跟随服务端版本',
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: weatherCityCtrl,
                                decoration: const InputDecoration(labelText: '天气城市'),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: TextField(
                                controller: weatherLatCtrl,
                                keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
                                decoration: const InputDecoration(labelText: '纬度'),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: TextField(
                                controller: weatherLonCtrl,
                                keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
                                decoration: const InputDecoration(labelText: '经度'),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          value: llmEnabled,
                          onChanged: (v) => setModalState(() => llmEnabled = v),
                          title: label('启用外部大模型润色', size: 13.5, weight: FontWeight.w600),
                          subtitle: label(keySource, size: HigTokens.footnote, color: pal.muted),
                        ),
                        TextField(
                          controller: llmEpCtrl,
                          decoration: const InputDecoration(labelText: '大模型接口地址'),
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: llmModelCtrl,
                                decoration: const InputDecoration(labelText: '模型名称'),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: TextField(
                                controller: llmKeyCtrl,
                                obscureText: true,
                                decoration: const InputDecoration(labelText: '更新密钥'),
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
                  text: '清除已存密钥',
                  onPressed: busy || loading
                      ? null
                      : () async {
                          final sure = await confirmAction(
                            title: '清除已保存的大模型密钥',
                            body: '清除后外部大模型润色将不可用，直到重新填写密钥。确定清除吗？',
                            confirmText: '清除',
                          );
                          if (!sure || !c.mounted) return;
                          setModalState(() => busy = true);
                          final ok = await submit(ApiPaths.adminConfig, {'clearLlmKey': true});
                          if (!c.mounted) return;
                          setModalState(() => busy = false);
                          if (ok) {
                            message('已清除保存的密钥');
                            Navigator.of(c).pop();
                          }
                        },
                ),
                GlassButton(
                  text: '取消',
                  onPressed: () => Navigator.of(c).pop(),
                ),
                GlassButton(
                  primary: true,
                  text: busy ? '保存中…' : '保存配置',
                  onPressed: busy || loading
                      ? null
                      : () async {
                          // 逐项按后端范围校验，非法值直接提示，不再悄悄当成「不修改」
                          String? problem;
                          int? intIn(TextEditingController ctl, String name, int lo, int hi) {
                            final n = int.tryParse(ctl.text.trim());
                            if (n == null || n < lo || n > hi) {
                              problem ??= '$name须为 $lo 至 $hi 之间的整数';
                              return null;
                            }
                            return n;
                          }

                          final adv = intIn(advCtrl, '预约提前天数上限', 7, 365);
                          final quota = intIn(quotaCtrl, '单人待审配额', 1, 50);
                          final expH = intIn(expCtrl, '待审自动过期小时', 1, 168);
                          final maxFut = intIn(maxFutureCtrl, '单人有效预约总上限', 1, 100);
                          final maxWkMin = intIn(maxWeeklyMinCtrl, '每周总时长上限(分)', 60, 5000);
                          final maxDayRm = intIn(maxDailyRoomsCtrl, '单日最多不同房间数', 1, 20);
                          final openSt = intIn(openStartCtrl, '开放起始分钟', 360, 1260);
                          final openEn = intIn(openEndCtrl, '开放结束分钟', 540, 1440);
                          final minDur = intIn(minDurCtrl, '最短预约时长', 15, 240);
                          final maxDur = intIn(maxDurCtrl, '最长预约时长', 30, 720);
                          final wlConf = intIn(waitlistConfirmCtrl, '候补确认窗口(分)', 5, 360);
                          final nsTh = intIn(noShowThresholdCtrl, '30天爽约冷却次数', 1, 10);
                          final nsDays = intIn(noShowCooldownCtrl, '爽约冷却天数', 1, 60);
                          final annMax = intIn(annCtrl, '公告正文字数上限', 200, 10000);
                          final aiRate = intIn(aiRateCtrl, '智能问答每分钟限流次数', 5, 120);
                          final latText = weatherLatCtrl.text.trim();
                          final lonText = weatherLonCtrl.text.trim();
                          final lat = double.tryParse(latText);
                          final lon = double.tryParse(lonText);
                          final hasCoord = latText.isNotEmpty || lonText.isNotEmpty;
                          if (hasCoord &&
                              (lat == null ||
                                  lon == null ||
                                  !lat.isFinite ||
                                  !lon.isFinite ||
                                  lat < -90 ||
                                  lat > 90 ||
                                  lon < -180 ||
                                  lon > 180)) {
                            problem ??= '纬度（-90 至 90）和经度（-180 至 180）须同时填写有效数字';
                          }
                          if (weatherCityCtrl.text.trim().length > 20) {
                            problem ??= '城市名称不能超过 20 字';
                          }
                          final rawLatestVer = latestVerCtrl.text.trim();
                          if (rawLatestVer.isNotEmpty &&
                              normalizeFormalReleaseVersion(rawLatestVer) == null) {
                            problem ??= '最新正式版本号须为 X.Y.Z 三段纯数字（如 1.2.1），不含预发布后缀';
                          }
                          if (problem != null) {
                            setModalState(() => errMsg = problem!);
                            return;
                          }
                          setModalState(() {
                            busy = true;
                            errMsg = '';
                          });
                          final res = await submitForResult(ApiPaths.adminConfig, {
                            if (hasCoord) ...{
                              'weatherLat': lat,
                              'weatherLon': lon,
                            } else
                              'clearWeatherCoord': true,
                            'weatherCity': weatherCityCtrl.text.trim(),
                            'bookingAdvanceDays': adv,
                            'maxPendingBookings': quota,
                            'pendingExpireHours': expH,
                            'maxFutureBookings': maxFut,
                            'maxWeeklyBookingMinutes': maxWkMin,
                            'maxDailyBookingRooms': maxDayRm,
                            'openStartMin': openSt,
                            'openEndMin': openEn,
                            'minBookingMinutes': minDur,
                            'maxBookingMinutes': maxDur,
                            'waitlistConfirmMinutes': wlConf,
                            'noShowThreshold': nsTh,
                            'noShowCooldownDays': nsDays,
                            'seatAutoApprove': seatAutoApproveFlag,
                            'announcementMaxChars': annMax,
                            'aiRatePerMin': aiRate,
                            'llmEnabled': llmEnabled,
                            'llmEndpoint': llmEpCtrl.text.trim(),
                            'llmModel': llmModelCtrl.text.trim(),
                            'latestAppVersion': rawLatestVer,
                            'expectedConfigVersion': loadedConfigVersion,
                            if (llmKeyCtrl.text.trim().isNotEmpty)
                              'llmApiKey': llmKeyCtrl.text.trim(),
                          });
                          if (!c.mounted) return;
                          setModalState(() {
                            busy = false;
                            if (res == null) errMsg = lastSubmitError;
                          });
                          if (res != null) {
                            Navigator.of(c).pop();
                            final notice = safeStr(res['transitionNotice']);
                            message(notice.isNotEmpty ? '运营规则已保存（$notice）' : '运营规则已保存');
                            _loadWeather();
                          }
                        },
                ),
              ],
            );
          },
        ),
      );
    } finally {
      disposeAfterModal([
        advCtrl,
        quotaCtrl,
        expCtrl,
        annCtrl,
        aiRateCtrl,
        llmEpCtrl,
        llmModelCtrl,
        llmKeyCtrl,
        weatherCityCtrl,
        weatherLatCtrl,
        maxFutureCtrl,
        maxWeeklyMinCtrl,
        maxDailyRoomsCtrl,
        openStartCtrl,
        openEndCtrl,
        minDurCtrl,
        maxDurCtrl,
        waitlistConfirmCtrl,
        noShowThresholdCtrl,
        noShowCooldownCtrl,
        weatherLonCtrl,
        latestVerCtrl,
      ]);
    }
  }
}
