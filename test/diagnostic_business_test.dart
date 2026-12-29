import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cqut_helper/api/auth/auth_api.dart';
import 'package:cqut_helper/api/calendar/calendar_api.dart';
import 'package:cqut_helper/api/core/api_client.dart';
import 'package:cqut_helper/api/course/course_api.dart';
import 'package:cqut_helper/api/notice/notice_api.dart';
import 'package:cqut_helper/api/schedule/schedule_api.dart';
import 'package:cqut_helper/manager/schedule_cache_database.dart';
import 'package:cqut_helper/utils/app_logger.dart';
import 'package:cqut_helper/utils/diagnostics_storage.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_jwxt_session.dart';

class _ResponseAdapter implements HttpClientAdapter {
  _ResponseAdapter(this.respond);
  final Object Function(RequestOptions) respond;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final response = respond(options);
    if (response is DioException) throw response;
    if (response is ResponseBody) return response;
    return ResponseBody.fromString(
      jsonEncode(response),
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class _MalformedCourseApi extends CourseApi {
  @override
  Future<Map<String, dynamic>> fetchWeekEvents({
    required String userId,
    String? weekNum,
    String? yearTerm,
    String? password,
    String? encryptedPassword,
  }) async => {'eventList': 'unexpected-string'};
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temporary;
  late FileDiagnosticStorage storage;
  late HttpClientAdapter originalAdapter;
  final logger = AppLogger.I;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    temporary = await Directory.systemTemp.createTemp(
      'cqut-business-diagnostics-',
    );
    storage = FileDiagnosticStorage(
      Directory('${temporary.path}/records'),
      'foreground',
    );
    await logger.init(
      enableConsole: false,
      storage: storage,
      exportDirectory: Directory('${temporary.path}/exports'),
    );
    originalAdapter = ApiClient().dio.httpClientAdapter;
    await AuthApi().resetLoginContext();
  });

  tearDown(() async {
    ApiClient().dio.httpClientAdapter = originalAdapter;
    await logger.dispose();
    await temporary.delete(recursive: true);
  });

  Future<List<Map<String, Object?>>> records() async {
    await logger.flush();
    return storage.snapshot();
  }

  Map<String, Object?> fields(Map<String, Object?> event) =>
      event['fields'] as Map<String, Object?>;

  test(
    'direct notice queries are logged without exposing account credentials',
    () async {
      var calls = 0;
      final api = NoticeApi(
        accessEnabled: () async => true,
        sessionFactory: () => FakeJwxtSession(
          pageHandler: (_) {
            calls++;
            return {'totalResult': 0, 'items': <Object>[]};
          },
        ),
      );
      expect(
        (await api.fetchTermScheduleNotices(
          username: 'private-account',
          encryptedPassword: 'private-password',
          yearTerm: '2026-2027-1',
        )).notices,
        isEmpty,
      );
      final rows = await records();
      expect(calls, 2);
      expect(jsonEncode(rows), isNot(contains('private-password')));
      expect(jsonEncode(rows), isNot(contains('private-account')));
      final outcome = rows.singleWhere((row) => row['name'] == 'notice.query');
      expect(outcome['outcome'], 'succeeded');
      expect(fields(outcome)['count'], 0);
      expect(
        rows.where((row) => row['name'] == 'request.started'),
        hasLength(2),
      );
      expect(rows.map((row) => row['operationId']).toSet(), {
        outcome['operationId'],
      });
    },
  );

