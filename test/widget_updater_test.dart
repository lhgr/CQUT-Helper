import 'dart:async';
import 'dart:convert';

import 'package:cqut_helper/utils/widget_updater.dart';
import 'package:cqut_helper/utils/app_logger.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(WidgetUpdater.resetDebugOverrides);

  test(
    'iOS writes one atomic account-scoped snapshot and orders logout',
    () async {
      SharedPreferences.setMockInitialValues({'account': 'student'});
      WidgetUpdater.debugIsAndroidOverride = false;
      WidgetUpdater.debugIsIOSOverride = true;
      final firstStarted = Completer<void>();
      final releaseFirst = Completer<void>();
      final users = <String>[];
      WidgetUpdater.debugMethodInvoker = (method, arguments) async {
        expect(method, 'updateTodayWidget');
        final snapshot = jsonDecode(arguments['snapshotJson'] as String) as Map;
        users.add(snapshot['activeUserId'] as String);
        if (users.length == 1) {
          firstStarted.complete();
          await releaseFirst.future;
        }
      };
      final first = WidgetUpdater.updateTodayWidget();
      await firstStarted.future;
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove('account');
      final logout = WidgetUpdater.updateTodayWidget(trigger: 'logout');
      expect(users, ['student']);
      releaseFirst.complete();
      expect(await first, WidgetUpdateResult.accepted);
      expect(await logout, WidgetUpdateResult.accepted);
      expect(users, ['student', '']);
    },
  );

  test('retries a transient platform bridge failure', () async {
    WidgetUpdater.debugIsAndroidOverride = true;
    WidgetUpdater.debugDelay = (_) async {};
    var attempts = 0;
    final ids = <Object?>{};
    final stepIds = <Object?>{};
    WidgetUpdater.debugMethodInvoker = (method, arguments) async {
      attempts++;
      ids.add(arguments['operationId']);
      stepIds.add(arguments['stepId']);
      expect(arguments['attempt'], attempts);
      expect(method, 'updateTodayWidget');
      expect(arguments['trigger'], 'schedule_refresh');
      if (attempts == 1) throw MissingPluginException();
    };

    final result = await WidgetUpdater.updateTodayWidget(
      trigger: 'schedule_refresh',
    );

    expect(attempts, 2);
    expect(ids, hasLength(1));
    expect(stepIds, hasLength(1));
    expect(result, WidgetUpdateResult.accepted);
  });

  test('does not invoke the Android bridge on other platforms', () async {
    WidgetUpdater.debugIsAndroidOverride = false;
    var invoked = false;
    WidgetUpdater.debugMethodInvoker = (method, arguments) async {
      invoked = true;
    };

    final result = await WidgetUpdater.updateTodayWidget(
      trigger: 'schedule_refresh',
    );

    expect(invoked, isFalse);
    expect(result, WidgetUpdateResult.notSupported);
  });

  test(
    'final bridge failure keeps one operation and never reports success',
    () async {
      final logger = AppLogger.I;
      await logger.init(enableFile: false, enableConsole: false);
      addTearDown(logger.dispose);
      final previousSequence = logger.recent.isEmpty
          ? 0
          : logger.recent.last.sequence;
      WidgetUpdater.debugIsAndroidOverride = true;
      WidgetUpdater.debugDelay = (_) async {};
      final operationIds = <String>{};
      WidgetUpdater.debugMethodInvoker = (_, arguments) async {
        operationIds.add(arguments['operationId'] as String);
        throw MissingPluginException('bridge unavailable');
      };

      final result = await WidgetUpdater.updateTodayWidget(
        trigger: 'schedule_refresh',
      );
      expect(result, WidgetUpdateResult.failed);

      final failures = logger.recent
          .where(
            (event) =>
                event.tag == 'widget.bridge' &&
                event.sequence > previousSequence &&
                event.level.index >= LogLevel.warn.index,
          )
          .toList();
      expect(operationIds, hasLength(1));
      expect(
        failures.map((event) => event.fields?['trace_id']).toSet(),
        operationIds,
      );
      expect(failures.map((event) => event.fields?['outcome']), [
        'failed',
        'failed',
      ]);
      expect(
        logger.recent.any(
          (event) =>
              event.sequence > previousSequence &&
              event.tag == 'widget.bridge' &&
              event.fields?['outcome'] == 'submitted',
        ),
        isFalse,
      );
    },
  );
}
