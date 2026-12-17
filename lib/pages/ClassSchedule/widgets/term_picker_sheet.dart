import 'package:cqut_helper/model/class_schedule_model.dart';
import 'package:cqut_helper/widgets/app_select_field.dart';
import 'package:material_ui/material_ui.dart';

void showTermPicker({
  required BuildContext context,
  required ScheduleData? currentScheduleData,
  required String? actualCurrentTermStr,
  required Function(String) onTermSelected,
}) {
  final terms = currentScheduleData?.yearTermList;
  if (terms == null) return;
  showAppSelectOptions(
    context: context,
    title: '选择学期',
    value: currentScheduleData?.yearTerm,
    revealSelection: true,
    options: [
      for (final term in terms)
        AppSelectOption(
          value: term,
          label: term,
          description: term == actualCurrentTermStr ? '当前学期' : null,
          icon: Icons.calendar_month_outlined,
        ),
    ],
    onSelected: (term) {
      if (term != null) onTermSelected(term);
    },
  );
}
