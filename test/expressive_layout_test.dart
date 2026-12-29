import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:cqut_helper/manager/course_reminder_scheduler.dart';
import 'package:cqut_helper/api/api_service.dart';
import 'package:cqut_helper/api/auth/forget_password_api.dart';
import 'package:cqut_helper/pages/Mine/mine_user_info_loader.dart';
import 'package:cqut_helper/manager/schedule_cache_database.dart';
import 'package:cqut_helper/manager/schedule_refresh_state.dart';
import 'package:cqut_helper/manager/schedule_update_intents.dart';
import 'package:cqut_helper/manager/schedule_update_worker.dart';
import 'package:cqut_helper/manager/schedule_settings_manager.dart';
import 'package:cqut_helper/manager/onboarding_manager.dart';
import 'package:cqut_helper/manager/widget_calendar_projection_store.dart';
import 'package:cqut_helper/manager/theme_manager.dart';
import 'package:cqut_helper/model/academic_calendar_model.dart';
import 'package:cqut_helper/model/class_schedule_model.dart';
import 'package:cqut_helper/pages/Login/Login.dart';
import 'package:cqut_helper/pages/Login/ForgetPassword.dart';
import 'package:cqut_helper/pages/Announcement/Announcement.dart';
import 'package:cqut_helper/pages/ClassSchedule/ClassSchedule.dart';
import 'package:cqut_helper/pages/ClassSchedule/controllers/schedule_controller.dart';
import 'package:cqut_helper/pages/ClassSchedule/custom_course_editor_page.dart';
import 'package:cqut_helper/pages/ClassSchedule/widgets/schedule_background.dart';
import 'package:cqut_helper/pages/Mine/Mine.dart';
import 'package:cqut_helper/pages/Mine/ClearCache.dart';
import 'package:cqut_helper/pages/Mine/mine_theme_settings_sheet.dart';
import 'package:cqut_helper/pages/Main/Main.dart';
import 'package:cqut_helper/pages/MessageCenter/message_center_page.dart';
import 'package:cqut_helper/pages/Settings/about_settings_page.dart';
import 'package:cqut_helper/pages/Settings/app_settings_page.dart';
import 'package:cqut_helper/pages/Settings/appearance_startup_settings_page.dart';
import 'package:cqut_helper/pages/Settings/backup_restore_page.dart';
import 'package:cqut_helper/pages/Settings/notification_settings_page.dart';
import 'package:cqut_helper/pages/Settings/schedule_background_crop_page.dart';
import 'package:cqut_helper/pages/Settings/schedule_courses_settings_page.dart';
import 'package:cqut_helper/pages/Settings/schedule_layout_preview.dart';
import 'package:cqut_helper/pages/Settings/settings_schedule_scope.dart';
import 'package:cqut_helper/pages/Settings/sync_diagnostics_page.dart';
import 'package:cqut_helper/pages/Settings/sync_diagnostics_service.dart';
import 'package:cqut_helper/pages/TodaySchedule/TodaySchedule.dart';
import 'package:cqut_helper/utils/widget_navigation.dart';
import 'package:cqut_helper/utils/course_reminder_mode.dart';
import 'package:cqut_helper/utils/schedule_background_brightness_analyzer.dart';
import 'package:cqut_helper/utils/widget_updater.dart';
import 'package:cqut_helper/theme/app_theme.dart';
import 'package:cqut_helper/theme/app_theme_catalog.dart';
import 'package:cqut_helper/widgets/app_group.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';
import 'package:workmanager/workmanager.dart';

const _capture = bool.fromEnvironment('CAPTURE_EXPRESSIVE');
const _captureKey = ValueKey('expressive-capture');
const _user = 'visual-test';
const _term = '2026-2027-1';
String? _fontFamily;
late Map<String, Object?> _scheduleRow;
bool _scheduleAvailable = true;
late WorkmanagerPlatform _originalWorkmanager;

class _TodayRecoveryController extends ScheduleController {
  Object failure = const SocketException('fixture offline');
  Completer<ScheduleData>? pending;
  int requests = 0;

  @override
  Future<bool> isFresh(
    ScheduleData data, {
    Duration maxAge = const Duration(minutes: 15),
  }) async => false;

  @override
  Future<ScheduleData> loadFromNetwork({
    String? weekNum,
    String? yearTerm,
    bool persistLastViewed = true,
    bool updateWidgetPins = false,
    String trigger = 'schedule_load',
    bool waitForSideEffects = true,
    bool refreshReminders = true,
  }) async {
    requests++;
    if (pending != null) return pending!.future;
    throw failure;
  }
}

class _NoticeVisualController extends ScheduleController {
  @override
  Future<bool> ensureWeekLoaded(
    String weekNum,
    String yearTerm, {
    bool forceRefresh = false,
    bool updateLastViewed = false,
    bool rethrowOnFailure = false,
    bool refreshReminders = true,
  }) => super.ensureWeekLoaded(
    weekNum,
    yearTerm,
    updateLastViewed: updateLastViewed,
    rethrowOnFailure: rethrowOnFailure,
    refreshReminders: refreshReminders,
  );
}

class _VisualRecoveryApi extends ForgetPasswordApi {
  String? failure;
  @override
  Future<String> sendAuthCode({required String mobilePhone}) async {
    if (failure != null) throw Exception(failure);
    return 'visual-ticket';
  }

  @override
  Future<void> checkAuthCode({
    required String ticket,
    required String authCode,
  }) async {}
}

class _VisualProfileLoader extends MineUserInfoLoader {
  _VisualProfileLoader() : super(ApiService());
  @override
  Future<MineUserInfoLoadResult> load({bool forceRefresh = false}) async {
    if (forceRefresh) throw const SocketException('fixture offline');
    return const MineUserInfoLoadResult(
      userId: _user,
      userInfo: {'username': '2026001001', 'userRealName': '陈同学'},
    );
  }
}

class _VisualSyncDiagnosticsService extends SyncDiagnosticsService {
  @override
  Future<SyncDiagnosticsSnapshot> load() async {
    final now = DateTime.now();
    return SyncDiagnosticsSnapshot(
      account: '2026001001',
      hasCredential: true,
      remindersEnabled: true,
      enhancementEnabled: true,
      cachedWeeks: 2,
      refresh: ScheduleRefreshSnapshot(
        lastSuccessfulRefreshAt: now.subtract(const Duration(minutes: 5)),
        widgetState: ScheduleWidgetRefreshState.idle,
        failure: null,
      ),
      reminders: CourseReminderStatus(
        enabled: true,
        ready: true,
        reason: '提醒已安排',
        scheduledCount: 4,
        cachedWeekCount: 2,
        expectedWeekCount: 2,
        nextReminderAt: now.add(const Duration(hours: 1)),
        updatedAt: now,
      ),
      notifications: true,
      exactAlarm: true,
      background: ScheduleBackgroundPollHealthSnapshot(
        status: ScheduleBackgroundPollHealthStatus.healthy,
        title: '后台运行正常',
        detail: '后台检查按计划运行',
        lastRunAt: now.subtract(const Duration(minutes: 10)),
        lastSuccessAt: now.subtract(const Duration(minutes: 10)),
      ),
      batteryIgnored: true,
      backgroundRestricted: false,
    );
  }

  @override
  void logFailure(String operation, Object error, StackTrace stack) {}
}

DatabaseFactory? _originalDatabaseFactory;

class _VisualWorkmanager extends WorkmanagerPlatform {
  @override
  Future<void> registerOneOffTask(
    String uniqueName,
    String taskName, {
    Map<String, dynamic>? inputData,
    Duration? initialDelay,
    Constraints? constraints,
    ExistingWorkPolicy? existingWorkPolicy,
    BackoffPolicy? backoffPolicy,
    Duration? backoffPolicyDelay,
    String? tag,
    OutOfQuotaPolicy? outOfQuotaPolicy,
    ForegroundServiceConfig? foregroundServiceConfig,
    bool expedited = false,
  }) async {}

