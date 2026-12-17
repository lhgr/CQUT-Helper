import 'dart:convert';

import 'package:cqut_helper/manager/app_backup_service.dart';
import 'package:cqut_helper/manager/schedule_settings_manager.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('备份预览只读取元数据和项目数量', () {
    final content = jsonEncode({
      'format': 'cqut-helper-backup',
      'version': 1,
      'createdAt': '2026-08-20T12:00:00.000',
      'sourceAccount': '20260001',
      'settings': {'schedule_show_weekend': true, 'theme_mode': 'dark'},
      'coursePreferences': [
        {'year_term': '2026-2027-1', 'course_key': 'course:高等数学|张老师'},
      ],
    });

    final preview = AppBackupService.preview(content);
    expect(preview.version, 1);
    expect(preview.sourceAccount, '20260001');
    expect(preview.preferenceCount, 2);
    expect(preview.coursePreferenceCount, 1);
  });

  test('拒绝非 CQUT Helper 或未来版本备份', () {
    expect(
      () => AppBackupService.preview(
        jsonEncode({'format': 'other', 'version': 1}),
      ),
      throwsFormatException,
    );
    expect(
      () => AppBackupService.preview(
        jsonEncode({'format': 'cqut-helper-backup', 'version': 99}),
      ),
      throwsFormatException,
    );
  });

  test('教务查询设置与隐私授权不会导入或导出', () async {
    final queryPrefs = {
      ScheduleSettingsManager.backgroundPollingEnabledKey: true,
      ScheduleSettingsManager.examQueryEnabledKey: true,
      ScheduleSettingsManager.noticePrivacyConsentVersionKey:
          ScheduleSettingsManager.currentNoticePrivacyConsentVersion,
      'schedule_notice_api_base_url': 'https://query.example.com',
    };
    SharedPreferences.setMockInitialValues(queryPrefs);
    final source = await SharedPreferences.getInstance();
    expect(AppBackupService.collectSettingsForTesting(source, 'source'), {
      ScheduleSettingsManager.weekendModeKey:
          ScheduleWeekendMode.automatic.name,
    });

    SharedPreferences.setMockInitialValues({});
    final target = await SharedPreferences.getInstance();
    expect(
      await AppBackupService.restoreSettingsForTesting(
        prefs: target,
        settings: queryPrefs,
        sourceAccount: 'source',
        account: 'target',
      ),
      1,
    );
    expect(target.getKeys(), {ScheduleSettingsManager.weekendModeKey});
  });

  test('课表配色与背景不透明度语义版本可完整备份恢复', () async {
    SharedPreferences.setMockInitialValues({
      'account': 'source-account',
      'schedule_grid_line_opacity': 0.65,
      ScheduleSettingsManager.scheduleColorModeKey: 'dark',
      ScheduleSettingsManager.analyzedBackgroundBrightnessKey: 'light',
      ScheduleSettingsManager.backgroundOpacityKey: 0.65,
      ScheduleSettingsManager.backgroundOpacitySemanticsVersionKey:
          ScheduleSettingsManager.currentBackgroundOpacitySemanticsVersion,
      'academic_calendar_snapshot_v1_2026-2027-1': '{"revision":"r1"}',
      'not_allowed': 'must-not-be-backed-up',
    });
    final sourcePreferences = await SharedPreferences.getInstance();
    final backedUpSettings = AppBackupService.collectSettingsForTesting(
      sourcePreferences,
      'source-account',
    );

    expect(backedUpSettings['schedule_grid_line_opacity'], 0.65);
    expect(
      backedUpSettings[ScheduleSettingsManager.backgroundOpacityKey],
      0.65,
    );
    expect(
      backedUpSettings[ScheduleSettingsManager
          .backgroundOpacitySemanticsVersionKey],
      ScheduleSettingsManager.currentBackgroundOpacitySemanticsVersion,
    );
    expect(
      backedUpSettings[ScheduleSettingsManager.scheduleColorModeKey],
      'dark',
    );
    expect(
      backedUpSettings[ScheduleSettingsManager.analyzedBackgroundBrightnessKey],
      'light',
    );
    expect(backedUpSettings, isNot(contains('not_allowed')));
    expect(
      backedUpSettings,
      isNot(contains('academic_calendar_snapshot_v1_2026-2027-1')),
    );

    final serializedSettings = (jsonDecode(jsonEncode(backedUpSettings)) as Map)
        .cast<String, dynamic>();
    SharedPreferences.setMockInitialValues({
      'account': 'target-account',
      ScheduleSettingsManager.backgroundImagePathKey: '/tmp/background.jpg',
    });
    final targetPreferences = await SharedPreferences.getInstance();
    final restoredCount = await AppBackupService.restoreSettingsForTesting(
      prefs: targetPreferences,
      settings: serializedSettings,
      sourceAccount: 'source-account',
      account: 'target-account',
    );

    expect(restoredCount, 6);
    expect(targetPreferences.getDouble('schedule_grid_line_opacity'), 0.65);

    final manager = ScheduleSettingsManager();
    await manager.load();
    expect(manager.layoutSettings.gridLineOpacity, 0.65);
    expect(manager.layoutSettings.colorMode, ScheduleColorMode.dark);
    expect(manager.layoutSettings.backgroundOpacity, 0.65);
    expect(
      manager.layoutSettings.analyzedBackgroundBrightness,
      Brightness.light,
    );
  });

  test('提醒偏好会备份恢复，系统授权状态保持设备本地', () async {
    SharedPreferences.setMockInitialValues({
      'account': 'source-account',
      ScheduleSettingsManager.defaultReminderAtStartKey: true,
      ScheduleSettingsManager.courseAutoModeKey: 'dnd',
      'course_reminder_permission_granted': true,
    });
    final sourcePreferences = await SharedPreferences.getInstance();
    final settings = AppBackupService.collectSettingsForTesting(
      sourcePreferences,
      'source-account',
    );

    expect(settings[ScheduleSettingsManager.defaultReminderAtStartKey], isTrue);
    expect(settings[ScheduleSettingsManager.courseAutoModeKey], 'dnd');
    expect(settings, isNot(contains('course_reminder_permission_granted')));

    SharedPreferences.setMockInitialValues({'account': 'target-account'});
    final targetPreferences = await SharedPreferences.getInstance();
    final restoredCount = await AppBackupService.restoreSettingsForTesting(
      prefs: targetPreferences,
      settings: (jsonDecode(jsonEncode(settings)) as Map)
          .cast<String, dynamic>(),
      sourceAccount: 'source-account',
      account: 'target-account',
    );

    expect(restoredCount, 3);
    expect(
      targetPreferences.getBool(
        ScheduleSettingsManager.defaultReminderAtStartKey,
      ),
      isTrue,
    );
    expect(
      targetPreferences.getString(ScheduleSettingsManager.courseAutoModeKey),
      'dnd',
    );
    expect(
      targetPreferences.getBool('course_reminder_permission_granted'),
      isNull,
    );
  });

  test('备份导出周末三态并从旧偏好和无键备份恢复', () async {
    const key = ScheduleSettingsManager.weekendModeKey;
    const legacyKey = ScheduleSettingsManager.legacyShowWeekendKey;
    for (final mode in ScheduleWeekendMode.values) {
      SharedPreferences.setMockInitialValues({key: mode.name, legacyKey: true});
      final source = await SharedPreferences.getInstance();
      final backup = AppBackupService.collectSettingsForTesting(
        source,
        'source',
      );
      expect(backup, {key: mode.name});
      SharedPreferences.setMockInitialValues({
        key: 'alwaysShow',
        legacyKey: true,
      });
      final target = await SharedPreferences.getInstance();
      expect(
        await AppBackupService.restoreSettingsForTesting(
          prefs: target,
          settings: backup,
          sourceAccount: 'source',
          account: 'target',
        ),
        1,
      );
      expect(ScheduleSettingsManager.readWeekendMode(target), mode);
      expect(target.containsKey(legacyKey), isFalse);
    }

    for (final (settings, expected)
        in <(Map<String, Object>, ScheduleWeekendMode)>[
          ({legacyKey: true}, ScheduleWeekendMode.alwaysShow),
          ({legacyKey: false}, ScheduleWeekendMode.automatic),
          ({}, ScheduleWeekendMode.automatic),
          ({key: 'invalid'}, ScheduleWeekendMode.alwaysHide),
        ]) {
      SharedPreferences.setMockInitialValues({key: 'alwaysHide'});
      final target = await SharedPreferences.getInstance();
      await AppBackupService.restoreSettingsForTesting(
        prefs: target,
        settings: settings,
        sourceAccount: 'source',
        account: 'target',
      );
      expect(
        ScheduleSettingsManager.readWeekendMode(target),
        expected,
        reason: '$settings',
      );
    }
  });
}
