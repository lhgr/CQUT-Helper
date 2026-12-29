import 'dart:io';

import 'package:cqut_helper/utils/app_logger.dart';
import 'package:cqut_helper/utils/widget_snapshot.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

typedef WidgetMethodInvoker = Future<void> Function(
  String method,
  Map<String, Object?> arguments,
);

enum WidgetUpdateResult { accepted, failed, notSupported }

class WidgetUpdater {
  static const MethodChannel _channel = MethodChannel('cqut/widget');
  static const Duration _retryDelay = Duration(milliseconds: 120);

  @visibleForTesting
  static bool? debugIsAndroidOverride;

  @visibleForTesting
  static bool? debugIsIOSOverride;

  static Future<void> _iosUpdates = Future<void>.value();

  @visibleForTesting
  static WidgetMethodInvoker? debugMethodInvoker;

  @visibleForTesting
  static Future<void> Function(Duration delay)? debugDelay;

  static Future<WidgetUpdateResult> updateTodayWidget({
    String? themeMode,
    String? trigger,
    String? operationId,
  }) {
    final logger = AppLogger.I;
    final parentId = operationId ?? logger.currentTraceId;
    final isIOS = debugIsIOSOverride ?? Platform.isIOS;
    Future<WidgetUpdateResult> update() {
      if (parentId != null) {
        return logger.runWithTraceIdAsync(
          parentId,
          () => _updateTodayWidget(themeMode: themeMode, trigger: trigger),
        );
      }
      return logger.operation(
        'widget.update',
        trigger: trigger ?? 'direct_call',
        body: (operation) async {
          final result = await _updateTodayWidget(
            themeMode: themeMode,
            trigger: trigger,
          );
          operation.finish(_outcome(result), reason: _reason(result));
          return result;
        },
      );
    }

    if (!isIOS) return update();
    // Build after earlier deliveries complete so retries cannot overwrite a
    // newer account, logout, customization, or theme snapshot.
    final result = _iosUpdates.then((_) => update());
    _iosUpdates = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  static String _outcome(WidgetUpdateResult result) => switch (result) {
    WidgetUpdateResult.accepted => 'submitted',
    WidgetUpdateResult.failed => 'failed',
    WidgetUpdateResult.notSupported => 'skipped',
  };

  static String _reason(WidgetUpdateResult result) => switch (result) {
    WidgetUpdateResult.accepted => 'platform_acknowledged',
    WidgetUpdateResult.failed => 'bridge_failed',
    WidgetUpdateResult.notSupported => 'unsupported_platform',
  };

  static Future<WidgetUpdateResult> _updateTodayWidget({
    String? themeMode,
    String? trigger,
  }) async {
    final logger = AppLogger.I;
    final stepId = logger.newTraceId(bytes: 8);
    final elapsed = Stopwatch()..start();
    final fields = {
      'trigger': trigger,
      'branch': true,
      'hasThemeMode': themeMode != null && themeMode.isNotEmpty,
    };
    void step(
      WidgetUpdateResult result, {
      int? attempt,
      Object? error,
      StackTrace? stackTrace,
    }) => logger.step(
      'widget.bridge',
      stepId: stepId,
      attempt: attempt,
      durationMs: elapsed.elapsedMilliseconds,
      outcome: _outcome(result),
      reason: _reason(result),
      error: error,
      stackTrace: stackTrace,
      fields: fields,
    );

    final isIOS = debugIsIOSOverride ?? Platform.isIOS;
    if (!(debugIsAndroidOverride ?? Platform.isAndroid) && !isIOS) {
      step(WidgetUpdateResult.notSupported);
      return WidgetUpdateResult.notSupported;
    }
    final arguments = <String, Object?>{
      'themeMode': ?themeMode,
      'trigger': ?trigger,
      'operationId': ?logger.currentTraceId,
      'stepId': stepId,
    };
    final invoke = debugMethodInvoker ?? _invokePlatformMethod;
    logger.step(
      'widget.bridge',
      stepId: stepId,
      outcome: 'started',
      fields: fields,
    );
    Object? firstFailure;
    for (var attempt = 1; attempt <= 2; attempt++) {
      try {
        arguments['attempt'] = attempt;
        if (isIOS) {
          arguments['snapshotJson'] = await WidgetSnapshot.encode(
            themeMode: themeMode,
          );
        }
        await invoke('updateTodayWidget', arguments);
        step(WidgetUpdateResult.accepted, attempt: attempt);
        if (firstFailure != null) {
          logger.recoverStep(firstFailure, attempt: attempt);
        }
        return WidgetUpdateResult.accepted;
      } catch (error, stackTrace) {
        step(
          WidgetUpdateResult.failed,
          attempt: attempt,
          error: error,
          stackTrace: stackTrace,
        );
        if (attempt == 2) return WidgetUpdateResult.failed;
        firstFailure = error;
        logger.step(
          'widget.bridgeRetry',
          stepId: stepId,
          attempt: attempt,
          outcome: 'scheduled',
          fields: {'backoff_ms': _retryDelay.inMilliseconds},
        );
        final delay = debugDelay;
        if (delay == null) {
          await Future<void>.delayed(_retryDelay);
        } else {
          await delay(_retryDelay);
        }
      }
    }
    return WidgetUpdateResult.failed;
  }

  static Future<void> _invokePlatformMethod(
    String method,
    Map<String, Object?> arguments,
  ) async {
    await _channel.invokeMethod<void>(method, arguments);
  }

  @visibleForTesting
  static void resetDebugOverrides() {
    debugIsAndroidOverride = null;
    debugIsIOSOverride = null;
    debugMethodInvoker = null;
    debugDelay = null;
  }
}
