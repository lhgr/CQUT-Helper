import 'dart:async';

import 'package:cqut_helper/manager/schedule_settings_manager.dart';
import 'package:cqut_helper/utils/app_logger.dart';
import 'package:cqut_helper/utils/course_reminder_mode.dart';
import 'package:material_ui/material_ui.dart';

import 'course_reminder_settings.dart';
import 'notification_settings_page.dart';
import 'settings_schedule_scope.dart';

class ClassReminderQuickTile extends StatefulWidget {
  const ClassReminderQuickTile({super.key, this.scope});

  final SettingsScheduleScope? scope;

  @override
  State<ClassReminderQuickTile> createState() => _ClassReminderQuickTileState();
}

class _ClassReminderQuickTileState extends State<ClassReminderQuickTile>
    with WidgetsBindingObserver {
  final _manager = ScheduleSettingsManager();
  CourseReminderPermissionStatus? _permissions;
  bool _loading = true;
  bool _working = false;
  String? _error;

  Future<SettingsScheduleScope> _resolveScope() async =>
      widget.scope ?? await SettingsScheduleScope.resolve();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_refresh());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        !_loading &&
        !_working &&
        (ModalRoute.isCurrentOf(context) ?? false)) {
      unawaited(_refresh(rebuildOnPermissionChange: true));
    }
  }

  Future<void> _refresh({bool rebuildOnPermissionChange = false}) async {
    final previous = _permissions;
    CourseReminderPermissionStatus? permissions;
    try {
      await _manager.load();
      permissions = await CourseReminderMode.getStatus();
      if (rebuildOnPermissionChange &&
          _manager.remindersEnabled &&
          CourseReminderSettings.canEnable(previous) !=
              CourseReminderSettings.canEnable(permissions)) {
        final scope = await _resolveScope();
        await CourseReminderSettings.rebuild(
          enabled: true,
          userId: scope.userId,
        );
      }
    } catch (error, stackTrace) {
      _reportFailure('无法刷新提醒状态，请重试', error, stackTrace);
    }
    if (!mounted) return;
    setState(() {
      _permissions = permissions;
      _loading = false;
    });
  }

  void _reportFailure(String message, Object error, StackTrace stackTrace) {
    AppLogger.I.logOperationFailure(
      'ClassReminderQuickTile',
      'update reminder state failed',
      error: error,
      stackTrace: stackTrace,
    );
    if (mounted) setState(() => _error = message);
  }

  Future<void> _openPermissions() async {
    final scope = await _resolveScope();
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => NotificationSettingsPage(
          scope: scope,
          showRequiredPermissions: true,
        ),
      ),
    );
  }

  Future<void> _run([Future<void> Function()? action]) async {
    if (_working) return;
    setState(() {
      _working = true;
      _error = null;
    });
    try {
      await action?.call();
    } catch (error, stackTrace) {
      _reportFailure('无法更新提醒，请重试', error, stackTrace);
    } finally {
      if (mounted) {
        await _refresh();
        if (mounted) setState(() => _working = false);
      }
    }
  }

  Future<void> _toggle(bool enabled) => _run(() async {
    final scope = await _resolveScope();
    if (!mounted) return;
    final saved = await CourseReminderSettings.setEnabled(
      enabled: enabled,
      userId: scope.userId,
      manager: _manager,
    );
    if (!saved) await _openPermissions();
  });

  @override
  Widget build(BuildContext context) {
    const title = Text('全局课前提醒');
    final permissions = _permissions;
    if (_loading) return const ListTile(title: title, subtitle: Text('正在读取…'));
    if (CourseReminderSettings.canEnable(permissions)) {
      return SwitchListTile(
        title: title,
        subtitle: _error == null ? null : Text(_error!),
        value: _manager.remindersEnabled,
        onChanged: _working ? null : _toggle,
      );
    }
    return ListTile(
      title: title,
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _error ??
                switch (permissions) {
                  null => '暂时无法读取系统授权',
                  CourseReminderPermissionStatus(supported: false) =>
                    '此设备不支持课程提醒',
                  _ =>
                    '需要${CourseReminderSettings.missingPermissions(permissions)}',
                },
          ),
          Wrap(
            spacing: 8,
            children: [
              if (permissions?.supported == true)
                TextButton(
                  onPressed: _working ? null : () => _run(_openPermissions),
                  child: const Text('去授权'),
                ),
              if (permissions == null)
                TextButton(
                  onPressed: _working ? null : _run,
                  child: const Text('重试'),
                ),
              if (_manager.remindersEnabled)
                TextButton(
                  onPressed: _working ? null : () => _toggle(false),
                  child: const Text('关闭提醒'),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
