import 'dart:math' as math;

import 'package:cqut_helper/manager/schedule_settings_manager.dart';
import 'package:cqut_helper/model/academic_calendar_model.dart';
import 'package:cqut_helper/model/class_schedule_model.dart';
import 'package:cqut_helper/pages/ClassSchedule/widgets/schedule_course_grid.dart';
import 'package:cqut_helper/pages/ClassSchedule/widgets/schedule_header.dart';
import 'package:cqut_helper/pages/ClassSchedule/widgets/schedule_time_column.dart';
import 'package:cqut_helper/theme/schedule_course_card_theme.dart';
import 'package:cqut_helper/utils/academic_calendar_resolver.dart';
import 'package:cqut_helper/utils/schedule_date.dart';
import 'package:cqut_helper/utils/exam_schedule_projection.dart';
import 'package:cqut_helper/model/exam_model.dart';
import 'package:cqut_helper/pages/Exams/exams_page.dart';
import 'package:material_ui/material_ui.dart';

class SchedulePageView extends StatefulWidget {
  final PageController? pageController;
  final ValueChanged<int> onPageChanged;
  final ValueChanged<bool> onScrollActivityChanged;
  final List<String> weekList;
  final Map<int, ScheduleData> weekCache;
  final Set<int> failedWeeks;
  final ValueChanged<String>? onRetryWeek;
  final DateTime todayDate;
  final ScheduleWeekendMode weekendMode;
  final bool weekendNoticeDismissed;
  final VoidCallback onDismissWeekendNotice;
  final AcademicCalendarSnapshot? academicCalendar;
  final Function(String) onBoundaryMessage;
  final int currentWeekIndex;
  final List<CampusTimeInfo>? timeInfoList;
  final bool showTimeLabels;
  final List<ExamRecord> exams;
  final VoidCallback? onRestoreExamTimeAxis;
  final ScheduleLayoutSettings layoutSettings;
  final CourseDetailEventsResolver? resolveCourseDetailEvents;
  final Future<void> Function(EventItem event) onEditCourse;
  final Future<void> Function(EventItem event) onDeleteCourse;

  static const double _headerHeight = 50.0;
  static const double _timeColumnWidth =
      35.0; // Increased width for time labels

  const SchedulePageView({
    super.key,
    required this.pageController,
    required this.onPageChanged,
    required this.onScrollActivityChanged,
    required this.weekList,
    required this.weekCache,
    this.failedWeeks = const {},
    this.onRetryWeek,
    required this.todayDate,
    required this.weekendMode,
    required this.weekendNoticeDismissed,
    required this.onDismissWeekendNotice,
    this.academicCalendar,
    required this.onBoundaryMessage,
    required this.currentWeekIndex,
    this.timeInfoList,
    this.showTimeLabels = true,
    this.exams = const [],
    this.onRestoreExamTimeAxis,
    this.layoutSettings = const ScheduleLayoutSettings(),
    this.resolveCourseDetailEvents,
    required this.onEditCourse,
    required this.onDeleteCourse,
  });

  @override
  State<SchedulePageView> createState() => _SchedulePageViewState();
}

