import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';

import 'app_logger.dart';
import 'diagnostic_error.dart';

class DioLogInterceptor extends Interceptor {
  DioLogInterceptor({required this.logger, this.tag = 'HTTP'});

  final AppLogger logger;
  final String tag;

  /// Opts in to sending the diagnostic request ID as a query parameter.
  static const forwardRequestId = 'diagnostic_forward_request_id';

  static const _startKey = '__diagnostic_start';

  /// Explicit operation identifiers take precedence over the caller's zone.
  static const operationId = 'diagnostic_operation_id';

  static const _traceKey = '__diagnostic_operation';
  static const _requestKey = '__diagnostic_request';
  static const _failureKey = '__diagnostic_http_failure';

  static String? capturedOperationId(RequestOptions options) =>
      options.extra[_traceKey] as String?;

  static String? capturedRequestId(RequestOptions options) =>
      options.extra[_requestKey] as String?;

  static String? capturedFailure(RequestOptions options) =>
      options.extra[_failureKey] as String?;

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    options.extra[_failureKey] = null;
    options.extra[_startKey] = Stopwatch()..start();
    final explicit = options.extra[operationId];
    options.extra[_traceKey] = explicit is String && explicit.isNotEmpty
        ? explicit
        : logger.currentTraceId ?? logger.newTraceId();
    final requestId = logger.newTraceId();
    options.extra[_requestKey] = requestId;
    if (options.extra[forwardRequestId] == true) {
      options.queryParameters['request_id'] = requestId;
    }
    // Capture context here: asynchronous Dio callbacks need not run in the
    // caller's zone, and each physical request still keeps its own request ID.
    for (final entry in {
      'diagnostic_attempt': Zone.current[diagnosticAttemptZoneKey],
      'diagnostic_max_attempts': Zone.current[diagnosticMaxAttemptsZoneKey],
      'diagnostic_fallback': Zone.current[diagnosticFallbackZoneKey],
      'diagnostic_retry_group_id': logger.currentRetryGroupId,
    }.entries) {
      if (entry.value == null) {
        options.extra.remove(entry.key);
      } else {
        options.extra[entry.key] = entry.value;
      }
    }
    final retryGroupId = options.extra['diagnostic_retry_group_id'];
    options.extra.remove('diagnostic_retry_request_slot');
    if (retryGroupId is String) {
      options.extra['diagnostic_retry_request_slot'] = logger
          .captureRetryRequestSlot(
            retryGroupId: retryGroupId,
            attempt: options.extra['diagnostic_attempt'] is int
                ? options.extra['diagnostic_attempt'] as int
                : null,
            method: options.method,
            uri: sanitizeUriForLogging(options.uri),
          );
    }
    logger.request(
      'request.started',
      tag,
      outcome: 'started',
      fields: _fields(options),
    );
    handler.next(options);
  }

  Map<String, Object?> _fields(RequestOptions options, {int? status}) => {
    ...diagnosticServiceIdentity(
      service: options.extra['diagnostic_service'] as String? ?? tag,
      method: options.method,
      uri: options.uri,
    ),
    'net': true,
    'method': options.method,
    'uri': sanitizeUriForLogging(options.uri),
    'duration_ms':
        ?(options.extra[_startKey] as Stopwatch?)?.elapsedMilliseconds,
    'trace_id': options.extra[_traceKey],
    'request_id': options.extra[_requestKey],
    if (options.extra['diagnostic_retry_group_id'] is String)
      'retry_group_id': options.extra['diagnostic_retry_group_id'],
    if (options.extra['diagnostic_retry_request_slot'] is int)
      'retry_request_slot': options.extra['diagnostic_retry_request_slot'],
    if (options.extra['diagnostic_attempt'] is int)
      'attempt': options.extra['diagnostic_attempt'],
    if (options.extra['diagnostic_max_attempts'] is int)
      'max_attempts': options.extra['diagnostic_max_attempts'],
    if ({
          'none',
          'cached',
          'refreshed',
          'failed',
        }.contains(options.extra['diagnostic_auth_attempt']) ||
        options.extra['diagnostic_auth_attempt'] is int)
      'auth_attempt': options.extra['diagnostic_auth_attempt'],
    if (options.extra['diagnostic_auth_max_attempts'] is int)
      'auth_max_attempts': options.extra['diagnostic_auth_max_attempts'],
    if (options.extra['diagnostic_fallback'] is bool)
      'fallback': options.extra['diagnostic_fallback'],
    'connect_timeout_ms': ?options.connectTimeout?.inMilliseconds,
    'send_timeout_ms': ?options.sendTimeout?.inMilliseconds,
    'receive_timeout_ms': ?options.receiveTimeout?.inMilliseconds,
    'status_code': ?status,
    'action': 'request',
  };

  Map<String, Object?> _responseFields(Response? response) {
    if (response == null) return const {};
    final headers = <String, String>{};
    for (final name in const [
      'server',
      'cf-ray',
      'via',
      'x-request-id',
      'content-type',
    ]) {
      final values = response.headers[name];
      if (values == null || values.isEmpty) continue;
      // Never copy arbitrary headers, cookies, body text, or unlimited values.
      final safe = sanitizeDiagnosticText(values.take(2).join(', '));
      final bounded = StringBuffer();
      var bytes = 0;
      for (final rune in safe.runes) {
        final part = String.fromCharCode(rune);
        final length = utf8.encode(part).length;
        if (bytes + length > 256) break;
        bounded.write(part);
        bytes += length;
      }
      headers[name] = bounded.toString();
    }
    return {
      if (headers.isNotEmpty) 'response_headers': headers,
      ...diagnosticCloudflareDetails(response),
      'body_omitted_reason': 'privacy_policy',
    };
  }

  @override
  void onResponse(Response response, ResponseInterceptorHandler handler) {
    final options = response.requestOptions;
    final status = response.statusCode;
    final expected = _expectedStatus(options, status);
    final failed = status != null && status >= 400 && !expected;
    final requiresValidation =
        options.extra['diagnostic_validate_response'] == true;
    final eventId = logger.request(
      'request.transport',
      tag,
      outcome: expected
          ? 'skipped'
          : failed
          ? 'failed'
          : requiresValidation
          ? 'received'
          : 'succeeded',
      reason: expected
          ? 'expected_http_status'
          : failed
          ? 'HTTP $status'
          : null,
      fields: {
        ..._fields(options, status: status),
        ..._responseFields(response),
        if (failed)
          'error_category': classifyDiagnosticError(
            response,
            stage: 'http_response',
            statusCode: status,
            module: tag,
          ),
      },
    );
    if (failed) options.extra[_failureKey] = eventId;
    handler.next(response);
  }

  /// API payload checks run after Dio's transport interceptor has returned.
  void logValidationFailure(
    Response response,
    Object error,
    StackTrace stack, {
    String? reason,
  }) {
    logger.request(
      'request.validated',
      tag,
      outcome: 'failed',
      error: error,
      stackTrace: stack,
      reason: reason,
      fields: {
        ..._fields(response.requestOptions, status: response.statusCode),
        'error_category':
            classifyDiagnosticError(error, stage: 'response_decode') ??
            'DATA_PARSE_FAILED',
      },
    );
  }

  void logValidatedResponse(Response response) {
    logger.logServiceSuccess(
      tag,
      service:
          response.requestOptions.extra['diagnostic_service'] as String? ?? tag,
      method: response.requestOptions.method,
      uri: response.requestOptions.uri,
      statusCode: response.statusCode,
      fields: _fields(response.requestOptions, status: response.statusCode),
    );
  }

  Map<String, Object?> responseContext(Response response) =>
      _fields(response.requestOptions, status: response.statusCode);

  @override
  void onError(DioException err, ErrorInterceptorHandler handler) {
    final options = err.requestOptions;
    final status = err.response?.statusCode;
    final cancelled = err.type == DioExceptionType.cancel;
    final expected = _expectedStatus(options, status);
    final failed = !cancelled && !expected;
    logger.request(
      'request.transport',
      tag,
      outcome: cancelled
          ? 'cancelled'
          : expected
          ? 'skipped'
          : 'failed',
      reason: cancelled
          ? 'request_cancelled'
          : expected
          ? 'expected_http_status'
          : null,
      error: failed ? err : null,
      stackTrace: failed ? err.stackTrace : null,
      fields: {
        ..._fields(options, status: status),
        ..._responseFields(err.response),
        if (failed) ...diagnosticErrorDetails(err),
        'dio_type': err.type.name,
      },
    );
    handler.next(err);
  }

  bool _expectedStatus(RequestOptions options, int? status) {
    final expected = options.extra['diagnostic_expected_statuses'];
    return status != null && expected is List && expected.contains(status);
  }
}
