import 'package:cqut_helper/manager/schedule_settings_manager.dart';
import 'package:cqut_helper/utils/app_logger.dart';
import 'package:material_ui/material_ui.dart';

extension ScheduleWeekendModePresentation on ScheduleWeekendMode {
  String get label => switch (this) {
    ScheduleWeekendMode.automatic => '自动',
    ScheduleWeekendMode.alwaysShow => '始终显示',
    ScheduleWeekendMode.alwaysHide => '始终隐藏',
  };
}

extension ScheduleDisplayOptionPresentation on ScheduleDisplayOption {
  String get label => switch (this) {
    ScheduleDisplayOption.periodTime => '节次时间',
    ScheduleDisplayOption.location => '上课地点',
    ScheduleDisplayOption.teacher => '授课老师',
    ScheduleDisplayOption.trimCampus => '移除地点前的校区标识',
  };

  IconData get icon => switch (this) {
    ScheduleDisplayOption.periodTime => Icons.schedule_rounded,
    ScheduleDisplayOption.location => Icons.place_outlined,
    ScheduleDisplayOption.teacher => Icons.person_outline_rounded,
    ScheduleDisplayOption.trimCampus => Icons.location_city_outlined,
  };
}

Future<String?> chooseScheduleWeekendMode(
  BuildContext context,
  ScheduleSettingsManager manager,
) async {
  final currentMode = manager.weekendMode;
  final mode = await showDialog<ScheduleWeekendMode>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('周末'),
      scrollable: true,
      contentPadding: const EdgeInsets.fromLTRB(12, 12, 12, 16),
      content: RadioGroup<ScheduleWeekendMode>(
        groupValue: currentMode,
        onChanged: (value) => Navigator.of(dialogContext).pop(value),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final option in ScheduleWeekendMode.values)
              RadioListTile<ScheduleWeekendMode>(
                value: option,
                title: Text(option.label),
                subtitle: option == ScheduleWeekendMode.automatic
                    ? const Text('周末有课或考试时显示')
                    : null,
              ),
          ],
        ),
      ),
    ),
  );
  if (mode == null || mode == currentMode) return null;
  return _saveDisplaySetting(() => manager.setWeekendMode(mode));
}

Future<String?> saveScheduleDisplayOption(
  ScheduleSettingsManager manager,
  ScheduleDisplayOption option,
  bool enabled,
) => _saveDisplaySetting(() => manager.setDisplayOption(option, enabled));

Future<String?> _saveDisplaySetting(Future<void> Function() save) async {
  try {
    await save();
    return null;
  } catch (error, stackTrace) {
    AppLogger.I.logOperationFailure(
      'ScheduleSettings',
      'save display option failed',
      error: error,
      stackTrace: stackTrace,
    );
    return '课表显示设置保存失败，请重试';
  }
}

class ScheduleDisplayError extends StatelessWidget {
  const ScheduleDisplayError({super.key, required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
      child: Semantics(
        liveRegion: true,
        child: Text(
          message,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.error,
          ),
        ),
      ),
    );
  }
}
