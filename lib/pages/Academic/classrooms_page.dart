import 'dart:async';

import 'package:cqut_helper/api/jwxt/classrooms_api.dart';
import 'package:cqut_helper/api/jwxt/jwxt_query_grid.dart';
import 'package:cqut_helper/manager/academic_query_session.dart';
import 'package:cqut_helper/theme/app_theme.dart';
import 'package:cqut_helper/utils/diagnostic_operation.dart';
import 'package:cqut_helper/widgets/app_group.dart';
import 'package:material_ui/material_ui.dart';

import 'academic_grid_controls.dart';

class ClassroomsPage extends StatefulWidget {
  const ClassroomsPage({
    super.key,
    this.loadCatalog,
    this.loadOptions,
    this.fetch,
    this.now,
  });

  final Future<ClassroomCatalog> Function()? loadCatalog;
  final Future<ClassroomOptions> Function(ClassroomScope scope)? loadOptions;
  final Future<List<ClassroomRecord>> Function(ClassroomFilters filters)? fetch;
  final DateTime Function()? now;

  @override
  State<ClassroomsPage> createState() => _ClassroomsPageState();
}

class _ClassroomsPageState extends State<ClassroomsPage> {
  final _resultKey = GlobalKey();
  static const _optionsTtl = Duration(minutes: 5);
  static const _weekdays = <JwxtQueryOption>[
    (value: '1', label: '星期一'),
    (value: '2', label: '星期二'),
    (value: '3', label: '星期三'),
    (value: '4', label: '星期四'),
    (value: '5', label: '星期五'),
    (value: '6', label: '星期六'),
    (value: '7', label: '星期日'),
  ];

  AcademicQuerySession _runner = AcademicQuerySession(reuseSession: true);
  ClassroomsApi _api = ClassroomsApi();
  ClassroomCatalog? _catalog;
  ClassroomScope? _scope;
  ClassroomOptions? _options;
  final _cache =
      <ClassroomScope, ({ClassroomOptions options, DateTime expiresAt})>{};
  final _pendingOptions = <ClassroomScope, Future<ClassroomOptions?>>{};
  List<ClassroomRecord>? _records;
  String _building = '';
  int? _week;
  int? _weekday;
  Set<int> _selectedPeriods = {};
  int _filterRevision = 0;
  int? _queryRevision;
  Object? _catalogError;
  Object? _optionsError;
  Object? _queryError;

  DateTime get _now => widget.now?.call() ?? DateTime.now();
  bool get _querying => _queryRevision == _filterRevision;

  @override
  void initState() {
    super.initState();
    unawaited(_loadCatalog());
  }

  @override
  void dispose() {
    _runner.close();
    super.dispose();
  }

  Future<void> _loadCatalog() async {
    _runner.close();
    final runner = _runner = AcademicQuerySession(reuseSession: true);
    _api = ClassroomsApi();
    setState(() => _catalogError = null);
    try {
      final catalog =
          await (widget.loadCatalog?.call() ??
              runner.run(_api.loadCatalog, name: 'classroomCatalog'));
      if (!mounted || !identical(runner, _runner)) return;
      setState(() => _catalog = catalog);
      _selectScope(catalog.defaultScope);
    } catch (error) {
      if (mounted && identical(runner, _runner)) {
        setState(() => _catalogError = error);
      }
    }
  }

  void _selectScope(ClassroomScope scope) {
    final previous = _scope;
    if (scope == previous) return;
    final cached = _freshOptions(scope);
    _changeFilter(() {
      _scope = scope;
      _options = null;
      _optionsError = null;
      _building = '';
      if (previous?.term != scope.term) {
        _week = null;
        _weekday = null;
      }
      if (cached != null) _applyOptions(cached);
    });
    if (cached == null) unawaited(_loadOptions(scope));
  }

  ClassroomOptions? _freshOptions(ClassroomScope scope) {
    final cached = _cache[scope];
    return cached != null && _now.isBefore(cached.expiresAt)
        ? cached.options
        : null;
  }

  Future<void> _loadOptions(ClassroomScope scope) async {
    final runner = _runner;
    try {
      final options = await _pendingOptions.putIfAbsent(
        scope,
        () => Future.microtask(() => _requestOptions(runner, scope)),
      );
      if (!mounted || !identical(runner, _runner) || scope != _scope) return;
      if (options == null) {
        // The queued request was skipped while another combination was selected.
        unawaited(_loadOptions(scope));
        return;
      }
      setState(() => _applyOptions(options));
    } on AcademicQueryAccountChangedException catch (error) {
      if (mounted && identical(runner, _runner)) _resetAccount(error);
    } catch (error) {
      if (mounted && identical(runner, _runner) && scope == _scope) {
        setState(() => _optionsError = error);
      }
    }
  }

