import 'jwxt_query_grid.dart';
import 'jwxt_session.dart';

typedef ClassroomFilters = ({
  String term,
  String campus,
  String building,
  int week,
  int weekday,
  Set<int> periods,
});

typedef ClassroomScope = ({String term, String campus});

class ClassroomRecord {
  const ClassroomRecord({
    required this.name,
    required this.campus,
    required this.building,
    required this.type,
    required this.seats,
  });

  factory ClassroomRecord.fromRow(Map<String, dynamic> row) {
    final name = _text(row['cdmc']);
    if (name.isEmpty) throw const FormatException('空闲教室缺少场地名称');
    return ClassroomRecord(
      name: name,
      campus: _text(row['xqmc']),
      building: _text(row['jxlmc']),
      type: _text(row['cdlbmc']),
      seats: int.tryParse(_text(row['zws'])),
    );
  }

  final String name;
  final String campus;
  final String building;
  final String type;
  final int? seats;
}

class ClassroomCatalog {
  const ClassroomCatalog({
    required this.terms,
    required this.campuses,
    required this.defaultScope,
  });

  final List<JwxtQueryOption> terms;
  final List<JwxtQueryOption> campuses;
  final ClassroomScope defaultScope;
}

class ClassroomOptions {
  const ClassroomOptions({
    required this.buildings,
    required this.weeks,
    required this.periods,
    required this.defaultWeek,
    required this.defaultWeekday,
  });

  final List<JwxtQueryOption> buildings;
  final List<JwxtQueryOption> weeks;
  final List<int> periods;
  final int? defaultWeek;
  final int defaultWeekday;
}

class ClassroomsApi {
  JwxtSession? _formSession;
  JwxtQueryForm? _form;

  static const _page =
      '/jwglxt/cdjy/cdjy_cxKxcdlb.html?gnmkdm=N2155&layout=default';
  static const _query =
      '/jwglxt/cdjy/cdjy_cxKxcdlb.html?doType=query&gnmkdm=N2155';
  static const _weeks = '/jwglxt/cdjy/cdjy_cxQtlb.html?gnmkdm=N2155';
  static const _periods = '/jwglxt/cdjy/cdjy_cxXqjc.html?gnmkdm=N2155';

  Future<ClassroomCatalog> loadCatalog(JwxtSession session) async {
    final form = await _openForm(session, JwxtQueryGrid(session));
    final terms = form.select('dm_cx');
    final campuses = form.select('xqh_id');
    return ClassroomCatalog(
      terms: terms.options,
      campuses: campuses.options,
      defaultScope: (term: terms.selected, campus: campuses.selected),
    );
  }

  Future<ClassroomOptions> loadOptions(
    JwxtSession session,
    ClassroomScope scope, {
    DateTime? now,
  }) async {
    final grid = JwxtQueryGrid(session);
    final form = await _openForm(session, grid);
    final parameters = _scope(scope.term, scope.campus);
    final [weekData, periodData] = await Future.wait([
      grid.json(_weeks, form, {...parameters, 'flag': '0'}),
      grid.json(_periods, form, parameters, post: false),
    ]);
    final localTime = (now ?? DateTime.now()).toUtc().add(
      const Duration(hours: 8),
    );
    final today = DateTime.utc(localTime.year, localTime.month, localTime.day);
    final weeks = <JwxtQueryOption>[];
    int? defaultWeek;
    for (final row in _optionRows(weekData, 'nxqzcList')) {
      final week = int.tryParse(_text(row['dxqzc']));
      final range = _text(row['rqfw']);
      if (week == null || week < 1 || _text(row['zczt']) == '0') continue;
      weeks.add((
        value: '$week',
        label: '第$week周${range.isEmpty ? '' : ' · $range'}',
      ));
      if (_includesDate(range, today)) defaultWeek = week;
    }
    final periods = [
      for (final row in _optionRows(periodData, 'jcList'))
        if (int.tryParse(_text(row['JCMC'])) case final period? when period > 0)
          period,
    ];
    final buildings = [
      (value: '', label: '全部'),
      for (final row in _optionRows(periodData, 'lhList'))
        (value: _text(row['JXLDM']), label: _text(row['JXLMC'])),
    ];
    return ClassroomOptions(
      buildings: buildings,
      weeks: weeks,
      periods: periods,
      defaultWeek:
          defaultWeek ?? (weeks.isEmpty ? null : int.parse(weeks.first.value)),
      defaultWeekday: today.weekday,
    );
  }

  Future<List<ClassroomRecord>> fetch(
    JwxtSession session,
    ClassroomFilters filters,
  ) async {
    final grid = JwxtQueryGrid(session);
    final form = await _openForm(session, grid);
    final periods = filters.periods.fold<int>(
      0,
      (mask, period) => mask | (1 << (period - 1)),
    );
    return grid.allRows(_query, form, {
      ..._scope(filters.term, filters.campus),
      'lh': filters.building,
      'jyfs': '0',
      'zcd': '${1 << (filters.week - 1)}',
      'xqj': '${filters.weekday}',
      'jcd': '$periods',
      'queryModel.sortName': 'cdbh',
      'queryModel.sortOrder': 'asc',
    }, ClassroomRecord.fromRow);
  }

  Future<JwxtQueryForm> _openForm(
    JwxtSession session,
    JwxtQueryGrid grid,
  ) async {
    if (identical(_formSession, session) && _form != null) return _form!;
    final form = await grid.open(_page);
    _formSession = session;
    return _form = form;
  }

  static Map<String, String> _scope(String term, String campus) {
    final parts = term.split('-');
    if (parts.length != 2) throw const FormatException('教务学期格式有误');
    return {'xnm': parts.first, 'xqm': parts.last, 'xqh_id': campus};
  }

  static List<Map<String, dynamic>> _optionRows(
    Map<String, dynamic> body,
    String key,
  ) {
    final rows = body[key];
    if (rows == null) return const [];
    if (rows is! List) throw const FormatException('教务查询选项格式有误');
    return rows.cast<Map<String, dynamic>>();
  }

  static final _dateRange = RegExp(r'^(\d{2})/(\d{2})-(\d{2})/(\d{2})$');

  static bool _includesDate(String range, DateTime date) {
    final match = _dateRange.firstMatch(range);
    if (match == null) return false;
    final start = int.parse(match[1]!) * 100 + int.parse(match[2]!);
    final end = int.parse(match[3]!) * 100 + int.parse(match[4]!);
    final today = date.month * 100 + date.day;
    return start <= end
        ? start <= today && today < end
        : start <= today || today < end;
  }
}

String _text(Object? value) => value?.toString().trim() ?? '';
