import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:cqut_helper/api/jwxt/jwxt_session.dart';
import 'package:cqut_helper/model/exam_model.dart';
import 'package:dio/dio.dart';

class ExamAuthenticationException implements Exception {
  const ExamAuthenticationException();
  @override
  String toString() => '登录凭据已失效，请重新登录';
}

class ExamApi {
  ExamApi({JwxtSession Function()? sessionFactory})
    : _sessionFactory = sessionFactory ?? JwxtSession.new;

  final JwxtSession Function() _sessionFactory;
  static const String examPage =
      'https://jwxt.cqut.edu.cn/jwglxt/kwgl/kscx_cxXsksxxIndex.html?gnmkdm=N358105&layout=default';
  static const String _queryUrl = '$examPage&doType=query';
  static const String _examPath = '/jwglxt/kwgl/kscx_cxXsksxxIndex.html';
  static const int _pageSize = 15;
  static const List<String> _rowFields = ['kcmc', 'kssj', 'cdxqmc', 'cdmc'];

  Future<ExamSnapshot> fetch({
    required String username,
    required String encryptedPassword,
    CancelToken? cancelToken,
  }) async {
    final session = _sessionFactory();
    try {
      try {
        await session.login(username, encryptedPassword);
      } on JwxtAuthenticationException {
        throw const ExamAuthenticationException();
      }
      final page = await session.getFollowingRedirects(
        examPage,
        cancelToken: cancelToken,
      );
      _checkStatus(page);
      if (_isLoginUri(page.realUri) || !_isExamUri(page.realUri)) {
        throw const ExamAuthenticationException();
      }
      final form = _ExamQueryForm.parse(_responseText(page.data));
      if (form.needsVerification) throw const ExamAuthenticationException();
      if (form.xnm == null ||
          form.xnm!.trim().isEmpty ||
          form.xqm == null ||
          form.xqm!.trim().isEmpty) {
        throw const FormatException('考试查询学期表单不完整');
      }
      final payload = <String, dynamic>{
        'cx_xnm': form.xnm,
        'cx_xqm': form.xqm,
        'xnm': form.xnm,
        'xqm': form.xqm,
        '_search': 'false',
        'nd': DateTime.now().millisecondsSinceEpoch.toString(),
        'queryModel.showCount': '$_pageSize',
        'queryModel.currentPage': '1',
        if (form.csrfToken != null) 'csrftoken': form.csrfToken,
      };
      final origin = '${page.realUri.scheme}://${page.realUri.authority}';
      final headers = <String, dynamic>{
        'X-Requested-With': 'XMLHttpRequest',
        'Content-Type': 'application/x-www-form-urlencoded;charset=UTF-8',
        'Referer': page.realUri.toString(),
        'Origin': origin,
      };
      final firstResponse = await _post(session, payload, headers, cancelToken);
      _checkStatus(firstResponse);
      if (_isLoginUri(firstResponse.realUri)) {
        throw const ExamAuthenticationException();
      }
      final first = _validatePage(_decode(firstResponse.data), 1);
      final rows = <Map<String, dynamic>>[...first.rows];
      final previous = <List<Map<String, dynamic>>>[first.rows];
      for (var number = 2; number <= first.pages; number++) {
        final nextPayload = Map<String, dynamic>.from(payload)
          ..['queryModel.currentPage'] = '$number'
          ..['nd'] = DateTime.now().millisecondsSinceEpoch.toString();
        final response = await _post(
          session,
          nextPayload,
          headers,
          cancelToken,
        );
        _checkStatus(response);
        if (_isLoginUri(response.realUri)) {
          throw const ExamAuthenticationException();
        }
        final next = _validatePage(_decode(response.data), number);
        if (next.total != first.total ||
            next.pages != first.pages ||
            next.size != first.size ||
            previous.any((pageRows) => _samePage(pageRows, next.rows))) {
          throw const FormatException('考试查询分页数据不完整');
        }
        previous.add(next.rows);
        rows.addAll(next.rows);
      }
      if (rows.length != first.total) {
        throw const FormatException('考试查询分页数据不完整');
      }
      final exams = _normalizeRows(rows);
      final now = DateTime.now();
      return ExamSnapshot(
        generatedAt: now,
        fetchedAt: now,
        exams: List.unmodifiable(exams),
      );
    } on DioException catch (error) {
      if (error.response?.statusCode == 401 ||
          error.response?.statusCode == 403) {
        throw const ExamAuthenticationException();
      }
      rethrow;
    } finally {
      session.close();
    }
  }

