import 'package:cqut_helper/model/course_preference_model.dart';
import 'package:cqut_helper/pages/ClassSchedule/widgets/unsaved_schedule_changes_dialog.dart';
import 'package:cqut_helper/theme/schedule_course_card_theme.dart';
import 'package:cqut_helper/utils/app_logger.dart';
import 'package:cqut_helper/widgets/app_select_field.dart';
import 'package:material_ui/material_ui.dart';

Future<CoursePreference?> showCoursePreferenceEditor(
  BuildContext context, {
  required String userId,
  required String yearTerm,
  required String courseKey,
  required String currentName,
  required String currentTeacher,
  required String currentLocation,
  required CoursePreference? initial,
  required Future<void> Function(CoursePreference) onSave,
}) {
  return showModalBottomSheet<CoursePreference>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    // The stock sheet directly pops during a drag. Route all exit gestures
    // through the same dismissal check used by the modal barrier and back.
    enableDrag: false,
    showDragHandle: false,
    builder: (_) => _CoursePreferenceEditorSheet(
      userId: userId,
      yearTerm: yearTerm,
      courseKey: courseKey,
      currentName: currentName,
      currentTeacher: currentTeacher,
      currentLocation: currentLocation,
      initial: initial,
      onSave: onSave,
    ),
  );
}

class _CoursePreferenceEditorSheet extends StatefulWidget {
  final String userId;
  final String yearTerm;
  final String courseKey;
  final String currentName;
  final String currentTeacher;
  final String currentLocation;
  final CoursePreference? initial;
  final Future<void> Function(CoursePreference) onSave;

  const _CoursePreferenceEditorSheet({
    required this.userId,
    required this.yearTerm,
    required this.courseKey,
    required this.currentName,
    required this.currentTeacher,
    required this.currentLocation,
    required this.initial,
    required this.onSave,
  });

  @override
  State<_CoursePreferenceEditorSheet> createState() =>
      _CoursePreferenceEditorSheetState();
}

