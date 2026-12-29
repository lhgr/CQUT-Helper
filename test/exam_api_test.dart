import 'dart:convert';
import 'dart:typed_data';

import 'package:cqut_helper/api/exam/exam_api.dart';
import 'package:cqut_helper/api/jwxt/jwxt_session.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'direct query keeps cookies through redirects and validates all pages',
    () async {
      final adapter = _SchoolAdapter();
      final api = ExamApi(
        sessionFactory: () =>
            JwxtSession(dio: Dio()..httpClientAdapter = adapter),
      );

      final snapshot = await api.fetch(
        username: 'test-user',
        encryptedPassword: 'encrypted-value',
      );

      expect(snapshot.exams, hasLength(16));
      expect(
        snapshot.exams.first.key,
        '06d1f2501dc533e711333a30911234046a2f0f980491b7d1179c60ba80a6b994',
      );
      expect(snapshot.exams.first.courseName, 'ABC课程');
      expect(snapshot.exams.first.startAt, isNotNull);
      final queries = adapter.requests
          .where((request) => request.uri.queryParameters['doType'] == 'query')
          .toList();
      expect(queries, hasLength(2));
      final firstBody = Uri.splitQueryString(queries.first.body);
      expect(firstBody['cx_xnm'], '2026-2027');
      expect(firstBody['cx_xqm'], '3');
      expect(firstBody['xnm'], firstBody['cx_xnm']);
      expect(firstBody['xqm'], firstBody['cx_xqm']);
      expect(firstBody['csrftoken'], 'form-token');
      expect(firstBody['queryModel.showCount'], '15');
      expect(firstBody['queryModel.currentPage'], '1');
      expect(
        Uri.splitQueryString(queries.last.body)['queryModel.currentPage'],
        '2',
      );
      expect(queries.first.cookie, contains('shared=one'));
      expect(queries.first.cookie, contains('landed=two'));
    },
  );

  test('issued exams replace matching unavailable rows across pages', () async {
    const examTime = '2026-09-01 (09:00-10:00)';
    const laterExamTime = '2026-09-02 (09:00-10:00)';
    final adapter = _SchoolAdapter(
      rows: [
        {'kcmc': '计算机网络', 'kssj': examTime, 'cdxqmc': '花溪校区', 'cdmc': '未开放不可查'},
        {'kcmc': '计算机网络', 'kssj': '时间待公布', 'cdxqmc': '花溪校区', 'cdmc': ''},
        {
          'kcmc': '计算机网络',
          'kssj': laterExamTime,
          'cdxqmc': '花溪校区',
          'cdmc': '未开放不可查',
        },
        ...List.generate(12, _SchoolAdapter._row),
        {'kcmc': '计算机网络', 'kssj': examTime, 'cdxqmc': '花溪校区', 'cdmc': '一教101'},
      ],
    );
    final api = ExamApi(
      sessionFactory: () =>
          JwxtSession(dio: Dio()..httpClientAdapter = adapter),
    );

    final snapshot = await api.fetch(
      username: 'test-user',
      encryptedPassword: 'encrypted-value',
    );

    final exams = snapshot.exams.where((exam) => exam.courseName == '计算机网络');
    expect(
      exams.map((exam) => (exam.timeText, exam.room)),
      unorderedEquals([
        ('时间待公布', ''),
        (laterExamTime, '未开放不可查'),
        (examTime, '一教101'),
      ]),
    );
  });

  test('malformed pagination is rejected', () async {
    final adapter = _SchoolAdapter(invalidPage: true);
    final api = ExamApi(
      sessionFactory: () =>
          JwxtSession(dio: Dio()..httpClientAdapter = adapter),
    );

    await expectLater(
      api.fetch(username: 'test-user', encryptedPassword: 'encrypted-value'),
      throwsFormatException,
    );
  });

  test('CAS rejection maps to authentication failure', () async {
    final adapter = _SchoolAdapter(rejectLogin: true);
    final api = ExamApi(
      sessionFactory: () =>
          JwxtSession(dio: Dio()..httpClientAdapter = adapter),
    );

    await expectLater(
      api.fetch(username: 'test-user', encryptedPassword: 'encrypted-value'),
      throwsA(isA<ExamAuthenticationException>()),
    );
  });

  test('CAS server failure stays an HTTP error', () async {
    final adapter = _SchoolAdapter(loginStatus: 503);
    final api = ExamApi(
      sessionFactory: () =>
          JwxtSession(dio: Dio()..httpClientAdapter = adapter),
    );

    await expectLater(
      api.fetch(username: 'test-user', encryptedPassword: 'encrypted-value'),
      throwsA(
        isA<DioException>().having(
          (error) => error.response?.statusCode,
          'statusCode',
          503,
        ),
      ),
    );
  });
}