  Future<ClassroomOptions?> _requestOptions(
    AcademicQuerySession runner,
    ClassroomScope scope,
  ) async {
    try {
      final options =
          await (widget.loadOptions?.call(scope) ??
              runner.run((session) async {
                if (!mounted ||
                    !identical(runner, _runner) ||
                    scope != _scope) {
                  return null;
                }
                return _api.loadOptions(session, scope, now: _now);
              }, name: 'classroomOptions'));
      if (mounted && identical(runner, _runner) && options != null) {
        _cache[scope] = (options: options, expiresAt: _now.add(_optionsTtl));
      }
      return options;
    } finally {
      if (identical(runner, _runner)) _pendingOptions.remove(scope);
    }
  }

  void _applyOptions(ClassroomOptions options) {
    _options = options;
    _optionsError = null;
    _weekday ??= options.defaultWeekday;
    if (!options.buildings.any((building) => building.value == _building)) {
      _building = '';
    }
    if (!options.weeks.any((week) => week.value == '$_week')) {
      _week = options.defaultWeek;
    }
    _selectedPeriods = _selectedPeriods.intersection(options.periods.toSet());
  }

  void _resetAccount(Object error) {
    _runner.close();
    _runner = AcademicQuerySession(reuseSession: true);
    _api = ClassroomsApi();
    setState(() {
      _catalog = null;
      _catalogError = error;
      _scope = null;
      _options = null;
      _cache.clear();
      _pendingOptions.clear();
      _records = null;
      _queryError = null;
      _filterRevision++;
      _selectedPeriods.clear();
    });
  }

  Future<void> _query() => traceDiagnosticWork(
    'academic.classrooms',
    trigger: 'manual',
    body: _queryClassrooms,
  );

  Future<void> _queryClassrooms(DiagnosticOperation operation) async {
    final scope = _scope;
    final options = _options;
    final week = _week;
    if (_querying ||
        scope == null ||
        options == null ||
        week == null ||
        _selectedPeriods.isEmpty) {
      operation.finish(
        'skipped',
        reason: _querying ? 'request_in_flight' : 'filters_incomplete',
      );
      return;
    }
    final runner = _runner;
    final revision = _filterRevision;
    final filters = (
      term: scope.term,
      campus: scope.campus,
      building: _building,
      week: week,
      weekday: _weekday ?? options.defaultWeekday,
      periods: Set<int>.unmodifiable(_selectedPeriods),
    );
    setState(() {
      _queryRevision = revision;
      _records = null;
      _queryError = null;
    });
    try {
      if (_freshOptions(scope) == null) {
        setState(() => _options = null);
        await _loadOptions(scope);
        if (!mounted ||
            revision != _filterRevision ||
            _options == null ||
            _week != filters.week ||
            _building != filters.building ||
            _selectedPeriods.length != filters.periods.length) {
          operation.finish(
            'skipped',
            reason: mounted ? 'selection_changed' : 'page_disposed',
          );
          return;
        }
      }
      final records =
          await (widget.fetch?.call(filters) ??
              runner.run((session) async {
                if (!mounted || revision != _filterRevision) return null;
                return _api.fetch(session, filters);
              }, name: 'classroomRequest'));
      if (!mounted || revision != _filterRevision || records == null) {
        operation.finish(
          'skipped',
          reason: mounted ? 'selection_changed' : 'page_disposed',
        );
        return;
      }
      setState(() => _records = records);
      revealAcademicQueryResult(_resultKey);
      operation.finish('succeeded', fields: {'count': records.length});
    } on AcademicQueryAccountChangedException catch (error) {
      operation.finish('skipped', reason: 'account_changed');
      if (mounted && identical(runner, _runner)) _resetAccount(error);
    } catch (error, stackTrace) {
      operation.finish(
        'failed',
        error: error,
        stackTrace: stackTrace,
        fields: {'error_shown': mounted && revision == _filterRevision},
      );
      if (mounted && revision == _filterRevision) {
        setState(() => _queryError = error);
      }
    } finally {
      if (mounted && _queryRevision == revision) {
        setState(() => _queryRevision = null);
      }
    }
  }

  void _changeFilter(VoidCallback change) => setState(() {
    change();
    _filterRevision++;
    _records = null;
    _queryError = null;
  });

