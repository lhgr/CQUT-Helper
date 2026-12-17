import 'package:cqut_helper/manager/course_reminder_scheduler.dart';
import 'package:cqut_helper/manager/schedule_settings_manager.dart';
import 'package:cqut_helper/utils/course_reminder_mode.dart';
import 'package:cqut_helper/utils/local_notifications.dart';

class CourseReminderSettings {
  static bool canEnable(CourseReminderPermissionStatus? status) =>
      status != null &&
      status.supported &&
      status.notificationGranted &&
      status.exactAlarmGranted;

  static String missingPermissions(CourseReminderPermissionStatus status) => [
    if (!status.notificationGranted) '通知权限',
    if (!status.exactAlarmGranted) '精确闹钟权限',
  ].join('、');

  static Future<bool> setEnabled({
    required bool enabled,
    required String userId,
    required ScheduleSettingsManager manager,
    bool requestPermissions = false,
  }) async {
    if (enabled && !canEnable(await CourseReminderMode.getStatus())) {
      if (!requestPermissions ||
          !await LocalNotifications.ensureCourseReminderPermissions() ||
          !canEnable(await CourseReminderMode.getStatus())) {
        return false;
      }
    }
    await manager.load();
    await manager.saveReminderSettings(
      remindersEnabled: enabled,
      defaultReminderMinutes: manager.defaultReminderMinutes,
      defaultReminderAtStart: manager.defaultReminderAtStart,
      courseAutoMode: manager.courseAutoMode,
    );
    await rebuild(enabled: enabled, userId: userId);
    return true;
  }

  static Future<void> rebuild({required bool enabled, required String userId}) {
    if (enabled && userId.isNotEmpty) {
      return CourseReminderScheduler.rescheduleForUser(userId);
    }
    return CourseReminderScheduler.cancelAll();
  }
}
