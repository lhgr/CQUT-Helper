import 'package:cqut_helper/model/class_schedule_model.dart';
import 'package:cqut_helper/widgets/app_select_field.dart';
import 'package:material_ui/material_ui.dart';

void showWeekPicker({
  required BuildContext context,
  required List<String> weekList,
  required ScheduleData? currentScheduleData,
  required String? actualCurrentTermStr,
  required String? actualCurrentWeekStr,
  required int currentWeekIndex,
  required Function(int) onWeekSelected,
}) {
  final inCurrentTerm =
      actualCurrentTermStr != null &&
      currentScheduleData?.yearTerm == actualCurrentTermStr;
  showAppSelectOptions(
    context: context,
    title: '选择周次',
    value: currentWeekIndex,
    revealSelection: true,
    options: [
      for (final (index, week) in weekList.indexed)
        AppSelectOption(
          value: index,
          label: '第 $week 周',
          description: inCurrentTerm && week == actualCurrentWeekStr
              ? '当前周'
              : null,
          icon: Icons.date_range_outlined,
        ),
    ],
    onSelected: onWeekSelected,
  );
}
