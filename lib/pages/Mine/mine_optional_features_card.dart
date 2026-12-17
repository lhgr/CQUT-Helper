import 'package:flutter/foundation.dart';
import 'package:cqut_helper/manager/onboarding_manager.dart';
import 'package:cqut_helper/pages/Guide/usage_guide_page.dart';
import 'package:cqut_helper/pages/Settings/app_settings_page.dart';
import 'package:cqut_helper/theme/app_theme.dart';
import 'package:cqut_helper/widgets/app_group.dart';
import 'package:material_ui/material_ui.dart';

class MineOptionalFeaturesCard extends StatelessWidget {
  const MineOptionalFeaturesCard({super.key, this.manager});

  final OnboardingManager? manager;

  @override
  Widget build(BuildContext context) {
    final onboarding = manager ?? OnboardingManager.instance;
    return AnimatedBuilder(
      animation: onboarding,
      builder: (context, _) {
        if (!onboarding.showOptionalFeatures) return const SizedBox.shrink();
        final theme = Theme.of(context);
        final isIOS = defaultTargetPlatform == TargetPlatform.iOS;
        return Padding(
          padding: const EdgeInsets.only(top: AppTheme.groupSpacing),
          child: AppGroup(
            children: [
              Padding(
                padding: const EdgeInsetsDirectional.only(start: 12, end: 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Semantics(
                        header: true,
                        child: Text(
                          '按需设置',
                          style: theme.textTheme.labelLarge?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: '关闭推荐',
                      onPressed: onboarding.dismissOptionalFeatures,
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
              ),
              AppGroupTile(
                icon: Icons.notifications_outlined,
                iconColor: Colors.amber,
                title: '课前提醒',
                subtitle: isIOS ? '授权通知后安排近期课程提醒，打开应用可续排。' : '上课前收到提醒。',
                value: '去设置',
                onTap: () => openAppSettings(
                  context,
                  section: AppSettingsSection.notifications,
                ),
              ),
              if (!isIOS)
                AppGroupTile(
                  icon: Icons.widgets_outlined,
                  iconColor: Colors.blue,
                  title: '桌面小组件',
                  subtitle: '在手机桌面查看课程。',
                  value: '查看添加方法',
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const UsageGuidePage(
                        initialChapter: UsageGuideChapter.widgets,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}
