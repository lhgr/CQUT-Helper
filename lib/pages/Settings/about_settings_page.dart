import 'package:cqut_helper/api/update/update_api.dart';
import 'package:cqut_helper/manager/update_manager.dart';
import 'package:cqut_helper/pages/Mine/mine_about_dialog.dart';
import 'package:cqut_helper/utils/ios_release.dart';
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
    return Scaffold(
      appBar: AppBar(title: const Text('关于应用')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
        children: [
          Center(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(18),
              child: Image.asset(
                'lib/assets/Icon.png',
                width: 64,
                height: 64,
                fit: BoxFit.cover,
                color: Theme.of(context).colorScheme.primary,
                colorBlendMode: BlendMode.srcIn,
              ),
            ),
          ),
          const SizedBox(height: 12),
          Text(
            'CQUT Helper',
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.headlineSmall,
          ),
          const SizedBox(height: 4),
          Text(
            _version.isEmpty ? '正在读取版本…' : '版本 $_version',
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 24),
          Card(
            elevation: 0,
            child: Column(
              children: [
                ListTile(
                  leading: const Icon(Icons.system_update),
                  title: Text(_isCheckingUpdate ? '检查中…' : '检查更新'),
                  trailing: _isCheckingUpdate
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.chevron_right),
                  onTap: _isCheckingUpdate ? null : _checkForUpdate,
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.info_outline),
                  title: const Text('项目与开源'),
                  subtitle: const Text('查看项目主页和开源地址'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => showMineAboutDialog(context),
                ),
              ],
            ),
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
