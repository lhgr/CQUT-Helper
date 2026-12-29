import 'package:cqut_helper/api/jwxt/classrooms_api.dart';
import 'package:cqut_helper/api/jwxt/grades_api.dart';
import 'package:cqut_helper/api/jwxt/graduation_api.dart';
import 'package:cqut_helper/api/jwxt/jwxt_query_grid.dart';
import 'package:cqut_helper/api/jwxt/jwxt_session.dart';
import 'package:cqut_helper/api/jwxt/preselection_api.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

JwxtSession _session(Object Function(RequestOptions) respond) {
  final dio = Dio();
  dio.interceptors.add(
    InterceptorsWrapper(
      onRequest: (options, handler) {
        handler.resolve(
          Response<dynamic>(
            requestOptions: options,
            statusCode: 200,
            data: respond(options),
          ),
        );
      },
    ),
  );
  final session = JwxtSession(dio: dio);
  addTearDown(session.close);
  return session;
}

const _gradesHtml = '''
<input type="hidden" id="csrftoken" value="csrf&amp;token">
<select id="xnm"><option value="">全部</option><option selected value="2026">2026-2027</option></select>
<select id="xqm"><option value="">全部</option><option selected value="3">1</option></select>
<select id="kcbjdm_cx"><option value="">全部</option><option value="0">主修</option></select>
''';

const _classroomHtml = '''
<select id="dm_cx"><option selected value="2026-3">2026-2027-1</option></select>
<select id="xqh_id"><option selected value="03">花溪校区</option><option value="04">两江校区</option></select>
''';

const _graduationHtml = r'''
<input id="xh_id" value="student-key">
<script>
$("<ul id='ul'><li id='liRoot' class='' fxfyqjd_id='' xfyqzjdgx='1' " + getJdgx('1') + ">" +
  "<div class='title' data-content=''" +
  " xfyqjd_id='Root' jdkcsx='' leaf='' sfmjd='0' ><p class='title1' id='pRoot' yxxf='10.5' yqzdxf='20' sftg='0'>" +
  "示例培养方案&nbsp;" + $.i18n.get('yqxf'));
$("<ul id='ulRoot'><li id='liCourse' class='' fxfyqjd_id='Root' xfyqzjdgx='' " + getJdgx('') + ">" +
  "<div class='title' data-content=''" +
  " xfyqjd_id='Course' jdkcsx='1' leaf='' sfmjd='1' ><p class='title1' id='pCourse' yxxf='2.5' yqzdxf='5' sftg='0'>" +
  "公共必修&nbsp;" + $.i18n.get('yqxf'));
$("<ul id='ulRoot'><li id='liCourse' class='' fxfyqjd_id='Root' xfyqzjdgx='' " + getJdgx('') + ">" +
  "<div class='title' data-content=''" +
  " xfyqjd_id='Course' jdkcsx='1' leaf='' sfmjd='1' ><p class='title1' id='pCourse' yxxf='2.5' yqzdxf='5' sftg='0'>" +
  "公共必修" + $.i18n.get('yqxf'));
</script>
''';

const _preselectionHtml = '''
<input id="xkxnm" value="2026">
<input id="xkxqm" value="12">
<select id="kkbm_id"><option value="">全部</option></select>
<select id="kclbdm"><option value="">全部</option></select>
''';

Map<String, Object> _grid({
  required List<Map<String, Object>> items,
  int page = 1,
  int size = 100,
  int? total,
}) => {
  'currentPage': page,
  'showCount': size,
  'totalCount': total ?? items.length,
  'totalPage': ((total ?? items.length) + size - 1) ~/ size,
  'items': items,
};

