import 'package:cqut_helper/pages/Academic/academic_services_page.dart';
import 'package:cqut_helper/pages/MessageCenter/message_center_page.dart';
import 'package:cqut_helper/pages/Settings/app_settings_page.dart';
import 'package:cqut_helper/theme/app_theme.dart';
import 'package:cqut_helper/widgets/app_group.dart';
import 'package:material_ui/material_ui.dart';

import 'mine_logout_dialog.dart';

class MineMenuSection extends StatelessWidget {
  const MineMenuSection({super.key});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppGroup(
          children: [
            AppGroupTile(
              icon: Icons.school_outlined,
              iconColor: Colors.indigo,
              title: '教务服务',
              subtitle: '考试、成绩、教室、选课与学业',
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const AcademicServicesPage(),
                ),
              ),
            ),
            AppGroupTile(
              icon: Icons.notifications_outlined,
              iconColor: Colors.amber,
              title: '消息中心',
              subtitle: '课表变更记录与应用公告',
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const MessageCenterPage(),
                ),
              ),
            ),
            AppGroupTile(
              icon: Icons.settings_outlined,
              title: '设置',
              subtitle: '教务查询开关、课表、提醒与外观',
              onTap: () => openAppSettings(context),
            ),
          ],
        ),
        const SizedBox(height: AppTheme.groupSpacing),
        SizedBox(
          width: double.infinity,
          child: OutlinedButton.icon(
            onPressed: () => showMineLogoutDialog(context),
            icon: const Icon(Icons.logout),
            label: const Text('退出登录'),
            style: OutlinedButton.styleFrom(
              foregroundColor: Theme.of(context).colorScheme.error,
              side: BorderSide(
                color: Theme.of(context).colorScheme.error.withAlpha(130),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
