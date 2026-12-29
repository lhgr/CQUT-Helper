import 'dart:async';

import 'package:cqut_helper/api/jwxt/grades_api.dart';
import 'package:cqut_helper/manager/academic_query_session.dart';
import 'package:cqut_helper/theme/app_theme.dart';
import 'package:cqut_helper/utils/app_logger.dart';
import 'package:cqut_helper/widgets/app_group.dart';
import 'package:material_ui/material_ui.dart';

import 'academic_grid_controls.dart';

class GradesPage extends StatefulWidget {
  const GradesPage({super.key, this.fetch});

  final Future<GradesResult> Function(GradeFilters filters)? fetch;

  @override
  State<GradesPage> createState() => _GradesPageState();
}

class _GradesPageState extends State<GradesPage> {
  final _searchController = TextEditingController();
  final _results = <GradeFilters, GradesResult>{};
  GradesResult? _result;
  GradeFilters? _resultScope;
  GradeFilters? _activeScope;
  String _courseTrack = '';
  String _year = '';
  String _term = '';
  bool _latestScope = true;
  String _search = '';
  int _requestGeneration = 0;
  bool _loading = true;
  Object? _error;

  @override
  void initState() {
    super.initState();
    unawaited(
      _loadScope(_year, _term, '', latest: true, trigger: 'page_opened'),
    );
  }

  @override
  void dispose() {
    _requestGeneration++;
    _searchController.dispose();
    super.dispose();
  }

  Future<GradesResult> _fetch(
    String year,
    String term,
    String courseTrack, {
    required bool latest,
  }) {
    final filters = (year: year, term: term, courseTrack: courseTrack);
    return widget.fetch?.call(filters) ??
        runAcademicQuery(
          (session) => const GradesApi().fetch(
            session,
            filters: filters,
            latest: latest,
          ),
          name: 'gradesRequest',
        );
  }

  Future<void> _loadScope(
    String year,
    String term,
    String courseTrack, {
    bool latest = false,
    bool force = false,
    String trigger = 'filters_changed',
  }) => AppLogger.I.operation(
    'academic.grades',
    trigger: trigger,
    fields: {'latest': latest, 'forced': force},
    body: (operation) =>
        _loadGrades(year, term, courseTrack, latest, force, operation),
  );

