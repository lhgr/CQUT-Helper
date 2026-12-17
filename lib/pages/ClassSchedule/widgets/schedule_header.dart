import 'package:material_ui/material_ui.dart';

import 'package:cqut_helper/model/academic_calendar_model.dart';
import 'package:cqut_helper/model/class_schedule_model.dart';
import 'package:cqut_helper/utils/academic_calendar_resolver.dart';
import 'package:cqut_helper/utils/schedule_date.dart';
import 'package:cqut_helper/theme/schedule_grid_line_theme.dart';

class ScheduleHeader extends StatelessWidget {
  static const double dayHorizontalPadding = 4;

  static Size _measureText(
    BuildContext context,
    String text,
    TextStyle? style,
  ) {
    final defaults = DefaultTextStyle.of(context);
    final resolved = defaults.style.merge(style);
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: MediaQuery.boldTextOf(context)
            ? resolved.copyWith(fontWeight: FontWeight.bold)
            : resolved,
      ),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      locale: Localizations.maybeLocaleOf(context),
      textHeightBehavior: defaults.textHeightBehavior,
    )..layout();
    final size = painter.size;
    painter.dispose();
    return size;
  }

  static double minimumDayWidth(
    BuildContext context, {
    required ScheduleData scheduleData,
    required DateTime reference,
    bool showWeekend = true,
    Map<String, AcademicCalendarResolvedDay> resolvedDays = const {},
  }) {
    final theme = Theme.of(context).textTheme;
    final days = scheduleData.weekDayList ?? const <WeekDayItem>[];
    var result = 0.0;
    for (final day in showWeekend ? days : days.take(5)) {
      final date = ScheduleDate.tryParseWeekDate(
        day.weekDate,
        reference: reference,
      );
      final weekdayWidth = _measureText(
        context,
        _weekdayLabel(day, date),
        theme.bodySmall?.copyWith(fontWeight: FontWeight.bold),
      ).width;
      var dateWidth = _measureText(
        context,
        day.weekDate ?? '',
        theme.labelSmall?.copyWith(fontSize: 10),
      ).width;
      final resolved = date == null
          ? null
          : resolvedDays[academicCalendarDateKey(date)];
      final marker = resolved?.isHoliday == true
          ? '休'
          : resolved?.isTeachingDay == true
          ? '调'
          : null;
      if (marker != null) {
        dateWidth +=
            3 +
            _measureText(
              context,
              marker,
              theme.labelSmall?.copyWith(
                fontSize: 9,
                fontWeight: FontWeight.bold,
              ),
            ).width;
      }
      final width =
          (weekdayWidth > dateWidth ? weekdayWidth : dateWidth) +
          dayHorizontalPadding * 2;
      if (width > result) result = width;
    }
    return result.ceilToDouble();
  }

  static String _weekdayLabel(WeekDayItem day, DateTime? date) =>
      ScheduleDate.weekdayLabel(
        day.weekDay,
        fallback: ScheduleDate.weekdayLabel(date?.weekday.toString()),
      );

  final ScheduleData scheduleData;
  final DateTime todayDate;
  final double height;
  final double timeColumnWidth;
  final bool showWeekend;
  final bool showGridLines;
  final double gridLineOpacity;
  final bool transparentBackground;
  final Map<String, AcademicCalendarResolvedDay> resolvedDays;

  const ScheduleHeader({
    super.key,
    required this.scheduleData,
    required this.todayDate,
    this.height = 50.0,
    this.timeColumnWidth = 30.0,
    this.showWeekend = true,
    this.showGridLines = true,
    this.gridLineOpacity = 0.2,
    this.transparentBackground = false,
    this.resolvedDays = const <String, AcademicCalendarResolvedDay>{},
  });

  @override
  Widget build(BuildContext context) {
    final weekDayListAll = scheduleData.weekDayList ?? [];
    final weekDayList = showWeekend ? weekDayListAll : weekDayListAll.take(5);
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final secondaryInk = transparentBackground
        ? colorScheme.onSurface
        : colorScheme.onSurfaceVariant;
    final todayInk = transparentBackground
        ? colorScheme.onSurface
        : colorScheme.onPrimaryContainer;
    final weekdayStyle = textTheme.bodySmall;
    final dateStyle = textTheme.labelSmall?.copyWith(fontSize: 10);
    final markerStyle = textTheme.labelSmall?.copyWith(fontSize: 9);
    final monthStyle = textTheme.labelSmall?.copyWith(
      color: transparentBackground ? secondaryInk : colorScheme.primary,
      fontWeight: FontWeight.bold,
    );

    double textHeight(String text, TextStyle? style) {
      return _measureText(context, text, style).height;
    }

    final weekdayHeight = textHeight('周一', weekdayStyle);
    final dateHeight = textHeight('00/00', dateStyle);
    final markerHeight = textHeight('休', markerStyle);
    final monthHeight = textHeight('${scheduleData.nowMonth}\n月', monthStyle);
    final requiredHeight =
        [
          weekdayHeight +
              2 +
              (dateHeight > markerHeight ? dateHeight : markerHeight),
          monthHeight,
        ].reduce((a, b) => a > b ? a : b) +
        (showGridLines ? 1 : 0);
    final headerHeight = height > requiredHeight ? height : requiredHeight;

    return Container(
      height: headerHeight,
      decoration: BoxDecoration(
        color: transparentBackground ? Colors.transparent : colorScheme.surface,
        border: showGridLines
            ? Border(
                bottom: BorderSide(
                  color: scheduleGridLineColor(context, gridLineOpacity),
                  width: 1,
                ),
              )
            : null,
      ),
      child: Row(
        children: [
          SizedBox(
            width: timeColumnWidth,
            child: Center(
              child: Text(
                "${scheduleData.nowMonth}\n月",
                textAlign: TextAlign.center,
                style: monthStyle,
              ),
            ),
          ),
          Expanded(
            child: Row(
              children: weekDayList.map((day) {
                final date = ScheduleDate.tryParseWeekDate(
                  day.weekDate,
                  reference: todayDate,
                );
                final isToday =
                    date != null &&
                    date.year == todayDate.year &&
                    date.month == todayDate.month &&
                    date.day == todayDate.day;
                final resolved = date == null
                    ? null
                    : resolvedDays[academicCalendarDateKey(date)];
                final marker = resolved?.isHoliday == true
                    ? '休'
                    : resolved?.isTeachingDay == true
                    ? '调'
                    : null;
                return Expanded(
                  child: Container(
                    decoration: isToday
                        ? BoxDecoration(
                            color: transparentBackground
                                ? colorScheme.primaryContainer.withAlpha(110)
                                : colorScheme.primaryContainer,
                            borderRadius: BorderRadius.vertical(
                              top: Radius.circular(8),
                            ),
                          )
                        : null,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: dayHorizontalPadding,
                      ),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Text(
                            _weekdayLabel(day, date),
                            style: Theme.of(context).textTheme.bodySmall
                                ?.copyWith(
                                  fontWeight: isToday
                                      ? FontWeight.bold
                                      : FontWeight.normal,
                                  color: isToday
                                      ? todayInk
                                      : colorScheme.onSurface,
                                ),
                          ),
                          SizedBox(height: 2),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                day.weekDate ?? "",
                                style: Theme.of(context).textTheme.labelSmall
                                    ?.copyWith(
                                      fontSize: 10,
                                      color: isToday ? todayInk : secondaryInk,
                                    ),
                              ),
                              if (marker != null) ...[
                                const SizedBox(width: 3),
                                Text(
                                  marker,
                                  style: Theme.of(context).textTheme.labelSmall
                                      ?.copyWith(
                                        fontSize: 9,
                                        fontWeight: FontWeight.bold,
                                        color: isToday
                                            ? todayInk
                                            : transparentBackground
                                            ? secondaryInk
                                            : resolved?.isHoliday == true
                                            ? colorScheme.error
                                            : colorScheme.primary,
                                      ),
                                ),
                              ],
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              }).toList(),
            ),
          ),
        ],
      ),
    );
  }
}
