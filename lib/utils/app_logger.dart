import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';

import 'diagnostic_error.dart';
import 'diagnostic_event.dart';
import 'diagnostic_operation.dart';
import 'diagnostics_export.dart';
import 'diagnostics_storage.dart';
import 'dio_log_interceptor.dart';

export 'diagnostic_operation.dart' show DiagnosticOperation;
export 'dio_log_interceptor.dart';

enum LogLevel { debug, info, warn, error, fatal }

class LogEvent {
  const LogEvent({
    required this.tag,
    required this.level,
    required this.message,
    required this.sequence,
    required this.fields,
  });

  final String tag, message;
  final LogLevel level;
  final int sequence;
  final Map<String, Object?>? fields;
}

class LogMetricsSnapshot {
  const LogMetricsSnapshot({
    required this.queueDepth,
    required this.queueBytes,
    required this.enqueued,
    required this.emitted,
    required this.dropped,
    required this.writeErrors,
  });

  final int queueDepth, queueBytes, enqueued, emitted, dropped, writeErrors;
}

class _QueuedEvent {
  _QueuedEvent(this.event) : bytes = utf8.encode(jsonEncode(event)).length + 1;

  final Map<String, Object?> event;
  final int bytes;

  bool get important =>
      event['kind'] == 'operation' ||
      event['level'] == 'error' ||
      event['level'] == 'fatal';
}

class _Failure {
  const _Failure(this.id, this.operationId, {this.requestId});

  final String id;
  final String? operationId, requestId;
}

class _RetryGroup {
  _RetryGroup(this.id);

  final String id;
  final slots = <(int?, String, String), int>{};
  final requestFailures = <String, List<_Failure>>{};
  final logicalFailures = <String, _Failure>{};
}

class AppLogger {
  AppLogger._();
  static final AppLogger I = AppLogger._();

  static const _maxQueueCount = 128;
  static const _maxQueueBytes = 512 * 1024;
  static const _batchCount = 16;
  static const _batchDelay = Duration(milliseconds: 100);
  static final _random = Random.secure();

  final _operationKey = Object();
  final _retryKey = Object();
  final _queue = ListQueue<_QueuedEvent>();
  final _recent = ListQueue<LogEvent>();
  final _retryGroups = <String, _RetryGroup>{};
  Expando<Map<String?, _Failure>> _failures = Expando();

  DiagnosticStorage? _storage;
  DiagnosticExport? _exports;
  Directory? _exportDirectory;
  DateTime Function() _now = DateTime.now;
  String _source = 'foreground', _version = 'unknown', _sessionId = '';
  int _sequence = 0, _queueBytes = 0;
  int _enqueued = 0, _emitted = 0, _dropped = 0, _writeErrors = 0;
  int _unreportedDrops = 0;
  String? _firstDropAt, _lastDropAt;
  bool _initialized = false, _console = false, _enableFile = true;
  LogLevel _minLevel = LogLevel.debug;
  Timer? _batchTimer;
  Future<void>? _writer;

  Future<void> init({
    String source = 'foreground',
    LogLevel? minLevel,
    bool enableConsole = true,
    bool enableFile = true,
    DiagnosticStorage? storage,
    Directory? exportDirectory,
    DateTime Function()? clock,
  }) async {
    if (_initialized) await dispose();
    _source = source;
    _console = enableConsole;
    _enableFile = enableFile;
    _minLevel = minLevel ?? LogLevel.debug;
    _now = clock ?? DateTime.now;
    _exportDirectory = exportDirectory;
    try {
      final package = await PackageInfo.fromPlatform();
      _version = '${package.version}+${package.buildNumber}';
    } catch (_) {}
    if (enableFile) {
      try {
        final writer = storage ?? await _createStorage();
        await writer.initialize();
        _storage = writer;
      } catch (_) {
        _writeErrors++;
      }
      if (source == 'foreground') {
        try {
          await (await _resolveExports()).cleanUp();
        } catch (_) {
          _writeErrors++;
        }
      }
    }
    for (final item in _queue) {
      item.event['source'] = source;
    }
    _initialized = true;
    _scheduleWrite(immediate: true);
  }

  Future<DiagnosticStorage> _createStorage() async {
    if (Platform.isAndroid) return AndroidDiagnosticStorage(_source);
    if (Platform.isIOS) return IOSDiagnosticStorage(_source);
    final support = await getApplicationSupportDirectory();
    return FileDiagnosticStorage(
      Directory('${support.path}/logs/diagnostics'),
      _source,
    );
  }