  Future<void> _loadGrades(
    String year,
    String term,
    String courseTrack,
    bool latest,
    bool force,
    DiagnosticOperation operation,
  ) async {
    final generation = ++_requestGeneration;
    final filters = (year: year, term: term, courseTrack: courseTrack);
    final cacheKey = filters;
    final cached = force ? null : _results[cacheKey];
    setState(() {
      _courseTrack = courseTrack;
      _year = year;
      _term = term;
      _latestScope = latest;
      _activeScope = cacheKey;
      _loading = cached == null;
      _error = null;
      if (cached != null) {
        _result = cached;
        _resultScope = cacheKey;
      }
    });
    if (cached != null) {
      operation.finish(
        'succeeded',
        reason: 'cache_hit',
        fields: {'source': 'memory', 'count': cached.records.length},
      );
      return;
    }

    try {
      final result = await _fetch(year, term, courseTrack, latest: latest);
      if (!mounted || generation != _requestGeneration) {
        operation.finish(
          'skipped',
          reason: mounted ? 'selection_changed' : 'page_disposed',
        );
        return;
      }
      final effectiveFilters = (
        year: result.selectedYear.isEmpty ? year : result.selectedYear,
        term: result.selectedTerm.isEmpty ? term : result.selectedTerm,
        courseTrack: courseTrack,
      );
      _results[effectiveFilters] = result;
      setState(() {
        _result = result;
        _resultScope = effectiveFilters;
        _activeScope = effectiveFilters;
        if (latest) {
          _year = effectiveFilters.year;
          _term = effectiveFilters.term;
        }
        _error = null;
      });
      operation.finish(
        'succeeded',
        fields: {'source': 'network', 'count': result.records.length},
      );
    } catch (error, stackTrace) {
      operation.finish(
        'failed',
        error: error,
        stackTrace: stackTrace,
        fields: {'error_shown': mounted && generation == _requestGeneration},
      );
      if (!mounted || generation != _requestGeneration) return;
      setState(() => _error = error);
    } finally {
      if (mounted && generation == _requestGeneration) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _refresh() {
    _results.clear();
    return _loadScope(
      _year,
      _term,
      _courseTrack,
      latest: _latestScope,
      force: true,
      trigger: 'manual',
    );
  }

  Future<void> _chooseLocalFilter({required bool chooseYear}) async {
    final result = _result;
    if (result == null) return;
    final options = chooseYear ? _yearOptions(result) : _termOptions(result);
    final selected = chooseYear ? _year : _term;
    final next = await _showChoiceSheet(
      chooseYear ? '学年' : '学期',
      options,
      selected,
    );
    if (!mounted || next == null) return;
    await _loadScope(
      chooseYear ? next : _year,
      chooseYear ? _term : next,
      _courseTrack,
    );
  }

  Future<void> _chooseCourseTrack() async {
    final result = _result;
    if (result == null) return;
    final options = result.courseTracks
        .map((option) => (value: option.value, label: option.label))
        .toList();
    final next = await _showChoiceSheet('课程标记', options, _courseTrack);
    if (next == null || !mounted || next == _courseTrack) return;
    await _loadScope(_year, _term, next, latest: _latestScope);
  }

  Future<String?> _showChoiceSheet(
    String title,
    List<({String value, String label})> options,
    String selected,
  ) => showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    builder: (context) => SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          20,
          20,
          20,
          20 + MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 12),
            Flexible(
              child: SingleChildScrollView(
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final option in options)
                      ChoiceChip(
                        label: Text(option.label),
                        selected: option.value == selected,
                        onSelected: (_) => Navigator.pop(context, option.value),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );

  List<({String value, String label})> _yearOptions(GradesResult result) {
    return [
      (value: '', label: '全部学年'),
      for (final option in result.years.where(
        (option) => option.value.isNotEmpty,
      ))
        (value: option.value, label: option.label),
    ];
  }

  List<({String value, String label})> _termOptions(GradesResult result) {
    return [
      (value: '', label: '全部学期'),
      for (final option in result.terms.where(
        (option) => option.value.isNotEmpty,
      ))
        (value: option.value, label: option.label),
    ];
  }

  String _termLabel(
    GradeRecord record,
    List<({String value, String label})> options,
  ) {
    final recordLabel = _normalizeTerm(record.term);
    for (final option in options) {
      if (option.value.isNotEmpty &&
          _normalizeTerm(option.label) == recordLabel) {
        return option.label;
      }
    }
    return record.term;
  }

  static String _normalizeTerm(String value) => value
      .replaceAll(RegExp(r'[第学期\s]'), '')
      .replaceAll('一', '1')
      .replaceAll('二', '2')
      .replaceAll('三', '3')
      .replaceAll('四', '4')
      .replaceAll('五', '5');

  static int _termOrder(
    String term,
    List<({String value, String label})> options,
  ) {
    final normalized = _normalizeTerm(term);
    final number = int.tryParse(normalized);
    if (number != null) return number;
    for (var index = 0; index < options.length; index++) {
      if (options[index].value.isNotEmpty &&
          _normalizeTerm(options[index].label) == normalized) {
        return index;
      }
    }
    return -1;
  }

  static int _yearOrder(String value) =>
      int.tryParse(RegExp(r'\d{4}').firstMatch(value)?.group(0) ?? '') ?? -1;

  List<GradeRecord> _visibleRecords(GradesResult result) {
    final query = _search.trim().toLowerCase();
    final indexed = result.records.indexed.where((entry) {
      final record = entry.$2;
      if (query.isNotEmpty &&
          !record.courseName.toLowerCase().contains(query)) {
        return false;
      }
      return true;
    }).toList();
    indexed.sort((a, b) {
      final first = a.$2;
      final second = b.$2;
      final year = _yearOrder(second.academicYear)
          .compareTo(_yearOrder(first.academicYear));
      if (year != 0) return year;
      final term = _termOrder(
        _termLabel(second, result.terms),
        result.terms,
      ).compareTo(_termOrder(_termLabel(first, result.terms), result.terms));
      return term != 0 ? term : a.$1.compareTo(b.$1);
    });
    return indexed.map((entry) => entry.$2).toList();
  }

  Future<void> _clearFilters() async {
    _searchController.clear();
    setState(() {
      _search = '';
      _year = '';
      _term = '';
      _latestScope = false;
    });
    await _loadScope('', '', _courseTrack);
  }

  String _yearChipLabel() {
    if (_year.isEmpty) return '全部学年';
    final options = _result?.years.where((item) => item.value == _year);
    return '学年 ${options != null && options.isNotEmpty ? options.first.label : _year}';
  }

  String _termChipLabel() {
    if (_term.isEmpty) return '全部学期';
    final options = _result?.terms.where((item) => item.value == _term);
    return '学期 ${options != null && options.isNotEmpty ? options.first.label : _term}';
  }

  String _trackChipLabel(GradesResult result) {
    final match = result.courseTracks.where(
      (option) => option.value == _courseTrack,
    );
    if (match.isEmpty || match.first.label == '全部') return '课程标记';
    return '课程标记 ${match.first.label}';
  }

  @override
  Widget build(BuildContext context) {
    final metadata = _result;
    final result = _resultScope == _activeScope ? metadata : null;
    final records = result == null
        ? const <GradeRecord>[]
        : _visibleRecords(result);
    final grouped = <(String, String), List<GradeRecord>>{};
    if (result != null) {
      for (final record in records) {
        final year = record.academicYear.trim();
        final term = _termLabel(record, result.terms);
        (grouped[(year, term)] ??= []).add(record);
      }
    }
    return Scaffold(
      backgroundColor: AppTheme.pageBackground(context),
      appBar: AppTheme.pageAppBar(
        context,
        '成绩查询',
        actions: [
          IconButton(
            tooltip: '刷新成绩',
            onPressed: _loading ? null : _refresh,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: RefreshIndicator(
          onRefresh: _refresh,
          child: ListView(
            key: const PageStorageKey('grades-list'),
            physics: const AlwaysScrollableScrollPhysics(),
            padding: AppTheme.pagePadding,
            children: [
              if (metadata != null) ...[
                TextField(
                  controller: _searchController,
                  onChanged: (value) => setState(() => _search = value),
                  textInputAction: TextInputAction.search,
                  decoration: InputDecoration(
                    prefixIcon: const Icon(Icons.search),
                    hintText: '搜索课程名称',
                    suffixIcon: _search.isEmpty
                        ? null
                        : IconButton(
                            tooltip: '清除搜索',
                            onPressed: () => setState(() {
                              _searchController.clear();
                              _search = '';
                            }),
                            icon: const Icon(Icons.clear),
                          ),
                  ),
                ),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    _FilterButton(
                      label: _yearChipLabel(),
                      selected: _year.isNotEmpty,
                      onPressed: () => _chooseLocalFilter(chooseYear: true),
                    ),
                    _FilterButton(
                      label: _termChipLabel(),
                      selected: _term.isNotEmpty,
                      onPressed: () => _chooseLocalFilter(chooseYear: false),
                    ),
                    _FilterButton(
                      label: _trackChipLabel(metadata),
                      selected: _courseTrack.isNotEmpty,
                      onPressed: _loading ? null : _chooseCourseTrack,
                    ),
                  ],
                ),
                if (_loading) const LinearProgressIndicator(),
                if (_error case final error?) ...[
                  const SizedBox(height: 8),
                  AcademicGridError(error: error, onRetry: _refresh),
                ],
                if (result == null && _error == null)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 32),
                    child: Center(child: CircularProgressIndicator()),
                  )
                else if (result != null) ...[
                  const SizedBox(height: 12),
                  if (records.isEmpty)
                    _EmptyGrades(
                      hasSourceRecords: result.records.isNotEmpty,
                      hasFilters:
                          _year.isNotEmpty ||
                          _term.isNotEmpty ||
                          _search.trim().isNotEmpty ||
                          _courseTrack.isNotEmpty,
                      loading: _loading,
                      onClear: _clearFilters,
                      onRefresh: _refresh,
                    )
                  else ...[
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Text(
                        '${records.length} 条成绩',
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                    ),
                    for (final MapEntry(key: (year, term), value: termRecords)
                        in grouped.entries) ...[
                      AppGroup(
                        title: [
                          if (year.isNotEmpty) year,
                          if (term.isNotEmpty) term,
                        ].join(' '),
                        caption: '${termRecords.length} 门',
                        children: [
                          for (final record in termRecords) _GradeTile(record),
                        ],
                      ),
                      const SizedBox(height: AppTheme.groupSpacing),
                    ],
                  ],
                ],
              ] else if (_error case final error?) ...[
                AcademicGridError(error: error, onRetry: _refresh),
              ] else ...[
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 32),
                  child: Center(child: CircularProgressIndicator()),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _FilterButton extends StatelessWidget {
  const _FilterButton({
    required this.label,
    required this.selected,
    this.onPressed,
  });

  final String label;
  final bool selected;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => OutlinedButton.icon(
    onPressed: onPressed,
    icon: const Icon(Icons.expand_more_rounded, size: 18),
    label: Text(label),
    style: OutlinedButton.styleFrom(
      minimumSize: const Size(0, 48),
      padding: const EdgeInsets.symmetric(horizontal: 10),
      visualDensity: VisualDensity.compact,
      side: BorderSide(
        color: selected
            ? Theme.of(context).colorScheme.primary
            : Theme.of(context).colorScheme.outlineVariant,
      ),
    ),
  );
}

class _EmptyGrades extends StatelessWidget {
  const _EmptyGrades({
    required this.hasSourceRecords,
    required this.hasFilters,
    required this.loading,
    required this.onClear,
    required this.onRefresh,
  });

  final bool hasSourceRecords;
  final bool hasFilters;
  final bool loading;
  final VoidCallback onClear;
  final VoidCallback onRefresh;

  @override
  Widget build(BuildContext context) => AppGroupSurface(
    child: Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        children: [
          Text(hasSourceRecords ? '没有符合条件的成绩' : '暂无成绩'),
          if (hasFilters)
            TextButton.icon(
              onPressed: onClear,
              icon: const Icon(Icons.filter_alt_off_outlined),
              label: const Text('清除筛选'),
            )
          else
            TextButton.icon(
              onPressed: loading ? null : onRefresh,
              icon: const Icon(Icons.refresh),
              label: const Text('刷新'),
            ),
        ],
      ),
    ),
  );
}

class _GradeTile extends StatelessWidget {
  const _GradeTile(this.record);

  final GradeRecord record;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final details = [
      if (record.credits.isNotEmpty) '${record.credits} 学分',
      if (record.gradePoint.isNotEmpty) '绩点 ${record.gradePoint}',
      if (record.courseType.isNotEmpty) record.courseType,
      if (record.examType.isNotEmpty) record.examType,
    ];
    final score = record.grade.isEmpty ? '待公布' : record.grade;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  record.courseName,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (details.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    details.join(' · '),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 12),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 88),
            child: Text(
              score,
              textAlign: TextAlign.end,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.titleLarge?.copyWith(
                color: colors.primary,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
