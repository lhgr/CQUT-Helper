import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:cqut_helper/utils/app_logger.dart';
import 'package:cqut_helper/utils/diagnostic_operation.dart';
import 'package:cqut_helper/utils/diagnostic_error.dart';

import '../core/api_client.dart';
import '../auth/auth_api.dart';

enum CourseApiErrorKind {
  authentication,
  timeout,
  network,
  server,
  invalidResponse,
}

class CourseApiException implements Exception {
  final CourseApiErrorKind kind;
  final String message;
  final int? statusCode;
  final Map<String, Object?> diagnostics;

  const CourseApiException(
    this.kind,
    this.message, {
    this.statusCode,
    this.diagnostics = const <String, Object?>{},
  });

  @override
  String toString() => message;
}

class CourseApi {
  final ApiClient _client = ApiClient();
  final AuthApi _authApi = AuthApi();
  final _diagnostics = AppLogger.I.dioInterceptor(tag: 'CourseApi');

  static const String _timeTableApi =
      'https://timetable-cfc.cqut.edu.cn/api/courseSchedule/listWeekEvents';

  static const String _addCustomEventApi =
      'https://timetable-cfc.cqut.edu.cn/api/courseSchedule/addCustomEvent';

  static const String _editCustomEventApi =
      'https://timetable-cfc.cqut.edu.cn/api/courseSchedule/editCustomEvent';

  static const String _deleteCustomEventApi =
      'https://timetable-cfc.cqut.edu.cn/api/courseSchedule/deleteCustomEvent';

  static const String _campusTimeInfoApi =
      'https://timetable-cfc.cqut.edu.cn/api/courseSchedule/getCampusTimeInfo';

  Future<List<dynamic>> fetchCampusTimeInfo(
    String campusName, {
    required String userId,
    required String encryptedPassword,
  }) async {
    return runDiagnosticOperation(
      'CourseApi',
      'campus_time_info',
      () => _fetchCampusTimeInfo(
        campusName,
        userId: userId,
        encryptedPassword: encryptedPassword,
      ),
    );
  }

  Future<List<dynamic>> _fetchCampusTimeInfo(
    String campusName, {
    required String userId,
    required String encryptedPassword,
  }) async {
    try {
      await _authApi.ensureTimetableLogin(
        account: userId,
        encryptedPassword: encryptedPassword,
      );
    } on DioException catch (error) {
      throw _mapDioException(error);
    }
    final body = <String, dynamic>{'campusName': campusName};
    final resp = await _client.dio.post(
      _campusTimeInfoApi,
      data: body,
      options: Options(extra: {'diagnostic_validate_response': true}),
    );
    final items = parseCampusTimeInfoResponse(resp.data);
    if (items != null) {
      _diagnostics.logValidatedResponse(resp);
      return items;
    }
    final error = CourseApiException(
      CourseApiErrorKind.invalidResponse,
      '校区节次信息返回格式异常，请稍后重试',
      statusCode: resp.statusCode,
      diagnostics: campusTimeInfoResponseDiagnostics(
        raw: resp.data,
        statusCode: resp.statusCode,
        contentType: resp.headers.value(Headers.contentTypeHeader),
      ),
    );
    _diagnostics.logValidationFailure(resp, error, StackTrace.current);
    throw error;
  }

  static Map<String, Object?> campusTimeInfoResponseDiagnostics({
    required dynamic raw,
    int? statusCode,
    String? contentType,
  }) {
    final diagnostics = <String, Object?>{
      'response_status': ?statusCode,
      if (contentType != null && contentType.trim().isNotEmpty)
        'response_content_type': contentType.trim(),
      'response_shape': _responseShape(raw),
      'response_size': _responseSize(raw),
    };
    if (raw is Map) {
      diagnostics['response_keys'] = raw.keys
          .take(12)
          .map((key) => _safeDiagnosticKey(key.toString()))
          .where((key) => key.isNotEmpty)
          .join(',');
      for (final key in const ['code', 'status', 'success']) {
        final value = raw[key];
        if (value is num || value is bool) {
          diagnostics['response_$key'] = value;
        } else if (value is String && value.length <= 32) {
          diagnostics['response_$key'] = _safeDiagnosticKey(value);
        }
      }
    }
    return diagnostics;
  }

  static String _responseShape(dynamic raw) {
    if (raw == null) return 'null';
    if (raw is List) return 'list';
    if (raw is Map) return 'map';
    if (raw is String) {
      final text = raw.trimLeft();
      if (text.startsWith('<')) return 'html_string';
      if (text.startsWith('{') || text.startsWith('[')) return 'json_string';
      return 'text_string';
    }
    return raw.runtimeType.toString();
  }

  static int _responseSize(dynamic raw) {
    if (raw == null) return 0;
    if (raw is String) return raw.length;
    if (raw is List) return raw.length;
    if (raw is Map) return raw.length;
    return raw.toString().length;
  }

