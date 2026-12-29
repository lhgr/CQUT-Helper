import 'dart:async';

import 'package:cqut_helper/manager/exam_repository.dart';
import 'package:cqut_helper/model/exam_model.dart';
import 'package:cqut_helper/pages/Login/Login.dart';
import 'package:cqut_helper/pages/Settings/query_service_settings_page.dart';
import 'package:cqut_helper/theme/app_theme.dart';
import 'package:cqut_helper/widgets/app_group.dart';
import 'package:material_ui/material_ui.dart';

Future<void> showExamDetails(BuildContext context, ExamRecord exam) {
  final media = MediaQuery.of(context);
  final availableHeight =
      media.size.height -
      media.padding.top -
      media.padding.bottom -
      media.viewInsets.bottom;
  return showModalBottomSheet<void>(
    context: context,
    useSafeArea: true,
    isScrollControlled: true,
    constraints: BoxConstraints(
      maxWidth: 640,
      maxHeight: availableHeight.clamp(0.0, double.infinity) * 0.8,
    ),
    builder: (context) => Padding(
      padding: EdgeInsets.only(bottom: media.padding.bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(16, 0, 8, 8),
            child: Row(
              children: [
                Expanded(
                  child: Text('考试详情', style: AppTheme.pageTitleStyle(context)),
                ),
                IconButton(
                  tooltip: '关闭',
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
          ),
          Flexible(
            child: SingleChildScrollView(
              padding: AppTheme.pagePadding,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    exam.courseName,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  const SizedBox(height: AppTheme.groupSpacing),
                  AppGroup(
                    children: [
                      AppGroupTile(
                        icon: Icons.schedule_outlined,
                        iconColor: Colors.deepPurple,
                        title: '考试时间',
                        subtitle: exam.timeText.trim().isEmpty
                            ? '待公布'
                            : exam.timeText,
                      ),
                      AppGroupTile(
                        icon: Icons.location_on_outlined,
                        title: '考试地点',
                        subtitle: exam.location.isEmpty ? '待公布' : exam.location,
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

class ExamsPage extends StatefulWidget {
  const ExamsPage({super.key, this.repository, this.initialExamKey});
  final ExamRepository? repository;
  final String? initialExamKey;
  @override
  State<ExamsPage> createState() => _ExamsPageState();
}

class _ExamsPageState extends State<ExamsPage> with WidgetsBindingObserver {
  late final ExamRepository _repository =
      widget.repository ?? ExamRepository.instance;
  bool _loading = true;
  bool _openedInitial = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_load());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        (ModalRoute.isCurrentOf(context) ?? false)) {
      unawaited(_repository.refresh(trigger: 'app_resumed'));
    }
  }

  Future<void> _load() async {
    await _repository.load();
    if (!mounted) return;
    if (!_repository.enabled || _repository.snapshot != null) {
      setState(() => _loading = false);
      _openInitial();
    }
    if (!_repository.enabled) return;
    await _repository.refresh(trigger: 'page_opened');
    if (!mounted) return;
    setState(() => _loading = false);
    _openInitial();
  }

  void _openInitial() {
    if (_openedInitial || widget.initialExamKey == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _openedInitial || !_repository.enabled) return;
      for (final exam in _repository.exams) {
        if (exam.key != widget.initialExamKey) continue;
        _openedInitial = true;
        showExamDetails(context, exam);
        break;
      }
    });
  }

  Future<void> _openQueryServiceSettings() async {
    await openQueryServiceFeature(context, QueryServiceFeature.exams);
    if (mounted) await _load();
  }

  Future<void> _refresh() async {
    if (_repository.requiresReauthentication) {
      if (!await requestReauthentication(context) || !mounted) return;
    }
    await _repository.refresh(force: true, trigger: 'manual');
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: AppTheme.pageBackground(context),
    appBar: AppTheme.pageAppBar(context, '考试安排'),
    body: ListenableBuilder(
      listenable: _repository,
      builder: (context, _) {
        if (_loading) return const Center(child: CircularProgressIndicator());
        if (!_repository.enabled) {
          return ListView(
            padding: AppTheme.pagePadding,
            children: [
              AppGroup(
                children: [
                  AppGroupTile(
                    icon: Icons.school_outlined,
                    iconColor: Colors.cyan,
                    title: '前往教务查询',
                    subtitle: '请在教务查询中开启考试安排。',
                    onTap: _openQueryServiceSettings,
                  ),
                ],
              ),
            ],
          );
        }
        final exams = [..._repository.exams]
          ..sort((a, b) {
            if (a.startAt == null) {
              return b.startAt == null
                  ? a.courseName.compareTo(b.courseName)
                  : 1;
            }
            if (b.startAt == null) return -1;
            return a.startAt!.compareTo(b.startAt!);
          });
        return RefreshIndicator(
          onRefresh: _refresh,
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: AppTheme.pagePadding,
            children: [
              if (_repository.refreshing) ...[
                const LinearProgressIndicator(),
                const SizedBox(height: AppTheme.groupSpacing),
              ],
              if (_repository.error != null) ...[
                AppGroupSurface(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          _repository.requiresReauthentication
                              ? '请重新登录后更新考试安排'
                              : '考试更新失败，请检查网络后重试',
                        ),
                        if (_repository.snapshot != null) ...[
                          const SizedBox(height: 8),
                          Text(
                            '正在显示已保存的考试安排',
                            style: Theme.of(context).textTheme.bodySmall
                                ?.copyWith(
                                  color: Theme.of(context)
                                      .colorScheme
                                      .onSurfaceVariant,
                                ),
                          ),
                        ],
                        Align(
                          alignment: Alignment.centerRight,
                          child: TextButton(
                            onPressed: _repository.refreshing ? null : _refresh,
                            child: Text(
                              _repository.requiresReauthentication
                                  ? '重新登录'
                                  : '重试',
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: AppTheme.groupSpacing),
              ],
              if (exams.isNotEmpty ||
                  (!_repository.refreshing && _repository.error == null))
                AppGroup(
                  title: _repository.snapshot == null
                      ? null
                      : '更新于 ${_time(_repository.snapshot!.fetchedAt)}',
                  children: exams.isEmpty
                      ? const [
                          AppGroupTile(
                            icon: Icons.event_available_outlined,
                            title: '暂无考试安排',
                          ),
                        ]
                      : [for (final exam in exams) _ExamSummary(exam: exam)],
                ),
            ],
          ),
        );
      },
    ),
  );

  String _time(DateTime value) {
    final date = value.toLocal();
    return '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')} ${date.hour.toString().padLeft(2, '0')}:${date.minute.toString().padLeft(2, '0')}';
  }
}

class _ExamSummary extends StatelessWidget {
  const _ExamSummary({required this.exam});

  final ExamRecord exam;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return InkWell(
      onTap: () => showExamDetails(context, exam),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              exam.courseName,
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 5),
            Text(
              exam.timeText.trim().isEmpty ? '考试时间待公布' : exam.timeText,
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: 3),
            Text(
              exam.location.isEmpty ? '考试地点待公布' : exam.location,
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
