import 'package:cqut_helper/manager/schedule_settings_manager.dart';
import 'package:cqut_helper/pages/Settings/class_reminder_quick_tile.dart';
import 'package:cqut_helper/pages/Settings/schedule_display_options.dart';
import 'package:cqut_helper/pages/Settings/settings_schedule_scope.dart';
import 'package:material_ui/material_ui.dart';

Future<void> showScheduleActionsSheet(
  BuildContext context, {
  required SettingsScheduleScope? scope,
  required VoidCallback onAddCourse,
  required VoidCallback onExportIcs,
  required VoidCallback onSettings,
}) => showModalBottomSheet<void>(
  context: context,
  useSafeArea: true,
  isScrollControlled: true,
  showDragHandle: true,
  builder: (_) => _ScheduleActionsSheet(
    scope: scope,
    onAddCourse: onAddCourse,
    onExportIcs: onExportIcs,
    onSettings: onSettings,
  ),
);

class _ScheduleActionsSheet extends StatefulWidget {
  const _ScheduleActionsSheet({
    required this.scope,
    required this.onAddCourse,
    required this.onExportIcs,
    required this.onSettings,
  });

  final SettingsScheduleScope? scope;
  final VoidCallback onAddCourse;
  final VoidCallback onExportIcs;
  final VoidCallback onSettings;

  @override
  State<_ScheduleActionsSheet> createState() => _ScheduleActionsSheetState();
}

class _ScheduleActionsSheetState extends State<_ScheduleActionsSheet> {
  final ScheduleSettingsManager _manager = ScheduleSettingsManager();
  late Future<void> _loading = _manager.loadDisplayOptions();
  String? _displaySaveError;

  Future<void> _updateDisplaySetting(Future<String?> Function() update) async {
    if (_displaySaveError != null) setState(() => _displaySaveError = null);
    final message = await update();
    if (mounted && message != null) setState(() => _displaySaveError = message);
  }

  void _runAction(VoidCallback action) {
    Navigator.of(context).pop();
    action();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scaler = MediaQuery.textScalerOf(context);
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final tileWidth = (constraints.maxWidth - 8) / 2;
            final labelSize = scaler.scale(
              theme.textTheme.labelLarge?.fontSize ?? 14,
            );
            return _buildPanel(
              theme,
              stackTiles: tileWidth < 67 + labelSize * 4,
              stackActions: tileWidth < 37 + labelSize * 7,
            );
          },
        ),
      ),
    );
  }

  Widget _buildPanel(
    ThemeData theme, {
    required bool stackTiles,
    required bool stackActions,
  }) {
    final addCourse = _ScheduleAction(
      icon: Icons.event_available_outlined,
      title: '添加自定义课程',
      onTap: () => _runAction(widget.onAddCourse),
    );
    final exportIcs = _ScheduleAction(
      icon: Icons.ios_share_outlined,
      title: '导出 ICS',
      onTap: () => _runAction(widget.onExportIcs),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Padding(
                padding: const EdgeInsetsDirectional.only(start: 4),
                child: Text(
                  '更多',
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
            TextButton(
              onPressed: () => _runAction(widget.onSettings),
              child: const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('课表设置'),
                  SizedBox(width: 2),
                  Icon(Icons.chevron_right_rounded, size: 18),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        FutureBuilder<void>(
          future: _loading,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                alignment: WrapAlignment.spaceBetween,
                children: [
                  const ScheduleDisplayError(message: '无法读取课表显示设置'),
                  TextButton(
                    onPressed: () => setState(
                      () => _loading = _manager.loadDisplayOptions(),
                    ),
                    child: const Text('重试'),
                  ),
                ],
              );
            }
            if (snapshot.connectionState != ConnectionState.done) {
              return const Center(
                child: Padding(
                  padding: EdgeInsets.all(12),
                  child: SizedBox.square(
                    dimension: 22,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              );
            }
            return ListenableBuilder(
              listenable: ScheduleSettingsManager.displayOptionsEpoch,
              builder: (context, _) => _buildGrid(stackTiles),
            );
          },
        ),
        if (_displaySaveError case final message?)
          ScheduleDisplayError(message: message),
        const SizedBox(height: 10),
        Material(
          color: theme.colorScheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(14),
          clipBehavior: Clip.antiAlias,
          child: ClassReminderQuickTile(scope: widget.scope),
        ),
        const SizedBox(height: 6),
        if (stackActions)
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [addCourse, exportIcs],
          )
        else
          Row(
            children: [
              Expanded(child: addCourse),
              const SizedBox(width: 8),
              Expanded(child: exportIcs),
            ],
          ),
      ],
    );
  }

  Widget _buildGrid(bool stacked) {
    Widget tile(ScheduleDisplayOption option) => _ScheduleDisplayTile(
      label: option.label,
      icon: option.icon,
      selected: _manager.displayOptionEnabled(option),
      stacked: stacked,
      onTap: () => _updateDisplaySetting(
        () => saveScheduleDisplayOption(
          _manager,
          option,
          !_manager.displayOptionEnabled(option),
        ),
      ),
    );

    Widget pair(Widget first, Widget second) {
      return IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(child: first),
            const SizedBox(width: 8),
            Expanded(child: second),
          ],
        ),
      );
    }

    return Column(
      children: [
        pair(
          _ScheduleDisplayTile(
            label: '周末',
            subtitle: _manager.weekendMode.label,
            icon: Icons.calendar_today_outlined,
            stacked: stacked,
            onTap: () => _updateDisplaySetting(
              () => chooseScheduleWeekendMode(context, _manager),
            ),
          ),
          tile(ScheduleDisplayOption.periodTime),
        ),
        const SizedBox(height: 8),
        pair(
          tile(ScheduleDisplayOption.location),
          tile(ScheduleDisplayOption.teacher),
        ),
      ],
    );
  }
}

