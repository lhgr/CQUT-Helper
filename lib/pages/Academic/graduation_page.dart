import 'package:cqut_helper/api/jwxt/graduation_api.dart';
import 'package:cqut_helper/manager/academic_query_session.dart';
import 'package:cqut_helper/pages/Login/Login.dart';
import 'package:cqut_helper/theme/app_theme.dart';
import 'package:cqut_helper/widgets/app_group.dart';
import 'package:material_ui/material_ui.dart';

class GraduationPage extends StatefulWidget {
  const GraduationPage({super.key, this.fetch, this.fetchCourses});

  final Future<GraduationSnapshot> Function()? fetch;
  final Future<List<GraduationCourse>> Function(GraduationRequirement)?
  fetchCourses;

  @override
  State<GraduationPage> createState() => _GraduationPageState();
}

class _GraduationPageState extends State<GraduationPage> {
  late Future<GraduationSnapshot> _result = _query();

  Future<GraduationSnapshot> _query() =>
      widget.fetch?.call() ??
      runAcademicQuery(const GraduationApi().fetch, name: 'graduation');

  Future<void> _refresh() async {
    setState(() => _result = _query());
    try {
      await _result;
    } on Object {
      // FutureBuilder displays the query error.
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: AppTheme.pageBackground(context),
    appBar: AppTheme.pageAppBar(context, '学业情况'),
    body: FutureBuilder<GraduationSnapshot>(
      future: _result,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(child: CircularProgressIndicator());
        }
        final result = snapshot.data;
        if (result == null) {
          return _GraduationError(error: snapshot.error, retry: _refresh);
        }
        final children = <String, List<GraduationRequirement>>{};
        for (final requirement in result.requirements.skip(1)) {
          children.putIfAbsent(requirement.parentId, () => []).add(requirement);
        }
        final sections = [...?children[result.plan.id], ...?children['']];
        return RefreshIndicator(
          onRefresh: _refresh,
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: AppTheme.pagePadding,
            children: [
              AppGroupSurface(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        result.plan.title,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      const SizedBox(height: 6),
                      Text(
                        _creditLabel(result.plan),
                        style: Theme.of(context).textTheme.headlineSmall,
                      ),
                      if (result.plan.progress case final progress?) ...[
                        const SizedBox(height: 12),
                        LinearProgressIndicator(value: progress),
                      ],
                      const SizedBox(height: 6),
                      Text('平均学分绩点 ${result.averageCreditGpa ?? '暂未获取'}'),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: AppTheme.groupSpacing),
              AppGroup(
                title: '学分要求',
                children: [
                  for (final section in sections)
                    _RequirementTile(
                      requirement: section,
                      children: children,
                      fetchCourses: widget.fetchCourses,
                    ),
                ],
              ),
            ],
          ),
        );
      },
    ),
  );
}

class _RequirementTile extends StatelessWidget {
  const _RequirementTile({
    required this.requirement,
    required this.children,
    this.fetchCourses,
  });

  final GraduationRequirement requirement;
  final Map<String, List<GraduationRequirement>> children;
  final Future<List<GraduationCourse>> Function(GraduationRequirement)?
  fetchCourses;

  @override
  Widget build(BuildContext context) {
    final items = children[requirement.id];
    final progress = requirement.progress;
    final label = _creditLabel(requirement);
    final tile = items != null
        ? ExpansionTile(
            title: Text(requirement.title),
            subtitle: label.isEmpty ? null : Text(label),
            childrenPadding: const EdgeInsetsDirectional.only(start: 12),
            children: [
              for (final child in items)
                _RequirementTile(
                  requirement: child,
                  children: children,
                  fetchCourses: fetchCourses,
                ),
            ],
          )
        : AppGroupTile(
            icon: progress == 1
                ? Icons.task_alt_outlined
                : Icons.menu_book_outlined,
            title: requirement.title,
            subtitle: label.isEmpty ? null : label,
            onTap: requirement.isCourseGroup
                ? () => Navigator.of(context).push<void>(
                    MaterialPageRoute<void>(
                      builder: (_) => _GraduationCoursesPage(
                        requirement: requirement,
                        fetch: fetchCourses,
                      ),
                    ),
                  )
                : null,
          );
    if (progress == null || items != null) return tile;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        tile,
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(58, 3, 16, 9),
          child: LinearProgressIndicator(value: progress),
        ),
      ],
    );
  }
}

