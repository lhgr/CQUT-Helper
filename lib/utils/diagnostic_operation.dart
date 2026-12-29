import 'app_logger.dart';
import 'diagnostic_event.dart';

/// The primary result is written once, when the operation finishes.
class DiagnosticOperation {
  String outcome = 'succeeded';
  String? reason;
  Object? error;
  StackTrace? stackTrace;
  Map<String, Object?> fields = const {};

  void finish(
    String outcome, {
    String? reason,
    Object? error,
    StackTrace? stackTrace,
    Map<String, Object?> fields = const {},
  }) {
    this.outcome = outcome;
    this.reason = reason;
    this.error = error;
    this.stackTrace = stackTrace;
    this.fields = fields;
  }
}

/// API and cache entry points start a trace when invoked directly and become
/// steps of the existing operation when called from an enclosing business flow.
Future<T> runDiagnosticOperation<T>(
  String module,
  String stage,
  Future<T> Function() action, {
  Map<String, Object?> fields = const {},
}) => traceDiagnosticWork(
  '$module.$stage',
  trigger: 'direct_call',
  fields: fields,
  body: (_) => action(),
);

Future<T> traceDiagnosticWork<T>(
  String name, {
  required String trigger,
  required Future<T> Function(DiagnosticOperation operation) body,
  Map<String, Object?> fields = const {},
}) async {
  final logger = AppLogger.I;
  if (logger.currentTraceId == null) {
    return logger.operation(name, trigger: trigger, fields: fields, body: body);
  }
  final stepId = logger.newTraceId(bytes: 8);
  final elapsed = Stopwatch()..start();
  final result = DiagnosticOperation();
  logger.step(
    name,
    stepId: stepId,
    outcome: 'started',
    fields: {'trigger': trigger, ...fields},
  );
  try {
    return await body(result);
  } catch (error, stackTrace) {
    final cancelled = isDiagnosticCancellation(error);
    if (result.outcome != 'skipped' && result.outcome != 'cancelled') {
      result.finish(
        cancelled ? 'cancelled' : 'failed',
        reason: cancelled ? 'request_cancelled' : null,
        error: cancelled ? null : error,
        stackTrace: stackTrace,
      );
    }
    rethrow;
  } finally {
    logger.step(
      name,
      stepId: stepId,
      outcome: result.outcome,
      reason: result.reason,
      error: result.error,
      stackTrace: result.stackTrace,
      durationMs: elapsed.elapsedMilliseconds,
      fields: {'trigger': trigger, ...fields, ...result.fields},
    );
  }
}
