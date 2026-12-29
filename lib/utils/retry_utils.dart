import 'dart:math';

import 'app_logger.dart';
import 'diagnostic_error.dart';

Future<T> retryWithExponentialBackoff<T>(
  Future<T> Function() run, {
  int maxAttempts = 3,
  Duration initialDelay = const Duration(milliseconds: 400),
  double factor = 2.0,
  Duration maxDelay = const Duration(seconds: 4),
  int jitterMs = 250,
  bool Function(Object error)? shouldRetry,
  void Function(int attempt, Object error)? onError,
}) {
  final logger = AppLogger.I;

  Future<T> runGroup() => logger.runWithRetryGroup<T>(() async {
    for (int attempt = 1; attempt <= maxAttempts; attempt++) {
      try {
        final value = await runWithDiagnosticContext<T>(
          attempt: attempt,
          maxAttempts: maxAttempts,
          action: run,
        );
        logger.retrySucceeded(attempt);
        return value;
      } catch (error, stackTrace) {
        onError?.call(attempt, error);
        final retryAllowed = shouldRetry?.call(error) ?? true;
        final willRetry = retryAllowed && attempt < maxAttempts;
        var backoffMs = 0;
        if (willRetry) {
          final delay = initialDelay.inMilliseconds * pow(factor, attempt - 1);
          final jitter = jitterMs <= 0 ? 0 : Random().nextInt(jitterMs + 1);
          backoffMs = min(delay.round(), maxDelay.inMilliseconds) + jitter;
        }
        logger.retryFailed(
          error,
          stackTrace,
          attempt: attempt,
          maxAttempts: maxAttempts,
          willRetry: willRetry,
          reason: willRetry
              ? 'retry_allowed'
              : retryAllowed
              ? 'attempts_exhausted'
              : 'retry_rejected',
          backoffMs: backoffMs,
        );
        if (!willRetry) rethrow;
        final waiting = Stopwatch()..start();
        await Future<void>.delayed(Duration(milliseconds: backoffMs));
        logger.step(
          'retry.wait',
          outcome: 'succeeded',
          durationMs: waiting.elapsedMilliseconds,
          fields: {'attempted': attempt, 'backoff_ms': backoffMs},
        );
      }
    }
    throw StateError('retry failed');
  });

  if (logger.currentTraceId != null) return runGroup();
  return logger.operation(
    'network.retry',
    trigger: 'direct_call',
    body: (_) => runGroup(),
  );
}
