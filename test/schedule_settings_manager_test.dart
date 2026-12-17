import 'package:cqut_helper/manager/schedule_settings_manager.dart';
import 'package:cqut_helper/utils/widget_updater.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  tearDown(WidgetUpdater.resetDebugOverrides);

  test('调课通知开关持久化后立即更新组件，重复保存不触发', () async {
    SharedPreferences.setMockInitialValues({});
    final received = <bool>[];
    WidgetUpdater.debugIsAndroidOverride = true;
    WidgetUpdater.debugMethodInvoker = (method, arguments) async {
      final prefs = await SharedPreferences.getInstance();
      received.add(
        prefs.getBool(ScheduleSettingsManager.backgroundPollingEnabledKey)!,
      );
      expect(arguments['trigger'], 'notice_polling_changed');
    };
    for (final enabled in [true, true, false]) {
      await ScheduleSettingsManager.saveQueryServiceSettings(
        baseUrl: ScheduleSettingsManager.officialNoticeApiBaseUrl,
        consented: true,
        noticeEnabled: enabled,
        examsEnabled: false,
      );
    }
    expect(received, [true, false]);
  });

  test('周末补课提示已关闭状态会在加载时恢复', () async {
    SharedPreferences.setMockInitialValues({
      ScheduleSettingsManager.weekendMakeupNoticeDismissedKey: true,
    });

    final manager = ScheduleSettingsManager();
    await manager.load();

    expect(manager.weekendMakeupNoticeDismissed, isTrue);
  });

  test('关闭周末补课提示会立即更新并持久化', () async {
    SharedPreferences.setMockInitialValues({});
    final manager = ScheduleSettingsManager();

    final dismiss = manager.dismissWeekendMakeupNotice();
    expect(manager.weekendMakeupNoticeDismissed, isTrue);
    await dismiss;

    final prefs = await SharedPreferences.getInstance();
    expect(
      prefs.getBool(ScheduleSettingsManager.weekendMakeupNoticeDismissedKey),
      isTrue,
    );
  });

  test('课程提醒设置按默认值加载并持久化', () async {
    SharedPreferences.setMockInitialValues({});
    final manager = ScheduleSettingsManager();
    await manager.load();

    expect(manager.defaultReminderAtStart, isFalse);
    expect(manager.courseAutoMode, CourseAutoMode.off);

    await manager.saveReminderSettings(
      remindersEnabled: true,
      defaultReminderMinutes: 15,
      defaultReminderAtStart: true,
      courseAutoMode: CourseAutoMode.dnd,
    );
    final reloaded = ScheduleSettingsManager();
    await reloaded.load();

    expect(reloaded.remindersEnabled, isTrue);
    expect(reloaded.defaultReminderMinutes, 15);
    expect(reloaded.defaultReminderAtStart, isTrue);
    expect(reloaded.courseAutoMode, CourseAutoMode.dnd);
  });

  test('经验设置保存不会覆盖新增课程提醒字段', () async {
    SharedPreferences.setMockInitialValues({});
    final manager = ScheduleSettingsManager();
    await manager.saveReminderSettings(
      remindersEnabled: true,
      defaultReminderMinutes: 30,
      defaultReminderAtStart: true,
      courseAutoMode: CourseAutoMode.silent,
    );

    await manager.saveExperienceSettings(
      remindersEnabled: manager.remindersEnabled,
      defaultReminderMinutes: manager.defaultReminderMinutes,
      displayDensity: ScheduleDisplayDensity.compact,
      defaultHomeTab: 2,
    );

    final prefs = await SharedPreferences.getInstance();
    expect(
      prefs.getBool(ScheduleSettingsManager.defaultReminderAtStartKey),
      isTrue,
    );
    expect(
      prefs.getString(ScheduleSettingsManager.courseAutoModeKey),
      CourseAutoMode.silent.name,
    );
  });

  test('无效提前分钟拒绝保存并保留原设置', () async {
    SharedPreferences.setMockInitialValues({});
    final manager = ScheduleSettingsManager();
    await manager.saveReminderSettings(
      remindersEnabled: true,
      defaultReminderMinutes: 10,
      defaultReminderAtStart: false,
      courseAutoMode: CourseAutoMode.off,
    );

    await expectLater(
      manager.saveReminderSettings(
        remindersEnabled: false,
        defaultReminderMinutes: 121,
        defaultReminderAtStart: true,
        courseAutoMode: CourseAutoMode.dnd,
      ),
      throwsArgumentError,
    );

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(ScheduleSettingsManager.remindersEnabledKey), isTrue);
    expect(prefs.getInt(ScheduleSettingsManager.defaultReminderMinutesKey), 10);
    expect(
      prefs.getBool(ScheduleSettingsManager.defaultReminderAtStartKey),
      isFalse,
    );
    expect(prefs.getString(ScheduleSettingsManager.courseAutoModeKey), 'off');
  });

  group('ScheduleSettingsManager 教务查询服务授权', () {
    test('旧同意失效，接受新版说明不会恢复旧开关', () async {
      SharedPreferences.setMockInitialValues({
        ScheduleSettingsManager.backgroundPollingEnabledKey: true,
        ScheduleSettingsManager.examQueryEnabledKey: true,
        ScheduleSettingsManager.noticePrivacyConsentVersionKey:
            ScheduleSettingsManager.currentNoticePrivacyConsentVersion - 1,
      });

      final old = await ScheduleSettingsManager.loadQueryServiceSettings();
      expect(old.consented, isFalse);
      expect(old.noticeEnabled, isFalse);
      expect(old.examsEnabled, isFalse);

      await ScheduleSettingsManager.saveQueryServiceSettings(
        baseUrl: old.baseUrl,
        consented: true,
        noticeEnabled: old.noticeEnabled,
        examsEnabled: old.examsEnabled,
      );
      final current = await ScheduleSettingsManager.loadQueryServiceSettings();
      expect(current.consented, isTrue);
      expect(current.canQueryNotices, isFalse);
      expect(current.canQueryExams, isFalse);
    });

    test('没有隐私同意时无法保存已开启状态', () async {
      SharedPreferences.setMockInitialValues({});
      await ScheduleSettingsManager.saveQueryServiceSettings(
        baseUrl: '',
        consented: false,
        noticeEnabled: true,
        examsEnabled: true,
      );
      final settings = await ScheduleSettingsManager.loadQueryServiceSettings();
      expect(settings.consented, isFalse);
      expect(settings.noticeEnabled, isFalse);
      expect(settings.examsEnabled, isFalse);
    });

    test('考试可独立开启且课表保存不回写查询设置，退出撤销授权', () async {
      SharedPreferences.setMockInitialValues({});
      final manager = ScheduleSettingsManager();
      await manager.load();
      const baseUrl = 'https://query.example.com';
      final before = ScheduleSettingsManager.settingsEpoch.value;

      await ScheduleSettingsManager.saveQueryServiceSettings(
        baseUrl: '$baseUrl/',
        consented: true,
        noticeEnabled: false,
        examsEnabled: true,
      );
      expect(ScheduleSettingsManager.settingsEpoch.value, before + 1);
      await manager.setDisplayOption(ScheduleDisplayOption.periodTime, false);
      final settings = await ScheduleSettingsManager.loadQueryServiceSettings();
      expect(settings.baseUrl, baseUrl);
      expect(settings.canQueryNotices, isFalse);
      expect(settings.canQueryExams, isTrue);

      await ScheduleSettingsManager.clearQueryServiceAuthorization();
      final cleared = await ScheduleSettingsManager.loadQueryServiceSettings();
      expect(cleared.baseUrl, baseUrl);
      expect(cleared.consented, isFalse);
      expect(cleared.canQueryNotices, isFalse);
      expect(cleared.canQueryExams, isFalse);
    });

    test('远程调课服务只接受 HTTPS 地址', () {
      expect(
        ScheduleSettingsManager.isValidNoticeApiBaseUrl(
          'https://notice.example.com',
        ),
        isTrue,
      );
      expect(
        ScheduleSettingsManager.isValidNoticeApiBaseUrl(
          'http://notice.example.com',
        ),
        isFalse,
      );
      expect(
        ScheduleSettingsManager.normalizeNoticeApiBaseUrl(
          'http://notice.example.com',
        ),
        ScheduleSettingsManager.officialNoticeApiBaseUrl,
      );
      expect(ScheduleSettingsManager.isOfficialNoticeApiBaseUrl(''), isTrue);
      expect(
        ScheduleSettingsManager.isOfficialNoticeApiBaseUrl(
          'https://notice.example.com',
        ),
        isFalse,
      );
    });
  });

  test('保存任意课表设置会通知统一设置监听器', () async {
    SharedPreferences.setMockInitialValues({});
    final manager = ScheduleSettingsManager();
    await manager.load();
    final before = ScheduleSettingsManager.settingsEpoch.value;

    await manager.setWeekendMode(ScheduleWeekendMode.alwaysShow);

    expect(ScheduleSettingsManager.settingsEpoch.value, before + 1);
  });

  for (final (legacy, expected) in <(bool?, ScheduleWeekendMode)>[
    (true, ScheduleWeekendMode.alwaysShow),
    (false, ScheduleWeekendMode.automatic),
    (null, ScheduleWeekendMode.automatic),
  ]) {
    test('旧周末设置 $legacy 恢复为 ${expected.name} 并能保存三态', () async {
      SharedPreferences.setMockInitialValues({
        ScheduleSettingsManager.legacyShowWeekendKey: ?legacy,
      });
      final manager = ScheduleSettingsManager();
      await manager.loadDisplayOptions();
      expect(manager.weekendMode, expected);
      await manager.setWeekendMode(ScheduleWeekendMode.alwaysHide);
      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.containsKey(ScheduleSettingsManager.legacyShowWeekendKey),
        isFalse,
      );
      final reopened = ScheduleSettingsManager();
      await reopened.load();
      expect(reopened.weekendMode, ScheduleWeekendMode.alwaysHide);
    });
  }

  test('课表布局设置会持久化并限制异常数值', () async {
    SharedPreferences.setMockInitialValues({});
    final manager = ScheduleSettingsManager();
    await manager.load();

    await manager.saveLayoutSettings(
      const ScheduleLayoutSettings(
        gridCellWidth: 200,
        gridCellHeight: 20,
        showGridLines: false,
        gridLineOpacity: 2,
        backgroundImagePath: '  /tmp/background.jpg  ',
        backgroundOpacity: 2,
        backgroundBlur: 99,
        colorMode: ScheduleColorMode.dark,
        analyzedBackgroundBrightness: Brightness.light,
        hideLocation: true,
        hideTeacher: true,
        removeCampusPrefix: true,
        horizontalCenter: true,
        verticalCenter: true,
        cardRadius: 50,
        textScale: 3,
        cardOpacity: 0,
      ),
    );

    final reloaded = ScheduleSettingsManager();
    await reloaded.load();
    final layout = reloaded.layoutSettings;
    expect(layout.gridCellWidth, ScheduleLayoutSettings.maxGridCellWidth);
    expect(layout.gridCellHeight, ScheduleLayoutSettings.minGridCellHeight);
    expect(layout.showGridLines, isFalse);
    expect(layout.gridLineOpacity, 1);
    expect(layout.backgroundImagePath, '/tmp/background.jpg');
    expect(layout.backgroundOpacity, 1);
    expect(layout.backgroundBlur, 20);
    expect(layout.colorMode, ScheduleColorMode.dark);
    expect(layout.analyzedBackgroundBrightness, Brightness.light);
    expect(layout.hideLocation, isTrue);
    expect(layout.hideTeacher, isTrue);
    expect(layout.removeCampusPrefix, isTrue);
    expect(layout.horizontalCenter, isTrue);
    expect(layout.verticalCenter, isTrue);
    expect(layout.cardRadius, 28);
    expect(layout.textScale, 1.5);
    expect(layout.cardOpacity, 0.1);
  });

  test('未保存过背景设置时默认自动配色并跟随应用', () async {
    SharedPreferences.setMockInitialValues({});

    final manager = ScheduleSettingsManager();
    await manager.load();

    expect(manager.layoutSettings.backgroundOpacity, 0.68);
    expect(manager.layoutSettings.colorMode, ScheduleColorMode.auto);
    expect(manager.layoutSettings.analyzedBackgroundBrightness, isNull);
    expect(
      manager.layoutSettings.resolveBrightness(
        appBrightness: Brightness.dark,
        hasBackground: false,
      ),
      Brightness.dark,
    );
  });

  test('课表配色模式按背景存在状态解析并持久化', () async {
    SharedPreferences.setMockInitialValues({});
    final manager = ScheduleSettingsManager();
    await manager.load();

    final automatic = manager.layoutSettings.copyWith(
      backgroundImagePath: '/tmp/background.jpg',
      colorMode: ScheduleColorMode.auto,
      analyzedBackgroundBrightness: Brightness.light,
    );
    expect(
      automatic.resolveBrightness(
        appBrightness: Brightness.dark,
        hasBackground: true,
      ),
      Brightness.light,
    );
    expect(
      automatic.resolveBrightness(
        appBrightness: Brightness.dark,
        hasBackground: false,
      ),
      Brightness.dark,
    );

    final manual = automatic.copyWith(colorMode: ScheduleColorMode.dark);
    await manager.saveLayoutSettings(manual);
    final reloaded = ScheduleSettingsManager();
    await reloaded.load();

    expect(reloaded.layoutSettings.colorMode, ScheduleColorMode.dark);
    expect(
      reloaded.layoutSettings.analyzedBackgroundBrightness,
      Brightness.light,
    );
  });

  test('旧版图片不透明度升级为互补的覆盖层不透明度', () async {
    SharedPreferences.setMockInitialValues({
      ScheduleSettingsManager.backgroundOpacityKey: 0.73,
    });

    final manager = ScheduleSettingsManager();
    await manager.load();
    final prefs = await SharedPreferences.getInstance();

    expect(manager.layoutSettings.backgroundOpacity, closeTo(0.27, 0.0001));
    expect(prefs.getDouble(ScheduleSettingsManager.backgroundOpacityKey), 0.73);
    expect(
      prefs.getInt(
        ScheduleSettingsManager.backgroundOpacitySemanticsVersionKey,
      ),
      isNull,
    );

    await manager.saveLayoutSettings(
      manager.layoutSettings.copyWith(backgroundOpacity: 0.6),
    );

    expect(prefs.getDouble(ScheduleSettingsManager.backgroundOpacityKey), 0.6);
    expect(
      prefs.getInt(
        ScheduleSettingsManager.backgroundOpacitySemanticsVersionKey,
      ),
      ScheduleSettingsManager.currentBackgroundOpacitySemanticsVersion,
    );

    final reloaded = ScheduleSettingsManager();
    await reloaded.load();
    expect(reloaded.layoutSettings.backgroundOpacity, 0.6);
  });

  test('新版背景图片不透明度不会被重复反转', () async {
    SharedPreferences.setMockInitialValues({
      ScheduleSettingsManager.backgroundOpacityKey: 0.73,
      ScheduleSettingsManager.backgroundOpacitySemanticsVersionKey:
          ScheduleSettingsManager.currentBackgroundOpacitySemanticsVersion,
    });

    final manager = ScheduleSettingsManager();
    await manager.load();

    expect(manager.layoutSettings.backgroundOpacity, 0.73);
  });

  test('启动预读后新管理器可同步获取课表背景设置', () async {
    SharedPreferences.setMockInitialValues({
      ScheduleSettingsManager.backgroundImagePathKey: '/tmp/background.jpg',
    });
    final bootstrapManager = ScheduleSettingsManager();
    await bootstrapManager.load();

    final pageManager = ScheduleSettingsManager();

    expect(
      pageManager.layoutSettings.backgroundImagePath,
      '/tmp/background.jpg',
    );
    expect(
      ScheduleSettingsManager.cachedLayoutSettings.backgroundImagePath,
      '/tmp/background.jpg',
    );
  });
}
