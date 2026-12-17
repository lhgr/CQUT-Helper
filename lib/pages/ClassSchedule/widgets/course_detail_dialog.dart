import 'package:cqut_helper/model/class_schedule_model.dart';
import 'package:cqut_helper/theme/app_theme.dart';
import 'package:cqut_helper/utils/schedule_date.dart';
import 'package:cqut_helper/widgets/app_group.dart';
import 'package:material_ui/material_ui.dart';

void showCourseDetailDialog(
  BuildContext context, {
  required String courseName,
  required List<EventItem> events,
  Color? closeButtonColor,
  Future<void> Function(EventItem event)? onEdit,
  Future<void> Function(EventItem event)? onDelete,
}) {
  final normalizedName = courseName.trim().isEmpty
      ? '未命名课程'
      : courseName.trim();
  final teachers =
      events
          .map((e) => _safeValue(e.memberName))
          .toSet()
          .toList(growable: false)
        ..sort();
  final classrooms =
      events.map((e) => _safeValue(e.address)).toSet().toList(growable: false)
        ..sort();
  final weekCovers =
      events.map((e) => _safeValue(e.weekCover)).toSet().toList(growable: false)
        ..sort();
  final sessions = _buildSessionLines(events);
  final notes = events
      .map((event) => (event.note ?? '').trim())
      .where((note) => note.isNotEmpty)
      .toSet()
      .toList(growable: false);
  final details = [
    if (teachers.isNotEmpty)
      AppGroupTile(
        icon: Icons.person_outline,
        title: '教师',
        subtitle: teachers.join('、'),
      ),
    if (classrooms.isNotEmpty)
      AppGroupTile(
        icon: Icons.place_outlined,
        title: '教室',
        subtitle: classrooms.join('、'),
      ),
    if (weekCovers.isNotEmpty)
      AppGroupTile(
        icon: Icons.date_range_outlined,
        title: '周次',
        subtitle: weekCovers.join('、'),
      ),
    if (sessions.isNotEmpty)
      AppGroupTile(
        icon: Icons.schedule_outlined,
        title: '节次',
        subtitle: sessions.map((e) => e.text).join('\n'),
      ),
    if (notes.isNotEmpty)
      AppGroupTile(
        icon: Icons.notes_outlined,
        title: '备注',
        subtitle: notes.join('\n'),
      ),
  ];
  showDialog<void>(
    context: context,
    builder: (dialogContext) {
      final buttonColor = closeButtonColor;
      final onButtonColor = buttonColor == null
          ? null
          : _onButtonColor(buttonColor);
      final screenWidth = MediaQuery.sizeOf(dialogContext).width;
      final dialogWidth = (screenWidth - 48).clamp(280.0, 360.0);
      return AlertDialog(
        backgroundColor: AppTheme.pageBackground(dialogContext),
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
        contentPadding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
        title: Text(
          normalizedName,
          style: Theme.of(dialogContext).textTheme.titleLarge,
        ),
        content: SizedBox(
          width: dialogWidth,
          child: SingleChildScrollView(
            child: details.isEmpty
                ? const Text('暂无课程详情')
                : AppGroup(children: details),
          ),
        ),
        actions: [
          if (events.isNotEmpty && onDelete != null)
            TextButton.icon(
              onPressed: () {
                final event = events.first;
                Navigator.of(dialogContext).pop();
                onDelete(event);
              },
              icon: const Icon(Icons.delete_outline),
              label: const Text('删除'),
            ),
          if (events.isNotEmpty && onEdit != null)
            TextButton.icon(
              onPressed: () {
                final event = events.first;
                Navigator.of(dialogContext).pop();
                onEdit(event);
              },
              icon: const Icon(Icons.edit_outlined),
              label: const Text('编辑'),
            ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: buttonColor,
              foregroundColor: onButtonColor,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text("关闭"),
          ),
        ],
      );
    },
  );
}

List<_SessionLine> _buildSessionLines(List<EventItem> events) {
  final seen = <String>{};
  final result = <_SessionLine>[];
  for (final event in events) {
    final weekDayRaw = (event.weekDay ?? '').trim();
    final weekDay = int.tryParse(weekDayRaw) ?? 0;
    final weekDayText = ScheduleDate.weekdayLabel(weekDayRaw);
    final session = _sessionText(event);
    final start = _sessionStartForSort(event);
    final weekCover = _safeValue(event.weekCover);
    final text = '$weekDayText $session（$weekCover）';
    if (!seen.add(text)) {
      continue;
    }
    result.add(_SessionLine(text: text, weekDay: weekDay, start: start));
  }
  result.sort((a, b) {
    final byWeekDay = a.weekDay.compareTo(b.weekDay);
    if (byWeekDay != 0) return byWeekDay;
    final byStart = a.start.compareTo(b.start);
    if (byStart != 0) return byStart;
    return a.text.compareTo(b.text);
  });
  return result;
}

int _sessionStartForSort(EventItem event) {
  final start = int.tryParse((event.sessionStart ?? '').trim());
  if (start != null && start > 0) return start;
  var min = 999;
  for (final raw in (event.sessionList ?? const <String>[])) {
    final n = int.tryParse(raw.trim());
    if (n != null && n > 0 && n < min) {
      min = n;
    }
  }
  return min == 999 ? 999 : min;
}

String _sessionText(EventItem event) {
  final start = int.tryParse((event.sessionStart ?? '').trim());
  final last = int.tryParse((event.sessionLast ?? '').trim());
  if (start != null && last != null && start > 0 && last > 0) {
    final end = start + last - 1;
    return '$start-$end节';
  }
  final sessions = (event.sessionList ?? const <String>[])
      .map((e) => e.trim())
      .where((e) => e.isNotEmpty)
      .toList(growable: false);
  if (sessions.isEmpty) return '未知';
  return '${sessions.join(",")}节';
}

String _safeValue(String? raw) {
  final v = (raw ?? '').trim();
  return v.isEmpty ? '未知' : v;
}

Color _onButtonColor(Color color) {
  const white = Colors.white;
  const black = Colors.black;
  final onWhite = _contrastRatio(color, white);
  final onBlack = _contrastRatio(color, black);
  return onWhite >= onBlack ? white : black;
}

double _contrastRatio(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  final lighter = la > lb ? la : lb;
  final darker = la > lb ? lb : la;
  return (lighter + 0.05) / (darker + 0.05);
}

class _SessionLine {
  final String text;
  final int weekDay;
  final int start;

  _SessionLine({
    required this.text,
    required this.weekDay,
    required this.start,
  });
}