class _SchedulePageViewState extends State<SchedulePageView> {
  @override
  Widget build(BuildContext context) {
    final cardTheme =
        Theme.of(context).extension<ScheduleCourseCardTheme>() ??
        (Theme.of(context).brightness == Brightness.dark
            ? ScheduleCourseCardTheme.dark()
            : ScheduleCourseCardTheme.light());

    final scheduleIndex = academicCalendarScheduleIndex(
      widget.weekCache.values,
    );

    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (notification.depth != 0) return false;
        if (notification is ScrollStartNotification) {
          widget.onScrollActivityChanged(true);
        } else if (notification is ScrollEndNotification) {
          widget.onScrollActivityChanged(false);
        }
        if (notification is OverscrollNotification) {
          if (notification.overscroll < 0) {
            if (widget.currentWeekIndex == 0) {
              widget.onBoundaryMessage("已经是第一周了");
            }
          } else if (notification.overscroll > 0) {
            if (widget.currentWeekIndex == widget.weekList.length - 1) {
              widget.onBoundaryMessage("已经是最后一周了");
            }
          }
        }
        return false;
      },
      child: PageView.builder(
        controller: widget.pageController,
        onPageChanged: widget.onPageChanged,
        itemCount: widget.weekList.length,
        itemBuilder: (context, index) {
          final weekStr = widget.weekList[index];
          final weekNum = int.tryParse(weekStr) ?? 0;
          final data = widget.weekCache[weekNum];

          if (data == null) {
            if (widget.failedWeeks.contains(weekNum)) {
              return Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.cloud_off_outlined),
                      const SizedBox(height: 12),
                      Text('第$weekStr周加载失败'),
                      const SizedBox(height: 12),
                      OutlinedButton.icon(
                        onPressed: widget.onRetryWeek == null
                            ? null
                            : () => widget.onRetryWeek!(weekStr),
                        icon: const Icon(Icons.refresh),
                        label: const Text('重试'),
                      ),
                    ],
                  ),
                ),
              );
            }
            return const Center(child: CircularProgressIndicator());
          }

          return RepaintBoundary(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final resolved = _resolveWeek(data, scheduleIndex);
                final displayWeekdays = <EventItem, int>{};
                final displaySources = <EventItem, EventItem>{};
                final disabledDisplayEvents = <EventItem>{};
                final resolvedEvents = resolved.isEmpty
                    ? (data.eventList ?? const <EventItem>[])
                    : [
                        for (final day in resolved.values)
                          for (final item in day.events)
                            _copyForDisplay(
                              item,
                              day.actualDate.weekday,
                              displayWeekdays,
                              displaySources,
                              disabledDisplayEvents,
                              disabled: day.isHoliday,
                            ),
                      ];
                final activeWeekendDays = resolved.values.where(
                  (day) =>
                      !day.isHoliday &&
                      day.actualDate.weekday >= DateTime.saturday,
                );
                final hasWeekendMakeup = activeWeekendDays.any(
                  (day) => day.events.any((event) => event.isMapped),
                );
                final hasWeekendCourses = resolved.isEmpty
                    ? resolvedEvents.any(
                        (event) =>
                            _isWeekend(int.tryParse(event.weekDay ?? '')),
                      )
                    : activeWeekendDays.any(
                        (day) => day.events.any((event) => !event.isMapped),
                      );
                final weekExams = examsInScheduleWeek(data, widget.exams);
                final hasWeekendExams = weekExams.any(
                  (exam) => _isWeekend(exam.schoolStartAt!.weekday),
                );
                final effectiveShowWeekend = widget.weekendMode.showsWeekend(
                  hasWeekendSchedule:
                      hasWeekendCourses || hasWeekendMakeup || hasWeekendExams,
                );
                final axis = ExamTimeAxis.tryCreate(
                  widget.timeInfoList,
                  sessionHeight: widget.layoutSettings.gridCellHeight,
                );
                final examProjections = axis == null
                    ? <ExamProjection>[]
                    : [
                        for (final exam in weekExams)
                          if (effectiveShowWeekend ||
                              !_isWeekend(exam.schoolStartAt!.weekday))
                            axis.project(exam, exam.schoolStartAt!.weekday),
                      ];
                final baseDayCount = effectiveShowWeekend ? 7 : 5;
                final minimumDayWidth = ScheduleHeader.minimumDayWidth(
                  context,
                  scheduleData: data,
                  reference: widget.todayDate,
                  showWeekend: effectiveShowWeekend,
                  resolvedDays: resolved,
                );
                final gridWidth = math.max(
                  math.max(
                        widget.layoutSettings.gridCellWidth,
                        math.max(
                          minimumDayWidth,
                          ScheduleCourseGrid.minimumDayWidth(
                            context,
                            events: resolvedEvents,
                            exams: examProjections,
                            sessionHeight: widget.layoutSettings.gridCellHeight,
                            displayWeekdays: displayWeekdays,
                            textScale: widget.layoutSettings.textScale,
                          ),
                        ),
                      ) *
                      baseDayCount,
                  constraints.maxWidth - SchedulePageView._timeColumnWidth,
                );
                final contentWidth =
                    SchedulePageView._timeColumnWidth + gridWidth;

                final showCourseNotice =
                    !widget.weekendNoticeDismissed &&
                    (hasWeekendCourses || hasWeekendMakeup);
                final weekendReasons = <String>[
                  if (showCourseNotice && hasWeekendCourses) '课程',
                  if (showCourseNotice && hasWeekendMakeup) '补课',
                  if (hasWeekendExams) '考试',
                ];
                final notices = <Widget>[
                  if (widget.exams.isNotEmpty &&
                      scheduleExamWeekStart(data) == null)
                    _buildNotice(
                      context,
                      '课表日期不完整，考试暂未显示在课表中',
                      actions: [_examListAction(context)],
                    ),
                  if (weekExams.isNotEmpty && axis == null)
                    _buildNotice(
                      context,
                      '作息信息不完整，考试暂未显示在课表中',
                      actions: [
                        TextButton(
                          onPressed: widget.onRestoreExamTimeAxis,
                          child: const Text('重新获取作息'),
                        ),
                        _examListAction(context),
                      ],
                    ),
                  if (widget.weekendMode == ScheduleWeekendMode.automatic &&
                      weekendReasons.isNotEmpty)
                    _buildNotice(
                      context,
                      _weekendNotice(weekendReasons),
                      onDismiss: showCourseNotice
                          ? widget.onDismissWeekendNotice
                          : null,
                    ),
                ];
                return Column(
                  children: [
                    if (notices.isNotEmpty)
                      ConstrainedBox(
                        constraints: BoxConstraints(
                          maxHeight: constraints.maxHeight * 0.5,
                        ),
                        child: Scrollbar(
                          child: SingleChildScrollView(
                            child: Column(children: notices),
                          ),
                        ),
                      ),
                    Expanded(
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: SizedBox(
                          width: contentWidth,
                          child: Column(
                            children: [
                              ScheduleHeader(
                                scheduleData: data,
                                todayDate: widget.todayDate,
                                height: SchedulePageView._headerHeight,
                                timeColumnWidth:
                                    SchedulePageView._timeColumnWidth,
                                showWeekend: effectiveShowWeekend,
                                resolvedDays: resolved,
                                showGridLines:
                                    widget.layoutSettings.showGridLines,
                                gridLineOpacity:
                                    widget.layoutSettings.gridLineOpacity,
                                transparentBackground:
                                    widget.layoutSettings.backgroundImagePath !=
                                    null,
                              ),
                              Expanded(
                                child: SingleChildScrollView(
                                  child: Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      ScheduleTimeColumn(
                                        width:
                                            SchedulePageView._timeColumnWidth,
                                        sessionHeight: widget
                                            .layoutSettings
                                            .gridCellHeight,
                                        timeInfoList: widget.showTimeLabels
                                            ? widget.timeInfoList
                                            : null,
                                        showGridLines:
                                            widget.layoutSettings.showGridLines,
                                        gridLineOpacity: widget
                                            .layoutSettings
                                            .gridLineOpacity,
                                        transparentBackground:
                                            widget
                                                .layoutSettings
                                                .backgroundImagePath !=
                                            null,
                                      ),
                                      SizedBox(
                                        width: gridWidth,
                                        child: ScheduleCourseGrid(
                                          events: resolvedEvents,
                                          exams: examProjections,
                                          displayWeekdays: displayWeekdays,
                                          disabledEvents: disabledDisplayEvents,
                                          yearTerm: data.yearTerm ?? '',
                                          sessionHeight: widget
                                              .layoutSettings
                                              .gridCellHeight,
                                          showWeekend: effectiveShowWeekend,
                                          showGridLines: widget
                                              .layoutSettings
                                              .showGridLines,
                                          gridLineOpacity: widget
                                              .layoutSettings
                                              .gridLineOpacity,
                                          hideLocation: widget
                                              .layoutSettings
                                              .hideLocation,
                                          hideTeacher:
                                              widget.layoutSettings.hideTeacher,
                                          removeCampusPrefix: widget
                                              .layoutSettings
                                              .removeCampusPrefix,
                                          horizontalCenter: widget
                                              .layoutSettings
                                              .horizontalCenter,
                                          verticalCenter: widget
                                              .layoutSettings
                                              .verticalCenter,
                                          cardRadius:
                                              widget.layoutSettings.cardRadius,
                                          textScale:
                                              widget.layoutSettings.textScale,
                                          cardOpacity:
                                              widget.layoutSettings.cardOpacity,
                                          backgroundColors:
                                              cardTheme.backgrounds,
                                          borderColors: cardTheme.borders,
                                          titleColors: cardTheme.titleColors,
                                          descriptionColors:
                                              cardTheme.descriptionColors,
                                          buttonColors: cardTheme.buttonColors,
                                          resolveCourseDetailEvents:
                                              widget.resolveCourseDetailEvents ==
                                                  null
                                              ? null
                                              : (event) =>
                                                    widget
                                                        .resolveCourseDetailEvents!(
                                                      displaySources[event] ??
                                                          event,
                                                    ),
                                          onEditCourse: (event) =>
                                              widget.onEditCourse(
                                                displaySources[event] ?? event,
                                              ),
                                          onDeleteCourse: (event) =>
                                              widget.onDeleteCourse(
                                                displaySources[event] ?? event,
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
                      ),
                    ),
                  ],
                );
              },
            ),
          );
        },
      ),
    );
  }

  static bool _isWeekend(int? weekday) =>
      weekday == DateTime.saturday || weekday == DateTime.sunday;

  static String _weekendNotice(List<String> reasons) {
    if (reasons.length == 1 && reasons.single == '考试') {
      return '本周有周末考试，已临时显示周末';
    }
    final arrangements = reasons.length == 1
        ? reasons.single
        : '${reasons.take(reasons.length - 1).join('、')}和${reasons.last}';
    return '本周有周末$arrangements，已临时显示周末课表';
  }

  Widget _examListAction(BuildContext context) => TextButton(
    onPressed: () =>
        Navigator.of(context)
            .push(MaterialPageRoute<void>(builder: (_) => const ExamsPage())),
    child: const Text('查看考试'),
  );

  Widget _buildNotice(
    BuildContext context,
    String message, {
    List<Widget> actions = const [],
    VoidCallback? onDismiss,
  }) => Container(
    width: double.infinity,
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
    color: Theme.of(context).colorScheme.primaryContainer.withAlpha(150),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(message, style: Theme.of(context).textTheme.labelSmall),
              if (actions.isNotEmpty)
                Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: actions,
                ),
            ],
          ),
        ),
        if (onDismiss != null)
          IconButton(
            onPressed: onDismiss,
            icon: const Icon(Icons.close, size: 20),
            tooltip: '关闭周末课程和补课提示',
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints.tightFor(width: 48, height: 48),
          ),
      ],
    ),
  );

  EventItem _copyForDisplay(
    AcademicCalendarResolvedEvent resolved,
    int actualWeekday,
    Map<EventItem, int> displayWeekdays,
    Map<EventItem, EventItem> displaySources,
    Set<EventItem> disabledDisplayEvents, {
    required bool disabled,
  }) {
    if (!resolved.isMapped) {
      displayWeekdays[resolved.event] = actualWeekday;
      if (disabled) disabledDisplayEvents.add(resolved.event);
      return resolved.event;
    }
    final originalNote = (resolved.event.note ?? '').trim();
    final mappingNote = '调休：原${academicCalendarDateKey(resolved.sourceDate)}课程';
    final copy = EventItem.fromJson({
      ...resolved.event.toJson(),
      'weekDay': actualWeekday.toString(),
      'note': [
        if (originalNote.isNotEmpty) originalNote,
        mappingNote,
      ].join(' · '),
    });
    displayWeekdays[copy] = actualWeekday;
    displaySources[copy] = resolved.event;
    if (disabled) disabledDisplayEvents.add(copy);
    return copy;
  }

  Map<String, AcademicCalendarResolvedDay> _resolveWeek(
    ScheduleData data,
    Map<DateTime, ScheduleData> scheduleIndex,
  ) {
    final days = data.weekDayList ?? const <WeekDayItem>[];
    final schedules = widget.weekCache.values;
    final result = <String, AcademicCalendarResolvedDay>{};
    for (final item in days) {
      final date = ScheduleDate.tryParseWeekDate(item.weekDate);
      if (date == null) continue;
      final resolved = resolveAcademicCalendarDay(
        actualDate: date,
        schedules: schedules,
        scheduleIndex: scheduleIndex,
        calendar: widget.academicCalendar,
        includeHolidayEvents: true,
      );
      result[academicCalendarDateKey(date)] = resolved;
    }
    return result;
  }
}
