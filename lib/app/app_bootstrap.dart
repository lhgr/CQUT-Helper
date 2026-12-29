import 'dart:async';

import 'package:cqut_helper/manager/background_image_temp_manager.dart';
import 'package:cqut_helper/manager/academic_calendar_manager.dart';
import 'package:cqut_helper/manager/exam_reminder_scheduler.dart';
import 'package:cqut_helper/manager/schedule_settings_manager.dart';
import 'package:cqut_helper/manager/schedule_update_worker.dart';
import 'package:cqut_helper/manager/theme_manager.dart';
import 'package:cqut_helper/manager/onboarding_manager.dart';
import 'package:cqut_helper/pages/ClassSchedule/widgets/schedule_background.dart';
import 'package:cqut_helper/utils/app_logger.dart';
import 'package:cqut_helper/utils/diagnostic_operation.dart';
import 'package:cqut_helper/utils/local_notifications.dart';
import 'package:cqut_helper/utils/widget_navigation.dart';
import 'package:cqut_helper/utils/widget_updater.dart';
import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

Future<void> bootstrapAndRunApp(Widget Function() rootBuilder) async {
  final startupTimer = Stopwatch()..start();
  AppLogger.I.installGlobalErrorHandlers();
  await AppLogger.I.init(
    minLevel: kDebugMode ? LogLevel.debug : LogLevel.info,
    enableConsole: true,
    enableFile: true,
    source: 'foreground',
  );
  WidgetsBinding.instance.addObserver(_DiagnosticLifecycleObserver());
  final root = await AppLogger.I.operation(
    'app.startup',
    trigger: 'process_start',
    body: (operation) async {
      final operationId = AppLogger.I.currentTraceId!;
      AppLogger.I.step(
        'app.loggerInitialized',
        outcome: AppLogger.I.logFilePath == null ? 'skipped' : 'succeeded',
        reason: AppLogger.I.logFilePath == null ? 'storage_unavailable' : null,
        durationMs: startupTimer.elapsedMilliseconds,
      );
      await _runStartupStage(
        'orientation',
        () => SystemChrome.setPreferredOrientations([
          DeviceOrientation.portraitUp,
        ]),
      );
      await _runStartupStage('theme', ThemeManager().init);
      await _runStartupStage(
        'onboarding',
        OnboardingManager.instance.initialize,
      );
      final scheduleBackgroundReady = _runStartupStage(
        'schedule_background',
        _preloadScheduleBackground,
      );
      await _runStartupStage('notifications', LocalNotifications.initialize);
      await _runStartupStage(
        'schedule_worker',
        ScheduleUpdateWorker.initialize,
      );
      await _runStartupStage('widget_navigation', WidgetNavigation.initialize);
      await scheduleBackgroundReady;

      WidgetsBinding.instance.addPostFrameCallback((_) {
        AppLogger.I.step(
          'app.firstFrame',
          operationId: operationId,
          outcome: 'succeeded',
          durationMs: startupTimer.elapsedMilliseconds,
        );
        unawaited(
          AppLogger.I.runWithTraceIdAsync(operationId, _runAfterFirstFrame),
        );
      });
      final root = rootBuilder();
      operation.finish('succeeded', reason: 'root_widget_prepared');
      return root;
    },
  );
  runApp(root);
}

Future<void> _runAfterFirstFrame() async {
  await Future.wait([
    _runBackgroundStartupStage('background_temp_cleanup', () async {
      await BackgroundImageTempManager.cleanup(throwOnFailure: true);
    }),
    _runBackgroundStartupStage('widget_theme', () async {
      final result = await ThemeManager().syncWidgetTheme();
      if (result == WidgetUpdateResult.failed) {
        throw StateError('Initial widget theme publication failed');
      }
    }),
    _runBackgroundStartupStage(
      'schedule_preferences',
      ScheduleUpdateWorker.syncFromPreferences,
    ),
    _runBackgroundStartupStage(
      'exam_reminders',
      ExamReminderScheduler.cancelIfQueryDisabled,
    ),
    if (!LocalNotifications.isIOS)
      _runBackgroundStartupStage(
        'academic_calendar',
        AcademicCalendarManager.instance.initializeFromPreferences,
      ),
  ]);
}

Future<void> _runBackgroundStartupStage(
  String stage,
  Future<void> Function() action,
) async {
  try {
    await _runStartupStage(stage, action);
  } catch (_) {
    // Each optional stage reports its own error and cannot block the others.
  }
}

Future<void> _runStartupStage(String stage, Future<void> Function() action) =>
    runDiagnosticOperation('app.startup', stage, action);

class _DiagnosticLifecycleObserver extends WidgetsBindingObserver {
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(AppLogger.I.pruneLogs());
      if (LocalNotifications.isIOS) {
        unawaited(WidgetUpdater.updateTodayWidget(trigger: 'app_resumed'));
      }
    } else if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      unawaited(AppLogger.I.flush());
    }
  }
}

Future<void> _preloadScheduleBackground() async {
  final scheduleSettings = ScheduleSettingsManager();
  await scheduleSettings.load();
  final backgroundPath = scheduleSettings.layoutSettings.backgroundImagePath
      ?.trim();
  if (backgroundPath == null || backgroundPath.isEmpty) return;
  await ScheduleBackground.preloadFile(backgroundPath);
}
