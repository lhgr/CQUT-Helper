import 'package:cqut_helper/api/update/update_api.dart';
import 'package:cqut_helper/manager/update_manager.dart';
import 'package:cqut_helper/pages/Mine/mine_about_dialog.dart';
import 'package:cqut_helper/utils/ios_release.dart';
import 'package:cqut_helper/theme/app_theme.dart';
import 'package:cqut_helper/widgets/app_group.dart';
import 'package:cqut_helper/widgets/donation_dialog.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';

class AboutSettingsPage extends StatefulWidget {
  const AboutSettingsPage({super.key, this.updateManager});

  final UpdateManager? updateManager;

  @override
  State<AboutSettingsPage> createState() => _AboutSettingsPageState();
}

class _AboutSettingsPageState extends State<AboutSettingsPage> {
  String _version = '';
  bool _isCheckingUpdate = false;

  @override
  void initState() {
    super.initState();
    PackageInfo.fromPlatform().then((info) {
      if (mounted) {
        setState(() {
          _version = !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS
              ? currentIosRelease.displayVersion(info.version)
              : info.version;
        });
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final background = AppTheme.pageBackground(context);
    return Scaffold(
      backgroundColor: background,
      appBar: AppBar(backgroundColor: background, title: const Text('关于应用')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          AppGroup(
            children: [
              Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(18),
                      child: Image.asset(
                        'lib/assets/Icon.png',
                        width: 64,
                        height: 64,
                        fit: BoxFit.cover,
                        color: theme.colorScheme.primary,
                        colorBlendMode: BlendMode.srcIn,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'CQUT Helper',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.headlineSmall,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      _version.isEmpty ? '正在读取版本…' : '版本 $_version',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          AppGroup(
            children: [
              Padding(
                padding: const EdgeInsets.all(12),
                child: FilledButton.tonalIcon(
                  onPressed: _isCheckingUpdate ? null : _checkForUpdate,
                  icon: _isCheckingUpdate
                      ? const SizedBox.square(
                          dimension: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.system_update_outlined),
                  label: Text(_isCheckingUpdate ? '检查中…' : '检查更新'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          AppGroup(
            children: [
              AppGroupTile(
                icon: Icons.code_rounded,
                iconColor: Colors.indigo,
                title: '项目与开源',
                subtitle: '项目主页与源代码',
                onTap: () => showMineAboutDialog(context),
              ),
              if (!kIsWeb &&
                  (defaultTargetPlatform == TargetPlatform.android ||
                      defaultTargetPlatform == TargetPlatform.iOS))
                AppGroupTile(
                  icon: Icons.favorite_border_rounded,
                  iconColor: Colors.pink,
                  title: '赞赏开发者',
                  onTap: () => showDonationDialog(context, isReminder: false),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _checkForUpdate() async {
    if (_isCheckingUpdate) return;
    final manager = widget.updateManager ?? UpdateManager();
    setState(() => _isCheckingUpdate = true);
    final UpdateFetchResult result;
    try {
      result = await manager.fetchUpdate(forceRefresh: true);
    } finally {
      if (mounted) {
        setState(() => _isCheckingUpdate = false);
      }
    }
    if (!mounted) return;
    await manager.showFetchedUpdate(context, result, manual: true);
  }
}
