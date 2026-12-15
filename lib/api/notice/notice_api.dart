import 'package:cqut_helper/model/schedule_notice.dart';
import 'package:cqut_helper/manager/schedule_settings_manager.dart';
import 'package:cqut_helper/utils/app_logger.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

class NoticeApiForbiddenException implements Exception {
  final String message;

  NoticeApiForbiddenException(this.message);

  @override
  String toString() => message;
}

class NoticeApiResponseException implements Exception {
  final String message;

  NoticeApiResponseException(this.message);

  @override
  String toString() => message;
}

class NoticeApiAvailabilityResult {
  final bool success;
  final int elapsedMs;
  final String message;
  final int? noticeCount;

  const NoticeApiAvailabilityResult({
    required this.success,
    required this.elapsedMs,
    required this.message,
    this.noticeCount,
  });
}

class NoticeApi {
  static const String _path = '/api/jwxt/term-schedule-notices';
  static const String _tag = 'NoticeApi';
  static const int _maxRetryPerDomain = 2;

  final Dio Function(String baseUrl) _dioFactory;
  final Future<bool> Function()? _accessEnabled;

  NoticeApi({
    @visibleForTesting Dio Function(String baseUrl)? dioFactory,
    @visibleForTesting this._accessEnabled,
  }) : _dioFactory = dioFactory ?? _buildDio;

  Future<bool> _canQuery({String? baseUrl}) async {
    final accessEnabled = _accessEnabled;
    if (accessEnabled != null) return accessEnabled();
    final settings = await ScheduleSettingsManager.loadQueryServiceSettings();
    return settings.canQueryNotices &&
        (baseUrl == null || baseUrl == settings.baseUrl);
  }

  @visibleForTesting
  static List<String> serviceCandidates(String selectedBaseUrl) {
    return <String>[
      ScheduleSettingsManager.normalizeNoticeApiBaseUrl(selectedBaseUrl),
    ];
  }

  static Dio _buildDio(String baseUrl) {
    final dio = Dio(
      BaseOptions(
        baseUrl: baseUrl,
        connectTimeout: const Duration(seconds: 10),
        receiveTimeout: const Duration(seconds: 100),
        sendTimeout: const Duration(seconds: 15),
        headers: {'Content-Type': 'application/json'},
      ),
    );
    AppLogger.I.attachToDio(dio, tag: _tag);
    return dio;
  }

  @visibleForTesting
  static Dio buildDioForTesting(String baseUrl) => _buildDio(baseUrl);

  static String? _backendErrorMessage(Object? data) {
    if (data is! Map) return null;
    final error = data['error'];
    if (error is! Map) return null;
    final message = (error['message'] ?? '').toString().trim();
    return message.isEmpty ? null : message;
  }

  static String _dioErrorMessage(DioException error) {
    final statusCode = error.response?.statusCode;
    final backendMessage = _backendErrorMessage(error.response?.data);
    if (backendMessage != null) {
      return statusCode == null
          ? backendMessage
          : '$backendMessage（HTTP $statusCode）';
    }
    return statusCode == null ? '服务不可用，请检查网络或服务地址' : '服务调用失败（HTTP $statusCode）';
  }

  Future<NoticeApiAvailabilityResult> testAvailability({
    required String baseUrl,
    required String username,
    required String encryptedPassword,
    required String yearTerm,
    String env = 'prod',
    bool headless = true,
  }) async {
    final stopwatch = Stopwatch()..start();
    final normalizedBaseUrl = ScheduleSettingsManager.normalizeNoticeApiBaseUrl(
      baseUrl,
    );
    if (!ScheduleSettingsManager.isValidNoticeApiBaseUrl(baseUrl) ||
        !await _canQuery(baseUrl: normalizedBaseUrl)) {
      stopwatch.stop();
      return NoticeApiAvailabilityResult(
        success: false,
        elapsedMs: stopwatch.elapsedMilliseconds,
        message: '请先开启调课通知增强并保存服务地址',
      );
    }
    if (username.trim().isEmpty || encryptedPassword.trim().isEmpty) {
      stopwatch.stop();
      return NoticeApiAvailabilityResult(
        success: false,
        elapsedMs: stopwatch.elapsedMilliseconds,
        message: '登录凭据缺失，请重新登录后再检查',
      );
    }
    if (!RegExp(r'^\d{4}-\d{4}-[12]$').hasMatch(yearTerm.trim())) {
      stopwatch.stop();
      return NoticeApiAvailabilityResult(
        success: false,
        elapsedMs: stopwatch.elapsedMilliseconds,
        message: '当前学期信息缺失，请先打开课表后再检查',
      );
    }
    try {
      final pollData = await _runWithRequestDiagnostics(
        () => _fetchFromBaseUrl(
          baseUrl: normalizedBaseUrl,
          username: username,
          encryptedPassword: encryptedPassword,
          yearTerm: yearTerm,
          env: env,
          headless: headless,
          attempt: 1,
          maxAttempts: 1,
        ),
      );
      stopwatch.stop();
      return NoticeApiAvailabilityResult(
        success: true,
        elapsedMs: stopwatch.elapsedMilliseconds,
        message: '服务可用，已获取当前学期调课信息（${pollData.notices.length} 条）',
        noticeCount: pollData.notices.length,
      );
    } on DioException catch (e, st) {
      stopwatch.stop();
      if (e.response?.statusCode == 403 || e.type == DioExceptionType.cancel) {
        AppLogger.I.info(
          _tag,
          'availability check skipped',
          fields: {
            'stage': 'availability_check',
            'outcome': e.type == DioExceptionType.cancel
                ? 'cancelled'
                : 'api_closed',
            'baseUrl': normalizedBaseUrl,
          },
        );
      } else {
        AppLogger.I.warn(
          _tag,
          'availability test failed',
          error: e,
          stackTrace: st,
          fields: {'baseUrl': normalizedBaseUrl},
        );
      }
      return NoticeApiAvailabilityResult(
        success: false,
        elapsedMs: stopwatch.elapsedMilliseconds,
        message: _dioErrorMessage(e),
      );
    } catch (e, st) {
      stopwatch.stop();
      AppLogger.I.warn(
        _tag,
        'availability test unexpected error',
        error: e,
        stackTrace: st,
        fields: {'baseUrl': normalizedBaseUrl},
      );
      return NoticeApiAvailabilityResult(
        success: false,
        elapsedMs: stopwatch.elapsedMilliseconds,
        message: e is StateError
            ? e.message.toString()
            : e is NoticeApiResponseException
            ? e.message
            : '服务调用失败，未能获取调课信息',
      );
    }
  }

