import 'dart:async';

import 'package:cqut_helper/api/notice/notice_api.dart';
import 'package:cqut_helper/manager/credential_store.dart';
import 'package:cqut_helper/manager/schedule_settings_manager.dart';
import 'package:cqut_helper/manager/schedule_update_worker.dart';
import 'package:cqut_helper/utils/local_notifications.dart';
import 'package:cqut_helper/widgets/background_polling_setup_dialog.dart';
import 'package:cqut_helper/theme/app_theme.dart';
import 'package:cqut_helper/widgets/app_group.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import 'query_service_privacy_page.dart';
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

  Future<bool> _openPrivacy(
    String baseUrl, {
    bool requestConsent = false,
  }) async {
    return await Navigator.of(context).push<bool>(
          MaterialPageRoute(
            builder: (_) => QueryServicePrivacyPage(
              baseUrl: baseUrl,
              requestConsent: requestConsent,
            ),
          ),
        ) ??
        false;
  }

  void _showMessage(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_working) return;
    setState(() => _working = true);
    try {
      await action();
    } catch (_) {
      _showMessage('无法完成设置，请重试');
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _persist({
    required String baseUrl,
    required bool consented,
    required bool noticeEnabled,
    required bool examsEnabled,
  }) async {
    final previous = _settings!;
    await ScheduleSettingsManager.saveQueryServiceSettings(
      baseUrl: baseUrl,
      consented: consented,
      noticeEnabled: noticeEnabled,
      examsEnabled: examsEnabled,
    );
    final current = await ScheduleSettingsManager.loadQueryServiceSettings();
    final noticeChanged =
        current.canQueryNotices != previous.canQueryNotices ||
        (current.canQueryNotices && current.baseUrl != previous.baseUrl);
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
    } catch (_) {
      _showMessage('设置已保存。后台任务更新失败，可在“同步与修复”重试。');
    }
  }

  Future<void> _toggle(QueryServiceFeature feature, bool enabled) => _run(
    () async {
      final settings = _settings!;
      if (enabled && !settings.consented) {
        final accepted = await _openPrivacy(
          settings.baseUrl,
          requestConsent: true,
        );
        if (!accepted || !mounted) return;
      }
      final enablingNotices = enabled && feature == QueryServiceFeature.notices;
      if (enablingNotices && LocalNotifications.isSupported) {
        if (!await LocalNotifications.ensurePermission()) {
          _showMessage('请允许系统通知后再开启调课通知增强');
          return;
        }
        if (!mounted) return;
      }
      await _persist(
        baseUrl: settings.baseUrl,
        consented: settings.consented || enabled,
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
  );

  Future<void> _editAddress() => _run(() async {
    final settings = _settings!;
    final baseUrl = await showDialog<String>(
      context: context,
      builder: (_) => _ServiceAddressDialog(baseUrl: settings.baseUrl),
    );
    if (baseUrl == null || baseUrl == settings.baseUrl || !mounted) return;
    if (settings.consented) {
      final accepted = await _openPrivacy(baseUrl, requestConsent: true);
      if (!accepted || !mounted) return;
    }
    await _persist(
      baseUrl: baseUrl,
      consented: settings.consented,
      noticeEnabled: settings.canQueryNotices,
      examsEnabled: settings.canQueryExams,
    );
  });

  Future<void> _revokeConsent() => _run(
    () => _persist(
      baseUrl: _settings!.baseUrl,
      consented: false,
      noticeEnabled: false,
      examsEnabled: false,
    ),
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
        baseUrl: settings.baseUrl,
        username: scope.userId,
        encryptedPassword: password,
        yearTerm: scope.yearTerm,
      );
    } catch (_) {
      result = const NoticeApiAvailabilityResult(
        success: false,
        elapsedMs: 0,
        message: '无法检查调课服务，请重试',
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
      appBar: AppBar(title: const Text('教务查询服务')),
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
    final isDefault =
        settings.baseUrl == ScheduleSettingsManager.officialNoticeApiBaseUrl;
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
          const SizedBox(height: 16),
          AppGroup(
            title: '服务连接',
            children: [
              AppGroupTile(
                icon: Icons.dns_outlined,
                title: isDefault ? '默认服务地址' : '自定义服务地址',
                subtitle: settings.baseUrl,
                onTap: _working ? null : _editAddress,
              ),
              if (settings.canQueryNotices)
                AppGroupTile(
                  icon: Icons.network_check_outlined,
                  title: '检查调课服务可用性',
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
          const SizedBox(height: 16),
          AppGroup(
            title: '隐私与授权',
            children: [
              AppGroupTile(
                icon: Icons.privacy_tip_outlined,
                title: '查看隐私说明',
                value: settings.consented ? '已同意' : '尚未同意',
                onTap: _working ? null : () => _openPrivacy(settings.baseUrl),
              ),
              if (settings.consented)
                AppGroupTile(
                  icon: Icons.remove_circle_outline,
                  iconColor: Theme.of(context).colorScheme.error,
                  title: '撤回同意',
                  subtitle: '同时关闭考试安排和调课通知查询',
                  onTap: _working ? null : _revokeConsent,
                ),
            ],
          ),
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
        '考试安排',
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

enum _ServiceMode { official, custom }

class _ServiceAddressDialog extends StatefulWidget {
  const _ServiceAddressDialog({required this.baseUrl});

  final String baseUrl;

  @override
  State<_ServiceAddressDialog> createState() => _ServiceAddressDialogState();
}

class _ServiceAddressDialogState extends State<_ServiceAddressDialog> {
  static const _defaultUrl = ScheduleSettingsManager.officialNoticeApiBaseUrl;
  final _controller = TextEditingController();
  late _ServiceMode _mode;
  String? _error;

  @override
  void initState() {
    super.initState();
    _mode = widget.baseUrl == _defaultUrl
        ? _ServiceMode.official
        : _ServiceMode.custom;
    if (_mode == _ServiceMode.custom) _controller.text = widget.baseUrl;
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _save() {
    final value = _mode == _ServiceMode.official
        ? _defaultUrl
        : _controller.text.trim();
    if (!ScheduleSettingsManager.isValidNoticeApiBaseUrl(value)) {
      setState(() {
        _error = value.isEmpty ? '请输入自定义服务地址' : '请输入不含路径的 HTTPS 服务地址';
      });
      return;
    }
    final normalized = ScheduleSettingsManager.normalizeNoticeApiBaseUrl(value);
    Navigator.of(context).pop(normalized);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: const Text('服务地址'),
    contentPadding: const EdgeInsets.fromLTRB(12, 12, 12, 16),
    content: SizedBox(
      width: 400,
      child: RadioGroup<_ServiceMode>(
        groupValue: _mode,
        onChanged: (value) {
          if (value == null) return;
          setState(() {
            _mode = value;
            _error = null;
          });
        },
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const RadioListTile<_ServiceMode>(
              title: Text('默认服务'),
              subtitle: Text(_defaultUrl),
              value: _ServiceMode.official,
            ),
            const RadioListTile<_ServiceMode>(
              title: Text('自定义服务'),
              value: _ServiceMode.custom,
            ),
            if (_mode == _ServiceMode.custom)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: TextField(
                  controller: _controller,
                  keyboardType: TextInputType.url,
                  decoration: InputDecoration(
                    labelText: '自定义服务地址',
                    hintText: 'https://example.com',
                    errorText: _error,
                    errorMaxLines: 3,
                  ),
                  onChanged: (_) {
                    if (_error != null) setState(() => _error = null);
                  },
                ),
              ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('取消'),
      ),
      FilledButton(onPressed: _save, child: const Text('保存地址')),
    ],
  );
}