class _GraduationCoursesPage extends StatefulWidget {
  const _GraduationCoursesPage({required this.requirement, this.fetch});

  final GraduationRequirement requirement;
  final Future<List<GraduationCourse>> Function(GraduationRequirement)? fetch;

  @override
  State<_GraduationCoursesPage> createState() => _GraduationCoursesPageState();
}

class _GraduationCoursesPageState extends State<_GraduationCoursesPage> {
  late Future<List<GraduationCourse>> _result = _query();

  Future<List<GraduationCourse>> _query() =>
      widget.fetch?.call(widget.requirement) ??
      runAcademicQuery(
        (session) =>
            const GraduationApi().fetchCourses(session, widget.requirement),
        name: 'graduationCourses',
      );

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: AppTheme.pageBackground(context),
    appBar: AppTheme.pageAppBar(context, widget.requirement.title),
    body: FutureBuilder<List<GraduationCourse>>(
      future: _result,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(child: CircularProgressIndicator());
        }
        final courses = snapshot.data;
        if (courses == null) {
          return _GraduationError(
            error: snapshot.error,
            retry: () async => setState(() => _result = _query()),
          );
        }
        return ListView(
          padding: AppTheme.pagePadding,
          children: [
            AppGroup(
              title: '课程明细',
              caption: _creditLabel(widget.requirement),
              children: [
                if (courses.isEmpty)
                  const AppGroupTile(
                    icon: Icons.menu_book_outlined,
                    title: '暂无课程明细',
                  ),
                for (final course in courses)
                  AppGroupTile(
                    icon: Icons.menu_book_outlined,
                    title: course.title,
                    subtitle: [
                      if (course.code.isNotEmpty) course.code,
                      if (course.credits.isNotEmpty) '${course.credits} 学分',
                      if (course.status.isNotEmpty) course.status,
                      if (course.grade.isNotEmpty) '最高成绩 ${course.grade}',
                    ].join(' · '),
                  ),
              ],
            ),
          ],
        );
      },
    ),
  );
}

class _GraduationError extends StatelessWidget {
  const _GraduationError({required this.error, required this.retry});

  final Object? error;
  final Future<void> Function() retry;

  @override
  Widget build(BuildContext context) {
    final needsLogin = error is AcademicQueryAuthenticationException;
    return ListView(
      padding: AppTheme.pagePadding,
      children: [
        AppGroup(
          children: [
            AppGroupTile(
              icon: Icons.refresh,
              title: needsLogin ? '重新登录' : '重新查询',
              subtitle: switch (error) {
                AcademicQueryAuthenticationException() => '登录凭据已失效，请重新登录。',
                AcademicQueryAccountChangedException() => '查询期间账号已切换，请重新查询。',
                _ => '暂时无法查询学业情况，请稍后重试。',
              },
              onTap: () async {
                if (needsLogin &&
                    (!await requestReauthentication(context) ||
                        !context.mounted)) {
                  return;
                }
                await retry();
              },
            ),
          ],
        ),
      ],
    );
  }
}

String _creditLabel(GraduationRequirement requirement) {
  final required = requirement.requiredCredits;
  final earned = requirement.earnedCredits;
  return [
    if (earned != null) '已获 ${_formatCredit(earned)} 学分',
    if (required != null && required > 0) '要求 ${_formatCredit(required)} 学分',
  ].join(' · ');
}

String _formatCredit(double value) =>
    value == value.truncate() ? value.toStringAsFixed(0) : value.toString();
