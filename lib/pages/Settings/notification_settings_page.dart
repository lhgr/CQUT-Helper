import 'package:cqut_helper/theme/app_theme.dart';
import 'package:cqut_helper/widgets/app_group.dart';
import 'package:flutter/foundation.dart';
import 'package:cqut_helper/manager/course_reminder_scheduler.dart';
import 'package:cqut_helper/manager/schedule_settings_manager.dart';
import 'package:cqut_helper/utils/app_logger.dart';
import 'package:cqut_helper/utils/diagnostic_operation.dart';
import 'package:cqut_helper/utils/course_reminder_mode.dart';
import 'package:cqut_helper/utils/android_background_restrictions.dart';
import 'package:cqut_helper/widgets/app_select_field.dart';
import 'package:material_ui/material_ui.dart';

import 'settings_schedule_scope.dart';
import 'reminder_readiness.dart';
import 'app_settings_page.dart';
import 'course_reminder_settings.dart';

class NotificationSettingsPage extends StatefulWidget {
  final SettingsScheduleScope scope;
  final bool showRequiredPermissions;

  const NotificationSettingsPage({
    super.key,
    required this.scope,
    this.showRequiredPermissions = false,
  });

  @override
  State<NotificationSettingsPage> createState() =>
      _NotificationSettingsPageState();
}

