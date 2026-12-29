import 'dart:async';

import 'package:cqut_helper/api/jwxt/classrooms_api.dart';
import 'package:cqut_helper/api/jwxt/grades_api.dart';
import 'package:cqut_helper/api/jwxt/graduation_api.dart';
import 'package:cqut_helper/api/jwxt/preselection_api.dart';
import 'package:cqut_helper/pages/Academic/classrooms_page.dart';
import 'package:cqut_helper/pages/Academic/grades_page.dart';
import 'package:cqut_helper/pages/Academic/graduation_page.dart';
import 'package:cqut_helper/pages/Academic/preselection_page.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void _useNarrowScreen(WidgetTester tester) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(360, 640);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
}

Widget _largeText(BuildContext context, Widget? child) => MediaQuery(
  data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(1.65)),
  child: child!,
);

void main() {
  testWidgets(
    'academic progress shows credit requirements and opens category details',
    (tester) async {
      _useNarrowScreen(tester);
      const requirement = GraduationRequirement(
        id: 'Category',
        parentId: 'Plan',
        title: '专业核心与综合实践课程',
        earnedCredits: 2.5,
        requiredCredits: 5,
        isCourseGroup: true,
        courseGroupKind: '1',
      );
      await tester.pumpWidget(
        MaterialApp(
          builder: _largeText,
          home: GraduationPage(
            fetch: () async => const GraduationSnapshot(
              averageCreditGpa: '3.456',
              requirements: [
                GraduationRequirement(
                  id: 'Plan',
                  parentId: '',
                  title: '示例培养方案',
                  earnedCredits: 10,
                  requiredCredits: null,
                  isCourseGroup: false,
                  courseGroupKind: '',
                ),
                requirement,
              ],
            ),
            fetchCourses: (selected) async {
              expect(selected.id, 'Category');
              return [
                GraduationCourse.fromJson({'KCMC': '示例明细课', 'XF': '2.5'}),
              ];
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('学业情况'), findsOneWidget);
      expect(find.text('已获 10 学分'), findsOneWidget);
      expect(find.text('平均学分绩点 3.456'), findsOneWidget);
      expect(
        tester
            .widget<LinearProgressIndicator>(
              find.byType(LinearProgressIndicator),
            )
            .value,
        0.5,
      );
      await tester.tap(find.text(requirement.title));
      await tester.pumpAndSettle();
      expect(find.text('示例明细课'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'academic progress shows GPA placeholder without a progress bar',
    (tester) async {
      _useNarrowScreen(tester);
      await tester.pumpWidget(
        MaterialApp(
          home: GraduationPage(
            fetch: () async => const GraduationSnapshot(
              requirements: [
                GraduationRequirement(
                  id: 'Plan',
                  parentId: '',
                  title: '示例培养方案',
                  earnedCredits: 0,
                  requiredCredits: 0,
                  isCourseGroup: false,
                  courseGroupKind: '',
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('平均学分绩点 暂未获取'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNothing);
    },
  );

  testWidgets('preselection distinguishes available and selected courses', (
    tester,
  ) async {
    _useNarrowScreen(tester);
    await tester.pumpWidget(
      MaterialApp(
        builder: _largeText,
        home: PreselectionPage(
          fetch: () async => PreselectionSnapshot(
            available: [
              PreselectionCourse.fromJson({'kch': 'A001', 'kcmc': '可预选示例课程'}),
              PreselectionCourse.fromJson({'kch': 'B002', 'kcmc': '其他可预选课程'}),
            ],
            selected: [
              PreselectionCourse.fromJson({'kch': 'A001', 'kcmc': '已预选示例课程'}),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('可预选示例课程'), findsOneWidget);
    expect(find.text('其他可预选课程'), findsOneWidget);
    expect(find.text('已预选'), findsOneWidget);
    await tester.tap(find.text('已预选 1'));
    await tester.pumpAndSettle();
    expect(find.text('已预选示例课程'), findsOneWidget);
    expect(find.text('可预选示例课程'), findsNothing);
    expect(find.text('已预选'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('成绩首次只查最近学期，学年学期按需联合查询', (tester) async {
    _useNarrowScreen(tester);
    tester.view.physicalSize = const Size(360, 1200);
    final queries = <GradeFilters>[];
    await tester.pumpWidget(
      MaterialApp(
        builder: _largeText,
        home: GradesPage(
          fetch: (filters) async {
            queries.add(filters);
            final allRecords = const [
              GradeRecord(
                courseName: '较早课程',
                grade: '76',
                academicYear: '2025-2026',
                term: '2',
                credits: '2',
                gradePoint: '3.0',
                courseType: '必修',
                examType: '',
              ),
              GradeRecord(
                courseName: '中文课程名很长用来验证换行不会遮住分数',
                grade: '优秀',
                academicYear: '2026-2027',
                term: '1',
                credits: '3',
                gradePoint: '4.0',
                courseType: '必修',
                examType: '',
              ),
              GradeRecord(
                courseName: '最新学期课程',
                grade: '98',
                academicYear: '2026-2027',
                term: '2',
                credits: '1.5',
                gradePoint: '4.5',
                courseType: '选修',
                examType: '',
              ),
            ];
            final records = queries.length == 1
                ? [allRecords.last]
                : filters.year == '2025'
                ? [allRecords.first]
                : filters.term == '12'
                ? [allRecords.first]
                : allRecords;
            return GradesResult(
              years: [
                (value: '', label: '全部'),
                (value: '2026', label: '2026-2027'),
                (value: '2025', label: '2025-2026'),
              ],
              terms: [
                (value: '', label: '全部'),
                (value: '3', label: '第1学期'),
                (value: '12', label: '第2学期'),
              ],
              courseTracks: [
                (value: '', label: '全部'),
                (value: '0', label: '主修'),
                (value: '1', label: '辅修'),
              ],
              records: records,
              selectedYear: queries.length == 1 ? '2026' : filters.year,
              selectedTerm: queries.length == 1 ? '12' : filters.term,
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(queries, [GradesApi.defaultFilters]);
    expect(find.text('最新学期课程'), findsOneWidget);
    expect(find.text('中文课程名很长用来验证换行不会遮住分数'), findsNothing);
    expect(find.text('98'), findsOneWidget);
    expect(find.text('查询成绩'), findsNothing);
    expect(find.byType(DropdownButtonFormField<String>), findsNothing);

    await tester.enterText(find.byType(TextField), '最新学期');
    await tester.pumpAndSettle();
    expect(find.text('最新学期课程'), findsOneWidget);
    expect(find.text('98'), findsOneWidget);
    expect(find.text('较早课程'), findsNothing);
    expect(queries, hasLength(1));
    await tester.tap(find.byTooltip('清除搜索'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('学年 2026-2027'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('2025-2026').last);
    await tester.pumpAndSettle();
    expect(find.text('较早课程'), findsOneWidget);
    expect(find.text('最新学期课程'), findsNothing);
    expect(queries.last, (year: '2025', term: '12', courseTrack: ''));
    expect(queries, hasLength(2));

    await tester.tap(find.text('学期 第2学期'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('第1学期').last);
    await tester.pumpAndSettle();
    expect(queries.last, (year: '2025', term: '3', courseTrack: ''));
    expect(queries, hasLength(3));
    expect(tester.takeException(), isNull);
  });

  testWidgets('切换课程标记按需查询并缓存，空结果可清空筛选', (tester) async {
    _useNarrowScreen(tester);
    final queries = <GradeFilters>[];
    await tester.pumpWidget(
      MaterialApp(
        home: GradesPage(
          fetch: (filters) async {
            queries.add(filters);
            return GradesResult(
              years: const [(value: '2026', label: '2026-2027')],
              terms: const [
                (value: '3', label: '第1学期'),
                (value: '12', label: '第2学期'),
              ],
              courseTracks: const [
                (value: '', label: '全部'),
                (value: '0', label: '主修'),
              ],
              selectedYear: queries.length == 1 ? '2026' : filters.year,
              selectedTerm: queries.length == 1 ? '12' : filters.term,
              records: filters.courseTrack.isEmpty || filters.courseTrack == '0'
                  ? const [
                      GradeRecord(
                        courseName: '标记示例课程',
                        grade: '优秀',
                        academicYear: '2026-2027',
                        term: '1',
                        credits: '2',
                        gradePoint: '4',
                        courseType: '必修',
                        examType: '',
                      ),
                    ]
                  : const [],
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('学年 2026-2027'), findsOneWidget);
    expect(find.text('学期 第2学期'), findsOneWidget);
    await tester.tap(find.text('课程标记'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('主修').last);
    await tester.pumpAndSettle();
    expect(queries, [
      GradesApi.defaultFilters,
      (year: '2026', term: '12', courseTrack: '0'),
    ]);
    expect(find.text('标记示例课程'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '找不到的课程');
    await tester.pumpAndSettle();
    expect(find.text('没有符合条件的成绩'), findsOneWidget);
    await tester.tap(find.text('清除筛选'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('标记示例课程'), findsOneWidget);
    expect(queries, hasLength(3));
    expect(tester.takeException(), isNull);
  });

  testWidgets('首次查询失败后可重试', (tester) async {
    var attempts = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: GradesPage(
          fetch: (filters) async {
            attempts++;
            if (attempts == 1) throw Exception('offline');
            return const GradesResult(
              years: [],
              terms: [],
              courseTracks: [],
              records: [
                GradeRecord(
                  courseName: '重试成功课程',
                  grade: '90',
                  academicYear: '2026-2027',
                  term: '1',
                  credits: '2',
                  gradePoint: '4',
                  courseType: '必修',
                  examType: '',
                ),
              ],
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('查询失败，请稍后重试'), findsOneWidget);
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(attempts, 2);
    expect(find.text('重试成功课程'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('classroom page waits for periods and lists matching rooms', (
    tester,
  ) async {
    _useNarrowScreen(tester);
    final queries = <ClassroomFilters>[];
    await tester.pumpWidget(
      MaterialApp(
        builder: _largeText,
        home: ClassroomsPage(
          loadCatalog: () async => const ClassroomCatalog(
            terms: [(value: '2026-3', label: '2026-2027-1')],
            campuses: [(value: '04', label: '两江校区')],
            defaultScope: (term: '2026-3', campus: '04'),
          ),
          loadOptions: (_) async => const ClassroomOptions(
            buildings: [(value: '', label: '全部')],
            weeks: [(value: '16', label: '第16周 · 12/14-12/21')],
            periods: [1, 2, 3],
            defaultWeek: 16,
            defaultWeekday: 6,
          ),
          fetch: (filters) async {
            queries.add(filters);
            return const [
              ClassroomRecord(
                name: '示例教室',
                campus: '两江校区',
                building: '一教',
                type: '普通教室',
                seats: 60,
              ),
            ];
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    final submit = find.widgetWithText(FilledButton, '查询空闲教室');
    await tester.ensureVisible(submit);
    expect(tester.widget<FilledButton>(submit).onPressed, isNull);
    for (final label in ['第1节', '第3节']) {
      final chip = find.widgetWithText(FilterChip, label);
      await tester.ensureVisible(chip);
      await tester.pumpAndSettle();
      await tester.tap(chip);
      await tester.pumpAndSettle();
    }
    await tester.ensureVisible(submit);
    await tester.tap(submit);
    await tester.pumpAndSettle();

    expect(queries.single.periods, {1, 3});
    expect(queries.single.week, 16);
    expect(queries.single.weekday, 6);
    expect(find.text('示例教室').hitTestable(), findsOneWidget);
    await tester.ensureVisible(find.text('第3节'));
    expect(
      tester
          .widget<FilterChip>(find.widgetWithText(FilterChip, '第3节'))
          .selected,
      true,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'classroom scope changes immediately and reuses matching options',
    (tester) async {
      const first = (term: '2026-3', campus: '03');
      const old = (term: '2026-12', campus: '03');
      const latest = (term: '2026-12', campus: '04');
      final calls = <ClassroomScope>[];
      final oldOptions = Completer<ClassroomOptions>();
      final latestOptions = Completer<ClassroomOptions>();
      final lateSearch = Completer<List<ClassroomRecord>>();
      ClassroomFilters? submitted;
      var catalogs = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: ClassroomsPage(
            loadCatalog: () async {
              catalogs++;
              return const ClassroomCatalog(
                terms: [
                  (value: '2026-3', label: '第一学期'),
                  (value: '2026-12', label: '第二学期'),
                ],
                campuses: [
                  (value: '03', label: '花溪校区'),
                  (value: '04', label: '两江校区'),
                ],
                defaultScope: first,
              );
            },
            loadOptions: (scope) {
              calls.add(scope);
              return switch (scope) {
                old => oldOptions.future,
                latest => latestOptions.future,
                _ => Future.value(_classroomOptions(1)),
              };
            },
            fetch: (filters) {
              submitted = filters;
              return lateSearch.future;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _chooseClassroomOption(tester, 0, '第二学期');
      expect(find.text('第二学期').hitTestable(), findsOneWidget);
      await _chooseClassroomOption(tester, 1, '两江校区');
      expect(find.text('两江校区').hitTestable(), findsOneWidget);
      expect(calls, [first, old, latest]);

      latestOptions.complete(_classroomOptions(3));
      await tester.pumpAndSettle();
      expect(find.text('第3节'), findsOneWidget);
      oldOptions.complete(_classroomOptions(2));
      await tester.pumpAndSettle();
      expect(find.text('第3节'), findsOneWidget);
      expect(find.text('第2节'), findsNothing);

      await _chooseClassroomOption(tester, 1, '花溪校区');
      expect(find.text('第2节'), findsOneWidget);
      await _chooseClassroomOption(tester, 1, '两江校区');
      expect(find.text('第3节'), findsOneWidget);
      await tester.tap(find.text('第3节'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, '查询空闲教室'));
      await tester.pump();
      expect(submitted?.campus, '04');
      await _chooseClassroomOption(tester, 1, '花溪校区');
      lateSearch.complete(const [
        ClassroomRecord(
          name: '原校区教室',
          campus: '两江校区',
          building: '',
          type: '',
          seats: null,
        ),
      ]);
      await tester.pumpAndSettle();
      expect(find.text('原校区教室'), findsNothing);
      expect(calls, [first, old, latest]);
      expect(catalogs, 1);
    },
  );

  testWidgets(
    'classroom query retries expired options and keeps incompatible filters out',
    (tester) async {
      var now = DateTime.utc(2026, 12, 19);
      var optionLoads = 0;
      final queries = <ClassroomFilters>[];
      await tester.pumpWidget(
        MaterialApp(
          home: ClassroomsPage(
            now: () => now,
            loadCatalog: () async => const ClassroomCatalog(
              terms: [(value: '2026-3', label: '第一学期')],
              campuses: [(value: '03', label: '花溪校区')],
              defaultScope: (term: '2026-3', campus: '03'),
            ),
            loadOptions: (_) async {
              optionLoads++;
              if (optionLoads == 2) throw const FormatException('选项读取失败');
              return _classroomOptions(optionLoads == 1 ? 1 : 2);
            },
            fetch: (filters) async {
              queries.add(filters);
              return [];
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('第1节'));
      await tester.pumpAndSettle();
      now = now.add(const Duration(minutes: 6));
      final query = find.widgetWithText(FilledButton, '查询空闲教室');
      await tester.tap(query);
      await tester.pumpAndSettle();

      expect(optionLoads, 2);
      expect(queries, isEmpty);
      expect(find.text('花溪校区').hitTestable(), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, '重试'));
      await tester.pumpAndSettle();
      expect(optionLoads, 3);
      expect(find.text('第2节'), findsOneWidget);
      expect(tester.widget<FilledButton>(query).onPressed, isNull);
      await tester.tap(find.text('第2节'));
      await tester.pumpAndSettle();
      await tester.tap(query);
      await tester.pumpAndSettle();
      expect(queries.single.periods, {2});
    },
  );
}

ClassroomOptions _classroomOptions(int period) => ClassroomOptions(
  buildings: const [(value: '', label: '全部')],
  weeks: const [(value: '16', label: '第16周')],
  periods: [period],
  defaultWeek: 16,
  defaultWeekday: 6,
);

Future<void> _chooseClassroomOption(
  WidgetTester tester,
  int field,
  String label,
) async {
  await tester.tap(find.byType(DropdownButtonFormField<String>).at(field));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
  await tester.tap(find.text(label).hitTestable().last);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
}
