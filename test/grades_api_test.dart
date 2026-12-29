import 'dart:convert';
import 'dart:typed_data';

import 'package:cqut_helper/api/jwxt/grades_api.dart';
import 'package:cqut_helper/api/jwxt/jwxt_session.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'latest grade query selects current year and term from form options',
    () async {
      final adapter = _GradesAdapter(_form());
      final session = JwxtSession(dio: Dio()..httpClientAdapter = adapter);
      addTearDown(session.close);

      final result = await const GradesApi().fetch(
        session,
        latest: true,
        now: DateTime(2026, 12, 22),
      );

      expect(adapter.query?['xnm'], '2026');
      expect(adapter.query?['xqm'], '3');
      expect(result.selectedYear, '2026');
      expect(result.selectedTerm, '3');
      expect(result.records, isEmpty);
    },
  );

  test(
    'explicit form selections take precedence over calendar inference',
    () async {
      final adapter = _GradesAdapter(
        _form(selectedYear: '2027', selectedTerm: '3'),
      );
      final session = JwxtSession(dio: Dio()..httpClientAdapter = adapter);
      addTearDown(session.close);

      final result = await const GradesApi().fetch(
        session,
        latest: true,
        now: DateTime(2026, 12, 22),
      );

      expect(adapter.query?['xnm'], '2027');
      expect(adapter.query?['xqm'], '3');
      expect(result.selectedYear, '2027');
      expect(result.selectedTerm, '3');
    },
  );
}

String _form({String selectedYear = '', String selectedTerm = ''}) =>
    '''
<select id="xnm">
<option value="">全部</option>
<option value="2025">2025-2026</option>
<option value="2026" ${selectedYear == '2026' ? 'selected' : ''}>2026-2027</option>
<option value="2027" ${selectedYear == '2027' ? 'selected' : ''}>2027-2028</option>
</select>
<select id="xqm">
<option value="">全部</option>
<option value="3" ${selectedTerm == '3' ? 'selected' : ''}>第1学期</option>
<option value="12" ${selectedTerm == '12' ? 'selected' : ''}>第2学期</option>
</select>
<select id="kcbjdm_cx"><option value="">全部</option></select>
<input id="sfxyyzm" value="0"><input id="pkey" value="pkey">
''';

class _GradesAdapter implements HttpClientAdapter {
  _GradesAdapter(this.form);

  final String form;
  Map<String, dynamic>? query;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (options.uri.path.endsWith('cjcx_cxDgXscj.html')) {
      return ResponseBody.fromString(form, 200);
    }
    query = (options.data as Map).cast<String, dynamic>();
    return ResponseBody.fromString(
      jsonEncode({
        'currentPage': 1,
        'totalCount': 0,
        'showCount': 100,
        'totalPage': 0,
        'items': [],
      }),
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}
