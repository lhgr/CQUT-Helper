import 'package:cqut_helper/manager/schedule_customization_manager.dart';
import 'package:cqut_helper/theme/app_theme.dart';
import 'package:cqut_helper/utils/app_logger.dart';
import 'package:cqut_helper/widgets/app_group.dart';
import 'package:material_ui/material_ui.dart';

class HiddenCoursesSheet extends StatefulWidget {
  final String userId;
  final String yearTerm;
  final Future<List<HiddenCourseInfo>> Function()? loadCourses;
  final Future<void> Function(HiddenCourseInfo course)? onRestore;

  const HiddenCoursesSheet({
    super.key,
    required this.userId,
    required this.yearTerm,
    this.loadCourses,
    this.onRestore,
  });

  @override
  State<HiddenCoursesSheet> createState() => _HiddenCoursesSheetState();
}

class _HiddenCoursesSheetState extends State<HiddenCoursesSheet> {
  late Future<List<HiddenCourseInfo>> _courses;
  final Set<String> _restoring = <String>{};

  @override
  void initState() {
    super.initState();
    _reload();
  }

  void _reload() {
    _courses = _loadCourses();
  }

  Future<List<HiddenCourseInfo>> _loadCourses() async {
    try {
      final loader = widget.loadCourses;
      if (loader != null) return await loader();
      return await ScheduleCustomizationManager.instance.hiddenCourses(
        userId: widget.userId,
        yearTerm: widget.yearTerm,
      );
    } catch (error, stackTrace) {
      AppLogger.I.error(
        'HiddenCoursesSheet',
        'Failed to load hidden courses',
        error: error,
        stackTrace: stackTrace,
      );
      rethrow;
    }
  }

  Future<void> _restore(HiddenCourseInfo course) async {
    final key = course.preference.courseKey;
    if (_restoring.contains(key)) return;
    setState(() => _restoring.add(key));
    try {
      final callback = widget.onRestore;
      if (callback != null) {
        await callback(course);
      } else {
        await ScheduleCustomizationManager.instance.saveCoursePreference(
          course.preference.copyWith(hidden: false, updatedAt: DateTime.now()),
        );
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('已恢复“${course.displayName}”'),
          behavior: SnackBarBehavior.floating,
        ),
      );
      setState(_reload);
    } catch (error, stackTrace) {
      AppLogger.I.error(
        'HiddenCoursesSheet',
        'Failed to restore hidden course',
        error: error,
        stackTrace: stackTrace,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('恢复课程失败，请稍后重试。'),
          behavior: SnackBarBehavior.floating,
        ),
      );
      setState(() => _restoring.remove(key));
    }
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.72,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '已隐藏课程',
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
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
              child: FutureBuilder<List<HiddenCourseInfo>>(
                future: _courses,
                builder: (context, snapshot) {
                  if (snapshot.connectionState == ConnectionState.waiting) {
                    return const Center(
                      child: Padding(
                        padding: EdgeInsets.all(32),
                        child: CircularProgressIndicator(),
                      ),
                    );
                  }
                  if (snapshot.hasError) {
                    return Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Text('读取隐藏课程失败，请稍后重试。'),
                            const SizedBox(height: 12),
                            FilledButton(
                              onPressed: () => setState(_reload),
                              child: const Text('重试'),
                            ),
                          ],
                        ),
                      ),
                    );
                  }
                  final courses = snapshot.data ?? const <HiddenCourseInfo>[];
                  if (courses.isEmpty) {
                    return const Center(
                      child: Padding(
                        padding: EdgeInsets.all(32),
                        child: Text('暂无隐藏课程'),
                      ),
                    );
                  }
                  return SingleChildScrollView(
                    padding: AppTheme.pagePadding,
                    child: AppGroup(
                      children: courses.map((course) {
                        final restoring = _restoring.contains(
                          course.preference.courseKey,
                        );
                        final details = [
                          if (course.teacher.isNotEmpty) course.teacher,
                          if (course.location.isNotEmpty) course.location,
                        ].join(' · ');
                        return AppGroupTile(
                          icon: Icons.visibility_off_outlined,
                          title: course.displayName,
                          subtitle: details.isEmpty ? null : details,
                          trailing: TextButton(
                            onPressed: restoring
                                ? null
                                : () => _restore(course),
                            child: Text(restoring ? '恢复中' : '取消隐藏'),
                          ),
                        );
                      }).toList(),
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
}

Future<void> showHiddenCoursesSheet(
  BuildContext context, {
  required String userId,
  required String yearTerm,
}) {
  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    showDragHandle: true,
    isScrollControlled: true,
    backgroundColor: AppTheme.pageBackground(context),
    builder: (_) => HiddenCoursesSheet(userId: userId, yearTerm: yearTerm),
  );
}
