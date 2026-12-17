import 'package:cqut_helper/manager/schedule_settings_manager.dart';
import 'package:cqut_helper/theme/app_theme.dart';
import 'package:cqut_helper/widgets/app_group.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

class QueryServicePrivacyPage extends StatefulWidget {
  const QueryServicePrivacyPage({
    super.key,
    required this.baseUrl,
    this.requestConsent = false,
  });

  final String baseUrl;
  final bool requestConsent;

  @override
  State<QueryServicePrivacyPage> createState() =>
      _QueryServicePrivacyPageState();
}

class _QueryServicePrivacyPageState extends State<QueryServicePrivacyPage> {
  final _scroll = ScrollController();
  bool _reachedEnd = false;
  bool _accepted = false;

  @override
  void initState() {
    super.initState();
    if (widget.requestConsent) {
      _scroll.addListener(_checkEnd);
      WidgetsBinding.instance.addPostFrameCallback((_) => _checkEnd());
    }
  }

  void _checkEnd() {
    if (!mounted || _reachedEnd || !_scroll.hasClients) return;
    final position = _scroll.position;
    if (position.hasContentDimensions && position.extentAfter <= 1) {
      setState(() => _reachedEnd = true);
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isDefault =
        widget.baseUrl == ScheduleSettingsManager.officialNoticeApiBaseUrl;
    final isIOS = defaultTargetPlatform == TargetPlatform.iOS;
    final textTheme = Theme.of(context).textTheme;
    return Scaffold(
      backgroundColor: AppTheme.pageBackground(context),
      appBar: AppTheme.pageAppBar(context, '教务查询服务隐私说明'),
      body: SafeArea(
        top: false,
        child: NotificationListener<ScrollMetricsNotification>(
          onNotification: (_) {
            if (widget.requestConsent) _checkEnd();
            return false;
          },
          child: ListView(
            controller: _scroll,
            padding: AppTheme.pagePadding,
            children: [
              if (widget.requestConsent) ...[
                const Text('请阅读到末尾，确认后勾选同意。'),
                const SizedBox(height: AppTheme.groupSpacing),
              ],
              AppGroupSurface(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        isDefault ? '接收方 · 默认服务' : '接收方 · 自定义服务',
                        style: textTheme.titleSmall,
                      ),
                      const SizedBox(height: 4),
                      SelectableText(widget.baseUrl),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: AppTheme.groupSpacing),
              AppGroup(
                dividerStart: 16,
                children: [
                  const _PrivacySection(
                    '发送的数据与用途',
                    '查询时，应用会向上面的服务发送学号和统一认证加密密码。'
                        '调课查询还会发送当前学期。服务代你登录学校教务系统，获取对应的考试安排或调课通知。',
                  ),
                  const _PrivacySection(
                    '凭据与服务风险',
                    '服务提供方可以接触收到的信息。加密密码仍是可用于登录教务系统的凭据。'
                        '请确认你信任所选 HTTPS 服务及其提供方。',
                  ),
                  _PrivacySection(
                    '查询时机',
                    '考试安排开启后，应用会在使用时自动更新考试信息，也可手动刷新。\n\n'
                        '${isIOS ? '调课通知开启后，应用会在启动、返回前台和手动同步时查询。' : '调课通知开启后，Android 会定期在后台查询，使用应用时也可能触发查询。若同时开启考试安排，后台任务也会更新考试信息。'}',
                  ),
                  const _PrivacySection(
                    '关闭与撤回同意',
                    '关闭任一功能会停止对应查询，撤回同意会同时关闭两项查询。'
                        '课表同步和课前提醒可照常使用。本机仍保留课表变更记录和已缓存的考试信息，'
                        '再次开启考试安排后可查看考试缓存。',
                  ),
                ],
              ),
              if (widget.requestConsent) ...[
                const SizedBox(height: AppTheme.groupSpacing),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: const Text('我已阅读并同意向此服务发送上述信息'),
                  value: _accepted,
                  onChanged: _reachedEnd
                      ? (value) => setState(() => _accepted = value ?? false)
                      : null,
                ),
                const SizedBox(height: 8),
                OverflowBar(
                  alignment: MainAxisAlignment.end,
                  spacing: 8,
                  overflowSpacing: 8,
                  children: [
                    TextButton(
                      onPressed: () => Navigator.of(context).pop(false),
                      child: const Text('取消'),
                    ),
                    FilledButton(
                      onPressed: _accepted
                          ? () => Navigator.of(context).pop(true)
                          : null,
                      child: const Text('确认同意'),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _PrivacySection extends StatelessWidget {
  const _PrivacySection(this.title, this.detail);

  final String title;
  final String detail;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          header: true,
          child: Text(title, style: Theme.of(context).textTheme.titleSmall),
        ),
        const SizedBox(height: 4),
        Text(detail),
      ],
    ),
  );
}
