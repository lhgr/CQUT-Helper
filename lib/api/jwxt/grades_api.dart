import 'jwxt_query_grid.dart';
import 'jwxt_session.dart';

typedef GradeFilters = ({String year, String term, String courseTrack});

class GradeRecord {
  const GradeRecord({
    required this.courseName,
    required this.grade,
    required this.academicYear,
    required this.term,
    required this.credits,
    required this.gradePoint,
    required this.courseType,
    required this.examType,
  });

  factory GradeRecord.fromRow(Map<String, dynamic> row) {
    final courseName = _text(row['kcmc']);
    if (courseName.isEmpty) {
      throw const FormatException('成绩查询缺少课程名称');
    }
    return GradeRecord(
      courseName: courseName,
      grade: _text(row['cj']),
      academicYear: _text(row['xnmmc']),
      term: _text(row['xqmmc']),
      credits: _text(row['xf']),
      gradePoint: _text(row['jd']),
      courseType: _text(row['kcxzmc']),
      examType: _text(row['ksxz']),
    );
  }

  final String courseName;
  final String grade;
  final String academicYear;
  final String term;
  final String credits;
  final String gradePoint;
  final String courseType;
  final String examType;

  static String _text(Object? value) => value?.toString().trim() ?? '';
}

class GradesResult {
  const GradesResult({
    required this.years,
    required this.terms,
    required this.courseTracks,
    required this.records,
  });

  final List<JwxtQueryOption> years;
  final List<JwxtQueryOption> terms;
  final List<JwxtQueryOption> courseTracks;
  final List<GradeRecord> records;
}

class GradesApi {
  const GradesApi();

  static const defaultFilters = (year: '', term: '', courseTrack: '');
  static const _page =
      '/jwglxt/cjcx/cjcx_cxDgXscj.html?gnmkdm=N305005&layout=default';
  static const _query =
      '/jwglxt/cjcx/cjcx_cxXsgrcj.html?doType=query&gnmkdm=N305005';

  Future<GradesResult> fetch(
    JwxtSession session, {
    GradeFilters filters = defaultFilters,
  }) async {
    final grid = JwxtQueryGrid(session);
    final form = await grid.open(_page);
    if (const {'1', '2'}.contains(form.value('sfxyyzm'))) {
      throw const JwxtQueryVerificationException();
    }
    final years = form.select('xnm').options;
    final terms = form
        .select('xqm')
        .options
        .map(
          (option) => (
            value: option.value,
            label: option.value.isEmpty
                ? option.label
                : _termLabel(option.label),
          ),
        )
        .toList(growable: false);
    final courseTracks = form.select('kcbjdm_cx').options;
    final records = await grid.allRows(_query, form, {
      'xnm': filters.year,
      'xqm': filters.term,
      'kcbj': filters.courseTrack,
      'sfzgcj': '',
      'pkey': form.value('pkey') ?? '',
    }, GradeRecord.fromRow);
    return GradesResult(
      years: years,
      terms: terms,
      courseTracks: courseTracks,
      records: records,
    );
  }

  static String _termLabel(String label) {
    final value = label.trim();
    if (value.contains('学期')) return value;
    if (value.startsWith('第')) return '$value学期';
    return '第$value学期';
  }
}
