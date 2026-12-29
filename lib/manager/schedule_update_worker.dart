import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cqut_helper/utils/notice_service_clock.dart';
import 'package:cqut_helper/api/schedule/schedule_api.dart';
import 'package:cqut_helper/manager/academic_calendar_manager.dart';
import 'package:cqut_helper/manager/credential_store.dart';
import 'package:cqut_helper/manager/exam_repository.dart';
import 'package:cqut_helper/manager/course_reminder_scheduler.dart';
import 'package:cqut_helper/manager/schedule_update_intents.dart';
import 'package:cqut_helper/manager/schedule_refresh_state.dart';
import 'package:cqut_helper/manager/schedule_notice_refresh_pipeline.dart';
import 'package:cqut_helper/manager/schedule_settings_manager.dart';
import 'package:cqut_helper/manager/schedule_update_worker_health.dart';
import 'package:cqut_helper/manager/schedule_update_worker_state_store.dart';
import 'package:cqut_helper/manager/schedule_update_worker_target.dart';
import 'package:cqut_helper/model/class_schedule_model.dart';
import 'package:cqut_helper/utils/app_logger.dart';
import 'package:cqut_helper/utils/diagnostic_error.dart';
import 'package:cqut_helper/utils/local_notifications.dart';
import 'package:cqut_helper/utils/schedule_date.dart';
import 'package:cqut_helper/utils/widget_updater.dart';
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:workmanager/workmanager.dart';
import 'package:dio/dio.dart';

export 'package:cqut_helper/manager/schedule_update_worker_health.dart';

@pragma('vm:entry-point')
void scheduleUpdateCallbackDispatcher() {
  ScheduleUpdateWorker.callbackDispatcher();
}

typedef _ForegroundConfig = ({
  String userId,
  bool noticesEnabled,
  bool examsEnabled,
});

class ScheduleUpdateWorker {
  static const String _taskName = 'schedule_notice_poll_task';
  static const String _immediateTaskUniqueName =
      'schedule_notice_poll_task_immediate';
  static const String _dailyTaskUniqueName = 'schedule_notice_poll_task_daily';
  static const String _fallbackTaskUniqueName =
      'schedule_notice_poll_task_fallback';
  static const String _calendarTaskName = 'academic_calendar_poll_task';
  static const String _calendarTaskUniqueName = 'academic_calendar_poll_daily';
  static const String _triggerCalendarDaily = 'academic_calendar_daily';
  static const String _triggerImmediate = 'immediate';
  static const String _triggerWidgetManual = 'widget_manual';
  static const String _triggerDaily9am = 'daily_9am';
  static const String _triggerFallbackNoon = 'fallback_noon';
  static const String _timeZoneOffset = '+08:00';
  static bool _loggerReady = false;
  static Future<void>? _foregroundSync;
  static _ForegroundConfig? _foregroundConfig;
  static _ForegroundConfig? _lastForegroundConfig;
  static DateTime? _lastForegroundSyncAt;
  static int _foregroundGeneration = 0;
  static Future<void> _androidSync = Future<void>.value();
  static int _androidSyncGeneration = 0;

  @visibleForTesting
  static bool? debugIsAndroidOverride;
  static bool get _isAndroid => debugIsAndroidOverride ?? Platform.isAndroid;

  @visibleForTesting
  static ScheduleApi Function()? debugForegroundScheduleApiFactory;

  @visibleForTesting
  static void debugResetForegroundState() {
    _foregroundGeneration++;
    _foregroundSync = null;
    _foregroundConfig = null;
    _lastForegroundConfig = null;
    _lastForegroundSyncAt = null;
    debugForegroundScheduleApiFactory = null;
  }

  static String pendingKeyForUser(String userId) =>
      scheduleUpdateWorkerPendingKeyForUser(userId);

  @visibleForTesting
  static ({String? yearTerm, String weekNum}) resolvePollingTarget({
    required SharedPreferences prefs,
    required String userId,
  }) {
    return resolveScheduleUpdateWorkerPollingTarget(
      prefs: prefs,
      userId: userId,
    );
  }

  @visibleForTesting
  static Map<String, Object> buildTaskInputData({
    required String userId,
    required String trigger,
    required String logicalDateBjt,
    String? scheduledAtBjt,
  }) {
    return <String, Object>{
      'userId': userId,
      'trigger': trigger,
      'logicalDateBjt': logicalDateBjt,
      'scheduledAtBjt': ?scheduledAtBjt,
    };
  }

  @visibleForTesting
  static bool shouldReanchorPollingTarget(ScheduleData? data, {DateTime? now}) {
    return data == null ||
        !ScheduleDate.dataCoversDate(data, now ?? DateTime.now());
  }

  @visibleForTesting
  static DateTime pollingCoverageDateBjt({DateTime? nowUtc}) {
    // Coverage is a freshness decision and must use the actual execution day.
    // A delayed WorkManager input can legitimately carry yesterday's logical
    // date; that value is retained only for task accounting/follow-up state.
    final logicalDate = _logicalDateBjtForInstant(nowUtc ?? _nowUtc());
    final parts = logicalDate.split('-');
    return DateTime(
      int.parse(parts[0]),
      int.parse(parts[1]),
      int.parse(parts[2]),
    );
  }

  @visibleForTesting
  static Future<ScheduleData> loadCurrentWeekAndUpdateWidgetPin({
    required ScheduleApi scheduleApi,
    required String userId,
    required String encryptedPassword,
    required bool notifyWidget,
    String? refreshId,
  }) async {
    final current = await scheduleApi.loadFromNetwork(
      userId: userId,
      encryptedPassword: encryptedPassword,
      weekNum: null,
      yearTerm: null,
      persistLastViewed: false,
      updateWidgetPins: true,
      notifyWidget: false,
      refreshReminders: false,
      refreshId: refreshId,
    );
    try {
      final currentWeek = (current.weekNum ?? '').trim();
      final currentTerm = (current.yearTerm ?? '').trim();
      final weeks = current.weekList ?? const <String>[];
      final currentIndex = weeks.indexWhere(
        (week) => week.trim() == currentWeek,
      );
      if (currentTerm.isNotEmpty && currentIndex >= 0) {
        final adjacentWeeks = <String>{
          if (currentIndex > 0) weeks[currentIndex - 1].trim(),
          if (currentIndex + 1 < weeks.length) weeks[currentIndex + 1].trim(),
        }..removeWhere((week) => week.isEmpty || week == currentWeek);
        for (final week in adjacentWeeks) {
          try {
            await scheduleApi.loadFromNetwork(
              userId: userId,
              encryptedPassword: encryptedPassword,
              weekNum: week,
              yearTerm: currentTerm,
              persistLastViewed: false,
              updateWidgetPins: false,
              notifyWidget: false,
              refreshReminders: false,
              refreshId: refreshId,
            );
          } catch (error, stackTrace) {
            // Current-week freshness is still valid. Keep the refresh usable and
            // retry the optional projection during the next manual/background run.
            AppLogger.I.warn(
              'ScheduleUpdateWorker',
              'adjacent widget week prefetch failed',
              error: error,
              stackTrace: stackTrace,
              fields: {
                'week': week,
                'term': currentTerm,
                'branch': true,
                'stage': 'widget_adjacent_week',
              },
            );
          }
        }
      }
      if (notifyWidget) {
        await WidgetUpdater.updateTodayWidget(trigger: 'schedule_refresh');
      }
    } finally {
      await scheduleApi.refreshCourseReminders(userId);
    }
    return current;
  }

