import 'package:cqut_helper/manager/theme_manager.dart';
import 'package:cqut_helper/pages/Mine/ClearCache.dart';
import 'package:cqut_helper/theme/app_theme.dart';
import 'package:cqut_helper/widgets/app_group.dart';
import 'package:material_ui/material_ui.dart';

import 'about_settings_page.dart';
import 'appearance_startup_settings_page.dart';
import 'notification_settings_page.dart';
import 'schedule_courses_settings_page.dart';
import 'backup_restore_page.dart';
import 'sync_diagnostics_page.dart';
import 'settings_schedule_scope.dart';
import 'query_service_settings_page.dart';

enum AppSettingsSection {
  schedule,
  notifications,
  appearance,
  diagnostics,
  backup,
  storage,
  about,
  queryService,
}

Future<void> openAppSettings(
  BuildContext context, {
  AppSettingsSection? section,
  String? userId,
  String? yearTerm,
}) async {
  final scope = await SettingsScheduleScope.resolve(
    userId: userId,
    yearTerm: yearTerm,
  );
  if (!context.mounted) return;
  final Widget page = switch (section) {
    AppSettingsSection.schedule => ScheduleCoursesSettingsPage(scope: scope),
    AppSettingsSection.notifications => NotificationSettingsPage(scope: scope),
    AppSettingsSection.appearance => const AppearanceStartupSettingsPage(),
    AppSettingsSection.diagnostics => const SyncDiagnosticsPage(),
    AppSettingsSection.backup => const BackupRestorePage(),
    AppSettingsSection.storage => const ClearCachePage(),
    AppSettingsSection.about => const AboutSettingsPage(),
    AppSettingsSection.queryService => QueryServiceSettingsPage(scope: scope),
    null => AppSettingsPage(initialScope: scope),
  };
  await Navigator.of(context)
      .push(MaterialPageRoute<void>(builder: (_) => page));
}

class AppSettingsPage extends StatefulWidget {
  final SettingsScheduleScope? initialScope;

  const AppSettingsPage({super.key, this.initialScope});

  @override
  State<AppSettingsPage> createState() => _AppSettingsPageState();
}

class _AppSettingsPageState extends State<AppSettingsPage> {
  SettingsScheduleScope? _scope;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final scope = widget.initialScope ?? await SettingsScheduleScope.resolve();
    if (!mounted) return;
    setState(() {
      _scope = scope;
      _loading = false;
    });
  }

  Future<void> _openSection(AppSettingsSection section) async {
    final scope = _scope;
    if (scope == null) return;
    await openAppSettings(
      context,
      section: section,
      userId: scope.userId,
      yearTerm: scope.yearTerm,
    );
    if (mounted) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final background = AppTheme.pageBackground(context);
    return Scaffold(
      backgroundColor: background,
      appBar: AppTheme.pageAppBar(context, '设置'),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListenableBuilder(
              listenable: ThemeManager(),
              builder: (context, _) => ListView(
                padding: AppTheme.pagePadding,
                children: [
                  AppGroup(
                    title: '学习与提醒',
                    children: [
                      AppGroupTile(
                        icon: Icons.calendar_month_outlined,
                        iconColor: Colors.blue,
                        title: '课表与课程',
                        onTap: () => _openSection(AppSettingsSection.schedule),
                      ),
                      AppGroupTile(
                        icon: Icons.notifications_outlined,
                        iconColor: Colors.amber,
                        title: '通知与提醒',
                        onTap: () =>
                            _openSection(AppSettingsSection.notifications),
                      ),
                      AppGroupTile(
                        icon: Icons.school_outlined,
                        iconColor: Colors.cyan,
                        title: '教务查询服务',
                        onTap: () =>
                            _openSection(AppSettingsSection.queryService),
                      ),
                    ],
                  ),
                  const SizedBox(height: AppTheme.groupSpacing),
                  AppGroup(
                    title: '个性化',
                    children: [
                      AppGroupTile(
                        icon: Icons.palette_outlined,
                        iconColor: Colors.deepPurple,
                        title: '外观与启动',
                        value: settingsThemeModeLabel(ThemeManager().themeMode),
                        onTap: () =>
                            _openSection(AppSettingsSection.appearance),
                      ),
                    ],
                  ),
                  const SizedBox(height: AppTheme.groupSpacing),
                  AppGroup(
                    title: '数据与应用',
                    children: [
                      AppGroupTile(
                        icon: Icons.inventory_2_outlined,
                        iconColor: Colors.green,
                        title: '备份与恢复',
                        onTap: () => _openSection(AppSettingsSection.backup),
                      ),
                      AppGroupTile(
                        icon: Icons.sync_rounded,
                        iconColor: Colors.blue,
                        title: '同步与修复',
                        onTap: () =>
                            _openSection(AppSettingsSection.diagnostics),
                      ),
                      AppGroupTile(
                        icon: Icons.storage_outlined,
                        iconColor: Colors.deepOrange,
                        title: '存储与日志',
                        onTap: () => _openSection(AppSettingsSection.storage),
                      ),
                      AppGroupTile(
                        icon: Icons.info_outline,
                        title: '关于应用',
                        onTap: () => _openSection(AppSettingsSection.about),
                      ),
                    ],
                  ),
                ],
              ),
            ),
    );
  }
}