  static String _safeDiagnosticKey(String value) {
    final safe = value.replaceAll(RegExp(r'[^a-zA-Z0-9_.-]'), '_');
    return safe.substring(0, safe.length > 64 ? 64 : safe.length);
  }

  /// Accepts both the historical top-level list and common API envelope
  /// shapes such as `{data: [...]}` and `{result: {list: [...]}}`.
  static List<dynamic>? parseCampusTimeInfoResponse(dynamic raw) {
    dynamic decoded = raw;
    for (var depth = 0; depth < 4; depth++) {
      if (decoded is List) return List<dynamic>.from(decoded);
      if (decoded is String) {
        final text = decoded.trim();
        if (text.isEmpty) return null;
        try {
          decoded = json.decode(text);
          continue;
        } catch (_) {
          return null;
        }
      }
      if (decoded is Map) {
        dynamic next;
        for (final key in const [
          'data',
          'result',
          'rows',
          'list',
          'items',
          'records',
        ]) {
          if (decoded.containsKey(key)) {
            next = decoded[key];
            break;
          }
        }
        if (next == null || identical(next, decoded)) return null;
        decoded = next;
        continue;
      }
      return null;
    }
    return decoded is List ? List<dynamic>.from(decoded) : null;
  }

  Future<Map<String, dynamic>> fetchWeekEvents({
    required String userId,
    String? weekNum,
    String? yearTerm,
    String? password,
    String? encryptedPassword,
  }) => runDiagnosticOperation(
    'CourseApi',
    'fetch_week',
    () => _fetchWeekEvents(
      userId: userId,
      weekNum: weekNum,
      yearTerm: yearTerm,
      password: password,
      encryptedPassword: encryptedPassword,
    ),
    fields: {'week': weekNum, 'term': yearTerm},
  );

  Future<Map<String, dynamic>> _fetchWeekEvents({
    required String userId,
    String? weekNum,
    String? yearTerm,
    String? password,
    String? encryptedPassword,
  }) async {
    try {
      await _authApi.ensureTimetableLogin(
        account: userId,
        password: password,
        encryptedPassword: encryptedPassword,
      );
    } on DioException catch (error) {
      throw _mapDioException(error);
    }

    final body = <String, dynamic>{'userID': userId};
    if (weekNum != null) body['weekNum'] = weekNum;
    if (yearTerm != null) body['yearTerm'] = yearTerm;

    return await _fetchWeekEventsOnce(
      body: body,
      userId: userId,
      password: password,
      encryptedPassword: encryptedPassword,
      allowReloginRetry: true,
    );
  }

  Future<void> addCustomEvent({
    required String userId,
    required String encryptedPassword,
    required String yearTerm,
    required List<int> weekList,
    required int weekDay,
    required int sessionStart,
    required int sessionCount,
    required String eventName,
    required String address,
    required String memberName,
  }) {
    return _mutateCustomEvent(
      url: _addCustomEventApi,
      userId: userId,
      encryptedPassword: encryptedPassword,
      body: <String, dynamic>{
        'yearTerm': yearTerm,
        'weekList': weekList.map((week) => week.toString()).toList(),
        'weekDay': weekDay.toString(),
        'sessionStart': sessionStart.toString(),
        'sessionLast': sessionCount.toString(),
        'eventName': eventName,
        'address': address,
        'memberName': memberName,
      },
    );
  }

  Future<void> editCustomEvent({
    required String userId,
    required String encryptedPassword,
    required String eventId,
    required List<int> weekList,
    required int weekDay,
    required int sessionStart,
    required int sessionCount,
    required String eventName,
    required String address,
    required String memberName,
  }) {
    return _mutateCustomEvent(
      url: _editCustomEventApi,
      userId: userId,
      encryptedPassword: encryptedPassword,
      body: <String, dynamic>{
        'eventID': eventId,
        'weekList': weekList.map((week) => week.toString()).toList(),
        'weekDay': weekDay.toString(),
        'sessionStart': sessionStart.toString(),
        'sessionLast': sessionCount.toString(),
        'eventName': eventName,
        'address': address,
        'memberName': memberName,
      },
    );
  }

  Future<void> deleteCustomEvent({
    required String userId,
    required String encryptedPassword,
    required String eventId,
  }) {
    return _mutateCustomEvent(
      url: _deleteCustomEventApi,
      userId: userId,
      encryptedPassword: encryptedPassword,
      body: <String, dynamic>{'eventID': eventId},
    );
  }

  Future<void> _mutateCustomEvent({
    required String url,
    required String userId,
    required String encryptedPassword,
    required Map<String, dynamic> body,
  }) => runDiagnosticOperation(
    'CourseApi',
    'mutate_custom_event',
    () => _mutateCustomEventImpl(
      url: url,
      userId: userId,
      encryptedPassword: encryptedPassword,
      body: body,
    ),
  );

