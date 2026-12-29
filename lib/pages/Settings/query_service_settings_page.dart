import 'dart:async';

import 'package:cqut_helper/api/notice/notice_api.dart';
import 'package:cqut_helper/manager/credential_store.dart';
import 'package:cqut_helper/manager/schedule_settings_manager.dart';
import 'package:cqut_helper/manager/schedule_update_worker.dart';
import 'package:cqut_helper/utils/app_logger.dart';
import 'package:cqut_helper/utils/diagnostic_operation.dart';
import 'package:cqut_helper/utils/local_notifications.dart';
import 'package:cqut_helper/widgets/background_polling_setup_dialog.dart';
import 'package:cqut_helper/theme/app_theme.dart';
import 'package:cqut_helper/widgets/app_group.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import 'settings_schedule_scope.dart';

enum QueryServiceFeature { exams, notices }

Future<void> openQueryServiceFeature(
  BuildContext context,
  QueryServiceFeature feature, {
  String? userId,
}) async {
  final scope = await SettingsScheduleScope.resolve(userId: userId);
  if (!context.mounted) return;
  await Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) =>
          QueryServiceSettingsPage(scope: scope, initialFeature: feature),
    ),
  );
}

class QueryServiceSettingsPage extends StatefulWidget {
  const QueryServiceSettingsPage({super.key, this.scope, this.initialFeature});

  final SettingsScheduleScope? scope;
  final QueryServiceFeature? initialFeature;

  @override
  State<QueryServiceSettingsPage> createState() =>
      _QueryServiceSettingsPageState();
}