  test(
    'calendar 304 requires explicit cache validation for success evidence',
    () async {
      final dio = Dio()
        ..httpClientAdapter = _ResponseAdapter(
          (_) => ResponseBody.fromString('', 304),
        );
      final api = CalendarApi(
        dio: dio,
        baseUrl: 'https://custom.example.test:8443',
      );
      final response = await api.fetch(yearTerm: '2026-2027-1');
      final pending = await records();
      expect(
        pending.where((row) => row['name'] == 'request.validated'),
        isEmpty,
      );
      final transport = pending.singleWhere(
        (row) => row['name'] == 'request.transport',
      );
      expect(transport['outcome'], 'received');
      api.recordValidatedNotModified(response);
      final rows = await records();
      final success = rows.singleWhere(
        (row) => row['name'] == 'request.validated',
      );
      expect(success['kind'], 'request');
      expect(success['outcome'], 'succeeded');
      expect(success['operationId'], response.operationId);
      final fields = success['fields'] as Map;
      expect(fields['origin'], 'https://custom.example.test:8443');
      expect(fields['route'], '/api/calendar/term-overrides');
      expect(fields['status_code'], 304);
    },
  );

  test('calendar rejects a different term without success evidence', () async {
    final api = CalendarApi(
      dio: Dio()
        ..httpClientAdapter = _ResponseAdapter(
          (_) => {
            'success': true,
            'data': {
              'schema_version': 1,
              'year_term': '2025-2026-2',
              'revision': 'test-revision',
              'generated_at': '2026-11-05T00:00:00Z',
              'term_calendar_complete': true,
              'days': <Object?>[],
            },
          },
        ),
    );
    await expectLater(
      api.fetch(yearTerm: '2026-2027-1'),
      throwsFormatException,
    );
    final rows = await records();
    final validation = rows.singleWhere(
      (row) => row['name'] == 'request.validated',
    );
    expect(validation['outcome'], 'failed');
    final terminal = rows.singleWhere(
      (row) => row['kind'] == 'operation' && row['outcome'] == 'failed',
    );
    expect(terminal['causeEventId'], validation['eventId']);
  });

  test(
    'HTTP 200 login rejection records the business cause and stack',
    () async {
      ApiClient().dio.httpClientAdapter = _ResponseAdapter(
        (_) => {'code': 400, 'msg': '账号或密码错误'},
      );
      await expectLater(
        AuthApi().loginWithEncrypted(
          account: 'private-account',
          encryptedPassword: 'private-credential',
        ),
        throwsException,
      );

      final rows = await records();
      final root = rows.singleWhere((row) => row['kind'] == 'error');
      expect(root['name'], 'AuthApi.login');
      expect(root['reason'], contains('账号或密码错误'));
      expect(fields(root)['stackTrace'], isNotEmpty);
      expect(root['operationId'], isNotEmpty);
      expect(jsonEncode(rows), isNot(contains('private-credential')));
      expect(jsonEncode(rows), isNot(contains('private-account')));
    },
  );

  test('schedule decode failure keeps one root and its load outcome', () async {
    final api = ScheduleApi(courseApi: _MalformedCourseApi());
    await expectLater(
      api.loadFromNetwork(
        userId: 'private-account',
        encryptedPassword: 'private-credential',
      ),
      throwsA(isA<TypeError>()),
    );

    final rows = await records();
    final root = rows.singleWhere(
      (row) => row['name'] == 'ScheduleApi.response_decode',
    );
    final outcome = rows.singleWhere(
      (row) => row['kind'] == 'operation' && row['outcome'] == 'failed',
    );
    expect(fields(root)['stackTrace'], contains('ScheduleData.fromJson'));
    expect(outcome['name'], 'ScheduleApi.load_schedule');
    expect(outcome['causeEventId'], root['eventId']);
    expect(outcome['operationId'], root['operationId']);
    expect(outcome['reason'], isNull);
    expect(fields(outcome)['errorCategory'], isNull);
    expect(fields(outcome)['stackTrace'], isNull);
  });