void main() {
  test(
    'academic progress uses server credits and loads the selected course group',
    () async {
      final session = _session((request) {
        if (request.method == 'GET') return _graduationHtml;
        expect(request.uri.path, endsWith('xsxyqk_cxJxzxjhxfyqKcxx.html'));
        expect(request.data, containsPair('xfyqjd_id', 'Course'));
        expect(request.data, containsPair('xh_id', 'student-key'));
        return [
          {'KCH': 'COURSE', 'KCMC': '示例课程', 'XF': 2.5, 'XDZT': '4'},
        ];
      });
      const api = GraduationApi();
      final result = await api.fetch(session);
      expect(result.plan.earnedCredits, 10.5);
      expect(result.requirements, hasLength(2));
      final category = result.requirements.last;
      expect(category.parentId, result.plan.id);
      expect(category.progress, 0.5);
      expect(category.isCourseGroup, true);
      final courses = await api.fetchCourses(session, category);
      expect(courses.single.status, '已修');
    },
  );

  test('academic progress reads only the labeled school GPA value', () async {
    final session = _session((request) {
      if (request.method == 'GET') {
        return _graduationHtml.replaceFirst(
          '</script>',
          '''</script><div id="alertBox"><font size="2px">当前所有课程<!-- 当前所有课程 -->
<a class="clj" name="showGpa"> 平均学分绩点<!-- 平均学分绩点 --></a>（GPA）：
<font size="2px" style="color: red;">\n  2.89\n &nbsp;\n</font></font>&nbsp;<font size="2px">计划总课程&nbsp;96&nbsp;门</font></div>''',
        );
      }
      return const <Map<String, Object>>[];
    });
    final result = await const GraduationApi().fetch(session);
    expect(result.averageCreditGpa, '2.89');

    final sameTextSession = _session((request) {
      if (request.method == 'GET') {
        return _graduationHtml.replaceFirst(
          '</script>',
          '''</script><div><a class="clj" name="showGpa">平均学分绩点</a>（GPA）：
<font>2.750&nbsp;</font></div>''',
        );
      }
      return const <Map<String, Object>>[];
    });
    final sameTextResult = await const GraduationApi().fetch(sameTextSession);
    expect(sameTextResult.averageCreditGpa, '2.750');

    final missingSession = _session((request) {
      if (request.method == 'GET') {
        return _graduationHtml.replaceFirst(
          '</script>',
          '''</script><div><a class="clj" name="showGpa">平均学分绩点</a>（GPA）：
<font>暂无数据</font></div><font>96 门</font>''',
        );
      }
      return const <Map<String, Object>>[];
    });
    final missingResult = await const GraduationApi().fetch(missingSession);
    expect(missingResult.averageCreditGpa, isNull);
  });

  test(
    'selected course rows are preserved even if the school total is zero',
    () async {
      final session = _session((request) {
        if (request.method == 'GET') return _preselectionHtml;
        if (request.uri.path.endsWith('kcyx_cxYxkcListIndex.html')) {
          expect(request.data, containsPair('xkxqm', '12'));
          return _grid(
            items: [
              {'kch': 'A001', 'kcmc': '可预选示例课程'},
            ],
          );
        }
        expect(request.uri.path, endsWith('kcyx_cxYxkcChoosed.html'));
        return _grid(
          total: 0,
          items: [
            {'kch': 'A001', 'kcmc': '已预选示例课程'},
          ],
        );
      });
      final result = await const PreselectionApi().fetch(session);
      expect(result.available.single.code, 'A001');
      expect(result.available.single.name, '可预选示例课程');
      expect(result.selected.single.code, 'A001');
      expect(result.selected.single.name, '已预选示例课程');
    },
  );

  test(
    'default grade query requests all three filters and completes pagination',
    () async {
      final queries = <Object?>[];
      final session = _session((request) {
        if (request.method == 'GET') return _gradesHtml;
        expect(request.uri.path, endsWith('cjcx_cxXsgrcj.html'));
        final payload = request.data as Map<String, String>;
        expect(payload['xnm'], '');
        expect(payload['xqm'], '');
        expect(payload['kcbj'], '');
        expect(payload['csrftoken'], 'csrf&token');
        final page = int.parse(payload['queryModel.currentPage']!);
        queries.add(page);
        return _grid(
          page: page,
          size: 1,
          total: 2,
          items: [
            {
              'kcmc': '示例课程 $page',
              'cj': page == 1 ? '优' : '92',
              'xf': '3.0',
              'jd': '4.0',
              'xnmmc': '2025-2026',
              'xqmmc': '2',
            },
          ],
        );
      });
      final result = await const GradesApi().fetch(session);
      expect(queries, [1, 2]);
      expect(result.terms.last.label, '第1学期');
      expect(result.records.map((record) => record.grade), ['优', '92']);
    },
  );

  test('required grade verification does not submit a query', () async {
    final session = _session((request) {
      expect(request.method, 'GET');
      return '$_gradesHtml<input id="sfxyyzm" value="2">';
    });
    await expectLater(
      const GradesApi().fetch(session),
      throwsA(isA<JwxtQueryVerificationException>()),
    );
  });

  test(
    'classroom query uses current teaching week and selected period mask',
    () async {
      var catalogRequests = 0;
      final session = _session((request) {
        if (request.uri.path.endsWith('cdjy_cxQtlb.html')) {
          expect((request.data as Map)['xqh_id'], '04');
          return {
            'nxqzcList': [
              {'dxqzc': '1', 'rqfw': '09/07-09/14', 'zczt': '3'},
              {'dxqzc': '2', 'rqfw': '09/14-09/21', 'zczt': '3'},
            ],
          };
        }
        if (request.uri.path.endsWith('cdjy_cxXqjc.html')) {
          expect(request.uri.queryParameters['xqh_id'], '04');
          return {
            'jcList': [
              {'JCMC': 1},
              {'JCMC': '3'},
            ],
            'lhList': [
              {'JXLDM': '04001', 'JXLMC': '一教'},
            ],
          };
        }
        if (request.method == 'GET') {
          catalogRequests++;
          return _classroomHtml;
        }
        final payload = request.data as Map<String, String>;
        expect(payload['xnm'], '2026');
        expect(payload['xqm'], '3');
        expect(payload['xqh_id'], '04');
        expect(payload['lh'], '04001');
        expect(payload['zcd'], '2');
        expect(payload['xqj'], '1');
        expect(payload['jcd'], '5');
        return _grid(
          items: [
            {'cdmc': '示例教室', 'xqmc': '两江校区', 'jxlmc': '一教', 'zws': '60'},
          ],
        );
      });
      final api = ClassroomsApi();
      final catalog = await api.loadCatalog(session);
      expect(catalog.defaultScope, (term: '2026-3', campus: '03'));
      const scope = (term: '2026-3', campus: '04');
      final options = await api.loadOptions(
        session,
        scope,
        now: DateTime.utc(2026, 9, 13, 16),
      );
      expect(options.defaultWeek, 2);
      expect(options.defaultWeekday, DateTime.monday);
      final result = await api.fetch(session, (
        term: scope.term,
        campus: scope.campus,
        building: options.buildings.last.value,
        week: options.defaultWeek!,
        weekday: options.defaultWeekday,
        periods: options.periods.toSet(),
      ));
      expect(result.single.seats, 60);
      expect(catalogRequests, 1);

      final renewedSession = _session((request) {
        catalogRequests++;
        return _classroomHtml;
      });
      await api.loadCatalog(renewedSession);
      expect(catalogRequests, 2);
    },
  );

  test('incomplete pagination never returns a partial grade result', () async {
    final session = _session((request) {
      if (request.method == 'GET') return _gradesHtml;
      return _grid(
        size: 1,
        total: 2,
        items: [
          {'kcmc': '示例课程'},
        ],
      );
    });
    await expectLater(const GradesApi().fetch(session), throwsFormatException);
  });
}