  static Future<Response<dynamic>> _post(
    JwxtSession session,
    Map<String, dynamic> payload,
    Map<String, dynamic> headers,
    CancelToken? cancelToken,
  ) => session.dio.post<dynamic>(
    _queryUrl,
    data: payload,
    cancelToken: cancelToken,
    options: Options(
      followRedirects: false,
      validateStatus: (status) => status != null,
      responseType: ResponseType.plain,
      headers: headers,
    ),
  );

  static _ExamPage _validatePage(dynamic body, int expectedPage) {
    if (body is! Map<String, dynamic>) {
      throw const FormatException('考试查询返回数据格式无效');
    }
    final current = body['currentPage'];
    final total = body['totalCount'];
    final pages = body['totalPage'];
    final size = body['showCount'];
    final rawRows = body['items'];
    if (current is! int ||
        total is! int ||
        pages is! int ||
        size is! int ||
        total < 0 ||
        size < 1 ||
        rawRows is! List) {
      throw const FormatException('考试查询分页信息无效');
    }
    final rows = <Map<String, dynamic>>[];
    for (final row in rawRows) {
      if (row is! Map<String, dynamic> ||
          _rowFields.any((field) => row[field] is! String)) {
        throw const FormatException('考试查询条目格式无效');
      }
      rows.add(row);
    }
    if (total == 0) {
      if (expectedPage != 1 ||
          (current != 0 && current != 1) ||
          (pages != 0 && pages != 1) ||
          rows.isNotEmpty) {
        throw const FormatException('考试查询分页数据不完整');
      }
    } else if (current != expectedPage ||
        current < 1 ||
        current > pages ||
        pages != (total + size - 1) ~/ size ||
        rows.length != _min(size, total - (current - 1) * size)) {
      throw const FormatException('考试查询分页数据不完整');
    }
    return _ExamPage(total, pages, size, rows);
  }

  static List<ExamRecord> _normalizeRows(List<Map<String, dynamic>> rows) {
    final records = <String, ExamRecord>{};
    final timePattern = RegExp(
      r'^(\d{4}-\d{2}-\d{2})\s*\(\s*(\d{2}:\d{2})\s*-\s*(\d{2}:\d{2})\s*\)$',
    );
    for (final row in rows) {
      final course = _normalizeText(row['kcmc'] as String);
      final keyTime = _normalizeText(row['kssj'] as String);
      final campus = _normalizeText(row['cdxqmc'] as String);
      final room = _normalizeText(row['cdmc'] as String);
      if (course.isEmpty) throw const FormatException('考试课程名称缺失');
      final key = sha256
          .convert(utf8.encode(jsonEncode([course, keyTime, campus, '', room])))
          .toString();
      DateTime? startAt;
      DateTime? endAt;
      final match = timePattern.firstMatch(keyTime);
      if (match != null) {
        try {
          final date = match[1]!.split('-').map(int.parse).toList();
          final startClock = match[2]!.split(':').map(int.parse).toList();
          final endClock = match[3]!.split(':').map(int.parse).toList();
          final startLocal = DateTime.utc(
            date[0],
            date[1],
            date[2],
            startClock[0],
            startClock[1],
          );
          final endLocal = DateTime.utc(
            date[0],
            date[1],
            date[2],
            endClock[0],
            endClock[1],
          );
          if (!_isExactDateTime(startLocal, date, startClock) ||
              !_isExactDateTime(endLocal, date, endClock)) {
            startAt = null;
            endAt = null;
          } else {
            final start = startLocal.subtract(const Duration(hours: 8));
            final end = endLocal.subtract(const Duration(hours: 8));
            if (end.isAfter(start)) {
              startAt = start;
              endAt = end;
            }
          }
        } on FormatException {
          // Retain source time text when its date cannot be parsed.
        }
      }
      records.putIfAbsent(
        key,
        () => ExamRecord(
          key: key,
          courseName: course,
          timeText: (row['kssj'] as String).trim(),
          campus: campus,
          building: '',
          room: room,
          startAt: startAt,
          endAt: endAt,
        ),
      );
    }
    return records.values.toList(growable: false);
  }

