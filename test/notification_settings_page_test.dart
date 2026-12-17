import 'dart:convert';

import 'package:cqut_helper/manager/course_reminder_scheduler.dart';
import 'package:cqut_helper/pages/Settings/class_reminder_quick_tile.dart';
import 'package:cqut_helper/pages/Settings/notification_settings_page.dart';
import 'package:cqut_helper/pages/Settings/settings_schedule_scope.dart';
import 'package:cqut_helper/utils/course_reminder_mode.dart';
import 'package:cqut_helper/manager/schedule_settings_manager.dart';
import 'package:cqut_helper/widgets/app_select_field.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const channel = MethodChannel('cqut/course_reminders');

  void mockStatus({
    bool supported = true,
    required bool notificationGranted,
    bool exactAlarmGranted = true,
    bool dndGranted = true,
    bool Function(String kind)? onOpenSettings,
    Map<String, Object?> Function()? statusBuilder,
    VoidCallback? onStatus,
    VoidCallback? onRestore,
  }) {
    CourseReminderMode.debugIsAndroidOverride = true;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'getStatus') {
            onStatus?.call();
            return statusBuilder?.call() ??
                <String, Object?>{
                  'supported': supported,
                  'notificationGranted': notificationGranted,
                  'exactAlarmGranted': exactAlarmGranted,
                  'dndGranted': dndGranted,
                  'batteryOptimizationIgnored': false,
                  'autoModeActive': false,
                  'autoModeStatus': null,
                };
          }
          if (call.method == 'openSettings') {
            final kind = (call.arguments as Map)['kind'] as String;
            return onOpenSettings?.call(kind) ?? false;
          }
          if (call.method == 'cancelAndRestore') {
            onRestore?.call();
            return null;
          }
          return false;
        });
  }

  Future<void> pumpPage(WidgetTester tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: NotificationSettingsPage(
          scope: SettingsScheduleScope(userId: '', yearTerm: ''),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> chooseCourseMode(WidgetTester tester, String mode) async {
    await tester.tap(
      find.byWidgetPredicate(
        (widget) =>
            widget is AppSelectField<CourseAutoMode> &&
            widget.labelText == '上课勿扰与静音',
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, mode));
    await tester.pumpAndSettle();
  }

  Future<void> pumpUntil(WidgetTester tester, bool Function() completed) async {
    for (var attempt = 0; attempt < 20; attempt++) {
      await tester.pump();
      if (completed()) return;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
    await tester.pumpAndSettle();
  }

  bool courseModeEnabled(WidgetTester tester) =>
      tester
          .widget<AppSelectField<CourseAutoMode>>(
            find.byWidgetPredicate(
              (widget) =>
                  widget is AppSelectField<CourseAutoMode> &&
                  widget.labelText == '上课勿扰与静音',
            ),
          )
          .onChanged !=
      null;

  bool reminderChoiceEnabled(WidgetTester tester) =>
      tester
          .widget<AppSelectField<int>>(
            find.byWidgetPredicate(
              (widget) =>
                  widget is AppSelectField<int> && widget.labelText == '默认提前时间',
            ),
          )
          .onChanged !=
      null;

  tearDown(() {
    CourseReminderMode.debugIsAndroidOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  testWidgets('快捷提醒缺少授权时直达说明，返回后读权限并允许开关', (tester) async {
    SharedPreferences.setMockInitialValues({
      ScheduleSettingsManager.defaultReminderMinutesKey: 37,
    });
    final prefs = await SharedPreferences.getInstance();
    var permissionGranted = false;
    var cancelled = 0;
    mockStatus(
      notificationGranted: false,
      statusBuilder: () => {
        'supported': true,
        'notificationGranted': permissionGranted,
        'exactAlarmGranted': true,
      },
      onRestore: () => cancelled++,
    );
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: ClassReminderQuickTile())),
    );
    await tester.pumpAndSettle();

    const enabledKey = ScheduleSettingsManager.remindersEnabledKey;
    final quickSwitch = find.widgetWithText(SwitchListTile, '全局课前提醒');
    final fullSwitch = find.widgetWithText(SwitchListTile, '课前提醒');
    final authorization = find.text('去授权');
    expect(quickSwitch, findsNothing);
    await tester.tap(authorization);
    await tester.pumpAndSettle();
    expect(find.text('通知权限'), findsOneWidget);
    expect(tester.widget<SwitchListTile>(fullSwitch).value, isFalse);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(authorization, findsOneWidget);
    expect(prefs.getBool(enabledKey), isNull);

    await tester.tap(authorization);
    await tester.pumpAndSettle();
    permissionGranted = true;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.text('通知权限'), findsNothing);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(quickSwitch).value, isFalse);
    await tester.tap(find.text('全局课前提醒'));
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(quickSwitch).value, isTrue);

    permissionGranted = false;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(quickSwitch, findsNothing);
    expect(authorization, findsOneWidget);
    final previousCancellations = cancelled;
    await tester.tap(find.text('关闭提醒'));
    await tester.pumpAndSettle();
    expect(prefs.getBool(enabledKey), isFalse);
    expect(cancelled, previousCancellations + 1);
    expect(prefs.getInt(ScheduleSettingsManager.defaultReminderMinutesKey), 37);
  });

  testWidgets('窄屏两倍文字把必要权限操作放在文字下方', (tester) async {
    tester.view.physicalSize = const Size(320, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({
      ScheduleSettingsManager.remindersEnabledKey: true,
    });
    mockStatus(notificationGranted: false);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(2)),
          child: child!,
        ),
        home: const NotificationSettingsPage(
          scope: SettingsScheduleScope(userId: '', yearTerm: ''),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final title = find.text('通知权限');
    await tester.scrollUntilVisible(title, 250);
    final tile = find.ancestor(of: title, matching: find.byType(ListTile));
    expect(tester.widget<ListTile>(tile).trailing, isNull);
    final group = find.ancestor(of: tile, matching: find.byType(Column)).first;
    final action = find.descendant(
      of: group,
      matching: find.widgetWithText(TextButton, '去设置'),
    );
    await tester.ensureVisible(action);
    expect(
      tester.getTopLeft(action).dy,
      greaterThan(tester.getBottomLeft(title).dy),
    );
    expect(tester.getSize(title).width, greaterThan(180));
    expect(tester.takeException(), isNull);
  });

  testWidgets('两倍文字自启动与应用设置操作下置且可点击', (tester) async {
    tester.view.physicalSize = const Size(320, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    final opened = <String>[];
    mockStatus(
      notificationGranted: true,
      onOpenSettings: (kind) {
        opened.add(kind);
        return true;
      },
    );
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(2)),
          child: child!,
        ),
        home: const NotificationSettingsPage(
          scope: SettingsScheduleScope(userId: '', yearTerm: ''),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('系统与后台设置'), 250);
    await tester.tap(find.text('系统与后台设置'));
    await tester.pumpAndSettle();
    for (final item in [('自启动设置', '去设置'), ('应用系统设置', '打开')]) {
      final title = find.text(item.$1);
      final tile = find.ancestor(of: title, matching: find.byType(ListTile));
      expect(tester.widget<ListTile>(tile).trailing, isNull);
      final group = find
          .ancestor(of: tile, matching: find.byType(Column))
          .first;
      final action = find.descendant(
        of: group,
        matching: find.widgetWithText(TextButton, item.$2),
      );
      await tester.ensureVisible(action);
      await tester.pumpAndSettle();
      expect(action.hitTestable(), findsOneWidget);
      expect(
        tester.getTopLeft(action).dy,
        greaterThan(tester.getBottomLeft(title).dy),
      );
      await tester.tap(action);
      await tester.pumpAndSettle();
    }
    expect(opened, ['appDetails']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('权限已齐仍显示真实计划失败，后台选项默认收起', (tester) async {
    SharedPreferences.setMockInitialValues({
      ScheduleSettingsManager.remindersEnabledKey: true,
      'schedule_course_reminder_status_v1': jsonEncode(
        CourseReminderStatus(
          enabled: true,
          ready: false,
          reason: '课表覆盖不完整，请联网后点击重建以补齐',
          updatedAt: DateTime.now(),
        ).toJson(),
      ),
    });
    mockStatus(notificationGranted: true, dndGranted: false);
    await pumpPage(tester);
    expect(find.text('课表覆盖不完整，请联网后点击重建以补齐'), findsOneWidget);
    expect(find.text('通知权限'), findsNothing);
    expect(find.text('勿扰权限'), findsNothing);
    expect(find.text('自启动设置'), findsNothing);
    await tester.scrollUntilVisible(find.text('系统与后台设置'), 250);
    await tester.tap(find.text('系统与后台设置'));
    await tester.pumpAndSettle();
    expect(find.text('自启动设置'), findsOneWidget);
    expect(find.text('可能限制后台提醒'), findsOneWidget);
    // Optional battery configuration never replaces the actual plan's reason.
    await tester.scrollUntilVisible(find.text('提醒就绪状态'), -250);
    expect(find.text('课表覆盖不完整，请联网后点击重建以补齐'), findsOneWidget);
  });

  testWidgets('关闭相关功能不列出缺失权限，启用提醒只列必要缺项', (tester) async {
    SharedPreferences.setMockInitialValues({});
    mockStatus(
      notificationGranted: false,
      exactAlarmGranted: false,
      dndGranted: false,
    );
    await pumpPage(tester);
    expect(find.text('通知权限'), findsNothing);
    expect(find.text('精确闹钟'), findsNothing);
    expect(find.text('勿扰权限'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    SharedPreferences.setMockInitialValues({
      ScheduleSettingsManager.remindersEnabledKey: true,
    });
    await pumpPage(tester);
    expect(find.text('通知权限'), findsOneWidget);
    expect(find.text('精确闹钟'), findsOneWidget);
    expect(find.text('勿扰权限'), findsNothing);
  });

  testWidgets('权限刷新失败不能沿用旧授权宣称正常，重试保留共享服务地址', (tester) async {
    SharedPreferences.setMockInitialValues({
      ScheduleSettingsManager.remindersEnabledKey: true,
      'schedule_course_reminder_status_v1': jsonEncode(
        CourseReminderStatus(
          enabled: true,
          ready: true,
          reason: '提醒计划正常',
          updatedAt: DateTime.now(),
        ).toJson(),
      ),
    });
    var fail = false;
    mockStatus(
      notificationGranted: true,
      statusBuilder: () {
        if (fail) throw PlatformException(code: 'temporarily_unavailable');
        return {
          'supported': true,
          'notificationGranted': true,
          'exactAlarmGranted': true,
          'dndGranted': true,
        };
      },
    );
    await pumpPage(tester);
    expect(find.text('提醒计划正常'), findsOneWidget);
    final pageScroll = find
        .descendant(
          of: find.byType(ListView),
          matching: find.byType(Scrollable),
        )
        .first;
    fail = true;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.text('提醒计划正常'), findsNothing);
    await tester.scrollUntilVisible(
      find.text('重试').hitTestable(),
      250,
      scrollable: pageScroll,
    );
    fail = false;
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('提醒计划正常'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('教务查询服务'),
      250,
      scrollable: pageScroll,
    );
    expect(find.text('教务查询服务'), findsOneWidget);
  });

  testWidgets('iOS 仅显示通知授权与前台同步能力', (tester) async {
    SharedPreferences.setMockInitialValues({
      ScheduleSettingsManager.remindersEnabledKey: true,
    });
    mockStatus(notificationGranted: true);
    await pumpPage(tester);
    expect(find.text('通知权限'), findsNothing);
    expect(find.text('系统通知设置'), findsOneWidget);
    expect(find.text('打开应用更新课表与提醒'), findsOneWidget);
    expect(find.text('上课勿扰与静音'), findsNothing);
    expect(find.text('精确闹钟'), findsNothing);
    expect(find.text('电池优化'), findsNothing);
    expect(find.text('自启动设置'), findsNothing);
    await tester.scrollUntilVisible(find.text('教务查询服务').hitTestable(), 300);
    expect(find.text('调课通知增强'), findsNothing);
    expect(find.text('教务查询服务'), findsOneWidget);
    await tester.tap(find.text('教务查询服务'));
    await tester.pumpAndSettle();
    expect(find.text('调课通知增强'), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('返回应用时刷新系统权限状态', (tester) async {
    SharedPreferences.setMockInitialValues({
      ScheduleSettingsManager.remindersEnabledKey: true,
    });
    var notificationGranted = false;
    CourseReminderMode.debugIsAndroidOverride = true;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          expect(call.method, 'getStatus');
          return <String, Object?>{
            'supported': true,
            'notificationGranted': notificationGranted,
            'exactAlarmGranted': true,
            'dndGranted': false,
            'batteryOptimizationIgnored': false,
            'autoModeActive': false,
            'autoModeStatus': 'off',
          };
        });

    await tester.pumpWidget(
      const MaterialApp(
        home: NotificationSettingsPage(
          scope: SettingsScheduleScope(userId: '', yearTerm: ''),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('通知权限'), findsOneWidget);
    expect(find.text('上课勿扰与静音'), findsOneWidget);
    final notificationTile = find.ancestor(
      of: find.text('通知权限'),
      matching: find.byType(ListTile),
    );
    expect(
      find.descendant(of: notificationTile, matching: find.text('未授权')),
      findsOneWidget,
    );

    notificationGranted = true;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();

    expect(find.text('通知权限'), findsNothing);
    await tester.scrollUntilVisible(find.text('系统与后台设置'), 250);
    await tester.tap(find.text('系统与后台设置'));
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: notificationTile, matching: find.text('已授权')),
      findsOneWidget,
    );
  });

  testWidgets('首次授权状态读取失败后恢复时重建已开启的提醒', (tester) async {
    SharedPreferences.setMockInitialValues({
      'account': 'test-user',
      'schedule_course_reminders_enabled': true,
      'schedule_course_reminder_ids_v1': '[]',
    });
    CourseReminderMode.debugIsAndroidOverride = true;
    var statusRequests = 0;
    var restoreRequests = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'getStatus') {
            statusRequests++;
            if (statusRequests == 1) {
              throw PlatformException(code: 'status_unavailable');
            }
            return <String, Object?>{
              'supported': true,
              'notificationGranted': true,
              'exactAlarmGranted': false,
              'dndGranted': false,
              'batteryOptimizationIgnored': false,
              'autoModeActive': false,
              'autoModeStatus': null,
            };
          }
          if (call.method == 'cancelAndRestore') {
            restoreRequests++;
            return null;
          }
          return false;
        });

    await tester.pumpWidget(
      const MaterialApp(
        home: NotificationSettingsPage(
          scope: SettingsScheduleScope(userId: 'test-user', yearTerm: ''),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(statusRequests, 1);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();

    final prefs = await SharedPreferences.getInstance();
    expect(statusRequests, 2);
    expect(prefs.getString('schedule_course_reminder_ids_v1'), isNull);
    expect(restoreRequests, 1);
    await pumpUntil(tester, () => courseModeEnabled(tester));
    expect(courseModeEnabled(tester), isTrue);
  });

  testWidgets('自定义提前时间校验失败保留设置，合法值可以保存', (tester) async {
    SharedPreferences.setMockInitialValues({
      'schedule_course_reminders_enabled': true,
      'schedule_default_reminder_minutes': 15,
    });
    mockStatus(notificationGranted: true);
    await pumpPage(tester);

    await tester.tap(
      find.byWidgetPredicate(
        (widget) =>
            widget is AppSelectField<int> && widget.labelText == '默认提前时间',
      ),
    );
    await tester.pumpAndSettle();
    await tester.drag(find.byType(ListView).last, const Offset(0, -400));
    await tester.pumpAndSettle();
    await tester.tap(find.text('自定义…'));
    await tester.pumpAndSettle();
    final field = find.byType(TextFormField);
    final save = find.widgetWithText(FilledButton, '保存');
    final prefs = await SharedPreferences.getInstance();

    for (final invalid in ['0', '121', 'abc']) {
      await tester.enterText(field, invalid);
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(find.text('请输入 1 到 120 之间的整数'), findsOneWidget);
      expect(prefs.getInt('schedule_default_reminder_minutes'), 15);
    }

    await tester.enterText(field, '37');
    await tester.tap(save);
    await tester.pumpAndSettle();

    expect(prefs.getInt('schedule_default_reminder_minutes'), 37);
    await pumpUntil(tester, () => reminderChoiceEnabled(tester));
    expect(reminderChoiceEnabled(tester), isTrue);
  });

  testWidgets('准时单独保存，不覆盖提前分钟数', (tester) async {
    SharedPreferences.setMockInitialValues({
      'schedule_course_reminders_enabled': true,
      'schedule_default_reminder_minutes': 10,
    });
    mockStatus(notificationGranted: true);
    await pumpPage(tester);

    await tester.tap(
      find.byWidgetPredicate(
        (widget) =>
            widget is AppSelectField<int> && widget.labelText == '默认提前时间',
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('准时'));
    await tester.pumpAndSettle();

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('schedule_default_reminder_at_start'), isTrue);
    expect(prefs.getInt('schedule_default_reminder_minutes'), 10);
    await pumpUntil(tester, () => reminderChoiceEnabled(tester));
    expect(reminderChoiceEnabled(tester), isTrue);
  });

  testWidgets('未开启课前提醒时隐藏自动模式', (tester) async {
    SharedPreferences.setMockInitialValues({});
    mockStatus(notificationGranted: false);
    await pumpPage(tester);

    expect(find.text('上课勿扰与静音'), findsNothing);
  });

  testWidgets('设备不支持时禁用上课自动模式', (tester) async {
    SharedPreferences.setMockInitialValues({
      'schedule_course_reminders_enabled': true,
    });
    mockStatus(supported: false, notificationGranted: true);
    await pumpPage(tester);

    expect(
      tester
          .widget<AppSelectField<CourseAutoMode>>(
            find.byWidgetPredicate(
              (widget) =>
                  widget is AppSelectField<CourseAutoMode> &&
                  widget.labelText == '上课勿扰与静音',
            ),
          )
          .onChanged,
      isNull,
    );
  });
  testWidgets('取消勿扰授权不更改模式并解除控件禁用', (tester) async {
    SharedPreferences.setMockInitialValues({
      'schedule_course_reminders_enabled': true,
    });
    var openSettingsCalls = 0;
    mockStatus(
      notificationGranted: true,
      dndGranted: false,
      onOpenSettings: (_) {
        openSettingsCalls++;
        return true;
      },
    );
    await pumpPage(tester);

    await chooseCourseMode(tester, '勿扰模式');
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();

    final prefs = await SharedPreferences.getInstance();
    expect(openSettingsCalls, 0);
    expect(prefs.getString('schedule_course_auto_mode'), isNull);
    final field = tester.widget<AppSelectField<CourseAutoMode>>(
      find.byWidgetPredicate(
        (widget) =>
            widget is AppSelectField<CourseAutoMode> &&
            widget.labelText == '上课勿扰与静音',
      ),
    );
    expect(field.value, CourseAutoMode.off);
    expect(field.onChanged, isNotNull);
  });

  testWidgets('返回后勿扰授权成功才保存并解锁模式选择', (tester) async {
    SharedPreferences.setMockInitialValues({
      'schedule_course_reminders_enabled': true,
    });
    var dndGranted = false;
    var openSettingsCalls = 0;
    var statusRequests = 0;
    var restoreRequests = 0;
    mockStatus(
      notificationGranted: true,
      statusBuilder: () => <String, Object?>{
        'supported': true,
        'notificationGranted': true,
        'exactAlarmGranted': true,
        'dndGranted': dndGranted,
        'batteryOptimizationIgnored': false,
        'autoModeActive': false,
        'autoModeStatus': null,
      },
      onStatus: () => statusRequests++,
      onRestore: () => restoreRequests++,
      onOpenSettings: (kind) {
        expect(kind, 'dnd');
        openSettingsCalls++;
        return true;
      },
    );
    await pumpPage(tester);
    final prefs = await SharedPreferences.getInstance();

    await chooseCourseMode(tester, '勿扰模式');
    await tester.tap(find.widgetWithText(FilledButton, '去设置'));
    await tester.pumpAndSettle();
    expect(prefs.getString('schedule_course_auto_mode'), isNull);

    dndGranted = true;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    await pumpUntil(tester, () => courseModeEnabled(tester));

    expect(openSettingsCalls, 1);
    expect(restoreRequests, 1);
    expect(statusRequests, 4);
    expect(prefs.getString('schedule_course_auto_mode'), 'dnd');
    final field = tester.widget<AppSelectField<CourseAutoMode>>(
      find.byWidgetPredicate(
        (widget) =>
            widget is AppSelectField<CourseAutoMode> &&
            widget.labelText == '上课勿扰与静音',
      ),
    );
    expect(field.value, CourseAutoMode.dnd);
    expect(field.onChanged, isNotNull);
  });

  testWidgets('精确闹钟权限缺失时引导授权并在返回后保存静音模式', (tester) async {
    SharedPreferences.setMockInitialValues({
      'schedule_course_reminders_enabled': true,
    });
    var exactAlarmGranted = false;
    var openSettingsCalls = 0;
    var statusRequests = 0;
    var restoreRequests = 0;
    mockStatus(
      notificationGranted: true,
      statusBuilder: () => <String, Object?>{
        'supported': true,
        'notificationGranted': true,
        'exactAlarmGranted': exactAlarmGranted,
        'dndGranted': true,
        'batteryOptimizationIgnored': false,
        'autoModeActive': false,
        'autoModeStatus': null,
      },
      onStatus: () => statusRequests++,
      onRestore: () => restoreRequests++,
      onOpenSettings: (kind) {
        expect(kind, 'exactAlarm');
        openSettingsCalls++;
        return true;
      },
    );
    await pumpPage(tester);
    final prefs = await SharedPreferences.getInstance();

    await chooseCourseMode(tester, '静音');
    await tester.tap(find.widgetWithText(FilledButton, '去设置'));
    await tester.pumpAndSettle();
    expect(prefs.getString('schedule_course_auto_mode'), isNull);

    exactAlarmGranted = true;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    await pumpUntil(tester, () => courseModeEnabled(tester));

    expect(openSettingsCalls, 1);
    expect(restoreRequests, 1);
    expect(statusRequests, 4);
    expect(prefs.getString('schedule_course_auto_mode'), 'silent');
    final field = tester.widget<AppSelectField<CourseAutoMode>>(
      find.byWidgetPredicate(
        (widget) =>
            widget is AppSelectField<CourseAutoMode> &&
            widget.labelText == '上课勿扰与静音',
      ),
    );
    expect(field.value, CourseAutoMode.silent);
    expect(field.onChanged, isNotNull);
  });

  testWidgets('返回后勿扰权限仍未授权时保留原模式并允许重试', (tester) async {
    SharedPreferences.setMockInitialValues({
      'schedule_course_reminders_enabled': true,
    });
    var openSettingsCalls = 0;
    mockStatus(
      notificationGranted: true,
      dndGranted: false,
      onOpenSettings: (_) {
        openSettingsCalls++;
        return true;
      },
    );
    await pumpPage(tester);
    final prefs = await SharedPreferences.getInstance();

    await chooseCourseMode(tester, '勿扰模式');
    await tester.tap(find.widgetWithText(FilledButton, '去设置'));
    await tester.pumpAndSettle();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();

    expect(openSettingsCalls, 1);
    expect(prefs.getString('schedule_course_auto_mode'), isNull);
    final field = tester.widget<AppSelectField<CourseAutoMode>>(
      find.byWidgetPredicate(
        (widget) =>
            widget is AppSelectField<CourseAutoMode> &&
            widget.labelText == '上课勿扰与静音',
      ),
    );
    expect(field.value, CourseAutoMode.off);
    expect(field.onChanged, isNotNull);
  });

  testWidgets('关闭上课勿扰与静音不要求系统授权', (tester) async {
    SharedPreferences.setMockInitialValues({
      'schedule_course_reminders_enabled': true,
    });
    var openSettingsCalls = 0;
    mockStatus(
      notificationGranted: false,
      exactAlarmGranted: false,
      dndGranted: false,
      onOpenSettings: (_) {
        openSettingsCalls++;
        return true;
      },
    );
    await pumpPage(tester);

    await chooseCourseMode(tester, '关闭');

    final prefs = await SharedPreferences.getInstance();
    expect(openSettingsCalls, 0);
    expect(prefs.getString('schedule_course_auto_mode'), 'off');
  });
}