  Future<void> _mutateCustomEventImpl({
    required String url,
    required String userId,
    required String encryptedPassword,
    required Map<String, dynamic> body,
  }) async {
    try {
      await _authApi.ensureTimetableLogin(
        account: userId,
        encryptedPassword: encryptedPassword,
      );
    } on DioException catch (error) {
      throw _mapDioException(error);
    }

    await _mutateCustomEventOnce(
      url: url,
      body: body,
      userId: userId,
      encryptedPassword: encryptedPassword,
      allowReloginRetry: true,
    );
  }

  Future<void> _mutateCustomEventOnce({
    required String url,
    required Map<String, dynamic> body,
    required String userId,
    required String encryptedPassword,
    required bool allowReloginRetry,
  }) async {
    try {
      final response = await _client.dio.post(
        url,
        data: body,
        options: Options(
          extra: {
            'diagnostic_validate_response': true,
            'diagnostic_auth_attempt': allowReloginRetry ? 1 : 2,
            'diagnostic_auth_max_attempts': 2,
          },
        ),
      );
      final parsed = _parseDiagnosticResponse(response);
      if (_isCustomEventMutationSuccess(parsed)) {
        _diagnostics.logValidatedResponse(response);
        return;
      }
      final authError = _looksLikeMutationAuthError(parsed);
      final failure = CourseApiException(
        allowReloginRetry && authError
            ? CourseApiErrorKind.authentication
            : CourseApiErrorKind.invalidResponse,
        _customEventMutationErrorMessage(parsed),
      );
      _diagnostics.logValidationFailure(
        response,
        failure,
        StackTrace.current,
        reason: authError ? 'authentication_rejected' : 'invalid_result',
      );
      if (!allowReloginRetry || !authError) throw failure;
      await _retryAuthentication(
        failure,
        userId: userId,
        password: null,
        encryptedPassword: encryptedPassword,
        retry: () => _mutateCustomEventOnce(
          url: url,
          body: body,
          userId: userId,
          encryptedPassword: encryptedPassword,
          allowReloginRetry: false,
        ),
      );
    } on DioException catch (error) {
      if (allowReloginRetry &&
          _isAuthenticationStatus(error.response?.statusCode)) {
        return _retryAuthentication(
          error,
          userId: userId,
          password: null,
          encryptedPassword: encryptedPassword,
          retry: () => _mutateCustomEventOnce(
            url: url,
            body: body,
            userId: userId,
            encryptedPassword: encryptedPassword,
            allowReloginRetry: false,
          ),
        );
      }
      throw _mapDioException(error);
    }
  }

  bool _isCustomEventMutationSuccess(Map<String, dynamic> data) {
    final code = data['code'];
    return code == 0 || code?.toString() == '0';
  }

  bool _looksLikeMutationAuthError(Map<String, dynamic> data) {
    final message = <Object?>[data['message'], data['msg'], data['data']]
        .whereType<Object>()
        .map((value) => value.toString().toLowerCase())
        .join(' ');
    return message.contains('登录') ||
        message.contains('认证') ||
        message.contains('鉴权') ||
        message.contains('login') ||
        message.contains('unauthorized');
  }

  String _customEventMutationErrorMessage(Map<String, dynamic> data) {
    for (final key in const ['message', 'msg', 'data']) {
      final value = (data[key] ?? '').toString().trim();
      if (value.isNotEmpty) return value;
    }
    return '自定义课程操作失败，请稍后重试';
  }

  Future<Map<String, dynamic>> _fetchWeekEventsOnce({
    required Map<String, dynamic> body,
    required String userId,
    required String? password,
    required String? encryptedPassword,
    required bool allowReloginRetry,
  }) async {
    try {
      final resp = await _client.dio.post(
        _timeTableApi,
        data: body,
        options: Options(
          extra: {
            'diagnostic_validate_response': true,
            'diagnostic_auth_attempt': allowReloginRetry ? 1 : 2,
            'diagnostic_auth_max_attempts': 2,
          },
        ),
      );
      final parsed = _parseDiagnosticResponse(resp);
      if (!_looksLikeAuthError(parsed)) {
        _diagnostics.logValidatedResponse(resp);
        return parsed;
      }
      final failure = CourseApiException(
        CourseApiErrorKind.authentication,
        _authErrorMessage(parsed),
      );
      _diagnostics.logValidationFailure(
        resp,
        failure,
        StackTrace.current,
        reason: 'authentication_rejected',
      );
      if (!allowReloginRetry) throw failure;
      return await _retryAuthentication(
        failure,
        userId: userId,
        password: password,
        encryptedPassword: encryptedPassword,
        retry: () => _fetchWeekEventsOnce(
          body: body,
          userId: userId,
          password: password,
          encryptedPassword: encryptedPassword,
          allowReloginRetry: false,
        ),
      );
    } on DioException catch (error) {
      if (allowReloginRetry &&
          _isAuthenticationStatus(error.response?.statusCode)) {
        return _retryAuthentication(
          error,
          userId: userId,
          password: password,
          encryptedPassword: encryptedPassword,
          retry: () => _fetchWeekEventsOnce(
            body: body,
            userId: userId,
            password: password,
            encryptedPassword: encryptedPassword,
            allowReloginRetry: false,
          ),
        );
      }
      throw _mapDioException(error);
    }
  }