  static bool _isExactDateTime(
    DateTime value,
    List<int> date,
    List<int> clock,
  ) =>
      value.year == date[0] &&
      value.month == date[1] &&
      value.day == date[2] &&
      value.hour == clock[0] &&
      value.minute == clock[1];

  static String _normalizeText(String value) {
    final normalized = String.fromCharCodes(
      value.runes.map((rune) {
        if (rune == 0x3000) return 0x20;
        if (rune >= 0xff01 && rune <= 0xff5e) return rune - 0xfee0;
        return rune;
      }),
    );
    return normalized.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  static bool _samePage(
    List<Map<String, dynamic>> left,
    List<Map<String, dynamic>> right,
  ) {
    if (left.length != right.length) return false;
    for (var i = 0; i < left.length; i++) {
      for (final field in _rowFields) {
        if (left[i][field] != right[i][field]) return false;
      }
    }
    return true;
  }

  static dynamic _decode(dynamic value) {
    if (value is Map<String, dynamic> || value is List) return value;
    if (value is! String) throw const FormatException('考试查询响应不是 JSON');
    try {
      return jsonDecode(value);
    } on FormatException {
      if (RegExp(
        r'<input\b[^>]*(?:verify.?code|captcha)',
        caseSensitive: false,
      ).hasMatch(value)) {
        throw const ExamAuthenticationException();
      }
      throw const FormatException('考试查询响应不是 JSON');
    }
  }

  static String _responseText(dynamic value) {
    if (value is String) return value;
    throw const FormatException('考试页面返回数据格式无效');
  }

  static void _checkStatus(Response<dynamic> response) {
    final status = response.statusCode;
    if (status == 401 || status == 403) {
      throw const ExamAuthenticationException();
    }
    if (status != null && status >= 300 && status < 400) {
      final location = response.headers.value('location');
      if (location != null &&
          location.isNotEmpty &&
          _isLoginUri(response.realUri.resolve(location))) {
        throw const ExamAuthenticationException();
      }
    }
    if (status == null || status < 200 || status >= 300) {
      throw DioException.badResponse(
        statusCode: status ?? 0,
        requestOptions: response.requestOptions,
        response: response,
      );
    }
  }

  static bool _isExamUri(Uri uri) =>
      uri.host == Uri.parse(examPage).host && uri.path == _examPath;

  static bool _isLoginUri(Uri uri) =>
      uri.host == Uri.parse(JwxtSession.casLoginPage).host ||
      (uri.host == Uri.parse(examPage).host &&
          uri.path.startsWith('/jwglxt/xtgl/login_'));

  static int _min(int a, int b) => a < b ? a : b;
}

class _ExamPage {
  const _ExamPage(this.total, this.pages, this.size, this.rows);
  final int total;
  final int pages;
  final int size;
  final List<Map<String, dynamic>> rows;
}

class _ExamQueryForm {
  const _ExamQueryForm(
    this.xnm,
    this.xqm,
    this.csrfToken,
    this.needsVerification,
  );
  final String? xnm;
  final String? xqm;
  final String? csrfToken;
  final bool needsVerification;