class _ScheduleDisplayTile extends StatelessWidget {
  const _ScheduleDisplayTile({
    required this.label,
    required this.icon,
    required this.stacked,
    required this.onTap,
    this.selected,
    this.subtitle,
  });

  final String label;
  final String? subtitle;
  final IconData icon;
  final bool? selected;
  final bool stacked;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final active = selected == true;
    final foreground = active ? colors.onPrimaryContainer : colors.onSurface;
    final glyph = Icon(icon, size: 18, color: foreground);
    final status = Icon(
      selected == null ? Icons.expand_more_rounded : Icons.check_rounded,
      size: 16,
      color: selected == null
          ? colors.onSurfaceVariant
          : active
          ? foreground
          : Colors.transparent,
    );
    final text = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: theme.textTheme.labelLarge?.copyWith(
            color: foreground,
            fontWeight: FontWeight.w600,
          ),
        ),
        if (subtitle case final mode?)
          Text(
            mode,
            style: theme.textTheme.labelMedium?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
      ],
    );
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(13),
      side: BorderSide(
        color: active
            ? colors.primary.withValues(alpha: 0.4)
            : colors.outlineVariant,
      ),
    );
    return Semantics(
      button: true,
      toggled: selected,
      child: Material(
        color: active ? colors.primaryContainer : colors.surfaceContainerLow,
        shape: shape,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
              child: stacked
                  ? Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [glyph, status],
                        ),
                        const SizedBox(height: 4),
                        text,
                      ],
                    )
                  : Row(
                      children: [
                        glyph,
                        const SizedBox(width: 7),
                        Expanded(child: text),
                        const SizedBox(width: 4),
                        status,
                      ],
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ScheduleAction extends StatelessWidget {
  const _ScheduleAction({
    required this.icon,
    required this.title,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return TextButton(
      onPressed: onTap,
      style: TextButton.styleFrom(
        foregroundColor: Theme.of(context).colorScheme.onSurfaceVariant,
        minimumSize: const Size(48, 48),
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, size: 17),
          const SizedBox(width: 6),
          Flexible(child: Text(title, textAlign: TextAlign.center)),
        ],
      ),
    );
  }
}