  Future<ScheduleNoticePollData> _fetchFromBaseUrl({
    required String baseUrl,
    required String username,
    required String encryptedPassword,
    required String yearTerm,
    required String env,
    required bool headless,
    int? attempt,
    int? maxAttempts,
  }) async {
    if (!await _canQuery(baseUrl: baseUrl)) {
      throw NoticeApiForbiddenException('调课通知增强未开启，禁止访问调课服务');
    }
    final normalizedYearTerm = yearTerm.trim();
    if (!RegExp(r'^\d{4}-\d{4}-[12]$').hasMatch(normalizedYearTerm)) {
      throw ArgumentError.value(yearTerm, 'yearTerm', '学期格式应为YYYY-YYYY-1/2');
    }
    final dio = _dioFactory(baseUrl);
    AppLogger.I.attachToDio(dio, tag: _tag);
    final diagnostics = AppLogger.I.dioInterceptor(tag: _tag);
    final response = await dio.post(
      _path,
      options: Options(
        extra: {
          DioLogInterceptor.forwardRequestId: true,
          'diagnostic_expected_statuses': [403],
          'diagnostic_service': _tag,
          'diagnostic_validate_response': true,
          'diagnostic_attempt': ?attempt,
          'diagnostic_max_attempts': ?maxAttempts,
        },
      ),
      data: {
        'username': username,
        'encrypted_password': encryptedPassword,
        'year_term': normalizedYearTerm,
        'env': env,
        'headless': headless,
      },
    );
    try {
      final data = response.data;
      if (data is! Map<String, dynamic>) {
        throw NoticeApiResponseException('调课通知响应格式错误');
      }
      if (data['success'] != true) {
        throw NoticeApiResponseException(
          _backendErrorMessage(data) ?? '调课通知响应失败',
        );
      }
      final payload = data['data'];
      if (payload is! Map<String, dynamic>) {
        throw NoticeApiResponseException('调课通知数据缺失');
      }
      final envName = (payload['env'] ?? env).toString().trim();
      final responseYearTerm = (payload['year_term'] ?? '').toString().trim();
      if (responseYearTerm.isNotEmpty &&
          responseYearTerm != normalizedYearTerm) {
        throw StateError(
          '调课通知学期不一致: request=$normalizedYearTerm, response=$responseYearTerm',
        );
      }
      final generatedAt = (payload['generated_at'] ?? '').toString().trim();
      if (payload['term_schedule_notices_complete'] != true) {
        throw NoticeApiResponseException('调课通知数据完整性未确认');
      }
      final rawNotices = payload['term_schedule_notices'];
      if (rawNotices is! List) {
        throw NoticeApiResponseException('调课通知列表缺失或格式错误');
      }
      final notices = <ScheduleNotice>[];
      for (final item in rawNotices) {
        if (item is Map<String, dynamic>) {
          notices.add(ScheduleNotice.fromJson(item));
        } else if (item is Map) {
          notices.add(ScheduleNotice.fromJson(item.cast<String, dynamic>()));
        } else {
          throw NoticeApiResponseException('调课通知条目格式错误');
        }
      }
      final result = ScheduleNoticePollData(
        env: envName,
        yearTerm: responseYearTerm.isEmpty
            ? normalizedYearTerm
            : responseYearTerm,
        generatedAt: generatedAt,
        notices: notices,
      );
      diagnostics.logValidatedResponse(response);
      return result;
    } catch (error, stackTrace) {
      diagnostics.logValidationFailure(response, error, stackTrace);
      rethrow;
    }
  }