class _QueryServiceSettingsPageState extends State<QueryServiceSettingsPage> {
  QueryServiceSettings? _settings;
  bool _loadFailed = false;
  bool _working = false;
  int _availabilityGeneration = 0;
  bool _testingAvailability = false;
  String? _availabilityMessage;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (_loadFailed) setState(() => _loadFailed = false);
    try {
      final settings = await ScheduleSettingsManager.loadQueryServiceSettings();
      if (mounted) setState(() => _settings = settings);
    } catch (_) {
      if (mounted) setState(() => _loadFailed = true);
    }
  }

  void _showMessage(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _run(
    Future<void> Function(DiagnosticOperation operation) action, {
    required String feature,
    required bool enabled,
  }) async {
    if (_working) return;
    setState(() => _working = true);
    try {
      await traceDiagnosticWork(
        'settings.queryService',
        trigger: 'manual',
        fields: {'feature': feature, 'enabled': enabled},
        body: action,
      );
    } catch (_) {
      _showMessage('无法完成设置，请重试');
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _persist({
    required bool noticeEnabled,
    required bool examsEnabled,
  }) async {
    final previous = _settings!;
    await ScheduleSettingsManager.saveQueryServiceSettings(
      noticeEnabled: noticeEnabled,
      examsEnabled: examsEnabled,
    );
    final current = await ScheduleSettingsManager.loadQueryServiceSettings();
    final noticeChanged = current.canQueryNotices != previous.canQueryNotices;
    AppLogger.I.step(
      'settings.queryServiceSaved',
      outcome: 'succeeded',
      fields: {
        'notices': current.canQueryNotices,
        'exams': current.canQueryExams,
      },
    );
    if (mounted) {
      setState(() {
        _settings = current;
        if (noticeChanged) {
          _availabilityGeneration++;
          _testingAvailability = false;
          _availabilityMessage = null;
        }
      });
    }
    if (noticeChanged) {
      unawaited(_syncNoticeWorker());
    }
  }

  Future<void> _syncNoticeWorker() async {
    try {
      await ScheduleUpdateWorker.syncFromPreferences();
    } catch (error, stackTrace) {
      AppLogger.I.step(
        'settings.noticeWorker',
        outcome: 'failed',
        error: error,
        stackTrace: stackTrace,
        fields: const {'branch': true},
      );
      _showMessage('设置已保存。后台任务更新失败，可在“同步与修复”重试。');
    }
  }

  Future<void> _toggle(QueryServiceFeature feature, bool enabled) => _run(
    (operation) async {
      final settings = _settings!;
      final enablingNotices = enabled && feature == QueryServiceFeature.notices;
      if (enablingNotices && LocalNotifications.isSupported) {
        if (!await LocalNotifications.ensurePermission()) {
          operation.finish('skipped', reason: 'notification_permission_denied');
          _showMessage('请允许系统通知后再开启调课通知增强');
          return;
        }
        if (!mounted) {
          operation.finish('skipped', reason: 'page_disposed');
          return;
        }
      }
      await _persist(
        noticeEnabled: feature == QueryServiceFeature.notices
            ? enabled
            : settings.canQueryNotices,
        examsEnabled: feature == QueryServiceFeature.exams
            ? enabled
            : settings.canQueryExams,
      );
      if (enablingNotices && mounted && _settings!.canQueryNotices) {
        await showBackgroundPollingSetupDialog(context);
      }
    },
    feature: feature.name,
    enabled: enabled,
  );

  Future<void> _testAvailability() async {
    final settings = _settings!;
    if (_working || _testingAvailability || !settings.canQueryNotices) return;
    final generation = ++_availabilityGeneration;
    setState(() {
      _testingAvailability = true;
      _availabilityMessage = null;
    });
    NoticeApiAvailabilityResult result;
    try {
      final scope = widget.scope ?? await SettingsScheduleScope.resolve();
      final password = (await CredentialStore().readEncryptedPassword()) ?? '';
      if (!mounted || generation != _availabilityGeneration) return;
      result = await NoticeApi().testAvailability(
        username: scope.userId,
        encryptedPassword: password,
        yearTerm: scope.yearTerm,
      );
    } catch (_) {
      result = const NoticeApiAvailabilityResult(
        success: false,
        elapsedMs: 0,
        message: '无法检查教务连接，请重试',
      );
    }
    if (!mounted || generation != _availabilityGeneration) return;
    setState(() {
      _testingAvailability = false;
      _availabilityMessage = '${result.message}（${result.elapsedMs}ms）';
    });
  }

  @override
  Widget build(BuildContext context) {
    final settings = _settings;
    return Scaffold(
      backgroundColor: AppTheme.pageBackground(context),
      appBar: AppBar(title: const Text('教务查询')),
      body: settings != null
          ? _buildSettings(settings)
          : _loadFailed
          ? Center(
              child: TextButton(
                onPressed: _load,
                child: const Text('无法读取设置，点此重试'),
              ),
            )
          : const Center(child: CircularProgressIndicator()),
    );
  }

  Widget _buildSettings(QueryServiceSettings settings) {
    final isAndroid = defaultTargetPlatform == TargetPlatform.android;
    final featureOrder = widget.initialFeature == QueryServiceFeature.notices
        ? const [QueryServiceFeature.notices, QueryServiceFeature.exams]
        : QueryServiceFeature.values;
    return SafeArea(
      top: false,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        children: [
          AppGroup(
            title: '查询功能',
            children: [
              for (final feature in featureOrder)
                _featureSwitch(feature, settings, isAndroid: isAndroid),
              if (settings.canQueryNotices && isAndroid)
                AppGroupTile(
                  icon: Icons.battery_saver_outlined,
                  title: '后台运行设置',
                  subtitle: '允许后台运行和自启动',
                  onTap: _working
                      ? null
                      : () => showBackgroundPollingSetupDialog(context),
                ),
            ],
          ),
          if (settings.canQueryNotices) ...[
            const SizedBox(height: 16),
            AppGroup(
              title: '教务连接',
              children: [
                AppGroupTile(
                  icon: Icons.network_check_outlined,
                  title: '检查调课查询',
                  subtitle: _testingAvailability
                      ? '正在检查…'
                      : _availabilityMessage,
                  trailing: _testingAvailability
                      ? const SizedBox.square(
                          dimension: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.sync_outlined, size: 19),
                  onTap: _working || _testingAvailability
                      ? null
                      : _testAvailability,
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _featureSwitch(
    QueryServiceFeature feature,
    QueryServiceSettings settings, {
    required bool isAndroid,
  }) {
    final (icon, title, description, enabled) = switch (feature) {
      QueryServiceFeature.exams => (
        Icons.event_note_outlined,
        '考试查询',
        '查询考试时间与地点，在课表和桌面小组件中显示',
        settings.canQueryExams,
      ),
      QueryServiceFeature.notices => (
        Icons.notifications_active_outlined,
        '调课通知增强',
        isAndroid ? '支持后台检查调课通知，更新受影响的教学周' : '启动、返回前台和手动同步时检查调课通知',
        settings.canQueryNotices,
      ),
    };
    return AppGroupSwitchTile(
      icon: icon,
      title: title,
      subtitle: description,
      value: enabled,
      onChanged: _working ? null : (value) => _toggle(feature, value),
    );
  }
}
