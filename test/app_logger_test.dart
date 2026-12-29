import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cqut_helper/utils/app_logger.dart';
import 'package:cqut_helper/utils/diagnostics_storage.dart';
import 'package:flutter_test/flutter_test.dart';

class _MemoryStorage extends DiagnosticStorage {
  final rows = <Map<String, Object?>>[];
  Completer<void>? gate;
  bool fail = false;

  @override
  String get path => 'memory';

  @override
  Future<void> initialize() async {}

  @override
  Future<void> prune() async {}

  @override
  Future<void> write(Map<String, Object?> event) async {
    await gate?.future;
    if (fail) throw const FileSystemException('disk unavailable');
    rows.add(Map<String, Object?>.from(jsonDecode(jsonEncode(event)) as Map));
  }

  @override
  Future<List<Map<String, Object?>>> snapshot() async => rows.toList();

  @override
  Future<int> bytes() async => rows.fold<int>(
    0,
    (n, row) => n + utf8.encode(jsonEncode(row)).length + 1,
  );

  @override
  Future<int> clear() async {
    final count = rows.length;
    rows.clear();
    return count;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final logger = AppLogger.I;
  late _MemoryStorage storage;
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('cqut-app-logger');
    storage = _MemoryStorage();
    await logger.init(
      enableConsole: false,
      storage: storage,
      exportDirectory: Directory('${root.path}/export'),
    );
  });

  tearDown(() async {
    await logger.dispose();
    await root.delete(recursive: true);
  });

  test(
    'commits success, skipped decisions and one result per operation',
    () async {
      final value = await logger.operation(
        'schedule.refresh',
        trigger: 'manual_refresh',
        body: (operation) async {
          logger.debug('Schedule', 'console only');
          logger.step(
            'schedule.cacheRead',
            outcome: 'skipped',
            reason: 'cache_miss',
          );
          logger.step('schedule.pageApplied', outcome: 'succeeded');
          return 42;
        },
      );
      await logger.flush();
      expect(value, 42);
      final rows = storage.rows;
      expect(rows.map((row) => row['name']), [
        'schedule.refresh',
        'schedule.cacheRead',
        'schedule.pageApplied',
        'schedule.refresh',
      ]);
      expect(rows.map((row) => row['outcome']), [
        'started',
        'skipped',
        'succeeded',
        'succeeded',
      ]);
      expect(rows.every((row) => row['v'] == 6), isTrue);
      expect(
        rows.every((row) => DateTime.parse(row['ts'] as String).isUtc),
        isTrue,
      );
      expect(rows.map((row) => row['eventId']).toSet(), hasLength(4));
      expect(rows.map((row) => row['operationId']).toSet(), hasLength(1));
      expect(rows.last['durationMs'], isNonNegative);
    },
  );

  test(
    'concurrent operations and a reused error retain independent roots',
    () async {
      final sameError = StateError('offline');
      final resumed = Completer<void>();
      final settled = Completer<void>();
      Future<void> refresh(String id, Future<void> gate) => logger.operation(
        'schedule.refresh',
        trigger: 'manual_refresh',
        operationId: id,
        body: (_) async {
          await gate;
          try {
            throw sameError;
          } catch (error, stack) {
            logger.step(
              'schedule.networkLoad',
              error: error,
              stackTrace: stack,
            );
            rethrow;
          }
        },
      );
      final a = refresh('a', resumed.future);
      final b = refresh('b', settled.future);
      final results = Future.wait(
        [a, b].map((future) => expectLater(future, throwsA(same(sameError)))),
      );
      settled.complete();
      await Future<void>.delayed(Duration.zero);
      resumed.complete();
      await results;
      await logger.flush();
      for (final id in ['a', 'b']) {
        final rows = storage.rows
            .where((row) => row['operationId'] == id)
            .toList();
        expect(rows.map((row) => row['outcome']), [
          'started',
          'failed',
          'failed',
        ]);
        expect(rows[1]['causeEventId'], isNull);
        expect(rows[2]['causeEventId'], rows[1]['eventId']);
        expect(
          (rows[1]['fields'] as Map)['stackTrace'],
          contains('app_logger_test.dart'),
        );
        expect((rows[2]['fields'] as Map)['stackTrace'], isNull);
      }
    },
  );

  test('preserves the original exception and caller stack', () async {
    final failure = ArgumentError('invalid');
    final originalStack = StackTrace.fromString('original operation stack');
    try {
      await logger.operation<void>(
        'schedule.refresh',
        trigger: 'manual_refresh',
        body: (_) async => Error.throwWithStackTrace(failure, originalStack),
      );
      fail('The operation returned normally');
    } catch (error, stackTrace) {
      expect(error, same(failure));
      expect(stackTrace.toString(), originalStack.toString());
    }
  });

  test('retains uncaught errors without inventing an operation', () async {
    logger.error('App', 'unscoped failure', error: StateError('offline'));
    await logger.flush();
    final row = storage.rows.single;
    expect(row['operationId'], isNull);
    expect(row['kind'], 'error');
    expect(row['outcome'], 'failed');
  });

  test(
    'redacts structured credentials, nested bodies and diagnostic text',
    () async {
      logger.step(
        'schedule.cacheRead',
        fields: {
          'userId': 'private-account',
          'Password': 'private-password',
          'nested': {
            'response_body': 'private-course-data',
            'uri': 'https://example.test/path?login=private-query',
            'message': 'Bearer private-bearer',
          },
          'safe': 42,
        },
        error: StateError('token=private-error-secret'),
      );
      await logger.flush();
      final encoded = jsonEncode(storage.rows);
      expect(encoded, isNot(contains('private-')));
      expect(encoded, contains('<redacted>'));
      expect(encoded, contains('<omitted>'));
      expect((storage.rows.single['fields'] as Map)['safe'], 42);
    },
  );

  test(
    'queue saturation retains primary results and reports the discarded range',
    () async {
      storage.gate = Completer<void>();
      logger.error('App', 'block writer');
      await Future<void>.delayed(Duration.zero);
      await logger.operation(
        'schedule.refresh',
        trigger: 'manual_refresh',
        body: (operation) async =>
            operation.finish('skipped', reason: 'account_changed'),
      );
      for (var i = 0; i < 150; i++) {
        logger.step('schedule.prefetch', fields: {'sample': i});
      }
      expect(logger.metrics.queueDepth, lessThanOrEqualTo(128));
      expect(logger.metrics.queueBytes, lessThanOrEqualTo(512 * 1024));
      storage.gate!.complete();
      await logger.flush();
      expect(
        storage.rows.where((row) => row['kind'] == 'operation'),
        hasLength(2),
      );
      final dropped = storage.rows.singleWhere(
        (row) => row['name'] == 'diagnostics.dropped',
      );
      final fields = dropped['fields'] as Map;
      expect(fields['count'], logger.metrics.dropped);
      expect(DateTime.parse(fields['firstDroppedAt'] as String), isNotNull);
      expect(DateTime.parse(fields['lastDroppedAt'] as String), isNotNull);
    },
  );

  test('a failing writer does not change a business result', () async {
    storage.fail = true;
    expect(
      await logger.operation(
        'schedule.refresh',
        trigger: 'manual_refresh',
        body: (_) async => true,
      ),
      isTrue,
    );
    await logger.flush();
    expect(storage.rows, isEmpty);
    expect(logger.metrics.queueDepth, 0);
    expect(logger.metrics.writeErrors, greaterThan(0));
  });
}