  static Future<void> initialize() async {
    if (!_isAndroid) return;
    await Workmanager().initialize(scheduleUpdateCallbackDispatcher);
  }

  static Future<ScheduleBackgroundPollHealthSnapshot> loadHealthSnapshot() {
    if (LocalNotifications.isIOS) {
      return Future.value(
        const ScheduleBackgroundPollHealthSnapshot(
          status: ScheduleBackgroundPollHealthStatus.observing,
          title: '前台同步',
          detail: '启动、返回前台或手动刷新时检查课表变化与校历。',
        ),
      );
    }
    return loadScheduleUpdateWorkerHealthSnapshot();
  }

  static Future<void> syncFromPreferences() {
    if (!_isAndroid) {
      return LocalNotifications.isIOS
          ? _syncForegroundFromPreferences()
          : Future<void>.value();
    }
    final generation = ++_androidSyncGeneration;
    final result = _androidSync.then((_) async {
      if (generation != _androidSyncGeneration) return;
      await _syncAndroidFromPreferences(generation);
    });
    // A failed registration must not poison the next foreground sync.
    _androidSync = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return result;
  }

  static Future<void> _syncAndroidFromPreferences(int generation) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final userId = (prefs.getString('account') ?? '').trim();
    final encryptedPassword =
        userId.isNotEmpty &&
            ScheduleSettingsManager.isNoticeEnhancementEnabledIn(prefs)
        ? ((await CredentialStore().readEncryptedPassword()) ?? '').trim()
        : '';
    await prefs.reload();
    final settings = ScheduleSettingsManager.queryServiceSettingsIn(prefs);
    final enabled = settings.canQueryNotices;
    if (generation != _androidSyncGeneration ||
        (prefs.getString('account') ?? '').trim() != userId) {
      return;
    }
    await recordScheduleUpdateWorkerSyncState(
      status: 'sync_start',
      fields: {
        'enabled': enabled,
        'hasUserId': userId.isNotEmpty,
        'hasPassword': encryptedPassword.isNotEmpty,
      },
    );
    // Calendar polling is independent from the optional notice enhancement.
    await _scheduleCalendarTask(keepExisting: true);
    if (!enabled) {
      await _cancelAllScheduledTasks();
      await prefs.remove('schedule_worker_registration_config_v1');
      await clearScheduleUpdateWorkerState(clearEnabledAt: true);
      await recordScheduleUpdateWorkerSyncState(
        status: 'sync_cancelled',
        fields: {
          'enabled': enabled,
          'hasUserId': userId.isNotEmpty,
          'hasPassword': encryptedPassword.isNotEmpty,
        },
      );
      return;
    }
    if (userId.isEmpty || encryptedPassword.isEmpty) {
      await _cancelAllScheduledTasks();
      await prefs.remove('schedule_worker_registration_config_v1');
      await clearScheduleUpdateWorkerState(clearEnabledAt: false);
      await recordScheduleUpdateWorkerSyncState(
        status: 'sync_cancelled',
        fields: {
          'enabled': enabled,
          'hasUserId': userId.isNotEmpty,
          'hasPassword': encryptedPassword.isNotEmpty,
        },
      );
      return;
    }
    final configuration = jsonEncode([userId, enabled]);
    if (prefs.getString('schedule_worker_registration_config_v1') !=
        configuration) {
      await _cancelAllScheduledTasks();
      await clearScheduleUpdateWorkerDailyState();
    }
    await markScheduleUpdateWorkerEnabledAtIfNeeded(enabled: true);
    await _scheduleImmediateTask(userId: userId, keepExisting: true);
    await _scheduleNextDailyTask(userId: userId, keepExisting: true);
    await _scheduleFallbackFromStoredStateIfNeeded(
      userId: userId,
      keepExisting: true,
    );
    await prefs.setString(
      'schedule_worker_registration_config_v1',
      configuration,
    );
    await recordScheduleUpdateWorkerSyncState(
      status: 'sync_registered',
      fields: {'nextDailyAt': _nextDaily9amUtc().toIso8601String()},
    );
  }

  static Future<void> _syncForegroundFromPreferences() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final userId = (prefs.getString('account') ?? '').trim();
    if (userId.isEmpty) {
      _foregroundGeneration++;
      _foregroundConfig = null;
      _lastForegroundConfig = null;
      _lastForegroundSyncAt = null;
      await CourseReminderScheduler.cancelAll();
      return;
    }
    final settings = ScheduleSettingsManager.queryServiceSettingsIn(prefs);
    final config = (
      userId: userId,
      noticesEnabled: settings.canQueryNotices,
      examsEnabled: settings.canQueryExams,
    );
    final pending = _foregroundSync;
    if (pending != null) {
      if (_foregroundConfig == config) return pending;
      _foregroundGeneration++;
      await pending;
      // Re-read account and settings after the previous request completes.
      return _syncForegroundFromPreferences();
    }
    if (_lastForegroundConfig == config &&
        _lastForegroundSyncAt != null &&
        DateTime.now().difference(_lastForegroundSyncAt!) <
            const Duration(seconds: 30)) {
      // Coalesce network checks while still replenishing the local iOS queue
      // whenever the user returns to the foreground.
      try {
        await CourseReminderScheduler.rescheduleForUser(userId);
      } catch (error, stackTrace) {
        AppLogger.I.warn(
          'ScheduleUpdateWorker',
          'foreground reminder replenishment failed',
          error: error,
          stackTrace: stackTrace,
        );
      }
      return;
    }
    final generation = _foregroundGeneration;
    _foregroundConfig = config;
    final future = AppLogger.I.operation(
      'schedule.foregroundSync',
      trigger: 'app_resumed',
      body: (operation) => _refreshForeground(userId, generation, operation),
    );
    _foregroundSync = future;
    try {
      await future;
      if (generation == _foregroundGeneration) {
        _lastForegroundConfig = config;
        _lastForegroundSyncAt = DateTime.now();
      }
    } finally {
      if (identical(_foregroundSync, future)) {
        _foregroundSync = null;
        _foregroundConfig = null;
      }
    }
  }

  static Future<void> _refreshForeground(
    String userId,
    int generation,
    DiagnosticOperation operation,
  ) async {
    try {
      await CourseReminderScheduler.batchForUser(
        userId,
        () => _refreshForegroundBatch(userId, generation, operation),
      );
    } catch (error, stackTrace) {
      AppLogger.I.warn(
        'ScheduleUpdateWorker',
        'foreground reminder batch failed',
        error: error,
        stackTrace: stackTrace,
        fields: {'branch': true, 'stage': 'reminders'},
      );
    } finally {
      // Publish after the entire batch (including reminder completion), even
      // when the optional network or calendar checks did not succeed.
      final prefs = await SharedPreferences.getInstance();
      bool isCurrentAccount() =>
          generation == _foregroundGeneration &&
          (prefs.getString('account') ?? '').trim() == userId;
      if (isCurrentAccount()) {
        await WidgetUpdater.updateTodayWidget(
          trigger: 'foreground_sync_complete',
        );
        if (isCurrentAccount()) {
          ScheduleUpdateIntents.requestScheduleUpdated();
          AppLogger.I.step(
            'schedule.pageUpdateRequested',
            outcome: 'submitted',
            reason: 'view_update_dispatched',
          );
        }
      } else {
        operation.finish('skipped', reason: 'account_changed');
      }
    }
  }

  static Future<void> _refreshForegroundBatch(
    String userId,
    int generation,
    DiagnosticOperation operation,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    bool isCurrentAccount() =>
        generation == _foregroundGeneration &&
        (prefs.getString('account') ?? '').trim() == userId;
    try {
      // Replenish cached reminders even when the network is unavailable.
      try {
        await CourseReminderScheduler.rescheduleForUser(userId);
      } catch (error, stackTrace) {
        AppLogger.I.warn(
          'ScheduleUpdateWorker',
          'cached reminder rebuild failed before foreground sync',
          error: error,
          stackTrace: stackTrace,
        );
      }
      final encryptedPassword =
          (await CredentialStore().readEncryptedPassword() ?? '').trim();
      if (!isCurrentAccount()) return;
      if (encryptedPassword.isNotEmpty) {
        try {
          await loadCurrentWeekAndUpdateWidgetPin(
            scheduleApi:
                debugForegroundScheduleApiFactory?.call() ?? ScheduleApi(),
            userId: userId,
            encryptedPassword: encryptedPassword,
            notifyWidget: false,
          );
        } catch (error, stackTrace) {
          AppLogger.I.warn(
            'ScheduleUpdateWorker',
            'foreground timetable refresh failed',
            error: error,
            stackTrace: stackTrace,
            fields: {'branch': true, 'stage': 'timetable_refresh'},
          );
        }
      } else {
        AppLogger.I.step(
          'schedule.networkLoad',
          outcome: 'skipped',
          reason: 'missing_credentials',
        );
      }
      if (!isCurrentAccount()) return;
      await AcademicCalendarManager.instance.initializeFromPreferences();
      if (!isCurrentAccount()) return;
      if (encryptedPassword.isNotEmpty) {
        final settings =
            await ScheduleSettingsManager.loadQueryServiceSettings();
        if (!isCurrentAccount()) return;
        await Future.wait([
          if (settings.canQueryExams) ExamRepository.instance.refresh(),
          if (settings.canQueryNotices)
            _runTask(_taskName, {'userId': userId, 'trigger': 'foreground'}),
        ]);
      }
      if (!isCurrentAccount()) return;
      await CourseReminderScheduler.rescheduleForUser(userId);
    } catch (error, stackTrace) {
      operation.finish('failed', error: error, stackTrace: stackTrace);
    }
  }

  @pragma('vm:entry-point')
  static void callbackDispatcher() {
    if (!_isAndroid) return;
    Workmanager().executeTask((task, inputData) async {
      WidgetsFlutterBinding.ensureInitialized();
      AppLogger.I.installGlobalErrorHandlers();
      await _ensureLoggerReady();
      return _runTask(task, inputData);
    });
  }

  @visibleForTesting
  static Future<bool> runTaskForTesting(
    String task,
    Map<String, dynamic>? inputData, {
    Future<void> Function()? followUp,
  }) => _runTask(task, inputData, followUp: followUp);

  static Future<bool> _runTask(
    String task,
    Map<String, dynamic>? inputData, {
    Future<void> Function()? followUp,
  }) async {
    final logger = AppLogger.I;
    final isForeground = inputData?['trigger'] == 'foreground';
    final recordsBackgroundHealth =
        task == _taskName &&
        isScheduleUpdateWorkerBackgroundTrigger(inputData?['trigger']);
    final operationStage = isForeground
        ? 'foreground_refresh'
        : 'background_refresh';
    final trigger = inputData?['trigger'] is String
        ? inputData!['trigger'] as String
        : 'scheduler';
    final parentId = isForeground ? logger.currentTraceId : null;
    final lifecycleId = logger.newTraceId();
    final lifecycle = isForeground ? 'foreground_sync' : 'background_task';
    final refreshId = inputData?['refreshId'] is String
        ? (inputData!['refreshId'] as String).trim()
        : '';
    try {
      return await logger.operation(
        'schedule.workerRun',
        trigger: trigger,
        operationId: refreshId.isEmpty ? null : refreshId,
        fields: {
          'task': task,
          'parentOperationId': ?parentId,
          'mode': operationStage,
          'lifecycle': lifecycle,
          'lifecycle_id': lifecycleId,
        },
        body: (operation) async {
          final elapsed = Stopwatch()..start();
          final stageClock = Stopwatch()..start();
          final durations = <String, int>{};
          var stage = operationStage;
          final diagnosticOutcome = <String, Object?>{
            'outcome': 'failed',
            'reason': 'unhandled_failure',
            'stage': stage,
            'task': task,
            'lifecycle': lifecycle,
            'lifecycle_id': lifecycleId,
            'data_source': 'none',
            'network_outcome': 'not_attempted',
            'cache_used': false,
            if (inputData?['trigger'] is String)
              'trigger': inputData!['trigger'],
          };
          void enterStage(String next) {
            durations[stage] =
                (durations[stage] ?? 0) + stageClock.elapsedMilliseconds;
            stage = next;
            stageClock.reset();
            diagnosticOutcome['stage'] = next;
            logger.step(
              'schedule.workerStage',
              outcome: 'started',
              fields: {'phase': next},
            );
          }

          Object? taskError;
          StackTrace? taskStack;
          void captureFailure(Object error, StackTrace stackTrace) {
            taskError = error;
            taskStack = stackTrace;
            diagnosticOutcome['failed_stage'] =
                diagnosticOutcome['pipeline_stage'] ?? stage;
          }

          try {
            if (recordsBackgroundHealth) {
              await recordScheduleUpdateWorkerState(
                status: 'started',
                trigger: (diagnosticOutcome['trigger'] as String?) ?? 'unknown',
                task: task,
                fields: {
                  'operation_id': logger.currentTraceId,
                  'lifecycle_id': diagnosticOutcome['lifecycle_id'],
                },
              );
            }
            return await _executeTask(
              task,
              inputData,
              diagnosticOutcome,
              enterStage,
              captureFailure,
              followUp,
            );
          } catch (error, stackTrace) {
            if (!diagnosticOutcome.containsKey('status')) {
              captureFailure(error, stackTrace);
              diagnosticOutcome.addAll({
                'outcome': 'failed',
                'reason': 'unhandled_failure',
                'status': 'unhandled_failed',
              });
            }
            rethrow;
          } finally {
            durations[stage] =
                (durations[stage] ?? 0) + stageClock.elapsedMilliseconds;
            final fields = <String, Object?>{
              ...diagnosticOutcome,
              'stage': operationStage,
              'duration_ms': elapsed.elapsedMilliseconds,
              'stage_durations_ms': {
                if (diagnosticOutcome['stage_durations_ms'] is Map)
                  ...(diagnosticOutcome['stage_durations_ms'] as Map)
                      .cast<String, Object?>(),
                ...durations,
              },
            };
            operation.finish(
              diagnosticOutcome['outcome'] as String,
              reason: diagnosticOutcome['reason']?.toString(),
              error: taskError,
              stackTrace: taskStack,
              fields: fields,
            );
            if (recordsBackgroundHealth) {
              await recordScheduleUpdateWorkerState(
                status:
                    (diagnosticOutcome['status'] as String?) ??
                    'unhandled_failed',
                trigger: (diagnosticOutcome['trigger'] as String?) ?? 'unknown',
                task: task,
                fields: {
                  ...fields,
                  'operation_id': logger.currentTraceId,
                  if (refreshId.isNotEmpty) 'refreshId': refreshId,
                },
              );
            }
          }
        },
      );
    } finally {
      await logger.flush();
    }
  }

  static Future<bool> _executeTask(
    String task,
    Map<String, dynamic>? inputData,
    Map<String, Object?> diagnosticOutcome,
    void Function(String) enterStage,
    void Function(Object, StackTrace) captureFailure,
    Future<void> Function()? followUp,
  ) async {
    final trigger = ((inputData?['trigger'] ?? 'unknown').toString()).trim();
    final isWidgetManual = trigger == _triggerWidgetManual;
    final refreshId = ((inputData?['refreshId'] ?? '').toString()).trim();
    final logicalDateBjt = ((inputData?['logicalDateBjt'] ?? '').toString())
        .trim();
    Future<bool> done({
      required String status,
      Map<String, Object?> fields = const {},
      bool scheduleFollowUp = false,
      Object? error,
      StackTrace? stackTrace,
    }) async {
      if (error != null) {
        captureFailure(error, stackTrace ?? StackTrace.current);
      }
      if (status.endsWith('_failed')) {
        diagnosticOutcome['failed_stage'] =
            diagnosticOutcome['pipeline_stage'] ?? diagnosticOutcome['stage'];
      }
      if (isWidgetManual &&
          status != 'widget_manual_success' &&
          status != 'skip_stale_account') {
        final widgetPrefs = await SharedPreferences.getInstance();
        final widgetUserId = (widgetPrefs.getString('account') ?? '').trim();
        if (widgetUserId.isNotEmpty) {
          final errorText = (fields['error'] ?? '').toString();
          final failure =
              status == 'skip_missing_credentials' ||
                  ScheduleRefreshState.looksLikeCredentialFailure(errorText)
              ? ScheduleWidgetRefreshFailure.credentialInvalid
              : ScheduleWidgetRefreshFailure.generic;
          await ScheduleRefreshState.markFailure(
            widgetUserId,
            failure: failure,
            refreshId: refreshId,
          );
        }
      }
      diagnosticOutcome.addAll({
        for (final entry in fields.entries)
          if (entry.key != 'error') entry.key: entry.value,
        'outcome':
            status.startsWith('skip_') ||
                status.startsWith('calendar_skip_') ||
                status == 'api_closed' ||
                fields['skip_reason'] != null
            ? 'skipped'
            : status.endsWith('_failed')
            ? 'failed'
            : 'succeeded',
        'reason': fields['skip_reason'] ?? status,
        'status': status,
        'stage': 'background_refresh',
        for (final key in ['apiClosed', 'changes', 'skip_reason'])
          if (fields.containsKey(key)) key: fields[key],
      });
      if (_isSuccessfulStatus(status)) {
        await recordScheduleUpdateWorkerSuccessfulRun(trigger: trigger);
      }
      if (scheduleFollowUp && (followUp != null || _isAndroid)) {
        enterStage('schedule_follow_up');
        final clock = Stopwatch()..start();
        try {
          if (followUp != null) {
            await followUp();
          } else if (task == _calendarTaskName) {
            await _scheduleCalendarTask();
          } else {
            await _handleFollowUpScheduling(
              trigger: trigger,
              status: status,
              logicalDateBjt: logicalDateBjt,
              inputData: inputData,
            );
          }
          diagnosticOutcome['follow_up_outcome'] = 'succeeded';
        } catch (error, stackTrace) {
          diagnosticOutcome['follow_up_outcome'] = 'failed';
          AppLogger.I.logOperationOutcome(
            'ScheduleUpdateWorker',
            'background follow-up scheduling failed',
            outcome: 'failed',
            error: error,
            stackTrace: stackTrace,
            fields: {
              'stage': 'schedule_follow_up',
              'branch': true,
              'trigger': trigger,
              'task': task,
              'duration_ms': clock.elapsedMilliseconds,
            },
          );
          rethrow;
        } finally {
          diagnosticOutcome['follow_up_duration_ms'] =
              clock.elapsedMilliseconds;
        }
      }
      return true;
    }

    if (task == _calendarTaskName) {
      enterStage('calendar_refresh');
      final calendarPrefs = await SharedPreferences.getInstance();
      final calendarAccount = (calendarPrefs.getString('account') ?? '').trim();
      final term = calendarAccount.isEmpty
          ? ''
          : (calendarPrefs.getString('schedule_last_term_$calendarAccount') ??
                    calendarPrefs.getString(
                      'schedule_widget_term_$calendarAccount',
                    ) ??
                    '')
                .trim();
      if (term.isEmpty) {
        return done(
          status: 'calendar_skip_missing_term',
          scheduleFollowUp: true,
        );
      }
      final result = await AcademicCalendarManager.instance.refreshIfDue(
        term,
        trigger: trigger,
      );
      return done(
        error: result.error,
        stackTrace: result.errorStackTrace,
        scheduleFollowUp: true,
        status: result.reason == 'fresh_cache'
            ? 'calendar_skip_fresh_cache'
            : result.error == null
            ? result.updated
                  ? 'calendar_updated'
                  : 'calendar_unchanged'
            : 'calendar_failed',
        fields: {
          'data_source': result.source,
          'network_outcome': result.networkOutcome,
          'network_attempted': result.networkAttempted,
          'cache_used': result.cacheUsed,
          'cache_age_ms': result.cacheAgeMs,
          'cache_available': result.cacheAvailable,
          if (result.failedStage != null) 'failed_stage': result.failedStage,
          if (result.error != null)
            'error': safeDiagnosticErrorSummary(result.error),
        },
      );
    }

    if (task != _taskName) {
      AppLogger.I.event(
        LogLevel.info,
        'ScheduleUpdateWorker',
        event: 'schedule_notice_poll_unknown_task',
        messageZh: '后台轮询跳过未知任务',
        message: 'skip unknown task',
        module: 'schedule_notice_poll',
        action: 'validate_task',
        status: 'skip',
        reason: 'unknown_task',
        fields: {'task': task},
      );
      return done(status: 'skip_unknown_task');
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    if (!isWidgetManual &&
        !ScheduleSettingsManager.isNoticeEnhancementEnabledIn(prefs)) {
      return done(status: 'skip_disabled');
    }
    if (_isDeepNight() &&
        trigger != _triggerWidgetManual &&
        trigger != 'foreground') {
      return done(status: 'skip_deep_night', scheduleFollowUp: true);
    }
    final scheduledUserId = ((inputData?['userId'] ?? '').toString()).trim();
    final userId = (prefs.getString('account') ?? '').trim();
    if (scheduledUserId.isNotEmpty && scheduledUserId != userId) {
      return done(
        status: 'skip_stale_account',
        fields: const {'scheduledAccountMatched': false},
      );
    }
    final encryptedPassword =
        ((await CredentialStore().readEncryptedPassword()) ?? '').trim();
    await prefs.reload();
    if ((prefs.getString('account') ?? '').trim() != userId) {
      return done(status: 'skip_stale_account');
    }
    if (!isWidgetManual &&
        !ScheduleSettingsManager.isNoticeEnhancementEnabledIn(prefs)) {
      return done(status: 'skip_disabled');
    }
    if (userId.isEmpty || encryptedPassword.isEmpty) {
      if (isWidgetManual && userId.isNotEmpty) {
        await ScheduleRefreshState.markFailure(
          userId,
          failure: ScheduleWidgetRefreshFailure.credentialInvalid,
          refreshId: refreshId,
        );
      }
      AppLogger.I.event(
        LogLevel.info,
        'ScheduleUpdateWorker',
        event: 'schedule_notice_poll_missing_credentials',
        messageZh: '后台轮询跳过缺失凭证任务',
        message: 'skip missing task credentials',
        module: 'schedule_notice_poll',
        action: 'validate_credentials',
        status: 'skip',
        reason: 'missing_credentials',
        fields: {'trigger': trigger},
      );
      return done(status: 'skip_missing_credentials', scheduleFollowUp: true);
    }

    final scheduleApi = ScheduleApi();
    if (isWidgetManual) {
      // Run both sources independently; exam failure preserves its last snapshot.
      final examRefresh = ScheduleSettingsManager.isExamQueryEnabledIn(prefs)
          ? ExamRepository.instance.refresh(force: true)
          : null;
      enterStage('widget_manual_refresh');
      diagnosticOutcome.addAll({
        'network_attempted': true,
        'network_outcome': 'unknown',
        'schedule_network_outcome': 'unknown',
      });
      try {
        await loadCurrentWeekAndUpdateWidgetPin(
          scheduleApi: scheduleApi,
          userId: userId,
          encryptedPassword: encryptedPassword,
          notifyWidget: false,
          refreshId: refreshId,
        );
        diagnosticOutcome.addAll({
          'data_source': 'network',
          'schedule_data_source': 'network',
          'network_outcome': 'succeeded',
          'schedule_network_outcome': 'succeeded',
        });
        await ScheduleRefreshState.markSuccess(userId, refreshId: refreshId);
        await examRefresh;
        return await done(status: 'widget_manual_success');
      } catch (e, st) {
        diagnosticOutcome.addAll({
          'network_outcome': e is DioException ? 'failed' : 'unknown',
          'schedule_network_outcome': e is DioException ? 'failed' : 'unknown',
        });
        final failure = ScheduleRefreshState.looksLikeCredentialFailure(e)
            ? ScheduleWidgetRefreshFailure.credentialInvalid
            : ScheduleWidgetRefreshFailure.generic;
        await ScheduleRefreshState.markFailure(
          userId,
          failure: failure,
          refreshId: refreshId,
        );
        await examRefresh;

        return done(
          status: 'widget_manual_failed',
          error: e,
          stackTrace: st,
          fields: {
            'error': safeDiagnosticErrorSummary(e),
            'failure': failure.name,
          },
        );
      }
    }

    ScheduleData? currentData;
    ScheduleData? pollingTargetData;
    final pollingTarget = resolvePollingTarget(prefs: prefs, userId: userId);
    final preferredTerm = (pollingTarget.yearTerm ?? '').trim();
    final preferredWeek = pollingTarget.weekNum.trim();
    enterStage('load_cache');
    try {
      if (preferredTerm.isNotEmpty) {
        pollingTargetData = await scheduleApi.loadFromCache(
          userId: userId,
          weekNum: preferredWeek,
          yearTerm: preferredTerm,
        );
      }
      currentData = pollingTargetData;
      currentData ??= await scheduleApi.loadFromCache(userId: userId);
    } catch (e, st) {
      AppLogger.I.logOperationOutcome(
        'ScheduleUpdateWorker',
        'background cache read failed',
        outcome: 'failed',
        error: e,
        stackTrace: st,
        fields: {
          'trigger': trigger,
          'stage': 'load_cache',
          'reason': 'cache_read_failed',
        },
      );
    }
    AppLogger.I.step(
      'schedule.cacheRead',
      outcome: currentData == null ? 'skipped' : 'succeeded',
      reason: currentData == null ? 'cache_miss' : null,
      fields: {
        'data_source': 'disk_cache',
        'week': currentData?.weekNum,
        'term': currentData?.yearTerm,
      },
    );
    diagnosticOutcome.addAll({
      'cache_available': currentData != null,
      'cache_used': currentData != null,
      'schedule_data_source': currentData == null ? 'none' : 'cache',
    });
    if (currentData != null) {
      final fetchedAt = prefs.getInt(
        ScheduleApi.lastFetchAtKey(
          userId,
          currentData.yearTerm ?? '',
          currentData.weekNum ?? '',
        ),
      );
      if (fetchedAt != null) {
        final age = DateTime.now().millisecondsSinceEpoch - fetchedAt;
        diagnosticOutcome['cache_age_ms'] = age < 0 ? 0 : age;
      }
    }
    final targetToValidate = preferredTerm.isNotEmpty
        ? pollingTargetData
        : currentData;
    final coverageDateBjt = pollingCoverageDateBjt();
    var reanchoredPollingTarget = false;
    if (shouldReanchorPollingTarget(targetToValidate, now: coverageDateBjt)) {
      enterStage('load_network');
      diagnosticOutcome.addAll({
        'network_attempted': true,
        'network_outcome': 'unknown',
        'schedule_network_outcome': 'unknown',
      });
      AppLogger.I.info(
        'ScheduleUpdateWorker',
        'polling target does not cover today; reanchor to current week',
        fields: {
          'trigger': trigger,
          'preferredTerm': preferredTerm,
          'preferredWeek': preferredWeek,
          'cacheMissing': targetToValidate == null,
        },
      );
      try {
        currentData = await loadCurrentWeekAndUpdateWidgetPin(
          scheduleApi: scheduleApi,
          userId: userId,
          encryptedPassword: encryptedPassword,
          notifyWidget: true,
        );
        reanchoredPollingTarget = true;
        diagnosticOutcome.addAll({
          'schedule_data_source': 'network',
          'cache_used': false,
          'network_outcome': 'succeeded',
          'schedule_network_outcome': 'succeeded',
        });
      } catch (e, st) {
        diagnosticOutcome.addAll({
          'network_outcome': e is DioException ? 'failed' : 'unknown',
          'schedule_network_outcome': e is DioException ? 'failed' : 'unknown',
        });
        return done(
          status: 'load_network_failed',
          error: e,
          stackTrace: st,
          fields: {'error': safeDiagnosticErrorSummary(e)},
          scheduleFollowUp: true,
        );
      }
    }
    if (currentData == null) {
      final error = StateError('current schedule unavailable after refresh');

      return done(
        status: 'load_network_failed',
        error: error,
        stackTrace: StackTrace.current,
        fields: const {'error': 'current schedule unavailable'},
        scheduleFollowUp: true,
      );
    }
    if (currentData.yearTerm == null ||
        currentData.yearTerm!.trim().isEmpty ||
        currentData.weekList == null ||
        currentData.weekList!.isEmpty) {
      AppLogger.I.event(
        LogLevel.warn,
        'ScheduleUpdateWorker',
        event: 'schedule_notice_poll_invalid_schedule_data',
        messageZh: '后台轮询跳过无效课表数据',
        message: 'skip invalid schedule data',
        module: 'schedule_notice_poll',
        action: 'validate_schedule',
        status: 'skip',
        reason: 'invalid_schedule_data',
        fields: {'trigger': trigger},
      );
      return done(status: 'skip_invalid_schedule_data', scheduleFollowUp: true);
    }
    if (!reanchoredPollingTarget &&
        preferredTerm.isNotEmpty &&
        currentData.yearTerm!.trim() != preferredTerm) {
      AppLogger.I.event(
        LogLevel.warn,
        'ScheduleUpdateWorker',
        event: 'schedule_notice_poll_term_mismatch',
        messageZh: '后台轮询跳过学期不匹配数据',
        message: 'polling term mismatch',
        module: 'schedule_notice_poll',
        action: 'validate_term',
        status: 'skip',
        reason: 'term_mismatch',
        fields: {
          'trigger': trigger,
          'preferredTerm': preferredTerm,
          'currentTerm': currentData.yearTerm!.trim(),
        },
      );
      return done(
        status: 'skip_term_mismatch',
        fields: {
          'preferredTerm': preferredTerm,
          'currentTerm': currentData.yearTerm!.trim(),
        },
        scheduleFollowUp: true,
      );
    }

    final pipeline = ScheduleNoticeRefreshPipeline(
      refreshWeek: (weekNum, yearTerm) async {
        final raw = await scheduleApi.fetchRawWeekEvents(
          userId: userId,
          encryptedPassword: encryptedPassword,
          weekNum: weekNum,
          yearTerm: yearTerm,
        );
        await scheduleApi.saveScheduleJson(
          userId: userId,
          yearTerm: yearTerm,
          weekNum: weekNum,
          jsonStr: json.encode(raw),
          refreshReminders: false,
        );
      },
      afterWeeksSaved: scheduleApi.refreshCourseReminders,
    );

    ScheduleNoticeRefreshResult result;
    enterStage('run_pipeline');
    try {
      result = await pipeline.run(
        currentData: currentData,
        respectQuietHours: trigger != 'foreground',
      );
    } catch (e, st) {
      diagnosticOutcome.addAll(pipeline.diagnosticProgress);
      return done(
        status: 'pipeline_failed',
        error: e,
        stackTrace: st,
        fields: {'error': safeDiagnosticErrorSummary(e)},
        scheduleFollowUp: true,
      );
    }

    diagnosticOutcome.addAll(pipeline.diagnosticProgress);
    await prefs.reload();
    if ((prefs.getString('account') ?? '').trim() != userId ||
        !ScheduleSettingsManager.isNoticeEnhancementEnabledIn(prefs)) {
      return done(status: 'skip_stale_account');
    }
    if (_isAndroid && ScheduleSettingsManager.isExamQueryEnabledIn(prefs)) {
      enterStage('exam_refresh');
      try {
        await ExamRepository.instance.refresh();
        diagnosticOutcome['exam_refresh'] = 'succeeded';
      } catch (error, stackTrace) {
        diagnosticOutcome['exam_refresh'] = 'failed';
        AppLogger.I.warn(
          'ScheduleUpdateWorker',
          'background exam refresh failed',
          error: error,
          stackTrace: stackTrace,
          fields: {'trigger': trigger},
        );
      }
    }
    if (result.apiClosed || result.changes.isEmpty) {
      return done(
        status: result.apiClosed
            ? 'api_closed'
            : result.skipReason != null
            ? 'skip_${result.skipReason}'
            : 'no_changes',
        fields: {
          'apiClosed': result.apiClosed,
          'changes': result.changes.length,
          if (result.skipReason != null) 'skip_reason': result.skipReason,
        },
        scheduleFollowUp: true,
      );
    }

    await prefs.reload();
    if ((prefs.getString('account') ?? '').trim() != userId ||
        !ScheduleSettingsManager.isNoticeEnhancementEnabledIn(prefs)) {
      return done(status: 'skip_stale_account');
    }
    enterStage('write_pending_changes');
    await writeScheduleUpdateWorkerPendingChanges(
      prefs: prefs,
      userId: userId,
      yearTerm: currentData.yearTerm!.trim(),
      changes: result.changes,
    );
    final title = '课表更新提醒';
    final body = '检测到 ${result.changes.length} 周存在调课变更';
    enterStage('show_notification');
    await LocalNotifications.showScheduleUpdate(
      title: title,
      body: body,
      payload: LocalNotifications.payloadScheduleUpdate,
    );
    AppLogger.I.info(
      'ScheduleUpdateWorker',
      'heartbeat task detected schedule changes',
      fields: {'trigger': trigger, 'changes': result.changes.length},
    );
    return done(
      status: 'changes_detected',
      fields: {'changes': result.changes.length},
      scheduleFollowUp: true,
    );
  }

  static Future<void> _cancelAllScheduledTasks() async {
    await Workmanager().cancelByUniqueName(_taskName);
    await Workmanager().cancelByUniqueName(_dailyTaskUniqueName);
    await Workmanager().cancelByUniqueName(_fallbackTaskUniqueName);
    await Workmanager().cancelByUniqueName(_immediateTaskUniqueName);
  }

  static Future<void> _scheduleCalendarTask({bool keepExisting = false}) async {
    final runAtUtc = _nextDaily9amUtc();
    await Workmanager().registerOneOffTask(
      _calendarTaskUniqueName,
      _calendarTaskName,
      initialDelay: _delayUntilUtc(runAtUtc),
      existingWorkPolicy: keepExisting
          ? ExistingWorkPolicy.keep
          : ExistingWorkPolicy.replace,
      constraints: Constraints(networkType: NetworkType.connected),
      inputData: <String, Object>{
        'trigger': _triggerCalendarDaily,
        'logicalDateBjt': _logicalDateBjtForInstant(runAtUtc),
        'scheduledAtBjt': _toBjtWallClockString(runAtUtc),
      },
    );
  }

  static Future<void> _scheduleImmediateTask({
    required String userId,
    bool keepExisting = false,
  }) async {
    await Workmanager().registerOneOffTask(
      _immediateTaskUniqueName,
      _taskName,
      initialDelay: const Duration(minutes: 1),
      existingWorkPolicy: keepExisting
          ? ExistingWorkPolicy.keep
          : ExistingWorkPolicy.replace,
      constraints: Constraints(networkType: NetworkType.connected),
      inputData: buildTaskInputData(
        userId: userId,
        trigger: _triggerImmediate,
        logicalDateBjt: _logicalDateBjtForInstant(_nowUtc()),
      ),
    );
  }

  static Future<void> _scheduleNextDailyTask({
    required String userId,
    bool keepExisting = false,
  }) async {
    final runAtUtc = _nextDaily9amUtc();
    await Workmanager().registerOneOffTask(
      _dailyTaskUniqueName,
      _taskName,
      initialDelay: _delayUntilUtc(runAtUtc),
      existingWorkPolicy: keepExisting
          ? ExistingWorkPolicy.keep
          : ExistingWorkPolicy.replace,
      constraints: Constraints(networkType: NetworkType.connected),
      inputData: buildTaskInputData(
        userId: userId,
        trigger: _triggerDaily9am,
        logicalDateBjt: _logicalDateBjtForInstant(runAtUtc),
        scheduledAtBjt: _toBjtWallClockString(runAtUtc),
      ),
    );
  }

  static Future<void> _scheduleFallbackTask({
    required String userId,
    required DateTime runAtUtc,
    bool keepExisting = false,
  }) async {
    await Workmanager().registerOneOffTask(
      _fallbackTaskUniqueName,
      _taskName,
      initialDelay: _delayUntilUtc(runAtUtc),
      existingWorkPolicy: keepExisting
          ? ExistingWorkPolicy.keep
          : ExistingWorkPolicy.replace,
      constraints: Constraints(networkType: NetworkType.connected),
      inputData: buildTaskInputData(
        userId: userId,
        trigger: _triggerFallbackNoon,
        logicalDateBjt: _logicalDateBjtForInstant(runAtUtc),
        scheduledAtBjt: _toBjtWallClockString(runAtUtc),
      ),
    );
  }

  static Future<void> _scheduleFallbackFromStoredStateIfNeeded({
    required String userId,
    bool keepExisting = false,
  }) async {
    final dailyState = await loadScheduleUpdateWorkerDailyState();
    final today = _logicalDateBjtForInstant(_nowUtc());
    if (dailyState == null || dailyState['logicalDateBjt'] != today) {
      await Workmanager().cancelByUniqueName(_fallbackTaskUniqueName);
      return;
    }
    final main = (dailyState['main'] as Map?)?.cast<String, dynamic>();
    final retry = (dailyState['retry'] as Map?)?.cast<String, dynamic>();
    final shouldRetry =
        (main?['retryEligible'] == true) &&
        (main?['status'] == 'failed') &&
        (retry?['attempted'] != true) &&
        _canScheduleFallbackNoonForToday();
    if (!shouldRetry) {
      await Workmanager().cancelByUniqueName(_fallbackTaskUniqueName);
      return;
    }
    final fallbackAtUtc = _todayNoonUtc();
    await _scheduleFallbackTask(
      userId: userId,
      runAtUtc: fallbackAtUtc,
      keepExisting: keepExisting,
    );
    await patchScheduleUpdateWorkerDailyState(
      logicalDateBjt: today,
      retry: {
        'status': 'scheduled',
        'scheduledFor': _toBjtWallClockString(fallbackAtUtc),
        'attempted': false,
      },
    );
  }

  static Future<void> _handleFollowUpScheduling({
    required String trigger,
    required String status,
    required String logicalDateBjt,
    required Map<String, dynamic>? inputData,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final userId = (prefs.getString('account') ?? '').trim();
    final scheduledUserId = ((inputData?['userId'] ?? '').toString()).trim();
    final encryptedPassword =
        userId.isNotEmpty &&
            ScheduleSettingsManager.isNoticeEnhancementEnabledIn(prefs)
        ? ((await CredentialStore().readEncryptedPassword()) ?? '').trim()
        : '';
    await prefs.reload();
    if (!ScheduleSettingsManager.isNoticeEnhancementEnabledIn(prefs) ||
        userId.isEmpty ||
        (prefs.getString('account') ?? '').trim() != userId ||
        encryptedPassword.isEmpty ||
        (scheduledUserId.isNotEmpty && scheduledUserId != userId)) {
      await _cancelAllScheduledTasks();
      await clearScheduleUpdateWorkerDailyState();
      return;
    }
    if (trigger == _triggerImmediate) {
      return;
    }
    final logicalDate = logicalDateBjt.isNotEmpty
        ? logicalDateBjt
        : _logicalDateBjtForInstant(_nowUtc());
    if (trigger == _triggerDaily9am) {
      final success = _isSuccessfulStatus(status);
      final retryEligible = _isRetryEligibleFailureStatus(status);
      await patchScheduleUpdateWorkerDailyState(
        logicalDateBjt: logicalDate,
        main: {
          'status': success
              ? 'succeeded'
              : retryEligible
              ? 'failed'
              : 'completed',
          'finishedAt': _toBjtWallClockString(_nowUtc()),
          'retryEligible': retryEligible,
        },
      );
      await _scheduleNextDailyTask(userId: userId);
      if (retryEligible &&
          _isTodayBjt(logicalDate) &&
          _canScheduleFallbackNoonForToday()) {
        final fallbackAtUtc = _todayNoonUtc();
        await _scheduleFallbackTask(userId: userId, runAtUtc: fallbackAtUtc);
        await patchScheduleUpdateWorkerDailyState(
          logicalDateBjt: logicalDate,
          retry: {
            'status': 'scheduled',
            'scheduledFor': _toBjtWallClockString(fallbackAtUtc),
            'attempted': false,
          },
        );
        return;
      }
      await Workmanager().cancelByUniqueName(_fallbackTaskUniqueName);
      return;
    }
    if (trigger == _triggerFallbackNoon) {
      await patchScheduleUpdateWorkerDailyState(
        logicalDateBjt: logicalDate,
        retry: {
          'status': _isSuccessfulStatus(status) ? 'succeeded' : 'finished',
          'finishedAt': _toBjtWallClockString(_nowUtc()),
          'attempted': true,
        },
      );
      await Workmanager().cancelByUniqueName(_fallbackTaskUniqueName);
      await _scheduleNextDailyTask(userId: userId);
    }
  }

  static bool _isSuccessfulStatus(String status) {
    return status == 'api_closed' ||
        status == 'no_changes' ||
        status == 'changes_detected';
  }

  static bool _isRetryEligibleFailureStatus(String status) {
    return status == 'load_network_failed' || status == 'pipeline_failed';
  }

  static bool _isTodayBjt(String logicalDateBjt) {
    return logicalDateBjt == _logicalDateBjtForInstant(_nowUtc());
  }

  static bool _canScheduleFallbackNoonForToday() {
    return _nowUtc().isBefore(_todayNoonUtc());
  }

  static Duration _delayUntilUtc(DateTime runAtUtc) {
    final delay = runAtUtc.difference(_nowUtc());
    return delay.isNegative ? Duration.zero : delay;
  }

  static DateTime _nextDaily9amUtc() {
    return nextDaily9amUtcAt(_nowUtc());
  }

  @visibleForTesting
  static DateTime nextDaily9amUtcAt(DateTime nowUtc) {
    final normalizedNowUtc = nowUtc.toUtc();
    final todayBjt = _logicalDateBjtForInstant(normalizedNowUtc);
    final today9Utc = _bjtClockToUtc(todayBjt, 9);
    return normalizedNowUtc.isBefore(today9Utc)
        ? today9Utc
        : _bjtClockToUtc(
            _logicalDateBjtForInstant(
              normalizedNowUtc.add(const Duration(days: 1)),
            ),
            9,
          );
  }

  static DateTime _todayNoonUtc() {
    return _bjtClockToUtc(_logicalDateBjtForInstant(_nowUtc()), 12);
  }

  static DateTime _nowUtc() {
    return DateTime.now().toUtc();
  }

  static String _logicalDateBjtForInstant(DateTime instantUtc) {
    final bjt = instantUtc.toUtc().add(const Duration(hours: 8));
    final year = bjt.year.toString().padLeft(4, '0');
    final month = bjt.month.toString().padLeft(2, '0');
    final day = bjt.day.toString().padLeft(2, '0');
    return '$year-$month-$day';
  }

  static DateTime _bjtClockToUtc(String logicalDateBjt, int hour) {
    return DateTime.parse(
      '${logicalDateBjt}T${hour.toString().padLeft(2, '0')}:00:00$_timeZoneOffset',
    ).toUtc();
  }

  static String _toBjtWallClockString(DateTime instantUtc) {
    final bjt = instantUtc.toUtc().add(const Duration(hours: 8));
    final year = bjt.year.toString().padLeft(4, '0');
    final month = bjt.month.toString().padLeft(2, '0');
    final day = bjt.day.toString().padLeft(2, '0');
    final hour = bjt.hour.toString().padLeft(2, '0');
    final minute = bjt.minute.toString().padLeft(2, '0');
    final second = bjt.second.toString().padLeft(2, '0');
    return '$year-$month-$day'
        'T$hour:$minute:$second$_timeZoneOffset';
  }

  static Future<void> _ensureLoggerReady() async {
    if (_loggerReady) return;
    try {
      await AppLogger.I.init(
        minLevel: LogLevel.info,
        enableConsole: true,
        enableFile: true,
        source: 'background',
      );
      _loggerReady = true;
    } catch (_) {}
  }

  static bool _isDeepNight() {
    return isDeepNightAt(_nowUtc());
  }

  @visibleForTesting
  static bool isDeepNightAt(DateTime instantUtc) {
    return isNoticeServiceQuietHours(instantUtc);
  }
}