  Future<void> _forceRelogin({
    required String userId,
    required String? password,
    required String? encryptedPassword,
  }) async {
    try {
      await _authApi.ensureTimetableLogin(
        account: userId,
        password: password,
        encryptedPassword: encryptedPassword,
        force: true,
      );
    } on DioException catch (error) {
      throw _mapDioException(error);
    }
  }

  Future<T> _retryAuthentication<T>(
    Object cause, {
    required String userId,
    required String? password,
    required String? encryptedPassword,
    required Future<T> Function() retry,
  }) async {
    final logger = AppLogger.I;
    logger.step(
      'course.authenticationRetry',
      outcome: 'started',
      reason: 'authentication_rejected',
    );
    await _forceRelogin(
      userId: userId,
      password: password,
      encryptedPassword: encryptedPassword,
    );
    final result = await retry();
    logger.recoverStep(cause, attempt: 2);
    logger.step('course.authenticationRetry', outcome: 'succeeded');
    return result;
  }

  Map<String, dynamic> _parseDiagnosticResponse(Response<dynamic> response) {
    try {
      return _parseCourseResponse(response.data);
    } catch (error, stackTrace) {
      _diagnostics.logValidationFailure(response, error, stackTrace);
      rethrow;
    }
  }

  Map<String, dynamic> _parseCourseResponse(dynamic data) {
    if (data is Map<String, dynamic>) {
      return data;
    }
    if (data is String) {
      try {
        final decoded = json.decode(data);
        if (decoded is Map<String, dynamic>) return decoded;
      } catch (_) {}
    }
    throw CourseApiException(
      CourseApiErrorKind.invalidResponse,
      '课表接口返回格式异常，请稍后重试',
    );
  }

  bool _looksLikeAuthError(Map<String, dynamic> data) {
    final hasScheduleFields =
        data.containsKey('yearTerm') || data.containsKey('weekDayList');
    if (hasScheduleFields) return false;
    if (data.containsKey('code') || data.containsKey('msg')) return true;
    return false;
  }

  String _authErrorMessage(Map<String, dynamic> data) {
    final msg = (data['msg'] ?? '').toString().trim();
    if (msg.isNotEmpty) return msg;
    return '课表鉴权失败，请重新登录';
  }

  bool _isAuthenticationStatus(int? statusCode) =>
      statusCode == 401 || statusCode == 403;

  CourseApiException _mapDioException(DioException error) {
    if (error.type == DioExceptionType.cancel) throw error;
    final mapped = _createMappedDioException(error);
    AppLogger.I.linkFailure(mapped, error);
    return mapped;
  }

  CourseApiException _createMappedDioException(DioException error) {
    final statusCode = error.response?.statusCode;
    final diagnostics = <String, Object?>{
      ...diagnosticErrorDetails(error),
      if (classifyDiagnosticError(error) != null)
        'error_category': classifyDiagnosticError(error),
    };
    if (_isAuthenticationStatus(statusCode)) {
      return CourseApiException(
        CourseApiErrorKind.authentication,
        '登录凭证已失效，请重新登录',
        statusCode: statusCode,
        diagnostics: diagnostics,
      );
    }
    if (error.type == DioExceptionType.connectionTimeout ||
        error.type == DioExceptionType.sendTimeout ||
        error.type == DioExceptionType.receiveTimeout) {
      return CourseApiException(
        CourseApiErrorKind.timeout,
        '课表服务响应超时，请稍后重试',
        diagnostics: diagnostics,
      );
    }
    if (error.type == DioExceptionType.connectionError) {
      return CourseApiException(
        CourseApiErrorKind.network,
        '网络连接失败，请检查网络后重试',
        diagnostics: diagnostics,
      );
    }
    if (statusCode != null && statusCode >= 500) {
      return CourseApiException(
        CourseApiErrorKind.server,
        '课表服务暂时不可用，请稍后重试',
        statusCode: statusCode,
        diagnostics: diagnostics,
      );
    }
    return CourseApiException(
      CourseApiErrorKind.network,
      '课表获取失败，请稍后重试',
      statusCode: statusCode,
      diagnostics: diagnostics,
    );
  }
}
