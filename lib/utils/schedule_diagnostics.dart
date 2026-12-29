import 'dart:convert';

import '../model/class_schedule_model.dart';
import 'app_logger.dart';

/// Compare the data available to the page, retaining only the comparison and
/// counts in diagnostics.
void recordScheduleDataCompared(ScheduleData? before, ScheduleData after) {
  final sameWeek =
      before != null &&
      before.yearTerm == after.yearTerm &&
      before.weekNum == after.weekNum;
  final changed =
      sameWeek && jsonEncode(before.toJson()) != jsonEncode(after.toJson());
  AppLogger.I.step(
    'schedule.dataCompared',
    outcome: sameWeek ? 'succeeded' : 'skipped',
    reason: sameWeek ? null : 'no_comparable_visible_week',
    fields: {
      'data_source': 'network',
      'week': after.weekNum,
      'count': after.eventList?.length ?? 0,
      if (sameWeek) 'changed': changed,
    },
  );
}
