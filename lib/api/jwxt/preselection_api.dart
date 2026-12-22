import 'jwxt_query_grid.dart';
import 'jwxt_session.dart';

class PreselectionCourse {
  PreselectionCourse.fromJson(Map<String, dynamic> json)
    : code = _text(json['kch']),
      name = _text(json['kcmc']),
      category = _text(json['kclbmc']),
      nature = _text(json['kcxzmc']),
      teacher = _text(json['jsxm']),
      credits = _text(json['xf']),
      hours = _text(json['zxs']),
      capacity = _text(json['sxrsmc']),
      enrollment = _text(json['yxrs']) {
    if (name.isEmpty) throw const FormatException('预选课程名称缺失');
  }

  final String code;
  final String name;
  final String category;
  final String nature;
  final String teacher;
  final String credits;
  final String hours;
  final String capacity;
  final String enrollment;

  static String _text(Object? value) => switch (value) {
    final String text => text.trim(),
    final num number => number.toString(),
    _ => '',
  };
}

class PreselectionSnapshot {
  const PreselectionSnapshot({required this.available, required this.selected});

  final List<PreselectionCourse> available;
  final List<PreselectionCourse> selected;
}

class PreselectionApi {
  const PreselectionApi();

  static const _menu = 'gnmkdm=N253525';
  static const _index =
      '/jwglxt/kcyx/kcyx_cxYxkcIndex.html?doType=details&$_menu&layout=default';
  static const _available = '/jwglxt/kcyx/kcyx_cxYxkcListIndex.html?$_menu';
  static const _selected = '/jwglxt/kcyx/kcyx_cxYxkcChoosed.html?$_menu';
  static const _studentFields = [
    'xkxnm',
    'xkxqm',
    'sfkxk',
    'sfktk',
    'zyxz',
    'yxlym',
    'njdm_id',
    'zyh_id',
    'zyfx_id',
    'jg_id',
    'bh_id',
    'xbm',
    'xsbj',
    'xslbdm',
    'pyccdm',
  ];

  Future<PreselectionSnapshot> fetch(JwxtSession session) async {
    final grid = JwxtQueryGrid(session);
    final form = await grid.open(_index);
    final student = {
      for (final field in _studentFields) field: form.value(field) ?? '',
    };
    if (student['xkxnm']!.isEmpty || student['xkxqm']!.isEmpty) {
      throw const FormatException('课程预选学期信息缺失');
    }
    final available = await grid.allRows(_available, form, {
      ...student,
      'kkbm_id': form.select('kkbm_id').selected,
      'kclbdm': form.select('kclbdm').selected,
      'kcdmmc': form.value('kcdmmc') ?? '',
      'jsghxm': form.value('jsghxm') ?? '',
      'doType': 'query',
      'queryModel.sortName': 'kch',
      'queryModel.sortOrder': 'asc',
    }, PreselectionCourse.fromJson);
    final selected = await grid.json(_selected, form, {
      '_search': 'false',
      'nd': '${DateTime.now().millisecondsSinceEpoch}',
      'queryModel.showCount': '20',
      'queryModel.currentPage': '1',
    });
    final rows = selected['items'];
    if (rows is! List || rows.any((row) => row is! Map<String, dynamic>)) {
      throw const FormatException('已预选课程格式有误');
    }
    // The school's unpaginated selected grid can return rows with a zero total.
    return PreselectionSnapshot(
      available: available,
      selected: List.unmodifiable(
        rows.cast<Map<String, dynamic>>().map(PreselectionCourse.fromJson),
      ),
    );
  }
}
