import 'dart:math' as math;

import 'package:cqut_helper/manager/schedule_settings_manager.dart';
import 'package:cqut_helper/model/class_schedule_model.dart';
import 'package:cqut_helper/pages/ClassSchedule/widgets/schedule_background.dart';
import 'package:cqut_helper/pages/ClassSchedule/widgets/schedule_course_card.dart';
import 'package:cqut_helper/pages/ClassSchedule/widgets/schedule_header.dart';
import 'package:cqut_helper/theme/app_theme_catalog.dart';
import 'package:cqut_helper/theme/schedule_course_card_theme.dart';
import 'package:cqut_helper/theme/schedule_grid_line_theme.dart';
import 'package:material_ui/material_ui.dart';

class ScheduleLayoutPreview extends StatelessWidget {
  final ScheduleLayoutSettings settings;
  final ScheduleWeekendMode weekendMode;
  final bool timeInfoEnabled;

  const ScheduleLayoutPreview({
    super.key,
    required this.settings,
    required this.weekendMode,
    required this.timeInfoEnabled,
  });

  static const _timeWidth = 34.0;
  static const _headerHeight = 38.0;
  static const _sessionCount = 6;

  @override
  Widget build(BuildContext context) {
    final backgroundFile = ScheduleBackground.imageFile(settings);
    final appTheme = Theme.of(context);
    final brightness = settings.resolveBrightness(
      appBrightness: appTheme.brightness,
      hasBackground: backgroundFile != null,
    );
    return Theme(
      data: scheduleInterfaceTheme(context, brightness),
      child: Builder(
        builder: (context) {
          final cardTheme = Theme.of(context)
              .extension<ScheduleCourseCardTheme>()!;
          final showWeekend = weekendMode.showsWeekend(
            hasWeekendSchedule: _PreviewGrid._cards.any(
              (card) => card.day >= DateTime.saturday,
            ),
          );
          final dayCount = showWeekend ? 7 : 5;
          final previewWeek = ScheduleData(
            nowMonth: '9',
            weekDayList: [
              for (var i = 0; i < 7; i++)
                WeekDayItem(
                  weekDay: '${i + 1}',
                  weekDate: '09-${(i + 7).toString().padLeft(2, '0')}',
                ),
            ],
          );
          final reference = DateTime(2026, 9, 7);
          return LayoutBuilder(
            builder: (context, constraints) {
              final gridWidth = math.max(
                math.max(
                      settings.gridCellWidth,
                      ScheduleHeader.minimumDayWidth(
                        context,
                        scheduleData: previewWeek,
                        reference: reference,
                        showWeekend: showWeekend,
                      ),
                    ) *
                    dayCount,
                constraints.maxWidth - _timeWidth,
              );
              return DecoratedBox(
                decoration: BoxDecoration(
                  border: Border.all(
                    color: Theme.of(context).colorScheme.outlineVariant,
                  ),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(15),
                  child: SizedBox(
                    height: 310,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        ScheduleBackground(settings: settings),
                        Padding(
                          padding: const EdgeInsets.only(
                            bottom: _PreviewBottomBar.height,
                          ),
                          child: SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: SizedBox(
                              width: _timeWidth + gridWidth,
                              child: Column(
                                children: [
                                  ScheduleHeader(
                                    key: const ValueKey(
                                      'schedule-layout-preview-header',
                                    ),
                                    scheduleData: previewWeek,
                                    todayDate: reference,
                                    height: _headerHeight,
                                    timeColumnWidth: _timeWidth,
                                    showWeekend: showWeekend,
                                    showGridLines: settings.showGridLines,
                                    gridLineOpacity: settings.gridLineOpacity,
                                    transparentBackground:
                                        backgroundFile != null,
                                  ),
                                  Expanded(
                                    child: SingleChildScrollView(
                                      child: SizedBox(
                                        height:
                                            settings.gridCellHeight *
                                            _sessionCount,
                                        child: Row(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            _PreviewTimeColumn(
                                              rowHeight:
                                                  settings.gridCellHeight,
                                              showTimes: timeInfoEnabled,
                                              showGridLines:
                                                  settings.showGridLines,
                                              gridLineOpacity:
                                                  settings.gridLineOpacity,
                                              transparentBackground:
                                                  backgroundFile != null,
                                            ),
                                            SizedBox(
                                              width: gridWidth,
                                              child: _PreviewGrid(
                                                settings: settings,
                                                dayCount: dayCount,
                                                gridWidth: gridWidth,
                                                cardTheme: cardTheme,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: 0,
                          child: _PreviewBottomBar(
                            transparentBackground: backgroundFile != null,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }
}

class _PreviewTimeColumn extends StatelessWidget {
  final double rowHeight;
  final bool showTimes;
  final bool showGridLines;
  final double gridLineOpacity;
  final bool transparentBackground;

  const _PreviewTimeColumn({
    required this.rowHeight,
    required this.showTimes,
    required this.showGridLines,
    required this.gridLineOpacity,
    required this.transparentBackground,
  });

  @override
  Widget build(BuildContext context) {
    final borderColor = scheduleGridLineColor(context, gridLineOpacity);
    return Container(
      key: const ValueKey('schedule-layout-preview-time-column'),
      width: ScheduleLayoutPreview._timeWidth,
      color: transparentBackground
          ? Colors.transparent
          : Theme.of(context).colorScheme.surface,
      child: Column(
        children: List.generate(
          ScheduleLayoutPreview._sessionCount,
          (index) => Container(
            height: rowHeight,
            decoration: showGridLines
                ? BoxDecoration(
                    border: Border(
                      right: BorderSide(color: borderColor, width: .5),
                      bottom: BorderSide(color: borderColor, width: .5),
                    ),
                  )
                : null,
            child: Center(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (showTimes)
                      Text(
                        '${8 + index}:00',
                        style: const TextStyle(fontSize: 7),
                      ),
                    Text('${index + 1}', style: const TextStyle(fontSize: 10)),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _PreviewBottomBar extends StatelessWidget {
  static const height = 40.0;
  final bool transparentBackground;

  const _PreviewBottomBar({required this.transparentBackground});

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final backgroundColor = transparentBackground
        ? Colors.transparent
        : colorScheme.surfaceContainer;
    return Container(
      key: const ValueKey('schedule-layout-preview-bottom-bar'),
      height: height,
      decoration: BoxDecoration(
        color: backgroundColor,
        border: transparentBackground
            ? null
            : Border(
                top: BorderSide(
                  color: colorScheme.outlineVariant.withAlpha(120),
                ),
              ),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          Icon(
            Icons.today_outlined,
            size: 16,
            color: colorScheme.onSurfaceVariant,
          ),
          DecoratedBox(
            decoration: ShapeDecoration(
              shape: const StadiumBorder(),
              color: colorScheme.secondaryContainer,
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              child: Icon(
                Icons.calendar_view_week_rounded,
                size: 16,
                color: colorScheme.onSecondaryContainer,
              ),
            ),
          ),
          Icon(
            Icons.person_outline,
            size: 16,
            color: colorScheme.onSurfaceVariant,
          ),
        ],
      ),
    );
  }
}

class _PreviewGrid extends StatelessWidget {
  final ScheduleLayoutSettings settings;
  final int dayCount;
  final double gridWidth;
  final ScheduleCourseCardTheme cardTheme;

  const _PreviewGrid({
    required this.settings,
    required this.dayCount,
    required this.gridWidth,
    required this.cardTheme,
  });

  static final _cards = <_PreviewCardSpec>[
    _PreviewCardSpec(
      day: 1,
      start: 1,
      duration: 2,
      color: 0,
      event: EventItem(
        eventName: '高等数学',
        address: '花溪校区 博园201',
        memberName: '张老师',
      ),
    ),
    _PreviewCardSpec(
      day: 3,
      start: 2,
      duration: 3,
      color: 2,
      event: EventItem(
        eventName: '程序设计基础',
        address: '两江校区·弘远楼A103',
        memberName: '李老师',
      ),
    ),
    _PreviewCardSpec(
      day: 5,
      start: 4,
      duration: 2,
      color: 3,
      event: EventItem(eventName: '大学英语', address: '明理楼301', memberName: '王老师'),
    ),
    _PreviewCardSpec(
      day: 6,
      start: 1,
      duration: 2,
      color: 5,
      event: EventItem(eventName: '创新实践', address: '实验中心', memberName: '陈老师'),
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final dayWidth = gridWidth / dayCount;
    final borderColor = scheduleGridLineColor(
      context,
      settings.gridLineOpacity,
    );
    return Stack(
      children: [
        if (settings.showGridLines)
          ...List.generate(
            ScheduleLayoutPreview._sessionCount,
            (index) => Positioned(
              top: index * settings.gridCellHeight,
              left: 0,
              right: 0,
              height: settings.gridCellHeight,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  border: Border(
                    bottom: BorderSide(color: borderColor, width: .5),
                  ),
                ),
              ),
            ),
          ),
        if (settings.showGridLines)
          ...List.generate(
            dayCount,
            (index) => Positioned(
              left: index * dayWidth,
              top: 0,
              bottom: 0,
              width: dayWidth,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  border: Border(
                    right: BorderSide(color: borderColor, width: .5),
                  ),
                ),
              ),
            ),
          ),
        ..._cards.where((card) => card.day <= dayCount).map((card) {
          final index = card.color % cardTheme.backgrounds.length;
          return Positioned(
            left: (card.day - 1) * dayWidth + 1,
            top: (card.start - 1) * settings.gridCellHeight + 1,
            width: dayWidth - 2,
            height: settings.gridCellHeight * card.duration - 2,
            child: ScheduleCourseCard(
              event: card.event,
              backgroundColor: cardTheme.backgroundAt(index),
              borderColor: cardTheme.borderAt(index),
              titleColor: cardTheme.titleAt(index),
              descriptionColor: cardTheme.descriptionAt(index),
              onTap: () {},
              enableTap: false,
              hideLocation: settings.hideLocation,
              hideTeacher: settings.hideTeacher,
              removeCampusPrefix: settings.removeCampusPrefix,
              horizontalCenter: settings.horizontalCenter,
              verticalCenter: settings.verticalCenter,
              borderRadius: settings.cardRadius,
              textScale: settings.textScale,
              cardOpacity: settings.cardOpacity,
            ),
          );
        }),
      ],
    );
  }
}

class _PreviewCardSpec {
  final int day;
  final int start;
  final int duration;
  final int color;
  final EventItem event;

  const _PreviewCardSpec({
    required this.day,
    required this.start,
    required this.duration,
    required this.color,
    required this.event,
  });
}