class _NotificationSettingsPageState extends State<NotificationSettingsPage>
    with WidgetsBindingObserver {
  final ScheduleSettingsManager _manager = ScheduleSettingsManager();
  bool get _isIOS => defaultTargetPlatform == TargetPlatform.iOS;
  bool _loading = true;
  bool _working = false;
  bool _showRequiredPermissions = false;
  bool _remindersEnabled = false;
  int _reminderMinutes = 10;
  bool _reminderAtStart = false;
  CourseAutoMode _courseAutoMode = CourseAutoMode.off;
  CourseReminderPermissionStatus? _permissionStatus;
  bool _permissionStatusLoadFailed = false;
  CourseReminderStatus? _reminderStatus;
  bool _reminderStatusLoadFailed = false;
  bool _permissionRefreshInProgress = false;
  CourseAutoMode? _pendingCourseAutoMode;
  String? _pendingPermissionKind;
  String? _pendingCourseModeOperationId;

  CourseReminderPermissionStatus? get _currentPermissions =>
      _permissionStatusLoadFailed ? null : _permissionStatus;

  @override
  void initState() {
    super.initState();
    _showRequiredPermissions = widget.showRequiredPermissions;
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    if (_pendingCourseModeOperationId case final operationId?) {
      AppLogger.I.runWithTraceIdAsync(operationId, _refreshPermissionStatus);
    } else {
      _refreshPermissionStatus();
    }
  }

  Future<void> _load() async {
    await _manager.load();
    CourseReminderPermissionStatus? permissionStatus;
    try {
      permissionStatus = await CourseReminderMode.getStatus();
    } catch (_) {
      _permissionStatusLoadFailed = true;
    }
    await _refreshReminderStatus();
    if (!mounted) return;
    setState(() {
      _remindersEnabled = _manager.remindersEnabled;
      _reminderMinutes = _manager.defaultReminderMinutes;
      _reminderAtStart = _manager.defaultReminderAtStart;
      _courseAutoMode = _manager.courseAutoMode;
      _permissionStatus = permissionStatus;
      _permissionStatusLoadFailed = permissionStatus == null;
      _loading = false;
    });
  }

  Future<void> _refreshPermissionStatus({
    bool rebuildOnPermissionChange = true,
  }) async {
    if (_permissionRefreshInProgress) return;
    _permissionRefreshInProgress = true;
    try {
      CourseReminderPermissionStatus? status;
      try {
        status = await CourseReminderMode.getStatus();
      } catch (_) {}
      if (!mounted) return;
      final previous = _permissionStatus;
      final changed =
          status != null &&
          (previous == null
              ? status.supported
              : previous.notificationGranted != status.notificationGranted ||
                    previous.exactAlarmGranted != status.exactAlarmGranted ||
                    previous.dndGranted != status.dndGranted ||
                    previous.batteryOptimizationIgnored !=
                        status.batteryOptimizationIgnored);
      setState(() {
        if (status != null) _permissionStatus = status;
        _permissionStatusLoadFailed = status == null;
      });
      final pendingMode = _pendingCourseAutoMode;
      if (pendingMode != null) {
        if (status == null) {
          _clearPendingCourseAutoMode(
            '无法读取系统授权状态，课程模式未更改；可以重试。',
            reason: 'permission_status_unavailable',
          );
          return;
        }
        await _continuePendingCourseAutoMode(pendingMode, status);
        return;
      }
      if (rebuildOnPermissionChange &&
          changed &&
          _remindersEnabled &&
          widget.scope.userId.isNotEmpty) {
        try {
          await CourseReminderSettings.rebuild(
            enabled: true,
            userId: widget.scope.userId,
          );
        } catch (error, stackTrace) {
          _showFailure(
            '权限状态已刷新，但课程提醒计划未能更新。',
            error,
            stackTrace,
            action: 'reminder reschedule after permission refresh failed',
          );
        }
      }
    } finally {
      await _refreshReminderStatus();
      _permissionRefreshInProgress = false;
    }
  }

  String? _missingCourseModePermission(CourseReminderPermissionStatus status) {
    if (!status.dndGranted) return 'dnd';
    if (!status.exactAlarmGranted) return 'exactAlarm';
    return null;
  }

  bool _permissionGranted(CourseReminderPermissionStatus status, String kind) =>
      switch (kind) {
        'dnd' => status.dndGranted,
        'exactAlarm' => status.exactAlarmGranted,
        _ => false,
      };

  Future<bool> _confirmCourseModePermission(String kind) async {
    final isDnd = kind == 'dnd';
    return await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: Text(isDnd ? '需要勿扰权限' : '需要精确闹钟权限'),
            content: Text(
              isDnd
                  ? '要在课程期间自动切换勿扰或静音，需要允许应用访问系统勿扰设置。课程开始时会切换，课程结束后恢复原系统状态。'
                  : '需要精确闹钟权限，才能按已同步课程时间准确触发提醒并切换勿扰或静音。',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: const Text('去设置'),
              ),
            ],
          ),
        ) ??
        false;
  }

  Future<bool> _openCourseModePermission(String kind) async {
    if (!await _confirmCourseModePermission(kind)) return false;
    try {
      if (await CourseReminderMode.openSettings(kind)) return true;
      _showMessage('无法打开对应的系统设置，课程模式未更改。');
      return false;
    } catch (error, stackTrace) {
      _showFailure(
        '无法打开系统设置，课程模式未更改。',
        error,
        stackTrace,
        action: 'open course mode settings failed',
      );
      return false;
    }
  }

  Future<void> _continuePendingCourseAutoMode(
    CourseAutoMode requestedMode,
    CourseReminderPermissionStatus status,
  ) async {
    if (!status.supported) {
      _clearPendingCourseAutoMode(
        '此设备不支持课程勿扰与静音，设置未更改。',
        reason: 'unsupported',
      );
      return;
    }
    final missingKind = _missingCourseModePermission(status);
    if (missingKind == null) {
      final operationId = _pendingCourseModeOperationId;
      _pendingCourseAutoMode = null;
      _pendingPermissionKind = null;
      _pendingCourseModeOperationId = null;
      try {
        await _applyCourseAutoMode(requestedMode);
      } catch (error, stackTrace) {
        AppLogger.I.step(
          'settings.courseModeApplied',
          operationId: operationId,
          outcome: 'failed',
          error: error,
          stackTrace: stackTrace,
        );
        _showMessage(
          _courseAutoMode == requestedMode
              ? '上课勿扰与静音已保存，但课程提醒计划未能更新。'
              : '课程模式未能应用，原设置未更改。',
        );
      } finally {
        if (mounted) setState(() => _working = false);
      }
      return;
    }
    final previousKind = _pendingPermissionKind;
    if (previousKind != null && !_permissionGranted(status, previousKind)) {
      _clearPendingCourseAutoMode(
        '系统授权未完成，课程模式保持原设置；可以重试。',
        reason: 'permission_not_granted',
      );
      return;
    }
    _pendingPermissionKind = missingKind;
    if (await _openCourseModePermission(missingKind)) {
      AppLogger.I.step(
        'settings.permissionRequested',
        operationId: _pendingCourseModeOperationId,
        outcome: 'submitted',
        fields: {'permission': missingKind},
      );
      return;
    }
    _clearPendingCourseAutoMode(
      '系统授权流程已取消，课程模式保持原设置；可以重试。',
      reason: 'permission_cancelled',
    );
  }

  void _clearPendingCourseAutoMode(String message, {required String reason}) {
    if (_pendingCourseModeOperationId case final operationId?) {
      AppLogger.I.step(
        'settings.courseModeApplied',
        operationId: operationId,
        outcome: 'skipped',
        reason: reason,
      );
    }
    _pendingCourseModeOperationId = null;
    _pendingCourseAutoMode = null;
    _pendingPermissionKind = null;
    if (mounted) setState(() => _working = false);
    _showMessage(message);
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  void _showFailure(
    String message,
    Object error,
    StackTrace stackTrace, {
    required String action,
    DiagnosticOperation? operation,
  }) {
    if (operation == null) {
      AppLogger.I.logOperationFailure(
        'NotificationSettings',
        action,
        error: error,
        stackTrace: stackTrace,
      );
    } else {
      operation.finish('failed', error: error, stackTrace: stackTrace);
    }
    _showMessage(message);
  }

  Future<void> _persistReminderSettings({
    int? reminderMinutes,
    bool? reminderAtStart,
    CourseAutoMode? courseAutoMode,
  }) async {
    await _manager.saveReminderSettings(
      remindersEnabled: _remindersEnabled,
      defaultReminderMinutes: reminderMinutes ?? _reminderMinutes,
      defaultReminderAtStart: reminderAtStart ?? _reminderAtStart,
      courseAutoMode: courseAutoMode ?? _courseAutoMode,
    );
  }

  Future<void> _rescheduleReminders() async {
    try {
      await CourseReminderSettings.rebuild(
        enabled: _remindersEnabled,
        userId: widget.scope.userId,
      );
    } finally {
      await _refreshReminderStatus();
    }
  }

  Future<void> _refreshReminderStatus() async {
    CourseReminderStatus? status;
    try {
      status = await CourseReminderScheduler.loadStatus();
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _reminderStatus = status;
      _reminderStatusLoadFailed = status == null;
    });
  }

  Future<void> _toggleReminders(bool value) => traceDiagnosticWork(
    'settings.remindersEnabled',
    trigger: 'manual',
    fields: {'enabled': value},
    body: (operation) => _setRemindersEnabled(value, operation),
  );

  Future<void> _setRemindersEnabled(
    bool value,
    DiagnosticOperation operation,
  ) async {
    if (_working) {
      operation.finish('skipped', reason: 'request_in_flight');
      return;
    }
    setState(() => _working = true);
    try {
      final saved = await CourseReminderSettings.setEnabled(
        enabled: value,
        userId: widget.scope.userId,
        manager: _manager,
        requestPermissions: true,
      );
      if (!saved) operation.finish('skipped', reason: 'permission_not_granted');
      if (!mounted) return;
      setState(() => _showRequiredPermissions = !saved);
      if (!saved) _showMessage('请完成所需授权后再开启课前提醒');
    } catch (error, stackTrace) {
      _showFailure(
        '保存或更新课程提醒失败，请重试。',
        error,
        stackTrace,
        action: 'save reminder setting failed',
        operation: operation,
      );
    } finally {
      if (mounted) {
        await _manager.load();
        if (mounted) {
          setState(() => _remindersEnabled = _manager.remindersEnabled);
          await _refreshPermissionStatus(rebuildOnPermissionChange: false);
        }
        if (mounted) setState(() => _working = false);
      }
    }
  }

  Future<void> _changeReminderChoice(int value) async {
    if (value == -1) {
      final minutes = await _showCustomReminderDialog();
      if (minutes != null) await _saveReminderChoice(minutes);
      return;
    }
    await _saveReminderChoice(value);
  }

  Future<void> _saveReminderChoice(int value) => traceDiagnosticWork(
    'settings.reminderTime',
    trigger: 'manual',
    fields: {'minutes_before': value},
    body: (operation) => _applyReminderChoice(value, operation),
  );

  Future<void> _applyReminderChoice(
    int value,
    DiagnosticOperation operation,
  ) async {
    if (_working) {
      operation.finish('skipped', reason: 'request_in_flight');
      return;
    }
    final atStart = value == 0;
    final minutes = atStart ? _reminderMinutes : value;
    setState(() => _working = true);
    try {
      await _persistReminderSettings(
        reminderMinutes: minutes,
        reminderAtStart: atStart,
      );
      AppLogger.I.step('settings.reminderTimeSaved', outcome: 'succeeded');
      if (!mounted) {
        AppLogger.I.step(
          'settings.remindersRescheduled',
          outcome: 'skipped',
          reason: 'page_disposed',
        );
        return;
      }
      setState(() {
        _reminderMinutes = minutes;
        _reminderAtStart = atStart;
      });
      await _rescheduleReminders();
      AppLogger.I.step('settings.remindersRescheduled', outcome: 'succeeded');
    } on ArgumentError {
      operation.finish('skipped', reason: 'reminder_time_out_of_range');
      _showMessage('提前时间必须在 1 到 120 分钟之间');
    } catch (error, stackTrace) {
      _showFailure(
        '保存或更新课程提醒失败，请重试。',
        error,
        stackTrace,
        action: 'save reminder schedule failed',
        operation: operation,
      );
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<int?> _showCustomReminderDialog() async {
    final formKey = GlobalKey<FormState>();
    final fieldKey = GlobalKey<FormFieldState<String>>();
    final result = await showDialog<int>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('自定义提前时间'),
        content: Form(
          key: formKey,
          child: TextFormField(
            key: fieldKey,
            initialValue: '$_reminderMinutes',
            autofocus: true,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(
              labelText: '提前分钟数',
              suffixText: '分钟',
            ),
            validator: (raw) {
              final value = int.tryParse((raw ?? '').trim());
              if (value == null || value < 1 || value > 120) {
                return '请输入 1 到 120 之间的整数';
              }
              return null;
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              if (formKey.currentState?.validate() != true) return;
              Navigator.pop(
                dialogContext,
                int.parse(fieldKey.currentState!.value!.trim()),
              );
            },
            child: const Text('保存'),
          ),
        ],
      ),
    );
    return result;
  }

  Future<void> _changeCourseAutoMode(CourseAutoMode value) =>
      traceDiagnosticWork(
        'settings.courseMode',
        trigger: 'manual',
        fields: {'mode': value.name},
        body: (operation) => _requestCourseAutoMode(value, operation),
      );

  Future<void> _requestCourseAutoMode(
    CourseAutoMode value,
    DiagnosticOperation operation,
  ) async {
    if (_working || _permissionRefreshInProgress) {
      operation.finish('skipped', reason: 'request_in_flight');
      return;
    }
    setState(() => _working = true);
    try {
      if (value == CourseAutoMode.off) {
        await _applyCourseAutoMode(value);
        await _refreshPermissionStatus(rebuildOnPermissionChange: false);
        return;
      }
      final status = await CourseReminderMode.getStatus();
      if (!mounted) {
        operation.finish('skipped', reason: 'page_disposed');
        return;
      }
      setState(() {
        _permissionStatus = status;
        _permissionStatusLoadFailed = false;
      });
      if (!status.supported) {
        operation.finish('skipped', reason: 'unsupported');
        _showMessage('此设备不支持课程勿扰与静音，原设置未更改。');
        return;
      }
      final missingKind = _missingCourseModePermission(status);
      if (missingKind == null) {
        await _applyCourseAutoMode(value);
        return;
      }
      _pendingCourseAutoMode = value;
      _pendingPermissionKind = missingKind;
      _pendingCourseModeOperationId = AppLogger.I.currentTraceId;
      if (!await _openCourseModePermission(missingKind)) {
        operation.finish('cancelled', reason: 'permission_cancelled');
        _clearPendingCourseAutoMode(
          '系统授权流程已取消，课程模式保持原设置；可以重试。',
          reason: 'permission_cancelled',
        );
      } else {
        operation.finish(
          'submitted',
          reason: 'permission_confirmation_pending',
          fields: {'permission': missingKind},
        );
      }
    } catch (error, stackTrace) {
      _pendingCourseAutoMode = null;
      _pendingPermissionKind = null;
      _pendingCourseModeOperationId = null;
      _showFailure(
        _courseAutoMode == value
            ? '上课勿扰与静音已保存，但系统设置未能应用。'
            : '无法读取授权或应用上课模式，原设置未更改。',
        error,
        stackTrace,
        action: 'change course auto mode failed',
        operation: operation,
      );
    } finally {
      if (mounted && _pendingCourseAutoMode == null) {
        setState(() => _working = false);
      }
    }
  }

  Future<void> _applyCourseAutoMode(CourseAutoMode value) async {
    await _persistReminderSettings(courseAutoMode: value);
    AppLogger.I.step(
      'settings.courseModeSaved',
      outcome: 'succeeded',
      fields: {'mode': value.name},
    );
    if (!mounted) {
      AppLogger.I.step(
        'settings.courseModeApplied',
        outcome: 'skipped',
        reason: 'page_disposed',
      );
      return;
    }
    setState(() => _courseAutoMode = value);
    await _rescheduleReminders();
    AppLogger.I.step('settings.courseModeApplied', outcome: 'succeeded');
    CourseReminderPermissionStatus? status;
    try {
      status = await CourseReminderMode.getStatus();
    } catch (_) {}
    if (!mounted || status == null) return;
    setState(() {
      _permissionStatus = status;
      _permissionStatusLoadFailed = false;
    });
  }

  Future<void> _openPermissionSettings(String kind) => traceDiagnosticWork(
    'settings.openPermission',
    trigger: 'manual',
    fields: {'permission': kind},
    body: (operation) => _requestOpenPermission(kind, operation),
  );

  Future<void> _requestOpenPermission(
    String kind,
    DiagnosticOperation operation,
  ) async {
    try {
      if ((kind == 'dnd' || kind == 'exactAlarm') &&
          !await _confirmCourseModePermission(kind)) {
        operation.finish('cancelled', reason: 'permission_cancelled');
        return;
      }
      if (!await CourseReminderMode.openSettings(kind)) {
        operation.finish('failed', reason: 'settings_unavailable');
        _showMessage('无法打开对应的系统设置');
      } else {
        operation.finish('submitted', reason: 'system_settings_opened');
      }
    } catch (error, stackTrace) {
      _showFailure(
        '无法打开系统设置，请稍后重试。',
        error,
        stackTrace,
        action: 'open permission settings failed',
        operation: operation,
      );
    }
  }

  Future<void> _openBatteryOptimizationSettings() async {
    if (!await AndroidBackgroundRestrictions.openBatteryOptimizationSettings()) {
      _showMessage('无法打开电池优化设置');
    }
  }

  Future<void> _openAutoStartSettings() async {
    if (!await AndroidBackgroundRestrictions.openAutoStartSettings()) {
      _showMessage('当前设备未提供自启动设置入口');
    }
  }

  Widget _permissionTile({
    required IconData icon,
    required String title,
    required bool granted,
    required String kind,
    String grantedLabel = '已授权',
    String deniedLabel = '未授权',
    Future<void> Function()? onTap,
  }) {
    return _settingsActionTile(
      icon: icon,
      title: title,
      subtitle: granted ? grantedLabel : deniedLabel,
      onTap: onTap ?? () => _openPermissionSettings(kind),
    );
  }

  Widget _settingsActionTile({
    required IconData icon,
    required String title,
    String? subtitle,
    required Future<void> Function() onTap,
    String actionLabel = '去设置',
  }) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final action = TextButton(onPressed: onTap, child: Text(actionLabel));
        final stackAction =
            constraints.maxWidth < 360 ||
            MediaQuery.textScalerOf(context).scale(14) > 18;
        final tile = ListTile(
          leading: AppGroupIcon(icon: icon),
          title: Text(title),
          subtitle: subtitle == null ? null : Text(subtitle),
          trailing: stackAction ? null : action,
        );
        if (!stackAction) return tile;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            tile,
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Align(alignment: Alignment.centerRight, child: action),
            ),
          ],
        );
      },
    );
  }

  Widget _reminderReadinessGroup() {
    final permissions = _currentPermissions;
    final readiness = ReminderReadiness(
      enabled: _remindersEnabled,
      plan: _reminderStatus,
      notifications: permissions?.notificationGranted,
      exactAlarm: _isIOS ? true : permissions?.exactAlarmGranted,
      readFailed: _permissionStatusLoadFailed || _reminderStatusLoadFailed,
      isIOS: _isIOS,
    );
    final needsPermissions = _remindersEnabled || _showRequiredPermissions;
    String time(DateTime value) =>
        '${value.month}月${value.day}日 ${value.hour.toString().padLeft(2, '0')}:${value.minute.toString().padLeft(2, '0')}';
    return AppGroup(
      title: '提醒状态与授权',
      children: [
        ListTile(
          leading: AppGroupIcon(
            icon: switch (readiness.condition) {
              DiagnosticCondition.normal => Icons.alarm_on_outlined,
              DiagnosticCondition.off => Icons.alarm_off_outlined,
              _ => Icons.info_outline,
            },
          ),
          title: const Text('提醒就绪状态'),
          subtitle: Text(readiness.detail),
        ),
        if (_remindersEnabled && !readiness.unreadable) ...[
          if (_reminderStatus?.nextReminderAt case final next?)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Text('下一条提醒：${time(next)}'),
            ),
          if (_isIOS)
            if (_reminderStatus?.coveredUntil case final until?)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Text('实际覆盖截至：${time(until)}'),
              ),
        ],
        if (needsPermissions && _permissionStatusLoadFailed)
          const ListTile(title: Text('暂时无法读取系统授权状态')),
        if (needsPermissions && permissions?.supported == true) ...[
          if (!permissions!.notificationGranted)
            _permissionTile(
              icon: Icons.notifications_outlined,
              title: '通知权限',
              granted: false,
              kind: 'notifications',
            ),
          if (!_isIOS && !permissions.exactAlarmGranted)
            _permissionTile(
              icon: Icons.alarm,
              title: '精确闹钟',
              granted: false,
              kind: 'exactAlarm',
            ),
          if (_remindersEnabled &&
              !_isIOS &&
              _courseAutoMode != CourseAutoMode.off &&
              !permissions.dndGranted)
            _permissionTile(
              icon: Icons.do_not_disturb_on_outlined,
              title: '勿扰权限',
              granted: false,
              kind: 'dnd',
            ),
        ],
        if (_remindersEnabled && !CourseReminderSettings.canEnable(permissions))
          _settingsActionTile(
            icon: Icons.alarm_off_outlined,
            title: '停用课前提醒',
            actionLabel: '关闭提醒',
            onTap: () => _toggleReminders(false),
          ),
        if (readiness.unreadable ||
            (needsPermissions && _permissionStatusLoadFailed) ||
            (_remindersEnabled &&
                readiness.condition != DiagnosticCondition.normal) ||
            _isIOS)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Wrap(
              alignment: WrapAlignment.end,
              spacing: 8,
              children: [
                if (readiness.unreadable ||
                    (needsPermissions && _permissionStatusLoadFailed))
                  TextButton(
                    onPressed: _permissionRefreshInProgress
                        ? null
                        : _refreshPermissionStatus,
                    child: const Text('重试'),
                  ),
                if (_remindersEnabled &&
                    !readiness.unreadable &&
                    readiness.condition != DiagnosticCondition.normal)
                  TextButton(
                    onPressed: () async {
                      await openAppSettings(
                        context,
                        section: AppSettingsSection.diagnostics,
                        userId: widget.scope.userId,
                        yearTerm: widget.scope.yearTerm,
                      );
                      if (mounted) await _refreshPermissionStatus();
                    },
                    child: const Text('同步与修复'),
                  ),
                if (_isIOS)
                  TextButton(
                    onPressed: () => _openPermissionSettings('notifications'),
                    child: const Text('系统通知设置'),
                  ),
              ],
            ),
          ),
        if (_isIOS)
          const ListTile(
            leading: AppGroupIcon(icon: Icons.sync),
            title: Text('打开应用更新课表与提醒'),
            subtitle: Text('启动、返回前台和手动刷新时同步。iOS 最多保留 64 条待发送本地通知，请定期打开应用续排。'),
          ),
      ],
    );
  }

  Widget _systemSettingsGroup() => AppGroup(
    children: [
      ExpansionTile(
        key: const ValueKey('notification-system-settings'),
        leading: const AppGroupIcon(icon: Icons.settings_suggest_outlined),
        title: const Text('系统与后台设置'),
        subtitle: const Text('查看通知权限、电池优化与自启动'),
        children: [
          if (!_permissionStatusLoadFailed &&
              _permissionStatus?.supported == true) ...[
            if (_permissionStatus!.notificationGranted)
              _permissionTile(
                icon: Icons.notifications_outlined,
                title: '通知权限',
                granted: true,
                kind: 'notifications',
              ),
            if (_permissionStatus!.exactAlarmGranted)
              _permissionTile(
                icon: Icons.alarm,
                title: '精确闹钟',
                granted: true,
                kind: 'exactAlarm',
              ),
            if (_permissionStatus!.dndGranted)
              _permissionTile(
                icon: Icons.do_not_disturb_on_outlined,
                title: '勿扰权限',
                granted: true,
                kind: 'dnd',
              ),
            _permissionTile(
              icon: Icons.battery_saver_outlined,
              title: '电池优化',
              kind: 'appDetails',
              granted: _permissionStatus!.batteryOptimizationIgnored,
              grantedLabel: '已忽略优化',
              deniedLabel: '可能限制后台提醒',
              onTap: _openBatteryOptimizationSettings,
            ),
          ],
          _settingsActionTile(
            icon: Icons.rocket_launch_outlined,
            title: '自启动设置',
            subtitle: '部分手机需要允许应用自启动',
            onTap: _openAutoStartSettings,
          ),
          _settingsActionTile(
            icon: Icons.settings_outlined,
            title: '应用系统设置',
            actionLabel: '打开',
            onTap: () => _openPermissionSettings('appDetails'),
          ),
        ],
      ),
    ],
  );

  Widget _reminderGroup() {
    final hasRequiredPermissions = CourseReminderSettings.canEnable(
      _currentPermissions,
    );
    return AppGroup(
      title: '课程提醒',
      children: [
        AppGroupSwitchTile(
          icon: Icons.notifications_outlined,
          title: '课前提醒',
          subtitle: _remindersEnabled && !hasRequiredPermissions
              ? '提醒暂不可用，请检查系统授权'
              : '按已同步课表和学校作息提醒即将开始的课程',
          value: _remindersEnabled && hasRequiredPermissions,
          onChanged: _working || _currentPermissions?.supported == false
              ? null
              : _toggleReminders,
        ),
        if (_remindersEnabled)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: AppSelectField<int>(
              value: _reminderAtStart ? 0 : _reminderMinutes,
              labelText: '默认提前时间',
              sheetTitle: '选择课程提醒时间',
              options: [
                for (final minutes in [5, 10, 15, 30])
                  AppSelectOption(value: minutes, label: '提前 $minutes 分钟'),
                const AppSelectOption(value: 0, label: '准时'),
                if (![5, 10, 15, 30].contains(_reminderMinutes))
                  AppSelectOption(
                    value: _reminderMinutes,
                    label: '自定义 · $_reminderMinutes 分钟',
                  ),
                const AppSelectOption(
                  value: -1,
                  label: '自定义…',
                  description: '设置 1 到 120 分钟',
                ),
              ],
              onChanged: _working ? null : _changeReminderChoice,
            ),
          ),
      ],
    );
  }

  Widget _courseModeGroup() => AppGroup(
    title: '课程期间',
    children: [
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: AppSelectField<CourseAutoMode>(
          value: _courseAutoMode,
          labelText: '上课勿扰与静音',
          sheetTitle: '选择上课勿扰与静音',
          options: const [
            AppSelectOption(
              value: CourseAutoMode.off,
              label: '关闭',
              description: '上课时不调整系统模式',
            ),
            AppSelectOption(
              value: CourseAutoMode.dnd,
              label: '勿扰模式',
              description: '上课期间开启系统勿扰模式',
            ),
            AppSelectOption(
              value: CourseAutoMode.silent,
              label: '静音',
              description: '上课期间将设备设为静音',
            ),
          ],
          onChanged: !_working && _currentPermissions?.supported == true
              ? _changeCourseAutoMode
              : null,
        ),
      ),
      ListTile(
        leading: const AppGroupIcon(icon: Icons.schedule_outlined),
        title: Text(
          _currentPermissions?.autoModeStatus ??
              (_courseAutoMode == CourseAutoMode.off ? '上课勿扰与静音已关闭' : '等待状态更新'),
        ),
        subtitle: const Text('课程结束后恢复原系统状态'),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: AppTheme.pageBackground(context),
    appBar: AppBar(title: const Text('通知与提醒')),
    body: _loading
        ? const Center(child: CircularProgressIndicator())
        : SafeArea(
            top: false,
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
              children: [
                _reminderGroup(),
                if (_showRequiredPermissions) ...[
                  const SizedBox(height: 16),
                  _reminderReadinessGroup(),
                ],
                if (!_isIOS && _remindersEnabled) ...[
                  const SizedBox(height: 16),
                  _courseModeGroup(),
                ],
                if (!_showRequiredPermissions) ...[
                  const SizedBox(height: 16),
                  _reminderReadinessGroup(),
                ],
                if (!_isIOS) ...[
                  const SizedBox(height: 16),
                  _systemSettingsGroup(),
                ],
                const SizedBox(height: 16),
                AppGroup(
                  title: '相关设置',
                  children: [
                    AppGroupTile(
                      icon: Icons.dns_outlined,
                      title: '教务查询',
                      subtitle: '管理调课通知增强与考试安排',
                      onTap: () => openAppSettings(
                        context,
                        section: AppSettingsSection.queryService,
                        userId: widget.scope.userId,
                        yearTerm: widget.scope.yearTerm,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
  );
}