  @override
  Widget build(BuildContext context) {
    final catalog = _catalog;
    final scope = _scope;
    final records = _records;
    return Scaffold(
      backgroundColor: AppTheme.pageBackground(context),
      appBar: AppTheme.pageAppBar(context, '查询空闲教室'),
      body: SafeArea(
        top: false,
        child: CustomScrollView(
          slivers: [
            SliverPadding(
              padding: AppTheme.pagePadding.copyWith(
                bottom: records?.isNotEmpty == true ? 0 : 24,
              ),
              sliver: SliverList.list(
                children: [
                  if (catalog != null && scope != null) ...[
                    _buildFilters(catalog, scope),
                    const SizedBox(height: AppTheme.groupSpacing),
                  ] else if (_catalogError case final error?)
                    AcademicGridError(error: error, onRetry: _loadCatalog)
                  else
                    const LinearProgressIndicator(semanticsLabel: '正在加载筛选条件'),
                  if (_querying && _options != null)
                    const LinearProgressIndicator(semanticsLabel: '正在查询教务系统'),
                  if (_queryError case final error?)
                    AcademicGridError(error: error, onRetry: _query),
                  if (records?.isEmpty == true)
                    AppGroup(
                      key: _resultKey,
                      children: const [
                        AppGroupTile(
                          icon: Icons.meeting_room_outlined,
                          title: '暂无符合条件的空闲教室',
                        ),
                      ],
                    ),
                  if (records != null && records.isNotEmpty)
                    Padding(
                      key: _resultKey,
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Text(
                        '${records.length} 间空闲教室',
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                    ),
                ],
              ),
            ),
            if (records != null && records.isNotEmpty)
              SliverPadding(
                padding: AppTheme.pagePadding.copyWith(top: 0),
                sliver: SliverList.builder(
                  itemCount: records.length,
                  itemBuilder: (context, index) {
                    final record = records[index];
                    final details = [
                      record.campus,
                      record.building,
                      record.type,
                    ].where((part) => part.isNotEmpty).join(' · ');
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: AppGroupSurface(
                        child: AppGroupTile(
                          icon: Icons.meeting_room_outlined,
                          title: record.name,
                          subtitle: details.isEmpty ? null : details,
                          value: record.seats == null
                              ? null
                              : '${record.seats} 座',
                        ),
                      ),
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildFilters(ClassroomCatalog catalog, ClassroomScope scope) {
    final options = _options;
    final localDay = _now.toUtc().add(const Duration(hours: 8)).weekday;
    return AppGroupSurface(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 12,
          children: [
            AcademicQuerySelect(
              label: '学年学期',
              value: scope.term,
              options: catalog.terms,
              onChanged: (term) =>
                  _selectScope((term: term, campus: scope.campus)),
            ),
            AcademicQuerySelect(
              label: '校区',
              value: scope.campus,
              options: catalog.campuses,
              onChanged: (campus) =>
                  _selectScope((term: scope.term, campus: campus)),
            ),
            if (options != null)
              AcademicQuerySelect(
                label: '教学楼',
                value: _building,
                options: options.buildings,
                onChanged: (building) =>
                    _changeFilter(() => _building = building),
              ),
            if (options != null && _week != null)
              AcademicQuerySelect(
                label: '周次',
                value: '$_week',
                options: options.weeks,
                onChanged: (week) =>
                    _changeFilter(() => _week = int.parse(week)),
              ),
            AcademicQuerySelect(
              label: '星期',
              value: '${_weekday ?? localDay}',
              options: _weekdays,
              onChanged: (day) =>
                  _changeFilter(() => _weekday = int.parse(day)),
            ),
            if (_optionsError case final error?)
              AcademicGridError(
                error: error,
                onRetry: () {
                  setState(() => _optionsError = null);
                  unawaited(_loadOptions(scope));
                },
              )
            else if (options == null)
              const LinearProgressIndicator(semanticsLabel: '正在加载教学楼、周次和节次')
            else if (_week == null || options.periods.isEmpty)
              const Text('该学期和校区暂无可查询的周次或节次')
            else ...[
              const Text('节次（可多选）'),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  for (final period in options.periods)
                    FilterChip(
                      label: Text('第$period节'),
                      selected: _selectedPeriods.contains(period),
                      onSelected: (selected) => _changeFilter(() {
                        if (selected) {
                          _selectedPeriods.add(period);
                        } else {
                          _selectedPeriods.remove(period);
                        }
                      }),
                    ),
                ],
              ),
            ],
            FilledButton.icon(
              onPressed:
                  _querying ||
                      options == null ||
                      _week == null ||
                      _selectedPeriods.isEmpty
                  ? null
                  : _query,
              icon: const Icon(Icons.search),
              label: const Text('查询空闲教室'),
            ),
          ],
        ),
      ),
    );
  }
}
