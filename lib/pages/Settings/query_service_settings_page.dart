import 'dart:async';

import 'package:cqut_helper/api/notice/notice_api.dart';
import 'package:cqut_helper/manager/credential_store.dart';
import 'package:cqut_helper/manager/schedule_settings_manager.dart';
import 'package:cqut_helper/manager/schedule_update_worker.dart';
import 'package:cqut_helper/utils/local_notifications.dart';
import 'package:cqut_helper/widgets/background_polling_setup_dialog.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import 'query_service_privacy_page.dart';
import 'settings_schedule_scope.dart';

enum _QueryFeature { exams, notices }

class QueryServiceSettingsPage extends StatefulWidget {
  const QueryServiceSettingsPage({super.key, this.scope});

  final SettingsScheduleScope? scope;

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

  Future<void> _toggle(_QueryFeature feature, bool enabled) => _run(() async {
    final settings = _settings!;
    if (enabled && !settings.consented) {
      final accepted = await _openPrivacy(
        settings.baseUrl,
        requestConsent: true,
      );
      if (!accepted || !mounted) return;
    }
    final enablingNotices = enabled && feature == _QueryFeature.notices;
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
      noticeEnabled: feature == _QueryFeature.notices
          ? enabled
          : settings.canQueryNotices,
      examsEnabled: feature == _QueryFeature.exams
          ? enabled
          : settings.canQueryExams,
    );
    if (enablingNotices && mounted && _settings!.canQueryNotices) {
      await showBackgroundPollingSetupDialog(context);
    }
  });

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
    return SafeArea(
      top: false,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        children: [
          Card(
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                SwitchListTile(
                  title: const Text('考试安排'),
                  subtitle: const Text('查询考试时间与地点，在课表和桌面小组件中显示'),
                  value: settings.canQueryExams,
                  onChanged: _working
                      ? null
                      : (value) => _toggle(_QueryFeature.exams, value),
                ),
                const Divider(height: 1, indent: 16, endIndent: 16),
                SwitchListTile(
                  title: const Text('调课通知增强'),
                  subtitle: Text(
                    isAndroid ? '支持后台检查调课通知，更新受影响的教学周' : '启动、返回前台和手动同步时检查调课通知',
                  ),
                  value: settings.canQueryNotices,
                  onChanged: _working
                      ? null
                      : (value) => _toggle(_QueryFeature.notices, value),
                ),
                if (settings.canQueryNotices) ...[
                  if (isAndroid)
                    ListTile(
                      title: const Text('后台运行设置'),
                      subtitle: const Text('允许后台运行和自启动'),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: _working
                          ? null
                          : () => showBackgroundPollingSetupDialog(context),
                    ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        OutlinedButton(
                          onPressed: _working || _testingAvailability
                              ? null
                              : _testAvailability,
                          child: Text(
                            _testingAvailability ? '检查中…' : '检查调课服务可用性',
                          ),
                        ),
                        if (_availabilityMessage case final message?)
                          Text(message),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 12),
          Card(
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                ListTile(
                  leading: const Icon(Icons.dns_outlined),
                  title: Text(isDefault ? '默认服务地址' : '自定义服务地址'),
                  subtitle: Text(settings.baseUrl),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: _working ? null : _editAddress,
                ),
                const Divider(height: 1, indent: 16, endIndent: 16),
                ListTile(
                  leading: const Icon(Icons.privacy_tip_outlined),
                  title: const Text('查看隐私说明'),
                  subtitle: Text(settings.consented ? '已同意' : '首次开启时需阅读并同意'),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: _working ? null : () => _openPrivacy(settings.baseUrl),
                ),
                if (settings.consented)
                  ListTile(
                    leading: const Icon(Icons.remove_circle_outline),
                    title: const Text('撤回同意'),
                    subtitle: const Text('同时关闭考试安排和调课通知查询'),
                    enabled: !_working,
                    onTap: _working ? null : _revokeConsent,
                  ),
              ],
            ),
          ),
        ],
      ),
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