  Future<ScheduleNoticePollData> fetchTermScheduleNotices({
    required String username,
    required String encryptedPassword,
    required String yearTerm,
    String env = 'prod',
    bool headless = true,
  }) async {
    if (!await _canQuery()) {
      throw NoticeApiForbiddenException('调课通知增强未开启，禁止访问调课服务');
    }
    final normalizedYearTerm = yearTerm.trim();
    if (!RegExp(r'^\d{4}-\d{4}-[12]$').hasMatch(normalizedYearTerm)) {
      throw ArgumentError.value(yearTerm, 'yearTerm', '学期格式应为YYYY-YYYY-1/2');
    }
    final customBaseUrl = await ScheduleSettingsManager.loadNoticeApiBaseUrl();
    // Never send credentials to a different service than the one selected by
    // the user. In particular, a self-hosted endpoint must not silently fall
    // back to the official service when it is unavailable.
    final candidates = serviceCandidates(customBaseUrl);
    return _runWithRequestDiagnostics(() async {
      Object? lastError;
      StackTrace? lastStackTrace;
      for (var i = 0; i < candidates.length; i++) {
        final baseUrl = candidates[i];
        for (var attempt = 1; attempt <= _maxRetryPerDomain; attempt++) {
          try {
            return await _fetchFromBaseUrl(
              baseUrl: baseUrl,
              username: username,
              encryptedPassword: encryptedPassword,
              yearTerm: normalizedYearTerm,
              env: env,
              headless: headless,
              attempt: attempt,
              maxAttempts: _maxRetryPerDomain,
            );
          } on DioException catch (e, st) {
            final code = e.response?.statusCode;
            final willRetry =
                e.response == null &&
                e.type == DioExceptionType.connectionTimeout &&
                attempt < _maxRetryPerDomain;
            _logRetryDecision(
              e,
              baseUrl: baseUrl,
              attempt: attempt,
              willRetry: willRetry,
              reason: code == 403
                  ? 'api_closed'
                  : code == 429
                  ? 'rate_limited'
                  : willRetry
                  ? 'retry_allowed'
                  : e.type == DioExceptionType.connectionTimeout
                  ? 'attempts_exhausted'
                  : 'request_may_have_been_sent',
            );
            if (code == 403) {
              throw NoticeApiForbiddenException('调课通知接口夜间关闭(403)');
            }
            if (code == 429) {
              final mapped = Exception('调课服务请求过于频繁，请稍后再试');
              AppLogger.I.linkFailure(mapped, e);
              throw mapped;
            }
            if (!willRetry) rethrow;
            lastError = e;
            lastStackTrace = st;
          } catch (e, st) {
            lastError = e;
            lastStackTrace = st;
            const willRetry = false;
            _logRetryDecision(
              e,
              baseUrl: baseUrl,
              attempt: attempt,
              willRetry: willRetry,
              reason: 'non_connection_failure',
            );
            // Validation failures already have the request's causal root.
            AppLogger.I.warn(
              _tag,
              'notice request unexpected error',
              error: e,
              stackTrace: st,
              fields: {
                'baseUrl': baseUrl,
                'attempt': attempt,
                'retryLimit': _maxRetryPerDomain,
              },
            );
            rethrow;
          }
        }
      }
      if (lastError != null) {
        Error.throwWithStackTrace(
          lastError,
          lastStackTrace ?? StackTrace.current,
        );
      }
      throw Exception('调课通知请求失败');
    });
  }

  static Future<T> _runWithRequestDiagnostics<T>(Future<T> Function() action) =>
      AppLogger.I.runWithTraceIdAsync<T>(
        AppLogger.I.currentTraceId ?? AppLogger.I.newTraceId(),
        () => AppLogger.I.runWithRetryGroup<T>(action),
        inferred: AppLogger.I.currentTraceInferred,
      );

  static void _logRetryDecision(
    Object error, {
    required String baseUrl,
    required int attempt,
    required bool willRetry,
    required String reason,
  }) {
    AppLogger.I.info(
      _tag,
      '请求重试决策',
      error: error,
      fields: {
        'diagnostic_kind': 'retry_decision',
        'action': 'retry_decision',
        'retry_group_id': ?AppLogger.I.currentRetryGroupId,
        'baseUrl': baseUrl,
        'attempt': attempt,
        'max_attempts': _maxRetryPerDomain,
        'will_retry': willRetry,
        'retry_reason': reason,
        'backoff_ms': 0,
        'actual_backoff_ms': 0,
        'retry_policy': 'immediate',
        'retry_filter': 'connection_establishment_only',
      },
    );
  }
}