  test(
    'malformed cache write records validation without storing raw data',
    () async {
      await expectLater(
        ScheduleCacheDatabase.instance.upsert(
          userId: 'private-account',
          yearTerm: '2026-2027-1',
          weekNum: '3',
          rawJson: jsonEncode({'eventList': 'private-course-payload'}),
        ),
        throwsFormatException,
      );

      final rows = await records();
      final root = rows.singleWhere(
        (row) => row['kind'] == 'operation' && row['outcome'] == 'failed',
      );
      expect(root['name'], 'ScheduleCache.cache_write');
      expect(fields(root)['errorType'], 'FormatException');
      expect(fields(root)['stackTrace'], contains('canonicalizeAndValidate'));
      expect(jsonEncode(rows), isNot(contains('private-course-payload')));
    },
  );

  test('mapped network timeout retains only the compact Dio summary', () async {
    ApiClient().dio.httpClientAdapter = _ResponseAdapter((options) {
      if (options.path.endsWith('listWeekEvents')) {
        return DioException(
          requestOptions: options,
          type: DioExceptionType.receiveTimeout,
          error: 'simulated receive timeout',
        );
      }
      return {'code': 200, 'msg': '登录成功！'};
    });
    await expectLater(
      CourseApi().fetchWeekEvents(
        userId: 'private-account',
        encryptedPassword: 'private-credential',
      ),
      throwsA(isA<CourseApiException>()),
    );

    final rows = await records();
    final failures = rows.where(
      (row) => row['name'] == 'request.transport' && row['outcome'] == 'failed',
    );
    expect(failures, isNotEmpty);
    for (final failure in failures) {
      expect(fields(failure)['errorType'], 'DioException');
      expect(fields(failure)['stackTrace'], contains('DioMixin.request'));
      expect(failure['reason'], contains('DioException(receiveTimeout)'));
    }
    final operation = rows.singleWhere(
      (row) => row['kind'] == 'operation' && row['outcome'] == 'failed',
    );
    expect(
      failures.map((row) => row['eventId']),
      contains(operation['causeEventId']),
    );
    expect(jsonEncode(rows), isNot(contains('private-credential')));
  });

  test(
    'disabled notice queries record the skip without opening a session',
    () async {
      final api = NoticeApi(
        accessEnabled: () async => false,
        sessionFactory: () =>
            throw StateError('disabled query opened a session'),
      );
      await expectLater(
        api.fetchTermScheduleNotices(
          username: 'private-account',
          encryptedPassword: 'private-credential',
          yearTerm: '2026-2027-1',
        ),
        throwsA(isA<NoticeApiForbiddenException>()),
      );
      final rows = await records();
      final outcome = rows.singleWhere(
        (row) => row['name'] == 'notice.fetch' && row['outcome'] != 'started',
      );
      expect(outcome['outcome'], 'skipped');
      expect(outcome['reason'], 'query_disabled');
      expect(rows.where((row) => row['kind'] == 'request'), isEmpty);
    },
  );

  test('unmarked HTTP 403 still records the network failure', () async {
    ApiClient().dio.httpClientAdapter = _ResponseAdapter(
      (_) => ResponseBody.fromString('forbidden', 403),
    );
    await expectLater(
      ApiClient().dio.get('https://school.example.test/private'),
      throwsA(isA<DioException>()),
    );
    final rows = await records();
    final root = rows.singleWhere((row) => row['name'] == 'request.transport');
    final started = rows.singleWhere((row) => row['name'] == 'request.started');
    expect(root['outcome'], 'failed');
    expect(fields(root)['status_code'], 403);
    expect(root['requestId'], started['requestId']);
  });

  test(
    'password recovery requests keep the route and redact the ticket',
    () async {
      ApiClient().dio.httpClientAdapter = _ResponseAdapter(
        (_) => {'code': 200},
      );
      const route = '/ump/common/login/forgetPassword/checkAuthCode';
      await ApiClient().dio.post(
        'https://school.example.test$route/test-reset-ticket',
        queryParameters: {'authCode': '12345678'},
      );
      final rows = await records();
      final text = jsonEncode(rows);
      expect(rows, isNotEmpty);
      expect(text, contains(route));
      expect(text, isNot(contains('test-reset-ticket')));
      expect(text, isNot(contains('12345678')));
    },
  );
}