class _CapturedRequest {
  const _CapturedRequest(this.uri, this.method, this.cookie, this.body);

  final Uri uri;
  final String method;
  final String cookie;
  final String body;
}

class _SchoolAdapter implements HttpClientAdapter {
  _SchoolAdapter({
    this.invalidPage = false,
    this.rejectLogin = false,
    this.loginStatus = 200,
    this.rows,
  });

  final bool invalidPage;
  final bool rejectLogin;
  final int loginStatus;
  final List<Map<String, String>>? rows;
  final requests = <_CapturedRequest>[];
  var casGets = 0;

  static const _examPath = '/jwglxt/kwgl/kscx_cxXsksxxIndex.html';
  static const _dbsyPath = '/jwglxt/xtgl/index_cxDbsy.html';

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final bodyBytes = requestStream == null
        ? <int>[]
        : await requestStream.fold<List<int>>(
            <int>[],
            (all, chunk) => all..addAll(chunk),
          );
    final body = utf8.decode(bodyBytes);
    final requestCookie = options.headers['cookie']?.toString() ?? '';
    requests.add(
      _CapturedRequest(options.uri, options.method, requestCookie, body),
    );
    final path = options.uri.path;

    if (options.method == 'GET' &&
        options.uri.host == Uri.parse(JwxtSession.casLoginPage).host &&
        path.contains('/cas/login')) {
      casGets++;
      if (casGets == 2) {
        return _response(
          '',
          302,
          headers: {
            'location': ['https://jwxt.cqut.edu.cn/redirect-landing'],
            'set-cookie': ['shared=one; Domain=.cqut.edu.cn; Path=/'],
          },
        );
      }
      return _response('<html>login form</html>', 200);
    }
    if (options.method == 'POST' && path.endsWith('/sso/doLogin')) {
      if (loginStatus != 200) return _response('upstream error', loginStatus);
      if (rejectLogin) return _json({'code': 401, 'msg': 'failed'}, 200);
      return _json({'code': 200}, 200);
    }
    if (options.method == 'GET' && path == '/redirect-landing') {
      return _response(
        '',
        302,
        headers: {
          'location': ['$_dbsyPath?flag=1'],
          'set-cookie': ['landed=two; Domain=.cqut.edu.cn; Path=/'],
        },
      );
    }
    if (options.method == 'GET' && path == _dbsyPath) {
      return _response('<html>todo</html>', 200);
    }
    if (options.method == 'GET' && path == _examPath) {
      return _response('''
<html><body>
<select id="cx_xnm" name="cx_xnm"><option value="2026-2027">2026-2027</option></select>
<select id="cx_xqm" name="cx_xqm"><option value="3">第一学期</option></select>
<input type="hidden" name="csrftoken" value="form-token">
</body></html>
''', 200);
    }
    if (options.method == 'POST' && path == _examPath) {
      final values = Uri.splitQueryString(body);
      final current = int.parse(values['queryModel.currentPage']!);
      final size = int.parse(values['queryModel.showCount']!);
      final allRows = rows ?? List.generate(16, _row);
      final start = (current - 1) * size;
      final pageRows = allRows.skip(start).take(size).toList();
      return _json({
        'currentPage': current,
        'totalCount': allRows.length,
        'totalPage': (allRows.length + size - 1) ~/ size,
        'showCount': size,
        'items': invalidPage && current == 2
            ? <Map<String, String>>[]
            : pageRows,
      }, 200);
    }
    return _response('not found', 404);
  }

  static Map<String, String> _row(int index) {
    if (index == 0) {
      return {
        'kcmc': 'ＡＢＣ课程',
        'kssj': '２０２６-０９-０１（０９：００-１０：００）',
        'cdxqmc': '重　庆',
        'cdmc': '教Ａ-１０１',
      };
    }
    return {
      'kcmc': '课程$index',
      'kssj': '2026-09-${(index + 1).toString().padLeft(2, '0')} (09:00-10:00)',
      'cdxqmc': '花溪校区',
      'cdmc': '教学楼$index',
    };
  }

  static ResponseBody _json(dynamic value, int status) => _response(
    jsonEncode(value),
    status,
    headers: {
      'content-type': ['application/json; charset=utf-8'],
    },
  );

  static ResponseBody _response(
    String value,
    int status, {
    Map<String, List<String>> headers = const {},
  }) => ResponseBody.fromString(value, status, headers: headers);

  @override
  void close({bool force = false}) {}
}
