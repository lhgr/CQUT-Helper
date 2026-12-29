import 'dart:convert';

import 'package:cqut_helper/api/jwxt/jwxt_session.dart';
import 'package:cqut_helper/manager/schedule_settings_manager.dart';
import 'package:cqut_helper/model/schedule_notice.dart';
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
  static const String _tag = 'NoticeApi';
  static const int _pageSize = 15;
  static const String _queryUrl =
      'https://jwxt.cqut.edu.cn/jwglxt/xtgl/index_cxDbsy.html?doType=query';

  final Future<bool> Function()? _accessEnabled;
  final JwxtSession Function() _sessionFactory;

  NoticeApi({
    @visibleForTesting this._accessEnabled,
    @visibleForTesting JwxtSession Function()? sessionFactory,
  }) : _sessionFactory = sessionFactory ?? JwxtSession.new;

  Future<bool> _canQuery() async {
    final accessEnabled = _accessEnabled;
    if (accessEnabled != null) return accessEnabled();
    return ScheduleSettingsManager.isNoticeEnhancementEnabled();
  }

  static DateTime _termStart(String yearTerm) {
    final match = RegExp(r'^(\d{4})-(\d{4})-([12])$').firstMatch(yearTerm);
    if (match == null) {
      throw ArgumentError.value(yearTerm, 'yearTerm', '学期格式应为YYYY-YYYY-1/2');
    }
    final startYear = int.parse(match[1]!);
    final endYear = int.parse(match[2]!);
    if (endYear != startYear + 1) {
      throw ArgumentError.value(yearTerm, 'yearTerm', '结束学年应等于开始学年+1');
    }
    return match[3] == '1'
        ? DateTime(startYear, 9, 1)
        : DateTime(endYear, 2, 1);
  }

  static DateTime _termEnd(String yearTerm) {
    final start = _termStart(yearTerm);
    final isAutumn = yearTerm.endsWith('-1');
    return isAutumn
        ? DateTime(start.year + 1, 2, 1).subtract(const Duration(seconds: 1))
        : DateTime(start.year, 9, 1).subtract(const Duration(seconds: 1));
  }

  static Map<String, dynamic> _pagePayload({
    required int status,
    required int time,
    required int page,
  }) => {
    'flag': '1',
    'sfyy': '$status',
    '_search': 'false',
    'nd': '${DateTime.now().millisecondsSinceEpoch}',
    'queryModel.showCount': '$_pageSize',
    'queryModel.currentPage': '$page',
    'queryModel.sortName': 'cjsj ',
    'queryModel.sortOrder': 'desc',
    'time': '$time',
  };

  Future<List<Map<String, dynamic>>> _fetchAll(
    JwxtSession session, {
    required int status,
    required int time,
  }) async {
    final items = <Map<String, dynamic>>[];
    int? expectedTotal;
    var page = 1;
    while (expectedTotal == null || items.length < expectedTotal) {
      final response = await session.dio.post<dynamic>(
        _queryUrl,
        data: _pagePayload(status: status, time: time, page: page),
        options: Options(
          contentType: Headers.formUrlEncodedContentType,
          headers: {
            'X-Requested-With': 'XMLHttpRequest',
            'Referer': JwxtSession.dbsyPage,
            'Origin': 'https://jwxt.cqut.edu.cn',
          },
        ),
      );
      if (response.statusCode != 200) {
        throw DioException.badResponse(
          statusCode: response.statusCode ?? 0,
          requestOptions: response.requestOptions,
          response: response,
        );
      }
      final dynamic data;
      try {
        data = response.data is String
            ? jsonDecode(response.data as String)
            : response.data;
      } on FormatException {
        throw NoticeApiResponseException('教务通知响应不是有效 JSON');
      }
      if (data is! Map || data['items'] is! List) {
        throw NoticeApiResponseException('拉取待阅/已阅数据失败：items缺失或格式错误');
      }
      final rawItems = data['items'] as List;
      if (rawItems.any((item) => item is! Map)) {
        throw NoticeApiResponseException('拉取待阅/已阅数据失败：条目格式错误');
      }
      final rawTotal = data['totalResult'];
      if (rawTotal is bool ||
          !(rawTotal is int ||
              rawTotal is String && RegExp(r'^\d+$').hasMatch(rawTotal))) {
        throw NoticeApiResponseException('拉取待阅/已阅数据失败：总条数缺失或格式错误');
      }
      final total = int.parse(rawTotal.toString());
      if (total < 0 || expectedTotal != null && total != expectedTotal) {
        throw NoticeApiResponseException('拉取待阅/已阅数据失败：总条数不一致');
      }
      expectedTotal = total;
      if (items.length + rawItems.length > total) {
        throw NoticeApiResponseException('拉取待阅/已阅数据失败：条目数超过总条数');
      }
      if (items.length + rawItems.length < total &&
          rawItems.length < _pageSize) {
        throw NoticeApiResponseException('拉取待阅/已阅数据失败：分页数据不完整');
      }
      items.addAll(
        rawItems.cast<Map>().map((item) => item.cast<String, dynamic>()),
      );
      page++;
    }
    return items;
  }

  static Map<String, String?> _parseNoticeFields(String text) {
    final normalized = text.replaceAll(RegExp(r'\s+'), '');
    final match = RegExp(r'调课提醒:(.+?)老师于(.+?)上的(.+?)课程调课到由(.+?)老师在(.+?)上课')
        .firstMatch(normalized);
    if (match == null) {
      return {
        'course_name': null,
        'teacher': null,
        'original_time': null,
        'original_classroom': null,
        'adjusted_time': null,
        'adjusted_classroom': null,
      };
    }
    final oldPart = match[2]!;
    final newPart = match[5]!;
    final oldTime = RegExp(r'第.+?节在(.+)').firstMatch(oldPart);
    final oldSlot = RegExp(r'(第.+?节)在.+').firstMatch(oldPart);
    final newSlot = RegExp(r'(第.+?节)(?:在)?.+').firstMatch(newPart);
    final newRoom = RegExp(r'第.+?节(?:在)?(.+)').firstMatch(newPart);
    return {
      'course_name': match[3],
      'teacher': match[1],
      'original_time': oldSlot?.group(1) ?? oldPart,
      'original_classroom': oldTime?.group(1),
      'adjusted_time': newSlot?.group(1) ?? newPart,
      'adjusted_classroom': newRoom?.group(1),
    };
  }

  Future<List<ScheduleNotice>> _buildNotices(
    JwxtSession session,
    String yearTerm,
  ) async {
    final merged = <Map<String, dynamic>>[
      ...await _fetchAll(session, status: 1, time: 0),
      ...await _fetchAll(session, status: 2, time: 1),
    ];
    final start = _termStart(yearTerm);
    final end = _termEnd(yearTerm);
    final notices = <ScheduleNotice>[];
    for (final item in merged) {
      final title = (item['xxbt'] ?? '').toString();
      final content = (item['xxnr'] ?? '').toString();
      if (!title.contains('调课') && !content.contains('调课')) continue;
      final publishedAt = (item['cjsj'] ?? '').toString();
      final parsedDate = DateTime.tryParse(publishedAt.replaceFirst(' ', 'T'));
      if (parsedDate == null ||
          !RegExp(r'^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}$')
              .hasMatch(publishedAt)) {
        throw NoticeApiResponseException('调课通知发布时间缺失或无效，无法确认查询完整性');
      }
      if (parsedDate.isBefore(start) || parsedDate.isAfter(end)) continue;
      final fields = _parseNoticeFields(content.isEmpty ? title : content);
      notices.add(
        ScheduleNotice.fromJson({
          'notice_id': item['id'],
          'status': item['clzt'].toString() == '2' ? '已阅' : '待阅',
          'published_at': publishedAt,
          'title': title,
          'content': content,
          ...fields,
        }),
      );
    }
    notices.sort((a, b) => a.publishedAt.compareTo(b.publishedAt));
    return notices;
  }

  Future<NoticeApiAvailabilityResult> testAvailability({
    required String username,
    required String encryptedPassword,
    required String yearTerm,
  }) => AppLogger.I.operation(
    'notice.availability',
    trigger: 'manual_check',
    body: (operation) => _testAvailability(
      operation,
      username: username,
      encryptedPassword: encryptedPassword,
      yearTerm: yearTerm,
    ),
  );

  Future<NoticeApiAvailabilityResult> _testAvailability(
    DiagnosticOperation operation, {
    required String username,
    required String encryptedPassword,
    required String yearTerm,
  }) async {
    final stopwatch = Stopwatch()..start();
    if (!await _canQuery()) {
      operation.finish('skipped', reason: 'query_disabled');
      return NoticeApiAvailabilityResult(
        success: false,
        elapsedMs: stopwatch.elapsedMilliseconds,
        message: '请先开启调课通知增强',
      );
    }
    if (username.trim().isEmpty || encryptedPassword.trim().isEmpty) {
      operation.finish('skipped', reason: 'missing_credentials');
      return NoticeApiAvailabilityResult(
        success: false,
        elapsedMs: stopwatch.elapsedMilliseconds,
        message: '登录凭据缺失，请重新登录后再检查',
      );
    }
    try {
      final result = await fetchTermScheduleNotices(
        username: username,
        encryptedPassword: encryptedPassword,
        yearTerm: yearTerm,
      );
      stopwatch.stop();
      return NoticeApiAvailabilityResult(
        success: true,
        elapsedMs: stopwatch.elapsedMilliseconds,
        message: '查询成功，已获取当前学期调课信息（${result.notices.length} 条）',
        noticeCount: result.notices.length,
      );
    } catch (error, stackTrace) {
      operation.finish('failed', error: error, stackTrace: stackTrace);
      stopwatch.stop();
      return NoticeApiAvailabilityResult(
        success: false,
        elapsedMs: stopwatch.elapsedMilliseconds,
        message: switch (error) {
          JwxtAuthenticationException() => error.toString(),
          NoticeApiResponseException() => error.message,
          DioException(response: final response) =>
            response?.statusCode == null
                ? '教务系统暂时不可用，请检查网络后重试'
                : '查询失败（HTTP ${response!.statusCode}），请稍后重试',
          _ => '调课通知查询失败，请检查网络后重试',
        },
      );
    }
  }

  Future<ScheduleNoticePollData> fetchTermScheduleNotices({
    required String username,
    required String encryptedPassword,
    required String yearTerm,
  }) {
    final logger = AppLogger.I;
    Future<ScheduleNoticePollData> fetch(DiagnosticOperation? operation) async {
      if (!await _canQuery()) {
        logger.step(
          'notice.query',
          outcome: 'skipped',
          reason: 'query_disabled',
        );
        operation?.finish('skipped', reason: 'query_disabled');
        throw NoticeApiForbiddenException('调课通知增强未开启，禁止查询教务系统');
      }
      final elapsed = Stopwatch()..start();
      final normalizedYearTerm = yearTerm.trim();
      _termStart(normalizedYearTerm);
      final session = _sessionFactory();
      try {
        AppLogger.I.attachToDio(session.dio, tag: _tag);
        await session.login(username, encryptedPassword);
        final notices = await _buildNotices(session, normalizedYearTerm);
        logger.step(
          'notice.query',
          outcome: 'succeeded',
          durationMs: elapsed.elapsedMilliseconds,
          fields: {
            'count': notices.length,
            'term': normalizedYearTerm,
            'data_source': 'network',
          },
        );
        return ScheduleNoticePollData(
          env: 'prod',
          yearTerm: normalizedYearTerm,
          generatedAt: DateTime.now().toString().substring(0, 19),
          notices: notices,
        );
      } catch (error, stackTrace) {
        logger.step(
          'notice.query',
          outcome:
              error is DioException && error.type == DioExceptionType.cancel
              ? 'cancelled'
              : 'failed',
          durationMs: elapsed.elapsedMilliseconds,
          error: error is DioException && error.type == DioExceptionType.cancel
              ? null
              : error,
          stackTrace: stackTrace,
        );
        rethrow;
      } finally {
        session.close();
      }
    }

    if (logger.currentTraceId != null) return fetch(null);
    return logger.operation(
      'notice.fetch',
      trigger: 'direct_call',
      body: fetch,
    );
  }
}