  String? get logFilePath => _storage?.path;
  String? get currentTraceId => Zone.current[_operationKey] as String?;
  _RetryGroup? get _currentRetry => Zone.current[_retryKey] as _RetryGroup?;
  String? get currentRetryGroupId => _currentRetry?.id;
  List<LogEvent> get recent => List.unmodifiable(_recent);
  LogMetricsSnapshot get metrics => LogMetricsSnapshot(
    queueDepth: _queue.length,
    queueBytes: _queueBytes,
    enqueued: _enqueued,
    emitted: _emitted,
    dropped: _dropped,
    writeErrors: _writeErrors,
  );

  String newTraceId({int bytes = 16}) => List.generate(
    bytes,
    (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();

  T runWithTraceId<T>(String id, T Function() body) =>
      runZoned(body, zoneValues: {_operationKey: id});

  Future<T> runWithTraceIdAsync<T>(String id, Future<T> Function() body) =>
      runWithTraceId(id, body);

  Future<T> operation<T>(
    String name, {
    required String trigger,
    required Future<T> Function(DiagnosticOperation operation) body,
    String? operationId,
    Map<String, Object?> fields = const {},
  }) => runZoned(
    () async {
      final stopwatch = Stopwatch()..start();
      final result = DiagnosticOperation();
      _record(
        LogLevel.info,
        'operation',
        name,
        outcome: 'started',
        fields: {'trigger': trigger, ...fields},
      );
      try {
        return await body(result);
      } catch (error, stackTrace) {
        final cancelled = isDiagnosticCancellation(error);
        if (result.outcome != 'skipped' &&
            result.outcome != 'cancelled' &&
            !identical(result.error, error)) {
          result.finish(
            cancelled ? 'cancelled' : 'failed',
            reason: cancelled ? 'request_cancelled' : null,
            error: cancelled ? null : error,
            stackTrace: stackTrace,
          );
        }
        rethrow;
      } finally {
        _record(
          result.outcome == 'failed' ? LogLevel.error : LogLevel.info,
          'operation',
          name,
          outcome: result.outcome,
          reason: result.reason,
          durationMs: stopwatch.elapsedMilliseconds,
          error: result.error,
          stackTrace: result.stackTrace,
          fields: {'trigger': trigger, ...fields, ...result.fields},
          immediate: true,
        );
      }
    },
    zoneValues: {
      _operationKey: operationId ?? newTraceId(),
      _retryKey: null,
      diagnosticRetryGroupZoneKey: null,
      diagnosticAttemptZoneKey: null,
      diagnosticMaxAttemptsZoneKey: null,
      diagnosticFallbackZoneKey: null,
    },
  );

  void step(
    String name, {
    String? outcome,
    String? reason,
    String? stepId,
    String? operationId,
    int? attempt,
    int? durationMs,
    Object? error,
    StackTrace? stackTrace,
    Map<String, Object?> fields = const {},
  }) => _record(
    error != null || outcome == 'failed' ? LogLevel.error : LogLevel.info,
    'step',
    name,
    stepId: stepId,
    operationId: operationId,
    outcome: outcome,
    reason: reason,
    durationMs: durationMs,
    attempt: attempt,
    error: error,
    stackTrace: stackTrace,
    fields: fields,
  );

  Future<T> runWithRetryGroup<T>(Future<T> Function() action) async {
    final group = _RetryGroup(newTraceId());
    _retryGroups[group.id] = group;
    try {
      return await runZoned(
        action,
        zoneValues: {_retryKey: group, diagnosticRetryGroupZoneKey: group.id},
      );
    } finally {
      _retryGroups.remove(group.id);
    }
  }

  int? captureRetryRequestSlot({
    required String retryGroupId,
    required int? attempt,
    required String method,
    required String uri,
  }) {
    final group = _retryGroups[retryGroupId];
    if (group == null) return null;
    return group.slots.update(
      (attempt, method, uri),
      (slot) => slot + 1,
      ifAbsent: () => 1,
    );
  }

  void retryFailed(
    Object error,
    StackTrace stackTrace, {
    required int attempt,
    required int maxAttempts,
    required bool willRetry,
    required String reason,
    required int backoffMs,
  }) {
    final group = _currentRetry;
    final cancelled = isDiagnosticCancellation(error);
    _record(
      cancelled ? LogLevel.info : LogLevel.error,
      'retry',
      'retry.attempt',
      outcome: cancelled ? 'cancelled' : 'failed',
      reason: reason,
      error: cancelled ? null : error,
      stackTrace: stackTrace,
      attempt: attempt,
      fields: {
        'max_attempts': maxAttempts,
        'will_retry': willRetry,
        'backoff_ms': backoffMs,
      },
    );
    final failure = _failureFor(error, currentTraceId);
    if (failure != null && failure.requestId == null) {
      group?.logicalFailures[failure.id] = failure;
    }
  }

  void retrySucceeded(int attempt) {
    final group = _currentRetry;
    _record(
      LogLevel.info,
      'retry',
      'retry.attempt',
      outcome: 'succeeded',
      attempt: attempt,
    );
    for (final failure in group?.logicalFailures.values ?? <_Failure>[]) {
      _recover(failure, retryGroupId: group?.id, attempt: attempt);
    }
  }

  String? request(
    String name,
    String tag, {
    required String outcome,
    required Map<String, Object?> fields,
    Object? error,
    StackTrace? stackTrace,
    String? reason,
  }) {
    final operationId = fields['trace_id'] as String? ?? currentTraceId;
    final groupId = fields['retry_group_id'] as String?;
    final group = _retryGroups[groupId];
    final attempt = fields['attempt'] as int?;
    final slot = fields['retry_request_slot'];
    final key = slot is int
        ? '$operationId|${fields['method']}|${fields['uri']}|$slot'
        : null;
    final id = _record(
      outcome == 'failed' ? LogLevel.error : LogLevel.info,
      'request',
      name,
      operationId: operationId,
      requestId: fields['request_id'] as String?,
      retryGroupId: groupId,
      attempt: attempt,
      durationMs: fields['duration_ms'] as int?,
      outcome: outcome,
      reason: reason,
      error: error,
      stackTrace: stackTrace,
      fields: {...fields, 'module': tag},
      newRoot: outcome == 'failed',
    );
    if (group == null || key == null || id == null) return id;
    if (outcome == 'failed') {
      group.requestFailures
          .putIfAbsent(key, () => [])
          .add(
            _Failure(
              id,
              operationId,
              requestId: fields['request_id'] as String?,
            ),
          );
    } else if (outcome == 'succeeded') {
      for (final failure in group.requestFailures.remove(key) ?? <_Failure>[]) {
        _recover(failure, retryGroupId: groupId, attempt: attempt);
      }
    }
    return id;
  }

  void _recover(_Failure cause, {String? retryGroupId, int? attempt}) =>
      _record(
        LogLevel.info,
        'retry',
        'retry.recovered',
        operationId: cause.operationId,
        requestId: cause.requestId,
        retryGroupId: retryGroupId,
        attempt: attempt,
        causeEventId: cause.id,
        outcome: 'succeeded',
      );

  void recoverStep(Object cause, {int? attempt}) {
    final failure = _failureFor(cause, currentTraceId);
    if (failure != null) _recover(failure, attempt: attempt);
  }

  void linkFailure(Object mapped, Object cause) {
    if (!canLinkDiagnosticError(mapped) || identical(mapped, cause)) return;
    final scope = currentTraceId;
    final failure = _failureFor(cause, scope);
    if (failure != null) _rememberFailure(mapped, scope, failure);
  }

  _Failure? _failureFor(Object error, String? scope) {
    final known = canLinkDiagnosticError(error)
        ? (_failures[error]?[scope])
        : null;
    if (known != null || error is! DioException) return known;
    // Some clients accept HTTP errors at the Dio layer and convert the same
    // response to a DioException after the interceptor has recorded it.
    final options = error.requestOptions;
    final failure = DioLogInterceptor.capturedFailure(options);
    if (failure == null ||
        DioLogInterceptor.capturedOperationId(options) != scope) {
      return null;
    }
    return _Failure(
      failure,
      scope,
      requestId: DioLogInterceptor.capturedRequestId(options),
    );
  }

  void _rememberFailure(Object error, String? scope, _Failure failure) {
    if (!canLinkDiagnosticError(error)) return;
    final roots = _failures[error] ??= {};
    if (!roots.containsKey(scope) && roots.length >= 8) {
      roots.remove(roots.keys.first);
    }
    roots[scope] = failure;
  }

  void logServiceSuccess(
    String tag, {
    required String service,
    required String method,
    required Uri uri,
    int? statusCode,
    Map<String, Object?> fields = const {},
  }) => request(
    'request.validated',
    tag,
    outcome: 'succeeded',
    fields: {
      ...fields,
      ...diagnosticServiceIdentity(service: service, method: method, uri: uri),
      'uri': sanitizeUriForLogging(uri),
      'status_code': ?statusCode,
    },
  );

  void debug(
    String tag,
    String message, {
    Object? error,
    StackTrace? stackTrace,
    Map<String, Object?>? fields,
  }) => log(
    LogLevel.debug,
    tag,
    message,
    error: error,
    stackTrace: stackTrace,
    fields: fields,
  );

  void info(
    String tag,
    String message, {
    Object? error,
    StackTrace? stackTrace,
    Map<String, Object?>? fields,
  }) => log(
    LogLevel.info,
    tag,
    message,
    error: error,
    stackTrace: stackTrace,
    fields: fields,
  );

  void warn(
    String tag,
    String message, {
    Object? error,
    StackTrace? stackTrace,
    Map<String, Object?>? fields,
  }) => log(
    LogLevel.warn,
    tag,
    message,
    error: error,
    stackTrace: stackTrace,
    fields: fields,
  );

  void error(
    String tag,
    String message, {
    Object? error,
    StackTrace? stackTrace,
    Map<String, Object?>? fields,
  }) => log(
    LogLevel.error,
    tag,
    message,
    error: error,
    stackTrace: stackTrace,
    fields: fields,
  );

  void logOperationFailure(
    String tag,
    String message, {
    required Object error,
    StackTrace? stackTrace,
    Map<String, Object?>? fields,
    LogLevel level = LogLevel.error,
  }) => log(
    level,
    tag,
    message,
    error: error,
    stackTrace: stackTrace,
    fields: fields,
  );

  void logOperationOutcome(
    String tag,
    String message, {
    required String outcome,
    Object? error,
    StackTrace? stackTrace,
    Map<String, Object?> fields = const {},
  }) => log(
    outcome == 'failed' ? LogLevel.error : LogLevel.info,
    tag,
    message,
    error: error,
    stackTrace: stackTrace,
    fields: {...fields, 'outcome': outcome},
  );

  void event(
    LogLevel level,
    String tag, {
    required String event,
    required String messageZh,
    String? message,
    String? module,
    String? action,
    String? status,
    String? reason,
    Object? error,
    StackTrace? stackTrace,
    Map<String, Object?>? fields,
  }) => log(
    level,
    module ?? tag,
    message ?? messageZh,
    error: error,
    stackTrace: stackTrace,
    fields: {
      ...?fields,
      'event': event,
      'action': ?action,
      'status': ?status,
      'reason': ?reason,
    },
  );

  void log(
    LogLevel level,
    String tag,
    String message, {
    Object? error,
    StackTrace? stackTrace,
    Map<String, Object?>? fields,
  }) {
    try {
      final stage = fields?['event'] ?? fields?['stage'] ?? fields?['action'];
      final name = stage == null
          ? '$tag.${level.name}'
          : stage.toString().contains('.')
          ? '$stage'
          : '$tag.$stage';
      final cancelled = isDiagnosticCancellation(error);
      final kind = error != null && !cancelled
          ? 'error'
          : stage == null
          ? 'event'
          : 'step';
      _record(
        cancelled ? LogLevel.info : level,
        kind,
        name,
        operationId:
            fields?['operation_id'] as String? ??
            fields?['trace_id'] as String?,
        retryGroupId: fields?['retry_group_id'] as String?,
        requestId: fields?['request_id'] as String?,
        attempt: fields?['attempt'] as int?,
        durationMs: fields?['duration_ms'] as int?,
        outcome: cancelled
            ? 'cancelled'
            : (fields?['outcome'] ?? fields?['status'])?.toString(),
        reason: fields?['reason']?.toString(),
        error: cancelled ? null : error,
        stackTrace: stackTrace,
        fields: {...?fields, 'module': tag, 'message': message},
      );
    } catch (_) {
      _writeErrors++;
    }
  }

  String? _record(
    LogLevel level,
    String kind,
    String name, {
    String? operationId,
    String? stepId,
    String? requestId,
    String? retryGroupId,
    int? attempt,
    String? causeEventId,
    String? outcome,
    String? reason,
    int? durationMs,
    Object? error,
    StackTrace? stackTrace,
    Map<String, Object?> fields = const {},
    bool immediate = false,
    bool newRoot = false,
  }) {
    try {
      final scope = operationId ?? currentTraceId;
      final at = _now();
      final sequence = ++_sequence;
      final id = _nextEventId(sequence);
      final root = error == null || newRoot ? null : _failureFor(error, scope);
      final failed = error != null || outcome == 'failed';
      final category = root == null && failed
          ? fields['error_category'] ??
                classifyDiagnosticError(
                  error,
                  module: fields['module'] as String?,
                  stage: name,
                  statusCode: fields['status_code'] as int?,
                )
          : null;
      final safeFields = sanitizeDiagnosticFields({
        if (root == null && error != null)
          'errorType': error.runtimeType.toString(),
        'errorCategory': ?category,
        for (final field in fields.entries)
          if (!_eventEnvelopeKeys.contains(field.key)) field.key: field.value,
      });
      if (root == null && error != null) {
        safeFields['stackTrace'] = boundedDiagnosticText(
          (stackTrace ?? StackTrace.current).toString(),
          8192,
        );
      }
      final record = <String, Object?>{
        'v': 6,
        'ts': at.toUtc().toIso8601String(),
        'eventId': id,
        'source': _source,
        'level': level.name,
        'kind': kind,
        'name': diagnosticIdentifier(name),
        if (scope != null) 'operationId': boundedDiagnosticText(scope, 256),
        'stepId': ?stepId,
        'requestId': ?requestId,
        'retryGroupId': ?(retryGroupId ?? currentRetryGroupId),
        'attempt': ?(attempt ?? Zone.current[diagnosticAttemptZoneKey] as int?),
        'causeEventId': ?(causeEventId ?? root?.id),
        'outcome': ?(outcome ?? (failed ? 'failed' : null)),
        if (reason != null || (error != null && root == null))
          'reason': boundedDiagnosticText(
            reason ?? safeDiagnosticErrorSummary(error),
            1024,
          ),
        'durationMs': ?durationMs,
        'fields': safeFields,
      };
      if (error != null && root == null && level != LogLevel.debug) {
        _rememberFailure(
          error,
          scope,
          _Failure(id, scope, requestId: requestId),
        );
      }
      if (kDebugMode) {
        _recent.add(
          LogEvent(
            tag: fields['module'] as String? ?? name,
            level: level,
            message: safeFields['message'] as String? ?? name,
            sequence: sequence,
            fields: {
              ...safeFields,
              'outcome': record['outcome'],
              'reason': record['reason'],
              'trace_id': scope,
              'request_id': requestId,
            },
          ),
        );
        if (_recent.length > 64) _recent.removeFirst();
      }
      if (_console && level.index >= _minLevel.index) {
        debugPrint(jsonEncode(record));
      }
      if (_enableFile && level != LogLevel.debug) {
        _enqueue(_QueuedEvent(record));
        _scheduleWrite(
          immediate: immediate || level.index >= LogLevel.error.index,
        );
      }
      return id;
    } catch (_) {
      _writeErrors++;
      return null;
    }
  }

  String _nextEventId(int sequence) {
    if (_sessionId.isEmpty) _sessionId = newTraceId(bytes: 8);
    return '$_sessionId-${sequence.toRadixString(36)}';
  }

  void _enqueue(_QueuedEvent item) {
    _enqueued++;
    while (_queue.length >= _maxQueueCount ||
        _queueBytes + item.bytes > _maxQueueBytes) {
      final expendable = _queue.where((event) => !event.important).firstOrNull;
      final candidate =
          expendable ?? (item.important ? _queue.firstOrNull : null);
      if (candidate == null) {
        _noteDrop(item);
        return;
      }
      _queue.remove(candidate);
      _queueBytes -= candidate.bytes;
      _noteDrop(candidate);
    }
    _queue.add(item);
    _queueBytes += item.bytes;
  }

  void _noteDrop(_QueuedEvent item) {
    final time = item.event['ts'] as String;
    _dropped++;
    _unreportedDrops++;
    if (_firstDropAt == null || time.compareTo(_firstDropAt!) < 0) {
      _firstDropAt = time;
    }
    if (_lastDropAt == null || time.compareTo(_lastDropAt!) > 0) {
      _lastDropAt = time;
    }
  }

  void _scheduleWrite({bool immediate = false}) {
    if (!_initialized || _writer != null || _queue.isEmpty) return;
    if (!immediate && _queue.length < _batchCount) {
      _batchTimer ??= Timer(_batchDelay, () {
        _batchTimer = null;
        _scheduleWrite(immediate: true);
      });
      return;
    }
    _batchTimer?.cancel();
    _batchTimer = null;
    _writer = Future<void>.microtask(_drain).whenComplete(() {
      _writer = null;
      _scheduleWrite();
    });
  }

  Future<void> _drain() async {
    final store = _storage;
    while (_queue.isNotEmpty || _unreportedDrops > 0) {
      final batch = <Map<String, Object?>>[];
      while (_queue.isNotEmpty && batch.length < _batchCount) {
        final item = _queue.removeFirst();
        _queueBytes -= item.bytes;
        batch.add(item.event);
      }
      if (_unreportedDrops > 0 && _queue.length < _batchCount) {
        batch.add({
          'v': 6,
          'ts': _now().toUtc().toIso8601String(),
          'eventId': _nextEventId(++_sequence),
          'source': _source,
          'level': 'warn',
          'kind': 'event',
          'name': 'diagnostics.dropped',
          'fields': {
            'count': _unreportedDrops,
            'firstDroppedAt': _firstDropAt,
            'lastDroppedAt': _lastDropAt,
          },
        });
        _unreportedDrops = 0;
        _firstDropAt = _lastDropAt = null;
      }
      if (store == null) continue;
      try {
        await store.writeBatch(batch);
        _emitted += batch.length;
      } catch (_) {
        _writeErrors++;
      }
    }
  }

  Future<void> flush() async {
    _scheduleWrite(immediate: true);
    while (_writer != null) {
      await _writer;
      _scheduleWrite(immediate: true);
    }
    try {
      await _storage?.flush();
    } catch (_) {
      _writeErrors++;
    }
  }

  Future<void> dispose() async {
    await flush();
    _batchTimer?.cancel();
    _batchTimer = null;
    _initialized = false;
    _storage = null;
    _exports = null;
    _recent.clear();
    _queue.clear();
    _failures = Expando();
    _retryGroups.clear();
    _sessionId = '';
    _sequence = _queueBytes = 0;
    _enqueued = _emitted = _dropped = _unreportedDrops = _writeErrors = 0;
    _firstDropAt = _lastDropAt = null;
    _enableFile = true;
  }

  Future<void> pruneLogs() async {
    await flush();
    try {
      await _storage?.prune();
    } catch (_) {
      _writeErrors++;
    }
  }

  Future<int?> getLogBytes() async {
    try {
      await flush();
      return await _storage?.bytes() ?? 0;
    } catch (_) {
      return null;
    }
  }

  Future<int> clearLogFiles() async {
    await flush();
    try {
      return await _storage?.clear() ?? 0;
    } finally {
      _recent.clear();
      _failures = Expando();
    }
  }

  Future<String> exportLogs() async {
    await flush();
    final storage = _storage;
    if (storage == null) throw const FileSystemException('诊断日志存储未初始化');
    final now = _now();
    final device = await DiagnosticDevice.read(_version, now);
    return (await (await _resolveExports()).create(
      storage,
      device: device,
      now: now,
    )).path;
  }

  Future<DiagnosticExport> _resolveExports() async {
    final existing = _exports;
    if (existing != null) return existing;
    final directory = _exportDirectory;
    return _exports = directory == null
        ? await DiagnosticExport.temporary()
        : DiagnosticExport(directory);
  }

  void installGlobalErrorHandlers() {
    FlutterError.onError = (details) {
      final imageError = details.library == 'image resource service';
      _record(
        imageError ? LogLevel.warn : LogLevel.fatal,
        'error',
        imageError ? 'app.imageError' : 'app.flutterError',
        error: details.exception,
        stackTrace: details.stack,
        fields: {'library': details.library},
      );
      if (!imageError) FlutterError.presentError(details);
    };
    PlatformDispatcher.instance.onError = (error, stack) {
      _record(
        LogLevel.fatal,
        'error',
        'app.uncaught',
        error: error,
        stackTrace: stack,
      );
      return true;
    };
  }

  DioLogInterceptor dioInterceptor({String tag = 'HTTP'}) =>
      DioLogInterceptor(logger: this, tag: tag);

  void attachToDio(Dio dio, {String tag = 'HTTP'}) {
    if (!dio.interceptors.any((i) => i is DioLogInterceptor)) {
      dio.interceptors.add(dioInterceptor(tag: tag));
    }
  }
}

const _eventEnvelopeKeys = {
  'event',
  'status',
  'reason',
  'outcome',
  'action',
  'stage',
  'diagnostic_kind',
  'error_category',
  'error_type',
  'trace_id',
  'operation_id',
  'operation_inferred',
  'request_id',
  'retry_group_id',
  'retry_request_slot',
  'duration_ms',
  'attempt',
};
