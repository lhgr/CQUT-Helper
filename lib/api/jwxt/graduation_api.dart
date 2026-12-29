import 'jwxt_query_grid.dart';
import 'jwxt_session.dart';

class GraduationRequirement {
  const GraduationRequirement({
    required this.id,
    required this.parentId,
    required this.title,
    required this.earnedCredits,
    required this.requiredCredits,
    required this.isCourseGroup,
    required this.courseGroupKind,
  });

  final String id;
  final String parentId;
  final String title;
  final double? earnedCredits;
  final double? requiredCredits;
  final bool isCourseGroup;
  final String courseGroupKind;

  double? get progress {
    final required = requiredCredits;
    final earned = earnedCredits;
    if (required == null || required <= 0 || earned == null) return null;
    return (earned / required).clamp(0, 1).toDouble();
  }
}

class GraduationCourse {
  GraduationCourse.fromJson(Map<String, dynamic> json)
    : code = _text(json['KCH']),
      title = _text(json['KCMC']),
      credits = _text(json['XF']),
      grade = _text(json['MAXCJ']),
      status = switch (_text(json['XDZT'])) {
        '1' => '在修',
        '2' => '未通过',
        '3' => '未选',
        '4' || '21' => '已修',
        _ => '',
      };

  final String code;
  final String title;
  final String credits;
  final String grade;
  final String status;
}

class GraduationSnapshot {
  const GraduationSnapshot({required this.requirements, this.averageCreditGpa});

  final List<GraduationRequirement> requirements;
  final String? averageCreditGpa;

  GraduationRequirement get plan => requirements.first;
}

class GraduationApi {
  const GraduationApi();

  static const _index =
      '/jwglxt/xsxy/xsxyqk_cxXsxyqkIndex.html?gnmkdm=N105515&layout=default';
  static const _courses = '/jwglxt/xsxy/xsxyqk_cxJxzxjhxfyqKcxx.html';
  static const _groupCourses = '/jwglxt/xsxy/xsxyqk_cxJxzxjhxfyqFKcxx.html';
  static const _supplementaryFields = [
    'cjlrxn',
    'cjlrxq',
    'bkcjlrxn',
    'bkcjlrxq',
    'xscjcxkz',
    'cjcxkzzt',
    'cjztkz',
    'cjzt',
  ];

  Future<GraduationSnapshot> fetch(JwxtSession session) async {
    final form = await JwxtQueryGrid(session).open(_index);
    final requirements = _requirements(form.html);
    if (requirements.isEmpty) {
      throw const FormatException('学校返回的学业情况无法读取');
    }
    return GraduationSnapshot(
      requirements: requirements,
      averageCreditGpa: _averageCreditGpa(form.html),
    );
  }

  Future<List<GraduationCourse>> fetchCourses(
    JwxtSession session,
    GraduationRequirement requirement,
  ) async {
    final grid = JwxtQueryGrid(session);
    final form = await grid.open(_index);
    final studentId = form.value('xh_id');
    if (studentId == null || studentId.isEmpty) {
      throw const FormatException('学业情况查询表单不完整');
    }
    final supplementary =
        requirement.id == 'qtkcxfyq' || requirement.id == 'cxcyqkxfyq';
    final rows = await grid.jsonList(
      supplementary || requirement.courseGroupKind == '1'
          ? _courses
          : _groupCourses,
      form,
      {
        'fromXh_id': '',
        'xfyqjd_id': requirement.id,
        'xh_id': studentId,
        if (supplementary)
          for (final field in _supplementaryFields)
            field: form.value(field) ?? '',
      },
    );
    return List.unmodifiable(
      rows
          .map(GraduationCourse.fromJson)
          .where((course) => course.title.isNotEmpty),
    );
  }

  // The school sends its credit tree as repeated HTML templates in inline JS.
  // Read the server's static fields without evaluating the script.
  static List<GraduationRequirement> _requirements(String html) {
    final result = <String, GraduationRequirement>{};
    for (final match in _node.allMatches(html)) {
      final li = match[1]!;
      final div = match[2]!;
      final paragraph = match[3]!;
      final parent = _attribute(li, 'fxfyqjd_id') ?? '';
      final id = _attribute(div, 'xfyqjd_id');
      final title = _decodeTitle(match[4]!);
      if (id == null || id.isEmpty || title.isEmpty) continue;
      result.putIfAbsent(
        id,
        () => GraduationRequirement(
          id: id,
          parentId: parent,
          title: title,
          earnedCredits: _credits(paragraph, 'yxxf'),
          requiredCredits: _credits(paragraph, 'yqzdxf'),
          isCourseGroup: _attribute(div, 'sfmjd') == '1',
          courseGroupKind: _attribute(div, 'jdkcsx') ?? '',
        ),
      );
    }
    return List.unmodifiable(result.values);
  }

  static final _node = RegExp(
    r'''<li (id='li[\w-]+'[^"\r\n]{0,350})"[^\r\n]*\s+"<div class='title'([\s\S]{1,650}?)><p class='title1'([^>]{0,500})>"\s*\+\s*"([^"\r\n]+)"''',
  );

  static String? _attribute(String fragment, String name) =>
      RegExp("(?:^|\\s)$name='([^']*)'").firstMatch(fragment)?[1];

  static double? _credits(String fragment, String field) =>
      double.tryParse(_attribute(fragment, field) ?? '');

  static String? _averageCreditGpa(String html) {
    final match = RegExp(
      r'''<a\b[^>]*\bname\s*=\s*(?:"showGpa"|'showGpa'|showGpa(?=[\s>]))[^>]*>[\s\S]*?</a\s*>\s*(?:（GPA）)?\s*[：:]?\s*<font\b[^>]*>([\s\S]*?)</font\s*>''',
      caseSensitive: false,
    ).firstMatch(html);
    if (match == null) return null;
    return RegExp(r'^\s*(\d+(?:\.\d+)?)\s*$')
        .firstMatch(_decodeTitle(match[1]!))?[1];
  }

  static String _decodeTitle(String source) => source
      .replaceFirst(RegExp(r'&nbsp;\s*$'), '')
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&amp;', '&')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .trim();
}

String _text(Object? value) => switch (value) {
  final String text => text.trim(),
  final num number => number.toString(),
  _ => '',
};