  static _ExamQueryForm parse(String html) {
    final controls = _parseControls(html);
    final xnm = _find(controls, const ['cx_xnm', 'xnm']);
    final xqm = _find(controls, const ['cx_xqm', 'xqm']);
    final csrf = _find(controls, const ['csrftoken']);
    final verification = RegExp(r'<input\b([^>]*)>', caseSensitive: false)
        .allMatches(html)
        .any((match) {
          final attr = _attrs(match.group(1)!);
          if ((attr['type'] ?? '').toLowerCase() == 'hidden') return false;
          final identity = [
            attr['name'] ?? '',
            attr['id'] ?? '',
            attr['placeholder'] ?? '',
            attr['aria-label'] ?? '',
          ].join(' ');
          return RegExp(
            r'verify.?code|captcha|validate.?code|(?:^|[_-])yzm(?:$|[_-])',
            caseSensitive: false,
          ).hasMatch(identity);
        });
    return _ExamQueryForm(xnm?.value, xqm?.value, csrf?.value, verification);
  }

  static List<_Control> _parseControls(String html) {
    final controls = <_Control>[];
    final selects = RegExp(
      r'<select\b([^>]*)>(.*?)</select\s*>',
      caseSensitive: false,
      dotAll: true,
    );
    for (final match in selects.allMatches(html)) {
      final attr = _attrs(match.group(1)!);
      final options = <_Option>[];
      final optionPattern = RegExp(
        r'<option\b([^>]*)>(.*?)</option\s*>',
        caseSensitive: false,
        dotAll: true,
      );
      for (final option in optionPattern.allMatches(match.group(2)!)) {
        final optionAttr = _attrs(option.group(1)!);
        final text = _decodeHtml(
          option.group(2)!.replaceAll(RegExp(r'<[^>]+>'), ''),
        ).trim();
        options.add(
          _Option(
            optionAttr.containsKey('value')
                ? _decodeHtml(optionAttr['value']!)
                : text,
            optionAttr.containsKey('selected'),
          ),
        );
      }
      final selected = options.where((option) => option.selected).toList();
      final value = selected.length == 1
          ? selected.single.value
          : selected.isEmpty && options.isNotEmpty
          ? options.first.value
          : null;
      controls.add(_Control(attr['id'] ?? '', attr['name'] ?? '', value));
    }
    for (final match in RegExp(
      r'<input\b([^>]*)>',
      caseSensitive: false,
    ).allMatches(html)) {
      final attr = _attrs(match.group(1)!);
      controls.add(
        _Control(
          attr['id'] ?? '',
          attr['name'] ?? '',
          _decodeHtml(attr['value'] ?? ''),
        ),
      );
    }
    return controls;
  }

  static _Control? _find(List<_Control> controls, List<String> names) {
    for (final name in names) {
      final matches = controls
          .where((control) => control.id == name || control.name == name)
          .toList();
      if (matches.length == 1) return matches.single;
    }
    return null;
  }

  static Map<String, String> _attrs(String source) {
    final result = <String, String>{};
    final pattern = RegExp(
      r'''([^\s=/>]+)\s*(?:=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+)))?''',
    );
    for (final match in pattern.allMatches(source)) {
      result[match.group(1)!.toLowerCase()] =
          match.group(2) ?? match.group(3) ?? match.group(4) ?? '';
    }
    return result;
  }

  static String _decodeHtml(String source) => source.replaceAllMapped(
    RegExp(r'&(#x[0-9a-f]+|#\d+|amp|quot|apos|lt|gt);', caseSensitive: false),
    (match) {
      final entity = match.group(1)!;
      switch (entity.toLowerCase()) {
        case 'amp':
          return '&';
        case 'quot':
          return '"';
        case 'apos':
          return "'";
        case 'lt':
          return '<';
        case 'gt':
          return '>';
      }
      try {
        final value = entity.toLowerCase().startsWith('#x')
            ? int.parse(entity.substring(2), radix: 16)
            : int.parse(entity.substring(1));
        return String.fromCharCode(value);
      } on FormatException {
        return match[0]!;
      }
    },
  );
}

class _Control {
  const _Control(this.id, this.name, this.value);
  final String id;
  final String name;
  final String? value;
}

class _Option {
  const _Option(this.value, this.selected);
  final String value;
  final bool selected;
}
