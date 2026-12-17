import 'package:flutter/foundation.dart';
import 'package:cqut_helper/theme/app_theme.dart';
import 'package:cqut_helper/widgets/app_group.dart';
import 'package:material_ui/material_ui.dart';

enum UsageGuideChapter { schedule, reminders, widgets }

class UsageGuidePage extends StatefulWidget {
  const UsageGuidePage({super.key, this.initialChapter});

  final UsageGuideChapter? initialChapter;

  @override
  State<UsageGuidePage> createState() => _UsageGuidePageState();
}

class _UsageGuidePageState extends State<UsageGuidePage> {
  final _scheduleKey = GlobalKey();
  final _remindersKey = GlobalKey();
  final _widgetsKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    if (widget.initialChapter != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        Scrollable.ensureVisible(
          (_keyFor(widget.initialChapter!).currentContext ??
              _scheduleKey.currentContext)!,
          alignment: 0.08,
          duration: const Duration(milliseconds: 250),
        );
      });
    }
  }

  GlobalKey _keyFor(UsageGuideChapter chapter) => switch (chapter) {
    UsageGuideChapter.schedule => _scheduleKey,
    UsageGuideChapter.reminders => _remindersKey,
    UsageGuideChapter.widgets => _widgetsKey,
  };

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.pageBackground(context),
      appBar: AppTheme.pageAppBar(context, '使用指南'),
      body: SingleChildScrollView(
        padding: AppTheme.pagePadding,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _GuideChapter(
              key: _scheduleKey,
              icon: Icons.calendar_month_outlined,
              iconColor: Colors.blue,
              title: '查看课表',
              paragraphs: [
                '点周次切换要查看的周，点课程可查看课程详情。',
                '课表缓存后可离线查看。',
                if (defaultTargetPlatform == TargetPlatform.iOS)
                  '启动、返回前台和手动刷新时同步课表，请定期打开应用更新课程与提醒。',
              ],
            ),
            const SizedBox(height: AppTheme.groupSpacing),
            _GuideChapter(
              key: _remindersKey,
              icon: Icons.notifications_outlined,
              iconColor: Colors.amber,
              title: '课前提醒',
              paragraphs: [
                '前往“设置 → 通知与提醒 → 课前提醒”进行设置。',
                if (defaultTargetPlatform == TargetPlatform.iOS) '允许系统通知后安排近期课程提醒。iOS 最多保留 64 条待发送本地通知，实际覆盖可在“同步与修复”查看，打开应用会续排。',
              ],
            ),
            if (defaultTargetPlatform != TargetPlatform.iOS) ...[
              const SizedBox(height: AppTheme.groupSpacing),
              _GuideChapter(
                key: _widgetsKey,
                icon: Icons.widgets_outlined,
                iconColor: Colors.blue,
                title: '桌面小组件',
                paragraphs: const [
                  '长按手机桌面空白处 → 打开小组件列表 → 找到 CQUT Helper → 选择样式并添加。',
                  '不同桌面的入口名称可能不同。',
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _GuideChapter extends StatelessWidget {
  const _GuideChapter({
    super.key,
    required this.icon,
    required this.iconColor,
    required this.title,
    required this.paragraphs,
  });

  final IconData icon;
  final Color iconColor;
  final String title;
  final List<String> paragraphs;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AppGroupSurface(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                AppGroupIcon(icon: icon, color: iconColor),
                const SizedBox(width: 10),
                Expanded(
                  child: Semantics(
                    header: true,
                    child: Text(title, style: theme.textTheme.titleMedium),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            for (final paragraph in paragraphs) ...[
              Text(paragraph, style: theme.textTheme.bodyMedium),
              if (paragraph != paragraphs.last) const SizedBox(height: 8),
            ],
          ],
        ),
      ),
    );
  }
}