class _CoursePreferenceEditorSheetState
    extends State<_CoursePreferenceEditorSheet> {
  late final TextEditingController _name;
  late final TextEditingController _teacher;
  late final TextEditingController _location;
  late final TextEditingController _note;
  late bool _hidden;
  int? _reminder;
  int? _color;
  bool _saving = false;
  bool _confirmingExit = false;
  String? _saveError;
  double _headerDrag = 0;
  double _scrollOvershoot = 0;

  @override
  void initState() {
    super.initState();
    final initial = widget.initial;
    _name = TextEditingController(
      text: initial?.displayName ?? widget.currentName,
    );
    _teacher = TextEditingController(
      text: initial?.teacher ?? widget.currentTeacher,
    );
    _location = TextEditingController(
      text: initial?.location ?? widget.currentLocation,
    );
    _note = TextEditingController(text: initial?.note ?? '');
    _hidden = initial?.hidden ?? false;
    _reminder = initial?.reminderMinutes;
    _color = initial?.colorIndex;
  }

  @override
  void dispose() {
    _name.dispose();
    _teacher.dispose();
    _location.dispose();
    _note.dispose();
    super.dispose();
  }

  String? _overrideValue(
    String value,
    String currentValue,
    String? initialOverride,
  ) {
    final normalized = value.trim();
    if (normalized.isEmpty) return null;
    final initialNormalized = (initialOverride ?? '').trim();
    final displayedInitial = initialNormalized.isNotEmpty
        ? initialNormalized
        : currentValue.trim();
    if (normalized == displayedInitial) {
      return initialNormalized.isEmpty ? null : initialNormalized;
    }
    return normalized;
  }

  bool _hasEffectiveChanges(CoursePreference value) {
    final initial = widget.initial;
    String? override(String? text) {
      final trimmed = text?.trim();
      return trimmed == '' ? null : trimmed;
    }

    return value.displayName != override(initial?.displayName) ||
        value.teacher != override(initial?.teacher) ||
        value.location != override(initial?.location) ||
        value.note != (initial?.note ?? '').trim() ||
        value.hidden != (initial?.hidden ?? false) ||
        value.reminderMinutes != initial?.reminderMinutes ||
        value.colorIndex != initial?.colorIndex;
  }

  CoursePreference get _draft => CoursePreference(
    userId: widget.userId,
    yearTerm: widget.yearTerm,
    courseKey: widget.courseKey,
    displayName: _overrideValue(
      _name.text,
      widget.currentName,
      widget.initial?.displayName,
    ),
    teacher: _overrideValue(
      _teacher.text,
      widget.currentTeacher,
      widget.initial?.teacher,
    ),
    location: _overrideValue(
      _location.text,
      widget.currentLocation,
      widget.initial?.location,
    ),
    note: _note.text.trim(),
    hidden: _hidden,
    reminderMinutes: _reminder,
    colorIndex: _color,
    updatedAt: DateTime.now(),
  );

  Future<void> _save() async {
    if (_saving) return;
    final value = _draft;
    if (!_hasEffectiveChanges(value)) {
      Navigator.of(context).pop();
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _saving = true;
      _saveError = null;
    });
    try {
      await widget.onSave(value);
      if (mounted) Navigator.of(context).pop(value);
    } catch (error, stackTrace) {
      AppLogger.I.logOperationFailure(
        'ClassSchedule',
        'save course preference failed',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        setState(() {
          _saving = false;
          _saveError = '课程个性化保存失败，请重试';
        });
      }
    }
  }

  void _requestExit() {
    if (mounted) Navigator.of(context).maybePop();
  }

  Future<void> _confirmExit(bool didPop) async {
    if (didPop || _saving || _confirmingExit) return;
    _confirmingExit = true;
    final action = await showUnsavedScheduleChanges(context, subject: '课程个性化');
    if (!mounted) return;
    switch (action) {
      case UnsavedScheduleAction.save:
        await _save();
      case UnsavedScheduleAction.discard:
        Navigator.of(context).pop();
      case null:
        break;
    }
    _confirmingExit = false;
  }

  bool _onScroll(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    switch (notification) {
      case ScrollStartNotification():
        _scrollOvershoot = 0;
      case OverscrollNotification(:final overscroll, :final dragDetails):
        if (dragDetails != null && overscroll < 0) {
          _scrollOvershoot += -overscroll;
        }
      case ScrollUpdateNotification(:final metrics, :final dragDetails):
        if (dragDetails != null && metrics.pixels <= metrics.minScrollExtent) {
          _scrollOvershoot = metrics.minScrollExtent - metrics.pixels;
        }
      case ScrollEndNotification():
        if (_scrollOvershoot >= 48) {
          _scrollOvershoot = 0;
          WidgetsBinding.instance.addPostFrameCallback((_) => _requestExit());
        }
      default:
        break;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final courseCardTheme =
        theme.extension<ScheduleCourseCardTheme>() ??
        (theme.brightness == Brightness.dark
            ? ScheduleCourseCardTheme.dark()
            : ScheduleCourseCardTheme.light());
    final colorOptionCount = courseCardTheme.backgrounds.length < 11
        ? courseCardTheme.backgrounds.length
        : 11;

    return PopScope<CoursePreference>(
      canPop: !_saving && !_hasEffectiveChanges(_draft),
      onPopInvokedWithResult: (didPop, _) => _confirmExit(didPop),
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: SafeArea(
          top: false,
          child: _buildEditor(theme, courseCardTheme, colorOptionCount),
        ),
      ),
    );
  }

  Widget _buildEditor(
    ThemeData theme,
    ScheduleCourseCardTheme courseCardTheme,
    int colorOptionCount,
  ) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        GestureDetector(
          key: const ValueKey('course-preference-drag-handle'),
          behavior: HitTestBehavior.opaque,
          onVerticalDragStart: (_) => _headerDrag = 0,
          onVerticalDragUpdate: (details) => _headerDrag += details.delta.dy,
          onVerticalDragEnd: (details) {
            if (_headerDrag >= 48 || (details.primaryVelocity ?? 0) > 700) {
              _requestExit();
            }
          },
          child: Column(
            children: [
              const SizedBox(height: 10),
              Container(
                width: 32,
                height: 4,
                decoration: BoxDecoration(
                  color: theme.colorScheme.outlineVariant,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(height: 10),
              Text('课程个性化', style: theme.textTheme.titleLarge),
              const SizedBox(height: 12),
            ],
          ),
        ),
        Flexible(
          child: IgnorePointer(
            ignoring: _saving,
            child: NotificationListener<ScrollNotification>(
              onNotification: _onScroll,
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                physics: const AlwaysScrollableScrollPhysics(),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TextField(
                      controller: _name,
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(labelText: '显示名称'),
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: _teacher,
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(labelText: '教师'),
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: _location,
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(labelText: '地点'),
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: _note,
                      onChanged: (_) => setState(() {}),
                      minLines: 2,
                      maxLines: 4,
                      decoration: const InputDecoration(labelText: '备注'),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('隐藏该课程'),
                      subtitle: const Text('保留学校数据，但不在课表中展示'),
                      value: _hidden,
                      onChanged: (value) => setState(() => _hidden = value),
                    ),
                    AppSelectField<int?>(
                      value: _reminder,
                      labelText: '课前提醒',
                      sheetTitle: '选择课前提醒',
                      options: const [
                        AppSelectOption(value: null, label: '跟随全局设置'),
                        AppSelectOption(value: 0, label: '不提醒'),
                        AppSelectOption(value: 5, label: '提前 5 分钟'),
                        AppSelectOption(value: 10, label: '提前 10 分钟'),
                        AppSelectOption(value: 15, label: '提前 15 分钟'),
                        AppSelectOption(value: 30, label: '提前 30 分钟'),
                      ],
                      onChanged: (value) => setState(() => _reminder = value),
                    ),
                    const SizedBox(height: 16),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('课程颜色', style: theme.textTheme.bodyMedium),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: List.generate(
                              colorOptionCount,
                              (index) => Tooltip(
                                message: '颜色 ${index + 1}',
                                child: ChoiceChip(
                                  label: Container(
                                    width: 24,
                                    height: 24,
                                    decoration: BoxDecoration(
                                      color: courseCardTheme.backgrounds[index],
                                      shape: BoxShape.circle,
                                      border: Border.all(
                                        color: courseCardTheme.borders[index],
                                        width: 2,
                                      ),
                                    ),
                                    child: _color == index
                                        ? Icon(
                                            Icons.check_rounded,
                                            size: 17,
                                            color: courseCardTheme
                                                .titleColors[index],
                                          )
                                        : null,
                                  ),
                                  labelPadding: EdgeInsets.zero,
                                  padding: const EdgeInsets.all(5),
                                  showCheckmark: false,
                                  selected: _color == index,
                                  onSelected: (selected) => setState(
                                    () => _color = selected
                                        ? index
                                        : widget.initial?.colorIndex,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 4),
                  ],
                ),
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_saveError case final message?)
                Semantics(
                  liveRegion: true,
                  child: Text(
                    message,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.error,
                    ),
                  ),
                ),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: _saving ? null : _requestExit,
                    child: const Text('取消'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: _saving ? null : _save,
                    child: Text(_saving ? '保存中…' : '保存'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}