  @override
  Future<void> cancelByUniqueName(String uniqueName) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    _originalWorkmanager = WorkmanagerPlatform.instance;
    _originalDatabaseFactory = databaseFactoryOrNull;
    databaseFactoryOrNull = databaseFactorySqflitePlugin;
    WorkmanagerPlatform.instance = _VisualWorkmanager();
    // Use the installed CJK font when producing review images on Windows.
    // Regular test runs retain Flutter's deterministic test font.
    final font = File(r'C:\Windows\Fonts\msyh.ttc');
    if (_capture && font.existsSync()) {
      final fontBytes = ByteData.sublistView(await font.readAsBytes());
      for (final family in ['ExpressiveReview', 'Roboto', 'Ahem']) {
        await (FontLoader(family)..addFont(Future.value(fontBytes))).load();
      }
      await (FontLoader(
        'MaterialIcons',
      )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
      _fontFamily = 'ExpressiveReview';
    }
  });

  tearDownAll(() {
    WorkmanagerPlatform.instance = _originalWorkmanager;
    databaseFactoryOrNull = _originalDatabaseFactory;
  });

  setUp(() {
    WidgetCalendarProjectionStore.debugReset();
    _scheduleAvailable = true;
    final now = DateTime.now();
    String clock(int minute) =>
        '${(minute ~/ 60).toString().padLeft(2, '0')}:${(minute % 60).toString().padLeft(2, '0')}';
    final nowMinute = now.hour * 60 + now.minute;
    final monday = DateTime(
      now.year,
      now.month,
      now.day,
    ).subtract(Duration(days: now.weekday - 1));
    final schedule = ScheduleData(
      yearTerm: _term,
      nowMonth: '${now.month}',
      yearTermList: const [_term],
      weekNum: '7',
      weekList: List.generate(20, (index) => '${index + 1}'),
      weekDayList: List.generate(7, (index) {
        final date = monday.add(Duration(days: index));
        return WeekDayItem(
          weekDay: '${index + 1}',
          weekDate:
              '${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}',
          today: index + 1 == now.weekday,
        );
      }),
      eventList: [
        EventItem(
          eventName: '数字图像处理',
          weekList: const ['7'],
          weekDay: '${now.weekday}',
          sessionList: ['1', '2'],
          sessionStart: '1',
          sessionLast: '2',
          address: '花溪校区 · 第三教学楼 302',
          memberName: '张老师',
        ),
        EventItem(
          eventName: '操作系统',
          weekList: const ['7'],
          weekDay: '${now.weekday}',
          sessionList: ['5', '6'],
          sessionStart: '5',
          // sessionLast is the number of consecutive sessions, not the ending
          // session index. The course therefore spans sessions 5 and 6.
          sessionLast: '2',
          address: '花溪校区 · 实验楼 201',
          memberName: '李老师',
        ),
      ],
    );
    final raw = jsonEncode(schedule.toJson());
    _scheduleRow = {
      'user_id': _user,
      'year_term': _term,
      'week_num': '7',
      'raw_json': raw,
      'checksum': ScheduleCacheDatabase.checksumFor(raw),
      'fetched_at': now.millisecondsSinceEpoch,
      'last_verified_at': now.millisecondsSinceEpoch,
      'data_version': ScheduleCacheDatabase.dataVersion,
    };
    final calendar = AcademicCalendarSnapshot(
      schemaVersion: 1,
      yearTerm: _term,
      revision: 'visual-test',
      generatedAt: now,
      complete: true,
      days: const [],
    );
    SharedPreferences.setMockInitialValues({
      'account': _user,
      'schedule_last_week_$_user': '7',
      'schedule_last_term_$_user': _term,
      'schedule_time_info_enabled': false,
      'schedule_show_weekend': true,
      'schedule_polling_guide_shown_$_user': true,
      'announcement_list_1.2.1_0_200_ts': now.millisecondsSinceEpoch,
      'announcement_list_1.2.1_0_200_items': jsonEncode([
        {
          'id': 'visual-announcement',
          'title': '秋季学期课表使用说明',
          'contentMarkdown': '## 课表与课程\n请及时同步本学期课程，查看课程时间与地点。',
          'createdAt': now.toIso8601String(),
          'updatedAt': now.toIso8601String(),
        },
      ]),
      'schedule_message_history_v1_$_user': jsonEncode([
        {
          'id': 'visual-change',
          'userId': _user,
          'yearTerm': _term,
          'createdAt': now.toIso8601String(),
          'read': false,
          'changes': [
            {
              'weekNum': '7',
              'lines': ['数字图像处理：上课地点调整为第三教学楼 302'],
            },
          ],
        },
      ]),
      'schedule_time_info_cache_v1': jsonEncode({
        'campusName': '花溪校区',
        'updatedAt': now.millisecondsSinceEpoch,
        'items': [
          for (var session = 1; session <= 6; session++)
            CampusTimeInfo(
              campusName: '花溪校区',
              sessionNum: session,
              startTime: clock((nowMinute - 20).clamp(0, 1438)),
              endTime: clock((nowMinute + 100).clamp(1, 1439)),
            ).toJson(),
        ],
      }),
      'schedule_default_home_tab': 2,
      'daily_quote_cache_ts_v1': now.millisecondsSinceEpoch,
      'daily_quote_config_v1': jsonEncode({
        'enabled': true,
        'revision': 1,
        'rotationMode': 'daily',
        'items': [
          {
            'id': 'visual-first',
            'text': '把平凡的每一天，过成自己的好时光。',
            'source': '校园一言',
            'priority': 100,
          },
          {'id': 'visual-second', 'text': '慢慢来，每一步都有意义。'},
        ],
      }),
      'academic_calendar_snapshot_v1_$_term': calendar.encode(),
      'academic_calendar_checked_at_v1_$_term': now.millisecondsSinceEpoch,
      'user_info_$_user': jsonEncode({
        'username': '2026001001',
        'userRealName': '陈同学',
        'userCustomSetting': {'campusName': '花溪校区'},
      }),
    });
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    PackageInfo.setMockInitialValues(
      appName: 'CQUT Helper',
      packageName: 'com.example.cqut_helper',
      version: '1.2.1',
      buildNumber: '2015',
      buildSignature: '',
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel(
        'be.tramckrijte.workmanager/foreground_channel_work_manager',
      ),
      (_) async => null,
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (_) async => null,
    );
    // Feed the real cache reader deterministic rows through its platform boundary.
    // Every screenshot still renders the production page and its normal widgets.
    messenger.setMockMethodCallHandler(
      const MethodChannel('com.tekartik.sqflite'),
      (call) async {
        final args = call.arguments as Map?;
        switch (call.method) {
          case 'getDatabasesPath':
            return Directory.systemTemp.path;
          case 'openDatabase':
            return {
              'id': (args?['path'] as String? ?? '').contains('customizations')
                  ? 2
                  : 1,
            };
          case 'query':
            final sql = args?['sql'] as String? ?? '';
            if (sql.contains('COUNT(')) {
              return [
                {'count': 1},
              ];
            }
            if (sql.contains(' AS bytes')) {
              return [
                {'bytes': 512},
              ];
            }
            if (sql.contains('user_version')) {
              return [
                {'user_version': 2},
              ];
            }
            if (sql.contains('cache_meta')) {
              return [
                {'value': '1'},
              ];
            }
            if (sql.contains('schedule_weeks')) {
              if (!_scheduleAvailable) return <Map<String, Object?>>[];
              final arguments = args?['arguments'] as List? ?? const [];
              if (sql.contains('week_num = ?') &&
                  arguments.length >= 3 &&
                  arguments[2] != _scheduleRow['week_num']) {
                return <Map<String, Object?>>[];
              }
              return [_scheduleRow];
            }
            return <Map<String, Object?>>[];
          case 'execute':
            if ((args?['sql'] as String? ?? '').startsWith('BEGIN')) {
              return {'transactionId': 1};
            }
            return null;
          default:
            return null;
        }
      },
    );
  });

  tearDown(() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    for (final name in [
      'plugins.it_nomads.com/flutter_secure_storage',
      'com.tekartik.sqflite',
      'cqut/course_reminders',
      'be.tramckrijte.workmanager/foreground_channel_work_manager',
    ]) {
      messenger.setMockMethodCallHandler(MethodChannel(name), null);
    }
    CourseReminderMode.debugIsAndroidOverride = null;
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets(
    'cached schedule keeps onboarding and courses after refresh fails',
    (tester) async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('onboarding_is_new_user', true);
      final onboarding = OnboardingManager.instance;
      await onboarding.initialize();
      await prefs.setString('schedule_message_history_v1_$_user', '[]');

      await _pumpPage(
        tester,
        const ClassscheduleView(),
        320,
        Brightness.light,
        1.6,
      );
      expect(onboarding.scheduleReady, isTrue);
      await _revealCachedCourse(tester);
      await tester.tap(find.widgetWithIcon(IconButton, Icons.refresh));
      await tester.pumpAndSettle();
      expect(onboarding.showScheduleHint, isTrue);
      expect(find.textContaining('点顶部周次'), findsOneWidget);
      expect(find.textContaining('数字图像处理', findRichText: true), findsWidgets);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await onboarding.dismissScheduleHint();
      await onboarding.dismissOptionalFeatures();
    },
  );
  testWidgets(
    'today widget cold navigation resolves a cross-week teaching date',
    (tester) async {
      final now = DateTime.now();
      final target = now.add(const Duration(days: 8));
      await _setCalendar([
        AcademicCalendarDay(
          date: target,
          kind: AcademicCalendarDayKind.teachingDay,
          scheduleDate: DateTime(now.year, now.month, now.day),
          label: '调休安排',
        ),
      ]);
      WidgetNavigation.request.value = WidgetNavigationRequest(
        token: 10001,
        dayOffset: 0,
        date: DateTime(target.year, target.month, target.day),
      );
      addTearDown(() => WidgetNavigation.request.value = null);
      await _pumpPage(
        tester,
        const TodayScheduleView(),
        390,
        Brightness.light,
        1,
      );
      expect(find.text('${target.month}月${target.day}日课表'), findsOneWidget);
      expect(find.text('数字图像处理'), findsOneWidget);
      expect(find.textContaining('调休：原'), findsWidgets);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('回到今日'));
      await tester.pumpAndSettle();
      expect(find.text('今日'), findsOneWidget);
      expect(find.text('今日课程'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'today widget pending sync runs once after an empty initial load',
    (tester) async {
      _scheduleAvailable = false;
      final states = <String>[];
      WidgetUpdater.debugIsIOSOverride = true;
      WidgetUpdater.debugMethodInvoker = (_, arguments) async {
        final snapshot = jsonDecode(arguments['snapshotJson'] as String) as Map;
        states.add(snapshot['refresh']['state'] as String);
      };
      WidgetNavigation.request.value = const WidgetNavigationRequest(
        token: 10002,
        dayOffset: 0,
        action: 'sync',
      );
      addTearDown(() {
        WidgetUpdater.resetDebugOverrides();
        WidgetNavigation.request.value = null;
      });
      await _pumpPage(
        tester,
        const TodayScheduleView(),
        390,
        Brightness.light,
        1,
      );
      expect(states, ['loading', 'credential_invalid']);
      await tester.pump(const Duration(seconds: 1));
      expect(states, hasLength(2));
      expect(find.text('重新登录'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('today represents next course and finished day', (tester) async {
    final now = DateTime.now();
    final minute = now.hour * 60 + now.minute;
    final semantics = tester.ensureSemantics();
    final momentCard = find.byKey(const ValueKey('today-course-moment'));
    // Relative times exercise production countdown selection without changing
    // the page clock or adding a test-only production constructor.
    if (minute < 1420) {
      await _setTodayTimes(start: minute + 10, end: minute + 30);
      await _pumpPage(
        tester,
        const TodayScheduleView(),
        390,
        Brightness.light,
        1,
      );
      expect(find.text('下一节课'), findsOneWidget);
      expect(find.textContaining('10分钟'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await _capturePage(tester, 'today-next-light-390');
      final node = tester.getSemantics(momentCard).getSemanticsData();
      expect(node.hasAction(ui.SemanticsAction.tap), isTrue);
      expect(node.flagsCollection.isButton, isTrue);
      await tester.tap(find.text('下一节课'));
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsOneWidget);
      expect(find.text('编辑'), findsNothing);
      expect(find.text('删除'), findsNothing);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
    }
    if (minute > 30) {
      await _setTodayTimes(start: minute - 30, end: minute - 10);
      await _pumpPage(
        tester,
        const TodayScheduleView(),
        390,
        Brightness.dark,
        1,
      );
      expect(find.text('今日课程已结束'), findsOneWidget);
      expect(find.text('数字图像处理'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await _capturePage(tester, 'today-finished-dark-390');
      final node = tester.getSemantics(momentCard).getSemanticsData();
      expect(node.hasAction(ui.SemanticsAction.tap), isFalse);
      expect(node.flagsCollection.isButton, isFalse);
      await tester.tap(find.text('今日课程已结束'));
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    }
    semantics.dispose();
  });

  testWidgets('today ongoing main card opens read-only details at 320 and 2x', (
    tester,
  ) async {
    final now = DateTime.now();
    final minute = now.hour * 60 + now.minute;
    if (minute >= 1439) return;
    final semantics = tester.ensureSemantics();
    const name = '数字图像处理与计算机视觉综合实践课程设计';
    const location = '花溪校区第三教学楼与工程训练中心联合实验室 A 区 302';
    const note = '携带电脑与实验材料';
    final data = _fixtureSchedule();
    data.eventList!.first
      ..eventName = name
      ..address = location
      ..note = note;
    _replaceFixtureSchedule(data);
    await _setTodayTimes(start: minute, end: minute + 1);
    await _pumpPage(tester, const TodayScheduleView(), 320, Brightness.dark, 2);
    expect(find.text('正在上课'), findsOneWidget);
    final momentCard = find.byKey(const ValueKey('today-course-moment'));
    expect(
      tester
          .getSemantics(momentCard)
          .getSemanticsData()
          .hasAction(ui.SemanticsAction.tap),
      isTrue,
    );
    expect(tester.takeException(), isNull);
    await _capturePage(tester, 'today-ongoing-dark-320-2x');
    await tester.tap(find.text('正在上课'));
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsOneWidget);
    expect(find.textContaining(location), findsWidgets);
    expect(find.textContaining(note), findsWidgets);
    expect(find.text('编辑'), findsNothing);
    expect(find.text('删除'), findsNothing);
    expect(tester.takeException(), isNull);
    await _capturePage(tester, 'today-ongoing-detail-dark-320-2x');
    await tester.pumpWidget(const SizedBox.shrink());
    semantics.dispose();
  });

  for (final granted in [true, false]) {
    testWidgets('notification readiness 320 2x permission $granted', (
      tester,
    ) async {
      _mockReminderPermissions(granted: granted);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(ScheduleSettingsManager.remindersEnabledKey, true);
      await prefs.setString(
        'schedule_course_reminder_status_v1',
        jsonEncode(
          CourseReminderStatus(
            enabled: true,
            ready: true,
            reason: '提醒已安排',
            scheduledCount: 4,
            cachedWeekCount: 2,
            expectedWeekCount: 2,
            nextReminderAt: DateTime.now().add(const Duration(hours: 1)),
            updatedAt: DateTime.now(),
          ).toJson(),
        ),
      );
      await _pumpPage(
        tester,
        const NotificationSettingsPage(
          scope: SettingsScheduleScope(userId: _user, yearTerm: _term),
        ),
        320,
        granted ? Brightness.light : Brightness.dark,
        2,
      );
      await tester.ensureVisible(find.text('提醒就绪状态'));
      await tester.pumpAndSettle();
      expect(find.text('电池优化'), findsNothing);
      expect(tester.takeException(), isNull);
      await _capturePage(
        tester,
        granted
            ? 'notifications-ready-light-320-2x'
            : 'notifications-missing-dark-320-2x',
      );
      if (!granted) {
        await tester.ensureVisible(find.text('通知权限'));
        await tester.pumpAndSettle();
        expect(find.text('未授权'), findsOneWidget);
        expect(find.text('去设置').hitTestable(), findsOneWidget);
        await _capturePage(tester, 'notifications-permission-dark-320-2x');
      } else {
        await tester.ensureVisible(find.text('系统与后台设置'));
        await tester.pumpAndSettle();
        await _capturePage(tester, 'notifications-collapsed-light-320-2x');
        await tester.tap(find.text('系统与后台设置'));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('电池优化'));
        await tester.pumpAndSettle();
        expect(find.text('电池优化').hitTestable(), findsOneWidget);
        await _capturePage(tester, 'notifications-expanded-light-320-2x');
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('messages unread expansion 320 2x remains readable', (
    tester,
  ) async {
    await _pumpPage(tester, const MessageCenterPage(), 320, Brightness.dark, 2);
    final record = find.byKey(const ValueKey('message-visual-change'));
    await tester.ensureVisible(record);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await _capturePage(tester, 'messages-unread-dark-320-2x');
    final expansion = find.descendant(
      of: record,
      matching: find.byType(ExpansionTile),
    );
    await tester.tap(
      find.descendant(of: expansion, matching: find.text('第7周课表有变更')),
    );
    await tester.pumpAndSettle();
    final change = find.textContaining('数字图像处理：上课地点调整为第三教学楼 302');
    await tester.ensureVisible(change);
    await tester.pumpAndSettle();
    expect(change.hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
    await _capturePage(tester, 'messages-expanded-dark-320-2x');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('messages open cached week through Main lazy schedule tab', (
    tester,
  ) async {
    ScheduleUpdateIntents.openWeek.value = null;
    await _pumpPage(tester, const MainPage(), 390, Brightness.light, 1);
    expect(
      tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
      2,
    );
    expect(find.byType(ClassscheduleView), findsNothing);
    await tester.ensureVisible(find.text('消息中心'));
    await tester.tap(find.text('消息中心'));
    await tester.pumpAndSettle();
    final record = find.byKey(const ValueKey('message-visual-change'));
    await tester.ensureVisible(record);
    await tester.tap(
      find.descendant(of: record, matching: find.text('第7周课表有变更')),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('查看该周课表'));
    await tester.tap(find.text('查看该周课表'));
    await tester.pumpAndSettle();
    expect(find.byType(MessageCenterPage), findsNothing);
    expect(
      tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
      1,
    );
    expect(find.byType(ClassscheduleView), findsOneWidget);
    await _revealCachedCourse(tester);
    expect(ScheduleUpdateIntents.openWeek.value, isNull);
    expect(tester.takeException(), isNull);
    await _capturePage(tester, 'messages-open-week-light-390');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  if (_capture) {
    for (final (label, brightness) in [
      ('light-390', Brightness.light),
      ('dark-390', Brightness.dark),
    ]) {
      testWidgets('settings preview $label opens the redesigned menus', (
        tester,
      ) async {
        await _pumpPage(tester, const MineView(), 390, brightness, 1);
        await _capturePage(tester, 'mine-$label');
        await tester.ensureVisible(find.text('设置'));
        await tester.tap(find.text('设置'));
        await tester.pumpAndSettle();
        expect(find.byType(AppSettingsPage), findsOneWidget);
        expect(find.text('关于应用').hitTestable(), findsOneWidget);
        await _capturePage(tester, 'settings-$label');

        await tester.tap(find.text('外观与启动'));
        await tester.pumpAndSettle();
        expect(find.text('自定义字体').hitTestable(), findsOneWidget);
        await _capturePage(tester, 'settings-appearance-$label');
        await tester.tap(find.text('主题模式'));
        await tester.pumpAndSettle();
        expect(find.text('深色模式').hitTestable(), findsOneWidget);
        expect(find.byIcon(Icons.check_rounded), findsOneWidget);
        await _capturePage(tester, 'settings-theme-mode-$label');
        await tester.tap(find.byType(BackButton));
        await tester.pumpAndSettle();
        await tester.tap(find.byType(BackButton));
        await tester.pumpAndSettle();

        await tester.tap(find.text('教务查询'));
        await tester.pumpAndSettle();
        expect(find.text('教务查询').hitTestable(), findsOneWidget);
        await _capturePage(tester, 'settings-query-service-$label');

        await tester.pumpWidget(const SizedBox.shrink());
        await _pumpPage(tester, const ClassscheduleView(), 390, brightness, 1);
        await _revealCachedCourse(tester);
        await _captureScheduleActions(tester, label);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 200));
      });
    }
  }

  for (final scenario in [
    ('dark-320-2x', Brightness.dark, 320.0, 2.0),
    ('light-320-2x', Brightness.light, 320.0, 2.0),
    ('light-390-normal', Brightness.light, 390.0, 1.0),
  ]) {
    final (label, brightness, width, scale) = scenario;
    testWidgets('schedule inline notice compact $label', (tester) async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        ScheduleUpdateWorker.pendingKeyForUser(_user),
        jsonEncode({
          'yearTerm': _term,
          'changes': [
            {
              'weekNum': '7',
              'lines': [
                '**数字图像处理**从周三第1-2节调课到**周六第1-2节**，地点为**第三教学楼302**。',
                '**操作系统**从周四第5-6节调课到**周六第5-6节**，地点为**实验楼201**。',
              ],
            },
          ],
        }),
      );
      await _pumpPage(
        tester,
        ClassscheduleView(controller: _NoticeVisualController()),
        width,
        brightness,
        scale,
      );
      expect(find.text('2条调课通知'), findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
      await _revealCachedCourse(tester);
      expect(tester.takeException(), isNull);
      await _capturePage(tester, 'schedule-inline-notice-$label');
      await tester.tap(
        find.byKey(const ValueKey('schedule-inline-notice-summary')),
      );
      await tester.pumpAndSettle();
      expect(
        find.textContaining('第三教学楼302', findRichText: true),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await _capturePage(tester, 'schedule-inline-notice-detail-$label');
      await tester.tap(find.text('知道了'));
      await tester.pumpAndSettle();
      expect(find.text('2条调课通知'), findsNothing);
      expect(find.byType(BottomSheet), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('account login field feedback 320 2x', (tester) async {
    await _pumpPage(tester, const LoginPage(), 320, Brightness.light, 2);
    await tester.enterText(find.widgetWithText(TextFormField, '账号'), '');
    await tester.enterText(find.widgetWithText(TextFormField, '密码'), '');
    await tester.ensureVisible(find.text('登录'));
    await tester.tap(find.text('登录'));
    await tester.pumpAndSettle();
    expect(find.text('请输入账号'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await _capturePage(tester, 'account-login-feedback-light-320-2x');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('account recovery stages 320 2x', (tester) async {
    final api = _VisualRecoveryApi();
    await _pumpPage(
      tester,
      ForgetPasswordPage(api: api),
      320,
      Brightness.dark,
      2,
    );
    Finder field(String label) => find.widgetWithText(TextFormField, label);
    Future<void> tap(String label) async {
      await tester.ensureVisible(find.text(label));
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }

    await tester.enterText(field('手机号'), '13800138000');
    await tap('发送验证码');
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(find.text('修改手机号'), findsOneWidget);
    await _capturePage(tester, 'account-recovery-code-dark-320-2x');
    api.failure = '发送过于频繁，请稍后重试';
    await tap('重新发送验证码');
    expect(find.text('发送过于频繁，请稍后重试'), findsOneWidget);
    await tester.ensureVisible(find.text('发送过于频繁，请稍后重试'));
    await tester.pumpAndSettle();
    await _capturePage(tester, 'account-recovery-error-dark-320-2x');
    await tester.enterText(field('验证码'), '123456');
    await tap('验证验证码');
    await tester.enterText(field('新密码'), 'Abc12345');
    await tester.enterText(field('确认新密码'), 'Abc12346');
    await tap('重置密码');
    expect(find.text('两次输入的密码不一致'), findsOneWidget);
    expect(find.byTooltip('显示新密码'), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('重置密码'));
    await tester.pumpAndSettle();
    await _capturePage(tester, 'account-recovery-password-dark-320-2x');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('account cached profile feedback 320 2x', (tester) async {
    await _pumpPage(
      tester,
      MineView(userInfoLoader: _VisualProfileLoader()),
      320,
      Brightness.light,
      2,
    );
    await tester
        .widget<RefreshIndicator>(find.byType(RefreshIndicator))
        .onRefresh();
    await tester.pumpAndSettle();
    expect(find.text('陈同学'), findsOneWidget);
    expect(find.text('正在显示已保存的个人信息'), findsOneWidget);
    expect(find.text('重试').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
    await _capturePage(tester, 'account-profile-feedback-light-320-2x');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final state in [
    'no-courses',
    'holiday',
    'outside-week',
    'missing-source',
    'mapped',
  ]) {
    testWidgets('today $state preserves calendar meaning', (tester) async {
      final now = DateTime.now();
      final data = _fixtureSchedule();
      if (state == 'no-courses') data.eventList = [];
      if (state == 'outside-week') {
        for (var index = 0; index < data.weekDayList!.length; index++) {
          final date = now.add(Duration(days: 14 + index));
          data.weekDayList![index].weekDate =
              '${date.year}-${date.month}-${date.day}';
        }
      }
      if (state == 'holiday' ||
          state == 'missing-source' ||
          state == 'mapped') {
        final source = state == 'mapped'
            ? now.add(Duration(days: now.weekday == 7 ? -1 : 1))
            : now.add(const Duration(days: 28));
        if (state == 'mapped') {
          data.eventList = [
            data.eventList!.first..weekDay = '${source.weekday}',
          ];
        }
        await _setCalendar([
          AcademicCalendarDay(
            date: now,
            kind: state == 'holiday'
                ? AcademicCalendarDayKind.holiday
                : AcademicCalendarDayKind.teachingDay,
            label: state == 'holiday' ? '校历假日' : '调休安排',
            scheduleDate: state == 'holiday' ? null : source,
          ),
        ]);
      }
      _replaceFixtureSchedule(data);
      await _pumpPage(
        tester,
        const TodayScheduleView(),
        390,
        Brightness.light,
        1,
      );
      switch (state) {
        case 'no-courses':
          expect(find.text('今天没课'), findsOneWidget);
        case 'holiday':
          expect(find.text('今日放假'), findsOneWidget);
          expect(find.textContaining('校历假日'), findsOneWidget);
          expect(find.text('数字图像处理'), findsNothing);
        case 'outside-week':
          expect(find.text('当前不在教学周'), findsOneWidget);
        case 'missing-source':
          expect(find.text('调休课表尚未加载'), findsOneWidget);
          expect(find.text('数字图像处理'), findsNothing);
        case 'mapped':
          expect(find.text('数字图像处理'), findsWidgets);
          expect(find.textContaining('调休：原'), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
      await _capturePage(tester, 'today-$state-light-390');
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('today missing credentials offers retry and login', (
    tester,
  ) async {
    _scheduleAvailable = false;
    await _pumpPage(
      tester,
      const TodayScheduleView(),
      320,
      Brightness.light,
      1.6,
    );
    expect(find.text('重试'), findsOneWidget);
    expect(find.text('重新登录'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await _capturePage(tester, 'today-error-light-320-large');
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('重新登录'), findsOneWidget);
    await tester.tap(find.text('重新登录'));
    await tester.pumpAndSettle();
    expect(find.byType(LoginPage), findsOneWidget);
    expect(
      tester.widget<LoginPage>(find.byType(LoginPage)).reauthenticate,
      isTrue,
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'today cached credential failure opens reauthentication and preserves courses',
    (tester) async {
      final controller = _TodayRecoveryController()
        ..failure = StateError('401 credential invalid');
      await _pumpPage(
        tester,
        TodayScheduleView(controller: controller),
        320,
        Brightness.light,
        2,
      );
      expect(controller.requests, 1);
      expect(find.text('数字图像处理'), findsWidgets);
      final login = find.widgetWithText(TextButton, '重新登录');
      await tester.ensureVisible(login);
      await Scrollable.ensureVisible(
        tester.element(find.text('请重新登录后刷新，正在显示已保存课表。')),
        alignment: 0.1,
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await _capturePage(tester, 'today-cached-credential-light-320-2x');
      await tester.tap(login);
      await tester.pumpAndSettle();
      expect(
        tester.widget<LoginPage>(find.byType(LoginPage)).reauthenticate,
        isTrue,
      );
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(controller.requests, 1);
      expect(find.text('数字图像处理'), findsWidgets);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'today cached network failure retries once and retains content while pending',
    (tester) async {
      final controller = _TodayRecoveryController();
      await _pumpPage(
        tester,
        TodayScheduleView(controller: controller),
        320,
        Brightness.dark,
        2,
      );
      expect(controller.requests, 1);
      expect(find.text('刷新失败，正在显示已保存课表。'), findsOneWidget);
      final retry = find.widgetWithText(TextButton, '重试');
      await tester.ensureVisible(retry);
      await Scrollable.ensureVisible(
        tester.element(find.text('刷新失败，正在显示已保存课表。')),
        alignment: 0.1,
      );
      await tester.pumpAndSettle();
      await _capturePage(tester, 'today-cached-network-dark-320-2x');
      controller.pending = Completer<ScheduleData>();
      final previousAction = tester.widget<TextButton>(retry).onPressed!;
      previousAction();
      previousAction();
      await tester.pump();
      expect(controller.requests, 2);
      expect(find.text('数字图像处理'), findsWidgets);
      expect(tester.widget<TextButton>(retry).onPressed, isNull);
      // Pull-to-refresh shares the same guard as the banner action.
      tester
          .widget<RefreshIndicator>(find.byType(RefreshIndicator))
          .onRefresh();
      await tester.pump();
      expect(controller.requests, 2);
      controller.pending!.complete(_fixtureSchedule());
      await tester.pumpAndSettle();
      expect(find.text('刷新失败，正在显示已保存课表。'), findsNothing);
      expect(find.text('数字图像处理'), findsWidgets);
      expect(tester.takeException(), isNull);
    },
  );

  for (final scene in [
    ('light-320-2x', Brightness.light, 320.0, 2.0, false),
    ('dark-320-2x', Brightness.dark, 320.0, 2.0, false),
    ('light-390-normal', Brightness.light, 390.0, 1.0, false),
    ('dark-320-2x-makeup', Brightness.dark, 320.0, 2.0, true),
  ]) {
    final (label, brightness, width, scale, makeup) = scene;
    testWidgets(
      'schedule image background $label keeps course cards readable',
      (tester) async {
        final background = ScheduleLayoutSettings(
          backgroundImagePath: '${Directory.current.path}/lib/assets/Icon.png',
          backgroundOpacity: 0.25,
          cardOpacity: 0.65,
        );
        final data = _fixtureSchedule();
        data.eventList!.first.address = '花溪校区 学院工程实验综合教学中心及计算机开放实验区域弘远楼A302';
        if (makeup) data.eventList!.first.weekDay = '1';
        _replaceFixtureSchedule(data);
        final prefs = await SharedPreferences.getInstance();
        if (makeup) {
          await prefs.setBool('schedule_show_weekend', false);
          final now = DateTime.now();
          final monday = DateTime(
            now.year,
            now.month,
            now.day,
          ).subtract(Duration(days: now.weekday - 1));
          await _setCalendar([
            AcademicCalendarDay(
              date: monday.add(const Duration(days: 5)),
              scheduleDate: monday,
              kind: AcademicCalendarDayKind.teachingDay,
              label: '调休补课',
            ),
          ]);
        }
        final analyzedBrightness = await tester.runAsync(
          () => ScheduleBackgroundBrightnessAnalyzer.analyzePath(
            background.backgroundImagePath!,
          ),
        );
        expect(analyzedBrightness, isNotNull);
        await prefs.setString(
          ScheduleSettingsManager.analyzedBackgroundBrightnessKey,
          analyzedBrightness!.name,
        );
        await prefs.setDouble('schedule_card_opacity', background.cardOpacity);
        await prefs.setString(
          ScheduleSettingsManager.backgroundImagePathKey,
          background.backgroundImagePath!,
        );
        await prefs.setDouble(
          ScheduleSettingsManager.backgroundOpacityKey,
          background.backgroundOpacity,
        );
        await prefs.setInt(
          ScheduleSettingsManager.backgroundOpacitySemanticsVersionKey,
          2,
        );
        await _pumpPage(
          tester,
          const ClassscheduleView(),
          width,
          brightness,
          scale,
          scheduleBackground: background,
        );
        await _revealCachedCourse(tester);
        expect(find.byType(ScheduleBackground), findsWidgets);
        if (makeup) {
          expect(find.text('本周有周末补课，已临时显示周末课表'), findsOneWidget);
          expect(
            tester.getSize(find.byTooltip('关闭周末课程和补课提示')).width,
            greaterThanOrEqualTo(48),
          );
        }
        expect(tester.takeException(), isNull);
        await _capturePage(tester, 'schedule-image-$label-course');
        if (makeup) {
          final horizontal = find
              .byWidgetPredicate(
                (widget) =>
                    widget is SingleChildScrollView &&
                    widget.scrollDirection == Axis.horizontal,
              )
              .hitTestable()
              .first;
          await tester.drag(horizontal, const Offset(-1000, 0));
          await tester.pumpAndSettle();
          expect(find.text('周日').hitTestable(), findsOneWidget);
          expect(find.byTooltip('关闭周末课程和补课提示').hitTestable(), findsOneWidget);
          await _capturePage(tester, 'schedule-image-$label-sunday');
        }
      },
    );
  }

  for (final scenario in [
    ('light-320-large', Brightness.light, 320.0, 1.6),
    ('dark-320-large', Brightness.dark, 320.0, 1.6),
  ]) {
    final (label, brightness, width, scale) = scenario;

    testWidgets('login $label keeps inputs and password toggle usable', (
      tester,
    ) async {
      await _pumpPage(tester, const LoginPage(), width, brightness, scale);
      await tester.enterText(find.byType(TextFormField).first, '2026001001');
      await tester.enterText(
        find.byType(TextFormField).last,
        'example-password',
      );
      await tester.ensureVisible(find.byTooltip('显示密码'));
      await tester.tap(find.byTooltip('显示密码'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(find.byType(TextField).last).obscureText,
        isFalse,
      );
      expect(find.text('2026001001'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await _capturePage(tester, 'login-$label');
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets(
      'mine $label opens settings and preserves the profile on return',
      (tester) async {
        await _pumpPage(tester, const MineView(), width, brightness, scale);
        expect(find.text('陈同学'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await _capturePage(tester, 'mine-$label');
        await tester.ensureVisible(find.text('设置'));
        await tester.tap(find.text('设置'));
        await tester.pumpAndSettle();
        expect(find.byType(AppSettingsPage), findsOneWidget);
        expect(tester.takeException(), isNull);
        await _capturePage(tester, 'settings-$label');
        await tester.tap(find.byType(BackButton));
        await tester.pumpAndSettle();
        expect(find.text('陈同学'), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets('today long content $label opens details and refreshes cache', (
      tester,
    ) async {
      const name = '数字图像处理与计算机视觉综合实践课程设计';
      const location = '花溪校区第三教学楼与工程训练中心联合实验室 A 区 302';
      const note = '请携带笔记本电脑，提前阅读实验指导书，准备本周课程汇报材料。';
      final data = _fixtureSchedule();
      data.eventList!.first
        ..eventName = name
        ..address = location
        ..note = note;
      data.eventList!.last
        ..memberName = null
        ..address = null
        ..note = null;
      _replaceFixtureSchedule(data);
      await _pumpPage(
        tester,
        const TodayScheduleView(),
        width,
        brightness,
        scale,
      );
      expect(find.text(name), findsWidgets);
      expect(tester.takeException(), isNull);
      await _capturePage(tester, 'today-long-$label');

      // Open the real course row rather than testing the dialog in isolation.
      final course = find.text(name).last;
      await tester.ensureVisible(course);
      await tester.pumpAndSettle();
      expect(course.hitTestable(), findsOneWidget);
      await tester.tap(course);
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsOneWidget);
      expect(find.textContaining(location), findsWidgets);
      expect(find.textContaining(note), findsWidgets);
      expect(tester.takeException(), isNull);
      await tester.tapAt(const Offset(4, 4));
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsNothing);

      final quote = find.text('换一句');
      await tester.scrollUntilVisible(quote, 240);
      await tester.pumpAndSettle();
      expect(find.text('地点：null'), findsNothing);
      expect(find.text('教师：null'), findsNothing);
      expect(tester.takeException(), isNull);
      await _capturePage(tester, 'today-long-list-end-$label');
      await tester.tap(quote);
      await tester.pumpAndSettle();
      expect(find.text('慢慢来，每一步都有意义。'), findsOneWidget);
      expect(find.text('把平凡的每一天，过成自己的好时光。'), findsNothing);

      await tester.drag(find.byType(ListView).first, const Offset(0, 2400));
      await tester.pumpAndSettle();
      await tester.drag(find.byType(ListView).first, const Offset(0, 500));
      await tester.pumpAndSettle();
      expect(find.text(name), findsWidgets);
      expect(find.text('请重新登录后刷新，正在显示已保存课表。'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('schedule $label loads the real page and opens both pickers', (
      tester,
    ) async {
      await _pumpPage(
        tester,
        const ClassscheduleView(),
        width,
        brightness,
        scale,
      );
      expect(find.textContaining('数字图像处理', findRichText: true), findsWidgets);
      expect(find.byType(ScheduleLayoutPreview), findsNothing);
      await _revealCachedCourse(tester);
      expect(tester.takeException(), isNull);
      await _capturePage(tester, 'schedule-$label');
      if (_capture) await _captureScheduleActions(tester, label);
      await tester.tap(find.byTooltip('第7周'));
      await tester.pumpAndSettle();
      expect(find.text('选择周次'), findsOneWidget);
      await _capturePage(tester, 'week-picker-$label');
      final lastWeek = find.text('第 20 周');
      await tester.ensureVisible(lastWeek);
      await tester.pumpAndSettle();
      expect(lastWeek.hitTestable(), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('$_term学期'));
      await tester.pumpAndSettle();
      expect(find.text('选择学期'), findsOneWidget);
      expect(find.textContaining(_term), findsWidgets);
      expect(tester.takeException(), isNull);
      await _capturePage(tester, 'term-picker-$label');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 200));
    });

    if (brightness == Brightness.light) {
      const scope = SettingsScheduleScope(userId: _user, yearTerm: _term);
      for (final page in <(String, Widget, String)>[
        (
          'settings-courses',
          const ScheduleCoursesSettingsPage(scope: scope),
          '周末',
        ),
        (
          'settings-notifications',
          const NotificationSettingsPage(scope: scope),
          '课前提醒',
        ),
        ('settings-appearance', const AppearanceStartupSettingsPage(), '主题模式'),
        (
          'settings-diagnostics',
          SyncDiagnosticsPage(service: _VisualSyncDiagnosticsService()),
          '同步与修复',
        ),
        ('settings-backup', const BackupRestorePage(), '导出备份文件'),
        ('settings-storage', const ClearCachePage(), '课表缓存'),
        ('settings-about', const AboutSettingsPage(), '版本 1.2.1'),
      ]) {
        testWidgets('${page.$1} $label loads content and scrolls to the end', (
          tester,
        ) async {
          await _pumpPage(tester, page.$2, width, brightness, scale);
          expect(find.text(page.$3), findsWidgets);
          if (page.$1 == 'settings-diagnostics') {
            expect(find.text('提醒就绪状态'), findsOneWidget);
            await tester.scrollUntilVisible(find.text('调课通知增强'), 250);
            await tester.pumpAndSettle();
            expect(find.text('调课通知增强').hitTestable(), findsOneWidget);
            final backgroundSettings = find.widgetWithText(
              TextButton,
              '电池与后台设置',
            );
            expect(
              tester.widget<TextButton>(backgroundSettings).onPressed,
              isNotNull,
            );
          }
          expect(find.byType(CircularProgressIndicator), findsNothing);
          expect(tester.takeException(), isNull, reason: page.$1);
          await _capturePage(tester, '${page.$1}-$label');
          await tester.drag(
            find.byType(ListView).first,
            const Offset(0, -2400),
          );
          await tester.pumpAndSettle();
          expect(
            tester.takeException(),
            isNull,
            reason: '${page.$1} after scroll',
          );
          await _capturePage(tester, '${page.$1}-end-$label');
          if (page.$1 == 'settings-diagnostics') {
            await tester.tap(find.text('查看详情'));
            await tester.pumpAndSettle();
            final backgroundSuccess = find.textContaining('后台最近成功：');
            await tester.ensureVisible(backgroundSuccess);
            await tester.pumpAndSettle();
            expect(backgroundSuccess.hitTestable(), findsOneWidget);
            expect(
              tester.takeException(),
              isNull,
              reason: '${page.$1} details expanded',
            );
            await _capturePage(tester, '${page.$1}-details-$label');
          }
          await tester.pumpWidget(const SizedBox.shrink());
        });
      }
    }

    testWidgets('layout $label keeps preview and save actions available', (
      tester,
    ) async {
      await _pumpPage(
        tester,
        const ScheduleCoursesSettingsPage(
          scope: SettingsScheduleScope(userId: _user, yearTerm: _term),
        ),
        width,
        brightness,
        scale,
      );
      final entry = find.byKey(
        const ValueKey('schedule-layout-settings-entry'),
      );
      await tester.ensureVisible(entry);
      await tester.tap(entry);
      await tester.pumpAndSettle();
      expect(find.byType(ScheduleLayoutPreview), findsOneWidget);
      expect(find.text('保存'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await _capturePage(tester, 'settings-layout-$label');
      await tester.ensureVisible(find.text('显示网格线'));
      await tester.pumpAndSettle();
      expect(find.text('显示网格线').hitTestable(), findsOneWidget);
      await tester.tap(find.text('显示网格线'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, '重置'));
      await tester.pumpAndSettle();
      expect(find.text('确认重置'), findsOneWidget);
      expect(find.text('取消').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
      await _capturePage(tester, 'layout-reset-$label');
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, '保存'));
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pumpAndSettle();
      expect(find.text('布局与外观已保存'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('messages and announcements $label show fixture content', (
      tester,
    ) async {
      await _pumpPage(
        tester,
        const MessageCenterPage(),
        width,
        brightness,
        scale,
      );
      expect(find.text('暂无课表变更记录'), findsNothing);
      expect(find.text('课表变更记录'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await _capturePage(tester, 'messages-$label');
      await tester.ensureVisible(find.byType(ExpansionTile));
      await tester.tap(find.byType(ExpansionTile));
      await tester.pumpAndSettle();
      final change = find.textContaining('数字图像处理：上课地点调整为第三教学楼 302');
      await tester.ensureVisible(change);
      expect(change.hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
      await _capturePage(tester, 'messages-expanded-$label');
      await _pumpPage(
        tester,
        const AnnouncementListPage(),
        width,
        brightness,
        scale,
      );
      expect(find.text('秋季学期课表使用说明'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(tester.takeException(), isNull);
      await _capturePage(tester, 'announcements-$label');
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets(
      'password recovery and course editor $label expose primary actions',
      (tester) async {
        await _pumpPage(
          tester,
          const ForgetPasswordPage(),
          width,
          brightness,
          scale,
        );
        await tester.enterText(find.byType(TextFormField), '13800138000');
        await tester.ensureVisible(find.text('发送验证码'));
        expect(find.text('发送验证码').hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
        await _capturePage(tester, 'password-recovery-$label');
        await _pumpPage(
          tester,
          CustomCourseEditorPage(
            userId: _user,
            encryptedPassword: 'fixture',
            yearTerm: _term,
            availableWeeks: List.generate(20, (index) => index + 1),
            initial: EventItem(
              eventName: '数字图像处理实验',
              memberName: '张老师',
              address: '第三教学楼 302',
              weekList: const ['7'],
              weekDay: '3',
              sessionStart: '5',
              sessionLast: '2',
              eventID: 'fixture',
            ),
          ),
          width,
          brightness,
          scale,
        );
        expect(find.text('数字图像处理实验'), findsOneWidget);
        expect(find.text('保存').hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
        await _capturePage(tester, 'custom-course-$label');
        await tester.drag(find.byType(ListView), const Offset(0, -2400));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await _capturePage(tester, 'custom-course-end-$label');
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets('theme sheet $label scrolls to its color controls', (
      tester,
    ) async {
      await ThemeManager().setSystemColor(true);
      await _pumpPage(
        tester,
        Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showThemeSettingsSheet(context),
              child: const Text('打开主题'),
            ),
          ),
        ),
        width,
        brightness,
        scale,
      );
      await tester.tap(find.text('打开主题'));
      await tester.pumpAndSettle();
      expect(find.text('主题设置'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await _capturePage(tester, 'theme-sheet-$label');
      await tester.ensureVisible(find.text('跟随系统主题色'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('跟随系统主题色'));
      await tester.pumpAndSettle();
      expect(find.text('主题颜色'), findsOneWidget);
      await tester.drag(
        find.byType(SingleChildScrollView).last,
        const Offset(0, -900),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final colorPalette = find.descendant(
        of: find.byType(ThemeSettingsSheet),
        matching: find.byType(Wrap),
      );
      final colorControls = find.descendant(
        of: colorPalette,
        matching: find.byType(GestureDetector),
      );
      expect(colorControls.last.hitTestable(), findsOneWidget);
      await _capturePage(tester, 'theme-sheet-colors-$label');
      await tester.pumpWidget(const SizedBox.shrink());
    });

    if (brightness == Brightness.light) {
      testWidgets('background crop $label decodes an image fixture', (
        tester,
      ) async {
        await _pumpPage(
          tester,
          ScheduleBackgroundCropPage(
            imagePath: '${Directory.current.path}/lib/assets/Icon.png',
            targetAspectRatio: width / 844,
          ),
          width,
          brightness,
          scale,
        );
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 100));
        });
        await tester.pumpAndSettle();
        expect(find.text('无法读取图片，请重新选择背景图片'), findsNothing);
        expect(find.byType(RawImage), findsOneWidget);
        expect(find.text('确定裁切').hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
        await _capturePage(tester, 'background-crop-$label');
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }
  }

  for (final (label, brightness, width, scale) in [
    ('light-320-large', Brightness.light, 320.0, 1.6),
    ('dark-320-large', Brightness.dark, 320.0, 1.6),
    if (_capture) ...[
      ('light-390', Brightness.light, 390.0, 1.0),
      ('dark-390', Brightness.dark, 390.0, 1.0),
    ],
  ]) {
    testWidgets('main $label keeps navigation visible and tabs alive', (
      tester,
    ) async {
      await _pumpPage(tester, const MainPage(), width, brightness, scale);
      expect(find.byType(NavigationBar), findsOneWidget);
      expect(find.text('陈同学'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await _capturePage(tester, 'main-mine-$label');
      final navigation = find.byType(NavigationBar);
      Finder tab(String name) =>
          find.descendant(of: navigation, matching: find.text(name));
      await tester.tap(tab('课表'));
      await tester.pumpAndSettle();
      expect(find.byType(ClassscheduleView), findsOneWidget);
      expect(find.textContaining('数字图像处理', findRichText: true), findsWidgets);
      for (final day in ['周一', '周二', '周三', '周四', '周五', '周六', '周日']) {
        expect(find.text(day), findsOneWidget);
      }
      await _revealCachedCourse(tester);
      expect(tester.takeException(), isNull);
      await _capturePage(tester, 'main-schedule-$label');
      final now = DateTime.now();
      final minute = now.hour * 60 + now.minute;
      final nextMinutes = (1438 - minute).clamp(0, 10);
      if (nextMinutes > 0) {
        await _setTodayTimes(start: minute + nextMinutes, end: minute + 30);
      }
      await tester.tap(tab('今日'));
      await tester.pumpAndSettle();
      expect(find.byType(TodayScheduleView), findsOneWidget);
      expect(find.text('数字图像处理'), findsWidgets);
      expect(tester.takeException(), isNull);
      await _capturePage(tester, 'main-today-$label');
      await tester.tap(tab('我的'));
      await tester.pumpAndSettle();
      expect(find.text('陈同学'), findsOneWidget);
      await tester.tap(tab('今日'));
      await tester.pumpAndSettle();
      expect(find.byType(TodayScheduleView), findsOneWidget);
      expect(find.text('数字图像处理'), findsWidgets);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 200));
    });
  }

  for (final (label, brightness, width, scale) in [
    ('light-320-large', Brightness.light, 320.0, 1.6),
    if (_capture) ...[
      ('dark-320-large', Brightness.dark, 320.0, 1.6),
      ('light-390', Brightness.light, 390.0, 1.0),
      ('dark-390', Brightness.dark, 390.0, 1.0),
    ],
  ]) {
    testWidgets('schedule settings $label aligns switches and action rows', (
      tester,
    ) async {
      await _pumpPage(
        tester,
        const ScheduleCoursesSettingsPage(
          scope: SettingsScheduleScope(userId: _user, yearTerm: _term),
        ),
        width,
        brightness,
        scale,
      );

      void expectAlignedRows(List<String> labels) {
        final firstTitle = find.text(labels.first);
        final group = find.ancestor(
          of: firstTitle,
          matching: find.byType(AppGroup),
        );
        final divider = find
            .descendant(of: group, matching: find.byType(Divider))
            .first;
        final textStart = tester.getTopLeft(divider).dx;
        final iconStarts = <double>{};
        for (final label in labels) {
          final title = find.text(label);
          final row = find.widgetWithText(ListTile, label);
          final icon = find.descendant(
            of: row,
            matching: find.byType(AppGroupIcon),
          );
          expect(tester.getTopLeft(title).dx, textStart);
          iconStarts.add(tester.getTopLeft(icon).dx);
        }
        expect(iconStarts, hasLength(1));
      }

      expectAlignedRows(['周末', '节次时间', '上课地点', '授课老师', '移除地点前的校区标识']);
      expect(tester.takeException(), isNull);
      await _capturePage(tester, 'settings-courses-$label');
      await tester.scrollUntilVisible(find.text('假期与调休'), 180);
      await tester.pumpAndSettle();
      expectAlignedRows(['教务查询', '假期与调休']);
      expect(find.byTooltip('刷新假期与调休').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
      await _capturePage(tester, 'settings-courses-end-$label');
    });
  }

  if (_capture) {
    testWidgets('main uses dark wallpaper chrome only in the schedule tab', (
      tester,
    ) async {
      final directory = Directory.systemTemp.createTempSync('cqut-wallpaper-');
      addTearDown(() => directory.deleteSync(recursive: true));
      final file = File('${directory.path}/dark.png');
      await tester.runAsync(() async {
        final recorder = ui.PictureRecorder();
        final canvas = Canvas(recorder);
        const bounds = Rect.fromLTWH(0, 0, 390, 844);
        canvas.drawRect(
          bounds,
          Paint()
            ..shader = ui.Gradient.linear(
              bounds.topLeft,
              bounds.bottomRight,
              const [Color(0xff182f46), Color(0xff34635a), Color(0xff192640)],
              const [0, .55, 1],
            ),
        );
        canvas.drawCircle(
          const Offset(310, 690),
          220,
          Paint()..color = const Color(0x66447586),
        );
        canvas.drawCircle(
          const Offset(20, 170),
          170,
          Paint()..color = const Color(0x55435c81),
        );
        final picture = recorder.endRecording();
        final image = await picture.toImage(390, 844);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        file.writeAsBytesSync(bytes!.buffer.asUint8List());
        image.dispose();
        picture.dispose();
      });
      final background = ScheduleLayoutSettings(
        backgroundImagePath: file.path,
        backgroundOpacity: 0.2,
        analyzedBackgroundBrightness: Brightness.dark,
      );
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(ScheduleSettingsManager.defaultHomeTabKey, 1);
      await prefs.setString(
        ScheduleSettingsManager.backgroundImagePathKey,
        file.path,
      );
      await prefs.setString(
        ScheduleSettingsManager.analyzedBackgroundBrightnessKey,
        Brightness.dark.name,
      );
      await prefs.setDouble(
        ScheduleSettingsManager.backgroundOpacityKey,
        background.backgroundOpacity,
      );
      await prefs.setInt(
        ScheduleSettingsManager.backgroundOpacitySemanticsVersionKey,
        2,
      );
      await _pumpPage(
        tester,
        const MainPage(),
        390,
        Brightness.light,
        1,
        scheduleBackground: background,
      );
      await _revealCachedCourse(tester);
      final navigation = find.byType(NavigationBar);
      final wallpaper = find.byType(ScheduleBackgroundLayer);
      expect(tester.widget<ScheduleBackgroundLayer>(wallpaper).visible, isTrue);
      expect(Theme.of(tester.element(navigation)).brightness, Brightness.dark);
      BoxDecoration navigationSurface() =>
          tester
                  .element(navigation)
                  .findAncestorWidgetOfExactType<DecoratedBox>()!
                  .decoration
              as BoxDecoration;
      expect(navigationSurface().color, Colors.transparent);
      expect(navigationSurface().border, isNull);
      expect(
        tester.widget<AppBar>(find.byType(AppBar)).backgroundColor,
        Colors.transparent,
      );
      expect(tester.takeException(), isNull);
      await _capturePage(tester, 'main-schedule-dark-wallpaper-light-app-390');

      final mine = find.widgetWithText(NavigationDestination, '我的');
      final mineIcon = find.descendant(of: mine, matching: find.byType(Icon));
      final mineLabel = find.descendant(of: mine, matching: find.text('我的'));
      final iconBounds = tester.getRect(mineIcon);
      final labelBounds = tester.getRect(mineLabel);
      void expectStableNavigation() {
        expect(tester.getRect(mineIcon), iconBounds);
        expect(tester.getRect(mineLabel), labelBounds);
      }

      await tester.tap(
        find.descendant(of: navigation, matching: find.text('今日')),
      );
      await tester.pump();
      expectStableNavigation();
      await tester.pump(const Duration(milliseconds: 150));
      expectStableNavigation();
      await tester.pumpAndSettle();
      expectStableNavigation();
      expect(
        tester.widget<ScheduleBackgroundLayer>(wallpaper).visible,
        isFalse,
      );
      expect(Theme.of(tester.element(navigation)).brightness, Brightness.light);
      expect(
        navigationSurface().color,
        AppTheme.groupSurface(tester.element(navigation)),
      );
      expect(tester.takeException(), isNull);
    });
  }
}

ScheduleData _fixtureSchedule() => ScheduleData.fromJson(
  (jsonDecode(_scheduleRow['raw_json'] as String) as Map)
      .cast<String, dynamic>(),
);

void _replaceFixtureSchedule(ScheduleData data) {
  final raw = jsonEncode(data.toJson());
  _scheduleRow = {
    ..._scheduleRow,
    'raw_json': raw,
    'checksum': ScheduleCacheDatabase.checksumFor(raw),
  };
}

Future<void> _setTodayTimes({required int start, required int end}) async {
  String clock(int minute) =>
      '${(minute ~/ 60).toString().padLeft(2, '0')}:${(minute % 60).toString().padLeft(2, '0')}';
  final endOfDay = end.clamp(start + 1, 1439);
  final gap = ((endOfDay - start) ~/ 3).clamp(0, 20);
  final prefs = await SharedPreferences.getInstance();
  await prefs.setString(
    'schedule_time_info_cache_v1',
    jsonEncode({
      'campusName': '花溪校区',
      'updatedAt': DateTime.now().millisecondsSinceEpoch,
      'items': [
        for (var session = 1; session <= 6; session++)
          CampusTimeInfo(
            campusName: '花溪校区',
            sessionNum: session,
            startTime: clock(session <= 2 ? start : start + gap * 2),
            endTime: clock(session <= 2 ? endOfDay - gap * 2 : endOfDay),
          ).toJson(),
      ],
    }),
  );
}

Future<void> _setCalendar(List<AcademicCalendarDay> days) async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.setString(
    'academic_calendar_snapshot_v1_$_term',
    AcademicCalendarSnapshot(
      schemaVersion: 1,
      yearTerm: _term,
      revision: 'visual-state',
      generatedAt: DateTime.now(),
      complete: true,
      days: days,
    ).encode(),
  );
}

Future<void> _revealCachedCourse(WidgetTester tester) async {
  final course = find.textContaining('数字图像处理', findRichText: true).first;
  await Scrollable.ensureVisible(tester.element(course), alignment: 0.5);
  await tester.pumpAndSettle();
  expect(course.hitTestable(), findsOneWidget);
  expect(find.byType(CircularProgressIndicator), findsNothing);
  expect(find.text('重试'), findsNothing);
}

Future<void> _pumpPage(
  WidgetTester tester,
  Widget page,
  double width,
  Brightness brightness,
  double scale, {
  bool settle = true,
  ScheduleLayoutSettings? scheduleBackground,
}) async {
  tester.view.physicalSize = Size(width, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    // Let any already-running prefetch interval observe controller disposal.
    await tester.pump(const Duration(milliseconds: 200));
  });
  final lightScheme = ColorScheme.fromSeed(seedColor: const Color(0xff467B6F));
  final darkScheme = ColorScheme.fromSeed(
    seedColor: const Color(0xff467B6F),
    brightness: Brightness.dark,
  );
  final lightTheme = AppTheme.light(lightScheme, fontFamily: _fontFamily);
  final darkTheme = AppTheme.dark(darkScheme, fontFamily: _fontFamily);
  final theme = brightness == Brightness.dark ? darkTheme : lightTheme;
  final app = RepaintBoundary(
    key: _captureKey,
    child: MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: theme,
      locale: const Locale('zh', 'CN'),
      supportedLocales: const [Locale('zh', 'CN')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      builder: (context, child) => AppThemeCatalog(
        lightTheme: lightTheme,
        darkTheme: darkTheme,
        child: MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
      ),
      home: page is ClassscheduleView && scheduleBackground != null
          ? Stack(
              fit: StackFit.expand,
              children: [
                ScheduleBackground(settings: scheduleBackground),
                page,
              ],
            )
          : page is ClassscheduleView
          ? ColoredBox(color: theme.scaffoldBackgroundColor, child: page)
          : page,
    ),
  );
  if (page is ScheduleBackgroundCropPage) {
    await tester.runAsync(() async {
      await tester.pumpWidget(app);
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
  } else {
    final backgroundPath = scheduleBackground?.backgroundImagePath;
    if (backgroundPath != null && backgroundPath.trim().isNotEmpty) {
      await tester.runAsync(
        () => ScheduleBackground.preloadFile(backgroundPath),
      );
    }
    await tester.pumpWidget(app);
  }
  if (_capture) {
    await tester.runAsync(() async {
      await precacheImage(
        const AssetImage('lib/assets/Icon.png'),
        tester.element(find.byKey(_captureKey)),
      );
    });
  }
  // File/image decoding and filesystem-backed cache size reads need actual
  // asynchronous work; fake widget time alone cannot complete these futures.
  for (var attempt = 0; attempt < 4; attempt++) {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 40));
    });
    await tester.pump();
  }
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void _mockReminderPermissions({required bool granted}) {
  CourseReminderMode.debugIsAndroidOverride = true;
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
        const MethodChannel('cqut/course_reminders'),
        (call) async => call.method == 'getStatus'
            ? <String, Object?>{
                'supported': true,
                'notificationGranted': granted,
                'exactAlarmGranted': true,
                'dndGranted': true,
                'batteryOptimizationIgnored': true,
                'autoModeActive': false,
              }
            : null,
      );
}

Future<void> _captureScheduleActions(WidgetTester tester, String label) async {
  _mockReminderPermissions(granted: true);
  await tester.tap(find.byTooltip('更多课表操作'));
  await tester.pumpAndSettle();
  expect(find.text('课表设置').hitTestable(), findsOneWidget);
  final reminder = find.widgetWithText(SwitchListTile, '全局课前提醒');
  expect(tester.widget<SwitchListTile>(reminder).onChanged, isNotNull);
  final weekend = find.text('周末').hitTestable();
  final time = find.text('节次时间').hitTestable();
  final location = find.text('上课地点').hitTestable();
  final teacher = find.text('授课老师').hitTestable();
  Rect tileRect(Finder text) => tester.getRect(
    find.ancestor(of: text, matching: find.byType(InkWell)).first,
  );
  expect(tileRect(weekend).top, tileRect(time).top);
  expect(tileRect(location).top, tileRect(teacher).top);
  expect(tileRect(weekend).bottom, lessThan(tileRect(location).top));
  await _capturePage(tester, 'schedule-actions-$label');
  await tester.tap(weekend);
  await tester.pumpAndSettle();
  final dialog = find.byType(AlertDialog);
  for (final mode in ['自动', '始终显示', '始终隐藏']) {
    expect(
      find.descendant(of: dialog, matching: find.text(mode)),
      findsOneWidget,
    );
  }
  await _capturePage(tester, 'schedule-weekend-selector-$label');
  await tester.binding.handlePopRoute();
  await tester.pumpAndSettle();
  await tester.binding.handlePopRoute();
  await tester.pumpAndSettle();
}

Future<void> _capturePage(WidgetTester tester, String name) async {
  if (!_capture) return;
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_captureKey),
  );
  await tester.runAsync(() async {
    final screenshot = await boundary.toImage(pixelRatio: 2);
    final bytes = await screenshot.toByteData(format: ui.ImageByteFormat.png);
    final directory = Directory('build/expressive-screenshots')
      ..createSync(recursive: true);
    File('${directory.path}/$name.png')
        .writeAsBytesSync(bytes!.buffer.asUint8List());
    screenshot.dispose();
  });
}
