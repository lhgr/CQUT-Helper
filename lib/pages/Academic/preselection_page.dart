import 'dart:async';

import 'package:cqut_helper/api/jwxt/preselection_api.dart';
import 'package:cqut_helper/manager/academic_query_session.dart';
import 'package:cqut_helper/pages/Login/Login.dart';
import 'package:cqut_helper/theme/app_theme.dart';
import 'package:cqut_helper/utils/diagnostic_operation.dart';
import 'package:cqut_helper/widgets/app_group.dart';
import 'package:material_ui/material_ui.dart';

class PreselectionPage extends StatefulWidget {
  const PreselectionPage({super.key, this.fetch});

  final Future<PreselectionSnapshot> Function()? fetch;

  @override
  State<PreselectionPage> createState() => _PreselectionPageState();
}

class _PreselectionPageState extends State<PreselectionPage> {
  PreselectionSnapshot? _snapshot;
  Object? _error;
  bool _loading = true;
  bool _showSelected = false;
  String _filter = '';

  @override
  void initState() {
    super.initState();
    unawaited(_load(trigger: 'page_opened'));
  }

  Future<void> _load({String trigger = 'manual'}) => traceDiagnosticWork(
    'academic.preselection',
    trigger: trigger,
    body: _loadPreselection,
  );

  Future<void> _loadPreselection(DiagnosticOperation operation) async {
    setState(() {
      _loading = true;
      _error = null;
      _snapshot = null;
    });
    try {
      final snapshot =
          await (widget.fetch?.call() ??
              runAcademicQuery(
                const PreselectionApi().fetch,
                name: 'preselectionRequest',
              ));
      if (mounted) {
        setState(() => _snapshot = snapshot);
        operation.finish(
          'succeeded',
          fields: {
            'available': snapshot.available.length,
            'selected': snapshot.selected.length,
          },
        );
      } else {
        operation.finish('skipped', reason: 'page_disposed');
      }
    } catch (error, stackTrace) {
      operation.finish(
        'failed',
        error: error,
        stackTrace: stackTrace,
        fields: {'error_shown': mounted},
      );
      if (mounted) setState(() => _error = error);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _retry() async {
    if (_error is AcademicQueryAuthenticationException) {
      if (!await requestReauthentication(context) || !mounted) return;
    }
    await _load(trigger: 'manual_retry');
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppTheme.pageAppBar(context, '课程预选'),
    backgroundColor: AppTheme.pageBackground(context),
    body: _buildBody(context),
  );

  Widget _buildBody(BuildContext context) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    final snapshot = _snapshot;
    if (snapshot == null) {
      final message = switch (_error) {
        AcademicQueryAuthenticationException() => '登录凭据已失效，请重新登录。',
        AcademicQueryAccountChangedException() => '查询期间账号已切换，请重新查询。',
        _ => '暂时无法查询课程预选，请稍后重试。',
      };
      return ListView(
        padding: AppTheme.pagePadding,
        children: [
          AppGroup(
            children: [
              AppGroupTile(
                icon: Icons.refresh,
                title: _error is AcademicQueryAuthenticationException
                    ? '重新登录'
                    : '重新查询',
                subtitle: message,
                onTap: _retry,
              ),
            ],
          ),
        ],
      );
    }

    final source = _showSelected ? snapshot.selected : snapshot.available;
    final selectedCodes = snapshot.selected
        .map((course) => course.code)
        .where((code) => code.isNotEmpty)
        .toSet();
    final courses = source.where((course) {
      return '${course.name} ${course.code} ${course.teacher}'
          .toLowerCase()
          .contains(_filter);
    }).toList();
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.builder(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: AppTheme.pagePadding,
        itemCount: courses.isEmpty ? 2 : courses.length + 1,
        itemBuilder: (context, index) {
          if (index == 0) {
            return Padding(
              padding: const EdgeInsets.only(bottom: AppTheme.groupSpacing),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SegmentedButton<bool>(
                    segments: [
                      ButtonSegment(
                        value: false,
                        label: Text('可预选 ${snapshot.available.length}'),
                      ),
                      ButtonSegment(
                        value: true,
                        label: Text('已预选 ${snapshot.selected.length}'),
                      ),
                    ],
                    selected: {_showSelected},
                    onSelectionChanged: (values) =>
                        setState(() => _showSelected = values.single),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '预选记录仅供查看。',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    initialValue: _filter,
                    decoration: const InputDecoration(
                      labelText: '搜索课程或教师',
                      prefixIcon: Icon(Icons.search),
                    ),
                    onChanged: (value) =>
                        setState(() => _filter = value.trim().toLowerCase()),
                  ),
                ],
              ),
            );
          }
          if (courses.isEmpty) {
            return AppGroup(
              children: [
                AppGroupTile(
                  icon: Icons.event_note_outlined,
                  title: _filter.isNotEmpty
                      ? '没有符合条件的课程'
                      : _showSelected
                      ? '暂无已预选课程'
                      : '暂无可预选课程',
                ),
              ],
            );
          }
          final course = courses[index - 1];
          final isSelected =
              !_showSelected &&
              course.code.isNotEmpty &&
              selectedCodes.contains(course.code);
          final subtitle = [
            course.code,
            course.teacher,
            course.category,
            course.nature,
            if (course.credits.isNotEmpty) '${course.credits} 学分',
            if (course.hours.isNotEmpty) '${course.hours} 学时',
            if (course.enrollment.isNotEmpty) '已预选 ${course.enrollment} 人',
            if (course.capacity.isNotEmpty) '人数上限 ${course.capacity}',
          ].where((value) => value.isNotEmpty).join(' · ');
          return Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: AppGroupSurface(
              child: AppGroupTile(
                icon: Icons.menu_book_outlined,
                title: course.name,
                subtitle: subtitle.isEmpty ? null : subtitle,
                trailing: isSelected
                    ? Text(
                        '已预选',
                        style: Theme.of(context).textTheme.labelMedium
                            ?.copyWith(
                              color: Theme.of(context).colorScheme.primary,
                              fontWeight: FontWeight.w600,
                            ),
                      )
                    : null,
              ),
            ),
          );
        },
      ),
    );
  }
}
