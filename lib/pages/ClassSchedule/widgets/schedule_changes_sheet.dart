import 'package:material_ui/material_ui.dart';
import 'package:cqut_helper/model/class_schedule_model.dart';
import 'package:cqut_helper/model/schedule_week_change.dart';
import 'package:cqut_helper/theme/app_theme.dart';
import 'package:cqut_helper/widgets/app_group.dart';

void showScheduleChangesSheet({
  required BuildContext context,
  required List<ScheduleWeekChange> changes,
  required Function(String) onJumpToWeek,
  required ScheduleData? currentScheduleData,
  required List<String>? weekList,
}) {
  String labelForWeek(String week) {
    final currentWeek = currentScheduleData?.weekNum;
    if (currentWeek != null && week == currentWeek) return '本周';
    if (weekList != null &&
        currentWeek != null &&
        weekList.indexOf(week) == weekList.indexOf(currentWeek) + 1) {
      return '下周';
    }
    return '第$week周';
  }

  showModalBottomSheet(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    backgroundColor: AppTheme.pageBackground(context),
    builder: (context) {
      return SafeArea(
        child: SizedBox(
          height: MediaQuery.of(context).size.height * 0.6,
          child: ListView.separated(
            padding: AppTheme.pagePadding,
            itemCount: changes.length,
            separatorBuilder: (_, _) =>
                const SizedBox(height: AppTheme.groupSpacing),
            itemBuilder: (context, index) {
              final c = changes[index];
              final title = '${labelForWeek(c.weekNum)}变更';
              final lines = c.lines.isEmpty
                  ? const ['课表有更新（无法解析具体变更）']
                  : c.lines;

              return AppGroupSurface(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const AppGroupIcon(icon: Icons.event_repeat_outlined),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(
                              title,
                              style: Theme.of(context).textTheme.titleMedium
                                  ?.copyWith(fontWeight: FontWeight.bold),
                            ),
                          ),
                          TextButton(
                            onPressed: () {
                              Navigator.pop(context);
                              onJumpToWeek(c.weekNum);
                            },
                            child: const Text('跳转'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      ...lines.map(
                        (t) => Padding(
                          padding: const EdgeInsets.symmetric(vertical: 2),
                          child: Text('· $t'),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      );
    },
  );
}
