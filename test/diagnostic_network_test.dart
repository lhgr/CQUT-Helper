import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cqut_helper/utils/app_logger.dart';
import 'package:cqut_helper/utils/diagnostic_error.dart';
import 'package:cqut_helper/utils/diagnostics_storage.dart';
import 'package:cqut_helper/utils/retry_utils.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

class _RetryOnceAdapter implements HttpClientAdapter {
  _RetryOnceAdapter({this.failuresBeforeSuccess = 1});

  final int failuresBeforeSuccess;
  int attempts = 0;
  final List<DioException> errors = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    attempts++;
    if (attempts <= failuresBeforeSuccess) {
      final error = DioException(
        requestOptions: options,
        type: DioExceptionType.connectionTimeout,
        message: 'connection timeout',
      );
      errors.add(error);
      throw error;
    }
    return ResponseBody.fromString(
      jsonEncode({'ok': true}),
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class _ServerFailureAdapter implements HttpClientAdapter {
  int attempts = 0;
  Uri? requestUri;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    attempts++;
    requestUri = options.uri;
    return ResponseBody.fromString(
      '<html>private-response-body stuNo=20260001</html>',
      502,
      headers: {
        'server': ['cloudflare'],
        'cf-ray': ['ray-identifier'],
        'via': [
          'gateway',
          List.filled(300, '界').join(),
          'private-third-header-value',
        ],
        'x-request-id': ['request-identifier token=private-header-token'],
        'content-type': ['text/html'],
        'set-cookie': ['private-response-cookie'],
        'authorization': ['Bearer private-response-authorization'],
        'x-unlisted': ['private-unlisted-header'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class _ReorderedPairAdapter implements HttpClientAdapter {
  final pending = <String, Completer<ResponseBody>>{};
  final pairsStarted = <int, Completer<void>>{};

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    final attempt = options.extra['diagnostic_attempt'] as int;
    final request = options.extra['test_request'] as String;
    final result = Completer<ResponseBody>();
    pending['$attempt:$request'] = result;
    if (pending.containsKey('$attempt:a') &&
        pending.containsKey('$attempt:b')) {
      pairsStarted.putIfAbsent(attempt, Completer<void>.new).complete();
    }
    return result.future;
  }

  Future<void> waitForPair(int attempt) =>
      pairsStarted.putIfAbsent(attempt, Completer<void>.new).future;

  void complete(int attempt, String request) {
    pending['$attempt:$request']!.complete(
      ResponseBody.fromString(
        'response',
        attempt == 2 && request == 'a' ? 200 : 502,
        headers: {
          'content-type': ['text/plain'],
          'x-request-id': ['$request-$attempt'],
        },
      ),
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Cloudflare 530 extracts only explicit bounded error codes', () {
    Response<dynamic> response(Object? body, {bool cloudflare = true}) =>
        Response<dynamic>(
          requestOptions: RequestOptions(path: 'https://example.test/failed'),
          statusCode: 530,
          data: body,
          headers: Headers.fromMap({
            'server': [cloudflare ? 'cloudflare' : 'private-server'],
          }),
        );
    expect(
      diagnosticCloudflareDetails(response('error code: 1033')),
      containsPair('cloudflare_error_code', '1033'),
    );
    expect(
      diagnosticCloudflareDetails(response('<h1>Error 1016</h1>')),
      containsPair('cloudflare_error_code', '1016'),
    );
    expect(
      diagnosticCloudflareDetails(
        response('<h1><span>Error</span>&nbsp;<span>1033</span></h1>'),
      ),
      containsPair('cloudflare_error_code', '1033'),
    );
    expect(
      diagnosticCloudflareDetails(response(utf8.encode('error code: 1033'))),
      containsPair('cloudflare_error_code', '1033'),
    );
    expect(
      diagnosticCloudflareDetails(response('request 1033')),
      containsPair('cloudflare_code_result', 'not_found'),
    );
    final bounded = diagnosticCloudflareDetails(
      response('${'x' * (16 * 1024)} error code: 1033'),
    );
    expect(bounded['cloudflare_error_code'], isNull);
    expect(bounded['cloudflare_code_result'], 'not_found_in_prefix');
    expect(bounded['cloudflare_scan_truncated'], isTrue);
    expect(
      diagnosticCloudflareDetails(
        response('error code: 1033', cloudflare: false),
      ),
      {'cloudflare_code_result': 'not_cloudflare'},
    );
    expect(
      diagnosticCloudflareDetails(response({'error': 'error code: 1033'})),
      {'cloudflare_code_result': 'unsupported_body'},
    );
  });

  test('network categories use typed errors and platform DNS codes', () {
    DioException dioError(DioExceptionType type) => DioException(
      requestOptions: RequestOptions(path: '/'),
      type: type,
    );

    expect(
      classifyDiagnosticError(dioError(DioExceptionType.connectionTimeout)),
      'NETWORK_CONNECT_TIMEOUT',
    );
    expect(
      classifyDiagnosticError(dioError(DioExceptionType.receiveTimeout)),
      'NETWORK_RECEIVE_TIMEOUT',
    );
    expect(
      classifyDiagnosticError(
        DioException(
          requestOptions: RequestOptions(path: '/'),
          type: DioExceptionType.receiveTimeout,
          error: SocketException(
            'timed out',
            osError: OSError('timeout', 10060),
          ),
        ),
      ),
      'NETWORK_RECEIVE_TIMEOUT',
    );
    expect(
      classifyDiagnosticError(dioError(DioExceptionType.sendTimeout)),
      'NETWORK_SEND_TIMEOUT',
    );
    expect(
      classifyDiagnosticError(dioError(DioExceptionType.transformTimeout)),
      'NETWORK_TRANSFORM_TIMEOUT',
    );
    expect(
      classifyDiagnosticError(
        DioException(
          requestOptions: RequestOptions(path: '/'),
          type: DioExceptionType.unknown,
          error: SocketException(
            'Failed host lookup',
            osError: OSError('lookup', 8),
          ),
        ),
        platform: 'android',
      ),
      'NETWORK_DNS_FAILED',
    );
    expect(
      classifyDiagnosticError(
        SocketException('unclassified', osError: OSError('unknown', 8)),
        platform: 'linux',
      ),
      'NETWORK_CONNECTION_FAILED',
    );
    expect(
      classifyDiagnosticError(
        DioException(
          requestOptions: RequestOptions(path: '/'),
          type: DioExceptionType.badResponse,
          response: Response(
            requestOptions: RequestOptions(path: '/'),
            statusCode: 403,
          ),
        ),
      ),
      'HTTP_CLIENT_ERROR',
    );
    expect(
      classifyDiagnosticError(
        DioException(
          requestOptions: RequestOptions(path: '/'),
          type: DioExceptionType.badResponse,
          response: Response(
            requestOptions: RequestOptions(path: '/'),
            statusCode: 503,
          ),
        ),
      ),
      'HTTP_SERVER_ERROR',
    );
  });

  test(
    'diagnostic summaries omit FormatException source and redact secrets',
    () {
      final summary = safeDiagnosticErrorSummary(
        FormatException(
          'invalid JSON',
          '{"password":"private-password","token":"private-token"}',
        ),
      );
      expect(summary, 'invalid JSON');

      final text = sanitizeDiagnosticText(
        '{"token":"private-token","password":"private-password",'
        '"authorization":"Bearer private-bearer"}',
      );
      expect(text, isNot(contains('private-token')));
      expect(text, isNot(contains('private-password')));
      expect(text, isNot(contains('private-bearer')));
    },
  );

  final logger = AppLogger.I;
  late Directory root;
  late FileDiagnosticStorage storage;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('cqut-network-diagnostics');
    storage = FileDiagnosticStorage(
      Directory('${root.path}/records'),
      'foreground',
    );
    await logger.init(
      enableConsole: false,
      storage: storage,
      exportDirectory: Directory('${root.path}/exports'),
    );
  });

  tearDown(() async {
    await logger.dispose();
    await root.delete(recursive: true);
  });

  Future<List<Map<String, Object?>>> readRows() async {
    await logger.flush();
    return storage.snapshot();
  }

  Dio networking(HttpClientAdapter adapter) {
    final dio = Dio()..httpClientAdapter = adapter;
    logger.attachToDio(dio);
    addTearDown(() => dio.close(force: true));
    return dio;
  }

  test(
    'retry retains every physical request and links its exact recovery',
    () async {
      final dio = networking(_RetryOnceAdapter());
      final result = await logger.operation(
        'schedule.refresh',
        trigger: 'manual_refresh',
        body: (_) => retryWithExponentialBackoff(
          () => dio.get<dynamic>('https://example.test/schedule'),
          initialDelay: Duration.zero,
          jitterMs: 0,
        ),
      );
      expect(result.statusCode, 200);
      final rows = await readRows();
      final transport = rows
          .where((row) => row['name'] == 'request.transport')
          .toList();
      final starts = rows
          .where((row) => row['name'] == 'request.started')
          .toList();
      final recovery = rows.singleWhere(
        (row) => row['name'] == 'retry.recovered',
      );
      expect(transport.map((row) => row['outcome']), ['failed', 'succeeded']);
      expect(transport.map((row) => row['attempt']), [1, 2]);
      expect(
        transport.map((row) => row['requestId']),
        starts.map((row) => row['requestId']),
      );
      expect(transport.map((row) => row['requestId']).toSet(), hasLength(2));
      expect(transport.map((row) => row['retryGroupId']).toSet(), {
        recovery['retryGroupId'],
      });
      expect(recovery['causeEventId'], transport.first['eventId']);
      expect(
        (transport.first['fields'] as Map)['errorCategory'],
        'NETWORK_CONNECT_TIMEOUT',
      );
      expect(rows.map((row) => row['operationId']).toSet(), hasLength(1));
      expect(rows.where((row) => row['name'] == 'retry.wait'), hasLength(1));
    },
  );

  test(
    'concurrent retry groups in one operation cannot resolve each other',
    () async {
      final recovering = networking(_RetryOnceAdapter());
      final failing = networking(_RetryOnceAdapter(failuresBeforeSuccess: 3));
      await logger.operation(
        'schedule.refresh',
        trigger: 'manual_refresh',
        operationId: 'shared-operation',
        body: (_) async {
          Future<Response<dynamic>> run(Dio dio) => retryWithExponentialBackoff(
            () => dio.get<dynamic>('https://example.test/schedule'),
            maxAttempts: 2,
            initialDelay: Duration.zero,
            jitterMs: 0,
          );
          await Future.wait([
            run(recovering)
                .then<void>((response) => expect(response.statusCode, 200)),
            expectLater(run(failing), throwsA(isA<DioException>())),
          ]);
        },
      );
      final rows = await readRows();
      final transport = rows
          .where((row) => row['name'] == 'request.transport')
          .toList();
      final recovered = rows.singleWhere(
        (row) => row['name'] == 'retry.recovered',
      );
      final failed = transport
          .where((row) => row['outcome'] == 'failed')
          .toList();
      expect(failed, hasLength(3));
      expect(transport.map((row) => row['retryGroupId']).toSet(), hasLength(2));
      final first = failed.singleWhere(
        (row) => row['eventId'] == recovered['causeEventId'],
      );
      expect(first['retryGroupId'], recovered['retryGroupId']);
      expect(
        failed.where((row) => row['retryGroupId'] != recovered['retryGroupId']),
        hasLength(2),
      );
    },
  );

  test(
    'equal endpoints preserve slots when responses arrive out of order',
    () async {
      final adapter = _ReorderedPairAdapter();
      final dio = networking(adapter);
      final pending = retryWithExponentialBackoff(
        () => Future.wait([
          for (final id in ['a', 'b'])
            dio.get<dynamic>(
              'https://example.test/schedule',
              options: Options(extra: {'test_request': id}),
            ),
        ]),
        maxAttempts: 2,
        initialDelay: Duration.zero,
        jitterMs: 0,
      );
      final check = expectLater(pending, throwsA(isA<DioException>()));
      await adapter.waitForPair(1);
      // Complete the second request first to ensure correlation follows start order.
      adapter.complete(1, 'b');
      adapter.complete(1, 'a');
      await adapter.waitForPair(2);
      adapter.complete(2, 'b');
      adapter.complete(2, 'a');
      await check;
      final rows = await readRows();
      final recovered = rows.singleWhere(
        (row) => row['name'] == 'retry.recovered',
      );
      final cause = rows.singleWhere(
        (row) => row['eventId'] == recovered['causeEventId'],
      );
      expect(
        ((cause['fields'] as Map)['response_headers'] as Map)['x-request-id'],
        'a-1',
      );
      expect(
        rows.where((row) => row['name'] == 'request.transport'),
        hasLength(4),
      );
    },
  );

  test(
    'HTTP receipt does not resolve a request requiring validation',
    () async {
      final dio = networking(_RetryOnceAdapter());
      final diagnostics = logger.dioInterceptor();
      await expectLater(
        retryWithExponentialBackoff(
          () async {
            final response = await dio.get<dynamic>(
              'https://example.test/schedule',
              options: Options(extra: {'diagnostic_validate_response': true}),
            );
            final error = const FormatException('invalid schedule data');
            diagnostics.logValidationFailure(
              response,
              error,
              StackTrace.current,
            );
            throw error;
          },
          maxAttempts: 2,
          initialDelay: Duration.zero,
          jitterMs: 0,
        ),
        throwsFormatException,
      );
      final rows = await readRows();
      expect(rows.where((row) => row['name'] == 'retry.recovered'), isEmpty);
      expect(
        rows
            .where((row) => row['name'] == 'request.transport')
            .map((row) => row['outcome']),
        ['failed', 'received'],
      );
      final validation = rows.singleWhere(
        (row) => row['name'] == 'request.validated',
      );
      expect(validation['outcome'], 'failed');
      expect(
        (validation['fields'] as Map)['errorCategory'],
        'DATA_PARSE_FAILED',
      );
    },
  );

  test('explicit operation survives request callbacks and private HTTP data is omitted', () async {
    final adapter = _ServerFailureAdapter();
    final dio = networking(adapter);
    await expectLater(
      logger.runWithTraceIdAsync(
        'incidental-operation',
        () => dio.get<dynamic>(
          'https://example.test/schedule',
          queryParameters: {'credential': 'private-query'},
          options: Options(
            extra: {
              DioLogInterceptor.operationId: 'forwarded-operation',
              DioLogInterceptor.forwardRequestId: true,
            },
          ),
        ),
      ),
      throwsA(isA<DioException>()),
    );
    final rows = await readRows();
    expect(rows.map((row) => row['operationId']).toSet(), {
      'forwarded-operation',
    });
    final row = rows.singleWhere((row) => row['outcome'] == 'failed');
    final fields = row['fields'] as Map;
    final headers = fields['response_headers'] as Map;
    expect(fields['status_code'], 502);
    expect(fields['uri'], 'https://example.test/schedule');
    expect(adapter.requestUri!.queryParameters['request_id'], row['requestId']);
    expect(fields['body_omitted_reason'], 'privacy_policy');
    expect(headers['cf-ray'], 'ray-identifier');
    expect(headers['set-cookie'], isNull);
    expect(
      utf8.encode(headers['via'] as String).length,
      lessThanOrEqualTo(256),
    );
    expect(jsonEncode(rows), isNot(contains('private-')));
  });

  test(
    'a wrapped HTTP failure links back to the same response event',
    () async {
      final dio = networking(_ServerFailureAdapter());
      dio.options.validateStatus = (_) => true;
      final run = logger.operation(
        'schedule.refresh',
        trigger: 'manual_refresh',
        body: (_) async {
          final response = await dio.get<dynamic>(
            'https://example.test/schedule',
          );
          throw DioException.badResponse(
            statusCode: response.statusCode!,
            requestOptions: response.requestOptions,
            response: response,
          );
        },
      );
      await expectLater(run, throwsA(isA<DioException>()));
      final rows = await readRows();
      final transport = rows.singleWhere(
        (row) => row['name'] == 'request.transport',
      );
      final terminal = rows.singleWhere(
        (row) => row['kind'] == 'operation' && row['outcome'] == 'failed',
      );
      expect(transport['outcome'], 'failed');
      expect(terminal['operationId'], transport['operationId']);
      expect(terminal['causeEventId'], transport['eventId']);
      expect((terminal['fields'] as Map)['stackTrace'], isNull);
    },
  );
}
